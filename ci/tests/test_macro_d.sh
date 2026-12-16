#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/test_macro_d.sh — macro-d 门禁回归夹具
#
# 钉住的判据：
#   负向：配置/构建失败、macro 单测失败、拒绝路径退出码偏离（未知参数 64、
#         非法配置 78）、unit 缺 DeviceAllow、出厂配置设备路径不一致均退 1。
#   正向：伪造 cmake 生成 macro_d 与 ctest 全绿，unit 与出厂配置契约齐全，
#         门禁退 0 并输出通过语。
#
# 用法: bash ci/tests/test_macro_d.sh
# 退出码: 0 全部断言通过；1 有断言失败。
# ===========================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
FX="${tmp}/fx"
BIN="${tmp}/bin"
BUILD="${tmp}/build"
fails=0

ok() { printf 'ok   %s\n' "$*"; }
bad() { printf 'FAIL %s\n' "$*"; fails=$((fails + 1)); }

seed()
{
    rm -rf "${FX}" "${BIN}" "${BUILD}"
    mkdir -p "${FX}/ci/gates" "${FX}/ci/lib" "${FX}/services/daemons/macro_d/etc" \
        "${FX}/system/units" "${BIN}"
    cp "${ROOT}/ci/gates/macro-d.sh" "${FX}/ci/gates/"
    cp "${ROOT}/ci/lib/log.sh" "${ROOT}/ci/lib/verify.sh" "${FX}/ci/lib/"

    cat >"${FX}/system/units/agentrt-macro-superv.service" <<'EOF'
[Unit]
Description=AgentRT macro supervisor

[Service]
Type=notify
ExecStart=/usr/sbin/macro_d --config=/etc/agentrt/macro-superv.conf
ExecReload=/bin/kill -HUP $MAINPID
WatchdogSec=30s
User=airy
PrivateDevices=yes
DeviceAllow=/dev/airy_superv rw
BindReadOnlyPaths=/dev/airy_superv
EOF
    printf '[superv]\ndevice = /dev/airy_superv\n' \
        >"${FX}/services/daemons/macro_d/etc/macro-superv.conf"

    cat >"${BIN}/cmake" <<'EOF'
#!/usr/bin/env bash
case " $* " in
*" -S "*)
    [ "${FAKE_CONF_FAIL:-0}" = 1 ] && exit 1
    exit 0
    ;;
*" --build "*)
    [ "${FAKE_BUILD_FAIL:-0}" = 1 ] && exit 1
    b="$2"
    mkdir -p "${b}/daemons/macro_d"
    cat >"${b}/daemons/macro_d/macro_d" <<'EOD'
#!/usr/bin/env bash
case "${1:-}" in
--help) echo "usage: macro_d --config=FILE"; exit 0 ;;
--nope) [ "${FAKE_BAD_ARG:-0}" = 1 ] && exit 0; exit 64 ;;
--config=*)
    f="${1#--config=}"
    [ -f "${f}" ] || exit 78
    grep -q '^\[other\]' "${f}" && exit 78
    grep -q 'cap_leak = reboot' "${f}" && exit 78
    grep -q '^device = dev/' "${f}" && exit 78
    exit 0
    ;;
*) exit 64 ;;
esac
EOD
    chmod +x "${b}/daemons/macro_d/macro_d"
    exit 0
    ;;
esac
exit 0
EOF

    cat >"${BIN}/ctest" <<'EOF'
#!/usr/bin/env bash
[ "${FAKE_CTEST_FAIL:-0}" = 1 ] && exit 1
exit 0
EOF
    chmod +x "${BIN}/cmake" "${BIN}/ctest"
}

run()
{
    PATH="${BIN}:${PATH}" AIRY_MACRO_BUILD_ROOT="${BUILD}" \
        GITHUB_ACTIONS='' bash "${FX}/ci/gates/macro-d.sh" "$@" 2>&1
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

# 正向：构建、单测、拒绝路径与 unit 契约全通
seed
out="$(run)"; rc=$?
check "合规树退 0" 0 "${rc}" "${out}" "macro-d 门禁通过"
grep -qF <<<"${out}" "相对设备路径: rc=78" &&
    ok "相对设备路径退 78" || bad "相对设备路径未验证"

# 负向：配置失败
seed
out="$(FAKE_CONF_FAIL=1 run)"; rc=$?
check "配置失败判负" 1 "${rc}" "${out}" "macro_d 配置失败"

# 负向：构建失败
seed
out="$(FAKE_BUILD_FAIL=1 run)"; rc=$?
check "构建失败判负" 1 "${rc}" "${out}" "macro_d 构建失败"

# 负向：单测失败
seed
out="$(FAKE_CTEST_FAIL=1 run)"; rc=$?
check "macro 单测失败判负" 1 "${rc}" "${out}" "macro 单测未通过"

# 负向：拒绝路径退出码偏离
seed
out="$(FAKE_BAD_ARG=1 run)"; rc=$?
check "未知参数未退 64 判负" 1 "${rc}" "${out}" "期望 64"

# 负向：unit 缺 DeviceAllow
seed
sed -i '/^DeviceAllow=/d' "${FX}/system/units/agentrt-macro-superv.service"
out="$(run)"; rc=$?
check "unit 缺 DeviceAllow 判负" 1 "${rc}" "${out}" "未放行监督通道设备"

# 负向：出厂配置设备路径不一致
seed
printf '[superv]\ndevice = /dev/other\n' \
    >"${FX}/services/daemons/macro_d/etc/macro-superv.conf"
out="$(run)"; rc=$?
check "设备路径不一致判负" 1 "${rc}" "${out}" "出厂配置的设备路径与 unit 不一致"

if [ "${fails}" -eq 0 ]; then
    printf '== %s passed ==\n' "$(basename "$0")"
fi
exit $((fails > 0 ? 1 : 0))
