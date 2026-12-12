#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/test_submodules.sh — ci/gates/submodules.sh 读点集合的回归
#
# 本门禁此前只有「默认集合 distro system」与「--assemble 从配方推导」两条
# 路径，定向流水线的十个作业各自内联同一段检出，于是 --read 成为唯一入口
# 后，名字校验与取齐两侧都必须钉住：
#
#   * 读点必须在 .gitmodules 里。内联形态下拼错只是 git 报一句 pathspec
#     不匹配，看不出是读点写错了；收敛后要在动手克隆之前就具名失败。
#   * 取到的目录非空。门禁的这一侧是「漏列」的最后一道防线，正例必须真的
#     走一次 update --init（夹具先 deinit 掉工作树），否则脚本只是空转。
#   * --assemble 与 --read 是两套互斥口径，同给要立刻拒绝。
#
# 子仓用本地裸库搭出来，全程离线；真树上的取齐由各条流水线负责。
#
# 用法: bash ci/tests/test_submodules.sh
# 退出码: 0 全部通过；1 有断言失败。
# ===========================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
FX="${tmp}/fx"
fails=0

mkdir -p "${FX}/ci/gates" "${FX}/ci/lib"
cp "${ROOT}/ci/gates/submodules.sh" "${FX}/ci/gates/submodules.sh"
cp "${ROOT}/ci/lib/log.sh" "${FX}/ci/lib/log.sh"

ok()
{
    printf 'ok   %s\n' "$*"
}

bad()
{
    printf 'FAIL %s\n' "$*"
    fails=$((fails + 1))
}

run()
{
    # 子仓取自本地裸库，git 默认禁止 file 传输；门禁本身不碰这条策略，
    # 由夹具以环境配置放行，保持门禁在 runner 上的行为不变。
    GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=protocol.file.allow \
        GIT_CONFIG_VALUE_0=always \
        bash "${FX}/ci/gates/submodules.sh" "$@" 2>&1
}

check()
{
    local name="$1" want="$2" got="$3" out="$4" needle="$5"

    if [ "${got}" != "${want}" ]; then
        bad "${name}（rc=${got}，期望 ${want}）"
        printf '%s\n' "${out}" >&2
        return 0
    fi
    case "${out}" in
    *"${needle}"*) ok "${name}" ;;
    *) bad "${name}（输出缺「${needle}」）"; printf '%s\n' "${out}" >&2 ;;
    esac
}

# repo — 一个带提交的裸库，供三处读点共用；子仓内容只要非空即可。
repo()
{
    local seed="${tmp}/seed"
    git init --quiet --bare "${tmp}/remote.git"
    git -C "${tmp}/remote.git" symbolic-ref HEAD refs/heads/main
    git init --quiet "${seed}"
    git -C "${seed}" config user.email "seed@example.com"
    git -C "${seed}" config user.name "seed"
    printf 'AirymaxOS\n' >"${seed}/VERSION"
    git -C "${seed}" add VERSION
    git -C "${seed}" commit --quiet -m "seed"
    git -C "${seed}" branch -M main
    git -C "${seed}" remote add origin "${tmp}/remote.git"
    git -C "${seed}" push --quiet origin main
}

# tree — 复刻定向流水线的形状：.gitmodules 声明 distro / system / kernel，
# 三者在索引里都有 gitlink，工作树先 deinit 掉，让正例真的走一次 checkout。
tree()
{
    rm -rf "${FX}/.gitmodules" "${FX}/distro" "${FX}/system" "${FX}/kernel"
    git init --quiet "${FX}"
    git -C "${FX}" config user.email "fx@example.com"
    git -C "${FX}" config user.name "fx"
    git -C "${FX}" add -A
    git -C "${FX}" commit --quiet -m "fixture"
    local name
    for name in distro system kernel; do
        git -C "${FX}" -c protocol.file.allow=always \
            submodule add --quiet "${tmp}/remote.git" "${name}"
    done
    git -C "${FX}" commit --quiet -m "submodules"
    git -C "${FX}" submodule deinit -f --all >/dev/null 2>&1
}

repo
tree

# 拼错的读点在 .gitmodules 对照时就失败，不进入克隆。
out="$(run --read distro kernal)"
check "未登记读点判拒绝" 1 "$?" "${out}" "读点 kernal 未在 .gitmodules 登记"

# 默认集合（distro system）是装机腿与通道回写的读点，也是 tui / payload
# 两条线在用的形态；工作树已 deinit，这一跑是真正的取齐。
out="$(run)"
check "默认集合取齐" 0 "$?" "${out}" "checkout submodules: distro system"
[ -s "${FX}/distro/VERSION" ] && [ -s "${FX}/system/VERSION" ] &&
    ok "默认集合目录非空" || bad "默认集合目录为空"

# 定向线各自点名自己的读点，kernel 只在需要 UAPI 头的作业里出现。
out="$(run --read kernel)"
check "定向读点取齐" 0 "$?" "${out}" "checkout submodules: kernel"

out="$(run --read)"
check "--read 缺读点退 1" 1 "$?" "${out}" "用法:"

out="$(run --assemble --read kernel)"
check "两套口径互斥" 1 "$?" "${out}" "--assemble 与 --read 只能取其一"

out="$(run --bogus)"
check "未知参数退 1" 1 "$?" "${out}" "未知参数: --bogus"

rm -f "${FX}/.gitmodules"
out="$(run --read kernel)"
check "缺 .gitmodules 判拒绝" 1 "$?" "${out}" ".gitmodules 不存在"

if [ "${fails}" -ne 0 ]; then
    printf 'test_submodules: %d 项失败\n' "${fails}"
    exit 1
fi
printf 'test_submodules: 全部通过\n'
