#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/gates/gate-evidence.sh — 门禁证据的取件与核验
#
# 用法: ci/ci.sh gate-evidence --tag TAG [--sha SHA] [--run ID]
#                              [--repo OWNER/NAME] [--out DIR] [--api URL]
#
# 逐门日志是发行证据的本体，但它以 CI 制品形式存在，制品有保留期：过了
# 保留期，发布页背后的「这一版当时跑过十门」就只剩一句声明。本门禁把
# 一次成功轮次的制品取回来，按 summary.tsv 与逐门 gate.log 逐条核验，
# 再连同出处（仓库、提交、运行号、制品号）落到一个可直接入库的目录。
#
# 只认一次运行：不跨轮拼接。十门必须在同一轮、同一提交上跑完，否则
# 「全集通过」只是把不同时间点的绿拼在一起。--run 用于指定历史轮次，
# 缺省取该提交最近一次成功的 gate-set-verify。
#
# 判据：十个编号各有非空 gate.log；summary.tsv 恰有十行且编号齐备；
# 每行 rc 与 verdict 对应（0=通过，3=不适用）；出现 1 或环境失败即判负。
#
# 退出码: 0 证据齐备；1 证据不齐或判定不符；5 参数、令牌或接口失败。
# ===========================================================================
set -uo pipefail

readonly EINVAL=5
# shellcheck source=../lib/log.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../lib" && pwd -P)/log.sh"

SELF="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
REPO="${GITHUB_REPOSITORY:-}"
TAG=""
SHA=""
RUN=""
OUT=""
API="${GITHUB_API_URL:-https://api.github.com}"
WF="gate-set-verify.yml"
ART="gate-set-evidence"

usage()
{
    sed -n '/^# 用法:/,/^# 退出码:/p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

# ids —— 门禁编号从 gate-set.sh 的声明读，不另写一份：两处各列一遍，
# 新增一门时必有一处漏改，而漏改的那处恰好负责判「缺件」。
ids()
{
    sed -n 's/^readonly IDS=(\(.*\))$/\1/p' "${SELF}/gates/gate-set.sh"
}

# api URL OUT —— 只读接口，返回 HTTP 码。令牌只经环境变量进入，不进日志。
api()
{
    local url="$1" out="$2" auth=()

    [ -n "${TOKEN:-}" ] && auth=(-H "Authorization: Bearer ${TOKEN}")
    curl -sSL -o "${out}" -w '%{http_code}' \
        ${auth[@]+"${auth[@]}"} \
        -H 'Accept: application/vnd.github+json' \
        -H 'X-GitHub-Api-Version: 2022-11-28' \
        "${url}"
}

# field FILE PYEXPR —— 在一份 JSON 上取一个值；解析失败输出空串。
field()
{
    python3 - "$1" "$2" <<'PY'
import json
import sys

with open(sys.argv[1], encoding="utf-8") as fh:
    node = json.load(fh)
for key in sys.argv[2].split("."):
    if isinstance(node, list):
        node = node[int(key)]
    else:
        node = node[key]
print("" if node is None else node)
PY
}

# pick_run DIR —— 输出该提交最近一次成功的运行号；没有则输出空串。
pick_run()
{
    local out="$1/runs.json" code id

    code="$(api "${API}/repos/${REPO}/actions/workflows/${WF}/runs?head_sha=${SHA}&status=success&per_page=100" "${out}")"
    [ "${code}" = "200" ] || { err "读取运行列表失败: HTTP ${code}"; return 1; }
    id="$(field "${out}" workflow_runs.0.id 2>/dev/null)" || id=""
    printf '%s\n' "${id}"
}

# art_pick DIR I RID —— 匹配第 I 个制品：命中时输出编号并返回 0；
# 名称不匹配返回 1；已过保留期则告警并返回 2。
art_pick()
{
    local dir="$1" i="$2" rid="$3" out="$1/artifacts.json" name exp

    name="$(field "${out}" "artifacts.${i}.name" 2>/dev/null)" || return 1
    [ "${name}" = "${ART}" ] || return 1
    exp="$(field "${out}" "artifacts.${i}.expired" 2>/dev/null)" || exp="False"
    if [ "${exp}" = "True" ]; then
        err "制品 ${ART} 已过保留期（运行 ${rid}）"
        return 2
    fi
    field "${out}" "artifacts.${i}.id"
}

# pick_art DIR RUNID —— 输出该运行的制品号；缺件或已过期输出空串。
pick_art()
{
    local dir="$1" rid="$2" out="$1/artifacts.json" code n i

    code="$(api "${API}/repos/${REPO}/actions/runs/${rid}/artifacts?per_page=100" "${out}")"
    [ "${code}" = "200" ] || { err "读取制品列表失败: HTTP ${code}"; return 1; }
    n="$(field "${out}" total_count 2>/dev/null)" || n=0
    for ((i = 0; i < n; i++)); do
        art_pick "${dir}" "${i}" "${rid}"
        case $? in
            0|2) return 0 ;;
        esac
    done
    err "运行 ${rid} 没有 ${ART} 制品"
    return 0
}

# unzip_file ZIP DIR —— 制品是 zip；用标准库解，不引入额外依赖。
#
# 制品来自网络，条目名由上传侧决定：`../` 或绝对路径的条目会把文件写到目标
# 目录之外。解包前逐条归一化，凡落在目标目录之外的条目直接判失败——证据目录
# 是入库材料，混入目录外写入等于污染。
unzip_file()
{
    python3 - "$1" "$2" <<'PY'
import os
import sys
import zipfile

dest = os.path.realpath(sys.argv[2])
with zipfile.ZipFile(sys.argv[1]) as zf:
    for name in zf.namelist():
        target = os.path.realpath(os.path.join(dest, name))
        if target != dest and not target.startswith(dest + os.sep):
            sys.exit(f"制品条目不合法: {name}")
    zf.extractall(dest)
PY
}

# logs_ok DIR —— 十门各有一份非空 gate.log；空日志与没跑等价。
logs_ok()
{
    local dir="$1" id bad=0

    for id in $(ids); do
        [ -s "${dir}/${id}/gate.log" ] && continue
        err "${id}: 缺 gate.log"
        bad=1
    done
    return "${bad}"
}

# rows_ok DIR —— 摘要行数必须等于门数，缺行即缺证据。
rows_ok()
{
    local dir="$1" want got

    want="$(ids | wc -w)"
    got="$(awk -F '\t' 'NR > 1 && NF >= 4 { n++ } END { print n + 0 }' \
        "${dir}/summary.tsv")"
    [ "${got}" -eq "${want}" ] && return 0
    err "summary.tsv 应为 ${want} 行，实得 ${got}"
    return 1
}

# verdicts_ok DIR —— 判定只允许通过与不适用：判负或环境失败都要让复核者
# 看见，不能被一份「齐备」的目录掩盖。
verdicts_ok()
{
    local dir="$1" id rc verdict bad=0

    while IFS=$'\t' read -r id _ rc verdict; do
        case "${id}" in '#'*|'') continue ;; esac
        case "${rc}:${verdict}" in
            0:通过|3:不适用) ;;
            *) err "${id}: rc=${rc} verdict=${verdict}"; bad=1 ;;
        esac
    done <"${dir}/summary.tsv"
    return "${bad}"
}

# check DIR —— 逐条核验，返回 0 齐备 / 1 不齐备。
check()
{
    local dir="$1"

    [ -f "${dir}/summary.tsv" ] || { err "缺 summary.tsv"; return 1; }
    rows_ok "${dir}" || return 1
    logs_ok "${dir}" || return 1
    verdicts_ok "${dir}"
}

# prov DIR —— 出处落盘：复核者据此回到原始轮次，而不是相信一份转述。
prov()
{
    local dir="$1"

    cat >"${dir}/provenance.txt" <<EOF
repo: ${REPO}
tag: ${TAG}
sha: ${SHA}
run: ${RUN}
artifact: ${ART}/${ARTID}
workflow: ${API}/repos/${REPO}/actions/runs/${RUN}
fetched: $(date -u +%Y-%m-%dT%H:%M:%SZ)
EOF
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --tag)  TAG="${2:-}"; shift 2 ;;
        --sha)  SHA="${2:-}"; shift 2 ;;
        --run)  RUN="${2:-}"; shift 2 ;;
        --repo) REPO="${2:-}"; shift 2 ;;
        --out)  OUT="${2:-}"; shift 2 ;;
        --api)  API="${2:-}"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) err "未知参数: $1"; exit "${EINVAL}" ;;
    esac
done

[ -n "${TAG}" ] || { err "缺少 --tag"; exit "${EINVAL}"; }
[ -n "${OUT}" ] || { err "缺少 --out"; exit "${EINVAL}"; }
need_cmd curl python3
[ -n "${REPO}" ] || { err "缺少 --repo（或 GITHUB_REPOSITORY）"; exit "${EINVAL}" ; }
TOKEN="${GITHUB_TOKEN:-${GH_TOKEN:-}}"
[ -n "${TOKEN}" ] || { err "缺少 GITHUB_TOKEN 或 GH_TOKEN"; exit "${EINVAL}"; }
if [ -z "${SHA}" ]; then
    SHA="$(git rev-parse HEAD 2>/dev/null)" || { err "无 --sha 且不在仓库内"; exit "${EINVAL}"; }
fi
[ "$(ids | wc -w)" -gt 0 ] || { err "读不到 gate-set.sh 的门禁编号"; exit "${EINVAL}"; }

work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT

if [ -z "${RUN}" ]; then
    RUN="$(pick_run "${work}")" || exit "${EINVAL}"
    [ -n "${RUN}" ] || { err "提交 ${SHA:0:12} 没有成功的 ${WF} 运行"; exit "${EINVAL}"; }
else
    code="$(api "${API}/repos/${REPO}/actions/runs/${RUN}" "${work}/run.json")"
    [ "${code}" = "200" ] || { err "读取运行 ${RUN} 失败: HTTP ${code}"; exit "${EINVAL}"; }
    got="$(field "${work}/run.json" head_sha)"
    [ "${got}" = "${SHA}" ] || { err "运行 ${RUN} 的提交是 ${got}，与 --sha 不同"; exit "${EINVAL}"; }
    concl="$(field "${work}/run.json" conclusion)"
    [ "${concl}" = "success" ] || { err "运行 ${RUN} 结论是 ${concl}"; exit 1; }
fi

ARTID="$(pick_art "${work}" "${RUN}")" || exit "${EINVAL}"
[ -n "${ARTID}" ] || exit 1
code="$(api "${API}/repos/${REPO}/actions/artifacts/${ARTID}/zip" "${work}/a.zip")"
[ "${code}" = "200" ] || { err "下载制品 ${ARTID} 失败: HTTP ${code}"; exit "${EINVAL}"; }
mkdir -p "${OUT}" || { err "无法创建输出目录: ${OUT}"; exit "${EINVAL}"; }
unzip_file "${work}/a.zip" "${OUT}" || { err "解包制品失败"; exit 1; }

check "${OUT}" || { err "门禁证据不齐备（${TAG}）"; exit 1; }
prov "${OUT}"
say "门禁证据齐备（${TAG}，运行 ${RUN}）：$(ids | wc -w) 门，落于 ${OUT}"
