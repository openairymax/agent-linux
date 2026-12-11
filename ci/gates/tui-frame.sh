#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/gates/tui-frame.sh — 帧预算与渲染性能判据（QG-08）
#
# 用法:
#   ci/gates/tui-frame.sh [--root DIR]
#
# 四条判据同源：85×24 下整屏重绘 p99 ≤ 33 ms、帧常驻堆 ≤ 64 KiB、整帧
# 分配单帧 ≤ 64 KiB 且稳态零分配。顺序即成本，最便宜的读数先跑：
#   1. tests/frame_budget.rs：`App::draw()` 的单段读数，含静止帧零写出与
#      一万帧堆不增长；
#   2. tests/frame_pipeline.rs：伪终端上的整帧循环，解码、布局、写出都在
#      样本里，并核验状态栏确实落到了终端；
#   3. crates/frame-alloc：计数分配器，稳态帧零分配、重绘单帧 ≤ 64 KiB；
#   4. benches/frame.rs：release 档复跑第 1 条，确认优化档下读数不倒退。
# 四者超预算都以非零退出码报告，CI 与发行前实机复跑读到的是同一条线。
#
# 工具链版本不在这里声明：system/tui/rust-toolchain.toml 是唯一事实源，
# 本门禁只断言实际生效的编译器与钉版一致，避免换一套编译器得出
# 「取决于机器」的结论。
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
用法: ci/gates/tui-frame.sh [--root DIR]
EOF
}

tui_cli usage "$@"

tui_setup "${BASH_SOURCE[0]}"

group "tui: frame"
if ! cargo_run test --offline --locked -p boot-tui --test frame_budget; then
    endgroup
    die "帧预算判据未通过"
fi
if ! cargo_run test --offline --locked -p boot-tui --test frame_pipeline -- --nocapture; then
    endgroup
    die "整帧管线判据未通过"
fi
if ! cargo_run run --offline --locked -p frame-alloc; then
    endgroup
    die "帧分配判据未通过"
fi
if ! cargo_run bench --offline --locked -p boot-tui --bench frame; then
    endgroup
    die "帧预算基准未通过"
fi
endgroup
say "帧预算通过：整帧 p99 ≤ 33 ms，常驻堆 ≤ 64 KiB，稳态零分配"
