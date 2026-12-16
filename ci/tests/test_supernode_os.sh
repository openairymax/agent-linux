#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/test_supernode_os.sh — supernode-os 门禁回归夹具
#
# 钉住的判据：
#   负向：缺文档/源码 SPDX、出树构建失败、ctest 未绿、discover 输出偏离、
#         迁移操作码漂移、spec 未接线、源码树占位标记均判 1。
#   正向：伪造 cmake/ctest/gcc/make 产出 airy-supernode，隔离 FX 树满足布局、
#         拓扑、亲和度、令牌池、迁移准入、快照恢复、设计基线与卫生断言，
#         门禁退 0 并输出通过语。
#
# 用法: bash ci/tests/test_supernode_os.sh
# 退出码: 0 全部断言通过；1 有断言失败。
# ===========================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
FX="${tmp}/fx"
BIN="${tmp}/bin"
fails=0

ok() { printf 'ok   %s\n' "$*"; }
bad() { printf 'FAIL %s\n' "$*"; fails=$((fails + 1)); }

seed()
{
    local cn sn fix d
    rm -rf "${FX}" "${BIN}"
    cn="${FX}/cloudnative"
    sn="${cn}/supernode"
    fix="${sn}/tests/fixtures"
    mkdir -p "${FX}/ci/gates" "${FX}/ci/lib" "${FX}/ci/baseline" \
        "${sn}/tests" "${fix}/sys/devices/system/node/node0" \
        "${fix}/sys/devices/system/node/node1" \
        "${fix}/sys/devices/system/cpu/cpu0/topology" \
        "${fix}/sys/devices/system/cpu/cpu5/topology" \
        "${fix}/sys/bus/cxl/devices/mem0" "${cn}/Documentation" \
        "${FX}/kernel/include/uapi/linux/airymax" \
        "${FX}/distro/specs" "${FX}/.github/workflows" "${BIN}"
    cp "${ROOT}/ci/gates/supernode-os.sh" "${FX}/ci/gates/"
    cp "${ROOT}/ci/lib/log.sh" "${ROOT}/ci/lib/verify.sh" "${FX}/ci/lib/"

    printf 'add_subdirectory(supernode)\n' >"${cn}/CMakeLists.txt"
    printf '# SPDX-License-Identifier: GPL-2.0-only\n' >"${sn}/CMakeLists.txt"
    cat >"${sn}/sn_api.h" <<'EOF'
/* SPDX-License-Identifier: GPL-2.0-only */
#define SN_MAX_DIES 16
#define SN_EXIT_POOL 4
#define SN_EXIT_DENY 6
#define SN_EXIT_KERN 7
int sn_api(void);
EOF
    for d in sn_topology.c sn_pool.c sn_snap.c sn_main.c tests/sn_test.c; do
        printf '/* SPDX-License-Identifier: GPL-2.0-only */\nint x;\n' \
            >"${sn}/${d}"
    done
    cat >"${sn}/sn_migrate.c" <<'EOF'
/* SPDX-License-Identifier: GPL-2.0-only */
#define SN_SYS_ROVOL_CTL 549
#define SN_ROVOL_MIGRATE 0x03
int sn_migrate(void) { return 0; }
EOF
    printf 'trace\n' >"${fix}/trace.txt"
    printf 'Node 0 MemTotal: 65536 kB\n' \
        >"${fix}/sys/devices/system/node/node0/meminfo"
    printf 'Node 1 MemTotal: 32768 kB\n' \
        >"${fix}/sys/devices/system/node/node1/meminfo"
    printf '0-2\n' >"${fix}/sys/devices/system/node/node0/cpulist"
    printf '3-5\n' >"${fix}/sys/devices/system/node/node1/cpulist"
    printf '10 21\n' >"${fix}/sys/devices/system/node/node0/distance"
    printf '21 10\n' >"${fix}/sys/devices/system/node/node1/distance"
    printf '0\n' >"${fix}/sys/devices/system/cpu/cpu0/topology/physical_package_id"
    printf '1\n' >"${fix}/sys/devices/system/cpu/cpu5/topology/physical_package_id"
    printf '1\n' >"${fix}/sys/bus/cxl/devices/mem0/type"
    printf '# Supernode OS\n' >"${cn}/Documentation/supernode.md"

    printf '#define AIRY_SYS_ROVOL_CTL 549\n' \
        >"${FX}/kernel/include/uapi/linux/airymax/syscalls.h"
    printf '#define AIRY_ROVOL_MIGRATE = 0x03\n' \
        >"${FX}/kernel/include/uapi/linux/airymax/memory_types.h"
    cat >"${FX}/distro/specs/airymaxos-system.spec" <<'EOF'
%{_sbindir}/airy-supernode
target airy-crdctl airy-shim airy-cni airy-supernode
cloudnative-build/supernode/airy-supernode
test -x %{buildroot}%{_sbindir}/airy-supernode
EOF
    cat >"${FX}/.github/workflows/cloudnative-verify.yml" <<'EOF'
name: cloudnative-verify
jobs:
  supernode:
    steps:
      - run: ci/ci.sh supernode-os
# gate: supernode-os.sh
EOF
    printf 'cloudnative-verify.yml 0\n' \
        >"${FX}/ci/baseline/workflow-budgets.txt"

    printf '#!/usr/bin/env bash\nexit 0\n' >"${BIN}/gcc"
    printf '#!/usr/bin/env bash\nexit 0\n' >"${BIN}/make"
    cat >"${BIN}/ctest" <<'EOF'
#!/usr/bin/env bash
[ "${FAKE_CTEST_FAIL:-0}" = 1 ] && exit 1
exit 0
EOF
    cat >"${BIN}/cmake" <<'EOF'
#!/usr/bin/env bash
case " $* " in
*" -S "*) exit 0 ;;
*" --build "*)
    [ "${FAKE_BUILD_FAIL:-0}" = 1 ] && exit 1
    b="$2"
    mkdir -p "${b}/supernode"
    cat >"${b}/supernode/airy-supernode" <<'EOD'
#!/usr/bin/env bash
state_file() { printf '%s/pool.state' "${st}"; }
write_state() {
    local f i
    f="$(state_file)"
    { printf '%s %s %s\n' "${total}" "${reserve}" "${ndies}"
      printf '%s' "${budgets[0]}"
      for ((i = 1; i < ndies; i++)); do printf ' %s' "${budgets[i]}"; done
      printf '\n'
      printf '%s' "${useds[0]}"
      for ((i = 1; i < ndies; i++)); do printf ' %s' "${useds[i]}"; done
      printf '\n'
    } >"${f}"
}
load_state() {
    local f hdr bl ul
    f="$(state_file)"
    [ -f "${f}" ] || exit 3
    { IFS= read -r hdr; IFS= read -r bl; IFS= read -r ul; } <"${f}"
    read -r total reserve ndies <<<"${hdr}"
    read -r -a budgets <<<"${bl}"
    read -r -a useds <<<"${ul}"
}
cmd="${1:-}"
[ "$#" -gt 0 ] && shift
case "${cmd}" in
discover)
    root=""
    while [ "$#" -gt 0 ]; do
        case "$1" in
        --root) root="$2"; shift 2 ;;
        *) shift ;;
        esac
    done
    [ -d "${root}" ] || exit 3
    if [ "${FAKE_DISCOVER_BAD:-0}" = 1 ]; then
        echo '{"supernode":0,"dies":1,"chips":1,"cores":1}'
        exit 0
    fi
    echo '{"supernode":0,"dies":2,"chips":2,"cores":6,"memoryKiB":98304,"cxlPools":1,"die":[{"id":0,"chip":0,"cores":3,"memoryKiB":65536,"distance":[10,21]},{"id":1,"chip":1,"cores":3,"memoryKiB":32768,"distance":[21,10]}]}'
    ;;
affinity)
    root=""; trace=""; agent=""
    while [ "$#" -gt 0 ]; do
        case "$1" in
        --root) root="$2"; shift 2 ;;
        --trace) trace="$2"; shift 2 ;;
        --agent) agent="$2"; shift 2 ;;
        *) shift ;;
        esac
    done
    [ -d "${root}" ] && [ -f "${trace}" ] || exit 3
    echo "agent=${agent}"
    if [ "${FAKE_AFFINITY_BAD:-0}" = 1 ]; then
        echo "node=0 score=0"
        echo "node=1 score=0"
        echo "recommend=0"
        exit 0
    fi
    echo "node=0 score=528571"
    echo "node=1 score=947619"
    echo "recommend=1"
    ;;
pool)
    sub="${1:-}"
    [ "$#" -gt 0 ] && shift
    st=""; total=""; reserve=""; ndies=""; die=""; amount=""
    src=""; dst=""
    budgets=(); useds=()
    while [ "$#" -gt 0 ]; do
        case "$1" in
        --state) st="$2"; shift 2 ;;
        --total) total="$2"; shift 2 ;;
        --reserve) reserve="$2"; shift 2 ;;
        --dies) ndies="$2"; shift 2 ;;
        --die) die="$2"; shift 2 ;;
        --amount) amount="$2"; shift 2 ;;
        --src) src="$2"; shift 2 ;;
        --dst) dst="$2"; shift 2 ;;
        *) shift ;;
        esac
    done
    case "${sub}" in
    init)
        mkdir -p "${st}"
        per=$(((total - reserve) / ndies))
        for ((i = 0; i < ndies; i++)); do
            budgets+=("${per}")
            useds+=(0)
        done
        write_state
        echo "pool=initialized dies=${ndies} total=${total} reserve=${reserve}"
        ;;
    alloc)
        load_state
        free=$((budgets[die] - useds[die]))
        [ "${amount}" -le "${free}" ] || exit 4
        useds[$die]=$((useds[die] + amount))
        write_state
        distributed=$((total - reserve))
        echo "die=${die} used=${useds[$die]} free=$((budgets[die] - useds[die])) remaining=${distributed} level=ok"
        ;;
    borrow)
        load_state
        free=$((budgets[src] - useds[src]))
        [ "${amount}" -le "${free}" ] || exit 6
        budgets[$src]=$((budgets[src] - amount))
        budgets[$dst]=$((budgets[dst] + amount))
        write_state
        distributed=$((total - reserve))
        echo "borrow=ok src=${src} dst=${dst} amount=${amount} remaining=${distributed}"
        ;;
    status)
        load_state
        distributed=$((total - reserve))
        echo "total=${total} reserve=${reserve} distributed=${distributed} remaining=${distributed}"
        for ((i = 0; i < ndies; i++)); do
            echo "die=${i} budget=${budgets[$i]} used=${useds[$i]} free=$((budgets[i] - useds[i]))"
        done
        ;;
    *) exit 2 ;;
    esac
    ;;
migrate)
    st=""; agent=""; src=""; dst=""; strat=""; hascap=0
    while [ "$#" -gt 0 ]; do
        case "$1" in
        --state) st="$2"; shift 2 ;;
        --agent) agent="$2"; shift 2 ;;
        --src) src="$2"; shift 2 ;;
        --dst) dst="$2"; shift 2 ;;
        --strategy) strat="$2"; shift 2 ;;
        --cap)
            hascap=1
            if [ "$#" -ge 2 ] && [[ "$2" != --* ]]; then
                shift 2
            else
                shift
            fi
            ;;
        *) shift ;;
        esac
    done
    reject() {
        printf '{"state":"rejected","kernel":"denied","reason":"%s"}\n' "$1" \
            >"${st}/migrate.json"
        echo "reason=$1"
        exit 6
    }
    [ "${hascap}" = 1 ] || reject capability
    [ -z "${strat}" ] || [ "${strat}" = "warm" ] || [ "${strat}" = "cold" ] ||
        reject strategy
    [ "${src}" != "${dst}" ] || reject range
    load_state
    free=$((budgets[dst] - useds[dst]))
    [ "${free}" -gt 0 ] || reject budget
    printf '{"state":"active","kernel":"applied"}\n' >"${st}/migrate.json"
    echo "kernel=applied"
    echo "state=active"
    ;;
snapshot)
    root=""; st=""; out=""
    while [ "$#" -gt 0 ]; do
        case "$1" in
        --root) root="$2"; shift 2 ;;
        --state) st="$2"; shift 2 ;;
        --output) out="$2"; shift 2 ;;
        *) shift ;;
        esac
    done
    [ -d "${root}" ] || exit 3
    printf '%s\n' '{"version":1,"dies":2,"chips":2,"cores":6,"memoryKiB":98304,"cxlPools":1,"pool":{"total":1000,"reserve":100,"dies":[{"budget":500,"used":100},{"budget":400,"used":400}]}}' >"${out}"
    echo "snapshot=ok dies=2 cores=6 pools=1 file=${out}"
    ;;
restore)
    root=""; st=""; inp=""
    while [ "$#" -gt 0 ]; do
        case "$1" in
        --root) root="$2"; shift 2 ;;
        --state) st="$2"; shift 2 ;;
        --input) inp="$2"; shift 2 ;;
        *) shift ;;
        esac
    done
    [ -d "${root}" ] || exit 3
    j="$(cat "${inp}" 2>/dev/null || true)"
    if ! grep -q '"dies":2' <<<"${j}" || ! grep -q '"chips":2' <<<"${j}" ||
        ! grep -q '"cores":6' <<<"${j}" || ! grep -q '"memoryKiB":98304' <<<"${j}"; then
        echo "restore=bad reason=hardware"
        exit 3
    fi
    if ! grep -q '"reserve":100' <<<"${j}" || ! grep -q '"dies":\[{' <<<"${j}"; then
        echo "restore=bad reason=pool"
        exit 3
    fi
    echo "restore=ok dies=2 cores=6 remaining=900"
    ;;
*) exit 2 ;;
esac
EOD
    chmod +x "${b}/supernode/airy-supernode"
    exit 0
    ;;
esac
exit 0
EOF
    chmod +x "${BIN}/gcc" "${BIN}/make" "${BIN}/ctest" "${BIN}/cmake"
}

run()
{
    PATH="${BIN}:${PATH}" GITHUB_ACTIONS='' \
        bash "${FX}/ci/gates/supernode-os.sh" "$@" 2>&1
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

# 正向：布局 + 构建 + 全子命令 + 设计基线 + 卫生
seed
out="$(run)"; rc=$?
check "合规树退 0" 0 "${rc}" "${out}" "supernode-os 门禁通过"

# 负向：缺文档
seed
rm -f "${FX}/cloudnative/Documentation/supernode.md"
out="$(run)"; rc=$?
check "缺文档判负" 1 "${rc}" "${out}" "缺少 cloudnative/Documentation/supernode.md"

# 负向：源码缺 SPDX
seed
sed -i '1d' "${FX}/cloudnative/supernode/sn_pool.c"
out="$(run)"; rc=$?
check "缺源码 SPDX 判负" 1 "${rc}" "${out}" "缺少 GPL-2.0-only SPDX"

# 负向：出树构建失败
seed
out="$(FAKE_BUILD_FAIL=1 run)"; rc=$?
check "构建失败判负" 1 "${rc}" "${out}" "cloudnative 构建失败"

# 负向：ctest 未全绿
seed
out="$(FAKE_CTEST_FAIL=1 run)"; rc=$?
check "ctest 失败判负" 1 "${rc}" "${out}" "cloudnative ctest 未全绿"

# 负向：拓扑发现输出偏离
seed
out="$(FAKE_DISCOVER_BAD=1 run)"; rc=$?
check "拓扑汇总不符判负" 1 "${rc}" "${out}" "拓扑汇总不符"

# 负向：迁移操作码漂移
seed
sed -i 's/SN_ROVOL_MIGRATE 0x03/SN_ROVOL_MIGRATE 0x02/' \
    "${FX}/cloudnative/supernode/sn_migrate.c"
out="$(run)"; rc=$?
check "操作码漂移判负" 1 "${rc}" "${out}" "迁移操作码不是 0x03"

# 负向：spec 未接线
seed
rm -f "${FX}/distro/specs/airymaxos-system.spec"
out="$(run)"; rc=$?
check "spec 未接线判负" 1 "${rc}" "${out}" "spec 缺少"

# 负向：源码树残留占位标记
seed
printf '/* TODO */\n' >>"${FX}/cloudnative/supernode/sn_pool.c"
out="$(run)"; rc=$?
check "占位标记判负" 1 "${rc}" "${out}" "残留占位标记"

if [ "${fails}" -eq 0 ]; then
    printf '== %s passed ==\n' "$(basename "$0")"
fi
exit $((fails > 0 ? 1 : 0))
