#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/gates/image-inputs.sh — 组装入口的互斥输入判定
#
# 用法: ci/gates/image-inputs.sh [--session-probe] [--acceptance]
#
# 两个输入的含义互斥：探针轮按 t 键选会话，验收 ISO 走自动登录，同一份
# ISO 不能同时满足二者。并置时验收腿会拿到一份不自动登录的介质、在 3600
# 秒装机上限里空转，探针轮的取证步又会被验收口径覆盖。
#
# 判据本身是「同一轮不做两件事」，必须在烧任何时间之前落地。它此前是
# workflow 里的一行 `echo …; exit 1`：只能靠云端 job 验证，组合形态还逃过
# 了内联计数（check_workflows 第 1 条），于是这条守卫在评审里不可见。
#
# 退出码: 0 组合合法；1 互斥输入并置；5 参数不满足。
# ===========================================================================
set -uo pipefail

readonly EINVAL=5
# shellcheck source=../lib/log.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../lib" && pwd -P)/log.sh"

probe=0
accept=0

while [ "$#" -gt 0 ]; do
    case "$1" in
        --session-probe) probe=1; shift ;;
        --acceptance)    accept=1; shift ;;
        -h|--help)
            echo "用法: ci/gates/image-inputs.sh [--session-probe] [--acceptance]"
            exit 0
            ;;
        *) err "未知参数: $1"; exit "${EINVAL}" ;;
    esac
done

if [ "${probe}" -eq 1 ] && [ "${accept}" -eq 1 ]; then
    die "session_probe 与 acceptance 互斥：探针按 t 键选会话，验收 ISO 自动登录"
fi
say "组装输入组合合法"
