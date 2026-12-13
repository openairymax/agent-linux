#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/gates/release-version.sh — 发布 tag 归一化与合法性校验
#
# 用法: ci/ci.sh release-version [--tag TAG]
#
# 发布链上的版本号只允许一个来源：tag 事件取 github.ref_name，手动触发取
# inputs.tag。归一化（补 v 前缀）与格式校验收在这里，后续每一步只读
# tag/ver 两个输出，不再各自解析一遍。
#
# 非法 tag 必须在最便宜的一步失败：它一旦漏过去，四架构内核构建会按一个
# 不存在的版本号产包，签名与 Release 也随之指向错误版本。
#
# 格式合法还不够：tag 还必须是树内声明的版本。0.0.3 的教训是「只推导 tag」，
# 于是给旧树打新 tag 也能整轮跑完，产物名字与包内版本各说各话，直到装机
# 才发现 os-release、内核 vendor 宏与 Release 对不上。树内版本的唯一来源是
# distro/release/os-release 的 VERSION_ID；-rcN 与正式版共享同一个基线版本，
# 因此只比基线。
#
# 输出（$GITHUB_OUTPUT）: tag=<vX.Y.Z> ver=<X.Y.Z> pre_rel=<true|false>
# epoch=<提交时间秒>；本地运行时打印到 stderr。pre_rel 由 tag 后缀判定：
# -rcN/-betaN 是预发布，正式 tag 也不是 latest——页面建好先停在 held，
# 等实机验收后由发布机推进。epoch 是 SOURCE_DATE_EPOCH 的唯一来源：它
# 此前是 release.yml 里的一行 `echo "value=$(git log …)" >> $GITHUB_OUTPUT`，
# 组合形态逃过内联计数（check_workflows 第 1 条），仓库外也无从复算。
#
# 退出码: 0 通过；1 tag 非法或与树内版本不同源；5 参数不满足。
# ===========================================================================
set -uo pipefail

readonly EINVAL=5
readonly VERSION_RE='^[0-9]+\.[0-9]+\.[0-9]+(-rc[0-9]+)?$'
# shellcheck source=../lib/log.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../lib" && pwd -P)/log.sh"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
readonly OS_RELEASE="${ROOT}/distro/release/os-release"

# tree_ver —— 树内声明的产品版本；缺声明时返回空，由调用方报错。
tree_ver()
{
    awk -F'"' '/^VERSION_ID="/ { print $2; exit }' "${OS_RELEASE}" 2>/dev/null
}

TAG="${RELEASE_TAG:-}"

while [ "$#" -gt 0 ]; do
    case "$1" in
        --tag)     TAG="${2:-}"; shift 2 ;;
        -h|--help) echo "用法: ci/ci.sh release-version [--tag TAG]"; exit 0 ;;
        *) die "未知参数: $1" ;;
    esac
done

[ -n "${TAG}" ] || { err "缺少发布 tag（--tag 或 RELEASE_TAG）"; exit "${EINVAL}"; }

case "${TAG}" in v*) ;; *) TAG="v${TAG}" ;; esac
ver="${TAG#v}"

printf '%s' "${ver}" | grep -Eq "${VERSION_RE}" ||
    die "非法的发布 tag: ${TAG}（应为 vX.Y.Z 或 vX.Y.Z-rcN）"

[ -r "${OS_RELEASE}" ] || die "缺少版本声明: distro/release/os-release"
tree="$(tree_ver)"
[ -n "${tree}" ] || die "distro/release/os-release 未声明 VERSION_ID"
[ "${ver%%-rc*}" = "${tree}" ] ||
    die "tag ${TAG} 与树内版本 ${tree} 不同源（先改 distro/release/os-release 再打 tag）"

out_set tag "${TAG}"
out_set ver "${ver}"
# SOURCE_DATE_EPOCH 取被发布提交的时间：可复现构建要求同一份源码得到同一份
# 产物，用「打包那一刻」会让同 tag 的两次重建摘要不同。缺 git 历史就没有
# 可复现的取值，宁可在这里判负，也不让下游拿空值继续。
epoch="$(git -C "${ROOT}" log -1 --pretty=%ct 2>/dev/null)"
[ -n "${epoch}" ] || die "无法从提交时间推导 SOURCE_DATE_EPOCH（需要 git 历史）"
out_set epoch "${epoch}"
# 预发布只看 tag 后缀。此前这段 case 内联在 release.yml 的 publish job 里，
# 与门禁各写一套版本口径：门禁收紧后内联仍会放行。-beta 不在合法后缀里，
# 已由上面的格式校验拦下，此处只需 rc。
case "${ver}" in
    *-rc[0-9]*) out_set pre_rel true ;;
    *)          out_set pre_rel false ;;
esac
say "发布版本 ${TAG}（ver=${ver}）"
