#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/test_kernel_build.sh — kernel-build 门禁回归夹具
#
# 门禁判据：config/arch/compiler 参数白名单与 loongarch+clang 拒绝、四腿
# 构建路径（airy_defconfig 三步配置、allmodconfig 只编 vmlinux、其余先内核
# 后模块）、日志无 error 且 Airymax 自有路径零告警。夹具用假 make 与假
# merge_config.sh 驱动各阶段成败，构建日志只落在临时目录。
#
# 用法: bash ci/tests/test_kernel_build.sh
# 退出码: 0 全部断言通过；1 有断言失败。
# ===========================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
FX="${tmp}/fx"
fails=0

ok() { printf 'ok   %s\n' "$*"; }
bad() { printf 'FAIL %s\n' "$*"; fails=$((fails + 1)); }

check()
{
    local name="$1" want="$2" got="$3" out="$4" needle="$5"

    if [ "${got}" != "${want}" ]; then
        bad "${name}（rc=${got}，期望 ${want}）"
        printf '%s\n' "${out}" >&2
        return 0
    fi
    case "${out}" in
    *"${needle}"*) ok "${name}" ;;
    *) bad "${name}（输出缺「${needle}」）"; printf '%s\n' "${out}" >&2 ;;
    esac
}

mkdir -p "${FX}/ci/gates" "${FX}/ci/lib" "${FX}/kernel/scripts/kconfig" \
    "${FX}/bin"
cp "${ROOT}/ci/gates/kernel-build.sh" "${FX}/ci/gates/"
cp "${ROOT}/ci/lib/log.sh" "${FX}/ci/lib/"
for pair in x86_64:x86 arm64:arm64 riscv:riscv loongarch:loongarch; do
    arch="${pair%%:*}"
    kdir="${pair#*:}"
    mkdir -p "${FX}/kernel/arch/${kdir}/configs"
    printf 'CONFIG_SECURITY_AIRY=y\n' \
        >"${FX}/kernel/arch/${kdir}/configs/airy_defconfig"
done

cat >"${FX}/kernel/scripts/kconfig/merge_config.sh" <<'EOF'
#!/usr/bin/env bash
if [ "${KBUILD_MERGE:-ok}" = fail ]; then
    echo 'merge_config: failed' >&2
    exit 1
fi
exit 0
EOF
cat >"${FX}/bin/make" <<'EOF'
#!/usr/bin/env bash
mode="${KBUILD_STUB:-ok}"
target=""
for a in "$@"; do
    case "$a" in
    defconfig | olddefconfig | allnoconfig | allmodconfig | vmlinux | modules)
        target="$a"
        ;;
    esac
done
case "${target}" in
defconfig | olddefconfig | allnoconfig | allmodconfig)
    if [ "${mode}" = fail-config ]; then
        echo 'make: *** config failed' >&2
        exit 2
    fi
    exit 0
    ;;
esac
if [ "${mode}" = fail-build ]; then
    if [ -z "${target}" ] || [ "${target}" = vmlinux ]; then
        echo 'make: *** build failed' >&2
        exit 2
    fi
fi
if [ "${mode}" = fail-modules ] && [ "${target}" = modules ]; then
    echo 'make: *** modules failed' >&2
    exit 2
fi
case "${mode}" in
upstream-warn)
    echo 'drivers/net/foo.c:1:1: warning: upstream warning'
    ;;
airy-warn)
    echo 'security/airy/foo.c:1:1: warning: airy warning'
    ;;
error)
    echo 'kernel/ipc/foo.c:1:1: error: bad'
    ;;
esac
exit 0
EOF
chmod +x "${FX}/kernel/scripts/kconfig/merge_config.sh" "${FX}/bin/make"

run()
{
    PATH="${FX}/bin:${PATH}" GITHUB_ACTIONS='' \
        bash "${FX}/ci/gates/kernel-build.sh" --src "${FX}/kernel" \
        --log "${tmp}/build.log" "$@" 2>&1
}

out="$(run -h)"; rc=$?
check "帮助退 0" 0 "${rc}" "${out}" "用法:"

out="$(run --bogus)"; rc=$?
check "未知参数退 5" 5 "${rc}" "${out}" "未知参数"

out="$(run --arch x86_64 --compiler gcc)"; rc=$?
check "缺 config 退 5" 5 "${rc}" "${out}" "用法:"

out="$(run --config strange --arch x86_64 --compiler gcc)"; rc=$?
check "非法 config 退 5" 5 "${rc}" "${out}" "不支持的 config"

out="$(run --config defconfig --arch mips --compiler gcc)"; rc=$?
check "非法架构退 5" 5 "${rc}" "${out}" "不支持的架构"

out="$(run --config defconfig --arch x86_64 --compiler icc)"; rc=$?
check "非法编译器退 5" 5 "${rc}" "${out}" "不支持的编译器"

out="$(run --config defconfig --arch loongarch --compiler clang)"; rc=$?
check "loongarch+clang 退 5" 5 "${rc}" "${out}" \
    "上游 clang 不支持 loongarch"

out="$(GITHUB_ACTIONS='' bash "${FX}/ci/gates/kernel-build.sh" \
    --config defconfig --arch x86_64 --compiler gcc --src "${tmp}/nope" \
    --log "${tmp}/b.log" 2>&1)"; rc=$?
check "内核树缺席判负" 1 "${rc}" "${out}" "内核源码目录不存在"

out="$(KBUILD_STUB=fail-config run --config defconfig \
    --arch x86_64 --compiler gcc)"; rc=$?
check "配置求解失败判负" 1 "${rc}" "${out}" "defconfig 求解失败"

out="$(KBUILD_STUB=fail-config run --config airy_defconfig \
    --arch x86_64 --compiler gcc)"; rc=$?
check "airy_defconfig 配置失败判负" 1 "${rc}" "${out}" \
    "defconfig 阶段失败"

out="$(KBUILD_MERGE=fail run --config airy_defconfig \
    --arch x86_64 --compiler gcc)"; rc=$?
check "merge_config 失败判负" 1 "${rc}" "${out}" "merge_config 阶段失败"

out="$(KBUILD_STUB=fail-build run --config defconfig \
    --arch x86_64 --compiler gcc)"; rc=$?
check "内核编译失败判负" 1 "${rc}" "${out}" "内核编译失败"

out="$(KBUILD_STUB=fail-modules run --config defconfig \
    --arch x86_64 --compiler gcc)"; rc=$?
check "模块编译失败判负" 1 "${rc}" "${out}" "模块编译失败"

out="$(KBUILD_STUB=fail-build run --config allmodconfig \
    --arch x86_64 --compiler gcc)"; rc=$?
check "allmodconfig vmlinux 失败判负" 1 "${rc}" "${out}" \
    "vmlinux 编译失败"

out="$(KBUILD_STUB=error run --config defconfig \
    --arch x86_64 --compiler gcc)"; rc=$?
check "日志含 error 判负" 1 "${rc}" "${out}" "编译日志出现 error:"

out="$(KBUILD_STUB=airy-warn run --config defconfig \
    --arch x86_64 --compiler gcc)"; rc=$?
check "Airymax 路径告警判负" 1 "${rc}" "${out}" \
    "Airymax 自有代码出现编译告警"

out="$(KBUILD_STUB=upstream-warn run --config defconfig \
    --arch x86_64 --compiler gcc)"; rc=$?
check "上游告警告警放行" 0 "${rc}" "${out}" \
    "存在上游告警，Airymax 路径干净"

out="$(run --config defconfig --arch x86_64 --compiler gcc)"; rc=$?
check "defconfig/x86_64/gcc 通过" 0 "${rc}" "${out}" \
    "通过：defconfig / x86_64 / gcc"

out="$(run --config airy_defconfig --arch arm64 --compiler clang)"; rc=$?
check "airy_defconfig/arm64/clang 通过" 0 "${rc}" "${out}" \
    "通过：airy_defconfig / arm64 / clang"

out="$(run --config allmodconfig --arch riscv --compiler gcc)"; rc=$?
check "allmodconfig/riscv/gcc 通过" 0 "${rc}" "${out}" \
    "通过：allmodconfig / riscv / gcc"
case "${out}" in
*"allmodconfig 只编 vmlinux"*) ok "allmodconfig 走 vmlinux 路径" ;;
*) bad "allmodconfig 未提示只编 vmlinux" ;;
esac

if [ "${fails}" -ne 0 ]; then
    printf 'test_kernel_build: %d 项失败\n' "${fails}" >&2
    exit 1
fi
printf 'test_kernel_build: 全部通过\n'
