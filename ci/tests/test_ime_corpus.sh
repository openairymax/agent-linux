#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/test_ime_corpus.sh — ci/gates/ime-corpus.sh 的回归夹具
#
# 钉住的判据：
#   负向：未知参数、--root 缺值/目录不存在退 5；缺 Cargo.lock 与编译器
#         钉版不一致判 1；假 cargo 让语料测试失败时门禁判 1 且报
#         「中文输入语料回归未通过」。
#   正向：在隔离 FX 树中用假 rustc（1.90.0）与假 cargo 跑通，断言退出码 0、
#         输出「中文输入语料通过」，并核对 cargo 收到 --offline --locked 与
#         语料测试选择参数，构建目标落在源码树之外。
#
# 用法: bash ci/tests/test_ime_corpus.sh
# 退出码: 0 全部通过；1 有断言失败。
# ===========================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
FX="${tmp}/fx"
GATE="${FX}/ci/gates/ime-corpus.sh"
LOG="${tmp}/cargo.log"
fails=0

ok() { printf 'ok   %s\n' "$*"; }
bad() { printf 'FAIL %s\n' "$*"; fails=$((fails + 1)); }

mkbins()
{
    mkdir -p "${tmp}/bin"
    cat >"${tmp}/bin/cargo" <<'EOF'
#!/usr/bin/env bash
{
    printf 'cargo'
    for a in "$@"; do printf ' %s' "$a"; done
    printf '\n'
    printf 'target=%s\n' "${CARGO_TARGET_DIR:-}"
} >>"${FAKE_LOG:-/dev/null}"
if [ -n "${FAKE_CARGO_FAIL:-}" ]; then
    case " $* " in
    *"${FAKE_CARGO_FAIL}"*) echo "fake cargo fail: $*" >&2; exit 1 ;;
    esac
fi
exit 0
EOF
    cat >"${tmp}/bin/rustc" <<'EOF'
#!/usr/bin/env bash
printf 'rustc %s (fake)\n' "${FAKE_RUSTC_VER:-1.90.0}"
EOF
    chmod +x "${tmp}/bin/cargo" "${tmp}/bin/rustc"
}

seed()
{
    rm -rf "${FX}" "${LOG}"
    mkdir -p "${FX}/ci/gates" "${FX}/ci/lib" "${FX}/system/tui" \
        "${tmp}/tmp"
    cp "${ROOT}/ci/gates/ime-corpus.sh" "${GATE}"
    cp "${ROOT}/ci/lib/log.sh" "${FX}/ci/lib/log.sh"
    cp "${ROOT}/ci/lib/tui_gate.sh" "${FX}/ci/lib/tui_gate.sh"
    printf '[workspace]\nmembers = []\n' >"${FX}/system/tui/Cargo.toml"
    : >"${FX}/system/tui/Cargo.lock"
    mkbins
}

run()
{
    env -u GITHUB_OUTPUT -u GITHUB_ENV -u GITHUB_ACTIONS \
        PATH="${tmp}/bin:${PATH}" TMPDIR="${tmp}/tmp" FAKE_LOG="${LOG}" \
        bash "${GATE}" "$@" 2>&1
}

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

out="$(run --bogus)"; rc=$?
check "未知参数退 5" 5 "${rc}" "${out}" "未知参数"

out="$(run --root)"; rc=$?
check "--root 缺值退 5" 5 "${rc}" "${out}" "需要目录路径"

out="$(run --root "${tmp}/absent")"; rc=$?
check "--root 不存在退 5" 5 "${rc}" "${out}" "目录不存在"

out="$(run --help)"; rc=$?
check "帮助退 0" 0 "${rc}" "${out}" "用法:"

# 负向：缺 Cargo.lock
seed
rm -f "${FX}/system/tui/Cargo.lock"
out="$(run --root "${FX}")"; rc=$?
check "缺 Cargo.lock 判负" 1 "${rc}" "${out}" "缺少 system/tui/Cargo.lock"

# 负向：编译器与钉版不一致
seed
out="$(FAKE_RUSTC_VER=1.89.0 run --root "${FX}")"; rc=$?
check "钉版不一致判负" 1 "${rc}" "${out}" "与钉版 1.90.0 不一致"

# 负向：假 cargo 让语料测试失败
seed
out="$(FAKE_CARGO_FAIL=corpus run --root "${FX}")"; rc=$?
check "语料测试失败判负" 1 "${rc}" "${out}" "中文输入语料回归未通过"

# 正向：假 cargo 全绿
seed
out="$(run --root "${FX}")"; rc=$?
check "正向通过退 0" 0 "${rc}" "${out}" "中文输入语料通过"
if grep -qF 'cargo test --offline --locked -p boot-ime --test corpus -- --nocapture' \
        "${LOG}" &&
    grep -qF "target=${tmp}/tmp/airy-tui-target" "${LOG}"; then
    ok "cargo 参数与出树目标目录正确"
else
    bad "cargo 参数或目标目录不符"
    printf '%s\n' "$(cat "${LOG}")" >&2
fi

if [ "${fails}" -ne 0 ]; then
    printf 'test_ime_corpus: %d 项失败\n' "${fails}"
    exit 1
fi
printf 'test_ime_corpus: 全部通过\n'
