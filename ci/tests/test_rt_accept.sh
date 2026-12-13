#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/test_rt_accept.sh — ci/gates/rt-accept.sh 的派发与退出码契约
#
# 本门禁只能在目标机上跑，托管 runner 上永远不会被触发，因此它若把参数吞掉、
# 把退出码抹平、或者指向一个不存在的实现，都没有任何一轮流水线会红。本文件
# 用门禁自身预留的 AIRY_RT_CAP / AIRY_RT_LAT 接缝造出五种现场：达标、超阈值、
# 软实发达标、等级不受理、缺测量工具，钉住每一种现场该落到的退出码。
#
# 用法: bash ci/tests/test_rt_accept.sh
# 退出码: 0 全部通过；1 有断言失败。
# ===========================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
GATE="${ROOT}/ci/gates/rt-accept.sh"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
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

mkfake()
{
    local dir="$1" grade="$2" max="$3" cap_rc="$4"

    mkdir -p "${dir}"
    cat >"${dir}/airy-rt-cap" <<EOF
#!/bin/sh
printf '{"grade":"%s"}\n' '${grade}'
exit ${cap_rc}
EOF
    cat >"${dir}/airy-rt-lat" <<EOF
#!/bin/sh
printf '{"max_us":%s}\n' '${max}'
EOF
    chmod +x "${dir}/airy-rt-cap" "${dir}/airy-rt-lat"
}

run()
{
    local dir="$1"
    shift
    AIRY_RT_CAP="${dir}/airy-rt-cap" AIRY_RT_LAT="${dir}/airy-rt-lat" \
        CYCLIC=absent-cyclictest bash "${GATE}" "$@" 2>&1
}

mkfake "${tmp}/ready" ready 40 0
out="$(run "${tmp}/ready")"; rc=$?
check "ready 等级达标" 0 "${rc}" "${out}" "verdict=pass"

out="$(run "${tmp}/ready" --json)"; rc=$?
check "参数透传到判据本体" 0 "${rc}" "${out}" '"verdict":"pass"'

mkfake "${tmp}/over" ready 400 0
out="$(run "${tmp}/over")"; rc=$?
check "超阈值判负" 1 "${rc}" "${out}" "verdict=fail"

mkfake "${tmp}/soft" soft 800 3
out="$(run "${tmp}/soft")"; rc=$?
check "soft 等级按软实时阈值" 0 "${rc}" "${out}" "grade=soft"

mkfake "${tmp}/none" none 0 1
out="$(run "${tmp}/none")"; rc=$?
check "等级不受理时未测量" 4 "${rc}" "${out}" "不接受"

out="$(AIRY_RT_CAP="${tmp}/absent" AIRY_RT_LAT="${tmp}/absent" \
    CYCLIC=absent-cyclictest bash "${GATE}" 2>&1)"; rc=$?
check "缺测量工具时未测量" 4 "${rc}" "${out}" "找不到"

out="$(run "${tmp}/ready" --bogus)"; rc=$?
check "未知参数按用法错误" 2 "${rc}" "${out}" "usage:"

out="$(run "${tmp}/ready" --hard-us 30)"; rc=$?
check "阈值可覆盖" 1 "${rc}" "${out}" "limit=30us"

if [ "${fails}" -eq 0 ]; then
    printf '== %s passed ==\n' "$(basename "$0")"
fi
exit $(( fails > 0 ? 1 : 0 ))
