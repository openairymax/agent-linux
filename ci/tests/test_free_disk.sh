#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/test_free_disk.sh — ci/gates/free-disk.sh 的分支回归
#
# 该门禁契约明示「退出码恒 0；非 CI 直接跳过」，脚本本身不存在 rc=1/5
# 分支。钉住的判据：
#   负向：非 CI 环境必须跳过清理，输出跳过提示且不得出现「清理释放」、
#         不得调用 sudo；缺 ci/lib/host.sh 时门禁非零退出并点名 free_disk。
#   正向：GITHUB_ACTIONS=true 且假 df 两次返回递增可用块数，断言前后差值
#         换算为「清理释放 976 MiB」并调用 sudo 不触碰真实宿主路径。
#
# 用法: bash ci/tests/test_free_disk.sh
# 退出码: 0 全部通过；1 有断言失败。
# ===========================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
FX="${tmp}/fx"
fails=0

ok() { printf 'ok   %s\n' "$*"; }
bad() { printf 'FAIL %s\n' "$*"; fails=$((fails + 1)); }

mkdir -p "${FX}/ci/gates" "${FX}/ci/lib" "${tmp}/bin" "${tmp}/nonci/ci/gates" \
    "${tmp}/nonci/ci/lib"
cp "${ROOT}/ci/gates/free-disk.sh" "${FX}/ci/gates/"
cp "${ROOT}/ci/lib/log.sh" "${ROOT}/ci/lib/host.sh" "${FX}/ci/lib/"
cp "${ROOT}/ci/gates/free-disk.sh" "${tmp}/nonci/ci/gates/"
cp "${ROOT}/ci/lib/log.sh" "${tmp}/nonci/ci/lib/"

cat >"${tmp}/bin/df" <<'EOF'
#!/usr/bin/env bash
if [ "$1" = "-Pk" ]; then
    n="$(cat "${DF_COUNT}" 2>/dev/null || echo 0)"
    n=$((n + 1))
    printf '%s\n' "${n}" >"${DF_COUNT}"
    if [ "${n}" -eq 1 ]; then
        cat <<'OUT'
Filesystem 1024-blocks Used Available Capacity Mounted on
fake 1000000 0 1000000 0% /
OUT
    else
        cat <<'OUT'
Filesystem 1024-blocks Used Available Capacity Mounted on
fake 2000000 0 2000000 0% /
OUT
    fi
    exit 0
fi
cat <<'OUT'
Filesystem Size Used Avail Use% Mounted on
fake 2.0G 0 2.0G 0% /
OUT
EOF
chmod 755 "${tmp}/bin/df"

cat >"${tmp}/bin/sudo" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >>"${SUDO_LOG}"
exit 0
EOF
chmod 755 "${tmp}/bin/sudo"

run()
{
    local gh="$1"
    shift
    PATH="${tmp}/bin:${PATH}" DF_COUNT="${tmp}/df.count" \
        SUDO_LOG="${tmp}/sudo.log" GITHUB_ACTIONS="${gh}" \
        bash "${FX}/ci/gates/free-disk.sh" "$@" 2>&1
}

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

out="$(run "")"; rc=$?
check "非 CI 跳过退 0" 0 "${rc}" "${out}" "非 CI 环境，跳过 runner 磁盘清理"
case "${out}" in
*"清理释放"*) bad "非 CI 不得执行清理" ;;
*) ok "非 CI 未执行清理" ;;
esac
[ ! -e "${tmp}/sudo.log" ] && ok "非 CI 未调用 sudo" || bad "非 CI 调用了 sudo"

rm -f "${tmp}/df.count" "${tmp}/sudo.log"
out="$(run true)"; rc=$?
check "CI 清理退 0" 0 "${rc}" "${out}" "清理释放 976 MiB"
[ "$(cat "${tmp}/df.count")" = "2" ] && ok "前后各取一次可用空间" ||
    bad "df 调用次数不符"
case "${out}" in
*"跳过 runner 磁盘清理"*) bad "CI 环境不应跳过" ;;
*) ok "CI 环境执行了清理分支" ;;
esac

out="$(bash "${tmp}/nonci/ci/gates/free-disk.sh" 2>&1)"; rc=$?
if [ "${rc}" -ne 0 ]; then
    case "${out}" in
    *"free_disk"*) ok "缺 host.sh 前置时非零退出并点名" ;;
    *) bad "缺 host.sh 非零但输出无 free_disk: ${out}" ;;
    esac
else
    bad "缺 host.sh 仍退 0"
fi

if [ "${fails}" -eq 0 ]; then
    printf '== %s passed ==\n' "$(basename "$0")"
fi
exit $((fails > 0 ? 1 : 0))
