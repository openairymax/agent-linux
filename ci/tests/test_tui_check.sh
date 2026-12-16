#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/test_tui_check.sh — ci/gates/tui-check.sh 的回归夹具
#
# 钉住的判据：
#   负向：缺 --kind、非法 kind、cross 缺 --target、未知参数、--root 缺值/
#         不存在退 5；缺 Cargo.lock 与钉版不一致判 1；假 cargo 失败时判 1
#         并报「TUI 判据未通过」；未登记 cross 目标判 1。
#   正向：隔离 FX 树 + 假 cargo/rustc/rustup/gcc 下 fmt、clippy、test、build
#         与 cross 均返回 0。核对 clippy 注入 -D warnings、fmt 不带 --locked、
#         其余执行命令都注入 --offline --locked 且目标目录出树；cross 注入
#         登记表给出的交叉链接器并调用 rustup target add。
#
# 用法: bash ci/tests/test_tui_check.sh
# 退出码: 0 全部通过；1 有断言失败。
# ===========================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
FX="${tmp}/fx"
GATE="${FX}/ci/gates/tui-check.sh"
LOG="${tmp}/cargo.log"
CRT="${tmp}/crt/Scrt1.o"
fails=0

ok() { printf 'ok   %s\n' "$*"; }
bad() { printf 'FAIL %s\n' "$*"; fails=$((fails + 1)); }

mkbins()
{
    mkdir -p "${tmp}/bin" "${tmp}/crt"
    : >"${CRT}"
    cat >"${tmp}/bin/cargo" <<'EOF'
#!/usr/bin/env bash
{
    printf 'cargo'
    for a in "$@"; do printf ' %s' "$a"; done
    printf '\n'
    printf 'target=%s\n' "${CARGO_TARGET_DIR:-}"
    printf 'linker=%s\n' "${CARGO_TARGET_AARCH64_UNKNOWN_LINUX_GNU_LINKER:-}"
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
    cat >"${tmp}/bin/rustup" <<'EOF'
#!/usr/bin/env bash
{
    printf 'rustup'
    for a in "$@"; do printf ' %s' "$a"; done
    printf '\n'
} >>"${FAKE_LOG:-/dev/null}"
exit 0
EOF
    cat >"${tmp}/bin/aarch64-linux-gnu-gcc" <<'EOF'
#!/usr/bin/env bash
if [ "${1:-}" = "-print-file-name=Scrt1.o" ]; then
    printf '%s\n' "${FAKE_CRT:-/nonexistent}"
    exit 0
fi
exit 0
EOF
    chmod +x "${tmp}/bin/cargo" "${tmp}/bin/rustc" "${tmp}/bin/rustup" \
        "${tmp}/bin/aarch64-linux-gnu-gcc"
}

seed()
{
    rm -rf "${FX}" "${LOG}"
    mkdir -p "${FX}/ci/gates" "${FX}/ci/lib" "${FX}/system/tui" \
        "${tmp}/tmp"
    cp "${ROOT}/ci/gates/tui-check.sh" "${GATE}"
    cp "${ROOT}/ci/lib/log.sh" "${FX}/ci/lib/log.sh"
    cp "${ROOT}/ci/lib/tui_gate.sh" "${FX}/ci/lib/tui_gate.sh"
    cp "${ROOT}/ci/lib/cross.sh" "${FX}/ci/lib/cross.sh"
    printf '[workspace]\nmembers = []\n' >"${FX}/system/tui/Cargo.toml"
    : >"${FX}/system/tui/Cargo.lock"
    mkbins
}

run()
{
    env -u GITHUB_OUTPUT -u GITHUB_ENV -u GITHUB_ACTIONS \
        PATH="${tmp}/bin:${PATH}" TMPDIR="${tmp}/tmp" FAKE_LOG="${LOG}" \
        FAKE_CRT="${CRT}" bash "${GATE}" "$@" 2>&1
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

out="$(run)"; rc=$?
check "缺 --kind 退 5" 5 "${rc}" "${out}" "用法:"

out="$(run --kind nope)"; rc=$?
check "非法 kind 退 5" 5 "${rc}" "${out}" "只接受 fmt clippy test cross build"

out="$(run --kind cross)"; rc=$?
check "cross 缺 target 退 5" 5 "${rc}" "${out}" "cross 需要 --target"

out="$(run --kind fmt --bogus)"; rc=$?
check "未知参数退 5" 5 "${rc}" "${out}" "未知参数"

out="$(run --kind fmt --root "${tmp}/absent")"; rc=$?
check "--root 不存在退 5" 5 "${rc}" "${out}" "目录不存在"

out="$(run --help)"; rc=$?
check "帮助退 0" 0 "${rc}" "${out}" "用法:"

# 负向：缺 Cargo.lock
seed
rm -f "${FX}/system/tui/Cargo.lock"
out="$(run --kind fmt --root "${FX}")"; rc=$?
check "缺 Cargo.lock 判负" 1 "${rc}" "${out}" "缺少 system/tui/Cargo.lock"

# 负向：编译器钉版不一致
seed
out="$(FAKE_RUSTC_VER=1.89.0 run --kind fmt --root "${FX}")"; rc=$?
check "钉版不一致判负" 1 "${rc}" "${out}" "与钉版 1.90.0 不一致"

# 负向：假 cargo 让 clippy 失败
seed
out="$(FAKE_CARGO_FAIL=clippy run --kind clippy --root "${FX}")"; rc=$?
check "clippy 失败判负" 1 "${rc}" "${out}" "TUI 判据未通过: clippy"

# 正向：fmt（不带 --locked/--offline）
seed
out="$(run --kind fmt --root "${FX}")"; rc=$?
check "fmt 通过退 0" 0 "${rc}" "${out}" "TUI fmt 通过"
if grep -qxF 'cargo fmt --all --check' "${LOG}" &&
    ! grep -qF -- '--locked' "${LOG}"; then
    ok "fmt 参数正确"
else
    bad "fmt 参数不符"
    printf '%s\n' "$(cat "${LOG}")" >&2
fi

# 正向：clippy（注入 --offline --locked 与 -D warnings）
seed
out="$(run --kind clippy --root "${FX}")"; rc=$?
check "clippy 通过退 0" 0 "${rc}" "${out}" "TUI clippy 通过"
if grep -qxF 'cargo clippy --offline --locked --workspace --all-targets -- -D warnings' \
        "${LOG}" &&
    grep -qF "target=${tmp}/tmp/airy-tui-target" "${LOG}"; then
    ok "clippy 参数与出树目标目录正确"
else
    bad "clippy 参数或目标目录不符"
    printf '%s\n' "$(cat "${LOG}")" >&2
fi

# 正向：test
seed
out="$(run --kind test --root "${FX}")"; rc=$?
check "test 通过退 0" 0 "${rc}" "${out}" "TUI test 通过"
grep -qxF 'cargo test --offline --locked --workspace --all-targets' "${LOG}" &&
    ok "test 参数正确" || bad "test 参数不符"

# 正向：build
seed
out="$(run --kind build --root "${FX}")"; rc=$?
check "build 通过退 0" 0 "${rc}" "${out}" "TUI build 通过"
grep -qxF 'cargo build --offline --locked --workspace' "${LOG}" &&
    ok "build 参数正确" || bad "build 参数不符"

# 负向：cross 目标未登记
seed
out="$(run --kind cross --target mips-unknown-linux-gnu --root "${FX}")"; rc=$?
check "未登记 cross 目标判负" 1 "${rc}" "${out}" "未登记目标"

# 正向：cross 安装目标并注入链接器
seed
out="$(run --kind cross --target aarch64-unknown-linux-gnu --root "${FX}")"; rc=$?
check "cross 通过退 0" 0 "${rc}" "${out}" "TUI cross 通过"
if grep -qxF 'rustup target add --toolchain 1.90.0 aarch64-unknown-linux-gnu' \
        "${LOG}" &&
    grep -qxF 'linker=aarch64-linux-gnu-gcc' "${LOG}" &&
    grep -qxF 'cargo build --offline --locked --workspace --target aarch64-unknown-linux-gnu' \
        "${LOG}"; then
    ok "cross 工具链与链接器接线正确"
else
    bad "cross 接线不符"
    printf '%s\n' "$(cat "${LOG}")" >&2
fi

if [ "${fails}" -ne 0 ]; then
    printf 'test_tui_check: %d 项失败\n' "${fails}"
    exit 1
fi
printf 'test_tui_check: 全部通过\n'
