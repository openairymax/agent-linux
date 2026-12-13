#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/test_gate_set.sh — gate-set 编排门禁的分支回归
#
# gate-set 的价值全在「十门是否都被调用、日志是否真的落盘、退出码是否按
# 最差合并」三件事上。真实门禁跑一轮要几十分钟，不适合当夹具；这里用一棵
# 假仓根，把每个分支的退出码分别注入，逐条钉死摘要与退出码。
#
# 用法: bash ci/tests/test_gate_set.sh
# 退出码: 0 全部通过；1 有断言失败。
# ===========================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
GATE="${ROOT}/ci/gates/gate-set.sh"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
fails=0
REPO="${tmp}/repo"
OUT="${tmp}/out"
mkdir -p "${REPO}/ci"

cat >"${REPO}/ci/ci.sh" <<'FAKE'
#!/usr/bin/env bash
gate="$1"
shift || true
case "${gate}" in
no-stub) printf 'fake no-stub\n'; exit "${FAKE_NO_STUB:-0}" ;;
doc-contract) printf 'fake doc-contract\n'; exit "${FAKE_DOC:-0}" ;;
tri-state) printf 'fake tri-state\n'; exit "${FAKE_TRI:-0}" ;;
card-budget) printf 'fake card-budget %s\n' "$*"; exit "${FAKE_CARD:-0}" ;;
tui-frame) [ "${FAKE_SILENT:-0}" = 1 ] || printf 'fake tui-frame\n'; exit "${FAKE_FRAME:-0}" ;;
*) printf 'fake %s\n' "${gate}"; exit 0 ;;
esac
FAKE

run()
{
    rm -rf "${OUT}"
    out="$(bash "${GATE}" --root "${REPO}" --out "${OUT}" "$@" 2>&1)"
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

rows()
{
    grep -c '^QG-' "${OUT}/summary.tsv"
}

count_is()
{
    local label="$1" want="$2" got="$3"

    if [ "${got}" = "${want}" ]; then
        printf 'ok   %s\n' "${label}"
        return 0
    fi
    printf 'FAIL %s（实际 %s，期望 %s）\n' "${label}" "${got}" "${want}"
    fails=$((fails + 1))
}

run
assert "全集全绿退 0" 0 "判 10 门"
count_is "十份日志落盘" 10 "$(ls "${OUT}"/*/gate.log 2>/dev/null | wc -l)"
count_is "摘要十行" 10 "$(rows)"
count_is "QG-03 在全集内" 1 "$(grep -c '^QG-03' "${OUT}/summary.tsv")"
conf="$(grep '^QG-05' "${OUT}/summary.tsv")"
case "${conf}" in
*'lang-lock + quality-metrics'*) printf 'ok   QG-05 合并两条判据\n' ;;
*) printf 'FAIL QG-05 未合并两条判据: %s\n' "${conf}" >&2; fails=$((fails + 1)) ;;
esac

FAKE_NO_STUB=1
export FAKE_NO_STUB
run
unset FAKE_NO_STUB
assert "单门判负退出 1" 1 "判负 1"
count_is "判负写进摘要" 1 "$(grep -c '^QG-02.*判负' "${OUT}/summary.tsv")"

FAKE_TRI=3
export FAKE_TRI
run
assert "不适用退 3" 3 "不适用"
run --allow-na
assert "归档场景放行不适用" 0 "不适用"
count_is "不适用仍记入摘要" 1 "$(grep -c '^QG-10.*不适用' "${OUT}/summary.tsv")"
unset FAKE_TRI

FAKE_DOC=5
export FAKE_DOC
run
unset FAKE_DOC
assert "环境失败退 5" 5 "环境失败"

run --only QG-07
assert "单选只跑一门" 0 "判 1 门"
count_is "单选一份日志" 1 "$(rows)"

run --only QG-99
assert "未知门禁退 5" 5 "未知门禁编号"

run --bogus
assert "未知参数退 5" 5 "未知参数"

run --card-range "base..tip"
assert "卡范围透传" 0 "判 10 门"
count_is "QG-04 收到范围" 1 "$(grep -cF -- '--range base..tip' "${OUT}/QG-04/gate.log")"

FAKE_SILENT=1 run
assert "空日志判红" 5 "缺 gate.log"

# 门禁脚本第一行注释里的 QG 编号是判据的挂靠点：写错编号等于把一条判据登记
# 到另一条门禁名下，读的人按编号查门禁会查到别的东西。实测两处陈旧登记在标题
# 行——度量棘轮自称 QG-01／QG-02（本版 QG-01 是构建、QG-02 是零桩），固件闭包
# 沿用 0.0.4 的 QG-10（本版 QG-10 是三态判定）。标题行的编号与脚本名必须成对
# 出现在 STEPS 里；正文里的历史引用不受此判据约束（那里是记述，不是挂靠）。
pairs="$(sed -n '/^STEPS=(/,/^)/p' "${GATE}" \
    | sed -n "s/^ *'\(QG-[0-9][0-9]\)|\([a-z0-9-]*\).*/\1 \2/p")"
for script in "${ROOT}"/ci/gates/*.sh; do
    base="$(basename "${script}" .sh)"
    for id in $(sed -n '1,6p' "${script}" | grep -o 'QG-[0-9][0-9]' | sort -u); do
        if printf '%s\n' "${pairs}" | grep -qx "${id} ${base}"; then
            printf 'ok   编号登记 %s → %s\n' "${id}" "${base}"
        else
            printf 'FAIL 编号登记 %s 不属于 %s\n' "${id}" "${base}" >&2
            fails=$((fails + 1))
        fi
    done
done

if [ "${fails}" -ne 0 ]; then
    printf 'test_gate_set: %d 项失败\n' "${fails}"
    exit 1
fi
printf 'test_gate_set: 全部通过\n'
