#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/test_ipc_reconcile.sh — ipc-reconcile 门禁分支回归
#
# 钉住的判据：
#   负向：缺 security/CMakeLists.txt 前置判 5；security 丢失 landlock
#         子目录、缺 SPDX、残留占位标记，门禁判 1 并给出对应语义关键字。
#   正向：隔离 FX 树给出完整布局、SPDX 与安全流水线接线，假 cmake/ctest
#         生成假 airy-reconcile，按门禁期望回放计数摘要与 2/3 退出码，
#         门禁返回 0。
#
# 用法: bash ci/tests/test_ipc_reconcile.sh
# 退出码: 0 全部断言通过；1 有断言失败。
# ===========================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
FX="${tmp}/fx"
fails=0

ok() { printf 'ok   %s\n' "$*"; }
bad() { printf 'FAIL %s\n' "$*"; fails=$((fails + 1)); }

mkdir -p "${tmp}/bin"
cat >"${tmp}/bin/cmake" <<'CMAKE'
#!/usr/bin/env bash
dir=""
if [ "${1:-}" = "--build" ]; then
    dir="${2:-}"
else
    while [ "$#" -gt 0 ]; do
        if [ "$1" = "-B" ]; then dir="$2"; shift; fi
        shift
    done
fi
[ -n "${dir}" ] || exit 0
mkdir -p "${dir}/ipc"
cat >"${dir}/ipc/airy-reconcile" <<'RC'
#!/usr/bin/env bash
state=""; scan=""
while [ "$#" -gt 0 ]; do
    case "$1" in
    --state) state="${2:-}"; shift ;;
    --scan) scan="${2:-}"; shift ;;
    --now) shift ;;
    *) exit 2 ;;
    esac
    shift
done
[ -n "${state}" ] && [ -n "${scan}" ] || exit 2
[ -f "${state}" ] || exit 3
[ -f "${scan}" ] || exit 3
awk '
    NF == 0 || $1 ~ /^#/ { next }
    $1 == "ring" && NF != 3 { exit 1 }
    $1 == "cap" && NF != 4 { exit 1 }
    $1 == "msg" && NF != 4 { exit 1 }
' "${state}" || exit 3
printf 'rings_new=1 rings_miss=0 rings_conf=1 caps_verify=1 caps_revoke=1 msg_sent=1 msg_drop=1 degrade=0\n'
RC
chmod +x "${dir}/ipc/airy-reconcile"
CMAKE
for tool in ctest gcc make; do
    printf '#!/usr/bin/env bash\nexit 0\n' >"${tmp}/bin/${tool}"
done
chmod +x "${tmp}/bin/"*

seed()
{
    rm -rf "${FX}"
    mkdir -p "${FX}/ci/gates" "${FX}/ci/lib" "${FX}/ci/baseline" \
        "${FX}/security/ipc/tests" \
        "${FX}/distro/specs" "${FX}/.github/workflows"
    cp "${ROOT}/ci/gates/ipc-reconcile.sh" "${FX}/ci/gates/"
    cp "${ROOT}/ci/lib/log.sh" "${FX}/ci/lib/"
    cp "${ROOT}/ci/lib/verify.sh" "${FX}/ci/lib/"

    cat >"${FX}/security/CMakeLists.txt" <<'EOF'
# SPDX-License-Identifier: GPL-2.0-only
add_subdirectory(ipc)
add_subdirectory(landlock)
EOF
    printf '# SPDX-License-Identifier: GPL-2.0-only\n' \
        >"${FX}/security/ipc/CMakeLists.txt"
    local f
    for f in rc_api.h rc_internal.h rc_diff.c rc_plan.c rc_loop.c \
        rc_main.c tests/rc_test.c; do
        printf '// SPDX-License-Identifier: GPL-2.0-only\n' \
            >"${FX}/security/ipc/${f}"
    done

    cat >"${FX}/distro/specs/airymaxos-system.spec" <<'EOF'
# spec-lint: source-bundle ../../security
Source107:        security-%{version}.tar.gz
tar -xzf %{SOURCE107}
cmake -S security -B security-build
security-build/ipc/airy-reconcile
%{_sbindir}/airy-reconcile
EOF
    cat >"${FX}/.github/workflows/security-verify.yml" <<'EOF'
      - run: ci/ci.sh ipc-reconcile
  ipc:
    steps:
      - run: bash ci/gates/ipc-reconcile.sh
EOF
    printf 'security-verify.yml 0 2 2\n' \
        >"${FX}/ci/baseline/workflow-budgets.txt"
}

run() { PATH="${tmp}/bin:${PATH}" bash "${FX}/ci/gates/ipc-reconcile.sh" "$@" 2>&1; }

check()
{
    local name="$1" want="$2" got="$3" out="$4" needle="$5"

    if [ "${got}" != "${want}" ]; then
        bad "${name}（rc=${got}，期望 ${want}）"
        printf '%s\n' "${out}" >&2
        return
    fi
    case "${out}" in
    *"${needle}"*) ok "${name}" ;;
    *) bad "${name}（输出缺「${needle}」）"; printf '%s\n' "${out}" >&2 ;;
    esac
}

seed
out="$(run)"; rc=$?
check "正向：完整夹具门禁通过" 0 "${rc}" "${out}" "ipc-reconcile 门禁通过"

seed
rm -f "${FX}/security/CMakeLists.txt"
out="$(run)"; rc=$?
check "负向：缺前置 security/CMakeLists.txt 判 5" 5 "${rc}" "${out}" \
    "缺少 security/CMakeLists.txt"

seed
printf '# SPDX-License-Identifier: GPL-2.0-only\nadd_subdirectory(ipc)\n' \
    >"${FX}/security/CMakeLists.txt"
out="$(run)"; rc=$?
check "负向：丢失 landlock 子目录判 1" 1 "${rc}" "${out}" \
    "security 丢失 landlock 子目录"

seed
printf '/* no header */\n' >"${FX}/security/ipc/rc_diff.c"
out="$(run)"; rc=$?
check "负向：缺 SPDX 判 1" 1 "${rc}" "${out}" "缺少 GPL-2.0-only SPDX"

seed
printf '// TODO\n' >>"${FX}/security/ipc/rc_loop.c"
out="$(run)"; rc=$?
check "负向：残留占位标记判 1" 1 "${rc}" "${out}" "残留占位标记"

if [ "${fails}" -ne 0 ]; then
    printf 'test_ipc_reconcile: %d 项失败\n' "${fails}"
    exit 1
fi
printf 'test_ipc_reconcile: 全部通过\n'
