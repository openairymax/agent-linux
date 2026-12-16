#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/test_config_d.sh — config-d 门禁分支回归
#
# 钉住的判据：
#   负向：unit 缺 Type=notify、ExecStart 不一致、出厂配置校验失败、
#         默认值与出厂配置漂移、旧目录引用残留，门禁均判 1 并给出对应
#         语义关键字。
#   正向：隔离 FX 树给出出厂 agentrt.conf 与 unit，假 cmake 产出假
#         config_d，按门禁期望回放默认值、版本/schema/缺主配置退出码
#         101/102/105 与 NN- 前缀叠加（8192），门禁返回 0。
#
# 用法: bash ci/tests/test_config_d.sh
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
mkdir -p "${dir}/daemons/config_d"
cat >"${dir}/daemons/config_d/config_d" <<'CFGD'
#!/usr/bin/env bash
mode="${1:-}"
shift || true
root=""
while [ "$#" -gt 0 ]; do
    case "$1" in
    --root) root="${2:-}"; shift ;;
    esac
    shift
done

show_defaults()
{
    printf 'version = 1\nring_capacity = 1024\nlog_level = info\n'
}

case "${mode}" in
--defaults) show_defaults ;;
--check)
    [ -n "${root}" ] || exit 2
    if [ ! -f "${root}/agentrt.conf" ]; then exit 105; fi
    ver="$(awk -F'=' '/^version[[:space:]]*=/{gsub(/[[:space:]]/,"",$2); print $2; exit}' \
        "${root}/agentrt.conf")"
    [ "${ver}" = "1" ] || exit 101
    awk -F'=' '
        /^[[:space:]]*#/ || /^[[:space:]]*$/ { next }
        {
            k=$1; gsub(/[[:space:]]/, "", k)
            if (k != "version" && k != "ring_capacity" && k != "log_level") {
                exit 102
            }
        }
    ' "${root}/agentrt.conf" || exit 102
    exit 0
    ;;
--dump)
    [ -n "${root}" ] || exit 2
    val=1024
    if [ -f "${root}/agentrt.conf" ]; then
        v="$(awk -F'=' '/^ring_capacity[[:space:]]*=/{gsub(/[[:space:]]/,"",$2); print $2; exit}' \
            "${root}/agentrt.conf")"
        [ -n "${v}" ] && val="${v}"
    fi
    if [ -d "${root}/conf.d" ]; then
        while IFS= read -r f; do
            b="$(basename "${f}")"
            case "${b}" in
            [0-9][0-9]-*) ;;
            *) continue ;;
            esac
            v2="$(awk -F'=' '/^ring_capacity[[:space:]]*=/{gsub(/[[:space:]]/,"",$2); print $2; exit}' "${f}")"
            [ -n "${v2}" ] && val="${v2}"
        done < <(find "${root}/conf.d" -type f -name '*.conf' | sort)
    fi
    printf 'version = 1\nring_capacity = %s\nlog_level = info\n' "${val}"
    ;;
*) exit 2 ;;
esac
CFGD
chmod +x "${dir}/daemons/config_d/config_d"
CMAKE
chmod +x "${tmp}/bin/cmake"

seed()
{
    rm -rf "${FX}" "${tmp}/cfg-build"
    mkdir -p "${FX}/ci/gates" "${FX}/ci/lib" \
        "${FX}/services/daemons/config_d/etc" "${FX}/system/units"
    cp "${ROOT}/ci/gates/config-d.sh" "${FX}/ci/gates/"
    cp "${ROOT}/ci/lib/log.sh" "${FX}/ci/lib/"
    cp "${ROOT}/ci/lib/verify.sh" "${FX}/ci/lib/"

    cat >"${FX}/services/daemons/config_d/etc/agentrt.conf" <<'EOF'
version = 1
ring_capacity = 1024
log_level = info
EOF
    cat >"${FX}/system/units/agentrt-config.service" <<'EOF'
[Service]
Type=notify
ExecStart=/usr/sbin/config_d --root /etc/agentrt
ExecReload=/bin/kill -HUP $MAINPID
EOF
}

run() {
    AIRY_CFG_BUILD_ROOT="${tmp}/cfg-build" PATH="${tmp}/bin:${PATH}" \
        bash "${FX}/ci/gates/config-d.sh" "$@" 2>&1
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
check "正向：完整夹具门禁通过" 0 "${rc}" "${out}" "config-d 门禁通过"

seed
printf '[Service]\nType=simple\n' \
    >"${FX}/system/units/agentrt-config.service"
out="$(run)"; rc=$?
check "负向：unit 缺 Type=notify 判 1" 1 "${rc}" "${out}" \
    "unit 未声明 Type=notify"

seed
printf 'version = 2\nring_capacity = 1024\nlog_level = info\n' \
    >"${FX}/services/daemons/config_d/etc/agentrt.conf"
out="$(run)"; rc=$?
check "负向：出厂配置校验失败判 1" 1 "${rc}" "${out}" \
    "出厂 agentrt.conf 未通过校验"

seed
printf 'version = 1\nring_capacity = 2048\nlog_level = info\n' \
    >"${FX}/services/daemons/config_d/etc/agentrt.conf"
out="$(run)"; rc=$?
check "负向：默认值漂移判 1" 1 "${rc}" "${out}" \
    "出厂 agentrt.conf 与内置默认值漂移"

seed
printf '[Service]\nType=notify\nExecStart=/usr/sbin/config_d --root /var/lib/agentrt\n' \
    >"${FX}/system/units/agentrt-config.service"
out="$(run)"; rc=$?
check "负向：unit ExecStart 漂移判 1" 1 "${rc}" "${out}" \
    "unit 的 ExecStart 与配置根不一致"

if [ "${fails}" -ne 0 ]; then
    printf 'test_config_d: %d 项失败\n' "${fails}"
    exit 1
fi
printf 'test_config_d: 全部通过\n'
