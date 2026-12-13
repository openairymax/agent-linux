#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/gates/gate-set.sh — 十门全集单轮复跑与逐门日志归档（EV-02）
#
# 问题：十条质量门散落在多条流水线里，各自在不同的树、不同的参数下被调用。
# 发行证据要的是「同一棵树、同一轮、十份 gate.log」；把十条流水线各自的
# 绿点拼起来，既证明不了同一轮，也无法在一门失败时读出其余九门的结论。
#
# 做法：按 QG 编号固定一张表，逐门调用 ci/ci.sh <gate>，把该门（含其多个
# 子判据）的输出追加到 ${OUT}/<QG>/gate.log，末尾写 ${OUT}/summary.tsv。
# 摘要一行一门：编号、被调用的判据、合并退出码、结论。
#
# 退出码按最差合并，四态协议不变：任一门 1 → 1；否则任一门 5 → 5；否则
# 任一门 3 → 3；否则 0。3 表示「该门在当前树或参数下不适用」，写进摘要
# 并保留日志，不冒充通过。
#
# --allow-na 只给「归档」场景用：把 3 从退出码里摘出去（摘要仍逐门记为
# 不适用）。QG-04 的判定对象是「一张卡的提交」，提交信息里不带卡号，
# 编排层给不出 --card-range 时它必然退 3；此时把整轮归档判红，等于让一个
# 不适用的门禁阻塞其余八门的证据。
#
# 缺日志即红：某门跑完后 gate.log 不存在或为空，按 5 处理并写明原因。
# 空日志意味着该门没有留下任何可复核的痕迹，与没跑等价。
#
# 用法:
#   ci/gates/gate-set.sh [--out DIR] [--only QG-01,QG-07] [--card-range A..B]
#                        [--allow-na] [--root DIR]
#
# 退出码: 0 全集无判负（--allow-na 时含不适用）；1 至少一门判负；
#         3 至少一门不适用且未给 --allow-na；5 参数或环境不满足（含缺日志）。
# ===========================================================================
set -uo pipefail

SELF="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
# shellcheck source=../lib/log.sh
. "${SELF}/ci/lib/log.sh"

# 十门与施工图 §9 的 QG 表一一对应。QG-05 由两条判据组成（语言政策与
# 代码度量），同编号下顺序执行、合并结论。QG-03 此前只在 ci/lint.sh 与
# 发版自证里被调用，全集复跑缺它，「十门单轮全绿」就少了一条死代码判据。
STEPS=(
    'QG-01|tui-check --kind build'
    'QG-02|no-stub'
    'QG-03|dead-code'
    'QG-04|card-budget'
    'QG-05|lang-lock'
    'QG-05|quality-metrics'
    'QG-06|tui-dock-isolation'
    'QG-07|doc-contract'
    'QG-07|path-contract'
    'QG-08|tui-frame'
    'QG-09|ime-corpus'
    'QG-10|tri-state'
)
readonly IDS=(QG-01 QG-02 QG-03 QG-04 QG-05 QG-06 QG-07 QG-08 QG-09 QG-10)

usage()
{
    sed -n '/^# 用法:/,/^# 退出码:/p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

known()
{
    local id
    for id in "${IDS[@]}"; do
        [ "${id}" = "$1" ] && return 0
    done
    return 1
}

listed()
{
    case ",${only}," in
    *",$1,"*) return 0 ;;
    esac
    return 1
}

norm()
{
    case "$1" in
    0) echo 0 ;;
    3) echo 3 ;;
    5) echo 5 ;;
    *) echo 1 ;;
    esac
}

merge()
{
    local a b
    a="$(norm "$1")"
    b="$(norm "$2")"
    if [ "${a}" -eq 1 ] || [ "${b}" -eq 1 ]; then echo 1; return; fi
    if [ "${a}" -eq 5 ] || [ "${b}" -eq 5 ]; then echo 5; return; fi
    if [ "${a}" -eq 3 ] || [ "${b}" -eq 3 ]; then echo 3; return; fi
    echo 0
}

run_step()
{
    local id="$1" dir="${out}/$1" rc
    local -a argv=()
    read -ra argv <<<"$2"
    if [ "${id}" = "QG-04" ] && [ -n "${range}" ]; then
        argv+=(--range "${range}")
    fi
    mkdir -p "${dir}"
    bash "${root}/ci/ci.sh" "${argv[@]}" >>"${dir}/gate.log" 2>&1
    rc=$?
    return "${rc}"
}

root="${SELF}"
out=""
only=""
range=""
na_ok=0
while [ "$#" -gt 0 ]; do
    case "$1" in
    --out|--only|--card-range|--root)
        [ "$#" -ge 2 ] || { err "$1 需要参数"; exit 5; }
        case "$1" in
        --out) out="$2" ;;
        --only) only="$2" ;;
        --card-range) range="$2" ;;
        --root) root="$2" ;;
        esac
        shift
        ;;
    --allow-na) na_ok=1 ;;
    -h|--help) usage; exit 0 ;;
    *) err "未知参数: $1"; exit 5 ;;
    esac
    shift
done

[ -f "${root}/ci/ci.sh" ] || { err "缺少 ${root}/ci/ci.sh"; exit 5; }
# 默认落在源码树之外：门禁日志是验证残渣，不随源码区沉积。
: "${TMPDIR:=/tmp}"
[ -n "${out}" ] || out="${AIRYMAX_CI_OUT:-${TMPDIR}/airymax-gates}"
mkdir -p "${out}" || { err "无法创建输出目录: ${out}"; exit 5; }

if [ -n "${only}" ]; then
    picks=()
    IFS=',' read -ra picks <<<"${only}"
    for p in "${picks[@]}"; do
        known "${p}" || { err "未知门禁编号: ${p}"; exit 5; }
    done
fi

declare -A rc_of=()
declare -A cmd_of=()
declare -A seen=()
all_rc=0

for step in "${STEPS[@]}"; do
    id="${step%%|*}"
    spec="${step#*|}"
    if [ -n "${only}" ] && ! listed "${id}"; then continue; fi
    seen[${id}]=1
    if [ -n "${cmd_of[${id}]:-}" ]; then
        cmd_of[${id}]="${cmd_of[${id}]} + ${spec}"
    else
        cmd_of[${id}]="${spec}"
    fi
    rc=0
    run_step "${id}" "${spec}" || rc=$?
    rc_of[${id}]="$(merge "${rc_of[${id}]:-0}" "${rc}")"
done

total=0 pass=0 na=0 fail=0 envbad=0
printf '# qg\tsteps\trc\tverdict\n' >"${out}/summary.tsv"
for id in "${IDS[@]}"; do
    [ -n "${seen[${id}]:-}" ] || continue
    total=$((total + 1))
    rc="${rc_of[${id}]:-5}"
    if [ ! -s "${out}/${id}/gate.log" ]; then
        rc=5
        err "${id}: 缺 gate.log（该门没有留下可复核的输出）"
    fi
    case "${rc}" in
    0) verdict="通过"; pass=$((pass + 1)) ;;
    1) verdict="判负"; fail=$((fail + 1)) ;;
    3) verdict="不适用"; na=$((na + 1)) ;;
    *) verdict="环境"; envbad=$((envbad + 1)) ;;
    esac
    printf '%s\t%s\t%s\t%s\n' "${id}" "${cmd_of[${id}]}" "${rc}" "${verdict}" >>"${out}/summary.tsv"
    all_rc="$(merge "${all_rc}" "${rc}")"
done

say "门禁全集：判 ${total} 门，通过 ${pass}，不适用 ${na}，判负 ${fail}，环境失败 ${envbad}"
say "逐门日志与摘要：${out}"
if [ "${na_ok}" -eq 1 ] && [ "${all_rc}" -eq 3 ]; then
    all_rc=0
fi
exit "${all_rc}"
