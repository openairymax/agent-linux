#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/test_path_contract.sh — 契约消费面静态判据的回归
#
# 判据本体是「消费面源码里有没有 /sys 或 /proc 字面量」，用夹具即可全量
# 覆盖：无命中的树应当绿，出现字面量的树必须红，注释里写路径不算命中，
# 根目录选错按环境错误退出。最后对着真树跑一次门禁，确认接线没有断。
#
# 用法: bash ci/tests/test_path_contract.sh
# 退出码: 0 全部通过；1 有断言失败。
# ===========================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
fails=0

ok() { printf 'ok   %s\n' "$*"; }
bad() { printf 'FAIL %s\n' "$*"; fails=$((fails + 1)); }

expect()
{
    local name="$1" want="$2" got="$3" out="$4"

    if [ "${got}" != "${want}" ]; then
        bad "${name}（rc=${got}，期望 ${want}）"
        printf '%s\n' "${out}" >&2
        return 0
    fi
    ok "${name}"
}

has()
{
    local name="$1" needle="$2" out="$3"

    case "${out}" in
        *"${needle}"*) ok "${name}" ;;
        *) bad "${name}（缺 ${needle}）"; printf '%s\n' "${out}" >&2 ;;
    esac
}

FX="${tmp}/fx"
DIR="${FX}/system/tui/crates/airy-adapters/src"
mkdir -p "${DIR}"

cat > "${DIR}/clean.rs" <<'EOF'
// 这里说明为什么不能直读 /sys 与 /proc：状态面只认四个 --json 契约。
pub const CONTRACT: &str = "/run/airymax/contracts/status.json";
EOF

out="$(python3 "${ROOT}/ci/checks/path_contract.py" --root "${FX}" 2>&1)"
expect "无命中的树退出 0" 0 "$?" "${out}"
has "通过时给出文件计数" "verdict=pass" "${out}"

cat > "${DIR}/proc.rs" <<'EOF'
pub fn mem() -> String {
    std::fs::read_to_string("/proc/meminfo").unwrap_or_default()
}
EOF

out="$(python3 "${ROOT}/ci/checks/path_contract.py" --root "${FX}" 2>&1)"
expect "/proc 字面量判负" 1 "$?" "${out}"
has "命中时打印读点" "violation" "${out}"

rm -f "${DIR}/proc.rs"
cat > "${DIR}/sys.rs" <<'EOF'
pub const POLICY: &str = "/sys/kernel/security/airy/policy";
EOF

out="$(python3 "${ROOT}/ci/checks/path_contract.py" --root "${FX}" 2>&1)"
expect "/sys 字面量判负" 1 "$?" "${out}"
has "命中时给出总数" "verdict=fail hits=1" "${out}"

out="$(python3 "${ROOT}/ci/checks/path_contract.py" --root "${tmp}/absent" 2>&1)"
expect "缺失 system/tui 退出 5" 5 "$?" "${out}"

out="$(cd "${ROOT}" && bash ci/gates/path-contract.sh 2>&1)"
expect "真树门禁退出 0" 0 "$?" "${out}"
has "真树结论" "契约消费面未直读" "${out}"

if [ "${fails}" -ne 0 ]; then
    printf 'FAIL 共 %d 项\n' "${fails}"
    exit 1
fi
printf 'PASS test_path_contract\n'
