#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/test_image_inputs.sh — ci/gates/image-inputs.sh 的互斥判定回归
#
# 探针轮与验收轮对同一份 ISO 提出相反要求：前者按 t 键停在会话选择，后者
# 自动登录。并置时两条腿都会失败，而失败点相隔一次完整装机。判据只允许在
# 组装入口放行一种组合，本文件钉住四个象限与参数错误。
#
# 用法: bash ci/tests/test_image_inputs.sh
# 退出码: 0 全部通过；1 有断言失败。
# ===========================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
GATE="${ROOT}/ci/gates/image-inputs.sh"
fails=0

ok() { printf 'ok   %s\n' "$*"; }
bad() { printf 'FAIL %s\n' "$*"; fails=$((fails + 1)); }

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
    bash "${GATE}" "$@" 2>&1
}

out="$(run --session-probe --acceptance)"; rc=$?
check "两个输入并置判负" 1 "${rc}" "${out}" "互斥"

out="$(run --session-probe)"; rc=$?
check "只开探针轮放行" 0 "${rc}" "${out}" "组装输入组合合法"

out="$(run --acceptance)"; rc=$?
check "只开验收轮放行" 0 "${rc}" "${out}" "组装输入组合合法"

out="$(run)"; rc=$?
check "两个都不开放行" 0 "${rc}" "${out}" "组装输入组合合法"

out="$(run --bogus)"; rc=$?
check "未知参数按参数错误" 5 "${rc}" "${out}" "未知参数"

if [ "${fails}" -eq 0 ]; then
    printf '== %s passed ==\n' "$(basename "$0")"
fi
exit $(( fails > 0 ? 1 : 0 ))
