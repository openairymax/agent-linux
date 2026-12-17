#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/gates/cache-prune.sh — 清理 Actions 缓存中同前缀的旧代条目
#
# 用法: ci/gates/cache-prune.sh --repo OWNER/NAME --prefix PREFIX
#                              [--keep KEY] [--api URL]
#
# 缓存条目不可变，池内容摘要一变就落到新键上，旧代条目并不会因为新键
# 保存而退场。仓库缓存合计 10 GiB 配额：旧代闭包池（清理前 x86_64 一份
# 4.36 GiB）叠在介质与工具链缓存之上，越限后由 LRU 决定去留，被逐出的
# 可能恰是刚恢复过的 1.6 GiB 介质缓存，下一轮重新下载耗 35 分钟
# （run 49910554333）。pool-prune 让新代变小，本门禁负责让旧代离场。
#
# 只删 ``--prefix`` 开头且不等于 ``--keep`` 的条目：调用方把前缀收窄到
# 「架构 + 闭包定义摘要」，另一架构与介质、工具链缓存不会被误删；``--keep``
# 是即将保存的新键，列表里通常还不存在。列表按 API 分页取全，单页上限
# 100 条——页数按 total_count 推，不能只看第一页就收工。
#
# 令牌经环境变量 GH_TOKEN 进入，不出现在命令行与日志。删除失败即判负，
# 由调用方决定是否容忍：静默吞错会让配额问题换个轮次再次爆发。
#
# 退出码: 0 正常（含无匹配条目的跳过路径）；5 参数、令牌或接口失败。
# ===========================================================================
set -uo pipefail

readonly EINVAL=5
readonly PER_PAGE=100

REPO=""
PREFIX=""
KEEP=""
API="${GITHUB_API_URL:-https://api.github.com}"
WORK=""

usage()
{
    cat <<'EOF'
用法: ci/gates/cache-prune.sh --repo OWNER/NAME --prefix PREFIX [--keep KEY] [--api URL]

  --repo OWNER/NAME 仓库（必填）
  --prefix PREFIX   待清理缓存键的前缀（必填）
  --keep KEY        保留的缓存键，通常为即将保存的新键
  --api URL         GitHub API 根；缺省取 GITHUB_API_URL 或公网端点
EOF
}

api_get()
{
    local url="$1" out="$2"

    curl -sSL -o "${out}" -w '%{http_code}' \
        -H "Authorization: Bearer ${GH_TOKEN}" \
        -H 'Accept: application/vnd.github+json' \
        -H 'X-GitHub-Api-Version: 2022-11-28' \
        "${url}"
}

api_del()
{
    local url="$1"

    curl -sS -X DELETE -o /dev/null -w '%{http_code}' \
        -H "Authorization: Bearer ${GH_TOKEN}" \
        -H 'Accept: application/vnd.github+json' \
        -H 'X-GitHub-Api-Version: 2022-11-28' \
        "${url}"
}

total_of()
{
    python3 - "$1" <<'PY'
import json
import sys

with open(sys.argv[1], encoding="utf-8") as fh:
    print(json.load(fh).get("total_count", 0))
PY
}

match_ids()
{
    python3 - "$1" "${PREFIX}" "${KEEP}" <<'PY'
import json
import sys

with open(sys.argv[1], encoding="utf-8") as fh:
    data = json.load(fh)
prefix, keep = sys.argv[2], sys.argv[3]
for item in data.get("actions_caches", []):
    key = item.get("key", "")
    if key.startswith(prefix) and key != keep:
        print(f"{item.get('id')}\t{key}\t{item.get('size_in_bytes', 0)}")
PY
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --repo) REPO="${2:-}"; shift 2 ;;
        --prefix) PREFIX="${2:-}"; shift 2 ;;
        --keep) KEEP="${2:-}"; shift 2 ;;
        --api) API="${2:-}"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) printf 'error: 未知参数: %s\n' "$1" >&2; exit "${EINVAL}" ;;
    esac
done

[ -n "${REPO}" ] || { printf 'error: --repo 必填\n' >&2; exit "${EINVAL}"; }
[ -n "${PREFIX}" ] || { printf 'error: --prefix 必填\n' >&2; exit "${EINVAL}"; }
[ -n "${GH_TOKEN:-}" ] || {
    printf 'error: 缺少 GH_TOKEN，无法访问 Actions 缓存接口\n' >&2
    exit "${EINVAL}"
}

WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT
ids="${WORK}/ids.tsv"
: >"${ids}"

page=1
total=-1
while :; do
    out="${WORK}/page-${page}.json"
    code="$(api_get \
        "${API}/repos/${REPO}/actions/caches?per_page=${PER_PAGE}&page=${page}" \
        "${out}")"
    if [ "${code}" != "200" ]; then
        printf 'error: 读取缓存列表失败: HTTP %s\n' "${code}" >&2
        exit "${EINVAL}"
    fi
    [ "${total}" -ge 0 ] || total="$(total_of "${out}")"
    match_ids "${out}" >>"${ids}"
    page=$((page + 1))
    [ $(((page - 1) * PER_PAGE)) -lt "${total}" ] || break
done

removed=0
freed=0
while IFS=$'\t' read -r id key size; do
    [ -n "${id}" ] || continue
    code="$(api_del "${API}/repos/${REPO}/actions/caches/${id}")"
    if [ "${code}" != "204" ] && [ "${code}" != "200" ]; then
        printf 'error: 删除缓存失败: id=%s key=%s HTTP %s\n' \
            "${id}" "${key}" "${code}" >&2
        exit "${EINVAL}"
    fi
    removed=$((removed + 1))
    freed=$((freed + ${size:-0}))
    printf '删除旧缓存: %s\n' "${key}"
done <"${ids}"

if [ "${removed}" -eq 0 ]; then
    printf '缓存清理: 前缀 %s 下无旧条目\n' "${PREFIX}"
else
    printf '缓存清理: 删除 %d 个旧条目，释放 %d 字节（保留 %s）\n' \
        "${removed}" "${freed}" "${KEEP:-无}"
fi
exit 0
