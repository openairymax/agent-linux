#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/gates/quality-metrics.sh — 代码度量棘轮（QG-01 / QG-02）
#
# 用法:
#   ci/gates/quality-metrics.sh [--check|--update] [--dir DIR ...]
#
# 背景：0.0.2 与 0.0.3 方案把「重复率 < 3%、圈复杂度 < 2.5」写进 QG-01/QG-02，
# 但一直没有判定实现。没有判据的目标值等于没有目标，存量因此停在均值 3.70、
# 重复率 6.19% 也没人看见。本门禁按棘轮落地：
#
#   · 新增函数单函数圈复杂度不得 > 10，新增重复片段一律判红；
#   · 存量按 ci/baseline/quality-baseline.json 登记，只减不增（--update 拒绝抬高数量）；
#   · 圈复杂度均值只报告、不判负（2026-11-29 起）：绿色子系统的守护入口与编解码
#     天然均值偏高，把它当硬门禁只能逼新代码碎片化，或去改与本卡无关的存量。
#     2.5 目标按 §9 QG-05 ④ 由评审与 R-03 跟踪；每次运行仍打印均值与差额。
#
# 度量与判定都在 ci/checks/quality_metrics.py：本文件只做参数校验与转调，不复制
# 口径——两处各写一份，改阈值时必然漏改一处。缺省度量根由实装位置决定
# （它量的就是本仓），因此这里不设 --source：根只在一处定义。
#
#   --check   按基线判定（默认）
#   --update  重写基线；数量不增才允许（改名换登记可以，新欠账不行）
#   --dir     只量给定目录，可重复。仅供本地 lint 的 --no-distro 子集使用；
#             缺省根仍是本仓全量，判据与基线文件不变。
#
# 拆分函数会新增 cc=1 的基项、把均值拉低，却不减少任何判定点；均值既然不判负，
# 也就没有「靠拆分降均值」的动机。真正该收敛的是分支与重复。
#
# 统一入口：ci/lint.sh 也经本脚本转调，`--update` 的「只减不增」只有这一
# 处实现——两个入口各写一份政策，迟早出现一条路能抬高基线而另一条不认。
#
# 退出码: 0 通过；1 校验失败；5 参数不满足。
# ===========================================================================
set -uo pipefail

readonly EINVAL=5
# shellcheck source=../lib/log.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../lib" && pwd -P)/log.sh"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
MODE="--check"
DIRS=()

usage()
{
    cat <<'EOF'
用法: ci/gates/quality-metrics.sh [--check|--update] [--dir DIR ...]
EOF
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --check|--update) MODE="$1"; shift ;;
        --dir)
            [ -n "${2:-}" ] || { err "--dir 需要一个目录"; exit "${EINVAL}"; }
            DIRS+=("--dir" "$2"); shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) err "未知参数: $1（可用: --check --update --dir）"; exit "${EINVAL}" ;;
    esac
done

need_cmd python3
python3 "${ROOT}/ci/checks/quality_metrics.py" "${MODE}" "${DIRS[@]}" || exit 1
say "代码度量棘轮通过"
exit 0
