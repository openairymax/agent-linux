#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/test_kernel_refbuild.sh — kernel-refbuild 门禁回归夹具
#
# 门禁判据：仅 x86_64、三步配置（defconfig+merge_config+olddefconfig）后
# 12 个 REQUIRED_CONF 精确匹配且 CONFIG_LSM 含 airy、构建日志无 error、自有
# 路径零告警、bzImage 与 vmlinux 存在、readelf 能看到 .BTF 段。夹具用假
# make/merge_config/readelf 与临时内核树驱动每种失败分支，不真实编译。
#
# 用法: bash ci/tests/test_kernel_refbuild.sh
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
cp "${ROOT}/ci/gates/kernel-refbuild.sh" "${FX}/ci/gates/"
cp "${ROOT}/ci/lib/log.sh" "${ROOT}/ci/lib/kernel.sh" "${FX}/ci/lib/"

cat >"${FX}/kernel/scripts/kconfig/merge_config.sh" <<'EOF'
#!/usr/bin/env bash
if [ "${REF_MERGE_MODE:-ok}" = fail ]; then
    echo 'merge_config: failed' >&2
    exit 1
fi
: >.config
exit 0
EOF
cat >"${FX}/bin/make" <<'EOF'
#!/usr/bin/env bash
mode="${REF_MAKE_MODE:-ok}"
target=""
for a in "$@"; do
    case "$a" in
    defconfig | olddefconfig) target="$a" ;;
    esac
done
if [ "${mode}" = fail-defconfig ] && [ "${target}" = defconfig ]; then
    echo 'make: defconfig failed' >&2
    exit 2
fi
if [ "${target}" = defconfig ]; then
    exit 0
fi
if [ "${target}" = olddefconfig ]; then
    cat >.config <<'CFG'
CONFIG_SECURITY=y
CONFIG_SECURITY_LANDLOCK=y
CONFIG_SECURITY_AIRY=y
CONFIG_AIRY_SYSCALL=y
CONFIG_AIRY_COREKERN=y
CONFIG_AIRY_LOG=y
CONFIG_AIRY_IPC=y
CONFIG_AIRY_AGENT_TRACING=y
CONFIG_AIRY_CAP_TABLE_SIZE=1024
CONFIG_IO_URING=y
CONFIG_USER_NS=y
CONFIG_BPF_UNPRIV_DEFAULT_OFF=y
CONFIG_SERIAL_DEV_BUS=y
CONFIG_SURFACE_AGGREGATOR=y
CONFIG_SURFACE_AGGREGATOR_BUS=y
CONFIG_SURFACE_AGGREGATOR_REGISTRY=y
CONFIG_SURFACE_HID=y
CONFIG_HID_MULTITOUCH=y
CONFIG_LSM="landlock,lockdown,yama,integrity,airy"
CFG
    if [ "${mode}" = missing-conf ]; then
        sed -i '/^CONFIG_AIRY_IPC=/d' .config
    fi
    if [ "${mode}" = missing-surface ]; then
        sed -i '/^CONFIG_SURFACE_HID=/d' .config
    fi
    if [ "${mode}" = no-lsm ]; then
        sed -i 's/,airy//' .config
    fi
    exit 0
fi
case "${mode}" in
fail-build)
    echo 'make: *** build failed' >&2
    exit 2
    ;;
error-log)
    echo 'kernel/ipc/foo.c:1:1: error: bad symbol'
    ;;
warn-airy)
    echo 'security/airy/foo.c:1:1: warning: airy warning'
    ;;
warn-upstream)
    echo 'drivers/net/foo.c:1:1: warning: upstream warning'
    ;;
esac
mkdir -p arch/x86/boot
if [ "${mode}" = no-bzimage ]; then
    rm -f arch/x86/boot/bzImage
else
    : >arch/x86/boot/bzImage
fi
if [ "${mode}" = no-vmlinux ]; then
    rm -f vmlinux
else
    : >vmlinux
fi
exit 0
EOF
cat >"${FX}/bin/readelf" <<'EOF'
#!/usr/bin/env bash
if [ "${REF_READELF_MODE:-ok}" = nobtf ]; then
    printf '  [ 1] .text PROGBITS 0000000000000000 000000 000010 00 AX 0 0 16\n'
else
    printf '  [12] .BTF PROGBITS 0000000000000000 001000 000100 00 A 0 0 1\n'
fi
exit 0
EOF
chmod +x "${FX}/kernel/scripts/kconfig/merge_config.sh" \
    "${FX}/bin/make" "${FX}/bin/readelf"

run()
{
    PATH="${FX}/bin:${PATH}" GITHUB_ACTIONS='' \
        bash "${FX}/ci/gates/kernel-refbuild.sh" --src "${FX}/kernel" \
        --log "${tmp}/refbuild.log" "$@" 2>&1
}

out="$(run -h)"; rc=$?
check "帮助退 0" 0 "${rc}" "${out}" "用法:"

out="$(run --bogus)"; rc=$?
check "未知参数退 5" 5 "${rc}" "${out}" "未知参数"

out="$(run --arch arm64)"; rc=$?
check "非 x86_64 退 5" 5 "${rc}" "${out}" "参考构建只支持 x86_64"

out="$(GITHUB_ACTIONS='' bash "${FX}/ci/gates/kernel-refbuild.sh" \
    --src "${tmp}/nope" --log "${tmp}/r.log" 2>&1)"; rc=$?
check "内核树缺席判负" 1 "${rc}" "${out}" "内核源码目录不存在"

out="$(REF_MAKE_MODE=fail-defconfig run)"; rc=$?
check "defconfig 失败判负" 1 "${rc}" "${out}" "defconfig 阶段失败"

out="$(REF_MERGE_MODE=fail run)"; rc=$?
check "merge_config 失败判负" 1 "${rc}" "${out}" "merge_config 阶段失败"

out="$(REF_MAKE_MODE=missing-conf run)"; rc=$?
check "必备 CONFIG 缺失判负" 1 "${rc}" "${out}" \
    "airy_defconfig 输出缺少 CONFIG_AIRY_IPC"

out="$(REF_MAKE_MODE=missing-surface run)"; rc=$?
check "Surface HID 链路缺失判负" 1 "${rc}" "${out}" \
    "x86_64 airy_defconfig 输出缺少 CONFIG_SURFACE_HID"

out="$(REF_MAKE_MODE=no-lsm run)"; rc=$?
check "CONFIG_LSM 缺 airy 判负" 1 "${rc}" "${out}" \
    "CONFIG_LSM 不含 airy"

out="$(REF_MAKE_MODE=fail-build run)"; rc=$?
check "编译失败判负" 1 "${rc}" "${out}" "内核编译失败"

out="$(REF_MAKE_MODE=error-log run)"; rc=$?
check "日志含 error 判负" 1 "${rc}" "${out}" "编译日志出现 error:"

out="$(REF_MAKE_MODE=warn-airy run)"; rc=$?
check "自有路径告警判负" 1 "${rc}" "${out}" \
    "Airymax 自有代码出现编译告警"

out="$(REF_MAKE_MODE=no-bzimage run)"; rc=$?
check "缺 bzImage 判负" 1 "${rc}" "${out}" "缺少 arch/x86/boot/bzImage"

out="$(REF_MAKE_MODE=no-vmlinux run)"; rc=$?
check "缺 vmlinux 判负" 1 "${rc}" "${out}" "缺少 vmlinux"

out="$(REF_READELF_MODE=nobtf run)"; rc=$?
check "vmlinux 缺 .BTF 判负" 1 "${rc}" "${out}" "vmlinux 缺少 .BTF 段"

out="$(REF_MAKE_MODE=warn-upstream run)"; rc=$?
check "上游告警告警放行" 0 "${rc}" "${out}" "存在上游告警，Airymax 路径干净"

out="$(run --arch x86_64)"; rc=$?
check "合规参考构建通过" 0 "${rc}" "${out}" \
    "产物就绪: bzImage + vmlinux(.BTF)"

if [ "${fails}" -ne 0 ]; then
    printf 'test_kernel_refbuild: %d 项失败\n' "${fails}" >&2
    exit 1
fi
printf 'test_kernel_refbuild: 全部通过\n'
