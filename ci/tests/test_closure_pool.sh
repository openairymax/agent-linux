#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/test_closure_pool.sh — ci/gates/closure-pool.sh 的分支回归
#
# 钉住的判据：
#   负向：--out 缺失退 5；非 root 退 4；kickstart 不存在退 1；构建驱动
#         的非零退出码原样透传。
#   正向：隔离 FX 树内的假 build-desktop.sh 捕获转发参数，断言
#         --closure-only、架构、--ks、缺省与追加的 --closure-skip 均到位，
#         且 CLOSURE_LOCK_WRITE 强制为 0。
#
# 用法: bash ci/tests/test_closure_pool.sh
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

mkdir -p "${FX}/ci/gates" "${FX}/ci/lib" "${FX}/distro/scripts" \
    "${FX}/distro/kickstart" "${tmp}/bin" "${tmp}/out"
cp "${ROOT}/ci/gates/closure-pool.sh" "${FX}/ci/gates/"
cp "${ROOT}/ci/lib/log.sh" "${FX}/ci/lib/"
printf 'ks\n' >"${FX}/distro/kickstart/airymaxos-workstation.ks"

cat >"${FX}/distro/scripts/build-desktop.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" >"${FAKE_DRIVER_LOG}"
printf 'LOCK=%s\n' "${CLOSURE_LOCK_WRITE:-}" >>"${FAKE_DRIVER_LOG}"
exit "${FAKE_DRIVER_RC:-0}"
EOF
chmod 755 "${FX}/distro/scripts/build-desktop.sh"

# 假 id：让 root 判定可控，避免依赖当前运行用户。
cat >"${tmp}/bin/id" <<EOF
#!/bin/sh
if [ "\$1" = "-u" ]; then
    echo "\${FAKE_UID:-0}"
    exit 0
fi
exec $(command -v id) "\$@"
EOF
chmod 755 "${tmp}/bin/id"
for c in dnf createrepo_c; do
    printf '#!/bin/sh\nexit 0\n' >"${tmp}/bin/${c}"
    chmod 755 "${tmp}/bin/${c}"
done

run()
{
    PATH="${tmp}/bin:${PATH}" FAKE_DRIVER_LOG="${tmp}/driver.log" \
        FAKE_UID="${1:-0}" FAKE_DRIVER_RC="${2:-0}" \
        bash "${FX}/ci/gates/closure-pool.sh" "${@:3}" 2>&1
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

out="$(run 0 0)"; rc=$?
check "缺 --out 退 5" 5 "${rc}" "${out}" "--out 必填"

out="$(run 1000 0 --out "${tmp}/out")"; rc=$?
check "非 root 退 4" 4 "${rc}" "${out}" "收割需 root"

out="$(run 0 0 --out "${tmp}/out" --ks "${tmp}/nope.ks")"; rc=$?
check "kickstart 缺失退 1" 1 "${rc}" "${out}" "kickstart 不存在"

out="$(run 0 7 --out "${tmp}/out")"; rc=$?
check "驱动退出码透传" 7 "${rc}" "${out}" "宿主收割闭包池"

out="$(run 0 0 --out "${tmp}/out" --arch arm64 --skip extra)"; rc=$?
check "宿主收割退 0" 0 "${rc}" "${out}" "宿主收割闭包池"
grep -qx -- '--closure-only' "${tmp}/driver.log" &&
    grep -qx -- '--arch' "${tmp}/driver.log" &&
    grep -qx -- 'arm64' "${tmp}/driver.log" &&
    grep -qx -- "${FX}/distro/kickstart/airymaxos-workstation.ks" "${tmp}/driver.log" &&
    grep -qxF -- 'airymax*' "${tmp}/driver.log" &&
    grep -qx -- 'extra' "${tmp}/driver.log" &&
    grep -qx -- 'LOCK=0' "${tmp}/driver.log" &&
    ok "转发参数与锁写禁写已钉住" ||
    { bad "转发参数不符"; cat "${tmp}/driver.log" >&2; }

if [ "${fails}" -eq 0 ]; then
    printf '== %s passed ==\n' "$(basename "$0")"
fi
exit $((fails > 0 ? 1 : 0))
