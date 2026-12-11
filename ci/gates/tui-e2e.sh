#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/gates/tui-e2e.sh — 会话选择与运行期切换的端到端门禁
#
# 用法:
#   ci/gates/tui-e2e.sh [--root DIR]
#
# 判据本体在 crates/boot-tui/tests/e2e/main.rs。它启动 airy-session-pick 与
# airy-session-mode 的真实二进制，通过唯一的 AIRY_SESSION_ROOT 接缝把
# systemctl／journalctl／chvt／loginctl／fgconsole／ps、会话状态目录、
# /dev/tty1 与 /proc/cmdline 指向临时根里的假命令，覆盖冷启动两侧选择、
# 命令行旁路、无键盘旁路、TUI↔GUI 双向切换、注销回落、忙碌拒绝（单元状态与
# 事务凭据）、陈旧凭据回收、失败回滚与幂等。
#
# 守护一侧的判据在 crates/boot-ime/tests/daemon/main.rs：在真实 Unix 套接字
# 上验证未知帧与超长帧只关该连接、断连重连按 seq 重放未提交按键；执行面
# （airy-tui-exec）与语音网关（asr-gateway）各有一组同形线上用例，boot-tui
# 对 exec.sock 的消费侧另有一组（crates/boot-tui/tests/exec）。
#
# 输入法客户端一侧的崩溃恢复在 crates/boot-tui/src/input/ime.rs 的单元用例：
# 真起一个 boot-ime 进程再对它发 SIGKILL，断连后按 seq 重放未提交键。跨包
# 拿不到 CARGO_BIN_EXE_boot-ime，本门禁先建出二进制，再用 AIRY_IME_BIN 把它
# 交给测试进程——不这么做用例只能跳过，而跳过不构成判据。
#
# 必须跑真实二进制：切换的次序（写 desired → 停旧确认 → 起新 → 等就绪 →
# 写 mode → 落 journal → 失败回滚）就是被测对象本身；在测试里另写一遍编排
# 只能证明测试自己会演戏，证明不了「不重启机器就能双向切换」。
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
用法: ci/gates/tui-e2e.sh [--root DIR]
EOF
}

tui_cli usage "$@"

tui_setup "${BASH_SOURCE[0]}"

group "tui: session e2e"
if ! cargo_run test -p boot-tui --test e2e -- --test-threads=1; then
    endgroup
    die "会话切换端到端未通过"
fi
endgroup
say "会话端到端通过：冷启动两侧选择与 TUI↔GUI 双向切换（含回滚与幂等）"

# 输入法守护：请求帧没有应答就无法取候选，故同一条连接上要同时验「坏帧只
# 关自己」与「断连后按 seq 重放能恢复」。三条用例都在真实套接字上跑，
# 守护用临时词典，不依赖镜像里的 /usr/share 资产。
group "tui: ime daemon"
if ! cargo_run test -p boot-ime --test daemon -- --test-threads=1; then
    endgroup
    die "输入法守护线上用例未通过"
fi
endgroup
say "输入法守护通过：未知帧与超长帧只关该连接，断连重连按 seq 恢复"

# 输入法客户端：boot-tui 侧对真守护的崩溃恢复。用例要真的杀掉一个 boot-ime
# 进程，跨包拿不到 CARGO_BIN_EXE_boot-ime，故先建二进制再用 AIRY_IME_BIN 指
# 给测试进程。二进制落点与 ci/lib/tui_gate.sh 的 cargo_run 同源——TMPDIR 下的
# 独立目标目录，两边不能各推一套路径，否则测试会去别的目录找二进制。
group "tui: ime client"
if ! cargo_run build -p boot-ime --bin boot-ime; then
    endgroup
    die "输入法守护二进制未构建"
fi
export AIRY_IME_BIN="${TMPDIR:-/tmp}/airy-tui-target/debug/boot-ime"
if ! cargo_run test -p boot-tui --lib -- input::ime --test-threads=1; then
    endgroup
    die "输入法客户端崩溃恢复用例未通过"
fi
endgroup
say "输入法客户端通过：守护被 SIGKILL 后落 recovering，重连按 seq 重放不漏不重"

# 执行面守护：客户端只发动作名与追踪号，实参由守护侧注册表查出来。用例在
# 真实套接字上验证未知动作、注入形状的动作名、坏 JSON、坏追踪号与超长帧
# 都被显式拒绝——它们退化成未知名字，不需要转义规则来挡。
group "tui: exec daemon"
if ! cargo_run test -p airy-tui-exec --test daemon -- --test-threads=1; then
    endgroup
    die "执行面守护线上用例未通过"
fi
endgroup
say "执行面守护通过：未知与注入形状动作名被拒，坏帧不进入执行"

# 语音网关守护：语音采集不可重放，失败必须显式。用例在真实套接字上验证
# 活实例占用拒绝二次绑定、停止后残留套接字被回收、设备租约被占与模型缺失
# 都回显式 fail 而不是连接被拒，首帧不是 open 的连接被直接关掉。
group "tui: asr daemon"
if ! cargo_run test -p asr-gateway --test daemon -- --test-threads=1; then
    endgroup
    die "语音网关守护线上用例未通过"
fi
endgroup
say "语音网关守护通过：busy 与 unavailable 显式应答，残留套接字回收，坏首帧不带走守护"

# 执行面客户端：boot-tui 对 exec.sock 的消费侧。用例起真守护验证请求往返
# 与追踪号回带；动作级失败不算链路故障（连接保留），链路故障（静默对端、
# 伪 JSON、追踪号对不上）先丢连接再降级，且下一次 ask 惰性重连恢复。
group "tui: exec client"
if ! cargo_run test -p boot-tui --test exec -- --test-threads=1; then
    endgroup
    die "执行面客户端线上用例未通过"
fi
endgroup
say "执行面客户端通过：动作级失败与链路故障分账，断线后惰性重连恢复"
