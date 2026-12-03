#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/test_boot_set.sh — 启用清单第二列的回归
#
# 升级重放发生在已经有会话的机器上，占用 tty1 的单元只能下启用位，不能立即
# 启动；启动一次就会重置并挂断终端。这里用假 systemctl 记录调用，断言三件
# 事：默认项带 --now；标了 enable 的项只 enable；--no-start 让全部项都不带
# --now。判据落在调用参数上，而不是看脚本读没读到第二列。
#
# 用法: bash ci/tests/test_boot_set.sh
# 退出码: 0 全部通过；1 有断言失败。
# ===========================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
fails=0

# 宿主注入的库目录会让每个进程往 stderr 打版本告警，混进被捕获的输出。
unset LD_LIBRARY_PATH

BIN="${tmp}/bin"
CALLS="${tmp}/calls"
LIST="${tmp}/list"
mkdir -p "${BIN}"

cat >"${BIN}/systemctl" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${CALLS}"
case "$*" in
*is-enabled*) printf 'enabled\n' ;;
esac
exit 0
EOF
chmod +x "${BIN}/systemctl"

cat >"${LIST}" <<'EOF'
plain.service
hold.service enable
EOF

fail()
{
    printf 'FAIL %s\n%s\n' "$1" "$2"
    fails=$((fails + 1))
}

# 一次运行：清空调用记录，按参数跑 boot_set，回显退出码。
run_case()
{
    : >"${CALLS}"
    PATH="${BIN}:${PATH}" CALLS="${CALLS}" \
        bash "${ROOT}/system/scripts/boot_set.sh" --file="${LIST}" "$@" \
        >"${tmp}/out" 2>&1
    echo "$?"
}

# 断言调用记录里有某一行。
want()
{
    grep -qxF "$1" "${CALLS}" || fail "$2" "缺少调用: $1"
}

# 断言调用记录里没有某一行。
deny()
{
    grep -qxF "$1" "${CALLS}" && fail "$2" "不应出现调用: $1"
    return 0
}

rc=$(run_case)
[ "${rc}" = 0 ] || fail '默认运行' "退出码 ${rc}"
want 'enable --now --no-block plain.service' '默认项立即启动'
want 'enable hold.service' '标 enable 的项只下启用位'
deny 'enable --now --no-block hold.service' '标 enable 的项不得立即启动'

rc=$(run_case --no-start)
[ "${rc}" = 0 ] || fail '--no-start 运行' "退出码 ${rc}"
want 'enable plain.service' '--no-start 下默认项不带 --now'
deny 'enable --now --no-block plain.service' '--no-start 下不得出现 --now'

if grep -q 'unit=hold.service state=enabled' "${tmp}/out"; then :; else
    fail '状态回显' '缺少 hold.service 的状态行'
fi

if [ "${fails}" -eq 0 ]; then
    printf 'PASS test_boot_set\n'
    exit 0
fi
exit 1
