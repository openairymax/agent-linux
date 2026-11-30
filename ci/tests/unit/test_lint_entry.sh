#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/unit/test_lint_entry.sh — 门禁入口的参数透传
#
# 钉住的判据：ci/ci.sh lint 的开关必须抵达 ci/lint.sh 的参数解析。
# 入口层若吞掉参数，调用方会以为「已切换检查范围」，实际跑的是全集，
# 而两者的退出码都可能是 0，凭结果无法分辨。
#
# 用一个必然被拒绝的开关做探针：解析器在任何检查启动之前退出 2，
# 因此本夹具不依赖树内容，耗时在毫秒级。
#
# 用法: bash ci/tests/unit/test_lint_entry.sh
# 退出码: 0 透传成立；1 入口吞掉了参数。
# ===========================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd -P)"
out="$(bash "${ROOT}/ci/ci.sh" lint --probe-unknown 2>&1)"
rc=$?

if [ "${rc}" -ne 2 ]; then
    printf 'FAIL 未知开关未抵达参数解析（rc=%s）\n%s\n' "${rc}" "${out}" >&2
    exit 1
fi
if ! printf '%s' "${out}" | grep -q '未知参数'; then
    printf 'FAIL 未知开关的拒绝理由未出现\n%s\n' "${out}" >&2
    exit 1
fi

printf '== %s passed ==\n' "$(basename "$0")"
