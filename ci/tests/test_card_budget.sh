#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/test_card_budget.sh — card-budget 门禁的分支回归
#
# 判据读的是真实提交的行数，只有夹具能稳定复现边界：正好在声明值、容差
# 边界、超容差、越单卡上限、自助声明、未指定对象、空范围、合并提交、
# 子仓指针与二进制改动，逐条钉死退出码与判据名。
#
# 用法: bash ci/tests/test_card_budget.sh
# 退出码: 0 全部通过；1 有断言失败。
# ===========================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
PY="${ROOT}/ci/checks/card_budget.py"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
fails=0
REPO="${tmp}/repo"

lines()
{
    seq 1 "$1" | sed 's/^/fn f/' >"${REPO}/${2}"
}

mkrepo()
{
    rm -rf "${REPO}"
    git init -q "${REPO}"
    git -C "${REPO}" config user.email t@example.invalid
    git -C "${REPO}" config user.name tester
    printf 'base\n' >"${REPO}/src.rs"
    git -C "${REPO}" add -A
    git -C "${REPO}" commit -q -m "init"
}

spot()
{
    git -C "${REPO}" add -A
    git -C "${REPO}" commit -q -m "$1"
    tip="$(git -C "${REPO}" rev-parse HEAD)"
    base="$(git -C "${REPO}" rev-parse HEAD~1)"
}

run()
{
    out="$(python3 "${PY}" --root "${REPO}" --range "${base}..${tip}" "$@" 2>&1)"
    code=$?
}

assert()
{
    local label="$1" want="$2" needle="$3"

    if [ "${code}" -eq "${want}" ] && printf '%s' "${out}" | grep -qF "${needle}"; then
        printf 'ok   %s\n' "${label}"
        return 0
    fi
    printf 'FAIL %s（rc=%s，期望 %s，判据「%s」）\n' "${label}" "${code}" "${want}" "${needle}"
    printf '%s\n' "${out}" >&2
    fails=$((fails + 1))
}

mkrepo

lines 50 f50.rs
spot "card: 恰好五十行"
run
assert "声明值放行" 0 "判 1 个提交"

lines 60 f60.rs
spot "card: 容差边界"
run
assert "容差边界放行" 0 "判 1 个提交"

lines 61 f61.rs
spot "card: 越过容差"
run
assert "超容差判负" 1 "偏离声明 50 行"

lines 301 f301.rs
spot "card: 越过上限"
run
assert "越单卡上限判负" 1 "超过单卡上限 300 行"

lines 100 f100.rs
spot "card: 自助声明"
run --declared 100
assert "自助声明放行" 0 "判 1 个提交"

out="$(python3 "${PY}" --root "${REPO}" 2>&1)"
code=$?
assert "未指定对象退 3" 3 "未指定判定对象"

mark="$(git -C "${REPO}" rev-parse HEAD)"
out="$(python3 "${PY}" --root "${REPO}" --range "${mark}..${mark}" 2>&1)"
code=$?
assert "空范围退 3" 3 "没有提交"

out="$(python3 "${PY}" --root "${REPO}" --range "no-such-rev" 2>&1)"
code=$?
assert "范围不可读退 5" 5 "取不到提交范围"

out="$(python3 "${PY}" --root "${REPO}" --range "${base}..${tip}" --bogus 2>&1)"
code=$?
assert "未知参数退 5" 5 "未知参数"

# 合并提交把两条历史并成一条，按两侧分别计行会重复入账。
git -C "${REPO}" checkout -q -b side
lines 20 fside.rs
spot "card: 分支"
git -C "${REPO}" checkout -q -
lines 55 fmain.rs
spot "card: 主线"
git -C "${REPO}" merge -q --no-ff side -m "card: 合并"
tip="$(git -C "${REPO}" rev-parse HEAD)"
out="$(python3 "${PY}" --root "${REPO}" --commit "${tip}" 2>&1)"
code=$?
assert "合并提交不入卡判" 3 "合并提交"

# 子仓指针在主仓的形态是一条 160000 的 gitlink，行数是 1/1 而非零；
# 单独起一个仓，避免同一路径既是文件又是指针。
PTR="${tmp}/ptr"
git init -q "${PTR}"
git -C "${PTR}" config user.email t@example.invalid
git -C "${PTR}" config user.name tester
printf 'x\n' >"${PTR}/README.md"
git -C "${PTR}" add -A
git -C "${PTR}" commit -q -m "init"
git -C "${PTR}" update-index --add --cacheinfo "160000,$(git -C "${PTR}" rev-parse HEAD),system"
git -C "${PTR}" commit -q -m "card: 指针"
out="$(python3 "${PY}" --root "${PTR}" \
    --range "$(git -C "${PTR}" rev-parse HEAD~1)..$(git -C "${PTR}" rev-parse HEAD)" 2>&1)"
code=$?
assert "子仓指针不入卡判" 3 "无文本改动"

out="$(python3 "${PY}" --help 2>&1)"
code=$?
assert "帮助含用法行" 0 "用法:"

if [ "${fails}" -ne 0 ]; then
    printf 'test_card_budget: %d 项失败\n' "${fails}"
    exit 1
fi
printf 'test_card_budget: 全部通过\n'
