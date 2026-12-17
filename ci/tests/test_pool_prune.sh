#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/test_pool_prune.sh — pool-prune 门禁回归夹具
#
# 钉住的判据：
#   负向：缺 --dir、未知参数、--lock 指向不存在文件均退 5 且报错；无清单时
#         不删任何字节。
#   正向：只删清单未点名的顶层 RPM；清单点名的包、非 RPM 文件与子目录原样
#         保留；默认取池内首份 closure-*.lock，--lock 可显式指定。
#
# 用法: bash ci/tests/test_pool_prune.sh
# 退出码: 0 全部断言通过；1 有断言失败。
# ===========================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
GATE="${ROOT}/ci/gates/pool-prune.sh"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
fails=0

ok() { printf 'ok   %s\n' "$*"; }
bad() { printf 'FAIL %s\n' "$*"; fails=$((fails + 1)); }

run() { bash "${GATE}" "$@" 2>&1; }

check()
{
    local name="$1" want="$2" got="$3" out="$4" needle="$5"

    if [ "${got}" != "${want}" ]; then
        bad "${name}（rc=${got}，期望 ${want}）"
        printf '%s\n' "${out}" >&2
        return
    fi
    if [ -n "${needle}" ] && ! grep -qF <<<"${out}" -- "${needle}"; then
        bad "${name}（输出缺「${needle}」）"
        printf '%s\n' "${out}" >&2
        return
    fi
    ok "${name}"
}

mkpool()
{
    local d="$1"

    rm -rf "${d}"
    mkdir -p "${d}/sub"
    printf 'old' >"${d}/old-1.0-1.x86_64.rpm"
    printf 'cur' >"${d}/cur-2.0-1.x86_64.rpm"
    printf 'deep' >"${d}/sub/deep-1.0-1.x86_64.rpm"
    printf 'mark\n' >"${d}/.seed-complete"
    printf 'key\n' >"${d}/.input-key"
    printf '%s  %s  %s\n' \
        "0000000000000000000000000000000000000000000000000000000000000000" \
        "cur-2.0-1.x86_64.rpm" "cur-2.0-1.x86_64" >"${d}/closure-x.lock"
}

# 负向：缺 --dir
out="$(run)"; rc=$?
check "缺 --dir 退 5" 5 "${rc}" "${out}" "error: --dir 必填"

# 负向：未知参数
out="$(run --bogus)"; rc=$?
check "未知参数退 5" 5 "${rc}" "${out}" "error: 未知参数: --bogus"

# 正向：帮助退 0
out="$(run -h)"; rc=$?
check "帮助退 0" 0 "${rc}" "${out}" "用法:"

# 负向：显式清单不存在
d1="${tmp}/p1"; mkpool "${d1}"
out="$(run --dir "${d1}" --lock "${tmp}/no-such.lock")"; rc=$?
check "清单不存在退 5" 5 "${rc}" "${out}" "error: 清单不存在"

# 负向：无清单不删任何字节
d2="${tmp}/p2"; mkpool "${d2}"
rm -f "${d2}/closure-x.lock"
out="$(run --dir "${d2}")"; rc=$?
check "无清单跳过清理" 0 "${rc}" "${out}" "无闭包清单"
[ -f "${d2}/old-1.0-1.x86_64.rpm" ] &&
    ok "无清单保留旧包" || bad "无清单却删了旧包"

# 负向：池目录不存在时跳过
out="$(run --dir "${tmp}/no-such-dir")"; rc=$?
check "无池目录跳过清理" 0 "${rc}" "${out}" "池目录不存在"

# 正向：默认取池内清单，删旧包留清单点名包与非 RPM 文件
d3="${tmp}/p3"; mkpool "${d3}"
out="$(run --dir "${d3}")"; rc=$?
check "默认清单清理退 0" 0 "${rc}" "${out}" "删除 1 个旧包，保留 1 个"
[ ! -e "${d3}/old-1.0-1.x86_64.rpm" ] &&
    ok "旧包已删" || bad "旧包未删"
for f in cur-2.0-1.x86_64.rpm .seed-complete .input-key closure-x.lock \
    sub/deep-1.0-1.x86_64.rpm; do
    [ -e "${d3}/${f}" ] || bad "误删 ${f}"
done
[ -e "${d3}/sub/deep-1.0-1.x86_64.rpm" ] &&
    ok "点名包与附属文件原样保留" || bad "点名包或附属文件被删"

# 正向：--lock 指向池外清单时以该清单为保留集
d4="${tmp}/p4"; mkpool "${d4}"
lock4="${tmp}/alt.lock"
printf '%s  %s  %s\n' \
    "1111111111111111111111111111111111111111111111111111111111111111" \
    "old-1.0-1.x86_64.rpm" "old-1.0-1.x86_64" >"${lock4}"
out="$(run --dir "${d4}" --lock "${lock4}")"; rc=$?
check "显式清单清理退 0" 0 "${rc}" "${out}" "删除 1 个旧包，保留 1 个"
[ -e "${d4}/old-1.0-1.x86_64.rpm" ] &&
    [ ! -e "${d4}/cur-2.0-1.x86_64.rpm" ] &&
    ok "显式清单决定保留集" || bad "显式清单保留集不符"

if [ "${fails}" -eq 0 ]; then
    printf '== %s passed ==\n' "$(basename "$0")"
fi
exit $((fails > 0 ? 1 : 0))
