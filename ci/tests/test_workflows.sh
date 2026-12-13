#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/test_workflows.sh — workflows 门禁回归夹具
#
# 钉住的判据：
#   正向：真实仓库的 workflow 与规则表自洽时，门禁判 0。
#   负向：检查器报出违约（顶层 name 与文件名不一致）时，包装层把结论原样
#         带出并判 1——它只补依赖，不吞判定。
#
# 用法: bash ci/tests/test_workflows.sh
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
        return
    fi
    if [ -n "${needle}" ] && ! printf '%s' "${out}" | grep -qF -- "${needle}"; then
        bad "${name}（输出缺「${needle}」）"
        printf '%s\n' "${out}" >&2
        return
    fi
    ok "${name}"
}

# 正向：真实树自洽
out="$(bash "${ROOT}/ci/gates/workflows.sh" 2>&1)"; rc=$?
check "真实树判 0" 0 "${rc}" "${out}" "检查通过"

# 负向：检查器的判负结论不得被包装层吞掉
seed()
{
    rm -rf "${FX}"
    mkdir -p "${FX}/ci/gates" "${FX}/ci/lib" "${FX}/ci/checks" "${FX}/ci/tests" \
        "${FX}/ci/baseline" "${FX}/.github/workflows"
    cp "${ROOT}/ci/gates/workflows.sh" "${FX}/ci/gates/"
    cp -a "${ROOT}/ci/lib/." "${FX}/ci/lib/"
    cp "${ROOT}/ci/checks/check_workflows.py" "${FX}/ci/checks/"
    cp "${ROOT}/ci/lint.sh" "${ROOT}/ci/ci.sh" "${FX}/ci/"
    cp "${ROOT}/ci/tests/test_workflows.sh" "${FX}/ci/tests/"
    cp "${ROOT}/ci/baseline/gate-owners.tsv" \
        "${ROOT}/ci/baseline/gate-fixtures.tsv" "${FX}/ci/baseline/"
    cp "${ROOT}/.github/workflows/README.md" "${FX}/.github/workflows/"
    printf 'drift-verify.yml 0 1 1\n' >"${FX}/ci/baseline/workflow-budgets.txt"
    printf 'name: other\n' >"${FX}/.github/workflows/drift-verify.yml"
}

run() { bash "${FX}/ci/gates/workflows.sh" 2>&1; }

seed
out="$(run)"; rc=$?
check "检查器判负带出" 1 "${rc}" "${out}" \
    "顶层 name: 为 other，须等于文件名 drift-verify"

if [ "${fails}" -ne 0 ]; then
    printf '%s\n' "== test_workflows.sh failed: ${fails} 项 =="
    exit 1
fi
printf '%s\n' "== test_workflows.sh passed =="
