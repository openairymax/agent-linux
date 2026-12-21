#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/gates/payload-seed.sh — 给载荷发布端供料，以及构建侧按输入指纹取层
#
# 用法: ci/gates/payload-seed.sh probe --arch ARCH [--arch ARCH ...] [--output FILE]
#                                     [--repomd-dir DIR] [--check]
#       ci/gates/payload-seed.sh fetch --dir DIR --arch ARCH
#                                     [--ref REPO] [--token TOKEN]
#       ci/gates/payload-seed.sh warm  --dir DIR --arch ARCH
#                                     [--ref REPO] [--token TOKEN]
#       ci/gates/payload-seed.sh gc    [--ref REPO] [--token TOKEN]
#                                     [--keep N] [--dry-run]
#
# 发布端（payload-publish.sh）解决「载荷能不能按内容寻址取回」，本 gate 解决
# 「取哪一个」。区别不在字节，而在选择依据：`build-` 层的 tag 来自产出的载荷
# 本身，`seed-` 层的 tag 来自输入——上游五段仓库的元数据摘要、comps、锁定
# 输入清单、配方与镜像根表。上游没变，指纹就不变，构建侧因此可以在下载任何
# RPM 之前就知道「这一轮该取哪一层」。
#
# 只取 repomd.xml 是刻意的：五段合计不到 50 KB，而变化的所有可见征兆（包增删、
# 更新、撤回）都先体现在它上面。拉整份元数据或整站镜像都远超收益——后者是
# 数十 GB 且要承担镜像站的责任（§18.8.1）。
#
# 探针必须对实时上游取数，不复用任何缓存的元数据：缓存的 repomd 会把「上游
# 已经变了」这件事藏起来，而整条链的判据都建立在「指纹对应某一份真实快照」
# 之上（§18.8.4 约束 1）。
#
# 探针取不到数不是错误。托管 runner 到国内镜像的链路会整段停滞，此时唯一
# 正确的行为是「这一轮不预热」，而不是让构建或定时任务失败：预热只负责让
# 层提前存在，任何一方都不得先跑完不可（§18.8.3）。
#
# fetch 是构建侧的取层入口：算出 tag、取回、校验，全部通过才写完成标记。
# 标记与池同目录、随缓存一起保存，L1-b 的补差链据此判断「已有整份」而不是
# 「目录非空」——半份池同样非空（run 41075519752）。
#
# warm 是定时预热侧的发布入口，它不下载任何 RPM：字节来自上一轮构建留下的
# 闭包池（actions/cache，宿主与 registry 都在 GitHub 内网，跑托管 runner 也
# 不吃跨境限速），本 gate 只负责判断这份池是否对应当前上游。判断依据是构建
# 开始时 fetch 写下的 .input-key：池在那一轮被收割，标签就是那一段输入；定时
# 任务重算实时指纹，两者相等才推送。不相等说明上游在两次之间变过，此时推送
# 等于把旧字节挂在新的 key 上，取层的构建会整层丢弃重下，比不预热更慢。
#
# 允许「标签对得上但池不完整」的窗口（构建中途上游再变一次）是有意的：seed
# 层只是字节，消费端的求解仍以实时元数据或上一次成功事务的闭包清单为准逐包
# 校验 sha256，不符即丢。标签乐观只花一次带宽，不会把错包装进镜像。
#
# seed 层按架构分开：层里装的是该架构的安装闭包，RPM 是架构绑定的字节，两
# 架构挂到同一个 tag 上，取层的构建会拿到一半装不进去的包。probe 因此允许
# 一次给多个 --arch，按架构各算一份指纹、各报一次缺失，预热端据此只对缺的
# 那一架构恢复缓存。fetch 与 warm 仍只接受一个 --arch：它们的产物是一个
# 目录，多架构写进去就分不清哪份字节属于谁。
#
# gc 是 §18.8.5 保留策略的执行端。seed 层是可再生字节，按架构留最近 KEEP 个
# 就够——上游一变指纹就变，旧层再也不会被任何一轮取用，留着只是占仓库。判据
# 是「哪一层最近推上去」，而 tag 里装的是输入指纹、排不出先后，因此序列取自
# 发布端写的 manifest 注解；没有注解的层（早于该注解上线）视为最早，先删。
#
# build- 层在这里一律不删：它记的是「哪一轮真实产出过这份载荷」，要不要留取决
# 于发布清单，而发布清单不在本仓库内产出。删除需要另一份事实来源，缺失时宁可
# 不删——删错一层会让已发布版本的载荷失去可追溯的出处。
#
# 删除的单位是版本而不是 tag。ghcr 不接受 registry 侧的 manifest 删除（oras 回
# "unsupported: The operation is unsupported"），只能走 GitHub Packages REST
# API，而它按版本删：同一版本挂着的其它 tag 会一并消失。因此先取全量版本表，
# 只有版本的每个 tag 都在本轮计划内才删，否则留着并报失败——宁可多占一层，
# 不可删掉还在保留名单里的层。非 ghcr 的 registry 仍走 OCI 的 manifest 删除。
#
# 删除失败计为失败（退出 1）：这条策略存在的唯一目的是让体积有界，静默失败
# 等于没有策略。registry 的 tag 列表本身取不到不算失败（链路或鉴权问题，整轮
# 跳过，下一轮还有机会）；计划已排、回收端却取不到版本表则计失败——计划内的
# 层此刻正占着配额。
#
# 退出码: 0 成功/无需预热/上游不可达；1 拉取、校验、推送或删除失败；5 参数不满足。
# ===========================================================================
set -uo pipefail

readonly EINVAL=5
readonly REF_DEFAULT="ghcr.io/openairymax/airymaxos-payload"
readonly MARK=".seed-complete"
readonly ANN_CREATED="org.openairymax.payload.created"
readonly PROBE_TMO="${PAYLOAD_SEED_TMO:-20}"
LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")/../lib" && pwd -P)"
# shellcheck source=../lib/log.sh
. "${LIB}/log.sh"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
readonly ROOT
readonly KS="${ROOT}/distro/kickstart/airymaxos-workstation.ks"
readonly SPEC="${ROOT}/distro/tools/ks_spec.py"
readonly COMPS="${ROOT}/distro/comps/airymaxos-comps.xml"
readonly RPMS_IN="${ROOT}/distro/lockfile/rpms.in.yaml"
readonly MIRRORS="${ROOT}/distro/repo/mirrors.list"

CMD=""
DIR=""
ARCHS=()
ARCH=""
OUTPUT=""
REF="${REF_DEFAULT}"
TOKEN=""
REPOMD_DIR=""
CHECK=0
KEEP=4
DRY=0

usage()
{
    echo "用法: ci/gates/payload-seed.sh probe --arch ARCH [--arch ARCH ...] [--output FILE] [--repomd-dir DIR] [--check]"
    echo "      ci/gates/payload-seed.sh fetch --dir DIR --arch ARCH [--ref REPO] [--token TOKEN]"
    echo "      ci/gates/payload-seed.sh warm  --dir DIR --arch ARCH [--ref REPO] [--token TOKEN]"
    echo "      ci/gates/payload-seed.sh gc    [--ref REPO] [--token TOKEN] [--keep N] [--dry-run]"
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        probe|fetch|warm|gc) CMD="$1"; shift ;;
        --dir)        DIR="${2:-}"; shift 2 ;;
        --arch)       ARCHS+=("${2:-}"); shift 2 ;;
        --output)     OUTPUT="${2:-}"; shift 2 ;;
        --ref)        REF="${2:-}"; shift 2 ;;
        --token)      TOKEN="${2:-}"; shift 2 ;;
        --repomd-dir) REPOMD_DIR="${2:-}"; shift 2 ;;
        --keep)       KEEP="${2:-}"; shift 2 ;;
        --check)      CHECK=1; shift ;;
        --dry-run)    DRY=1; shift ;;
        -h|--help)    usage; exit 0 ;;
        *) die "未知参数: $1" ;;
    esac
done

[ -n "${CMD}" ] || { usage >&2; exit "${EINVAL}"; }
[ "${#ARCHS[@]}" -gt 0 ] || ARCHS=(x86_64)
for arch in "${ARCHS[@]}"; do
    case "${arch}" in
    x86_64|aarch64|riscv64) ;;
    *) err "未定义架构: ${arch}"; exit "${EINVAL}" ;;
    esac
done
# 取层与预热各自只处理一份池：一次给多个架构会把不同架构的字节写进同一个
# 目录，而池里的 RPM 是架构绑定的字节。多架构只用于 probe 的批量查询。
if [ "${CMD}" != "probe" ] && [ "${#ARCHS[@]}" -ne 1 ]; then
    err "${CMD} 只接受一个 --arch"
    exit "${EINVAL}"
fi
ARCH="${ARCHS[0]}"
case "${KEEP}" in
''|*[!0-9]*) err "--keep 必须是非负整数: ${KEEP}"; exit "${EINVAL}" ;;
esac

emit()
{
    [ -n "${OUTPUT}" ] || return 0
    printf '%s\n' "$1" >>"${OUTPUT}"
}

tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT

# 输入指纹的组成部分写进同一份清单再取摘要：分层哈希（先算各段子摘要）让
# 「哪一段变了」在日志里可读，只留一个最终 key 时，上游一变就只能看到
# 「tag 变了」。
#
# 段序按配方声明（ks_spec repos 的输出顺序），不重排：镜像根的重排是探测
# 优化，与这里无关；这里要的是「同一份配方 + 同一份上游」→ 同一个指纹。
ps_repomd()
{
    local name="$1" url="$2" out="$3"

    if [ -n "${REPOMD_DIR}" ]; then
        [ -f "${out}" ] || {
            err "缺少 ${name} 的 repomd 样本: ${out}"
            return 1
        }
    elif ! curl -fsSL --max-time "${PROBE_TMO}" --retry 2 \
        -o "${out}" "${url%/}/repodata/repomd.xml" 2>/dev/null; then
        printf 'payload seed: probe unavailable %s (%s)\n' "${name}" "${url}" >&2
        return 1
    fi
    # 只认真正的元数据。镜像站在路径缺失或改版时返回 200 的错误页，若不
    # 在此拦住，五段会算出同一个摘要，指纹从此恒等于「错误页的摘要」——
    # 看起来稳定，实际不再随上游变化（本机实测：未跟随 302 时五段同值）。
    if ! grep -q '<repomd' "${out}"; then
        printf 'payload seed: probe not metadata %s (%s)\n' "${name}" "${url}" >&2
        return 1
    fi
}

ps_parts()
{
    local arch="$1" name base url out sum bad=0
    ps_parts_file "comps $(sha256sum "${COMPS}" 2>/dev/null | cut -d' ' -f1)"
    ps_parts_file "rpms.in $(sha256sum "${RPMS_IN}" 2>/dev/null | cut -d' ' -f1)"
    ps_parts_file "ks $(sha256sum "${KS}" 2>/dev/null | cut -d' ' -f1)"
    ps_parts_file "mirrors $(sha256sum "${MIRRORS}" 2>/dev/null | cut -d' ' -f1)"
    while IFS=$'\t' read -r name base _; do
        [ -n "${name}" ] || continue
        url="${base//\$basearch/${arch}}"
        out="${REPOMD_DIR:-${tmp}}/${name}.xml"
        ps_repomd "${name}" "${url}" "${out}" || {
            bad=$((bad + 1))
            continue
        }
        sum="$(sha256sum "${out}" | cut -d' ' -f1)"
        ps_parts_file "repo:${name} ${sum}"
    done < <(python3 "${SPEC}" repos --skip-file "${KS}")
    [ "${bad}" -eq 0 ]
}

ps_parts_file()
{
    printf '%s\n' "$1" >>"${tmp}/parts.txt"
}

ps_key()
{
    local arch="$1" tag
    : >"${tmp}/parts.txt"
    ps_parts "${arch}" || return 1
    tag="$(sha256sum "${tmp}/parts.txt" | cut -d' ' -f1)"
    PS_TAG="seed-${arch}-$(printf '%s' "${tag}" | cut -c1-16)"
    PS_KEY="${tag}"
    return 0
}

probe_hit()
{
    [ "${CHECK}" -eq 1 ] && ps_exist "$1"
}

probe_tail()
{
    local tag="$1" key="$2" miss="$3" last_miss="$4"

    emit "missing_archs=${miss% }"
    # 单架构的调用方（手工探针与夹具）沿用 tag=/key=/missing= 三个键。
    if [ "${#ARCHS[@]}" -eq 1 ]; then
        emit "tag=${tag}"
        emit "key=${key}"
        emit "missing=${last_miss}"
    elif [ -n "${miss}" ]; then
        emit "missing=1"
    else
        emit "missing=0"
    fi
}

probe()
{
    local arch tag="" key="" miss="" last_miss=0
    for arch in "${ARCHS[@]}"; do
        if ! ps_key "${arch}"; then
            emit "tag_${arch}="
            emit "missing_${arch}=0"
            say "上游元数据不可达，本轮不预热"
            tag=""
            key=""
            last_miss=0
            continue
        fi
        ps_report
        emit "tag_${arch}=${PS_TAG}"
        emit "key_${arch}=${PS_KEY}"
        tag="${PS_TAG}"
        key="${PS_KEY}"
        # 层已存在时后续预热一点字节都不该动：缓存整池恢复约 2.5 GB，而上游
        # 一天只变几批（§18.8.3「目标 tag 已存在 → 直接退出，零下载」）。判定
        # 不了（没有 oras、鉴权失败）一律当作缺失，让 warm 走完整判断——那边
        # 的推送端本来就会在 tag 已存在时跳过。
        if probe_hit "${PS_TAG}"; then
            emit "missing_${arch}=0"
            last_miss=0
            say "层已存在: ${PS_TAG}"
        else
            emit "missing_${arch}=1"
            miss="${miss}${arch} "
            last_miss=1
        fi
    done
    probe_tail "${tag}" "${key}" "${miss}" "${last_miss}"
    return 0
}

ps_exist()
{
    local tag="$1"
    command -v oras >/dev/null 2>&1 || return 1
    if [ -n "${TOKEN}" ]; then
        printf '%s\n' "${TOKEN}" |
            oras login "${REF%%/*}" --username airymax --password-stdin \
            >/dev/null 2>&1 || return 1
    fi
    oras manifest fetch "${REF}:${tag}" >/dev/null 2>&1
}

ps_report()
{
    say "输入指纹: ${PS_KEY}"
    say "目标 tag: ${PS_TAG}"
    sed 's/^/  /' "${tmp}/parts.txt" | head -12
}

fetch_prepare()
{
    [ -n "${DIR}" ] || { err "--dir 必填"; exit "${EINVAL}"; }
    mkdir -p "${DIR}" || die "无法创建池目录: ${DIR}"
}

fetch_need()
{
    if [ -f "${DIR}/${MARK}" ]; then
        say "池已完整（${DIR}/${MARK}），跳过取层"
        return 1
    fi
    if ! ps_key "${ARCH}"; then
        say "上游元数据不可达，回落其它字节来源"
        return 1
    fi
    return 0
}

fetch()
{
    fetch_prepare
    fetch_need || return 0
    ps_report
    ps_record
    bash "${ROOT}/ci/gates/payload-publish.sh" pull \
        --dir "${DIR}" --tag "${PS_TAG}" --ref "${REF}" --token "${TOKEN}" || {
        err "取层失败: ${PS_TAG}"
        return 1
    }
    ps_mark
}

# 完成标记只在整层文件全部通过 sha256 之后写：回取端对不符的单包只丢弃、
# 不失败，因此「取到过」不等于「齐了」，判据必须是拿到的包数等于清单包数。
ps_mark()
{
    local src="${DIR}/.payload-source" rpm total
    [ -f "${src}" ] || {
        say "未命中发布层，不写完成标记"
        return 0
    }
    rpm="$(sed -n 's/^rpm=//p' "${src}" | head -1)"
    total="$(sed -n 's/^total=//p' "${src}" | head -1)"
    if [ -z "${rpm}" ] || [ "${rpm}" != "${total}" ]; then
        say "层不完整（${rpm:-0}/${total:-0}），未写完成标记"
        return 0
    fi
    printf 'tag=%s\nrpm=%s\n' "${PS_TAG}" "${rpm}" >"${DIR}/${MARK}" ||
        die "无法写入完成标记: ${DIR}/${MARK}"
    say "取层完成: ${rpm} 个包（${PS_TAG}）"
}

# 池的来源标签只在构建开始时写：那一池字节对应哪一段输入，只有收割它的
# 那一轮知道。定时任务拿它和实时指纹比对，决定能不能把池挂到当前 key 上。
ps_record()
{
    printf 'tag=%s\nkey=%s\narch=%s\nat=%s\n' \
        "${PS_TAG}" "${PS_KEY}" "${ARCH}" "$(date -u +%FT%TZ)" \
        >"${DIR}/.input-key" || die "无法写入输入标签: ${DIR}/.input-key"
}

# 清单只覆盖目录里已有的 RPM：预热不补差、不向上游取任何字节。条目按名字
# 排序，与 payload-publish 打包时的 --sort=name 一致，同一池两次预热得到
# 同一层摘要，重复推送才可能被判为「已有」而跳过。
ps_manifest()
{
    local f out="${tmp}/payload-manifest.txt" n
    n="$(find "${DIR}" -maxdepth 1 -type f -name '*.rpm' | wc -l | tr -d ' ')"
    [ "${n}" -gt 0 ] || return 1
    {
        printf '# AirymaxOS payload manifest\n'
        printf 'arch=%s\n' "${ARCH}"
        printf 'count=%s\n' "${n}"
        find "${DIR}" -maxdepth 1 -type f -name '*.rpm' | sort |
            while IFS= read -r f; do
                printf 'rpm %s %s\n' \
                    "$(sha256sum "${f}" | cut -d' ' -f1)" "${f##*/}"
            done
    } >"${out}"
}

warm_tag()
{
    local src="$1" tag

    [ -f "${src}" ] || {
        say "池无输入标签（${src}），本轮不预热"
        return 1
    }
    if ! ps_key "${ARCH}"; then
        say "上游元数据不可达，本轮不预热"
        return 1
    fi
    tag="$(sed -n 's/^tag=//p' "${src}" | head -1)"
    if [ "${tag}" != "${PS_TAG}" ]; then
        say "池对应 ${tag:-未知}，实时指纹为 ${PS_TAG}，本轮不预热"
        return 1
    fi
    ps_manifest || {
        say "池内没有 RPM（${DIR}），本轮不预热"
        return 1
    }
    ps_report
}

warm()
{
    [ -n "${DIR}" ] || { err "--dir 必填"; exit "${EINVAL}"; }
    local src="${DIR}/.input-key"

    warm_tag "${src}" || return 0
    bash "${ROOT}/ci/gates/payload-publish.sh" push \
        --dir "${DIR}" --manifest "${tmp}/payload-manifest.txt" \
        --tag "${PS_TAG}" --arch "${ARCH}" \
        --ref "${REF}" --token "${TOKEN}" || {
        err "预热推送失败: ${PS_TAG}"
        return 1
    }
}

# 每个 seed 层的创建时间取自 manifest 注解。tag 里是内容指纹，排不出先后；
# 注解由发布端在首次推送时写下，幂等重推不会改写它，正好是「这一层何时进库」
# 的稳定证据。取不到注解（早于注解上线的层、registry 不回注解）时按最早处理，
# 于是它们先被删除——这正是期望：无法证明新鲜的层不该占着配额。
gc_stamp()
{
    local tag="$1" arch at=""
    arch="$(printf '%s' "${tag}" | cut -d- -f2)"
    if oras manifest fetch "${REF}:${tag}" >"${tmp}/gc-manifest.json" 2>/dev/null; then
        at="$(python3 - "${tmp}/gc-manifest.json" "${ANN_CREATED}" <<'PY'
import json
import sys

try:
    with open(sys.argv[1], encoding="utf-8") as fh:
        doc = json.load(fh)
except (OSError, ValueError):
    raise SystemExit(0)
print(doc.get("annotations", {}).get(sys.argv[2], ""))
PY
)"
    fi
    printf '%s %s %s\n' "${arch}" "${at:-0000}" "${tag}" >>"${tmp}/seed.txt"
}

# 保留判据只有一条：同一架构内按创建时间倒序，前 KEEP 个留下。架构从 tag 的
# 第二段读，不另立清单——清单会与 tag 分叉，而 tag 是 registry 上的事实。
# 删除失败时把回收端的原话带进错误行：丢掉 stderr 后失败只剩一个 tag 名，
# 分不清是权限、登录还是链路，定不了根因。
#
# 删除计划整份交给回收端，结果逐 tag 回成一行 "ok<TAB>tag" 或
# "fail<TAB>tag<TAB>原因"：ghcr 按版本删，同一版本挂着几个 tag 只有看全份
# 计划才能判断能不能删（见 ci/lib/ghcr.py）。汇总端因此只认结果行一种口径，
# 回收端没跑起来时也由这里补成同样的行。
gc_seed()
{
    local total planned done=0 rc=0 archs
    [ -s "${tmp}/seed.txt" ] || {
        say "没有 seed 层，无需回收"
        return 0
    }
    total="$(wc -l <"${tmp}/seed.txt" | tr -d ' ')"
    LC_ALL=C sort -k1,1 -k2,2r "${tmp}/seed.txt" |
        awk -v k="${KEEP}" '{n[$1]++; if (n[$1] > k) print $3}' >"${tmp}/gc-del.txt"
    planned="$(wc -l <"${tmp}/gc-del.txt" | tr -d ' ')"
    archs="$(awk '{print $1}' "${tmp}/seed.txt" | sort -u | tr '\n' ' ')"
    if [ "${DRY}" -eq 1 ]; then
        gc_dry
    else
        gc_run
        gc_tally
        done="$(awk -F'\t' '$1 == "ok" { n++ } END { print n + 0 }' \
            "${tmp}/gc-result.txt")"
        if awk -F'\t' '$1 == "fail" { f = 1 } END { exit !f }' \
            "${tmp}/gc-result.txt"; then
            rc=1
        fi
    fi
    say "seed 层 ${total} 个（架构: ${archs% }），每架构保留 ${KEEP}，删除 ${done}/${planned}"
    [ "${DRY}" -eq 0 ] || say "dry-run：一个层都没有删"
    return "${rc}"
}

# gc_dry —— 预览待删的 seed 层，不动任何远端状态。
gc_dry()
{
    local tag

    while IFS= read -r tag; do
        say "待删 seed 层: ${tag}"
    done <"${tmp}/gc-del.txt"
}

# gc_run —— 执行回收；回收端未跑起来时补齐逐行失败结果，保证两种口径
# 都由 gc-result.txt 承载。
gc_run()
{
    gc_plan_apply >"${tmp}/gc-result.txt" ||
        gc_unrun >"${tmp}/gc-result.txt"
}

# gc_tally —— 把回收端逐行结果翻成可读告示；成败计数与判负由调用方从结果
# 文件汇总，避免汇总状态在函数间隐式传递。
gc_tally()
{
    local st tag why

    while IFS=$'\t' read -r st tag why; do
        case "${st}" in
        ok)   say "已删 seed 层: ${tag}" ;;
        fail) err "seed 层删除失败: ${tag}（${why}）" ;;
        esac
    done <"${tmp}/gc-result.txt"
}

# 回收端没跑起来（非零退出、没有结果行）：逐 tag 回一行失败。是否跑起来只有
# 调用点知道，所以由调用点补行，汇总端不必再分两种口径。
gc_unrun()
{
    while IFS= read -r tag; do
        printf 'fail\t%s\t回收端未执行\n' "${tag}"
    done <"${tmp}/gc-del.txt"
}

# 回收端按 registry 分两路。ghcr 不接受 registry 侧的 manifest 删除，只能走
# GitHub Packages REST API；其它 registry 仍走 OCI 的 manifest 删除。两路都逐
# tag 回一行结果，非零退出只表示回收端本身没跑起来。
gc_plan_apply()
{
    local tag why drc
    if [ "${REF%%/*}" = "ghcr.io" ]; then
        gc_api_delete
        return
    fi
    while IFS= read -r tag; do
        drc=0
        why="$(oras manifest delete --force "${REF}:${tag}" 2>&1 >/dev/null)" || drc=$?
        if [ "${drc}" -eq 0 ]; then
            printf 'ok\t%s\n' "${tag}"
        else
            printf 'fail\t%s\trc=%s: %s\n' "${tag}" "${drc}" \
                "$(printf '%s' "${why}" | head -1)"
        fi
    done <"${tmp}/gc-del.txt"
}

# Packages API 的删除单位是版本：同一版本挂着的其它 tag 会一并消失，而保留
# 判据是按 tag 算的——先取全量版本表、只删每个 tag 都在计划内的版本，这段
# 判定实现在 ci/lib/ghcr.py，这里只负责传参。失败与否只由结果行传递
# （gc_seed 按行计数），本函数非零退出只表示回收端本身没跑起来。
gc_api_delete()
{
    local path="${REF#*/}"
    python3 "${LIB}/ghcr.py" --token "${TOKEN}" \
        --owner "${path%%/*}" --pkg "${path#*/}" --plan "${tmp}/gc-del.txt"
}

gc_build()
{
    local n
    [ -s "${tmp}/build.txt" ] || return 0
    n="$(wc -l <"${tmp}/build.txt" | tr -d ' ')"
    say "build- 层 ${n} 个，不回收：发布清单不在本仓库产出，删除缺事实来源"
}

gc_login()
{
    command -v oras >/dev/null 2>&1 || {
        say "缺少 oras，跳过回收"
        return 1
    }
    if [ -n "${TOKEN}" ]; then
        printf '%s\n' "${TOKEN}" |
            oras login "${REF%%/*}" --username airymax --password-stdin \
            >/dev/null 2>&1 || {
            say "registry 登录失败，跳过回收"
            return 1
        }
    fi
    oras repo tags "${REF}" >"${tmp}/tags.txt" 2>"${tmp}/tags.log" || {
        say "无法列出 ${REF} 的 tag（$(head -1 "${tmp}/tags.log" 2>/dev/null)），跳过回收"
        return 1
    }
}

gc()
{
    gc_login || return 0
    : >"${tmp}/seed.txt"
    : >"${tmp}/build.txt"
    while IFS= read -r tag; do
        case "${tag}" in
        seed-*) gc_stamp "${tag}" ;;
        build-*) printf '%s\n' "${tag}" >>"${tmp}/build.txt" ;;
        esac
    done <"${tmp}/tags.txt"
    gc_seed
    local rc=$?
    gc_build
    return "${rc}"
}

case "${CMD}" in
probe) probe ;;
fetch) fetch ;;
warm)  warm ;;
gc)    gc ;;
esac
