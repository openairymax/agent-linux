#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/test_shim_runtime.sh — shim-runtime 门禁分支回归
#
# 钉住的判据：
#   负向：cloudnative 未接入 shim 子目录、缺 bundle 夹具、shim 操作码/
#         内核 UAPI 不对齐、源码残留占位标记，门禁均判 1 并给出对应
#         语义关键字。
#   正向：隔离 FX 树给出完整布局、SPDX、夹具、UAPI 与接线，假
#         cmake/ctest 生成假 airy-shim，按门禁期望回放 bundle/minimal/
#         eevdf 检查、坏层退 3、run 退出码 7 与 unsupported 降级，门禁返回 0。
#
# 用法: bash ci/tests/test_shim_runtime.sh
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
mkdir -p "${dir}/shim"
cat >"${dir}/shim/airy-shim" <<'SHM'
#!/usr/bin/env bash
cmd="${1:-}"
shift || true
case "${cmd}" in
check|run)
    bundle=""
    while [ "$#" -gt 0 ]; do
        case "$1" in
        --bundle) bundle="${2:-}"; shift ;;
        --id) shift ;;
        --cgroup) shift ;;
        *) exit 2 ;;
        esac
        shift
    done
    [ -n "${bundle}" ] || exit 2
    if [ "${cmd}" = check ]; then
        case "${bundle}" in
        */bundle)
            printf 'shim admit id=local args=3\n'
            printf 'shim budget total=250000 per_req=250000 refill=0 policy=throttle\n'
            printf 'shim memory layers=L1,L2 capacity=default\n'
            printf 'shim sched class=stc_agent cycle=CoreLoopThree\n'
            printf 'shim security caps=0x103\n'
            printf 'shim exec argv0=/bin/sh env=1\n'
            ;;
        */minimal)
            printf 'shim admit id=local args=3\n'
            printf 'shim budget total=1000000 per_req=1000000 refill=0 policy=throttle\n'
            printf 'shim memory layers=none capacity=default\n'
            printf 'shim sched class=stc_agent cycle=CoreLoopThree\n'
            printf 'shim security caps=0x1\n'
            printf 'shim exec argv0=/bin/sh env=1\n'
            ;;
        */eevdf)
            printf 'shim sched class=eevdf cycle=CoreLoopThree\n'
            ;;
        */bad-layer)
            printf '未知层 L5\n'
            exit 3
            ;;
        *) exit 3 ;;
        esac
    else
        case "${bundle}" in
        */bundle)
            printf 'shim phase=Creating\n'
            printf 'shim phase=Running pid=12345\n'
            printf 'shim exit code=7\n'
            printf 'shim phase=Dead\n'
            exit 7
            ;;
        */minimal)
            printf 'shim sched class=stc_agent result=unsupported\n'
            ;;
        *) exit 3 ;;
        esac
    fi
    ;;
*) exit 2 ;;
esac
SHM
chmod +x "${dir}/shim/airy-shim"
CMAKE
for tool in ctest gcc make; do
    printf '#!/usr/bin/env bash\nexit 0\n' >"${tmp}/bin/${tool}"
done
chmod +x "${tmp}/bin/"*

seed()
{
    rm -rf "${FX}"
    mkdir -p "${FX}/ci/gates" "${FX}/ci/lib" "${FX}/ci/baseline" \
        "${FX}/cloudnative/shim/tests/fixtures/bundle" \
        "${FX}/cloudnative/shim/tests/fixtures/minimal" \
        "${FX}/cloudnative/shim/tests/fixtures/bad-layer" \
        "${FX}/cloudnative/shim/tests/fixtures/eevdf" \
        "${FX}/cloudnative/Documentation" \
        "${FX}/kernel/include/uapi/linux/airymax" \
        "${FX}/distro/specs" "${FX}/.github/workflows"
    cp "${ROOT}/ci/gates/shim-runtime.sh" "${FX}/ci/gates/"
    cp "${ROOT}/ci/lib/log.sh" "${FX}/ci/lib/"
    cp "${ROOT}/ci/lib/verify.sh" "${FX}/ci/lib/"

    printf '# SPDX-License-Identifier: GPL-2.0-only\nadd_subdirectory(shim)\n' \
        >"${FX}/cloudnative/CMakeLists.txt"
    printf '# SPDX-License-Identifier: GPL-2.0-only\n' \
        >"${FX}/cloudnative/shim/CMakeLists.txt"
    local f
    for f in shm_api.h shm_spec.c shm_kern.c shm_proc.c shm_main.c \
        tests/shm_test.c; do
        printf '/* SPDX-License-Identifier: GPL-2.0-only */\n' \
            >"${FX}/cloudnative/shim/${f}"
    done
    cat >>"${FX}/cloudnative/shim/shm_kern.c" <<'EOF'
#define SHM_SYS_SCHED 550
#define SHM_OP_POLICY 1
EOF
    for f in bundle minimal bad-layer eevdf; do
        printf '{"ociVersion":"1.1.0","name":"%s"}\n' "${f}" \
            >"${FX}/cloudnative/shim/tests/fixtures/${f}/config.json"
    done
    printf '# shim runtime\n' >"${FX}/cloudnative/Documentation/shim.md"

    printf '#define AIRY_SYS_SCHED_CTL 550\n' \
        >"${FX}/kernel/include/uapi/linux/airymax/syscalls.h"
    printf 'enum { AIRY_SCHED_SET_POLICY = 0x01 };\n' \
        >"${FX}/kernel/include/uapi/linux/airymax/sched.h"
    cat >"${FX}/kernel/include/uapi/linux/airymax/error.h" <<'EOF'
#define AIRY_EACCES 1
#define AIRY_EINVAL 5
#define AIRY_ENOTSUP 11
#define AIRY_EPERM 12
EOF

    cat >"${FX}/distro/specs/airymaxos-system.spec" <<'EOF'
target airy-crdctl airy-shim
cloudnative-build/shim/airy-shim
%{_sbindir}/airy-shim
EOF
    cat >"${FX}/.github/workflows/cloudnative-verify.yml" <<'EOF'
      - run: ci/ci.sh shim-runtime
  shim:
    steps:
      - run: bash ci/gates/shim-runtime.sh
EOF
    printf 'cloudnative-verify.yml 0 4 4\n' \
        >"${FX}/ci/baseline/workflow-budgets.txt"
}

run() { PATH="${tmp}/bin:${PATH}" bash "${FX}/ci/gates/shim-runtime.sh" "$@" 2>&1; }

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
check "正向：完整夹具门禁通过" 0 "${rc}" "${out}" "shim-runtime 门禁通过"

seed
printf '# SPDX-License-Identifier: GPL-2.0-only\n' \
    >"${FX}/cloudnative/CMakeLists.txt"
out="$(run)"; rc=$?
check "负向：未接入 shim 子目录判 1" 1 "${rc}" "${out}" \
    "cloudnative 未接入 shim 子目录"

seed
rm -f "${FX}/cloudnative/shim/tests/fixtures/bundle/config.json"
out="$(run)"; rc=$?
check "负向：缺 bundle 夹具判 1" 1 "${rc}" "${out}" \
    "缺少 cloudnative/shim/tests/fixtures/bundle/config.json"

seed
sed -i '/SHM_OP_POLICY/d' "${FX}/cloudnative/shim/shm_kern.c"
out="$(run)"; rc=$?
check "负向：shim 操作码不对齐判 1" 1 "${rc}" "${out}" \
    "shim 策略操作码未对齐 SET_POLICY"

seed
printf '#define AIRY_SYS_SCHED_CTL 551\n' \
    >"${FX}/kernel/include/uapi/linux/airymax/syscalls.h"
out="$(run)"; rc=$?
check "负向：内核 UAPI 调度号漂移判 1" 1 "${rc}" "${out}" \
    "内核 UAPI 未把调度控制登记为 550"

seed
printf '/* TODO */\n' >>"${FX}/cloudnative/shim/shm_main.c"
out="$(run)"; rc=$?
check "负向：残留占位标记判 1" 1 "${rc}" "${out}" "残留占位标记"

if [ "${fails}" -ne 0 ]; then
    printf 'test_shim_runtime: %d 项失败\n' "${fails}"
    exit 1
fi
printf 'test_shim_runtime: 全部通过\n'
