#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/gates/ime-corpus.sh — 中文输入语料回归（QG-09）
#
# 用法:
#   ci/gates/ime-corpus.sh [--root DIR]
#
# 判据本体在 crates/boot-ime/tests/corpus/main.rs：起真实守护进程加载
# data/words.tsv 的 64,867 词条真实词典，走真实套接字对 3,000 句独立语料
# 逐词输入，断言首屏 9 候选命中 ≥ 95%、首选准确率 ≥ 84% 不倒退、按键
# p99 ≤ 50 ms，且崩溃 0——跑完进程仍存活、标准错误无 panic 与拒绝记录。
# 语料由 3 个时间前缀 × 20 个主语 × 50 个谓语交叉生成并入库冻结；语料
# 不参与词典构建，词典也不为语料裁剪，两边各自独立演进。
#
# 退出码: 0 通过；1 判定失败；5 参数不满足。
# ===========================================================================
set -uo pipefail

# shellcheck source=../lib/log.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../lib" && pwd -P)/log.sh"
# shellcheck source=../lib/tui_gate.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../lib" && pwd -P)/tui_gate.sh"

usage()
{
    cat <<'EOF'
用法: ci/gates/ime-corpus.sh [--root DIR]
EOF
}

tui_cli usage "$@"

tui_setup "${BASH_SOURCE[0]}"

group "tui: ime corpus"
if ! cargo_run test --offline --locked -p boot-ime --test corpus -- --nocapture; then
    endgroup
    die "中文输入语料回归未通过"
fi
endgroup
say "中文输入语料通过：3,000 句首屏 9 候选命中率 ≥ 95%、首选 ≥ 84% 不倒退，崩溃 0（进程存活且无 panic／拒绝），p99 ≤ 50 ms"
