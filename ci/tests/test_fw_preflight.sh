#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/test_fw_preflight.sh — ci/gates/fw-preflight.sh 的分支回归
#
# 钉住的判据：
#   负向：缺参数/缺值/未知参数退 5；闭包池不存在、清单包缺失、架构模块
#         RPM 缺失、容器预演失败均退 1 并给出对应语义关键字。
#   正向：隔离 FX 树内用假 docker 解析 MODS/FW_RPMS，两个架构都产出
#         flat=1 miss=0，门禁报「预演覆盖 2/2」，且挂载与包路径按容器
#         视角传入。
#
# 用法: bash ci/tests/test_fw_preflight.sh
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

mkdir -p "${FX}/ci/gates" "${FX}/ci/lib" "${FX}/distro/firmware" \
    "${FX}/distro/repo" "${tmp}/bin" "${tmp}/pool" "${tmp}/pool2" \
    "${tmp}/rpms" "${tmp}/cache"
cp "${ROOT}/ci/gates/fw-preflight.sh" "${FX}/ci/gates/"
cp "${ROOT}/ci/lib/log.sh" "${FX}/ci/lib/"
printf 'linux-firmware noarch /usr/lib/firmware\nlinux-firmware dup\nwireless-regdb noarch /lib/firmware/regulatory.db\n' \
    >"${FX}/distro/firmware/fw-manifest.txt"
printf '# exempt\n' >"${FX}/distro/firmware/fw-exempt.txt"
printf '[repo]\n' >"${FX}/distro/repo/airymax-os.repo"
printf 'rpm' >"${tmp}/pool/linux-firmware-1.0-1.noarch.rpm"
printf 'rpm' >"${tmp}/pool/wireless-regdb-2024.noarch.rpm"
printf 'rpm' >"${tmp}/pool2/linux-firmware-1.0-1.noarch.rpm"
printf 'rpm' >"${tmp}/rpms/airymaxos-kernel-modules-6.6.0-1.x86_64.rpm"
printf 'rpm' >"${tmp}/rpms/airymaxos-kernel-modules-6.6.0-1.arm64.rpm"

cat >"${tmp}/bin/docker" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" >>"${FAKE_DOCKER_LOG}"
mods=""
fwrpms=""
while [ "$#" -gt 0 ]; do
    if [ "$1" = "-e" ]; then
        shift
        case "${1:-}" in
        MODS=*) mods="${1#MODS=}" ;;
        FW_RPMS=*) fwrpms="${1#FW_RPMS=}" ;;
        esac
    fi
    shift
done
if [ -n "${FAKE_DOCKER_FAIL:-}" ]; then
    printf 'AIRYMAX-FW-PREFLIGHT arch=x86_64 fail=no-rpm path=/rpms\n'
    exit 1
fi
rc=0
while IFS= read -r entry; do
    [ -n "${entry}" ] || continue
    arch="${entry%%:*}"
    mod="${entry#*:}"
    if [ -z "${mod}" ] || [ "${mod}" = "/rpms" ]; then
        printf 'AIRYMAX-FW-PREFLIGHT arch=%s fail=no-rpm path=%s\n' \
            "${arch}" "${mod:-/rpms}"
        rc=1
    else
        printf 'AIRYMAX-FW-PREFLIGHT arch=%s flat=1 miss=0\n' "${arch}"
    fi
done <<<"${mods}"
exit "${rc}"
EOF
chmod 755 "${tmp}/bin/docker"

run()
{
    PATH="${tmp}/bin:${PATH}" FAKE_DOCKER_LOG="${tmp}/docker.log" \
        FAKE_DOCKER_FAIL="${FAKE_DOCKER_FAIL:-}" \
        bash "${FX}/ci/gates/fw-preflight.sh" "$@" 2>&1
}

base_args()
{
    printf '%s\n' --image img --pool "${tmp}/pool" --rpms "${tmp}/rpms" \
        --dnf-cache "${tmp}/cache"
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

mapfile -t common < <(base_args)

out="$(run)"; rc=$?
check "缺参数退 5" 5 "${rc}" "${out}" "用法: ci/gates/fw-preflight.sh"

out="$(run --image img --arch)"; rc=$?
check "选项缺值退 5" 5 "${rc}" "${out}" "用法: ci/gates/fw-preflight.sh"

out="$(run "${common[@]}" --arch x86_64 --bogus x)"; rc=$?
check "未知参数退 5" 5 "${rc}" "${out}" "用法: ci/gates/fw-preflight.sh"

out="$(run --image img --pool "${tmp}/nope" --rpms "${tmp}/rpms" \
    --dnf-cache "${tmp}/cache" --arch x86_64)"; rc=$?
check "闭包池不存在退 1" 1 "${rc}" "${out}" "闭包池不存在"

out="$(run --image img --pool "${tmp}/pool2" --rpms "${tmp}/rpms" \
    --dnf-cache "${tmp}/cache" --arch x86_64)"; rc=$?
check "清单提供包缺失退 1" 1 "${rc}" "${out}" "闭包池没有 wireless-regdb"

FAKE_DOCKER_FAIL=1 run "${common[@]}" --arch x86_64 >"${tmp}/out1" 2>&1; rc=$?
out="$(cat "${tmp}/out1")"
check "容器预演失败退 1" 1 "${rc}" "${out}" "固件预演未通过"

out="$(run "${common[@]}" --arch riscv)"; rc=$?
check "架构模块 RPM 缺失退 1" 1 "${rc}" "${out}" "固件预演未通过"

rm -f "${tmp}/docker.log"
out="$(run "${common[@]}" --arch x86_64 --arch arm64)"; rc=$?
check "双架构预演退 0" 0 "${rc}" "${out}" "预演覆盖 2/2"
grep -q -- "${FX}:/src:ro" "${tmp}/docker.log" &&
    grep -q -- "${tmp}/pool:/pool:ro" "${tmp}/docker.log" &&
    grep -q -- "${tmp}/rpms:/rpms:ro" "${tmp}/docker.log" &&
    grep -q -- '--firmware-rpm /pool/linux-firmware-1.0-1.noarch.rpm' "${tmp}/docker.log" &&
    grep -q -- '--firmware-rpm /pool/wireless-regdb-2024.noarch.rpm' "${tmp}/docker.log" &&
    grep -q -- 'x86_64:/rpms/airymaxos-kernel-modules-6.6.0-1.x86_64.rpm' "${tmp}/docker.log" &&
    grep -q -- 'arm64:/rpms/airymaxos-kernel-modules-6.6.0-1.arm64.rpm' "${tmp}/docker.log" &&
    ok "挂载与容器视角包路径已钉住" || bad "挂载或 MODS/FW_RPMS 不符"

if [ "${fails}" -eq 0 ]; then
    printf '== %s passed ==\n' "$(basename "$0")"
fi
exit $((fails > 0 ? 1 : 0))
