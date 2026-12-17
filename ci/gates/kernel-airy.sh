#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/gates/kernel-airy.sh — Airymax 自有内核代码的归属断言
#
# 用法:
#   ci/gates/kernel-airy.sh --kind assert --arch ARCH [--src DIR]
#   ci/gates/kernel-airy.sh --kind style [--src DIR]
#
# 只承担「没有别的门禁在查」的两件事，其余一律交给既有门禁，避免同一份
# 断言在两个地方各写一遍后悄悄漂移：
#
#   assert  —— 构建产物必须真的由 Airymax 代码构成。配置三步法与编译由
#              kernel-build.sh 完成，本门禁只断言其结果：12 个必备 CONFIG
#              精确匹配、CONFIG_LSM 含 airy、vmlinux 带 .BTF 段、六个
#              built-in.a 存在，x86_64 上再断言 security/airy 与
#              kernel/superv 的全局符号互不冲突。
#   style   —— Airymax 文件的 SPDX 归属。checkpatch、扩展规则、defconfig
#              矩阵、BTF 基线与 Kbuild 版本注入已分别由 kernel-verify.yml
#              与 os-chk-verify.yml（tools/os-chk/gates.yaml）承接。
#
# REQUIRED_CONF 定义在 ci/lib/kernel.sh（与 kernel-refbuild 共用一份），它
# 同时是 tools/defconfig-matrix 的校验载具：清单与这里逐项相等才算通过
# （OS-BUILD-026），因此增删项必须同时改 manifest.yaml。
#
# 退出码: 0 通过；1 断言失败；5 参数不满足。
# ===========================================================================
set -uo pipefail

readonly EINVAL=5
# shellcheck source=../lib/log.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../lib" && pwd -P)/log.sh"

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
SRC="${REPO_ROOT}/kernel"
KIND=""
ARCH=""

# shellcheck source=../lib/kernel.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../lib" && pwd -P)/kernel.sh"

readonly AIRY_DIRS=(
    security/airy
    kernel/superv
    kernel/syscalls
    kernel/corekern
    kernel/log
    kernel/ipc
)

readonly SYM_MODS=(
    security/airy/built-in.a
    kernel/superv/built-in.a
)

usage()
{
    cat <<'EOF'
用法:
  ci/gates/kernel-airy.sh --kind assert --arch ARCH [--src DIR]
  ci/gates/kernel-airy.sh --kind style [--src DIR]
EOF
}

arg_fail()
{
    note "$1"
    usage >&2
    exit "${EINVAL}"
}

while [ "$#" -gt 0 ]; do
    case "$1" in
    -h | --help) usage; exit 0 ;;
    --kind) KIND="${2:-}"; shift 2 ;;
    --arch) ARCH="${2:-}"; shift 2 ;;
    --src) SRC="${2:-}"; shift 2 ;;
    *) arg_fail "未知参数: $1" ;;
    esac
done

[ -d "${SRC}" ] || die "内核源码目录不存在: ${SRC}（子模块可能未初始化）"

check_conf()
{
    group "必备 CONFIG"
    local want
    for want in "${REQUIRED_CONF[@]}"; do
        grep -qx "${want}" .config || die "构建产物缺少 ${want}"
    done
    local lsm
    lsm="$(sed -n 's/^CONFIG_LSM="\(.*\)"$/\1/p' .config)"
    case ",${lsm}," in
    *,airy,*) say "CONFIG_LSM 含 airy: ${lsm}" ;;
    *) die "CONFIG_LSM 不含 airy: ${lsm}" ;;
    esac
    endgroup
}

check_btf()
{
    group "BTF 基线"
    # Linux 6.6 由 gen_btf() 把 BTF 内嵌进 .BTF 段，不产出独立文件
    # （OS-KER-106 / OS-OBS-012），因此断言段存在而不是断言文件存在。
    readelf -S vmlinux | grep '\.BTF' >/dev/null ||
        die "vmlinux 缺少 .BTF 段（CONFIG_DEBUG_INFO_BTF 未生效）"
    say "vmlinux 带 .BTF 段"
    endgroup
}

check_arts()
{
    group "构建产物"
    local dir
    for dir in "${AIRY_DIRS[@]}"; do
        [ -f "${dir}/built-in.a" ] || die "缺少 ${dir}/built-in.a"
    done
    say "${#AIRY_DIRS[@]} 个 built-in.a 齐备"
    endgroup
}

check_syms()
{
    local mod tmp a b
    for mod in "${SYM_MODS[@]}"; do
        [ -f "${mod}" ] || die "缺少 ${mod}"
    done
    # 两个模块共同链入 vmlinux：全局符号一旦重合，链接顺序就会决定谁生效。
    # 断言落在目录内的 built-in.a 上：组合对象只参与链接分组、不单独落盘，
    # 模块产物就是这份归档，文件级重构不再需要同步修改本门禁。
    tmp="$(mktemp -d)"
    a="${tmp}/a.sym"
    b="${tmp}/b.sym"
    nm -A -g --defined-only "${SYM_MODS[0]}" | awk 'NF >= 3 { print $3 }' |
        LC_ALL=C sort -u >"${a}"
    nm -A -g --defined-only "${SYM_MODS[1]}" | awk 'NF >= 3 { print $3 }' |
        LC_ALL=C sort -u >"${b}"
    if comm -12 "${a}" "${b}" | grep . >/dev/null; then
        comm -12 "${a}" "${b}" >&2
        rm -rf "${tmp}"
        die "security/airy 与 kernel/superv 存在同名全局符号"
    fi
    rm -rf "${tmp}"
    say "符号无冲突"
}

run_assert()
{
    [ -n "${ARCH}" ] || arg_fail "assert 需要 --arch"
    cd "${SRC}" || die "无法进入 ${SRC}"
    [ -f .config ] || die "缺少 ${SRC}/.config（请先跑 kernel-build.sh）"
    check_conf
    check_btf
    check_arts
    group "符号完整性"
    if [ "${ARCH}" = x86_64 ]; then
        check_syms
    else
        note "${ARCH} 不做符号断言（对象名只在 x86_64 参考构建里固定）"
    fi
    endgroup
    say "内核归属断言通过: ${ARCH}"
}

check_spdx()
{
    local expected="$1"
    shift
    local f bad=0
    for f in "$@"; do
        head -1 "${f}" | grep -F "SPDX-License-Identifier: ${expected}" >/dev/null || {
            note "${f} 须声明 'SPDX-License-Identifier: ${expected}'"
            bad=1
        }
    done
    [ "${bad}" -eq 0 ] || return 1
}

# spdx_one SPEC FILE... —— 按 SPEC 校验一组文件的归属，失配时置 rc 供汇总。
spdx_one()
{
    local spec="$1"
    shift
    check_spdx "${spec}" "$@" || rc=1
}

run_style()
{
    cd "${SRC}" || die "无法进入 ${SRC}"
    group "SPDX 归属"
    # 期望值依据 docs/docs-linux/50-engineering-standards/05-development-process.md
    # Part IV：UAPI 头 -> Linux-syscall-note；内核态 .c/.h -> GPL-2.0-only；
    # 构建脚本 Kbuild -> GPL-2.0。
    local -a uapi_h uapi_kbuild airy_c airy_h kbuild
    mapfile -t uapi_h < <(find include/uapi/linux/airymax -maxdepth 1 -name '*.h' | LC_ALL=C sort)
    mapfile -t airy_c < <(find "${AIRY_DIRS[@]}" -type f -name '*.c' | LC_ALL=C sort)
    mapfile -t airy_h < <(find "${AIRY_DIRS[@]}" include/airymax -type f -name '*.h' | LC_ALL=C sort)
    mapfile -t kbuild < <(find "${AIRY_DIRS[@]}" -type f -name 'Kbuild' | LC_ALL=C sort)
    uapi_kbuild=(include/uapi/linux/airymax/Kbuild)

    local rc=0
    spdx_one 'GPL-2.0-only WITH Linux-syscall-note' "${uapi_h[@]}"
    spdx_one 'GPL-2.0-only' "${airy_c[@]}"
    spdx_one 'GPL-2.0-only' "${airy_h[@]}"
    spdx_one 'GPL-2.0-only' "${kbuild[@]}"
    spdx_one 'GPL-2.0' "${uapi_kbuild[@]}"
    say "${#uapi_h[@]} 个 UAPI 头 / ${#airy_c[@]} 个 .c / ${#airy_h[@]} 个 .h / ${#kbuild[@]} 个 Kbuild"
    endgroup
    [ "${rc}" -eq 0 ] || die "SPDX 归属断言失败"
    say "SPDX 归属断言通过"
}

case "${KIND}" in
assert) run_assert ;;
style) run_style ;;
*) arg_fail "未知 --kind: ${KIND:-<空>}" ;;
esac
