#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tools/tui_sys_audit.sh — TUI 直读面运行时取证（AC-A7 的运行时一半）
#
# 用法:
#   ci/tools/tui_sys_audit.sh [--pid PID] [--seconds N] [--out DIR]
#   ci/tools/tui_sys_audit.sh --from FILE
#
# 静态扫描只能证明源码里没有 `/sys`、`/proc` 字面量；状态面到底走不走契约，
# 要在运行中的进程上读一次。本工具挂到 boot-tui 上取固定窗口的系统调用，
# 只判该进程自身：子进程（airy-probe、airy-disk 等契约生产者）读什么不在
# 判据内，它们本来就是契约的数据来源。
#
# 判定词:
#   verdict=pass  窗口内没有对 /sys 与 /proc 的直接打开（`/proc/self/` 与
#                 `/proc/thread-self/` 单独计数：Rust 运行时的自省路径，不
#                 属于「拼状态」，出现时记 self=N 而不是判负）
#   verdict=fail  出现契约外的读点，逐条打印 `violation path=…`
#   verdict=empty 窗口内没有任何 open 记录——没有证据不等于通过
#
# --from 读离线捕获的 strace 日志，供回归与现场复核使用；实机模式要求
# root（strace 挂接需要 ptrace 权限）与在跑的 boot-tui。
#
# 退出码: 0 通过；1 判负；5 参数不满足；77 缺 strace 或没有目标进程。
# ===========================================================================
set -uo pipefail

# shellcheck source=../lib/log.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../lib" && pwd -P)/log.sh"

readonly TOOL_EINVAL=5
readonly TOOL_ENV=77
readonly TRACE_CALLS="open,openat,openat2,readlink,readlinkat"

PID=""
SECONDS_WIN=8
OUT=""
FROM=""

usage()
{
    cat <<'EOF'
用法: ci/tools/tui_sys_audit.sh [--pid PID] [--seconds N] [--out DIR]
       ci/tools/tui_sys_audit.sh --from FILE
EOF
}

take()
{
    [ -n "$2" ] || { err "$1 需要取值"; exit "${TOOL_EINVAL}"; }
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --pid) take "$1" "${2:-}"; PID="$2"; shift 2 ;;
        --seconds) take "$1" "${2:-}"; SECONDS_WIN="$2"; shift 2 ;;
        --out) take "$1" "${2:-}"; OUT="$2"; shift 2 ;;
        --from) take "$1" "${2:-}"; FROM="$2"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) err "未知参数: $1"; exit "${TOOL_EINVAL}" ;;
    esac
done

case "${SECONDS_WIN}" in
    ''|*[!0-9]*) err "--seconds 必须是正整数"; exit "${TOOL_EINVAL}" ;;
esac
[ "${SECONDS_WIN}" -gt 0 ] || { err "--seconds 必须大于 0"; exit "${TOOL_EINVAL}"; }

[ -z "${FROM}" ] || [ -f "${FROM}" ] || { err "日志不存在: ${FROM}"; exit "${TOOL_EINVAL}"; }
[ -z "${FROM}" ] && [ -n "${PID}" ] && case "${PID}" in
    *[!0-9]*) err "--pid 必须是正整数"; exit "${TOOL_EINVAL}" ;;
esac

# opens_of FILE —— 从 strace 日志里取「被打开/解析的路径」，一行一个。
# 兼容 `openat(AT_FDCWD, "PATH"`、`open("PATH"`、`readlink("PATH"` 三种形态，
# 失败的调用同样计入：判据是「它试图读」，不是「读到了」。
opens_of()
{
    sed -n 's/.*\(openat2\|openat\|open\|readlinkat\|readlink\)(\("[^"]*"\|AT_FDCWD, "[^"]*"\).*/\2/p' "$1" |
        sed 's/^AT_FDCWD, //; s/^"//; s/"$//'
}

# verdict_of LOG —— 分类并打印结论，返回 0/1（empty 归入判负）。
verdict_of()
{
    local log="$1" total=0 self=0 bad=0 path
    while IFS= read -r path; do
        total=$((total + 1))
        case "${path}" in
            /proc/self/*|/proc/thread-self/*) self=$((self + 1)) ;;
            /sys|/sys/*|/proc|/proc/*)
                bad=$((bad + 1))
                printf 'AIRYMAX-TUI-AUDIT violation path=%s\n' "${path}"
                ;;
        esac
    done < <(opens_of "${log}")
    if [ "${total}" -eq 0 ]; then
        printf 'AIRYMAX-TUI-AUDIT verdict=empty opens=0 violations=0 window=%ss\n' "${SECONDS_WIN}"
        return 1
    fi
    if [ "${bad}" -gt 0 ]; then
        printf 'AIRYMAX-TUI-AUDIT verdict=fail opens=%d violations=%d self=%d window=%ss\n' \
            "${total}" "${bad}" "${self}" "${SECONDS_WIN}"
        return 1
    fi
    printf 'AIRYMAX-TUI-AUDIT verdict=pass opens=%d violations=0 self=%d window=%ss\n' \
        "${total}" "${self}" "${SECONDS_WIN}"
    return 0
}

if [ -n "${FROM}" ]; then
    verdict_of "${FROM}"
    exit $?
fi

command -v strace >/dev/null 2>&1 || {
    err "缺 strace：运行时取证不可用（先装 strace）"; exit "${TOOL_ENV}"; }
if [ -z "${PID}" ]; then
    PID="$(pgrep -x boot-tui | head -n 1)"
fi
[ -n "${PID}" ] || { err "没有在跑的 boot-tui：先进入 TUI 会话"; exit "${TOOL_ENV}"; }
[ -r "/proc/${PID}/comm" ] || { err "进程不存在: ${PID}"; exit "${TOOL_ENV}"; }
[ "$(cat "/proc/${PID}/comm")" = "boot-tui" ] ||
    { err "pid ${PID} 不是 boot-tui（comm=$(cat "/proc/${PID}/comm" 2>/dev/null)）"; exit "${TOOL_ENV}"; }

OUT="${OUT:-$(mktemp -d)}"
mkdir -p "${OUT}" || die "无法创建 ${OUT}"
LOG="${OUT}/boot-tui.syscalls"

# 只挂主进程（-p 不带 -f）：契约生产者是子进程，它们的读点不在这条判据里。
# 窗口内状态面至少刷新一轮，操作者可在取证期间按 F5 触发一次状态重排。
strace -p "${PID}" -e trace="${TRACE_CALLS}" -o "${LOG}" -qq &
sc_pid=$!
sleep "${SECONDS_WIN}"
kill -TERM "${sc_pid}" 2>/dev/null
wait "${sc_pid}" 2>/dev/null

[ -s "${LOG}" ] || { err "未取到系统调用（进程忙或没有权限）"; exit "${TOOL_ENV}"; }
say "系统调用日志: ${LOG}"
verdict_of "${LOG}"
