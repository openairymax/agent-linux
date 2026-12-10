#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/test_field_extract.sh — TUI 实机取证还原的回归
#
# 断言十三类情形：正常记录与原始帧被还原成 .field 与 raw/；同一行在日志里
# 出现多次只处理一次；base64 损坏必须判负并指到行；验收剖面下缺少四格中
# 任一格必须判负并指出架构/用例；分块帧能按 rid 重组；转发副本被截断时
# 不连累直写副本；console 抹掉换行导致两条记录粘在同一行时按令牌拆开；
# 空正文的原始帧仍按记录还原，不与「缺少路径行」混淆；直读面审计按记录
# 还原；审计缺判定行必须判负；验收剖面下审计是必需项，缺席或未 pass 必须
# 判负。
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

# chunked RID PAYLOAD —— 按生产端的定长分块格式输出一条记录的各块。
chunked()
{
    local rid="$1" pl="$2" b64 n i
    b64="$(printf '%s' "${pl}" | base64 | tr -d '\n')"
    n=$(( (${#b64} + 511) / 512 ))
    for ((i = 0; i < n; i++)); do
        printf 'AIRYMAX-FIELD-CHUNK|%s|%d/%d|%s\n' \
            "${rid}" "$((i + 1))" "${n}" "${b64:$((i * 512)):512}"
    done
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

leg5="${tmp}/out/leg5/run-usb-1"
mkdir -p "${leg5}"
{
    printf '[  12.3] random kernel line\n'
    chunked a1b2c3d4 \
        "raw/x86_64-probe-stale.frame"$'\n'"plain chunk frame"
    chunked e5f6a7b8 \
        "x86_64-probe-stale.field"$'\n'"$(mkfield x86_64 probe-stale pass)"
} >"${leg5}/boot.log"
check "分块按序重组" 0 "字段 1 条，帧 1 条" \
    --dir "${tmp}/out/leg5" --out "${tmp}/restore5"
if [ "$(cat "${tmp}/restore5/raw/x86_64-probe-stale.frame" 2>/dev/null)" != \
        "plain chunk frame" ]; then
    fail "分块帧内容不一致" "$(ls -R "${tmp}/restore5" 2>/dev/null)"
elif ! grep -qx 'result=pass' "${tmp}/restore5/x86_64-probe-stale.field"; then
    fail "分块记录缺少 result=pass" \
        "$(cat "${tmp}/restore5/x86_64-probe-stale.field" 2>/dev/null)"
fi

leg6="${tmp}/out/leg6/run-usb-1"
mkdir -p "${leg6}"
{
    printf '[  12.4] run-field.sh[901]: AIRYMAX-FIELD|@@@trunc\n'
    chunked c0ffee01 \
        "x86_64-render-slow.field"$'\n'"$(mkfield x86_64 render-slow pass)"
} >"${leg6}/boot.log"
out="$(run --dir "${tmp}/out/leg6" --out "${tmp}/restore6")"
rc=$?
if [ "${rc}" -ne 0 ]; then
    fail "截断转发副本不应判负: rc=${rc}" "${out}"
elif ! grep -qx 'result=pass' "${tmp}/restore6/x86_64-render-slow.field"; then
    fail "截断副本吞掉了直写记录" "${out}"
else
    printf 'ok   截断转发副本降级为注记\n'
fi

leg7="${tmp}/out/leg7/run-usb-1"
mkdir -p "${leg7}"
big="$(printf '%2000s' '' | tr ' ' A)"
{
    chunked d00dfeed "raw/x86_64-render-slow.frame"$'\n'"${big}" | sed '2d'
} >"${leg7}/boot.log"
out="$(run --dir "${tmp}/out/leg7" --out "${tmp}/restore7")"
rc=$?
if [ "${rc}" -ne 1 ]; then
    fail "缺块必须判负: rc=${rc}" "${out}"
else
    case "${out}" in
        *"缺块 2（共"*) printf 'ok   缺块判负并指到序号\n' ;;
        *) fail "缺块未指到序号" "${out}" ;;
    esac
fi

leg8="${tmp}/out/leg8/run-usb-1"
mkdir -p "${leg8}"
{
    printf 'AIRYMAX-FIELD|%sAIRYMAX-FIELD|%s\n' \
        "$(enc raw/x86_64-probe-stale.frame 'merged frame')" \
        "$(enc x86_64-probe-stale.field "$(mkfield x86_64 probe-stale pass)")"
} >"${leg8}/boot.log"
check "同行粘连的两条记录被拆开" 0 "字段 1 条，帧 1 条" \
    --dir "${tmp}/out/leg8" --out "${tmp}/restore8"
if [ "$(cat "${tmp}/restore8/raw/x86_64-probe-stale.frame" 2>/dev/null)" != \
        "merged frame" ]; then
    fail "粘连行的帧未还原" "$(ls -R "${tmp}/restore8" 2>/dev/null)"
elif ! grep -qx 'result=pass' "${tmp}/restore8/x86_64-probe-stale.field"; then
    fail "粘连行的记录未还原" \
        "$(cat "${tmp}/restore8/x86_64-probe-stale.field" 2>/dev/null)"
fi

leg9="${tmp}/out/leg9/run-usb-1"
mkdir -p "${leg9}"
{
    printf 'AIRYMAX-FIELD|%s\n' \
        "$(printf '%s\n' 'raw/x86_64-tty-small.frame' | base64 | tr -d '\n')"
    printf 'AIRYMAX-FIELD|%s\n' \
        "$(enc x86_64-tty-small.field "$(mkfield x86_64 tty-small pass)")"
} >"${leg9}/boot.log"
check "空原始帧仍按记录还原" 0 "字段 1 条，帧 1 条" \
    --dir "${tmp}/out/leg9" --out "${tmp}/restore9"
if [ ! -f "${tmp}/restore9/raw/x86_64-tty-small.frame" ]; then
    fail "空帧未落盘" "$(ls -R "${tmp}/restore9" 2>/dev/null)"
elif [ -n "$(cat "${tmp}/restore9/raw/x86_64-tty-small.frame")" ]; then
    fail "空帧内容不为空" \
        "$(cat "${tmp}/restore9/raw/x86_64-tty-small.frame")"
fi

leg10="${tmp}/out/leg10/run-usb-1"
mkdir -p "${leg10}"
{
    chunked b10c0de1 \
        "raw/x86_64-syscalls.audit"$'\n'"AIRYMAX-TUI-AUDIT verdict=pass opens=0"
    chunked b10c0de2 \
        "x86_64-probe-stale.field"$'\n'"$(mkfield x86_64 probe-stale pass)"
} >"${leg10}/boot.log"
check "直读审计按记录还原" 0 "审计 1 条" \
    --dir "${tmp}/out/leg10" --out "${tmp}/restore10"
if ! grep -qx 'AIRYMAX-TUI-AUDIT verdict=pass opens=0' \
        "${tmp}/restore10/raw/x86_64-syscalls.audit" 2>/dev/null; then
    fail "审计未落盘" "$(ls -R "${tmp}/restore10" 2>/dev/null)"
fi

leg11="${tmp}/out/leg11/run-usb-1"
mkdir -p "${leg11}"
{
    chunked b10c0de3 \
        "raw/x86_64-syscalls.audit"$'\n'"no verdict line"
} >"${leg11}/boot.log"
check "审计缺判定行判负" 1 "审计记录缺少判定行" \
    --dir "${tmp}/out/leg11" --out "${tmp}/restore11"

# cells ARCH —— 造齐四格记录，供验收剖面的审计断言使用。
cells()
{
    local arch="$1" case_
    for case_ in probe-stale render-slow tty-small display-zh; do
        printf 'AIRYMAX-FIELD|%s\n' \
            "$(enc "${arch}-${case_}.field" "$(mkfield "${arch}" "${case_}" pass)")"
    done
}

leg12="${tmp}/out/leg12/run-usb-1"
mkdir -p "${leg12}"
{
    cells x86_64
    printf 'AIRYMAX-FIELD|%s\n' "$(enc raw/x86_64-syscalls.audit \
        'AIRYMAX-TUI-AUDIT verdict=pass opens=12 self=2')"
} >"${leg12}/boot.log"
check "验收剖面审计通过" 0 "字段记录已还原" \
    --dir "${tmp}/out/leg12" --out "${tmp}/restore12" --require

leg13="${tmp}/out/leg13/run-usb-1"
mkdir -p "${leg13}"
{
    cells x86_64
    printf 'AIRYMAX-FIELD|%s\n' "$(enc raw/x86_64-syscalls.audit \
        "$(printf '%s\n' 'AIRYMAX-TUI-AUDIT violation path=/sys/class/drm' \
            'AIRYMAX-TUI-AUDIT verdict=fail opens=9 violations=1')")"
} >"${leg13}/boot.log"
check "审计未通过必须判负" 1 "直读面审计未通过 x86_64" \
    --dir "${tmp}/out/leg13" --out "${tmp}/restore13" --require

leg14="${tmp}/out/leg14/run-usb-1"
mkdir -p "${leg14}"
{
    cells x86_64
} >"${leg14}/boot.log"
check "验收剖面缺审计必须判负" 1 "缺少直读面审计 x86_64" \
    --dir "${tmp}/out/leg14" --out "${tmp}/restore14" --require

if [ "${fails}" -ne 0 ]; then
    printf '%d 条断言失败\n' "${fails}"
    exit 1
fi
printf '全部通过\n'
