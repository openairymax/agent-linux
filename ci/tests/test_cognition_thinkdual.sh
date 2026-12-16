#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/test_cognition_thinkdual.sh — cognition-thinkdual 门禁分支回归
#
# 钉住的判据：
#   负向：缺策略夹具、td_api.h 复制 Q16.16 常量、缺 SPDX 或流水线缺作业，
#         门禁均判 1 并给出对应语义关键字。
#   正向：隔离 FX 树给出完整布局、SPDX、契约同源与打包/流水线接线，假
#         cmake/ctest 生成假 airy-thinkdual，按门禁期望回放评分 0.315、
#         策略面、审计计数、热/冷更新与 2/3/4 退出码，门禁返回 0。
#
# 用法: bash ci/tests/test_cognition_thinkdual.sh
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
cat >"${dir}/airy-thinkdual" <<'TD'
#!/usr/bin/env bash
cmd="${1:-}"
shift || true

num()
{
    awk -v v="${1:-0}" 'BEGIN { exit !(v >= 0 && v <= 1) }' || exit 2
}

score_cmd()
{
    local intent="" sim="0" risk="low" tokens="0" sc="0.000" mode fast
    local thr="0.300" lat="0"
    while [ "$#" -gt 0 ]; do
        case "$1" in
        --intent) intent="$2"; shift ;;
        --similarity) sim="$2"; shift ;;
        --risk) risk="$2"; shift ;;
        --tokens) tokens="$2"; shift ;;
        *) exit 2 ;;
        esac
        shift
    done
    num "${sim}"
    if [ -n "${intent}" ]; then sc="0.315"; else sc="0.000"; fi
    mode="fast"; lat="0"
    if awk -v s="${sc}" 'BEGIN { exit !(s > 0.3) }'; then
        mode="slow"; lat="200"
    fi
    printf 'mode=%s score=%.3f threshold=%s latency_ms=%s reason=score\n' \
        "${mode}" "${sc}" "${thr}" "${lat}"
}

pol_cmd()
{
    local pol=""
    while [ "$#" -gt 0 ]; do
        case "$1" in
        --policy) pol="$2"; shift ;;
        *) exit 2 ;;
        esac
        shift
    done
    case "$(basename "${pol:-none}")" in
        *bad_*) exit 3 ;;
    esac
    if [ ! -f "${pol}" ]; then
        printf 'source=defaults system1=true system2=true threshold=0.300 max_latency_ms=20 cache_ttl_s=60 dag_max_depth=8 llm_timeout_ms=300 feedback=true hot_reload=true audit=true strategy=score_based\n'
        return 0
    fi
    local thr hot tf
    thr="$(awk '/^complexity_threshold:/ { print $2; exit }' "${pol}")"
    hot="$(awk '/^hot_reload:/ { print $2; exit }' "${pol}")"
    [ -n "${thr}" ] || thr="0.3"
    [ -n "${hot}" ] || hot="true"
    tf="$(awk -v v="${thr}" 'BEGIN { printf "%.3f", v }')"
    printf 'source=file system1=true system2=true threshold=%s max_latency_ms=10 cache_ttl_s=300 dag_max_depth=10 llm_timeout_ms=200 feedback=true hot_reload=%s audit=true strategy=score_based\n' \
        "${tf}" "${hot}"
}

dec_cmd()
{
    local pol="" state="" intent="" sim="0" risk="low" tokens="0"
    while [ "$#" -gt 0 ]; do
        case "$1" in
        --policy) pol="$2"; shift ;;
        --state) state="$2"; shift ;;
        --intent) intent="$2"; shift ;;
        --similarity) sim="$2"; shift ;;
        --risk) risk="$2"; shift ;;
        --tokens) tokens="$2"; shift ;;
        *) exit 2 ;;
        esac
        shift
    done
    [ -n "${state}" ] || exit 2
    num "${sim}"
    mkdir -p "${state}" 2>/dev/null || exit 4
    [ -d "${state}" ] && [ -w "${state}" ] || exit 4
    local thr hot reloaded eff scored mode lat cthr chot
    thr="$(awk '/^complexity_threshold:/ { print $2; exit }' "${pol}" 2>/dev/null)"
    hot="$(awk '/^hot_reload:/ { print $2; exit }' "${pol}" 2>/dev/null)"
    [ -n "${thr}" ] || thr="0.3"
    [ -n "${hot}" ] || hot="true"
    eff="${thr}"; reloaded="no"
    if [ -f "${state}/.policy" ]; then
        read -r cthr chot <"${state}/.policy"
        if [ "${hot}" = false ]; then
            eff="${cthr}"
        elif [ "${thr}" != "${cthr}" ]; then
            reloaded="yes"; eff="${thr}"
        fi
    fi
    printf '%s %s\n' "${eff}" "${hot}" >"${state}/.policy"
    if [ -n "${intent}" ]; then scored="0.315"; else scored="0.000"; fi
    mode="fast"; lat="0"
    if awk -v s="${scored}" -v t="${eff}" 'BEGIN { exit !(s > t) }'; then
        mode="slow"; lat="200"
    fi
    local d=0 f=0 sl=0 last=none
    [ -f "${state}/.stats" ] && . "${state}/.stats"
    d=$((d + 1))
    if [ "${mode}" = slow ]; then sl=$((sl + 1)); else f=$((f + 1)); fi
    last="${mode}"
    printf 'd=%s\nf=%s\nsl=%s\nlast=%s\n' "${d}" "${f}" "${sl}" "${last}" \
        >"${state}/.stats"
    printf '{"intent_len":%d,"mode":"%s","reloaded":"%s"}\n' \
        "${#intent}" "${mode}" "${reloaded}" >>"${state}/journal.ndjson"
    printf 'mode=%s score=%.3f threshold=%.3f latency_ms=%s\n' \
        "${mode}" "${scored}" "${eff}" "${lat}"
    printf 'reloaded=%s journal=%s/journal.ndjson\n' \
        "${reloaded}" "${state}"
}

sta_cmd()
{
    local state=""
    while [ "$#" -gt 0 ]; do
        case "$1" in
        --state) state="$2"; shift ;;
        *) exit 2 ;;
        esac
        shift
    done
    [ -n "${state}" ] || exit 2
    local d=0 f=0 sl=0 last=none
    [ -f "${state}/.stats" ] && . "${state}/.stats"
    printf 'decisions=%s fast=%s slow=%s last=%s\n' "${d}" "${f}" "${sl}" "${last}"
}

case "${cmd}" in
score) score_cmd "$@" ;;
policy) pol_cmd "$@" ;;
decide) dec_cmd "$@" ;;
status) sta_cmd "$@" ;;
*) exit 2 ;;
esac
TD
chmod +x "${dir}/airy-thinkdual"
CMAKE
for tool in ctest gcc make; do
    printf '#!/usr/bin/env bash\nexit 0\n' >"${tmp}/bin/${tool}"
done
chmod +x "${tmp}/bin/"*

seed()
{
    rm -rf "${FX}"
    mkdir -p "${FX}/ci/gates" "${FX}/ci/lib" "${FX}/ci/baseline" \
        "${FX}/cognition/thinkdual/tests/fixtures" \
        "${FX}/cognition/Documentation" \
        "${FX}/kernel/include/uapi/linux/airymax" \
        "${FX}/distro/specs" "${FX}/.github/workflows"
    cp "${ROOT}/ci/gates/cognition-thinkdual.sh" "${FX}/ci/gates/"
    cp "${ROOT}/ci/lib/log.sh" "${FX}/ci/lib/"
    cp "${ROOT}/ci/lib/verify.sh" "${FX}/ci/lib/"

    local f
    for f in td_api.h td_score.c td_policy.c td_state.c td_main.c \
        tests/td_test.c; do
        printf '/* SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0 */\n' \
            >"${FX}/cognition/thinkdual/${f}"
    done
    printf '# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0\n' \
        >"${FX}/cognition/thinkdual/CMakeLists.txt"
    cat >>"${FX}/cognition/thinkdual/td_api.h" <<'EOF'
#include <linux/airymax/cognition_types.h>
enum airy_think_mode { AIRY_THINK_FAST = 0, AIRY_THINK_SLOW = 1 };
EOF
    cat >"${FX}/kernel/include/uapi/linux/airymax/cognition_types.h" <<'EOF'
#define AIRY_THINK_FAST 0
#define AIRY_THINK_SLOW 1
#define AIRY_Q16_ONE (1 << 16)
#define AIRY_Q16_HALF (1 << 15)
EOF
    cat >"${FX}/cognition/thinkdual/tests/fixtures/policy.yaml" <<'EOF'
complexity_threshold: 0.3
hot_reload: true
EOF
    printf 'complexity_threshold: 0.3\nunknown_key: 1\n' \
        >"${FX}/cognition/thinkdual/tests/fixtures/policy_bad_key.yaml"
    printf 'complexity_threshold: 9.9\n' \
        >"${FX}/cognition/thinkdual/tests/fixtures/policy_bad_range.yaml"
    printf '# thinkdual\n' >"${FX}/cognition/Documentation/thinkdual.md"

    cat >"${FX}/distro/specs/airymaxos-system.spec" <<'EOF'
# spec-lint: source-bundle ../../cognition
Source109:        cognition-%{version}.tar.gz
tar -xzf %{SOURCE109}
cmake -S cognition/thinkdual -B cognition-build
cognition-build/airy-thinkdual
test -x %{buildroot}%{_sbindir}/airy-thinkdual
%{_sbindir}/airy-thinkdual
EOF
    cat >"${FX}/.github/workflows/cognition-verify.yml" <<'EOF'
      - run: ci/ci.sh cognition-thinkdual
  thinkdual:
    steps:
      - run: bash ci/gates/cognition-thinkdual.sh
EOF
    printf 'cognition-verify.yml 0 2 2\n' \
        >"${FX}/ci/baseline/workflow-budgets.txt"
}

run() {
    PATH="${tmp}/bin:${PATH}" \
        bash "${FX}/ci/gates/cognition-thinkdual.sh" "$@" 2>&1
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
check "正向：完整夹具门禁通过" 0 "${rc}" "${out}" "cognition-thinkdual 门禁通过"

seed
rm -f "${FX}/cognition/thinkdual/tests/fixtures/policy.yaml"
out="$(run)"; rc=$?
check "负向：缺策略夹具判 1" 1 "${rc}" "${out}" \
    "缺少 cognition/thinkdual/tests/fixtures/policy.yaml"

seed
printf '#define AIRY_Q16_ONE (1 << 16)\n' \
    >>"${FX}/cognition/thinkdual/td_api.h"
out="$(run)"; rc=$?
check "负向：复制 Q16.16 常量判 1" 1 "${rc}" "${out}" \
    "td_api.h 复制了 Q16.16 常量"

seed
printf '/* no header */\n' >"${FX}/cognition/thinkdual/td_score.c"
out="$(run)"; rc=$?
check "负向：缺 SPDX 判 1" 1 "${rc}" "${out}" "缺少 SPDX"

seed
printf '  other:\n' >"${FX}/.github/workflows/cognition-verify.yml"
out="$(run)"; rc=$?
check "负向：流水线缺 thinkdual 作业判 1" 1 "${rc}" "${out}" \
    "workflow 未新增 thinkdual 作业"

if [ "${fails}" -ne 0 ]; then
    printf 'test_cognition_thinkdual: %d 项失败\n' "${fails}"
    exit 1
fi
printf 'test_cognition_thinkdual: 全部通过\n'
