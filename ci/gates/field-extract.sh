#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/gates/field-extract.sh — 从串口 boot.log 还原 TUI 实机取证（.field）
#
# 用法: ci/gates/field-extract.sh --dir DIR --out DIR [--require]
#
# 验收镜像内的 run-field.sh 把每条记录与逐格剥离 ANSI 的原始帧编码后写
# 串口，按定长分块下发：
#   AIRYMAX-FIELD-CHUNK|<rid>|<seq>/<total>|<base64 片段>
# 每块单独可解码，本门禁按 rid 重组到 --out：
#   <arch>-<case>.field   由采集器生成，带 AIRYMAX-TUI-FIELD/1 标记
#   raw/<arch>-<case>.frame
#   raw/<arch>-syscalls.audit  TUI 直读面的 syscall 审计（验收剖面下必需）
#
# 分块的必要性来自 console 的长度限制：数 KB 的单行经 journal 转发时会
# 被内核拆成多条记录，拆出的尾行丢掉前缀后无法还原。短块远低于该上限，
# 且缺块能精确指到 rid 与序号。
#
# 旧单行格式 AIRYMAX-FIELD|<base64(路径 + 换行 + 内容)> 仍然接受，便于用
# 既有验收产物复跑本门禁；验收剖面除外——审计是必需项，修复前没有审计的
# 产物不能用 --require 复跑。
#
# 同一条记录在日志里出现两次：脚本 stdout 经 journal 转发（行首带
# 「[时间] 标识[pid]: 」前缀），con_serial 直写（行首即令牌）。转发副本
# 可能被截断，因此带前缀的行解码或落盘失败只记注记，行首即令牌的行才
# 判负。同一行重复出现只处理一次。
#
# 审计不按用例计，也不参与四格覆盖，但它是判据而不是旁证：采集端每轮都发
# 一条，缺 strace 时发 verdict=skip 而不是空。验收剖面（--require）下每个
# 出现过的架构都必须有审计且 verdict=pass——没有证据不等于通过。
#
# 判负项：无前缀的行 base64 解不开、缺路径行、架构或用例越出发布集合、
# 记录缺标记、记录内 case/arch 与文件名不符、审计记录没有判定行、分块缺块
# 或越界。--require（或 ACCEPTANCE=1）还要求每个出现过的架构覆盖全部四格
# 且 result=pass，并附一条 verdict=pass 的审计；没有任何记录同样判负。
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
readonly CHUNK='AIRYMAX-FIELD-CHUNK|'
readonly MARK='AIRYMAX-TUI-FIELD/1'
readonly END='AIRYMAX-TUI-FIELD-END'
readonly CASES='probe-stale render-slow tty-small display-zh'
readonly MAXCHUNK=256

DIR=""
OUT=""
REQUIRE=0
FIELDS=0
FRAMES=0
AUDITS=0
ARCHS=""
AUDITED=""
AVERD=""
STRICT=1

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

# judge MSG... —— 按当前行的来源决定判负还是注记。
#
# 行首即令牌的是直写副本，损坏即判负；带 journal 前缀的是转发副本，
# 截断是 console 的行为而非记录本身，只记注记。
judge()
{
    if [ "${STRICT}" -eq 1 ]; then
        bad "$@"
    else
        note "$@"
    fi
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
        raw/x86_64-syscalls.audit|raw/aarch64-syscalls.audit)
            KIND="audit"
            ARCH="${1#raw/}"; ARCH="${ARCH%%-*}" ;;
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
        judge "${log}:${no}: 记录缺少起始标记: ${path}"
    [ "${last}" = "${END}" ] ||
        judge "${log}:${no}: 记录缺少结束标记: ${path}"
    got="$(printf '%s\n' "${body}" | sed -n 's/^case=//p' | head -n 1)"
    [ "${got}" = "${pcase}" ] ||
        judge "${log}:${no}: case=${got} 与文件名 ${pcase} 不符"
    got="$(printf '%s\n' "${body}" | sed -n 's/^arch=//p' | head -n 1)"
    [ "${got}" = "${arch}" ] ||
        judge "${log}:${no}: arch=${got} 与文件名 ${arch} 不符"
}

# take_body LOG NO PAYLOAD —— 拆出路径行与正文；缺路径行判负并返回 1。
#
# 命令替换会吃掉末尾换行，空正文（例如亮屏前抓到的空帧）就退化成
# 「只有路径行」，与真正缺路径行无法区分。追加哨兵再剥掉，保留原文。
take_body()
{
    local log="$1" no="$2" payload="$3" body

    body="$(cat "${payload}"; printf x)"
    body="${body%x}"
    case "${body}" in
        *$'\n'*) PAY_PATH="${body%%$'\n'*}"
                 PAY_BODY="${body#*$'\n'}"
                 PAY_BODY="${PAY_BODY%$'\n'}" ;;
        *) judge "${log}:${no}: 记录缺少路径行"; return 1 ;;
    esac
}

# store_field LOG NO PATH BODY —— 落到目标目录；建目录或写入失败判负。
store_field()
{
    local log="$1" no="$2" path="$3" body="$4" dest="${OUT}/$3"

    mkdir -p "$(dirname "${dest}")" ||
        { judge "${log}:${no}: 无法创建目录: ${path}"; return 1; }
    printf '%s\n' "${body}" >"${dest}" ||
        { judge "${log}:${no}: 无法写入: ${path}"; return 1; }
}

mark_arch()
{
    case " ${ARCHS} " in
        *" ${1} "*) ;;
        *) ARCHS="${ARCHS} ${1}" ;;
    esac
}

# land_case LOG NO PATH BODY —— 落盘字段并用例校验，帧记录只计数不校验。
land_case()
{
    local log="$1" no="$2" path="$3" body="$4"

    has_word "${PCASE}" "${CASES}" ||
        { judge "${log}:${no}: 用例越界: ${path}"; return 0; }
    store_field "${log}" "${no}" "${path}" "${body}" || return 0
    if [ "${KIND}" = "frame" ]; then
        FRAMES=$((FRAMES + 1))
        return 0
    fi
    FIELDS=$((FIELDS + 1))
    check_body "${log}" "${no}" "${path}" "${body}" "${ARCH}" "${PCASE}"
    mark_arch "${ARCH}"
}

# land LOG NO PAYLOAD —— 把「路径行 + 正文」落盘并校验内部一致性。
land()
{
    local log="$1" no="$2" payload="$3"

    take_body "${log}" "${no}" "${payload}" || return 0
    split_path "${PAY_PATH}" ||
        { judge "${log}:${no}: 路径越界: ${PAY_PATH}"; return 0; }
    if [ "${KIND}" = "audit" ]; then
        land_audit "${log}" "${no}" "${PAY_PATH}" "${PAY_BODY}"
        return 0
    fi
    land_case "${log}" "${no}" "${PAY_PATH}" "${PAY_BODY}"
}

# audit_verdict ARCH —— 取该架构审计的结论词；没有记录时为空。
audit_verdict()
{
    local pair
    for pair in ${AVERD}; do
        case "${pair}" in
            "${1}="*) printf '%s' "${pair#*=}"; return 0 ;;
        esac
    done
}

# land_audit LOG NO PATH BODY —— 落盘直读面审计并校验判定行。
#
# 审计不按用例计，也不参与 --require 的四格覆盖：它是每个架构一条的判据，
# 由验收段单独核对是否存在且 verdict=pass。判定词由工具给出（pass/fail/
# empty/skip），本门禁只核形态与结论，不重算工具的判据。
land_audit()
{
    local log="$1" no="$2" path="$3" body="$4" dest="${OUT}/$3" vd

    vd="$(printf '%s\n' "${body}" |
        sed -n 's/^AIRYMAX-TUI-AUDIT verdict=\([a-z]*\).*/\1/p' | tail -n 1)"
    [ -n "${vd}" ] ||
        { judge "${log}:${no}: 审计记录缺少判定行: ${path}"; return 0; }
    mkdir -p "$(dirname "${dest}")" &&
        printf '%s\n' "${body}" >"${dest}" ||
        { judge "${log}:${no}: 无法写入: ${path}"; return 0; }
    AUDITS=$((AUDITS + 1))
    AUDITED="${AUDITED} ${ARCH}"
    AVERD="${AVERD} ${ARCH}=${vd}"
}

# restore LOG NO BARE ENC —— 解码一条旧单行记录并落盘。
#
# 旧格式没有分块边界，console 可能在记录中间截断它、或在尾部粘上一段
# 内核前缀。只取前导 base64 字符：遇到第一个非字母表字符即视为残段，
# 跳过并注记——残缺的副本不是证据，完整副本若存在会另有一行；整段都
# 不是 base64 的仍是判负项，它指向采集端编码错误而非传输截断。
restore()
{
    local log="$1" no="$2" bare="$3" enc="$4"
    local payload="${TMP}/one" run rest

    STRICT="${bare}"
    run="${enc%%[!A-Za-z0-9+/=]*}"
    rest="${enc#"${run}"}"
    if [ -z "${run}" ] || [ "${#run}" -lt 8 ]; then
        judge "${log}:${no}: base64 解码失败"
        return 0
    fi
    if [ -n "${rest}" ]; then
        note "${log}:${no}: 记录被 console 截断或干扰，跳过"
        return 0
    fi
    if ! printf '%s' "${run}" | base64 -d >"${payload}" 2>/dev/null; then
        judge "${log}:${no}: base64 解码失败"
        return 0
    fi
    land "${log}" "${no}" "${payload}"
}

# chunk_id LOG NO REST —— 拆出分块标识；形态违约时按来源判负或注记。
chunk_id()
{
    local log="$1" no="$2"

    CH_RID="${3%%|*}"
    case "${CH_RID}" in
        ""|*[!0-9a-f]*)
            judge "${log}:${no}: 分块标识非法: ${CH_RID}"
            return 1 ;;
    esac
    CH_REST="${3#*|}"
}

# chunk_seq LOG NO REST —— 拆出序号、总数与片段；形态违约时判负或注记。
chunk_seq()
{
    local log="$1" no="$2"

    case "${3}" in
        */*) CH_SEQ="${3%%/*}"; CH_TOTAL="${3#*/}" ;;
        *)
            judge "${log}:${no}: 分块缺少序号: ${CH_RID}"
            return 1 ;;
    esac
    CH_PIECE="${CH_TOTAL#*|}"
    CH_TOTAL="${CH_TOTAL%%|*}"
    case "${CH_SEQ}${CH_TOTAL}" in
        ""|*[!0-9]*)
            judge "${log}:${no}: 分块序号非法: ${CH_RID}"
            return 1 ;;
    esac
}

# chunk_span —— 序号与总数都在允许范围内。
chunk_span()
{
    [ "${CH_TOTAL}" -ge 1 ] && [ "${CH_TOTAL}" -le "${MAXCHUNK}" ] &&
        [ "${CH_SEQ}" -ge 1 ] && [ "${CH_SEQ}" -le "${CH_TOTAL}" ]
}

# chunk_dir LOG NO —— 建立分块目录并校验总数一致；失败返回 1。
chunk_dir()
{
    local log="$1" no="$2" dir="${TMP}/chunk/${CH_RID}"

    mkdir -p "${dir}" ||
        { judge "${log}:${no}: 无法创建分块目录: ${CH_RID}"; return 1; }
    if [ -f "${dir}/total" ] &&
        [ "$(cat "${dir}/total")" != "${CH_TOTAL}" ]; then
        judge "${log}:${no}: 分块总数不一致: ${CH_RID}"
        return 1
    fi
    printf '%s' "${CH_TOTAL}" >"${dir}/total"
    CH_DIR="${dir}"
}

# chunk_put LOG NO BARE —— 暂存一块；重复块保留首份，解码失败清掉残片。
chunk_put()
{
    local log="$1" no="$2" bare="$3" file="${CH_DIR}/${CH_SEQ}"

    [ -f "${file}" ] && return 0
    if ! printf '%s' "${CH_PIECE}" | base64 -d >"${file}" 2>/dev/null; then
        rm -f "${file}"
        judge "${log}:${no}: 分块 base64 解码失败: ${CH_RID} ${CH_SEQ}/${CH_TOTAL}"
        return 0
    fi
    printf '%s' "${no}" >"${file}.line"
    printf '%s' "${bare}" >"${file}.bare"
}

# store_chunk LOG NO BARE REST —— 解码一块并暂存，等待按 rid 重组。
store_chunk()
{
    local log="$1" no="$2" bare="$3"

    STRICT="${bare}"
    chunk_id "${log}" "${no}" "${4}" || return 0
    chunk_seq "${log}" "${no}" "${CH_REST}" || return 0
    if ! chunk_span; then
        judge "${log}:${no}: 分块序号越界: ${CH_RID} ${CH_SEQ}/${CH_TOTAL}"
        return 0
    fi
    chunk_dir "${log}" "${no}" || return 0
    chunk_put "${log}" "${no}" "${bare}"
}

# assemble LOG —— 把本日志暂存的分块按 rid 与序号拼回一条记录。
#
# chunk_strict DIR —— 任一块带行首令牌即为严格模式，回显 0/1。
chunk_strict()
{
    local dir="$1" flag

    for flag in "${dir}"/*.bare; do
        [ -f "${flag}" ] || continue
        if [ "$(cat "${flag}")" = "1" ]; then
            printf 1
            return 0
        fi
    done
    printf 0
}

# chunk_join DIR TOTAL PAYLOAD —— 按序号拼接分块到 PAYLOAD，回显缺块序号串。
chunk_join()
{
    local dir="$1" total="$2" payload="$3" seq miss=""

    : >"${payload}"
    for seq in $(seq 1 "${total}"); do
        if [ -f "${dir}/${seq}" ]; then
            cat "${dir}/${seq}" >>"${payload}"
        else
            miss="${miss} ${seq}"
        fi
    done
    printf '%s' "${miss}"
}

# 任一块带行首令牌，说明直写副本在，缺块即判负；全部带前缀时只是转发
# 副本残缺，按注记处理，覆盖缺口交给 --require 的总体判据。
assemble()
{
    local log="$1" dir rid total payload miss

    for dir in "${TMP}"/chunk/*; do
        [ -d "${dir}" ] || continue
        rid="${dir##*/}"
        total="$(cat "${dir}/total" 2>/dev/null)"
        [ -n "${total}" ] || continue
        STRICT="$(chunk_strict "${dir}")"
        payload="${dir}/payload"
        miss="$(chunk_join "${dir}" "${total}" "${payload}")"
        if [ -n "${miss}" ]; then
            judge "${log}: 记录 ${rid} 缺块${miss}（共 ${total}）"
            continue
        fi
        land "${log}" "$(cat "${dir}/1.line" 2>/dev/null || printf 0)" \
            "${payload}"
    done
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
need_cmd awk base64 sed mkdir dirname find cat seq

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
    rm -rf "${TMP}/chunk"
    mkdir -p "${TMP}/chunk" || die "无法创建分块暂存目录"
    tmp="${TMP}/lines"
    awk -v s="${TOKEN}" -v c="${CHUNK}" '
        function nexttok(line, from,    ic, is, p)
        {
            ic = 0; is = 0
            p = index(substr(line, from), c)
            if (p) ic = from + p - 1
            p = index(substr(line, from), s)
            if (p) is = from + p - 1
            if (ic && (!is || ic < is)) return ic
            return is
        }
        {
            line = $0
            sub(/\r$/, "", line)
            start = nexttok(line, 1)
            while (start) {
                if (substr(line, start, length(c)) == c) {
                    tok = c; kind = "C"
                } else {
                    tok = s; kind = "S"
                }
                b = start + length(tok)
                e = nexttok(line, b)
                if (e) seg = substr(line, b, e - b)
                else seg = substr(line, b)
                if (seg != "" && !seen[seg]++)
                    printf "%s\t%d\t%d\t%s\n", kind, NR, \
                        (start == 1 ? 1 : 0), seg
                start = e
            }
        }' "${log}" >"${tmp}"
    nf0=${FIELDS}
    nm0=${FRAMES}
    na0=${AUDITS}
    while IFS=$'\t' read -r kind no bare rest; do
        [ -n "${rest}" ] || continue
        case "${kind}" in
            S) restore "${log}" "${no}" "${bare}" "${rest}" ;;
            C) store_chunk "${log}" "${no}" "${bare}" "${rest}" ;;
        esac
    done <"${tmp}"
    assemble "${log}"
    say "${log} → ${OUT}（字段 $((FIELDS - nf0)) 条，帧 $((FRAMES - nm0)) 条，审计 $((AUDITS - na0)) 条）"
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
        has_word "${arch}" "${AUDITED}" ||
            { bad "缺少直读面审计 ${arch}（raw/${arch}-syscalls.audit）"
              continue; }
        vd="$(audit_verdict "${arch}")"
        [ "${vd}" = "pass" ] ||
            bad "直读面审计未通过 ${arch}（verdict=${vd}）"
    done
fi

[ "${FAILS}" -eq 0 ] || exit 1
say "字段记录已还原到 ${OUT}（字段 ${FIELDS} 条，帧 ${FRAMES} 条，审计 ${AUDITS} 条）"
exit 0
