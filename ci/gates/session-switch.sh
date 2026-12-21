#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/gates/session-switch.sh — 运行期会话切换判据（S-1…S-9）
#
# 用法:
#   ci/gates/session-switch.sh
#
# 只在目标机上跑：需要 root、systemd、已安装的 airy-session-mode，以及一块
# 能真正切 VT 的显卡。由 V-02 的 tui-e2e.sh 调用，不新增独立 QG。开发机上
# 以退出码 5 报告「参数不满足」，不静默通过。
#
# 每个用例的通过条件都取自 §14.15 的表，判据一律用实测值与实测值比较：
# GUI 的 VT 号从 loginctl 的 TTY 列取（F-52），不写死 ttyN。
#
# S-5（忙碌拒绝）用「锁文件 + 存活持锁进程」构造在途事务：用户侧与 root
# 侧两条入口都必须回 rc=3 且打印 state=busy，且拒绝路径不得改写状态页。
# 这里不真发起一次切换，既不会拖动 GUI 就绪窗口，也不改写 mode/desired。
#
# 退出码: 0 全部通过；1 有判据失败；5 参数或环境不满足。
# ===========================================================================
set -uo pipefail

readonly EINVAL=5
readonly BIN=/usr/bin/airy-session-mode
readonly DIR=/run/airymaxos/session
readonly MARK=AIRYMAX-DESKTOP-READY
# shellcheck source=../lib/log.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../lib" && pwd -P)/log.sh"

FAIL=0

mode()
{
    cat "${DIR}/mode" 2>/dev/null || echo none
}

active()
{
    systemctl is-active --quiet "$1"
}

fg()
{
    fgconsole 2>/dev/null || echo "?"
}

tty_of()
{
    loginctl list-sessions --no-legend 2>/dev/null |
        awk '$5 ~ /^tty[0-9]+$/ { print $5; exit }'
}

# sid_of：取「当前座位上的活动图形会话」。
#
# 只匹配 seat0 上的 active 会话：切换与注销会让旧会话长期停在 closing，
# 远端 shell 的会话也没有座位，二者 terminate 都是空操作；按 TTY 列取第一
# 条会稳定命中这些残留会话，注销回落因此看不到任何事务。
sid_of()
{
    loginctl list-sessions --no-legend 2>/dev/null |
        awk '$3 == "amuser" && $4 == "seat0" && $6 == "active" { print $1; exit }'
}

mark()
{
    journalctl -q -b -o cat -u airymax-desktop-ready.service 2>/dev/null |
        grep -c "${MARK}" || true
}

# jcount <单元> <样式>：该单元本次启动以来匹配到的条数。
jcount()
{
    journalctl -q -b -o cat -u "$1" 2>/dev/null | grep -c -- "$2" || true
}

# wait_jcount <单元> <样式> <最小条数> <秒>：等匹配条数达到下限。
#
# 结论行在状态页之后打印，journald 收件与 journalctl 读取之间也有延迟；
# 单次 grep 会在标记刚打印的瞬间判负，现场看起来就是「没有记录」。
wait_jcount()
{
    local left=$4

    while [ "${left}" -gt 0 ]; do
        [ "$(jcount "$1" "$2")" -ge "$3" ] && return 0
        sleep 1
        left=$((left - 1))
    done
    return 1
}

# wait_mode <目标> <秒>：等到实际态成为目标。
wait_mode()
{
    local left=$2

    while [ "${left}" -gt 0 ]; do
        [ "$(mode)" = "$1" ] && return 0
        sleep 1
        left=$((left - 1))
    done
    return 1
}

# wait_reset：清掉两路切换单元的 failed 状态，避免污染 is-active 判据。
wait_reset()
{
    local unit

    for unit in airy-session-switch@gui.service airy-session-switch@tui.service; do
        systemctl reset-failed "${unit}" >/dev/null 2>&1
    done
}

# wait_clear：两路切换单元都不在跑且无存活锁时为真。
wait_clear()
{
    local unit holder

    for unit in airy-session-switch@gui.service airy-session-switch@tui.service; do
        systemctl is-active --quiet "${unit}" && return 1
    done
    holder=$(cat "${DIR}/.switching" 2>/dev/null)
    [ -n "${holder}" ] && [ -d "/proc/${holder}" ] && return 1
    return 0
}

# wait_idle [秒]：等上一个切换事务落定后再开下一个用例。
#
# 判据是「没有切换单元在 active/activating」且「没有存活锁」。门禁自己会
# 在用例之间提交切换，若不先等前一个 worker 退出，后一个用例会撞上
# systemctl 对同名单元 in-flight 请求的静默合并，读到的还是旧状态。
# 先 reset-failed：失败单元的 failed 状态不影响判据，但会污染 is-active 的
# 输出，且 S-8 的同名 transient 单元需要清掉才能复用。
wait_idle()
{
    local left=${1:-150}

    wait_reset
    while [ "${left}" -gt 0 ]; do
        wait_clear && return 0
        sleep 1
        left=$((left - 1))
    done
    return 1
}

# 用例结论带墙钟时间：现场复跑时结论行与 journal 逐条对齐，才能分清
# 「同一个事务被两次观测」与「两个事务前后相接」。
stamp()
{
    date +%T
}

# why <gui|tui>：该方向切换单元最近一条结论行，判负时随结论一起打印，
# 省去现场再翻 journal 的一步；取不到就返回空串，不影响判据。
why()
{
    journalctl -q -b -o cat -u "airy-session-switch@$1.service" 2>/dev/null |
        grep 'AIRYMAX-SESSION-MODE' | tail -n 1 || true
}

ok()
{
    echo "$(stamp) S-$1 ${2}: ok"
}

bad()
{
    echo "$(stamp) S-$1 ${2}: FAIL ${3:-}"
    FAIL=$((FAIL + 1))
}

# 前置：当前必须在 TUI，否则先切回来；切完要等事务落定再返回。
need_tui()
{
    [ "$(mode)" = tui ] && return 0
    "$BIN" tui >/dev/null 2>&1
    wait_mode tui 30 && wait_idle 60
}

# 前置：当前必须在 GUI；切完要等事务落定再返回。
need_gui()
{
    [ "$(mode)" = gui ] && return 0
    "$BIN" gui >/dev/null 2>&1
    wait_mode gui 120 && wait_idle 60
}

case_s1()
{
    local before after

    wait_idle 150 || { bad 1 幂等 "上一事务未落定"; return; }
    need_tui || { bad 1 幂等 "无法回到 tui"; return; }
    before=$(systemctl show -p ActiveEnterTimestamp boot-tui.service)
    if ! "$BIN" tui >/dev/null 2>&1; then
        bad 1 幂等 "rc 非 0"
        return
    fi
    after=$(systemctl show -p ActiveEnterTimestamp boot-tui.service)
    [ "${before}" = "${after}" ] || { bad 1 幂等 "会话被重启"; return; }
    ok 1 幂等
}

# s2_ready <base>：GUI 切换后的就绪断言（新就绪标记、boot-tui 退出、
# 前台 VT 与座位 TTY 一致）。
s2_ready()
{
    local tty

    [ "$(mark)" -gt "$1" ] || { bad 2 TUI转GUI "无新就绪标记"; return; }
    active boot-tui.service && { bad 2 TUI转GUI "boot-tui 仍 active"; return; }
    tty=$(tty_of)
    [ -n "${tty}" ] || { bad 2 TUI转GUI "无座位 TTY"; return; }
    [ "$(fg)" = "${tty#tty}" ] || { bad 2 TUI转GUI "前台 $(fg)≠${tty#tty}"; return; }
    ok 2 TUI转GUI
}

case_s2()
{
    local base

    wait_idle 150 || { bad 2 TUI转GUI "上一事务未落定"; return; }
    base=$(mark)
    "$BIN" gui >/dev/null 2>&1 || { bad 2 TUI转GUI "提交失败"; return; }
    wait_mode gui 120 || { bad 2 TUI转GUI "mode 未变: $(mode)"; return; }
    s2_ready "${base}"
}

# s3_ready：GUI 转 TUI 后的就绪断言（boot-tui 接管前台且 tpgid 为主进程）。
s3_ready()
{
    local pid tpgid

    active boot-tui.service || { bad 3 GUI转TUI "boot-tui 未 active"; return; }
    pid=$(systemctl show -p MainPID --value boot-tui.service)
    tpgid=$(ps -o tpgid= -p "${pid}" 2>/dev/null | tr -d ' ')
    [ "${tpgid}" = "${pid}" ] || { bad 3 GUI转TUI "tpgid ${tpgid}≠${pid}"; return; }
    [ "$(fg)" = 1 ] || { bad 3 GUI转TUI "前台 $(fg)≠1"; return; }
    ok 3 GUI转TUI
}

case_s3()
{
    wait_idle 150 || { bad 3 GUI转TUI "上一事务未落定"; return; }
    need_gui || { bad 3 GUI转TUI "无法进入 gui"; return; }
    "$BIN" tui >/dev/null 2>&1 || { bad 3 GUI转TUI "提交失败"; return; }
    wait_mode tui 40 || { bad 3 GUI转TUI "mode 未变: $(mode)"; return; }
    s3_ready
}

s4_wait()
{
    local base="$1" sid="$2"

    loginctl terminate-session "${sid}" >/dev/null 2>&1 ||
        { bad 4 注销回落 "注销失败"; return 1; }
    wait_mode tui 60 ||
        { bad 4 注销回落 "未回 tui: $(mode) $(why tui)"; return 1; }
    wait_jcount airy-session-switch@tui.service 'reason=logout' "$((base + 1))" 30 ||
        { bad 4 注销回落 "无 reason=logout"; return 1; }
}

case_s4()
{
    local sid base

    wait_idle 150 || { bad 4 注销回落 "上一事务未落定"; return; }
    need_gui || { bad 4 注销回落 "无法进入 gui"; return; }
    base=$(jcount airy-session-switch@tui.service 'reason=logout')
    sid=$(sid_of)
    [ -n "${sid}" ] || { bad 4 注销回落 "无会话"; return; }
    s4_wait "${base}" "${sid}" || return
    ok 4 注销回落
}

# S-5：切换在途时第二次请求必须被限定拒绝，而不是排队或双写。
#
# 在途事务用「锁文件 + 一个存活进程」构造：判据只问「锁在且持锁者存活
# 时，两条入口是否都回 rc=3」。清场后再读一次状态页，确认拒绝没有留下
# 副作用；持锁进程由本脚本杀掉，锁文件也由本脚本删除，不借道被测程序。
s5_deny()
{
    local label="$1" out rc
    shift

    out=$("$@" 2>&1)
    rc=$?
    if [ "${rc}" -ne 3 ] || ! grep -q <<<"${out}" 'state=busy'; then
        bad 5 忙碌拒绝 "${label} rc=${rc} out=${out}"
        return 1
    fi
}

s5_cleanup()
{
    kill "$1" 2>/dev/null
    rm -f "${DIR}/.switching"
}

case_s5()
{
    local holder before after

    wait_idle 150 || { bad 5 忙碌拒绝 "上一事务未落定"; return; }
    mkdir -p "${DIR}"
    before="$(mode)"
    sleep 60 &
    holder=$!
    printf '%s\n' "${holder}" > "${DIR}/.switching"

    if ! s5_deny 用户侧 runuser -u amuser -- "${BIN}" tui; then
        s5_cleanup "${holder}"
        return
    fi
    if ! s5_deny "root 侧" "${BIN}" --switch tui; then
        s5_cleanup "${holder}"
        return
    fi
    s5_cleanup "${holder}"

    after="$(mode)"
    [ "${before}" = "${after}" ] ||
        { bad 5 忙碌拒绝 "拒绝路径改写了实际态 ${before}→${after}"; return; }
    ok 5 忙碌拒绝
}

# 故障事务回滚落定后的五项断言；任一不成立即记一条失败读数。
s6_wait()
{
    wait_idle 300 || { bad 6 回滚 "回滚未落定"; return 1; }
    wait_mode tui 60 || { bad 6 回滚 "未回滚: $(mode)"; return 1; }
    [ "$(cat "${DIR}/desired" 2>/dev/null)" = tui ] ||
        { bad 6 回滚 "desired 未回滚"; return 1; }
}

s6_ready()
{
    local base="$1"

    wait_jcount airy-session-switch@gui.service 'switch=failed:' "$((base + 1))" 60 ||
        { bad 6 回滚 "无 switch=failed"; return 1; }
    [ "$(fg)" = 1 ] || { bad 6 回滚 "前台 $(fg)≠1"; return 1; }
}

s6_expect()
{
    s6_wait || return 0
    s6_ready "$1" || return 0
    ok 6 回滚
}

case_s6()
{
    local conf=/etc/lightdm/lightdm.conf.d/50-airymax.conf
    local backup base

    wait_idle 150 || { bad 6 回滚 "上一事务未落定"; return; }
    need_tui || { bad 6 回滚 "无法回到 tui"; return; }
    base=$(jcount airy-session-switch@gui.service 'switch=failed:')
    backup=$(mktemp)
    cp "${conf}" "${backup}" || { bad 6 回滚 "备份失败"; return; }
    sed -i 's|^xserver-command=.*|xserver-command=/bin/false|' "${conf}"
    "$BIN" gui >/dev/null 2>&1
    sleep 1
    if wait_mode gui 5; then
        cp "${backup}" "${conf}"
        rm -f "${backup}"
        bad 6 回滚 "故障注入未生效"
        return
    fi
    cp "${backup}" "${conf}"
    rm -f "${backup}"
    # GUI 失败路径要等满就绪窗口才判负（GUI_WAIT 轮次每轮两个子进程，
    # 实测约 180 秒），预算小于它就必然在事务收尾前断言。
    s6_expect "${base}"
}

case_s7()
{
    local before rc

    wait_idle 150 || { bad 7 非法参数 "上一事务未落定"; return; }
    before=$(journalctl -q -b -o cat -u airy-session-switch@gui.service |
        grep -c 'AIRYMAX-SESSION-MODE' || true)
    "$BIN" x >/dev/null 2>&1
    rc=$?
    [ "${rc}" -eq 2 ] || { bad 7 非法参数 "rc=${rc}"; return; }
    [ "$(journalctl -q -b -o cat -u airy-session-switch@gui.service |
        grep -c 'AIRYMAX-SESSION-MODE' || true)" = "${before}" ] ||
        { bad 7 非法参数 "有单元动作"; return; }
    ok 7 非法参数
}

# s8_denied <输出>：输出里出现拒绝字样即记失败并返回真。
s8_denied()
{
    case "$1" in
        *"not authorized"*|*"Access denied"*|*"authentication"*)
            bad 8 授权 "出现 $1"
            return 0
            ;;
    esac
    return 1
}

# s8_after <base> <输出>：非 root 提交后的落定与记录断言。
s8_after()
{
    wait_mode gui 120 || { bad 8 授权 "未切换（可能被 polkit 拒绝）"; return; }
    [ "$(jcount airy-session-switch@gui.service 'AIRYMAX-SESSION-MODE')" \
        -gt "$1" ] || { bad 8 授权 "无切换记录"; return; }
    s8_denied "$2" || ok 8 授权
}

case_s8()
{
    local base out rc

    wait_idle 150 || { bad 8 授权 "上一事务未落定"; return; }
    need_tui || { bad 8 授权 "无法回到 tui"; return; }
    base=$(jcount airy-session-switch@gui.service 'AIRYMAX-SESSION-MODE')
    # 非 root 调用的判据只关心「以交付账户提交，且被 polkit 放行」。用
    # runuser 直接降级执行，不引入 transient 单元：systemd-run 的 --pipe
    # 要在客户端与管理器之间传标准输入输出描述符，管理器在切换风暴中重置
    # 该连接时拿到的是 ECONNRESET，结论会随负载漂移，而不是随授权变化。
    out=$(runuser -u amuser -- "${BIN}" gui 2>&1)
    rc=$?
    [ "${rc}" -eq 0 ] ||
        { bad 8 授权 "非 root 调用失败 rc=${rc} out=${out}"; return; }
    s8_after "${base}" "${out}"
}

case_s9()
{
    wait_idle 150 || { bad 9 目录自建 "上一事务未落定"; return; }
    rm -rf "${DIR}"
    need_gui || { bad 9 目录自建 "gui 方向失败"; return; }
    need_tui || { bad 9 目录自建 "tui 方向失败"; return; }
    local stat_line
    stat_line=$(stat -c '%a %U' "${DIR}" 2>/dev/null)
    [ "${stat_line}" = "755 root" ] ||
        { bad 9 目录自建 "${stat_line:-缺目录}"; return; }
    ok 9 目录自建
}

main()
{
    [ "$(id -u)" -eq 0 ] || { err "需要 root"; exit "${EINVAL}"; }
    [ -x "${BIN}" ] || { err "缺 ${BIN}"; exit "${EINVAL}"; }
    need_cmd systemctl journalctl loginctl fgconsole ps runuser
    case_s1
    case_s2
    case_s3
    case_s4
    case_s5
    case_s6
    case_s7
    case_s8
    case_s9
    [ "${FAIL}" -eq 0 ] || { err "${FAIL} 条判据失败"; exit 1; }
    echo "session-switch: 全部通过"
}

main "$@"
