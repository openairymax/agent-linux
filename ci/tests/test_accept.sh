#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/test_accept.sh — ci/gates/accept.sh 的分支回归
#
# 钉住的判据：
#   负向：--iso/--out 缺失退 5；ISO 不存在、缺装机入口、装机失败均退 1；
#         装机入口透传 77 时退 1 且归因到宿主缺 QEMU。
#   正向：隔离 FX 树内用假 install-test.sh 驱动，产品剖面传
#         AIRYMAX-DESKTOP-READY/AIRYMAX-NET-READY，--acceptance 传
#         AIRYMAX-SMOKE-PASS，--boot-keys 传会话选择与 TUI 就绪标记。
#
# 用法: bash ci/tests/test_accept.sh
# 退出码: 0 全部通过；1 有断言失败。
# ===========================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
FX="${tmp}/fx"
fails=0

ok() { printf 'ok   %s\n' "$*"; }
bad() { printf 'FAIL %s\n' "$*"; fails=$((fails + 1)); }

mkdir -p "${FX}/ci/gates" "${FX}/ci/lib" "${FX}/distro/scripts"
cp "${ROOT}/ci/gates/accept.sh" "${FX}/ci/gates/"
for f in log.sh profile.sh progress.sh; do
    cp "${ROOT}/ci/lib/${f}" "${FX}/ci/lib/"
done
printf 'iso' >"${tmp}/fake.iso"
mkdir -p "${tmp}/out"

cat >"${FX}/distro/scripts/install-test.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" >"${FAKE_ARGS}"
exit "${FAKE_RC:-0}"
EOF
chmod 755 "${FX}/distro/scripts/install-test.sh"

# 心跳线程按 60s sleep 等待；假 sleep 缩短收尾等待，不改变门禁判据。
mkdir -p "${tmp}/bin"
printf '#!/bin/sh\nexec %s 0.05\n' "$(command -v sleep)" >"${tmp}/bin/sleep"
chmod 755 "${tmp}/bin/sleep"

run()
{
    PATH="${tmp}/bin:${PATH}" \
        FAKE_ARGS="${tmp}/args" FAKE_RC="${1:-0}" \
        bash "${FX}/ci/gates/accept.sh" "${@:2}" 2>&1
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

out="$(run 0 --iso "${tmp}/fake.iso")"; rc=$?
check "缺 --out 退 5" 5 "${rc}" "${out}" "--iso/--out 均为必填"

out="$(run 0 --iso "${tmp}/nope.iso" --out "${tmp}/out")"; rc=$?
check "ISO 不存在退 1" 1 "${rc}" "${out}" "ISO 不存在"

out="$(run 2 --iso "${tmp}/fake.iso" --out "${tmp}/out")"; rc=$?
check "装机失败退 1" 1 "${rc}" "${out}" "装机/冷启动失败"

out="$(run 77 --iso "${tmp}/fake.iso" --out "${tmp}/out")"; rc=$?
check "缺 QEMU 透传归因" 1 "${rc}" "${out}" "宿主缺 QEMU 工具链"

out="$(run 0 --iso "${tmp}/fake.iso" --out "${tmp}/out")"; rc=$?
check "产品剖面退 0" 0 "${rc}" "${out}" "验收通过"
grep -qx 'AIRYMAX-DESKTOP-READY' "${tmp}/args" &&
    grep -qx 'AIRYMAX-NET-READY' "${tmp}/args" &&
    ok "产品标记已透传" || bad "产品标记未透传"

out="$(run 0 --iso "${tmp}/fake.iso" --out "${tmp}/out" --acceptance)"; rc=$?
check "验收剖面退 0" 0 "${rc}" "${out}" "marker=AIRYMAX-SMOKE-PASS"
grep -qx 'AIRYMAX-SMOKE-PASS' "${tmp}/args" &&
    ok "验收标记已透传" || bad "验收标记未透传"

out="$(run 0 --iso "${tmp}/fake.iso" --out "${tmp}/out" --boot-keys Enter)"; rc=$?
check "--boot-keys 退 0" 0 "${rc}" "${out}" "验收通过"
grep -qx 'AIRYMAX-SESSION choice=tui' "${tmp}/args" &&
    grep -qx 'AIRYMAX-SESSION-STATE mode=tui' "${tmp}/args" &&
    ok "会话标记已透传" || bad "会话标记未透传"

if [ "${fails}" -eq 0 ]; then
    printf '== %s passed ==\n' "$(basename "$0")"
fi
exit $((fails > 0 ? 1 : 0))
