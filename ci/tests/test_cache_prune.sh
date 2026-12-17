#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/test_cache_prune.sh — cache-prune 门禁回归夹具
#
# 钉住的判据：
#   负向：缺 --repo / --prefix、未知参数、缺 GH_TOKEN、列表接口失败、
#         删除接口失败均退 5 且报错。
#   正向：只删前缀匹配且不等于 --keep 的条目，其他架构/其他前缀/保留键
#         不动；无匹配时退 0 且不发 DELETE；列表跨页时两页都扫到。
#
# 用法: bash ci/tests/test_cache_prune.sh
# 退出码: 0 全部断言通过；1 有断言失败。
# ===========================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
GATE="${ROOT}/ci/gates/cache-prune.sh"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
fails=0

ok() { printf 'ok   %s\n' "$*"; }
bad() { printf 'FAIL %s\n' "$*"; fails=$((fails + 1)); }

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

fake="${tmp}/bin"
mkdir -p "${fake}"
cat >"${fake}/curl" <<'EOF'
#!/usr/bin/env bash
out=""
method="GET"
url=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        -o) out="$2"; shift 2 ;;
        -w|-X) [ "$1" = "-X" ] && method="${2:-}"; shift 2 ;;
        -H|--header) shift 2 ;;
        -sSL|-sS|-s|-L) shift ;;
        *) url="$1"; shift ;;
    esac
done
[ -n "${FAKE_CURL_LOG:-}" ] && printf '%s %s\n' "${method}" "${url}" \
    >>"${FAKE_CURL_LOG}"
if [ "${method}" = "DELETE" ]; then
    [ -n "${FAKE_DEL_FAIL:-}" ] && printf 500 || printf 204
    exit 0
fi
[ -n "${FAKE_GET_FAIL:-}" ] && { printf 403; exit 0; }
page="${url##*page=}"
page="${page%%&*}"
src="${FAKE_DIR}/page${page}.json"
if [ -f "${src}" ]; then
    [ -n "${out}" ] && cp "${src}" "${out}"
    printf 200
else
    printf 404
fi
EOF
chmod +x "${fake}/curl"

# 负向：缺 --repo
out="$(PATH="${fake}:${PATH}" GH_TOKEN=x bash "${GATE}" --prefix p 2>&1)"; rc=$?
check "缺 --repo 退 5" 5 "${rc}" "${out}" "error: --repo 必填"

# 负向：缺 --prefix
out="$(PATH="${fake}:${PATH}" GH_TOKEN=x bash "${GATE}" --repo o/r 2>&1)"; rc=$?
check "缺 --prefix 退 5" 5 "${rc}" "${out}" "error: --prefix 必填"

# 负向：未知参数
out="$(PATH="${fake}:${PATH}" GH_TOKEN=x bash "${GATE}" --bogus 2>&1)"; rc=$?
check "未知参数退 5" 5 "${rc}" "${out}" "error: 未知参数: --bogus"

# 负向：缺令牌
out="$(env -u GH_TOKEN PATH="${fake}:${PATH}" bash "${GATE}" \
    --repo o/r --prefix p 2>&1)"; rc=$?
check "缺 GH_TOKEN 退 5" 5 "${rc}" "${out}" "error: 缺少 GH_TOKEN"

# 正向：帮助退 0
out="$(bash "${GATE}" -h 2>&1)"; rc=$?
check "帮助退 0" 0 "${rc}" "${out}" "用法:"

d1="${tmp}/d1"
mkdir -p "${d1}"
cat >"${d1}/page1.json" <<'EOF'
{"total_count": 4, "actions_caches": [
  {"id": 11, "key": "closure-x86_64-d1-aaa", "size_in_bytes": 100},
  {"id": 12, "key": "closure-x86_64-d1-bbb", "size_in_bytes": 200},
  {"id": 13, "key": "closure-aarch64-d1-ccc", "size_in_bytes": 300},
  {"id": 14, "key": "oe-media-x86_64-xyz", "size_in_bytes": 400}
]}
EOF
log="${tmp}/log1"
out="$(PATH="${fake}:${PATH}" GH_TOKEN=tok FAKE_DIR="${d1}" \
    FAKE_CURL_LOG="${log}" bash "${GATE}" --api https://api.test \
    --repo o/r --prefix closure-x86_64-d1- --keep closure-x86_64-d1-bbb 2>&1)"
rc=$?
check "前缀过滤删旧代" 0 "${rc}" "${out}" "删除 1 个旧条目"
if [ "$(grep -c '^DELETE ' "${log}")" -eq 1 ] &&
    grep -q '^DELETE https://api.test/repos/o/r/actions/caches/11$' "${log}"; then
    ok "只删匹配且非保留键的条目"
else
    bad "删除集合不符"
fi

# 正向：不带 --keep 时前缀内全部删除
log2="${tmp}/log2"
out="$(PATH="${fake}:${PATH}" GH_TOKEN=tok FAKE_DIR="${d1}" \
    FAKE_CURL_LOG="${log2}" bash "${GATE}" --api https://api.test \
    --repo o/r --prefix closure-x86_64-d1- 2>&1)"
rc=$?
check "无保留键删全部匹配" 0 "${rc}" "${out}" "删除 2 个旧条目"
if grep -q 'actions/caches/11$' "${log2}" &&
    grep -q 'actions/caches/12$' "${log2}"; then
    ok "同前缀两条均已删除"
else
    bad "无 keep 时删除集合不符"
fi

# 正向：无匹配时退 0 且不发 DELETE
log3="${tmp}/log3"
out="$(PATH="${fake}:${PATH}" GH_TOKEN=tok FAKE_DIR="${d1}" \
    FAKE_CURL_LOG="${log3}" bash "${GATE}" --api https://api.test \
    --repo o/r --prefix closure-riscv64- 2>&1)"
rc=$?
check "无匹配退 0" 0 "${rc}" "${out}" "无旧条目"
if grep -q '^DELETE ' "${log3}"; then
    bad "无匹配仍发了 DELETE"
else
    ok "无匹配不发 DELETE"
fi

# 负向：列表接口失败
out="$(PATH="${fake}:${PATH}" GH_TOKEN=tok FAKE_DIR="${d1}" \
    FAKE_GET_FAIL=1 bash "${GATE}" --api https://api.test \
    --repo o/r --prefix closure-x86_64- 2>&1)"
rc=$?
check "列表失败退 5" 5 "${rc}" "${out}" "读取缓存列表失败"

# 负向：删除接口失败
out="$(PATH="${fake}:${PATH}" GH_TOKEN=tok FAKE_DIR="${d1}" \
    FAKE_DEL_FAIL=1 bash "${GATE}" --api https://api.test \
    --repo o/r --prefix closure-x86_64- 2>&1)"
rc=$?
check "删除失败退 5" 5 "${rc}" "${out}" "删除缓存失败"

# 正向：跨页扫描，第二页的匹配条目同样删除
d2="${tmp}/d2"
mkdir -p "${d2}"
python3 - "${d2}" <<'PY'
import json
import sys

root = sys.argv[1]
items = [{"id": 1000 + i, "key": f"other-{i}", "size_in_bytes": 1}
         for i in range(100)]
with open(f"{root}/page1.json", "w", encoding="utf-8") as fh:
    json.dump({"total_count": 101, "actions_caches": items}, fh)
open(f"{root}/page2.json", "w", encoding="utf-8").write(
    json.dumps({"total_count": 101, "actions_caches": [
        {"id": 99, "key": "closure-x86_64-d2-zzz", "size_in_bytes": 50}]}))
PY
log4="${tmp}/log4"
out="$(PATH="${fake}:${PATH}" GH_TOKEN=tok FAKE_DIR="${d2}" \
    FAKE_CURL_LOG="${log4}" bash "${GATE}" --api https://api.test \
    --repo o/r --prefix closure-x86_64-d2- --keep closure-x86_64-d2-new 2>&1)"
rc=$?
check "跨页扫描退 0" 0 "${rc}" "${out}" "删除 1 个旧条目"
if grep -q 'page=1' "${log4}" && grep -q 'page=2' "${log4}" &&
    grep -q 'actions/caches/99$' "${log4}"; then
    ok "第二页条目被删除"
else
    bad "未扫描第二页"
fi

if [ "${fails}" -eq 0 ]; then
    printf '== %s passed ==\n' "$(basename "$0")"
fi
exit $((fails > 0 ? 1 : 0))
