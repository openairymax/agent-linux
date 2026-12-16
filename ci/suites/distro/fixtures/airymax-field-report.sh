#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# airymax-field-report.sh — 验收 ISO 的 TUI 实机取证转发
#
# 会话内 run-field.sh 把 AIRYMAX-FIELD| 行写入 stream，并在完成后写 done
# （内容为本轮 boot_id）。本单元在 airymax-smoke-report.service 之前运行，
# 等 done 与当前开机对齐后把 stream 原文逐行转发到串口，保证
# install-test.sh 命中 AIRYMAX-SMOKE-PASS 之前字段记录已经落盘。
#
# 超时或驱动缺失一律退出 0：取证缺失由宿主侧 field-extract --require
# 判负；本单元失败只会让 boot_health 把冒烟一并判红，两个判定混在一起
# 就看不出缺的是哪一项。等待分两段：先等会话建立（驱动是会话自启拉起
# 的，报告单元却与图形目标并行启动），再按驱动自身的耗时等 done。两段
# 各自超时都打一行诊断，缺失原因不再只能从「0 条记录」反推。
# ===========================================================================
set -uo pipefail

BOOT_STATE="${AIRYMAX_BOOT_STATE:-/usr/lib/airymaxos/desktop/boot_state.sh}"
if [ ! -r "${BOOT_STATE}" ]; then
    printf 'AIRYMAX-FIELD-REPORT reason=boot-state\n' >&2
    exit 0
fi
# shellcheck source=../../desktop/boot_state.sh
. "${BOOT_STATE}"

readonly DIR="${AIRYMAX_FIELD_DIR:-/var/log/airymax/field}"
readonly DONE="${DIR}/done"
readonly STREAM="${DIR}/stream"
readonly STEP=2
readonly BOOT_ID_FILE="${AIRYMAX_BOOT_ID_FILE:-/proc/sys/kernel/random/boot_id}"
readonly SESS_USER="${AIRYMAX_SESSION_USER:-amuser}"
case "$(uname -m)" in
    aarch64)
        WAIT="${AIRYMAX_FIELD_WAIT:-1200}"
        SESS_WAIT="${AIRYMAX_SESSION_WAIT:-1200}"
        ;;
    *)
        WAIT="${AIRYMAX_FIELD_WAIT:-1100}"
        SESS_WAIT="${AIRYMAX_SESSION_WAIT:-300}"
        ;;
esac
readonly WAIT SESS_WAIT

boot_id()
{
    local id=
    [ -r "${BOOT_ID_FILE}" ] && read -r id <"${BOOT_ID_FILE}"
    printf '%s' "${id}"
}

wait_done()
{
    local want waited=0
    want="$(boot_id)"
    [ -n "${want}" ] || return 1
    while :; do
        [ -r "${DONE}" ] && [ "$(cat "${DONE}")" = "${want}" ] && return 0
        [ "${waited}" -ge "${WAIT}" ] && return 1
        sleep "${STEP}"
        waited=$((waited + STEP))
    done
}

forward()
{
    printf '%s\n' "$1"
    con_serial "$1"
}

emit_all()
{
    local line
    while IFS= read -r line; do
        [ -n "${line}" ] || continue
        forward "${line}"
    done <"${STREAM}"
}

main()
{
    if ! sess_wait "${SESS_USER}" "${SESS_WAIT}"; then
        forward "AIRYMAX-FIELD-REPORT reason=no-session user=${SESS_USER} cap=${SESS_WAIT}"
        return 0
    fi
    if ! wait_done; then
        forward "AIRYMAX-FIELD-REPORT reason=timeout cap=${WAIT} dir=${DIR}"
        return 0
    fi
    [ -r "${STREAM}" ] || return 0
    emit_all
    return 0
}

main "$@"
exit 0
