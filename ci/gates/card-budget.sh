#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/gates/card-budget.sh — 单卡行数预算对账（QG-04）
#
# 施工图纸把每张卡定为净新增 50 行，并要求「一张卡 = 一次提交」。门禁把
# 指定提交（或范围）的增删行数与声明值比对，偏差超过 ±20% 或越过 300 行
# 单卡上限即判负。判定对象由调用方给出：只有作者知道哪一次提交算一张卡，
# 因此未给 --commit／--range 时按「不适用」收场并打印原因。
#
# 判定本体在 ci/checks/card_budget.py；负例由 test_card_budget.sh 用临时
# 仓库夹具覆盖，随 lint 的回归组一起跑。
#
# 用法: ci/gates/card-budget.sh [--commit REV | --range A..B] [--declared N] [--cap N] [--tolerance PCT] [--root DIR]
# 退出码: 0 全部在预算内；1 有越界；3 未指定判定对象或无可判提交；5 参数或仓库不满足。
# ===========================================================================
set -uo pipefail

LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")/../lib" && pwd -P)"
# shellcheck source=../lib/log.sh
. "${LIB}/log.sh"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"

need_file "${ROOT}/ci/checks/card_budget.py" 检查器
need_cmd python3 git
python3 "${ROOT}/ci/checks/card_budget.py" --root "${ROOT}" "$@"
rc=$?
case "${rc}" in
    0) say "单卡行数在预算内" ;;
    3) warn "单卡预算不适用（原因见上）" ;;
    *) exit "${rc}" ;;
esac
exit "${rc}"
