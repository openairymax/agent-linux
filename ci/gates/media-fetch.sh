#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/gates/media-fetch.sh — 按摘要取固定介质（可换源、可续传、有总预算）
#
# 用法:
#   ci/gates/media-fetch.sh --dir DIR [--budget SECS] [--floor SECS] \
#                           [--mirror URL]... [--skip NAME]... \
#                           NAME PATH SHA256 [NAME PATH SHA256 ...]
#
# 语义:
#   * 介质只按 sha256 认定，源可替换。官方源跨洋链路曾整段停滞（run
#     39543892713 在 Fetch 卡满 55 分钟），国内镜像作等价回退，摘要不符
#     即弃。
#   * 落地目录本身就是缓存：摘要相符的文件直接复用，不再触网。上层
#     workflow 用 actions/cache 以介质摘要为键保存该目录，重复轮次即可
#     跳过整段下载（run 40485745100 的 ISO 单件耗时 43 分钟）。
#   * 换源保留已下字节：镜像内容由 sha256 认定，故跨源续传成立，避免慢
#     链路每次都从头再来。
#   * 预算是按项共享的，但每一项都保底 --floor 秒：先下的大件不得把后续
#     介质挤成零头（同上 run 中 docker 镜像只剩 130 秒即失败）。
#   * 单次尝试取「剩余预算减去后续地板」与 --cap 的较小值；--speed-limit
#     触发即判停滞并换源。
#   * 总预算耗尽后立即失败，不把 job 拖到超时被取消——超时取消拿不到任何
#     诊断信息，预算内失败至少能指出是哪个介质不可得。
#   * --skip 按介质名整项剔除，空值视为不跳过：调用方可以无条件传一项跳过
#     名单，由值本身决定是否生效。非空却没命中任何介质判参数错，避免名单
#     写错时静默多下一件；剔除后一件不剩同样判错。
#   * 首次真要触网前用 distro/tools/mirror_probe.py 对候选根抽样测速，按
#     实测吞吐降序重排：镜像表行序是人工写的，首行跨洋源实测 0.76 MiB/s，
#     1.6 GiB 介质要下 35 分钟（run 49910554333 缓存被驱逐后的重下）。与
#     闭包求解共用同一份探测与同一张镜像表。探测是优化而非前提：工具缺失、
#     无 python3、无输出或输出集合与候选不一致时保持原序；非 http(s) 根不
#     参与探测并排在探测结果之后。MEDIA_PROBE=0 关闭，MEDIA_PROBE_TOOL 与
#     MEDIA_PROBE_TIME 可覆盖工具路径与单根超时。
#
# 退出码: 0 全部介质就绪；1 任一介质在所有源不可得；5 参数不满足。
# ===========================================================================
set -uo pipefail

readonly EINVAL=5
# shellcheck source=../lib/log.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../lib" && pwd -P)/log.sh"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
readonly MIRROR_LIST="${ROOT}/distro/repo/mirrors.list"
readonly PROBE_ON="${MEDIA_PROBE:-1}"
readonly PROBE_TOOL="${MEDIA_PROBE_TOOL:-${ROOT}/distro/tools/mirror_probe.py}"
readonly PROBE_TIME="${MEDIA_PROBE_TIME:-6}"

DIR=""
BUDGET=2700
CAP=3000
FLOOR=600
MIRRORS=()
SKIPS=()
ITEMS=()
PROBED=0

usage()
{
    cat <<'EOF'
用法: ci/gates/media-fetch.sh --dir DIR [--budget SECS] [--cap SECS]
                              [--floor SECS] [--mirror URL]... [--skip NAME]... \
                              NAME PATH SHA256 ...

  --dir DIR       落地目录（必填；目录内已有的合格文件直接复用）
  --budget SECS   介质总预算，默认 2700
  --cap SECS      单次尝试上限，默认 3000
  --floor SECS    每项保底预算，默认 600
  --mirror URL    镜像根（可重复）；缺省读 distro/repo/mirrors.list
  --skip NAME     整项跳过该介质（可重复）；空值不跳过
  NAME PATH SHA256  依次给出介质文件名、镜像内相对目录、期望摘要
EOF
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --dir)    DIR="${2:-}"; shift 2 ;;
        --budget) BUDGET="${2:-}"; shift 2 ;;
        --cap)    CAP="${2:-}"; shift 2 ;;
        --floor)  FLOOR="${2:-}"; shift 2 ;;
        --mirror) MIRRORS+=("${2:-}"); shift 2 ;;
        --skip)   SKIPS+=("${2:-}"); shift 2 ;;
        -h|--help) usage; exit 0 ;;
        --) shift; break ;;
        -*) die "未知选项: $1" ;;
        *) break ;;
    esac
done

ITEMS=("$@")

[ -n "${DIR}" ] || { usage >&2; exit "${EINVAL}"; }
[ "${#ITEMS[@]}" -gt 0 ] || { usage >&2; exit "${EINVAL}"; }
[ $(( ${#ITEMS[@]} % 3 )) -eq 0 ] || {
    err "介质三元组不完整: 需要 NAME PATH SHA256 三的倍数"; exit "${EINVAL}"; }

# 跳过名单按名字整项剔除。先逐条确认命中，再统一重建清单：名单写错时
# 直接判参数错，而不是静默保留原项（「以为省了一段下载」最容易被日志掩盖）。
# 两个方向各一个判据：has_skip 问「这个名字在名单里吗」，item_named 问
# 「这个名单项是真介质吗」。分开写是因为前者查 SKIPS、后者查 ITEMS，
# 用同一个函数代替会让校验恒真（名单项永远等于自己）。
has_skip()
{
    local s

    for s in "${SKIPS[@]}"; do
        [ -n "${s}" ] && [ "$1" = "${s}" ] && return 0
    done
    return 1
}

item_named()
{
    local j

    for ((j = 0; j < ${#ITEMS[@]}; j += 3)); do
        [ "${ITEMS[j]}" = "$1" ] && return 0
    done
    return 1
}

skip_known()
{
    local s

    for s in "${SKIPS[@]}"; do
        [ -z "${s}" ] && continue
        item_named "${s}" ||
            { err "--skip 未命中任何介质: ${s}"; exit "${EINVAL}"; }
    done
}

drop_skips()
{
    local j
    local -a kept=()

    skip_known
    for ((j = 0; j < ${#ITEMS[@]}; j += 3)); do
        has_skip "${ITEMS[j]}" ||
            kept+=("${ITEMS[j]}" "${ITEMS[j+1]}" "${ITEMS[j+2]}")
    done
    ITEMS=("${kept[@]}")
}

[ "${#SKIPS[@]}" -eq 0 ] || drop_skips
[ "${#ITEMS[@]}" -gt 0 ] || { err "所有介质都被 --skip 排除"; exit "${EINVAL}"; }

if [ "${#MIRRORS[@]}" -eq 0 ]; then
    # 镜像根只在 distro/repo/mirrors.list 声明一次，装机镜像与闭包收割读
    # 同一份；表内行序只是候选集，真正尝试顺序由首次触网前的探测决定。
    [ -f "$MIRROR_LIST" ] || die "镜像根表缺失: $MIRROR_LIST"
    mapfile -t MIRRORS < <(sed -e 's/#.*//' -e 's/[[:space:]]//g' \
        "$MIRROR_LIST" | grep -v '^$' || true)
    [ "${#MIRRORS[@]}" -gt 0 ] || die "镜像根表为空: $MIRROR_LIST"
fi

need_cmd curl sha256sum
mkdir -p "${DIR}"

deadline=$(( $(date +%s) + BUDGET ))
total=$(( ${#ITEMS[@]} / 3 ))

# 只探测 http(s) 根：探测工具按 repo 根抽样，其余协议不参与也不丢项。
http_roots()
{
    local u

    for u in "${MIRRORS[@]}"; do
        case "${u}" in
            http://*|https://*) printf '%s\n' "${u}" ;;
        esac
    done
}

probe_ready()
{
    [ "${PROBE_ON}" = 1 ] || return 1
    [ -f "${PROBE_TOOL}" ] || return 1
    command -v python3 >/dev/null 2>&1
}

# 探测输出只用于重排，不用于删减：输出集合必须与候选集合相等，否则保持
# 原序。未参与探测的非 http(s) 根接在探测结果之后。
same_set()
{
    [ "$(printf '%s\n' "$1" | sort)" = "$(printf '%s\n' "$2" | sort)" ]
}

# 探测候选并校验集合守恒；退出码 3 只声明「没有根达标」，输出仍可用。
probe_run()
{
    local -a roots=()

    mapfile -t roots < <(http_roots)
    [ "${#roots[@]}" -gt 1 ] || return 1
    say "按实测吞吐重排镜像根（${#roots[@]} 个候选）"
    PROBE_OUT="$(python3 "${PROBE_TOOL}" --timeout "${PROBE_TIME}" \
        "${roots[@]}")" || :
    [ -n "${PROBE_OUT}" ] || return 1
    same_set "$(printf '%s\n' "${roots[@]}")" "${PROBE_OUT}"
}

apply_order()
{
    local -a order=() rest=()

    mapfile -t order < <(printf '%s\n' "${PROBE_OUT}")
    mapfile -t rest < <(printf '%s\n' "${MIRRORS[@]}" |
        grep -vE '^https?://' || true)
    MIRRORS=("${order[@]}" "${rest[@]}")
}

apply_probe()
{
    PROBED=1
    [ "${#MIRRORS[@]}" -gt 1 ] || return 0
    probe_ready || return 0
    probe_run || return 0
    apply_order
}

# 落地目录本身即缓存：摘要相符就复用，不再触网。
ready()
{
    local name="$1" want="$2" got

    [ -f "${DIR}/${name}" ] || return 1
    got="$(sha256sum "${DIR}/${name}" | cut -d' ' -f1)"
    if [ "${got}" = "${want}" ]; then
        say "${name}: 复用已有文件（sha256 ${got}）"
        return 0
    fi
    warn "${name} 摘要不符，丢弃重取: ${got}"
    rm -f "${DIR}/${name}"
    return 1
}

# cap_for IDX —— 计算当前镜像的下载时限：扣除后续每项各自保留的地板秒数，
# 并限制在上限内；不足 60 秒时返回失败，调用方据此停止本轮抓取。
cap_for()
{
    local idx="$1" left cap

    left=$(( deadline - $(date +%s) ))
    # 后续每项各留 FLOOR 秒：先下的大件不得把后面的挤成零头。
    cap=$(( left - FLOOR * (total - idx - 1) ))
    [ "${cap}" -ge 60 ] || return 1
    if [ "${cap}" -gt "${CAP}" ]; then
        cap="${CAP}"
    fi
    printf '%s\n' "${cap}"
}

# pull_mirror URL NAME WANT CAP —— 从单个镜像源下载并核对摘要；
# 命中时落盘并返回 0，摘要不符或下载失败则清理残片并返回 1。
pull_mirror()
{
    local url="${1%/}/${3}/${2}" name="$2" want="$4" cap="$5"
    local got

    group "fetch ${url} (max ${cap}s)"
    if curl -fL --progress-bar -C - \
        --connect-timeout 20 --max-time "${cap}" \
        --retry 2 --retry-delay 5 --retry-all-errors \
        --speed-limit 102400 --speed-time 30 \
        -o "${DIR}/${name}.part" "${url}"; then
        got="$(sha256sum "${DIR}/${name}.part" | cut -d' ' -f1)"
        if [ "${got}" = "${want}" ]; then
            mv "${DIR}/${name}.part" "${DIR}/${name}"
            say "${name}: sha256 ${got} ok"
            endgroup
            return 0
        fi
        warn "${url} 摘要不符: ${got}"
        rm -f "${DIR}/${name}.part"
    else
        warn "${url} 下载失败"
    fi
    endgroup
    return 1
}

pull_all()
{
    local name="$1" path="$2" want="$3" idx="$4" url cap

    for url in "${MIRRORS[@]}"; do
        if ! cap="$(cap_for "${idx}")"; then
            warn "预算不足以保住后续地板，放弃 ${name}"
            break
        fi
        if pull_mirror "${url}" "${name}" "${path}" "${want}" "${cap}"; then
            return 0
        fi
    done
    return 1
}

fetch()
{
    local name="$1" path="$2" want="$3" idx="$4"

    ready "${name}" "${want}" && return 0
    # 只有真要触网才探测：全部命中缓存时不为排序多花一秒。
    [ "${PROBED}" = 1 ] || apply_probe
    if ! pull_all "${name}" "${path}" "${want}" "${idx}"; then
        err "${name} 在所有镜像源均不可得"
        return 1
    fi
}

i=0
rc=0
while [ "${i}" -lt "${#ITEMS[@]}" ]; do
    fetch "${ITEMS[i]}" "${ITEMS[i+1]}" "${ITEMS[i+2]}" "$(( i / 3 ))" || rc=1
    i=$(( i + 3 ))
done

exit "${rc}"
