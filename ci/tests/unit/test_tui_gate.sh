#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/unit/test_tui_gate.sh — TUI 门禁公共封装的参数注入回归
#
# 离线与锁文件由 cargo_run 统一注入：漏写不会报错，只在断网或锁漂移时
# 暴露，所以注入点必须有秒级回归。这里在临时根放一个记录参数的假 cargo，
# 断言普通子命令收到两条 flag、fmt 收到原样参数、目标目录落在 TMPDIR。
#
# 判据的对象是 ci/lib 的共享封装而不是某条门禁，故落在 unit/。
#
# 用法: bash ci/tests/unit/test_tui_gate.sh
# 退出码: 0 全部通过；1 有断言失败。
# ===========================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd -P)"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
fails=0

FX="${tmp}/fx"
TUIDIR="${FX}/system/tui"
BIN="${tmp}/bin"
LOG="${tmp}/cargo.log"
mkdir -p "${TUIDIR}" "${BIN}"
cp "${ROOT}/ci/lib/tui_gate.sh" "${FX}/tui_gate.sh"

cat > "${BIN}/cargo" <<'SH'
#!/usr/bin/env bash
printf 'argv=%s\n' "$*" >> "${CARGO_LOG}"
printf 'target=%s\n' "${CARGO_TARGET_DIR:-}" >> "${CARGO_LOG}"
SH
chmod +x "${BIN}/cargo"

ok() { printf 'ok   %s\n' "$*"; }
bad() { printf 'FAIL %s\n' "$*"; fails=$((fails + 1)); }

expect()
{
    local name="$1" want="$2" got="$3"

    if [ "${got}" != "${want}" ]; then
        bad "${name}（得「${got}」，期望「${want}」）"
        return 0
    fi
    ok "${name}"
}

# shellcheck source=../lib/tui_gate.sh
. "${FX}/tui_gate.sh"

export PATH="${BIN}:${PATH}"
export CARGO_LOG="${LOG}"
export TMPDIR="${tmp}/tmpdir"
mkdir -p "${TMPDIR}"

: > "${LOG}"
cargo_run test -p boot-tui --test e2e -- --test-threads=1
arg="$(sed -n 's/^argv=//p' "${LOG}")"
expect "普通子命令注入离线与锁" \
    "test --offline --locked -p boot-tui --test e2e -- --test-threads=1" \
    "${arg}"

tgt="$(sed -n 's/^target=//p' "${LOG}")"
expect "目标目录落在 TMPDIR" "${TMPDIR}/airy-tui-target" "${tgt}"

: > "${LOG}"
cargo_run fmt --all --check
arg="$(sed -n 's/^argv=//p' "${LOG}")"
expect "fmt 保持原样参数" "fmt --all --check" "${arg}"

: > "${LOG}"
cargo_run bench -p boot-tui --bench frame
arg="$(sed -n 's/^argv=//p' "${LOG}")"
expect "bench 注入离线与锁" \
    "bench --offline --locked -p boot-tui --bench frame" "${arg}"

if [ "${fails}" -ne 0 ]; then
    printf '== test_tui_gate.sh 失败 %d 项 ==\n' "${fails}" >&2
    exit 1
fi
printf '== test_tui_gate.sh passed ==\n'
