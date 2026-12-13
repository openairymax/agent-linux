#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/test_release_mode.sh — ci/gates/release-mode.sh 的模式断言回归
#
# 发布链的两条 job 级 `if:` 是整条流水线里唯一没有失败出口的判断：条件不成立
# 时作业直接跳过，日志里只有一行 skipped。本文件钉住每一种输入组合应当落到
# 哪一侧，以及三种会静默跳过的坏输入（带 publish_run 的构建轮、缺
# publish_run 的发布轮、缺 pre_rel 的发布轮）必须判负。
#
# 用法: bash ci/tests/test_release_mode.sh
# 退出码: 0 全部通过；1 有断言失败。
# ===========================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
GATE="${ROOT}/ci/gates/release-mode.sh"
fails=0

ok() { printf 'ok   %s\n' "$*"; }
bad() { printf 'FAIL %s\n' "$*"; fails=$((fails + 1)); }

check()
{
    local name="$1" want="$2" rc="$3" out="$4" needle="$5"

    if [ "${rc}" != "${want}" ]; then
        bad "${name}（rc=${rc}，期望 ${want}）"
        printf '%s\n' "${out}" >&2
        return
    fi
    case "${out}" in
        *"${needle}"*) ok "${name}" ;;
        *)
            bad "${name}（输出缺「${needle}」）"
            printf '%s\n' "${out}" >&2
            ;;
    esac
}

run()
{
    bash "${GATE}" "$@" 2>&1
}

out="$(run --event push --publish-run '' --expect build)"; rc=$?
check "tag 推送是构建轮" 0 "${rc}" "${out}" "发布模式 build（event=push）"

out="$(run --event workflow_dispatch --publish-run '' --expect build)"; rc=$?
check "手动派发不带 publish_run 也是构建轮" 0 "${rc}" "${out}" "发布模式 build"

out="$(run --event workflow_dispatch --publish-run 42335415156 \
    --expect publish --pre-rel false)"; rc=$?
check "带 run id 的派发是发布轮" 0 "${rc}" "${out}" "publish_run=42335415156"

out="$(run --event workflow_dispatch --publish-run 42 --expect publish --pre-rel true)"
rc=$?
check "-rc tag 的发布轮放行" 0 "${rc}" "${out}" "pre_rel=true"

out="$(run --event workflow_dispatch --publish-run 42 --expect build)"; rc=$?
check "构建轮带 publish_run 判负" 1 "${rc}" "${out}" "构建轮不得带 publish_run"

out="$(run --event push --publish-run 42 --expect publish --pre-rel false)"; rc=$?
check "tag 推送不得走重放" 1 "${rc}" "${out}" "只允许由手动派发提供"

out="$(run --event workflow_dispatch --publish-run 42x --expect publish --pre-rel false)"
rc=$?
check "非数字 run id 判负" 1 "${rc}" "${out}" "必须是数字 run id"

out="$(run --event workflow_dispatch --publish-run '' --expect publish --pre-rel false)"
rc=$?
check "发布轮缺 publish_run 判负" 1 "${rc}" "${out}" "缺少 publish_run"

out="$(run --event workflow_dispatch --publish-run 42 --expect publish --pre-rel '')"
rc=$?
check "发布轮缺 pre_rel 判负" 1 "${rc}" "${out}" "缺少 pre_rel"

out="$(run --event workflow_dispatch --publish-run 42 --expect publish --pre-rel False)"
rc=$?
check "pre_rel 取值域外的值判负" 1 "${rc}" "${out}" "必须是 true 或 false"

out="$(run --event release --publish-run '' --expect build)"; rc=$?
check "未知事件判负" 1 "${rc}" "${out}" "未知的触发事件"

out="$(run --publish-run '' --expect build)"; rc=$?
check "缺 --event 按参数错误" 5 "${rc}" "${out}" "缺少 --event"

out="$(run --event push --publish-run '' --expect sign)"; rc=$?
check "未知模式按参数错误" 5 "${rc}" "${out}" "未知的 --expect"

out="$(run --event push --publish-run '' --expect build --bogus)"; rc=$?
check "未知参数按参数错误" 5 "${rc}" "${out}" "未知参数"

if [ "${fails}" -eq 0 ]; then
    printf '== %s passed ==\n' "$(basename "$0")"
fi
exit $(( fails > 0 ? 1 : 0 ))
