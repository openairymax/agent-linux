#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/unit/test_log_lib.sh — ci/lib/log.sh 公共原语的接口契约回归
#
# 判据：cleanup 在 TMP 未设或为空时静默返回、设值时删除临时目录；
# need_arg 取到非空值不退出、空值或缺席退 5 并报告选项名；has_word 只按
# 整词判定，不把子串当成员；expect 相等不退出、不等按断言失败退 1 并
# 带上标签与两个退出码。全部在 set -u 下执行，防止未绑定变量被静默吞掉。
#
# 用法: bash ci/tests/unit/test_log_lib.sh
# 退出码: 0 全部通过；1 有断言失败。
# ===========================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd -P)"
LIB="${ROOT}/ci/lib/log.sh"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
fails=0

# run_lib SNIPPET [ARG...] —— 以 set -u 起干净子壳，结果在 ${rc}／${out}。
run_lib()
{
    local snippet="$1"
    shift
    out="$(bash -c "set -u; . \"\$1\"; ${snippet}" _ "${LIB}" "$@" 2>&1)"
    rc=$?
}

verdict()
{
    local label="$1" got="$2" want="$3" body="${4:-}"
    if [ "${got}" = "${want}" ]; then
        printf 'ok   %s\n' "${label}"
    else
        printf 'FAIL %s: got=%s want=%s\n%s\n' \
            "${label}" "${got}" "${want}" "${body}" >&2
        fails=$((fails + 1))
    fi
}

run_lib 'TMP=""; cleanup; echo done'
verdict "cleanup 空 TMP 静默" "${rc}:${out}" "0:done"

run_lib 'unset TMP; cleanup; echo done'
verdict "cleanup 未设 TMP 静默" "${rc}:${out}" "0:done"

gone="${tmp}/gone"
mkdir -p "${gone}"
run_lib 'TMP="$2"; cleanup' "${gone}"
if [ -e "${gone}" ]; then
    verdict "cleanup 删除 TMP 目录" "still-there" "removed"
else
    verdict "cleanup 删除 TMP 目录" "removed" "removed"
fi

run_lib 'need_arg --out "$2"; echo accepted' value
verdict "need_arg 有值放行" "${rc}:${out}" "0:accepted"

run_lib 'need_arg --out "$2"' ""
verdict "need_arg 空值退 5" "${rc}" "5"
case "${out}" in
    *"--out 需要参数值"*) ;;
    *) verdict "need_arg 空值报选项名" "${out}" "含 --out 需要参数值" ;;
esac

run_lib 'need_arg --out'
verdict "need_arg 缺参数退 5" "${rc}" "5"

run_lib 'has_word b "a b c" && echo member'
verdict "has_word 命中整词" "${rc}:${out}" "0:member"

run_lib 'has_word ab "a b c" || echo absent'
verdict "has_word 不认子串" "${rc}:${out}" "0:absent"

run_lib 'has_word "" "a b" || echo absent'
verdict "has_word 空词不命中" "${rc}:${out}" "0:absent"

run_lib 'expect 0 0 "退出码"; echo passed'
verdict "expect 相等放行" "${rc}:${out}" "0:passed"

run_lib 'expect 3 2 "开关"'
verdict "expect 不等退 1" "${rc}" "1"
case "${out}" in
    *"开关: 退出码 3，应为 2"*) ;;
    *) verdict "expect 不等报标签与两码" "${out}" "含断言上下文" ;;
esac

if [ "${fails}" -ne 0 ]; then
    printf '%d 条断言失败\n' "${fails}"
    exit 1
fi
printf '全部通过\n'
