#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/test_cni_policy.sh — cni-policy 门禁分支回归
#
# 钉住的判据：
#   负向：缺源文件、cloudnative 未接入 cni 子目录、源码残留占位标记、
#         spec 缺少装箱与安装接线，门禁均判 1 并给出对应语义关键字。
#   正向：隔离 FX 树给出完整布局、SPDX、设计常量与接线，假 cmake/ctest
#         生成假 airy-cni，按门禁期望回放版本、ADD/CHECK/DEL、退出码
#         2/3 与离线判定矩阵，门禁返回 0。
#
# 用法: bash ci/tests/test_cni_policy.sh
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
mkdir -p "${dir}/cni"
cat >"${dir}/cni/airy-cni" <<'CNI'
#!/usr/bin/env bash
cmd="${1:-${CNI_COMMAND:-}}"
case "${cmd}" in
version)
    printf '{"cniVersion":"1.0.0","supportedVersions":["1.0.0","0.4.0","0.3.1"]}\n'
    ;;
ADD)
    data="$(cat)"
    case "${data}" in
    *'"cniVersion":"9'*) exit 3 ;;
    esac
    case "${data}" in
    *'"prevResult"'*) ;;
    *) exit 3 ;;
    esac
    mkdir -p state
    id="${CNI_CONTAINERID:-gate01}"
    printf '{"defaultDeny":true,"allowedPeers":["cognition-agent","planner-agent"],"ingressPorts":[7766,7767],"egressExceptions":["10.0.0.0/8","169.254.0.0/16"]}\n' \
        >"state/${id}.json"
    printf '{"ips":["10.1.0.5/24"],"routes":[{"dst":"0.0.0.0/0"}]}\n'
    ;;
CHECK) exit 0 ;;
DEL)
    rm -f "state/${CNI_CONTAINERID:-gate01}.json"
    exit 0
    ;;
eval)
    dir=""; peer=""; port=""; dst=""
    while [ "$#" -gt 0 ]; do
        case "$1" in
        --dir) dir="$2"; shift ;;
        --peer) peer="$2"; shift ;;
        --port) port="$2"; shift ;;
        --dst) dst="$2"; shift ;;
        esac
        shift
    done
    if [ "${dir}" = ingress ]; then
        case "${peer}:${port}" in
        cognition-agent:7766) printf 'reason=peer-port\n'; exit 0 ;;
        evil-agent:7766) printf 'reason=peer-denied\n'; exit 6 ;;
        cognition-agent:80) printf 'reason=port-denied\n'; exit 6 ;;
        esac
    else
        case "${port}:${dst}" in
        443:8.8.8.8) printf 'reason=egress-port\n'; exit 0 ;;
        443:10.1.2.3) printf 'reason=egress-exception\n'; exit 6 ;;
        443:169.254.169.254) printf 'reason=egress-exception\n'; exit 6 ;;
        80:8.8.8.8) printf 'reason=egress-denied\n'; exit 6 ;;
        53:8.8.8.8) printf 'reason=egress-port\n'; exit 0 ;;
        esac
    fi
    exit 6
    ;;
*) exit 2 ;;
esac
CNI
chmod +x "${dir}/cni/airy-cni"
CMAKE
for tool in ctest gcc make; do
    printf '#!/usr/bin/env bash\nexit 0\n' >"${tmp}/bin/${tool}"
done
chmod +x "${tmp}/bin/"*

seed()
{
    rm -rf "${FX}"
    mkdir -p "${FX}/ci/gates" "${FX}/ci/lib" "${FX}/ci/baseline" \
        "${FX}/cloudnative/cni/tests/fixtures" \
        "${FX}/cloudnative/Documentation" \
        "${FX}/distro/specs" "${FX}/.github/workflows"
    cp "${ROOT}/ci/gates/cni-policy.sh" "${FX}/ci/gates/"
    cp "${ROOT}/ci/lib/log.sh" "${FX}/ci/lib/"
    cp "${ROOT}/ci/lib/verify.sh" "${FX}/ci/lib/"

    printf '# SPDX-License-Identifier: GPL-2.0-only\nadd_subdirectory(cni)\n' \
        >"${FX}/cloudnative/CMakeLists.txt"
    printf '# SPDX-License-Identifier: GPL-2.0-only\n' \
        >"${FX}/cloudnative/cni/CMakeLists.txt"
    local f
    for f in cni_api.h cni_conf.c cni_policy.c cni_state.c cni_main.c \
        tests/cni_test.c; do
        printf '/* SPDX-License-Identifier: GPL-2.0-only */\n' \
            >"${FX}/cloudnative/cni/${f}"
    done
    cat >>"${FX}/cloudnative/cni/cni_api.h" <<'EOF'
#define CNI_SPEC_VER "1.0.0"
EOF
    cat >>"${FX}/cloudnative/cni/cni_conf.c" <<'EOF'
int port[0] = 7766;
int port[1] = 7767;
int eport[0] = 53;
const char *egress[] = { "10.0.0.0/8", "169.254.0.0/16" };
EOF
    printf '{"cniVersion":"1.0.0","prevResult":{"ips":["10.1.0.5/24"],"routes":[]}}\n' \
        >"${FX}/cloudnative/cni/tests/fixtures/netconf.json"
    printf '{"cniVersion":"1.0.0"}\n' \
        >"${FX}/cloudnative/cni/tests/fixtures/minimal.json"
    printf '{"cniVersion":"9.9.9","prevResult":{}}\n' \
        >"${FX}/cloudnative/cni/tests/fixtures/bad-version.json"
    printf '{"cniVersion":"1.0.0"}\n' \
        >"${FX}/cloudnative/cni/tests/fixtures/no-prev.json"
    printf '# cni doc\n' >"${FX}/cloudnative/Documentation/cni.md"

    cat >"${FX}/distro/specs/airymaxos-system.spec" <<'EOF'
target airy-crdctl airy-shim airy-cni
cloudnative-build/cni/airy-cni
%{_sbindir}/airy-cni
EOF
    cat >"${FX}/.github/workflows/cloudnative-verify.yml" <<'EOF'
      - run: ci/ci.sh cni-policy
  cni:
    steps:
      - run: bash ci/gates/cni-policy.sh
EOF
    printf 'cloudnative-verify.yml 0 4 4\n' \
        >"${FX}/ci/baseline/workflow-budgets.txt"
}

run() { PATH="${tmp}/bin:${PATH}" bash "${FX}/ci/gates/cni-policy.sh" "$@" 2>&1; }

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
check "正向：完整夹具门禁通过" 0 "${rc}" "${out}" "cni-policy 门禁通过"

seed
rm -f "${FX}/cloudnative/cni/cni_main.c"
out="$(run)"; rc=$?
check "负向：缺源文件判 1" 1 "${rc}" "${out}" "缺少 cloudnative/cni/cni_main.c"

seed
printf '# SPDX-License-Identifier: GPL-2.0-only\n' \
    >"${FX}/cloudnative/CMakeLists.txt"
out="$(run)"; rc=$?
check "负向：未接入 cni 子目录判 1" 1 "${rc}" "${out}" \
    "cloudnative 未接入 cni 子目录"

seed
printf '/* TODO: fill */\n' >>"${FX}/cloudnative/cni/cni_policy.c"
out="$(run)"; rc=$?
check "负向：残留占位标记判 1" 1 "${rc}" "${out}" "残留占位标记"

seed
printf 'target airy-crdctl airy-shim\n' \
    >"${FX}/distro/specs/airymaxos-system.spec"
out="$(run)"; rc=$?
check "负向：spec 缺 cni 接线判 1" 1 "${rc}" "${out}" "spec 缺少"

if [ "${fails}" -ne 0 ]; then
    printf 'test_cni_policy: %d 项失败\n' "${fails}"
    exit 1
fi
printf 'test_cni_policy: 全部通过\n'
