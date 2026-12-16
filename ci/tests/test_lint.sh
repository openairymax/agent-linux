#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/test_lint.sh — ci/gates/lint.sh 的参数与退出码透传回归
#
# 钉住的判据：gates/lint.sh 是薄封装，必须 exec 同 FX 树的 ci/lint.sh，
# 把全部参数原样透传（含带空格参数）并把下层退出码 0/1/5 原样回传。夹具
# 在 mktemp FX 树中写入受控的假 ci/lint.sh 记录收到的参数，绝不让它落到
# 真实仓库的 ci/lint.sh，从而杜绝递归跑全量夹具。
#
# 用法: bash ci/tests/test_lint.sh
# 退出码: 0 全部通过；1 有断言失败。
# ===========================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
FX="${tmp}/fx"
GATE="${FX}/ci/gates/lint.sh"
LOG="${tmp}/args.log"
fails=0

ok() { printf 'ok   %s\n' "$*"; }
bad() { printf 'FAIL %s\n' "$*"; fails=$((fails + 1)); }

seed()
{
    rm -rf "${FX}" "${LOG}"
    mkdir -p "${FX}/ci/gates"
    cp "${ROOT}/ci/gates/lint.sh" "${GATE}"
    cat >"${FX}/ci/lint.sh" <<'EOF'
#!/usr/bin/env bash
{
    printf 'argc=%s\n' "$#"
    for a in "$@"; do
        printf 'arg=<%s>\n' "$a"
    done
} >"${FAKE_LINT_LOG:?}"
printf 'fake lint called\n'
exit "${FAKE_LINT_RC:-0}"
EOF
}

run() { FAKE_LINT_LOG="${LOG}" bash "${GATE}" "$@" 2>&1; }

check()
{
    local name="$1" want="$2" got="$3" out="$4" needle="$5"

    if [ "${got}" != "${want}" ]; then
        bad "${name}（rc=${got}，期望 ${want}）"
        printf '%s\n' "${out}" >&2
        return
    fi
    if [ -n "${needle}" ] && ! grep -qF <<<"${out}" -- "${needle}"; then
        bad "${name}（输出缺「${needle}」）"
        printf '%s\n' "${out}" >&2
        return
    fi
    ok "${name}"
}

seed

# 正向：无参数，下层返回 0
out="$(FAKE_LINT_RC=0 run)"; rc=$?
check "无参数透传退 0" 0 "${rc}" "${out}" "fake lint called"
grep -qx 'argc=0' "${LOG}" && ok "无参数不增不减" ||
    bad "无参数下参数量不符"

# 正向：多参数原样透传（含带空格的参数）
out="$(FAKE_LINT_RC=0 run --no-distro --no-distro-tests "a b")"; rc=$?
check "多参数透传退 0" 0 "${rc}" "${out}" "fake lint called"
if grep -qx 'argc=3' "${LOG}" &&
    grep -qx 'arg=<--no-distro>' "${LOG}" &&
    grep -qx 'arg=<--no-distro-tests>' "${LOG}" &&
    grep -qx 'arg=<a b>' "${LOG}"; then
    ok "参数逐字透传"
else
    bad "参数透传失真"
    printf '%s\n' "$(cat "${LOG}")" >&2
fi

# 负向：下层判负退出码 1 原样回传
out="$(FAKE_LINT_RC=1 run)"; rc=$?
check "下层判负透传 1" 1 "${rc}" "${out}" "fake lint called"

# 负向：下层参数不满足退出码 5 原样回传
out="$(FAKE_LINT_RC=5 run --no-distro)"; rc=$?
check "下层退 5 透传" 5 "${rc}" "${out}" "fake lint called"

if [ "${fails}" -ne 0 ]; then
    printf 'test_lint: %d 项失败\n' "${fails}"
    exit 1
fi
printf 'test_lint: 全部通过\n'
