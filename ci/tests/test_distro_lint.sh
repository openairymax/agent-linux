#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/test_distro_lint.sh — distro-lint 门禁回归夹具
#
# 钉住的判据：
#   正向：按脚本位置定位 ROOT 并转调 ci/suites/distro/run-lint.sh，正向退出码 0，
#         --no-tests 原样透传（参数判定留在子仓入口）。
#   负向：子仓入口判负的 rc=1 与参错 rc=2 均原样透传，不吞退出码。
#
# 用法: bash ci/tests/test_distro_lint.sh
# 退出码: 0 全部通过；1 有断言失败。
# ===========================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
FX="${tmp}/fx"
LOG="${tmp}/calls.log"
fails=0

mkdir -p "${FX}/ci/gates" "${FX}/ci/lib" "${FX}/ci/suites/distro"
cp "${ROOT}/ci/gates/distro-lint.sh" "${FX}/ci/gates/"
cp "${ROOT}/ci/lib/log.sh" "${FX}/ci/lib/"
cat >"${FX}/ci/suites/distro/run-lint.sh" <<'EOF'
#!/usr/bin/env bash
printf 'run-lint%s\n' "${*:+ $*}" >>"${STUB_LOG}"
case "${1:-}" in
    ""|--no-tests) ;;
    *) printf '未知参数: %s\n' "$1" >&2; exit 2 ;;
esac
if [ "${LINT_FAIL:-0}" = "1" ]; then
    printf 'spec 校验失败: kernel.spec\n' >&2
    exit 1
fi
printf 'distro-lint: 0 errors\n'
EOF
chmod +x "${FX}/ci/suites/distro/run-lint.sh"
export STUB_LOG="${LOG}"

ok() { printf 'ok   %s\n' "$*"; }
bad() { printf 'FAIL %s\n' "$*"; fails=$((fails + 1)); }

run()
{
    ( cd "${tmp}" && bash "${FX}/ci/gates/distro-lint.sh" "$@" ) 2>&1
}

check()
{
    local name="$1" want="$2" got="$3" out="$4" needle="$5"
    if [ "${got}" -ne "${want}" ]; then
        bad "${name}（rc=${got}，期望 ${want}）"
        printf '%s\n' "${out}" >&2
        return 0
    fi
    case "${out}" in
    *"${needle}"*) ok "${name}" ;;
    *) bad "${name}（输出缺「${needle}」）"; printf '%s\n' "${out}" >&2 ;;
    esac
}

# 正向：无参数转调
: >"${LOG}"
out="$(run)"; rc=$?
check "正向退 0" 0 "${rc}" "${out}" "distro 静态门禁"
case "${out}" in
*"distro-lint: 0 errors"*) ok "子仓入口输出透出" ;;
*) bad "缺子仓入口输出" ;;
esac
grep -qx 'run-lint' "${LOG}" &&
    ok "无参数原样传入" || bad "参数传递不符"

# 正向：--no-tests 透传
: >"${LOG}"
out="$(run --no-tests)"; rc=$?
check "--no-tests 退 0" 0 "${rc}" "${out}" "distro-lint: 0 errors"
grep -qx 'run-lint --no-tests' "${LOG}" &&
    ok "--no-tests 已透传" || bad "--no-tests 未透传"

# 负向：子仓规则判负透传 rc=1
out="$(LINT_FAIL=1 run)"; rc=$?
check "规则失败透传 1" 1 "${rc}" "${out}" "spec 校验失败: kernel.spec"

# 负向：参数错透传 rc=2（判定在子仓）
out="$(run --bogus)"; rc=$?
check "参数错透传 2" 2 "${rc}" "${out}" "未知参数: --bogus"

if [ "${fails}" -ne 0 ]; then
    printf 'test_distro_lint: %d 项失败\n' "${fails}"
    exit 1
fi
printf 'test_distro_lint: 全部通过\n'
