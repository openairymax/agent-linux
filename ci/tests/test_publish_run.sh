#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/test_publish_run.sh — ci/gates/publish-run.sh 的归属断言回归
#
# publish_run 填错轮次时，下载步骤只在 release-artifacts-<ver> 上报缺产物；
# 本夹具钉住归属断言的四种结论：放行、工作流不对、制品不在、查询失败，
# 以及参数侧的四种输入错误。
#
# 用法: bash ci/tests/test_publish_run.sh
# 退出码: 0 全部通过；1 有断言失败。
# ===========================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
GATE="${ROOT}/ci/gates/publish-run.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "${TMP}"' EXIT
fails=0

ok() { printf 'ok   %s\n' "$*"; }
bad() { printf 'FAIL %s\n' "$*"; fails=$((fails + 1)); }

mkdir -p "${TMP}/bin"
cat >"${TMP}/bin/gh" <<'EOF'
#!/usr/bin/env bash
[ "$1" = "api" ] || exit 1
shift
args="$*"
[ "${FAKE_QUERY_FAIL:-0}" = 1 ] && exit 1
case "${args}" in
    *"/actions/runs/"*"/artifacts"*) printf '%s\n' ${FAKE_ARTS:-} ;;
    *"/actions/runs/"*) printf '%s' "${FAKE_RUN_JSON:-}" ;;
    *) exit 1 ;;
esac
EOF
chmod +x "${TMP}/bin/gh"

RUN_OK='{"id":42,"name":"release","path":".github/workflows/release.yml"}'
RUN_IMG='{"id":42,"name":"image-build","path":".github/workflows/image-build.yml"}'

check()
{
    local name="$1" want="$2" rc="$3" out="$4" needle="$5"

    if [ "${rc}" != "${want}" ]; then
        bad "${name}（rc=${rc}，期望 ${want}）"
        printf '%s\n' "${out}" >&2
        return
    fi
    case "${out}" in
        *"${needle}"*) ok "${name}" ;;
        *)
            bad "${name}（输出缺「${needle}」）"
            printf '%s\n' "${out}" >&2
            ;;
    esac
}

run()
{
    PATH="${TMP}/bin:${PATH}" bash "${GATE}" --repo openairymax/agent-linux "$@" 2>&1
}

out="$(FAKE_RUN_JSON="${RUN_OK}" FAKE_ARTS='release-artifacts-0.0.5' \
    run --run 42 --artifact release-artifacts-0.0.5)"; rc=$?
check "release 构建轮携目标制品放行" 0 "${rc}" "${out}" "publish_run 归属成立"

out="$(FAKE_RUN_JSON="${RUN_IMG}" FAKE_ARTS='release-artifacts-0.0.5' \
    run --run 42 --artifact release-artifacts-0.0.5)"; rc=$?
check "非 release 构建轮判负" 5 "${rc}" "${out}" "不是 release 构建轮"

out="$(FAKE_RUN_JSON="${RUN_OK}" FAKE_ARTS='release-artifacts-0.0.4' \
    run --run 42 --artifact release-artifacts-0.0.5)"; rc=$?
check "缺目标制品判负" 5 "${rc}" "${out}" "不含制品 release-artifacts-0.0.5"

out="$(FAKE_RUN_JSON="${RUN_OK}" FAKE_ARTS='release-artifacts-0.0.5' \
    FAKE_QUERY_FAIL=1 run --run 42 --artifact release-artifacts-0.0.5)"; rc=$?
check "查询失败按运行错误" 1 "${rc}" "${out}" "读不到运行 42"

out="$(FAKE_RUN_JSON='not-json' FAKE_ARTS='release-artifacts-0.0.5' \
    run --run 42 --artifact release-artifacts-0.0.5)"; rc=$?
check "非法响应按查询失败" 1 "${rc}" "${out}" "不是合法 JSON"

out="$(FAKE_RUN_JSON="${RUN_OK}" FAKE_ARTS='release-artifacts-0.0.5' \
    run --run 42x --artifact release-artifacts-0.0.5)"; rc=$?
check "非数字 run id 判负" 5 "${rc}" "${out}" "必须是数字 run id"

out="$(FAKE_RUN_JSON="${RUN_OK}" FAKE_ARTS='release-artifacts-0.0.5' \
    run --run 42)"; rc=$?
check "缺 --artifact 判负" 5 "${rc}" "${out}" "缺少 --artifact"

out="$(PATH="${TMP}/bin:${PATH}" bash "${GATE}" --repo badrepo --run 42 \
    --artifact x 2>&1)"; rc=$?
check "repo 形态不对判负" 5 "${rc}" "${out}" "须为 owner/name"

out="$(run --run 42 --artifact x --bogus 2>&1)"; rc=$?
check "未知参数判负" 5 "${rc}" "${out}" "未知参数"

out="$(run --run 2>&1)"; rc=$?
check "选项缺取值判负" 5 "${rc}" "${out}" "缺少取值"

if [ "${fails}" -eq 0 ]; then
    printf '== %s passed ==\n' "$(basename "$0")"
fi
exit $(( fails > 0 ? 1 : 0 ))
