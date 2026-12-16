#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/test_landlock_sandbox.sh — landlock-sandbox 门禁分支回归
#
# 钉住的判据：
#   负向：出厂策略缺 SPDX、安全 CMakeLists 缺 SPDX、缺源文件、流水线缺
#         landlock 作业，门禁均判 1 并给出对应语义关键字。
#   正向：隔离 FX 树给出完整布局、SPDX、策略与安全流水线接线，假
#         cmake/ctest 生成假 airy-landlock/ll_test，回放 abi=0 下的运行期
#         SKIP、rules=5 摘要与坏策略退 3，门禁返回 0。
#
# 用法: bash ci/tests/test_landlock_sandbox.sh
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
mkdir -p "${dir}/landlock"
cat >"${dir}/landlock/airy-landlock" <<'LL'
#!/usr/bin/env bash
cmd="${1:-}"
shift || true
case "${cmd}" in
status)
    printf 'abi=0\n'
    ;;
check)
    f="${1:-}"
    [ -n "${f}" ] || exit 2
    if grep -q 'relative/path' "${f}" 2>/dev/null; then
        printf 'bad rule: relative path\n'
        exit 3
    fi
    printf 'rules=5 handled=0x1\n'
    ;;
*) exit 2 ;;
esac
LL
cat >"${dir}/landlock/ll_test" <<'TAP'
#!/usr/bin/env bash
printf 'ok 1 - landlock runtime # SKIP landlock unavailable\n'
TAP
chmod +x "${dir}/landlock/airy-landlock" "${dir}/landlock/ll_test"
CMAKE
for tool in ctest gcc make; do
    printf '#!/usr/bin/env bash\nexit 0\n' >"${tmp}/bin/${tool}"
done
chmod +x "${tmp}/bin/"*

seed()
{
    rm -rf "${FX}"
    mkdir -p "${FX}/ci/gates" "${FX}/ci/lib" "${FX}/ci/baseline" \
        "${FX}/security/landlock/tests" \
        "${FX}/security/landlock/policies" \
        "${FX}/distro/specs" "${FX}/.github/workflows"
    cp "${ROOT}/ci/gates/landlock-sandbox.sh" "${FX}/ci/gates/"
    cp "${ROOT}/ci/lib/log.sh" "${FX}/ci/lib/"
    cp "${ROOT}/ci/lib/verify.sh" "${FX}/ci/lib/"

    cat >"${FX}/security/CMakeLists.txt" <<'EOF'
# SPDX-License-Identifier: GPL-2.0-only
add_subdirectory(landlock)
EOF
    printf '# SPDX-License-Identifier: GPL-2.0-only\n' \
        >"${FX}/security/landlock/CMakeLists.txt"
    local f
    for f in ll_api.h ll_sys.c ll_policy.c ll_main.c tests/ll_test.c; do
        printf '// SPDX-License-Identifier: GPL-2.0-only\n' \
            >"${FX}/security/landlock/${f}"
    done
    cat >"${FX}/security/landlock/policies/agent.conf" <<'EOF'
# SPDX-License-Identifier: GPL-2.0-only
ro /usr
rw /var/lib/agentrt
ro /etc/agentrt
EOF

    cat >"${FX}/distro/specs/airymaxos-system.spec" <<'EOF'
# spec-lint: source-bundle ../../security
Source107:        security-%{version}.tar.gz
tar -xzf %{SOURCE107}
cmake -S security -B security-build
security-build/landlock/airy-landlock
%{_bindir}/airy-landlock
%{_datadir}/airymax/landlock/agent.conf
%dir %{_datadir}/airymax/landlock
EOF
    cat >"${FX}/.github/workflows/security-verify.yml" <<'EOF'
      - run: ci/ci.sh landlock-sandbox
  landlock:
    steps:
      - run: bash ci/gates/landlock-sandbox.sh
EOF
    printf 'security-verify.yml 0 2 2\n' \
        >"${FX}/ci/baseline/workflow-budgets.txt"
}

run() {
    PATH="${tmp}/bin:${PATH}" \
        bash "${FX}/ci/gates/landlock-sandbox.sh" "$@" 2>&1
}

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
check "正向：完整夹具门禁通过" 0 "${rc}" "${out}" "landlock-sandbox 门禁通过"

seed
printf 'ro /usr\n' >"${FX}/security/landlock/policies/agent.conf"
out="$(run)"; rc=$?
check "负向：出厂策略缺 SPDX 判 1" 1 "${rc}" "${out}" \
    "出厂策略缺少 SPDX"

seed
printf 'add_subdirectory(landlock)\n' \
    >"${FX}/security/CMakeLists.txt"
out="$(run)"; rc=$?
check "负向：安全 CMakeLists 缺 SPDX 判 1" 1 "${rc}" "${out}" \
    "缺少 GPL-2.0-only SPDX"

seed
rm -f "${FX}/security/landlock/ll_sys.c"
out="$(run)"; rc=$?
check "负向：缺源文件判 1" 1 "${rc}" "${out}" \
    "缺少 security/landlock/ll_sys.c"

seed
printf '  other:\n' >"${FX}/.github/workflows/security-verify.yml"
out="$(run)"; rc=$?
check "负向：流水线缺 landlock 作业判 1" 1 "${rc}" "${out}" \
    "workflow 未新增 landlock 作业"

if [ "${fails}" -ne 0 ]; then
    printf 'test_landlock_sandbox: %d 项失败\n' "${fails}"
    exit 1
fi
printf 'test_landlock_sandbox: 全部通过\n'
