#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/test_kernel_deps.sh — ci/gates/kernel-deps.sh 的分支回归
#
# 钉住的判据：
#   负向：缺 --kind、非法 kind/arch/compiler、未知参数均退 5；Debian 路径
#         apt 装完仍缺命令退 1；非 Debian 路径缺命令退 1 并列出缺失项。
#   正向：隔离 PATH 下用假 apt-get 验证装包参数与「工具链就绪」；无
#         apt-get 时全命令就绪输出「跳过安装」且不触发 apt-get；--help 退 0。
#
# 用法: bash ci/tests/test_kernel_deps.sh
# 退出码: 0 全部通过；1 有断言失败。
# ===========================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
FX="${tmp}/fx"
BASH_BIN="$(command -v bash)"
fails=0

ok() { printf 'ok   %s\n' "$*"; }
bad() { printf 'FAIL %s\n' "$*"; fails=$((fails + 1)); }

mkdir -p "${FX}/ci/gates" "${FX}/ci/lib" "${tmp}/sys" "${tmp}/aptbin" \
    "${tmp}/cmds-build" "${tmp}/cmds-build-miss" "${tmp}/cmds-verify" \
    "${tmp}/cmds-verify-miss" "${tmp}/aptsrc"
cp "${ROOT}/ci/gates/kernel-deps.sh" "${FX}/ci/gates/"
cp "${ROOT}/ci/lib/log.sh" "${ROOT}/ci/lib/apt.sh" "${FX}/ci/lib/"

for c in basename dirname mktemp mkdir rm ln timeout grep date cut tr wc cat; do
    ln -s "$(command -v "${c}")" "${tmp}/sys/${c}"
done
cat >"${tmp}/sys/id" <<'EOF'
#!/bin/sh
echo 0
EOF
chmod 755 "${tmp}/sys/id"

cat >"${tmp}/aptbin/apt-get" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >>"${FAKE_APT_LOG}"
exit "${FAKE_APT_RC:-0}"
EOF
chmod 755 "${tmp}/aptbin/apt-get"

for c in make gcc flex bison bc cpio; do
    printf '#!/bin/sh\nexit 0\n' >"${tmp}/cmds-build/${c}"
    chmod 755 "${tmp}/cmds-build/${c}"
    cp "${tmp}/cmds-build/${c}" "${tmp}/cmds-verify/${c}"
done
for c in sparse spatch rsync zstd file kmod vng qemu-system-x86_64 busybox; do
    printf '#!/bin/sh\nexit 0\n' >"${tmp}/cmds-verify/${c}"
    chmod 755 "${tmp}/cmds-verify/${c}"
    cp "${tmp}/cmds-verify/${c}" "${tmp}/cmds-build/${c}" 2>/dev/null || true
done
# 缺失场景：去掉 build 的 flex 与 verify 的 sparse。
for c in make gcc bison bc cpio; do
    printf '#!/bin/sh\nexit 0\n' >"${tmp}/cmds-build-miss/${c}"
    chmod 755 "${tmp}/cmds-build-miss/${c}"
    cp "${tmp}/cmds-build-miss/${c}" "${tmp}/cmds-verify-miss/${c}"
done
for c in spatch rsync zstd file kmod vng qemu-system-x86_64 busybox; do
    printf '#!/bin/sh\nexit 0\n' >"${tmp}/cmds-verify-miss/${c}"
    chmod 755 "${tmp}/cmds-verify-miss/${c}"
done

run()
{
    local path="$1"
    shift
    PATH="${path}" FAKE_APT_LOG="${tmp}/apt.log" APT_SRC_DIR="${tmp}/aptsrc" \
        APT_TRIES=1 APT_TIMEOUT=5 \
        "${BASH_BIN}" "${FX}/ci/gates/kernel-deps.sh" "$@" 2>&1
}

base_path() { printf '%s' "${tmp}/sys:${tmp}/aptbin:$1"; }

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

out="$(run "$(base_path "${tmp}/cmds-build")")"; rc=$?
check "缺 --kind 退 5" 5 "${rc}" "${out}" "--kind 必须是 build 或 verify"

out="$(run "$(base_path "${tmp}/cmds-build")" --kind nope)"; rc=$?
check "非法 kind 退 5" 5 "${rc}" "${out}" "--kind 必须是 build 或 verify"

out="$(run "$(base_path "${tmp}/cmds-build")" --kind build --arch ppc64)"; rc=$?
check "非法 arch 退 5" 5 "${rc}" "${out}" "不支持的架构: ppc64"

out="$(run "$(base_path "${tmp}/cmds-build")" --kind build --compiler msvc)"; rc=$?
check "非法 compiler 退 5" 5 "${rc}" "${out}" "不支持的编译器: msvc"

out="$(run "$(base_path "${tmp}/cmds-build")" --bogus)"; rc=$?
check "未知参数退 5" 5 "${rc}" "${out}" "未知参数: --bogus"

out="$(run "$(base_path "${tmp}/cmds-build")" --help)"; rc=$?
check "--help 退 0" 0 "${rc}" "${out}" "用法: ci/gates/kernel-deps.sh"

rm -f "${tmp}/apt.log"
out="$(run "$(base_path "${tmp}/cmds-build")" --kind build)"; rc=$?
check "Debian build 就绪退 0" 0 "${rc}" "${out}" \
    "工具链就绪（kind=build arch=x86_64 compiler=gcc）"
grep -q 'update -qq' "${tmp}/apt.log" &&
    grep -q 'install -y flex bison libelf-dev libssl-dev bc cpio dwarves' "${tmp}/apt.log" &&
    ok "apt 同步与 build 包清单已钉住" || bad "apt-get 调用不符"

rm -f "${tmp}/apt.log"
out="$(run "$(base_path "${tmp}/cmds-verify")" --kind verify)"; rc=$?
check "Debian verify 就绪退 0" 0 "${rc}" "${out}" \
    "工具链就绪（kind=verify arch=x86_64 compiler=gcc）"
grep -q 'install -y flex bison libelf-dev libssl-dev bc cpio dwarves sparse coccinelle' \
    "${tmp}/apt.log" && ok "verify 包清单已钉住" || bad "verify 装包参数不符"

rm -f "${tmp}/apt.log"
out="$(run "$(base_path "${tmp}/cmds-build-miss")" --kind build)"; rc=$?
check "Debian 装后仍缺命令退 1" 1 "${rc}" "${out}" "安装后仍缺命令: flex"

rm -f "${tmp}/apt.log"
out="$(run "$(base_path "${tmp}/cmds-verify-miss")" --kind verify)"; rc=$?
check "Debian verify 缺命令退 1" 1 "${rc}" "${out}" "安装后仍缺命令: sparse"

rm -f "${tmp}/apt.log"
out="$(run "${tmp}/sys:${tmp}/cmds-build" --kind build)"; rc=$?
check "非 Debian 就绪退 0" 0 "${rc}" "${out}" \
    "工具链已存在（kind=build arch=x86_64 compiler=gcc），跳过安装"
[ ! -s "${tmp}/apt.log" ] && ok "非 Debian 不触发 apt-get" ||
    bad "非 Debian 触发了 apt-get"

out="$(run "${tmp}/sys:${tmp}/cmds-build-miss" --kind build)"; rc=$?
check "非 Debian 缺命令退 1" 1 "${rc}" "${out}" \
    "非 Debian 宿主且缺少命令: flex（请手工安装对应软件包）"

out="$(run "${tmp}/sys:${tmp}/cmds-verify-miss" --kind verify)"; rc=$?
check "非 Debian verify 缺命令退 1" 1 "${rc}" "${out}" \
    "非 Debian 宿主且缺少命令: sparse（请手工安装对应软件包）"

if [ "${fails}" -eq 0 ]; then
    printf '== %s passed ==\n' "$(basename "$0")"
fi
exit $((fails > 0 ? 1 : 0))
