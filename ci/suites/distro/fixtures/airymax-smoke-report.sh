#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# airymax-smoke-report.sh — 验收 ISO 的串口结果上报
#
# 等待会话内 runner 写出 /var/log/airymax/smoke.tap，按 TAP 14 判定：
#   计划 1..N 与 ok 行必须逐项对齐（N 取自 TAP 计划本身，报告侧不复制探针
#   数量常量）；不得出现 not ok / Bail out! / SKIP；summary 的 fail 必须为 0。
# TAP 还必须带本轮开机的 boot_id：上一轮开机的文件不算证据，见 fresh_tap。
# 探测工具由产品镜像自身提供，runner 不产生 SKIP；出现 SKIP 说明跑的不是
# 本版 runner，按失败计，避免旧语义把缺失的探测放行。
# 通过打印 AIRYMAX-SMOKE-PASS；失败打印 AIRYMAX-SMOKE-FAIL。
#
# 结论标记之外，TAP 原文逐行以 AIRYMAX-TAP| 前缀转发到串口，供宿主机从
# 串口日志还原 smoke.tap 归档（验收发行方案 §9.3）。转发先于结论标记，
# 保证 install-test.sh 命中 --boot-marker 时全文已经落盘。
#
# 通道分工由内容字形决定：TAP 与关键链按原文转发才可对账，而探针会报中文
# 字体名，本地屏的 VT 字体没有 CJK 字形，同一行落到 /dev/console 只剩
# 方块。因此明细只走串口（con_serial），journal 留一份；本地屏只留一行
# ASCII 结论（con_put）。单元因此不再声明 journal+console——那条组合会把
# 明细原样搬到屏幕上，正是「开机打印乱码」的来源。
#
# AIRYMAX-BOOT-CHAIN| 一并转发 `systemd-analyze critical-chain` 原文，
# 供宿主侧对账 NFR-P-005 的服务级门限。本单元 After=lightdm.service，
# 关键链在此时已经完整；产品就绪单元在验收 ISO 被 mask，因此观测点只留
# 这一处，避免两个判定者各说一套。
#
# 失败单元记账同样落在本观测点：产品就绪单元被 mask 后，DEGRADED 不会由
# 产品路径上报，只能由这里给出。记账与取证来自 boot_state.sh，与产品探针
# 共用同一实现，避免两个观测点对「什么算失败」各持一套语义。
#
# M1.5 控制面读数是硬判据：TAP 内 `# m15` 行的 airy-probe status --json 必须
# state=ok、readable=total=10，call 与 wx 两窗 entries-written 均大于 0，
# call 窗还须产出至少一条 airy_ipc_send 与一条 verdict=1 的 airy_policy_decision，
# 且 548 用例以 KRN01_OK 报告 cap_used 生命周期回落；policy 通道存在且可写、
# agentrt 通道存在且只读。设备面缺失、读数缺失或任一不成立即判负
# （reason=m15），不再只作为注释随附。
#
# 退出码：0 通过；1 失败（超时、单元失败、TAP 或 M1.5 判负）。
# ===========================================================================
set -uo pipefail

BOOT_STATE="${AIRYMAX_BOOT_STATE:-/usr/lib/airymaxos/desktop/boot_state.sh}"
if [ ! -r "${BOOT_STATE}" ]; then
    # 通道库随 boot_state 一起消失，没有 con_put 可用；结论仍必须上屏，
    # 否则现场只看到黑屏而无从知道是哪一件缺失。这一行是纯 ASCII 常量。
    printf 'AIRYMAX-SMOKE-FAIL reason=boot-state path=%s\n' "${BOOT_STATE}"
    [ -w /dev/console ] &&
        printf 'AIRYMAX-SMOKE-FAIL reason=boot-state\n' >/dev/console 2>/dev/null
    exit 1
fi
# shellcheck source=../../desktop/boot_state.sh
. "${BOOT_STATE}"

readonly TAP="${AIRYMAX_SMOKE_TAP:-/var/log/airymax/smoke.tap}"
# 轮询上限必须大于 runner 的硬上限（900s），否则会话内的 TAP 还没落盘，
# 报告侧就已经按超时判负。1020s 留两轮余量，且小于本单元的
# TimeoutStartSec（2280s），保证脚本自己先收尾而不是被 systemd 杀掉。
readonly WAIT="${AIRYMAX_SMOKE_WAIT:-1020}"
# 会话锚点：本单元与图形目标并行启动，而 runner 是会话自启拉起的。
# 慢速虚拟机上会话建立可晚于单元启动十分钟（aarch64 TCG 实测 590s），
# 以单元起算的窗口会在 runner 尚未启动时耗尽。先等会话、再等 TAP，
# 轮询上限才与 runner 的实际启动对齐。
readonly SESS_USER="${AIRYMAX_SESSION_USER:-amuser}"
case "$(uname -m)" in
    aarch64) SESS_WAIT="${AIRYMAX_SESSION_WAIT:-1200}" ;;
    *)       SESS_WAIT="${AIRYMAX_SESSION_WAIT:-300}" ;;
esac
readonly SESS_WAIT
readonly STEP=2
readonly TAP_TOKEN='AIRYMAX-TAP|'
readonly CHAIN_MAX="${AIRYMAX_CHAIN_LINES:-24}"
readonly CHAIN_TOKEN='AIRYMAX-BOOT-CHAIN|'
readonly BOOT_ID_FILE="${AIRYMAX_BOOT_ID_FILE:-/proc/sys/kernel/random/boot_id}"

boot_id()
{
    local id=
    [ -r "${BOOT_ID_FILE}" ] && read -r id <"${BOOT_ID_FILE}"
    printf '%s' "${id}"
}

# TAP 只对写出它的那次开机有效。/var/log 跨开机保留，上一轮的文件与本轮
# 无关：285H 实测报告在开机 5 秒后读到上一轮的文件并立刻判负，而本轮的
# runner 尚未写出结果；同一机制也能让新一轮沿用旧的通过结论。两种方向都
# 是假证据，因此按 boot_id 对齐——读不到 id 即视为没有可用证据，宁可超时
# 也不放行。
fresh_tap()
{
    local want got
    want="$(boot_id)"
    [ -n "${want}" ] || return 1
    got="$(sed -n 's/^# boot=//p' "${TAP}" 2>/dev/null | head -n 1)"
    [ "${got}" = "${want}" ]
}

wait_tap()
{
    local waited=0
    while :; do
        [ -s "${TAP}" ] && fresh_tap && return 0
        [ "${waited}" -ge "${WAIT}" ] && return 1
        sleep "${STEP}"
        waited=$((waited + STEP))
    done
}

count_ok()
{
    local n=1
    while [ "${n}" -le "$1" ]; do
        grep -qE "^ok ${n} - " "${TAP}" || return 1
        n=$((n + 1))
    done
    grep -cE '^ok [0-9]+ - ' "${TAP}" 2>/dev/null || :
}

verdict()
{
    local plan
    grep -qE '^(not ok|Bail out!)' "${TAP}" && return 1
    plan="$(sed -n 's/^1\.\.\([0-9]\{1,\}\)$/\1/p' "${TAP}" | head -n 1)"
    [ -n "${plan}" ] && [ "${plan}" -gt 0 ] || return 1
    [ "$(count_ok "${plan}")" -eq "${plan}" ] || return 1
    grep -q '# SKIP' "${TAP}" && return 1
    ! grep -qE '^# summary: .*fail=[1-9]' "${TAP}"
}

# M1.5 读数取自 runner 在同一次开机写出的注释行。JSON 形状与关键字由探针
# 契约固定；这里只判收敛后的读数，不复制探针的十条事件名，也不把解析失败
# 当成没这回事：任何一种读不到都按判负处理。
m15_ok()
{
    python3 - "${TAP}" <<'PY'
import json
import re
import sys
from pathlib import Path

rows = {}
for line in Path(sys.argv[1]).read_text(encoding="utf-8",
                                         errors="replace").splitlines():
    if not line.startswith("# m15 "):
        continue
    key, sep, val = line[len("# m15 "):].partition(":")
    if sep:
        rows[key] = val.strip()


def written(key):
    hit = re.search(r"entries-written:\s*\d+\s*/\s*(\d+)",
                    rows.get(key, ""))
    return int(hit.group(1)) if hit else 0


def count(key):
    try:
        return int(rows.get(key, "").strip())
    except ValueError:
        return -1


try:
    probe = json.loads(rows.get("probe", ""))
except ValueError:
    sys.exit(1)
if not isinstance(probe, dict):
    sys.exit(1)

chans = {row.get("name"): row for row in probe.get("channels", [])
         if isinstance(row, dict)}
policy = chans.get("policy", {})
agentrt = chans.get("agentrt", {})
ok = (
    probe.get("state") == "ok"
    and probe.get("readable") == 10
    and probe.get("total") == 10
    and written("call_entries") > 0
    and written("wx_entries") > 0
    and count("call_ipc") >= 1
    and count("call_policy_deny") >= 1
    and re.search(r"KRN01_OK cap_used=\d+->\d+->\d+",
                  rows.get("call_run", "")) is not None
    and policy.get("present") is True
    and policy.get("writable") is True
    and agentrt.get("present") is True
    and agentrt.get("writable") is False
)
sys.exit(0 if ok else 1)
PY
}

emit_tap()
{
    local line
    while IFS= read -r line; do
        forward "${TAP_TOKEN}${line}"
    done <"${TAP}"
}

# 明细的双通道：stdout（journal 原文）与串口。本地屏不参与，见文件头。
forward()
{
    printf '%s\n' "$1"
    con_serial "$1"
}

# 关键链只在会话建立后才有意义：图形目标此时已达成，systemd 记下的
# 单元时刻与自身耗时才是完整的。超时路径照转一次，让宿主拿到失败现场。
boot_chain()
{
    local line

    while IFS= read -r line; do
        forward "${CHAIN_TOKEN}${line}"
    done < <(systemd-analyze critical-chain --no-pager 2>/dev/null |
             head -n "${CHAIN_MAX}")
}

conclude()
{
    con_put "AIRYMAX-SMOKE-FAIL reason=$1 tap=${TAP}"
    return 1
}

main()
{
    if ! sess_wait "${SESS_USER}" "${SESS_WAIT}"; then
        boot_health
        conclude no-session
        return 1
    fi
    if ! wait_tap; then
        boot_chain
        boot_health
        conclude timeout
        return 1
    fi
    emit_tap
    boot_chain
    boot_health || { conclude degraded; return 1; }
    verdict || { conclude tap; return 1; }
    m15_ok || { conclude m15; return 1; }
    con_put "AIRYMAX-SMOKE-PASS tap=${TAP}"
    return 0
}

main "$@"
