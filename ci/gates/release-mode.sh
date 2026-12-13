#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/gates/release-mode.sh — 发布链两条作业的模式前置断言
#
# 用法: ci/gates/release-mode.sh --event <push|workflow_dispatch>
#                                --publish-run <run-id|空> --expect <build|publish>
#                                [--pre-rel <true|false>]
#
# 发布链只有两条作业，各自用一条 job 级 `if:` 决定跑不跑：构建轮要求
# publish_run 为空，发布轮要求手动派发且 publish_run 非空。条件写错时没有
# 任何一步会红——整轮流水线安静地跳过发布，或跳过构建去下载不存在的制品，
# 结论要等到「发行页没更新」才被人发现。本门禁把这两个条件所依赖的事实
# 显式化：事件取值域、publish_run 的形态与来源、以及下游分支所读的
# pre_rel 是否真的存在。
#
# pre_rel 必须单独断言：通道清单与 held 阶段都以 `pre_rel == 'false'` 为
# 条件，release-version 一旦不再输出该键（改名或漏写），这两步会静默跳过，
# 发行页照建、prerelease 被当成 false，结果是「没有通道清单、也没停在 held」
# 的正式发布——三处条件各自看都成立，合起来谁都没报错。
#
# 退出码: 0 模式合法；1 模式与输入不一致；5 参数不满足。
# ===========================================================================
set -uo pipefail

readonly EINVAL=5
# shellcheck source=../lib/log.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../lib" && pwd -P)/log.sh"

event=''
run_id=''
pre_rel=''
expect=''

while [ "$#" -gt 0 ]; do
    case "$1" in
        --event)       event="${2:-}"; shift 2 ;;
        --publish-run) run_id="${2:-}"; shift 2 ;;
        --pre-rel)     pre_rel="${2:-}"; shift 2 ;;
        --expect)      expect="${2:-}"; shift 2 ;;
        -h|--help)
            echo "用法: ci/gates/release-mode.sh --event <push|workflow_dispatch> --publish-run <run-id|空> --expect <build|publish> [--pre-rel <true|false>]"
            exit 0
            ;;
        *) err "未知参数: $1"; exit "${EINVAL}" ;;
    esac
done

[ -n "${event}" ] || { err "缺少 --event"; exit "${EINVAL}"; }
[ -n "${expect}" ] || { err "缺少 --expect"; exit "${EINVAL}"; }

case "${event}" in
    push|workflow_dispatch) ;;
    *) die "未知的触发事件: ${event}（发布链只认 tag 推送与手动派发）" ;;
esac

case "${expect}" in
    build|publish) ;;
    *) err "未知的 --expect: ${expect}（只认 build 或 publish）"; exit "${EINVAL}" ;;
esac

# run id 必须能原样交给 download-artifact 的 run-id：带非数字时那一步会在
# 取制品时才以 HTTP 404 失败，与本处的「给错了什么」无关。
if [ -n "${run_id}" ]; then
    case "${run_id}" in
        *[!0-9]*) die "publish_run 必须是数字 run id: ${run_id}" ;;
    esac
    [ "${event}" = workflow_dispatch ] ||
        die "publish_run 只允许由手动派发提供（当前事件 ${event}）"
fi

if [ "${expect}" = build ]; then
    [ -z "${run_id}" ] ||
        die "构建轮不得带 publish_run（${run_id}）：重放路径只下载既有制品，不重新构建"
    say "发布模式 build（event=${event}）"
    exit 0
fi

[ -n "${run_id}" ] ||
    die "发布轮缺少 publish_run：手动派发必须指明要重放的构建轮"
case "${pre_rel}" in
    true|false) ;;
    '')
        die "发布轮缺少 pre_rel：release-version 未输出该键，通道清单与 held 阶段会被静默跳过"
        ;;
    *) die "pre_rel 必须是 true 或 false: ${pre_rel}" ;;
esac
say "发布模式 publish（event=${event}，publish_run=${run_id}，pre_rel=${pre_rel}）"
