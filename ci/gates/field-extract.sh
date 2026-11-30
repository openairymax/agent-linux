#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/gates/field-extract.sh — 从串口 boot.log 还原 TUI 实机取证（.field）
#
# 用法: ci/gates/field-extract.sh --dir DIR --out DIR [--require]
#
# 验收镜像内的 run-field.sh 把每条记录与逐格剥离 ANSI 的原始帧编码成
#   AIRYMAX-FIELD|<base64(路径 + 换行 + 内容)>
# 写到串口。本门禁从 DIR/run-*/boot.log 里把这类行还原到 --out：
#   <arch>-<case>.field   由采集器生成，带 AIRYMAX-TUI-FIELD/1 标记
#   raw/<arch>-<case>.frame
# 同一行在日志里出现两次（journal 原文与 con_serial 各一份）只处理一次。
#
# 判负项：base64 解不开、缺路径行、架构或用例越出发布集合、记录缺标记、
# 记录内 case/arch 与文件名不符。--require（或 ACCEPTANCE=1）还要求每个
# 出现过的架构覆盖全部四格且 result=pass；没有任何记录同样判负。
#
# 目录不存在按「该腿未运行」处理，退出 0，与 tap-extract 一致：装机失败
# 由上一段判红，本段不该因为缺少同一条腿的产物再报一次无关失败。
#
# 退出码: 0 通过；1 判负；5 参数不满足。
# ===========================================================================
set -uo pipefail

# shellcheck source=../lib/log.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../lib" && pwd -P)/log.sh"
# shellcheck source=../lib/profile.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../lib" && pwd -P)/profile.sh"

readonly EINVAL=5
readonly TOKEN='AIRYMAX-FIELD|'
readonly MARK='AIRYMAX-TUI-FIELD/1'
readonly END='AIRYMAX-TUI-FIELD-END'
readonly CASES='probe-stale render-slow tty-small display-zh'

DIR=""
OUT=""
REQUIRE=0
FIELDS=0
FRAMES=0
ARCHS=""

usage()
{
    cat <<'EOF'
用法: ci/gates/field-extract.sh --dir DIR --out DIR [--require]

  --dir DIR      含 run-*/boot.log 的产物目录
  --out DIR      还原 .field 与 raw/ 的目标目录
  --require      每个出现过的架构必须覆盖四格且 result=pass
EOF
}

# has_word WORD LIST —— 词表成员判定；LIST 以空格分隔。
has_word()
{
    case " $2 " in
        *" $1 "*) return 0 ;;
        *) return 1 ;;
    esac
}

# split_path PATH —— 拆出 KIND/ARCH/PCASE；路径越界返回 1。
split_path()
{
    case "$1" in
        raw/x86_64-*.frame|raw/aarch64-*.frame)
            KIND="frame"
            ARCH="${1#raw/}"; ARCH="${ARCH%%-*}"
            PCASE="${1#raw/"${ARCH}"-}"; PCASE="${PCASE%.frame}" ;;
        x86_64-*.field|aarch64-*.field)
            KIND="field"
            ARCH="${1%%-*}"
            PCASE="${1#*-}"; PCASE="${PCASE%.field}" ;;
        *) return 1 ;;
    esac
    return 0
}

# check_body LOG NO PATH BODY ARCH PCASE —— 记录内部一致性；违约项记失败。
check_body()
{
    local log="$1" no="$2" path="$3" body="$4" arch="$5" pcase="$6"
    local first="${body%%$'\n'*}" last="${body##*$'\n'}" got

    [ "${first}" = "${MARK}" ] ||
        bad "${log}:${no}: 记录缺少起始标记: ${path}"
    [ "${last}" = "${END}" ] ||
        bad "${log}:${no}: 记录缺少结束标记: ${path}"
    got="$(printf '%s\n' "${body}" | sed -n 's/^case=//p' | head -n 1)"
    [ "${got}" = "${pcase}" ] ||
        bad "${log}:${no}: case=${got} 与文件名 ${pcase} 不符"
    got="$(printf '%s\n' "${body}" | sed -n 's/^arch=//p' | head -n 1)"
    [ "${got}" = "${arch}" ] ||
        bad "${log}:${no}: arch=${got} 与文件名 ${arch} 不符"
}

# restore LOG NO ENC —— 解码一条线上记录并落盘；违约项记一次失败。
restore()
{
    local log="$1" no="$2" enc="$3" dec path body dest

    if ! dec="$(printf '%s' "${enc}" | base64 -d 2>/dev/null)"; then
        bad "${log}:${no}: base64 解码失败"
        return 0
    fi
    case "${dec}" in
        *$'\n'*) path="${dec%%$'\n'*}"; body="${dec#*$'\n'}" ;;
        *) bad "${log}:${no}: 记录缺少路径行"; return 0 ;;
    esac
    split_path "${path}" ||
        { bad "${log}:${no}: 路径越界: ${path}"; return 0; }
    has_word "${PCASE}" "${CASES}" ||
        { bad "${log}:${no}: 用例越界: ${path}"; return 0; }
    dest="${OUT}/${path}"
    mkdir -p "$(dirname "${dest}")" ||
        { bad "${log}:${no}: 无法创建目录: ${path}"; return 0; }
    printf '%s\n' "${body}" >"${dest}" ||
        { bad "${log}:${no}: 无法写入: ${path}"; return 0; }
    if [ "${KIND}" = "frame" ]; then
        FRAMES=$((FRAMES + 1))
        return 0
    fi
    FIELDS=$((FIELDS + 1))
    check_body "${log}" "${no}" "${path}" "${body}" "${ARCH}" "${PCASE}"
    case " ${ARCHS} " in
        *" ${ARCH} "*) ;;
        *) ARCHS="${ARCHS} ${ARCH}" ;;
    esac
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --dir)
            [ -n "${2:-}" ] || { err "--dir 需要路径"; exit "${EINVAL}"; }
            DIR="$2"; shift 2 ;;
        --out)
            [ -n "${2:-}" ] || { err "--out 需要路径"; exit "${EINVAL}"; }
            OUT="$2"; shift 2 ;;
        --require) REQUIRE=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) err "未知参数: $1"; exit "${EINVAL}" ;;
    esac
done

[ -n "${DIR}" ] || { err "--dir 必填"; exit "${EINVAL}"; }
[ -n "${OUT}" ] || { err "--out 必填"; exit "${EINVAL}"; }
[ "$(airy_profile)" = "1" ] && REQUIRE=1
need_cmd awk base64 sed mkdir dirname find

if [ ! -d "${DIR}" ]; then
    note "未找到 ${DIR}，跳过字段提取"
    exit 0
fi

logs=()
while IFS= read -r log; do
    [ -n "${log}" ] && logs+=("${log}")
done < <(find "${DIR}" -maxdepth 3 -type f -name boot.log -path '*/run-*/*' \
    2>/dev/null | sort)

if [ "${#logs[@]}" -eq 0 ]; then
    note "未找到 run-*/boot.log: ${DIR}"
    exit 0
fi

TMP="$(mktemp -d)" || die "无法创建临时目录"
trap 'rm -rf "${TMP}"' EXIT

for log in "${logs[@]}"; do
    tmp="${TMP}/lines"
    awk -v t="${TOKEN}" '
        {
            i = index($0, t)
            if (!i) next
            line = substr($0, i + length(t))
            sub(/\r$/, "", line)
            if (line == "") next
            if (seen[line]++) next
            printf "%d\t%s\n", NR, line
        }' "${log}" >"${tmp}"
    nf0=${FIELDS}
    nm0=${FRAMES}
    while IFS=$'\t' read -r no enc; do
        [ -n "${enc}" ] || continue
        restore "${log}" "${no}" "${enc}"
    done <"${tmp}"
    say "${log} → ${OUT}（字段 $((FIELDS - nf0)) 条，帧 $((FRAMES - nm0)) 条）"
done

if [ "${REQUIRE}" -eq 1 ]; then
    [ "${FIELDS}" -gt 0 ] || bad "未还原任何实机记录: ${DIR}"
    seen=""
    for arch in ${ARCHS}; do
        case " ${seen} " in
            *" ${arch} "*) continue ;;
        esac
        seen="${seen} ${arch}"
        for want in ${CASES}; do
            file="${OUT}/${arch}-${want}.field"
            [ -f "${file}" ] && grep -qx 'result=pass' "${file}" ||
                bad "缺少实机用例 ${arch}/${want}（result=pass）"
        done
    done
fi

[ "${FAILS}" -eq 0 ] || exit 1
say "字段记录已还原到 ${OUT}（字段 ${FIELDS} 条，帧 ${FRAMES} 条）"
exit 0
