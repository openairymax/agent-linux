#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/gates/release-verify.sh — 发布前的物料自证与发行自证
#
# 用法:
#   ci/gates/release-verify.sh [--dir DIR]
#   ci/gates/release-verify.sh (--iso FILE | --iso-dir DIR)
#                              --payload FILE --kernel-rpms DIR [--spec FILE]
#
# 两种模式互斥，由参数决定：
#
# 一、物料自证（--dir，缺省 "."）
#   时机在 artifact 落盘之后、推 registry 与建 Release 之前。上游签名发生在
#   另一台 runner、另一份文件系统；此处重算摘要，失败即说明落盘字节已被
#   artifact 打包/解包改写，继续发布等于把未经核对的东西挂上发行 tag。
#     * 摘要清单里每一行的文件都能找到，且重算摘要与清单一致
#     * 清单同时纳入 SPDX 与 Rust CycloneDX 两份 SBOM：SBOM 内部不含资产
#       摘要，「与本版资产同 digest」只能由「同处一份已重算、已签名的清单」
#       成立，缺任一份即失去这条绑定
#     * 清单内每份署名非空，且其被签文件在物料里存在
#     * 清单内的发行公钥非空（公钥块不带被签文件，不能按署名要求）
#     * release notes 恰好三个 ## 小节，正文不超过 12 行
#     * 通道清单（channel.json / channel-<arch>.json）的 kernel.sha256 与同
#       架构内核主包同字节：清单随 ISO 在装配轮产出、是装机侧的校验凭证，
#       页面另建一份同 NEVRA 的包，装机载荷就再也无法按发行清单核验
#
# 二、发行自证（--iso/--iso-dir + --payload + --kernel-rpms）
#   回答「这张 ISO 里的内核，是不是本版 %release 构建出来的那一份」。0.0.3
#   的重演故障是：已装机 ISO 的内核 NEVRA 为 0.0.3-2，而同一棵树的构建产物
#   是 0.0.3-5——镜像与发行包各自成立，却对不上同一版。两侧同时给出并逐字
#   相等，才允许挂上发行 tag（0.0.4 J-13）。
#     * ISO 摘要与其同名 .sha256 逐字一致（文件名也须一致）
#     * 载荷清单里每个内核包都在发行目录中存在，且 sha256 相等
#     * 内核主包、核心包、模块包三件齐备（对齐安装闭包）
#     * 主包 NEVRA 的 version 等于 spec 的 airy_version，release 等于配方
#       目录下的发行号文件 airy-release（其后可带 %dist 后缀）；配方内的
#       airy_release 只是脱离构建驱动时的默认值
#   缺任一侧即退 5：没有 ISO 摘要或没有发行内核包时「对照」不成立，不得降级
#   为「只验一侧就算过」。
#
# --payload 显式传入而不从 ISO 里现取：宿主机没有 xorriso；ISO 内
# /airymax/payload-manifest.txt 与这份源文件字节相等，已由组装期
# build-desktop.sh check_payload() 提取后 cmp 断言过。
#
# 不做 gpg --verify：发布 job 不导入私钥，keyring 里没有公钥。密码学校验
# 由取件方用发布页公钥完成（tools/flash/README.md）。
#
# 退出码: 0 通过；1 判定不通过；5 参数不满足或证据不可用。
# ===========================================================================
set -uo pipefail

readonly EINVAL=5
readonly NOTES_MAX=12
readonly KPKG="airymaxos-kernel"
# shellcheck source=../lib/log.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../lib" && pwd -P)/log.sh"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"

DIR="."
DIR_SET=0
ISO=""
ISO_DIR=""
PAYLOAD=""
KRPM=""
SPEC=""
ISO_SUM=""
SPEC_VER=""
SPEC_REL=""
MAIN=""
declare -A PAY_SUM=()
declare -A RPM_SUM=()

usage()
{
    cat <<'EOF'
用法: ci/gates/release-verify.sh [--dir DIR]
      ci/gates/release-verify.sh (--iso FILE | --iso-dir DIR)
                                 --payload FILE --kernel-rpms DIR
                                 [--spec FILE]
EOF
}

need_arg()
{
    [ -n "${2:-}" ] || { err "$1 需要参数值"; exit "${EINVAL}"; }
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --dir)         need_arg "$1" "${2:-}"; DIR="$2"; DIR_SET=1; shift 2 ;;
        --iso)         need_arg "$1" "${2:-}"; ISO="$2"; shift 2 ;;
        --iso-dir)     need_arg "$1" "${2:-}"; ISO_DIR="$2"; shift 2 ;;
        --payload)     need_arg "$1" "${2:-}"; PAYLOAD="$2"; shift 2 ;;
        --kernel-rpms) need_arg "$1" "${2:-}"; KRPM="$2"; shift 2 ;;
        --spec)        need_arg "$1" "${2:-}"; SPEC="$2"; shift 2 ;;
        -h|--help)     usage; exit 0 ;;
        *)             err "未知参数: $1"; exit "${EINVAL}" ;;
    esac
done

[ -z "${ISO}" ] || [ -z "${ISO_DIR}" ] ||
    { err "--iso 与 --iso-dir 只能取一个"; exit "${EINVAL}"; }

# .git 里不会有受签物料，剪掉它只为一件事：让 find 在 checkout 上不必
# 遍历对象库。
walk()
{
    find "${DIR}" -name .git -prune -o -type f "$@" -print
}

pick()
{
    local pattern="$1" hit
    hit="$(walk -name "${pattern}" | sort)"
    [ -n "${hit}" ] || { err "缺少${2}: ${pattern}"; return 1; }
    [ "$(printf '%s\n' "${hit}" | wc -l)" -eq 1 ] ||
        { err "${2}不唯一: ${pattern}"; return 1; }
    printf '%s\n' "${hit}"
}

# 公钥块与分离署名同用 .asc 后缀，只能按内容分：公钥没有也不该有「被签
# 文件」，按署名判会把它误判成缺件。
scan_asc()
{
    local name="$1" hit="$2"

    [ -s "${hit}" ] || die "空署名或空公钥: ${name}"
    if head -n 1 "${hit}" | grep 'BEGIN PGP PUBLIC KEY BLOCK' >/dev/null; then
        SUM_KEYS=$((SUM_KEYS + 1))
        return 0
    fi
    [ -n "$(walk -name "${name%.asc}" | head -n 1)" ] ||
        die "署名缺少被签文件: ${name}"
    SUM_SIGNS=$((SUM_SIGNS + 1))
}

# 摘要清单逐行核对：每项文件必须在场且摘要相符，计数供调用方判空。
# 计数走 SUM_* 全局——sh 没有引用传参，返回三元组再拆比这更难读。
scan_row()
{
    local digest="$1" name="$2" hit actual

    hit="$(walk -name "${name}" | head -n 1)"
    [ -n "${hit}" ] || die "清单内文件缺失: ${name}"
    actual="$(sha256sum "${hit}" | cut -d' ' -f1)"
    [ "${actual}" = "${digest}" ] || die "摘要不符: ${name}"
    SUM_COUNT=$((SUM_COUNT + 1))
    case "${name}" in
        *.asc) scan_asc "${name}" "${hit}" ;;
    esac
}

scan_sums()
{
    local digest name

    SUM_COUNT=0
    SUM_SIGNS=0
    SUM_KEYS=0
    while read -r digest name; do
        [ -n "${name:-}" ] || continue
        scan_row "${digest}" "${name}"
    done < "$1"
}

need_sig()
{
    local f

    for f in "$@"; do
        [ -s "${f}" ] || die "缺少署名: ${f##*/}"
    done
}

# release notes 的三段式是发行说明的排版契约：小节数决定它能否直接贴进
# Releases，正文行数决定它是否仍然是摘要而不是变更清单。
# 行数走 NOTES_LINES 全局：die 必须在当前 shell 退整轮门禁，不能只退子壳。
note_stat()
{
    local notes="$1" sections lines

    sections="$(grep -c '^## ' "${notes}" || true)"
    [ "${sections}" -eq 3 ] || die "${notes##*/} 小节数 ${sections}，应为 3"
    lines="$(grep -cv '^$' "${notes}" || true)"
    [ "${lines}" -le "${NOTES_MAX}" ] ||
        die "${notes##*/} 正文 ${lines} 行，上限 ${NOTES_MAX}"
    NOTES_LINES="${lines}"
}

# 清单名 → 架构：channel.json 是 x86_64 的历史名（0.0.5 装机端的取件地址
# 写死在它上面），其余为 channel-<arch>.json。
chan_arch()
{
    local base="${1##*/}"

    case "${base}" in
    channel.json) printf 'x86_64\n' ;;
    channel-*.json)
        base="${base#channel-}"
        printf '%s\n' "${base%.json}"
        ;;
    *) return 1 ;;
    esac
}

# 通道清单的 kernel.sha256 是装机侧核验内核包的凭证，由装配轮的
# --kernel-rpm 现算。发布侧若另建一份同 NEVRA 的包（0.0.4 实测：ISO 内
# 1c337fbc、页面 86fe39），两者各成体系却无一处断言，装机后就对不上号。
# 清单只在取到装配轮制品之后才在场，预发布没有清单，缺省即跳过。清单按
# 架构分名，逐份与同架构的内核主包对账：一份清单只声明一台架构的载荷，
# 拿别的架构的包去比，要么比出「分叉」，要么把两台架构的凭证混为一谈。
chan_want()
{
    python3 - "$1" <<'PY'
import json, sys
try:
    print(json.load(open(sys.argv[1], encoding="utf-8"))["kernel"]["sha256"])
except Exception as exc:
    print("%s 读不出 kernel.sha256: %s" % (sys.argv[1].rsplit("/", 1)[-1], exc))
    sys.exit(1)
PY
}

chan_hit()
{
    local arch="$1" chan="$2" hit

    hit="$(walk -name "${KPKG}-[0-9]*.${arch}.rpm" | sort)"
    [ -n "${hit}" ] ||
        { err "有 ${chan} 但缺 ${arch} 内核主包"; return 1; }
    [ "$(printf '%s\n' "${hit}" | wc -l)" -eq 1 ] ||
        { err "${arch} 内核主包不唯一"; return 1; }
    printf '%s\n' "${hit}"
}

chan_one()
{
    local chan="$1" arch hit want got

    arch="$(chan_arch "${chan}")" ||
        { err "无法从文件名判定架构: ${chan##*/}"; return 1; }
    hit="$(chan_hit "${arch}" "${chan##*/}")" || return 1
    want="$(chan_want "${chan}")" || { err "${want}"; return 1; }
    got="$(sha256sum "${hit}" | cut -d' ' -f1)"
    [ "${got}" = "${want}" ] ||
        { err "内核包与 ${chan##*/} 分叉: ${hit##*/} ${got} != ${want}"; return 1; }
    say "内核包与通道清单同字节: ${hit##*/}"
}

chan_pin()
{
    local chan

    while IFS= read -r chan; do
        [ -n "${chan}" ] || continue
        chan_one "${chan}" || return 1
    done < <(walk -name 'channel*.json' | sort)
    return 0
}

# SBOM 是源码扫描的产物，文档内部不含任何发行资产摘要，因此「SBOM 与本版
# 资产同 digest」无法在 SBOM 内部自证。它成立于另一件事：两份 SBOM 与其余
# 资产同处这份摘要清单，清单逐行重算、又被 GPG 签名，任何一件被替换都会在
# scan_sums 里暴露。清单由构建期生成，物料改名或漏挂都不该让绑定悄悄消失。
sbom_pin()
{
    local sum="$1" name main=0 rust=0

    while read -r _ name; do
        case "${name}" in
            *.spdx.json) main=1 ;;
            *-rust.cdx.json) rust=1 ;;
        esac
    done <"${sum}"
    [ "${main}" -eq 1 ] || die "摘要清单未纳入 SPDX SBOM"
    [ "${rust}" -eq 1 ] || die "摘要清单未纳入 Rust SBOM"
    say "SBOM 与资产同处摘要清单"
}

mat_count()
{
    local sum="$1"

    [ "${SUM_COUNT}" -gt 0 ] || die "摘要清单为空: ${sum}"
    [ "${SUM_SIGNS}" -gt 0 ] || die "清单内没有任何署名"
}

material()
{
    local sum notes

    [ -d "${DIR}" ] || { err "目录不存在: ${DIR}"; exit "${EINVAL}"; }

    sum="$(pick 'agent-linux-*.sha256sum' '摘要清单')" || exit 1
    notes="$(pick 'agent-linux-*-release-notes.md' 'release notes')" || exit 1

    scan_sums "${sum}"
    mat_count "${sum}"
    sbom_pin "${sum}"
    need_sig "${sum}.asc" "${notes}.asc"
    note_stat "${notes}"
    chan_pin || exit 1

    say "物料自证通过: ${SUM_COUNT} 项摘要, ${SUM_SIGNS} 份署名, ${SUM_KEYS} 份公钥, notes ${NOTES_LINES} 行"
}

iso_from_dir()
{
    local hit

    [ -d "${ISO_DIR}" ] || { err "目录不存在: ${ISO_DIR}"; exit "${EINVAL}"; }
    hit="$(find "${ISO_DIR}" -maxdepth 1 -type f -name '*.iso' | sort)"
    [ -n "${hit}" ] || { err "目录内没有 ISO: ${ISO_DIR}"; exit "${EINVAL}"; }
    [ "$(printf '%s\n' "${hit}" | wc -l)" -eq 1 ] ||
        { err "目录内 ISO 不唯一: ${ISO_DIR}"; exit "${EINVAL}"; }
    ISO="${hit}"
}

iso_pick()
{
    if [ -n "${ISO_DIR}" ]; then
        iso_from_dir
    fi
    [ -n "${ISO}" ] || { err "缺少 --iso 或 --iso-dir"; exit "${EINVAL}"; }
    [ -f "${ISO}" ] || { err "ISO 不存在: ${ISO}"; exit "${EINVAL}"; }
}

iso_sum()
{
    local base want name got

    base="${ISO##*/}"
    [ -f "${ISO}.sha256" ] ||
        { err "缺少 ISO 摘要: ${base}.sha256"; exit "${EINVAL}"; }
    read -r want name _ <"${ISO}.sha256"
    [ -n "${want:-}" ] ||
        { err "ISO 摘要为空: ${base}.sha256"; exit "${EINVAL}"; }
    [ "${name:-}" = "${base}" ] ||
        { err "ISO 摘要指向 ${name:-<空>}，应为 ${base}"; return 1; }
    got="$(sha256sum "${ISO}" | cut -d' ' -f1)"
    [ "${got}" = "${want}" ] || { err "ISO 摘要不符: ${base}"; return 1; }
    ISO_SUM="${got}"
}

# spec_glob KEY —— 取 %global 定义的第三个字段。
spec_glob()
{
    awk -v k="$1" '$1 == "%global" && $2 == k { print $3; exit }' "${SPEC}"
}

# release_of —— 读取配方目录下的发行号；配方只保留脱离驱动的默认值。
release_of()
{
    local file value

    for file in "${SPEC%/*}/airy-release" "${SPEC%/*}/../airy-release"; do
        [ -r "${file}" ] || continue
        value="$(sed -e 's/#.*//' -e '/^[[:space:]]*$/d' "${file}" |
            tr -d '[:space:]')"
        case "${value}" in
        ''|*[!0-9]*) err "发行号非法: ${file}"; exit "${EINVAL}" ;;
        esac
        printf '%s\n' "${value}"
        return 0
    done
    return 1
}

spec_read()
{
    local ver rel

    [ -f "${SPEC}" ] || { err "缺少内核 spec: ${SPEC}"; exit "${EINVAL}"; }
    ver="$(spec_glob airy_version)"
    [ -n "${ver}" ] || { err "${SPEC##*/} 缺少 %global airy_version"; exit "${EINVAL}"; }
    rel="$(release_of)" ||
        { err "${SPEC##*/} 缺少 airy-release 发行号文件"; exit "${EINVAL}"; }
    SPEC_VER="${ver}"
    SPEC_REL="${rel}"
}

# nvr_of NAME-VERSION-RELEASE.ARCH.rpm —— 输出 VERSION-RELEASE。
nvr_of()
{
    local base="${1##*/}"

    base="${base%.rpm}"
    base="${base%.*}"
    printf '%s\n' "${base#${KPKG}-}"
}

# leg_of PREFIX —— 载荷里以 PREFIX 开头的内核包个数。
leg_of()
{
    local pre="$1" name n=0

    for name in "${!PAY_SUM[@]}"; do
        case "${name}" in
            "${pre}"*) n=$(( n + 1 )) ;;
        esac
    done
    printf '%s\n' "${n}"
}

main_of()
{
    local name

    for name in "${!PAY_SUM[@]}"; do
        case "${name}" in
            "${KPKG}-"[0-9]*.rpm) printf '%s\n' "${name}"; return 0 ;;
        esac
    done
    return 1
}

load_rel()
{
    local f name

    [ -d "${KRPM}" ] || { err "目录不存在: ${KRPM}"; exit "${EINVAL}"; }
    while IFS= read -r f; do
        [ -n "${f}" ] || continue
        name="${f##*/}"
        RPM_SUM["${name}"]="$(sha256sum "${f}" | cut -d' ' -f1)"
    done < <(find "${KRPM}" -type f -name "${KPKG}-*.rpm" | sort)
    [ "${#RPM_SUM[@]}" -gt 0 ] ||
        { err "发行目录没有内核包: ${KRPM}"; exit "${EINVAL}"; }
}

load_row()
{
    local kind="$1" sum="$2" name="$3"

    [ "${kind:-}" = rpm ] || return 0
    case "${name:-}" in
        "${KPKG}-"*.rpm) PAY_SUM["${name}"]="${sum}" ;;
    esac
}

load_pay()
{
    local kind sum name

    [ -f "${PAYLOAD}" ] || { err "载荷清单不存在: ${PAYLOAD}"; exit "${EINVAL}"; }
    while read -r kind sum name _; do
        load_row "${kind:-}" "${sum}" "${name:-}"
    done <"${PAYLOAD}"
    [ "${#PAY_SUM[@]}" -gt 0 ] ||
        { err "载荷清单没有内核包: ${PAYLOAD}"; exit "${EINVAL}"; }
}

check_trio()
{
    local leg

    MAIN="$(main_of)" || { err "载荷缺内核主包: ${KPKG}"; return 1; }
    for leg in core modules; do
        [ "$(leg_of "${KPKG}-${leg}-")" -ge 1 ] ||
            { err "载荷缺内核 ${leg} 包"; return 1; }
    done
}

check_pay()
{
    local name

    for name in "${!PAY_SUM[@]}"; do
        [ -n "${RPM_SUM["${name}"]+set}" ] ||
            { err "发行目录缺内核包: ${name}"; return 1; }
        [ "${RPM_SUM["${name}"]}" = "${PAY_SUM["${name}"]}" ] ||
            { err "内核包摘要不符: ${name}"; return 1; }
    done
}

check_nvr()
{
    local nvr ver rel

    nvr="$(nvr_of "${MAIN}")"
    ver="${nvr%-*}"
    rel="${nvr#*-}"
    [ "${ver}" = "${SPEC_VER}" ] ||
        { err "内核版本 ${ver} 与 spec airy_version ${SPEC_VER} 不符"; return 1; }
    case "${rel}" in
        "${SPEC_REL}"|"${SPEC_REL}".*) ;;
        *) err "内核 release ${rel} 与发行号 airy-release ${SPEC_REL} 不符"; return 1 ;;
    esac
}

report()
{
    local name

    printf 'iso  %s  %s\n' "${ISO_SUM}" "${ISO##*/}"
    for name in "${!PAY_SUM[@]}"; do
        printf 'rpm  %s  %s\n' "${PAY_SUM["${name}"]}" "${name}"
    done | sort
    say "发行自证通过: ISO ${ISO_SUM} ↔ 内核 ${MAIN%.rpm} 共 ${#PAY_SUM[@]} 包"
}

proof_args()
{
    [ -n "${PAYLOAD}" ] || { err "--payload 必填"; exit "${EINVAL}"; }
    [ -n "${KRPM}" ] || { err "--kernel-rpms 必填"; exit "${EINVAL}"; }
    [ -n "${SPEC}" ] || SPEC="${ROOT}/distro/specs/kernel/${KPKG}.spec"
}

steps_run()
{
    local fn

    for fn in "$@"; do
        "${fn}" || exit 1
    done
}

proof()
{
    proof_args
    iso_pick
    steps_run iso_sum spec_read load_rel load_pay check_trio check_pay check_nvr
    report
}

if [ -n "${ISO}" ] || [ -n "${ISO_DIR}" ] || [ -n "${PAYLOAD}" ] ||
    [ -n "${KRPM}" ] || [ -n "${SPEC}" ]; then
    [ "${DIR_SET}" -eq 0 ] ||
        { err "--dir 与发行自证参数不可同用"; exit "${EINVAL}"; }
    proof
else
    material
fi
