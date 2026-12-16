#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/test_cognition_flow.sh — cognition-flow 门禁分支回归
#
# 钉住的判据：
#   负向：缺规划夹具、cf_api.h 复制推理模式枚举、缺 SPDX 或残留占位标记，
#         门禁均判 1 并给出对应语义关键字。
#   正向：隔离 FX 树给出完整布局、SPDX、契约同源与打包/流水线接线，假
#         cmake/ctest 生成假 airy-cogflow，按门禁期望回放 FAST/SLOW 账本、
#         守卫退出码 6/7/8、补偿重试、status 计数与 2/4/5 退出码，门禁返回 0。
#
# 用法: bash ci/tests/test_cognition_flow.sh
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
mkdir -p "${dir}"
cat >"${dir}/airy-cogflow" <<'COG'
#!/usr/bin/env bash
cmd="${1:-}"
shift || true
state=""; plan=""; replan=""; risk=""; intent=""; task=""

dumpst()
{
    printf 'flows=%s\nfast=%s\nslow=%s\nnodes=%s\nrepairs=%s\naborts=%s\nlast=%s\n' \
        "${flows}" "${fast}" "${slow}" "${nodes}" "${repairs}" \
        "${aborts}" "${last}" >"${state}/.stats"
}

case "${cmd}" in
run)
    while [ "$#" -gt 0 ]; do
        case "$1" in
        --state) state="$2"; shift ;;
        --plan) plan="$2"; shift ;;
        --replan) replan="$2"; shift ;;
        --risk) risk="$2"; shift ;;
        --intent) intent="$2"; shift ;;
        --task) task="$2"; shift ;;
        *) exit 2 ;;
        esac
        shift
    done
    [ -n "${state}" ] || exit 2
    mkdir -p "${state}" 2>/dev/null || exit 4
    [ -d "${state}" ] && [ -w "${state}" ] || exit 4
    if [ "${risk}" = high ]; then
        [ -n "${plan}" ] || exit 5
        [ -f "${plan}" ] || exit 5
    fi
    flows=0; fast=0; slow=0; nodes=0; repairs=0; aborts=0; last=none
    [ -f "${state}/.stats" ] && . "${state}/.stats"
    name="$(basename "${plan:-none}")"
    rc=0
    if [ "${risk}" = high ]; then
        case "${name}" in
        plan_denied.yaml)
            printf '{"node":"prune"}\n{"result":"deny"}\n' \
                >"${state}/events.ndjson"
            flows=$((flows + 1)); slow=$((slow + 1))
            nodes=$((nodes + 1)); last=denied
            printf 'cogflow result=permission events=2\n'
            rc=6
            ;;
        plan_deep.yaml)
            printf '{"type":"plan"}\n' >"${state}/events.ndjson"
            flows=$((flows + 1)); slow=$((slow + 1))
            nodes=$((nodes + 1)); last=depth
            printf 'cogflow result=depth events=1\n'
            rc=7
            ;;
        plan_fail.yaml)
            if [ -n "${replan}" ]; then
                printf '{"type":"compensate"}\n{"type":"replan"}\n{"attempt":2}\n{"type":"done"}\n' \
                    >"${state}/events.ndjson"
                flows=$((flows + 1)); slow=$((slow + 1))
                nodes=$((nodes + 2)); repairs=$((repairs + 1)); last=ok
                printf 'cogflow mode=slow nodes=2 result=ok events=4\n'
            else
                printf '{"type":"compensate"}\n' \
                    >"${state}/events.ndjson"
                flows=$((flows + 1)); slow=$((slow + 1))
                nodes=$((nodes + 2)); repairs=$((repairs + 1))
                aborts=$((aborts + 1)); last=aborted
                printf 'cogflow result=retry-exhausted events=1\n'
                rc=8
            fi
            ;;
        *)
            printf '{"type":"plan"}\n{"node":"transform"}\n{"type":"feedback"}\n{"type":"memory"}\n' \
                >"${state}/events.ndjson"
            flows=$((flows + 1)); slow=$((slow + 1))
            nodes=$((nodes + 3)); last=ok
            printf 'cogflow mode=slow nodes=3 result=ok events=4\n'
            ;;
        esac
    else
        printf '{"type":"done"}\n{"node":"respond"}\n' \
            >"${state}/events.ndjson"
        printf '{"layer":"l1"}\n' >"${state}/memory.ndjson"
        flows=$((flows + 1)); fast=$((fast + 1))
        nodes=$((nodes + 1)); last=ok
        printf 'cogflow mode=fast nodes=1 result=ok events=2\n'
    fi
    dumpst
    exit "${rc}"
    ;;
status)
    while [ "$#" -gt 0 ]; do
        case "$1" in
        --state) state="$2"; shift ;;
        *) exit 2 ;;
        esac
        shift
    done
    [ -n "${state}" ] || exit 2
    flows=0; fast=0; slow=0; nodes=0; repairs=0; aborts=0; last=none
    [ -f "${state}/.stats" ] && . "${state}/.stats"
    printf 'flows=%s fast=%s slow=%s nodes=%s repairs=%s aborts=%s last=%s\n' \
        "${flows}" "${fast}" "${slow}" "${nodes}" "${repairs}" \
        "${aborts}" "${last}"
    ;;
*) exit 2 ;;
esac
COG
chmod +x "${dir}/airy-cogflow"
CMAKE
for tool in ctest gcc make; do
    printf '#!/usr/bin/env bash\nexit 0\n' >"${tmp}/bin/${tool}"
done
chmod +x "${tmp}/bin/"*

seed()
{
    rm -rf "${FX}"
    mkdir -p "${FX}/ci/gates" "${FX}/ci/lib" "${FX}/ci/baseline" \
        "${FX}/cognition/flow/tests/fixtures" \
        "${FX}/cognition/thinkdual" "${FX}/cognition/Documentation" \
        "${FX}/kernel/include/uapi/linux/airymax" \
        "${FX}/distro/specs" "${FX}/.github/workflows"
    cp "${ROOT}/ci/gates/cognition-flow.sh" "${FX}/ci/gates/"
    cp "${ROOT}/ci/lib/log.sh" "${FX}/ci/lib/"
    cp "${ROOT}/ci/lib/verify.sh" "${FX}/ci/lib/"

    local f
    for f in cf_api.h cf_plan.c cf_event.c cf_loop.c cf_main.c \
        tests/cf_test.c; do
        printf '/* SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0 */\n' \
            >"${FX}/cognition/flow/${f}"
    done
    printf '# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0\n' \
        >"${FX}/cognition/flow/CMakeLists.txt"
    printf '#include "td_api.h"\n' >>"${FX}/cognition/flow/cf_api.h"
    printf '#include <linux/airymax/cognition_types.h>\n' \
        >"${FX}/cognition/thinkdual/td_api.h"
    printf 'enum airy_think_mode { AIRY_THINK_FAST, AIRY_THINK_SLOW };\n' \
        >>"${FX}/kernel/include/uapi/linux/airymax/cognition_types.h"
    for f in plan.yaml plan_fail.yaml plan_replan.yaml plan_deep.yaml \
        plan_denied.yaml; do
        printf 'name: %s\n' "${f}" \
            >"${FX}/cognition/flow/tests/fixtures/${f}"
    done
    printf '# cognition flow\n' >"${FX}/cognition/Documentation/cognition-flow.md"

    cat >"${FX}/distro/specs/airymaxos-system.spec" <<'EOF'
# spec-lint: source-bundle ../../cognition
Source109:        cognition-%{version}.tar.gz
cmake -S cognition/flow -B cognition-flow-build
cognition-flow-build/airy-cogflow
test -x %{buildroot}%{_sbindir}/airy-cogflow
%{_sbindir}/airy-cogflow
EOF
    cat >"${FX}/.github/workflows/cognition-verify.yml" <<'EOF'
      - run: ci/ci.sh cognition-flow
  cogflow:
    steps:
      - run: bash ci/gates/cognition-flow.sh
EOF
    printf 'cognition-verify.yml 0 2 2\n' \
        >"${FX}/ci/baseline/workflow-budgets.txt"
}

run() { PATH="${tmp}/bin:${PATH}" bash "${FX}/ci/gates/cognition-flow.sh" "$@" 2>&1; }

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
check "正向：完整夹具门禁通过" 0 "${rc}" "${out}" "cognition-flow 门禁通过"

seed
rm -f "${FX}/cognition/flow/tests/fixtures/plan_deep.yaml"
out="$(run)"; rc=$?
check "负向：缺规划夹具判 1" 1 "${rc}" "${out}" \
    "缺少 cognition/flow/tests/fixtures/plan_deep.yaml"

seed
printf '#define AIRY_THINK_FAST 0\n' >>"${FX}/cognition/flow/cf_api.h"
out="$(run)"; rc=$?
check "负向：复制推理模式枚举判 1" 1 "${rc}" "${out}" \
    "cf_api.h 复制了推理模式枚举"

seed
rm -f "${FX}/cognition/flow/cf_plan.c"
out="$(run)"; rc=$?
check "负向：缺源文件判 1" 1 "${rc}" "${out}" \
    "缺少 cognition/flow/cf_plan.c"

seed
printf '/* TODO */\n' >>"${FX}/cognition/flow/cf_loop.c"
out="$(run)"; rc=$?
check "负向：残留占位标记判 1" 1 "${rc}" "${out}" "残留占位标记"

if [ "${fails}" -ne 0 ]; then
    printf 'test_cognition_flow: %d 项失败\n' "${fails}"
    exit 1
fi
printf 'test_cognition_flow: 全部通过\n'
