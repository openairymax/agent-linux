#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/test_field_extract.sh — TUI 实机取证还原的回归
#
# 断言四类情形：正常记录与原始帧被还原成 .field 与 raw/；同一行在日志里
# 出现多次只处理一次；base64 损坏必须判负并指到行；验收剖面下缺少四格中
# 任一格必须判负并指出架构/用例。
#
# 用法: bash ci/tests/test_field_extract.sh
# 退出码: 0 全部通过；1 有断言失败。
# ===========================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
fails=0

FX="${tmp}/fx"
mkdir -p "${FX}/ci/gates" "${FX}/ci/lib"
cp "${ROOT}/ci/gates/field-extract.sh" "${FX}/ci/gates/field-extract.sh"
cp "${ROOT}/ci/lib/log.sh" "${FX}/ci/lib/log.sh"
cp "${ROOT}/ci/lib/profile.sh" "${FX}/ci/lib/profile.sh"

run()
{
    env -u ACCEPTANCE -u LD_LIBRARY_PATH \
        bash "${FX}/ci/gates/field-extract.sh" "$@" 2>&1
}

fail()
{
    printf 'FAIL %s\n%s\n' "$1" "$2" >&2
    fails=$((fails + 1))
}

check()
{
    local name="$1" want="$2" text="$3" out rc
    shift 3
    out="$(run "$@")"
    rc=$?
    if [ "${rc}" -ne "${want}" ]; then
        fail "${name}: rc=${rc} want ${want}" "${out}"
        return
    fi
    case "${out}" in
        *"${text}"*) printf 'ok   %s\n' "${name}" ;;
        *) fail "${name}: 输出缺少「${text}」" "${out}" ;;
    esac
}

# mkfield ARCH CASE RESULT —— 造一条与采集器字段顺序一致的记录。
mkfield()
{
    cat <<EOF
AIRYMAX-TUI-FIELD/1
case=$2
evidence=field
arch=$1
os=AirymaxOS 0.0.5
build=acceptance-test
when=2026-01-01T00:00:00Z
host=acceptance-$1
term=linux
cols=100
rows=30
observed=画面出现测试标记
result=$3
AIRYMAX-TUI-FIELD-END
EOF
}

enc()
{
    printf '%s\n%s\n' "$1" "$2" | base64 | tr -d '\n'
}

leg1="${tmp}/out/leg1/run-usb-1"
mkdir -p "${leg1}"
{
    printf '[  12.3] random kernel line\n'
    printf '[  12.4] run-field.sh[900]: AIRYMAX-FIELD|%s\n' \
        "$(enc x86_64-probe-stale.field "$(mkfield x86_64 probe-stale pass)")"
    printf 'AIRYMAX-FIELD|%s\n' \
        "$(enc raw/x86_64-probe-stale.frame 'plain frame')"
} >"${leg1}/boot.log"
check "还原记录与原始帧" 0 "字段 1 条，帧 1 条" \
    --dir "${tmp}/out/leg1" --out "${tmp}/restore1"
if [ ! -f "${tmp}/restore1/x86_64-probe-stale.field" ]; then
    fail "记录未落盘" "$(ls -R "${tmp}/restore1" 2>/dev/null)"
elif ! grep -qx 'result=pass' "${tmp}/restore1/x86_64-probe-stale.field"; then
    fail "记录缺少 result=pass" \
        "$(cat "${tmp}/restore1/x86_64-probe-stale.field")"
elif [ "$(cat "${tmp}/restore1/raw/x86_64-probe-stale.frame")" != \
        "plain frame" ]; then
    fail "原始帧内容不一致" \
        "$(cat "${tmp}/restore1/raw/x86_64-probe-stale.frame")"
fi

leg2="${tmp}/out/leg2/run-usb-1"
mkdir -p "${leg2}"
dup="$(enc x86_64-render-slow.field "$(mkfield x86_64 render-slow pass)")"
{
    printf '[  12.3] run-field.sh[901]: AIRYMAX-FIELD|%s\n' "${dup}"
    printf 'AIRYMAX-FIELD|%s\n' "${dup}"
    printf '[  12.4] run-field.sh[901]: AIRYMAX-FIELD|%s\n' "${dup}"
} >"${leg2}/boot.log"
check "同一行只处理一次" 0 "字段 1 条" \
    --dir "${tmp}/out/leg2" --out "${tmp}/restore2"

leg3="${tmp}/out/leg3/run-usb-1"
mkdir -p "${leg3}"
{
    printf '[  12.3] random kernel line\n'
    printf 'AIRYMAX-FIELD|@@@notbase64@@@\n'
} >"${leg3}/boot.log"
out="$(run --dir "${tmp}/out/leg3" --out "${tmp}/restore3")"
rc=$?
if [ "${rc}" -ne 1 ]; then
    fail "损坏 base64 必须判负: rc=${rc}" "${out}"
else
    case "${out}" in
        *"boot.log:2: base64 解码失败"*) printf 'ok   base64 损坏判负\n' ;;
        *) fail "损坏 base64 未指到行" "${out}" ;;
    esac
fi

leg4="${tmp}/out/leg4/run-usb-1"
mkdir -p "${leg4}"
{
    printf 'AIRYMAX-FIELD|%s\n' \
        "$(enc x86_64-probe-stale.field "$(mkfield x86_64 probe-stale pass)")"
} >"${leg4}/boot.log"
check "验收剖面缺格判负" 1 "缺少实机用例 x86_64/render-slow" \
    --dir "${tmp}/out/leg4" --out "${tmp}/restore4" --require

if [ "${fails}" -ne 0 ]; then
    printf '%d 条断言失败\n' "${fails}"
    exit 1
fi
printf '全部通过\n'
