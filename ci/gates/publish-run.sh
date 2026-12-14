#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/gates/publish-run.sh — 发布轮 publish_run 的归属断言
#
# 用法: ci/gates/publish-run.sh --repo <owner/name> --run <run-id> --artifact <name>
#
# release.yml 的发布作业按 publish_run 取上游制品。release-mode 只判形状
# （数字、只由手动派发提供），不核对它指向哪条流水线：填错轮次时下载步骤
# 在 release-artifacts-<ver> 上以 404 停住，失败信息只说缺产物，根因却在
# 派发输入。故在下载之前核对运行名与制品名，不成立按输入错误退 5。
#
# 退出码: 0 归属成立；1 查询失败；5 参数错误或归属不成立。
# ===========================================================================
set -uo pipefail

readonly EINVAL=5
readonly WF_NAME='release'
readonly WF_PATH='.github/workflows/release.yml'
# shellcheck source=../lib/log.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../lib" && pwd -P)/log.sh"

REPO=''
RUN=''
ART=''

usage()
{
    echo "用法: ci/gates/publish-run.sh --repo <owner/name> --run <run-id> --artifact <name>"
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        -h|--help) usage; exit 0 ;;
        --repo|--run|--artifact)
            [ "$#" -ge 2 ] || { err "选项 $1 缺少取值"; exit "${EINVAL}"; }
            ;;
        *) err "未知参数: $1"; exit "${EINVAL}" ;;
    esac
    case "$1" in
        --repo)     REPO="$2"; shift 2 ;;
        --run)      RUN="$2"; shift 2 ;;
        --artifact) ART="$2"; shift 2 ;;
    esac
done

[ -n "${REPO}" ] || { err "缺少 --repo"; exit "${EINVAL}"; }
[ -n "${ART}" ] || { err "缺少 --artifact"; exit "${EINVAL}"; }
case "${REPO}" in
    */*) ;;
    *) err "--repo 须为 owner/name: ${REPO}"; exit "${EINVAL}" ;;
esac
case "${RUN}" in
    '') err "缺少 --run"; exit "${EINVAL}" ;;
    *[!0-9]*) err "--run 必须是数字 run id: ${RUN}"; exit "${EINVAL}" ;;
esac

need_cmd gh
need_cmd python3

check_run()
{
    local meta out rc

    meta="$(gh api "repos/${REPO}/actions/runs/${RUN}" 2>/dev/null)" ||
        die "读不到运行 ${RUN}（${REPO}）"
    out="$(printf '%s' "${meta}" | python3 -c '
import json, sys

try:
    run = json.load(sys.stdin)
except ValueError:
    sys.exit("运行响应不是合法 JSON")

name = run.get("name", "")
path = run.get("path", "")
if name != sys.argv[1] or path != sys.argv[2]:
    print("publish_run=%s 不是 release 构建轮（name=%s path=%s）"
          % (run.get("id", "?"), name, path), file=sys.stderr)
    sys.exit(5)
print("运行归属 name=%s path=%s" % (name, path))
' "${WF_NAME}" "${WF_PATH}")"
    rc=$?
    [ "${rc}" -eq 0 ] || exit "${rc}"
    say "${out}"
}

check_art()
{
    local names

    names="$(gh api --paginate "repos/${REPO}/actions/runs/${RUN}/artifacts?per_page=100" \
        --jq '.artifacts[].name' 2>/dev/null)" ||
        die "读不到运行 ${RUN} 的制品清单（${REPO}）"
    printf '%s\n' "${names}" | grep -qxF "${ART}" ||
        {
            err "运行 ${RUN} 不含制品 ${ART}：publish_run 须指向产出该制品的 release 构建轮"
            exit "${EINVAL}"
        }
    say "制品存在: ${ART}"
}

check_run
check_art
say "publish_run 归属成立（run=${RUN}）"
