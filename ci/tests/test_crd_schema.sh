#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/test_crd_schema.sh — crd-schema 门禁分支回归
#
# 钉住的判据：
#   负向：cloudnative 未接入 crd 子目录、CRD 清单缺 storage、文档残留旧
#         API 组、源码缺 SPDX，门禁均判 1 并给出对应语义关键字。
#   正向：隔离 FX 树给出完整布局、SPDX、四类 CRD 清单与接线，假
#         cmake/ctest 生成假 airy-crdctl，按门禁期望回放 validate/plan/
#         state 摘要与 2/3 退出码，门禁返回 0。
#
# 用法: bash ci/tests/test_crd_schema.sh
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
mkdir -p "${dir}/crd"
cat >"${dir}/crd/airy-crdctl" <<'CRD'
#!/usr/bin/env bash
cmd="${1:-}"
shift || true
case "${cmd}" in
validate)
    f="${1:-}"
    [ -n "${f}" ] || exit 2
    grep -q 'cognition-agent-01' "${f}" 2>/dev/null || exit 3
    printf 'ok kind=Agent name=cognition-agent-01 ns=production\n'
    ;;
plan)
    f="${1:-}"
    [ -n "${f}" ] || exit 2
    grep -q 'cognition-agent-01' "${f}" 2>/dev/null || exit 3
    printf 'plan summary actions=5\n'
    printf 'plan admit cpu_milli=500\n'
    printf 'plan register image=ghcr.io/airymax/cognition:1.0\n'
    ;;
state)
    a="${1:-}"; b="${2:-}"
    if [ "${a}" = Ready ] && [ "${b}" = run ]; then
        printf 'state Running\n'
    else
        exit 3
    fi
    ;;
*) exit 2 ;;
esac
CRD
chmod +x "${dir}/crd/airy-crdctl"
CMAKE
for tool in ctest gcc make; do
    printf '#!/usr/bin/env bash\nexit 0\n' >"${tmp}/bin/${tool}"
done
chmod +x "${tmp}/bin/"*

seed()
{
    rm -rf "${FX}"
    mkdir -p "${FX}/ci/gates" "${FX}/ci/lib" "${FX}/ci/baseline" \
        "${FX}/cloudnative/lib" "${FX}/cloudnative/crd/tests/fixtures" \
        "${FX}/cloudnative/crd/manifests" \
        "${FX}/cloudnative/crd/examples" \
        "${FX}/cloudnative/Documentation" \
        "${FX}/distro/specs" "${FX}/.github/workflows"
    cp "${ROOT}/ci/gates/crd-schema.sh" "${FX}/ci/gates/"
    cp "${ROOT}/ci/lib/log.sh" "${FX}/ci/lib/"
    cp "${ROOT}/ci/lib/verify.sh" "${FX}/ci/lib/"

    cat >"${FX}/cloudnative/CMakeLists.txt" <<'EOF'
# SPDX-License-Identifier: GPL-2.0-only
add_subdirectory(lib)
add_subdirectory(crd)
option(BUILD_TESTING "enable tests" ON)
EOF
    printf '# SPDX-License-Identifier: GPL-2.0-only\n' \
        >"${FX}/cloudnative/lib/CMakeLists.txt"
    printf '# SPDX-License-Identifier: GPL-2.0-only\n' \
        >"${FX}/cloudnative/crd/CMakeLists.txt"
    local f
    for f in lib/cn_json.h lib/cn_json.c crd/crd_api.h crd/crd_schema.c \
        crd/crd_units.c crd/crd_plan.c crd/crd_state.c crd/crd_main.c \
        crd/tests/crd_test.c; do
        printf '/* SPDX-License-Identifier: GPL-2.0-only */\n' \
            >"${FX}/cloudnative/${f}"
    done
    printf '{"kind":"Agent","name":"cognition-agent-01"}\n' \
        >"${FX}/cloudnative/crd/tests/fixtures/agent.json"
    for m in crd-agent crd-agentworkflow crd-agentbudget \
        crd-memoryrovolclaim; do
        cat >"${FX}/cloudnative/crd/manifests/${m}.yaml" <<'EOF'
# SPDX-License-Identifier: GPL-2.0-only
apiVersion: apiextensions.k8s.io/v1
kind: CustomResourceDefinition
metadata:
  name: sample.agent.airymaxos.dev
spec:
  group: agent.airymaxos.dev
  versions:
    - name: v1
      storage: true
EOF
    done
    printf '# SPDX-License-Identifier: GPL-2.0-only\n' \
        >"${FX}/cloudnative/crd/examples/agent-cognition.yaml"
    printf '# crd schema\n' >"${FX}/cloudnative/Documentation/crd.md"

    cat >"${FX}/distro/specs/airymaxos-system.spec" <<'EOF'
# spec-lint: source-bundle ../../cloudnative
Source108:        cloudnative-%{version}.tar.gz
tar -xzf %{SOURCE108}
cmake -S cloudnative -B cloudnative-build
cloudnative-build/crd/airy-crdctl
%{_sbindir}/airy-crdctl
%{_datadir}/airymax/crd
EOF
    cat >"${FX}/.github/workflows/cloudnative-verify.yml" <<'EOF'
      - run: ci/ci.sh crd-schema
  crd:
    steps:
      - run: bash ci/gates/crd-schema.sh
EOF
    printf 'cloudnative-verify.yml 0 4 4\n' \
        >"${FX}/ci/baseline/workflow-budgets.txt"
}

run() { PATH="${tmp}/bin:${PATH}" bash "${FX}/ci/gates/crd-schema.sh" "$@" 2>&1; }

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
check "正向：完整夹具门禁通过" 0 "${rc}" "${out}" "crd-schema 门禁通过"

seed
printf '# SPDX-License-Identifier: GPL-2.0-only\nadd_subdirectory(lib)\noption(BUILD_TESTING "t" ON)\n' \
    >"${FX}/cloudnative/CMakeLists.txt"
out="$(run)"; rc=$?
check "负向：未接入 crd 子目录判 1" 1 "${rc}" "${out}" \
    "cloudnative 未接入 crd 子目录"

seed
sed -i '/storage: true/d' \
    "${FX}/cloudnative/crd/manifests/crd-agent.yaml"
out="$(run)"; rc=$?
check "负向：CRD 清单缺 storage 判 1" 1 "${rc}" "${out}" \
    "未声明 storage 版本"

seed
printf 'legacy airy.os/v1 group\n' \
    >>"${FX}/cloudnative/Documentation/crd.md"
out="$(run)"; rc=$?
check "负向：文档残留旧 API 组判 1" 1 "${rc}" "${out}" \
    "文档残留旧 API 组"

seed
printf '/* no header */\n' >"${FX}/cloudnative/lib/cn_json.c"
out="$(run)"; rc=$?
check "负向：缺 SPDX 判 1" 1 "${rc}" "${out}" "缺少 GPL-2.0-only SPDX"

if [ "${fails}" -ne 0 ]; then
    printf 'test_crd_schema: %d 项失败\n' "${fails}"
    exit 1
fi
printf 'test_crd_schema: 全部通过\n'
