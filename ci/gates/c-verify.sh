#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/gates/c-verify.sh — 用户态 C 组件的构建与冒烟门禁
#
# 用法:
#   ci/gates/c-verify.sh --module cloudnative|services|system|tests-linux
#                        [--arch host|aarch64|riscv64]
#
# 这些模块长期只做静态检查：services 与 cloudnative 的 CMake 入口没有作业
# 执行过，system 与 tests-linux 的 CTest 用例也没被真正跑过。静态检查全绿
# 并不能证明「能跑」，构建面的失真比静态检查漏报更危险，因此这里用真实
# 编译与冒烟补上判据。
#
# 判据分两步，缺一不可：
#   1. 出树构建：源码在 ${module}/，构建目录在源码树之外（铁律：源码区
#      不做编译）。构建成功即证明头引用、警告策略与链接面成立。
#   2. 冒烟运行：cloudnative 跑 agentctl 并核对 A-IPC magic 与头文件契约
#      一致；其余模块跑 CTest，把已登记的单元判据真正执行一遍。
#
# 只编一个模块时不碰另一个：流水线按模块拆成独立作业，一个模块失败不应
# 掩盖另一个模块的结论，也不该让两者的编译时间串行叠加。
#
# --arch 换目标架构构建。交叉产物在宿主上经 qemu-user 静态模拟器运行：
# cloudnative 仍做 agentctl 契约冒烟，其余模块的 CTest 由 CMake 的
# CROSSCOMPILING_EMULATOR 转发给同一个模拟器。编译链接与落地架构之外，
# 真机行为仍由目标机验收承担，模拟器通过不等于真机通过。
#
# 退出码: 0 通过；1 判定失败；5 参数不满足。
# ===========================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
# shellcheck source=../lib/log.sh
. "${ROOT}/ci/lib/log.sh"
# shellcheck source=../lib/cross.sh
. "${ROOT}/ci/lib/cross.sh"

usage()
{
    cat <<'EOF'
用法: ci/gates/c-verify.sh --module cloudnative|services|system|tests-linux
                            [--arch host|aarch64|riscv64]
EOF
}

MODULE=""
# 不叫 ARCH：内核 Makefile 从环境读 ARCH 决定 arch/<目标>/Makefile，本门禁
# 导出同名变量会把 --arch 泄漏给 headers_install，导出一半就失败。
TARCH=host
while [ "$#" -gt 0 ]; do
    case "$1" in
        --module) MODULE="${2:-}"; shift 2 ;;
        --arch) TARCH="${2:-}"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) err "未知参数: $1"; usage >&2; exit "${CI_EINVAL}" ;;
    esac
done

case "${MODULE}" in
    cloudnative|services|system|tests-linux) ;;
    '') err "--module 必填"; usage >&2; exit "${CI_EINVAL}" ;;
    *) err "--module 只接受 cloudnative|services|system|tests-linux"
       exit "${CI_EINVAL}" ;;
esac

[ -d "${ROOT}/${MODULE}" ] || die "模块目录不存在: ${MODULE}"
need_cmd cmake

case "${TARCH}" in
    host) TRIPLE="" ;;
    aarch64) TRIPLE=aarch64-unknown-linux-gnu ;;
    riscv64) TRIPLE=riscv64gc-unknown-linux-gnu ;;
    *)
        err "--arch 只接受 host|aarch64|riscv64"
        exit "${CI_EINVAL}"
        ;;
esac

# 构建目录固定落在源码树之外。这不是风格问题：在源码区生成 CMakeCache、
# 目标文件与编译数据库，会让下一次 checkout 与成品镜像都带上本地环境的
# 残留，也让「源码区无构建产物」这条铁律失去可检查性。
BUILD="${AIRY_C_BUILD_ROOT:-${TMPDIR:-/tmp}/airy-c-verify}/${TARCH}/${MODULE}"
case "${BUILD}" in
    "${ROOT}"/*) die "构建目录不得位于源码树内: ${BUILD}" ;;
esac

rm -rf "${BUILD}"
mkdir -p "${BUILD}"

# 用户态模块（tests-linux、cloudnative）按 <linux/airymax/...> 引用 [SC] 契约
# 头；契约头经 uapi_compat.h 拉入 <linux/types.h> 与 <linux/stddef.h>。把源码
# 树的 kernel/include/uapi 直接当 include 根只能拿到原样内核头：types.h 因缺少
# __EXPORTED_HEADERS__ 报「Attempt to use kernel headers from user space」，
# stddef.h 再去找只存在于内核内部的 linux/compiler_types.h。内核为此提供的
# 出口就是 headers_install，它把 uapi 头导出成用户态可用形态。这里先导出再
# 构建；O= 让内核侧生成物（scripts/、generated/version.h）也落在源码树外。
HDR_ARGS=()
case "${MODULE}" in
    tests-linux|cloudnative)
        need_cmd make
        group "${MODULE}: 导出 UAPI 头"
        if ! make -C "${ROOT}/kernel" O="${BUILD}/kobj" \
                headers_install INSTALL_HDR_PATH="${BUILD}/hdr" >/dev/null; then
            endgroup
            die "UAPI 头导出失败（内核 O=${BUILD}/kobj）"
        fi
        endgroup
        HDR_ARGS=(-DAIRY_HDR_ROOT="${BUILD}/hdr/include")
        ;;
esac

group "${MODULE}: 出树构建"
# 交叉目标只换编译器：sysroot 与启动文件由目标工具链自带，CMake 通过
# -dumpmachine 自行识别为交叉构建。
CC_ARGS=()
RUN=()
if [ -n "${TRIPLE}" ]; then
    cross_ensure "${TRIPLE}"
    cross_emu_ensure "${TRIPLE}"
    EMU="$(cross_emu "${TRIPLE}")"
    ROOTFS="$(cross_root "${TRIPLE}")"
    CC_ARGS=(
        -DCMAKE_C_COMPILER="$(cross_ld "${TRIPLE}")"
        "-DCMAKE_CROSSCOMPILING_EMULATOR=${EMU};-L;${ROOTFS}"
    )
    RUN=("${EMU}" -L "${ROOTFS}")
fi
if ! cmake -S "${ROOT}/${MODULE}" -B "${BUILD}" \
        -DCMAKE_BUILD_TYPE=Release ${HDR_ARGS[@]+"${HDR_ARGS[@]}"} \
        ${CC_ARGS[@]+"${CC_ARGS[@]}"} >/dev/null; then
    endgroup
    die "${MODULE} 配置失败（构建目录 ${BUILD}）"
fi
# 不吞编译输出：警告与首个错误是唯一能定位 include 根、标准库与链接面问题
# 的证据，静默构建会让失败只剩一个退出码。
cmake --build "${BUILD}" --parallel 2>&1 | tail -n 40
rc=${PIPESTATUS[0]}
endgroup
[ "${rc}" -eq 0 ] || die "${MODULE} 构建失败（构建目录 ${BUILD}）"
say "${MODULE} 构建通过"

# 先核对落地架构再跑：ELF 头的 Machine 逐文件比对，数量为 0 说明构建
# 实际没产出目标文件，与架构不符同样判错。内核头导出的 kobj/ 是宿主工具
# （fixdep 等），按宿主架构编译，排除在外。核对通过后由 qemu-user 承担
# 运行判据，模拟器挡不住的问题（时序、真机外设）留给装机验收。
arch_check()
{
    local want="$1" f m n=0

    need_cmd readelf
    while IFS= read -r f; do
        m="$(readelf -h "${f}" 2>/dev/null | sed -n 's/^ *Machine: *//p')"
        [ -n "${m}" ] || continue
        n=$((n + 1))
        case "${m}" in
            *"${want}"*) ;;
            *) die "${MODULE} 产物 ${f#"${BUILD}"/} 的架构是 ${m}，期望 ${want}" ;;
        esac
    done < <(find "${BUILD}" -path "${BUILD}/kobj" -prune -o -type f -print)
    [ "${n}" -gt 0 ] || die "${MODULE} 未产出可判定的 ELF 目标文件"
    say "${MODULE}: ${n} 个 ELF 目标文件均为 ${want}"
}

case "${TARCH}" in
    aarch64) arch_check AArch64 ;;
    riscv64) arch_check RISC-V ;;
esac

case "${MODULE}" in
    cloudnative)
        group "cloudnative: agentctl 契约冒烟"
        out="$("${RUN[@]}" "${BUILD}/agentctl/agentctl" 2>&1)" || {
            endgroup
            die "agentctl 无法运行: ${out}"
        }
        printf '%s\n' "${out}"
        case "${out}" in
            *"A-IPC magic=0x41524531"*) ;;
            *)
                endgroup
                die "agentctl 未报告与 [SC] ipc.h 一致的 magic"
                ;;
        esac
        endgroup
        say "agentctl 运行通过：A-IPC magic 与 [SC] 契约一致"
        ;;
    *)
        group "${MODULE}: CTest"
        ctest --test-dir "${BUILD}" --output-on-failure || {
            endgroup
            die "${MODULE} 单元用例未通过"
        }
        endgroup
        say "${MODULE} 用例通过"
        ;;
esac
