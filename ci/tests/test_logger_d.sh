#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/test_logger_d.sh — logger-d 门禁回归夹具
#
# 钉住的判据：
#   负向：配置/构建失败、logd 单测失败、拒绝路径退出码偏离（未知参数 64、
#         非法配置 78）、unit 缺 Type=notify、缺出厂 logger.conf 均退 1。
#   正向：伪造 cmake 生成 logger_d 与 ctest 全绿，出厂配置与 unit 契约齐全，
#         门禁退 0 并输出通过语。
#
# 用法: bash ci/tests/test_logger_d.sh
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
    mkdir -p "${FX}/ci/gates" "${FX}/ci/lib" "${FX}/services/daemons/logger_d/etc" \
        "${FX}/system/units" "${BIN}"
    cp "${ROOT}/ci/gates/logger-d.sh" "${FX}/ci/gates/"
    cp "${ROOT}/ci/lib/log.sh" "${ROOT}/ci/lib/verify.sh" "${FX}/ci/lib/"

    cat >"${FX}/system/units/agentrt-logger.service" <<'EOF'
[Unit]
Description=AgentRT logger

[Service]
Type=notify
ExecStart=/usr/sbin/logger_d --config=/etc/agentrt/logger.conf
ExecReload=/bin/kill -HUP $MAINPID
WatchdogSec=30s
ReadWritePaths=/var/log/agentrt
EOF
    cat >"${FX}/services/daemons/logger_d/etc/logger.conf" <<'EOF'
[logger]
level = info
max_bytes = 1048576
EOF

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
    mkdir -p "${b}/daemons/logger_d"
    cat >"${b}/daemons/logger_d/logger_d" <<'EOD'
#!/usr/bin/env bash
case "${1:-}" in
--help) echo "usage: logger_d --config=FILE"; exit 0 ;;
--nope) [ "${FAKE_BAD_ARG:-0}" = 1 ] && exit 0; exit 64 ;;
--config=*)
    f="${1#--config=}"
    [ -f "${f}" ] || exit 78
    grep -q '^\[logger\]' "${f}" || exit 78
    grep -q 'X' "${f}" && exit 78
    exit 0
    ;;
*) exit 64 ;;
esac
EOD
    chmod +x "${b}/daemons/logger_d/logger_d"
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
    PATH="${BIN}:${PATH}" AIRY_LOGD_BUILD_ROOT="${BUILD}" \
        GITHUB_ACTIONS='' bash "${FX}/ci/gates/logger-d.sh" "$@" 2>&1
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
check "合规树退 0" 0 "${rc}" "${out}" "logger-d 门禁通过"
grep -qF <<<"${out}" "未知参数: rc=64" &&
    ok "未知参数退 64" || bad "未知参数退出码未验证"
grep -qF <<<"${out}" "非法尺寸: rc=78" &&
    ok "非法配置退 78" || bad "非法配置退出码未验证"

# 负向：配置失败
seed
out="$(FAKE_CONF_FAIL=1 run)"; rc=$?
check "配置失败判负" 1 "${rc}" "${out}" "logger_d 配置失败"

# 负向：构建失败
seed
out="$(FAKE_BUILD_FAIL=1 run)"; rc=$?
check "构建失败判负" 1 "${rc}" "${out}" "logger_d 构建失败"

# 负向：单测失败
seed
out="$(FAKE_CTEST_FAIL=1 run)"; rc=$?
check "logd 单测失败判负" 1 "${rc}" "${out}" "logd 单测未通过"

# 负向：拒绝路径退出码偏离
seed
out="$(FAKE_BAD_ARG=1 run)"; rc=$?
check "未知参数未退 64 判负" 1 "${rc}" "${out}" "期望 64"

# 负向：unit 契约缺 Type=notify
seed
sed -i '/^Type=notify$/d' "${FX}/system/units/agentrt-logger.service"
out="$(run)"; rc=$?
check "unit 缺 Type=notify 判负" 1 "${rc}" "${out}" "unit 未声明 Type=notify"

# 负向：缺出厂 logger.conf
seed
rm -f "${FX}/services/daemons/logger_d/etc/logger.conf"
out="$(run)"; rc=$?
check "缺出厂配置判负" 1 "${rc}" "${out}" "缺少出厂 logger.conf"

if [ "${fails}" -eq 0 ]; then
    printf '== %s passed ==\n' "$(basename "$0")"
fi
exit $((fails > 0 ? 1 : 0))
