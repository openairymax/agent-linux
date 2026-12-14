#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/test_apt_sync.sh — ci/lib/apt.sh 的源隔离契约回归
#
# 托管 runner 预装 packages.microsoft.com 源，该源返回 403 时 apt 判
# 「no longer signed」并令 update 整轮退 100，连 Ubuntu 源里的交叉工具链
# 都装不上。这里用桩 apt-get 钉三条契约：
#   1. CI 上跳过微软源，其余源经临时 sourceparts 原样可见；
#   2. 非 CI 宿主不过滤任何源；
#   3. 更新失败仍按次数重试并向调用方返回非零。
#
# 用法: bash ci/tests/test_apt_sync.sh
# 退出码: 0 全部通过；1 有断言失败。
# ===========================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
fails=0

BIN="${tmp}/bin"
SRC="${tmp}/src"
STUB_LOG="${tmp}/calls"
STUB_LINKS="${tmp}/links"
STUB_DIR="${tmp}/sourcedir"
export STUB_LOG STUB_LINKS STUB_DIR
mkdir -p "${BIN}" "${SRC}"
printf 'Types: deb\nURIs: http://archive.ubuntu.com/ubuntu\n' >"${SRC}/ubuntu.sources"
printf 'deb https://packages.microsoft.com/ubuntu/24.04/prod noble main\n' \
    >"${SRC}/microsoft-prod.list"

cat >"${BIN}/apt-get" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >>"${STUB_LOG}"
for a in "$@"; do
    case "${a}" in
    Dir::Etc::sourceparts=*) dir="${a#Dir::Etc::sourceparts=}" ;;
    esac
done
if [ -n "${dir:-}" ] && [ -d "${dir}" ]; then
    printf '%s\n' "${dir}" >"${STUB_DIR}"
    ls -1 "${dir}" >"${STUB_LINKS}"
fi
exit "${STUB_RC:-0}"
EOF
cat >"${BIN}/sudo" <<'EOF'
#!/bin/bash
[ "$1" = -n ] && exit 1
exec "$@"
EOF
chmod +x "${BIN}/apt-get" "${BIN}/sudo"

# shellcheck source=../lib/apt.sh
. "${ROOT}/ci/lib/apt.sh"
export APT_TRIES=2

ok() { printf 'ok   %s\n' "$*"; }
bad() { printf 'FAIL %s\n' "$*"; fails=$((fails + 1)); }

call()
{
    : >"${STUB_LOG}"
    : >"${STUB_LINKS}"
    : >"${STUB_DIR}"
    STUB_RC="$1" GITHUB_ACTIONS="$2" APT_SRC_DIR="${SRC}" \
        PATH="${BIN}:${PATH}" apt_sync >/dev/null 2>&1
    code=$?
}

want_rc()
{
    if [ "${code}" = "$2" ]; then
        ok "$1"
    else
        bad "$1（rc=${code}，期望 $2）"
    fi
}

check_links()
{
    local label="$1" file="$2" want="$3" got="no"

    grep -qx "${file}" "${STUB_LINKS}" && got="yes"
    if [ "${got}" = "${want}" ]; then
        ok "${label}"
    else
        bad "${label}（${file} 在场=${got}，期望 ${want}）"
    fi
}

call 0 true
want_rc "CI 上 update 成功" 0
check_links "CI 上保留发行版源" "ubuntu.sources" yes
check_links "CI 上隔离微软源" "microsoft-prod.list" no
if grep -q 'Dir::Etc::sourceparts=' "${STUB_LOG}"; then
    ok "update 使用临时 sourceparts"
else
    bad "update 未使用临时 sourceparts"
fi
last_dir="$(cat "${STUB_DIR}")"
if [ ! -d "${last_dir}" ]; then
    ok "临时 sourceparts 用后清理"
else
    bad "临时 sourceparts 残留: ${last_dir}"
fi

call 0 ""
want_rc "非 CI 上 update 成功" 0
check_links "非 CI 上保留发行版源" "ubuntu.sources" yes
check_links "非 CI 上不过滤微软源" "microsoft-prod.list" yes

call 100 true
want_rc "update 失败返回非零" 1
tries="$(wc -l <"${STUB_LOG}")"
if [ "${tries}" = "2" ]; then
    ok "失败后按 APT_TRIES 重试"
else
    bad "重试次数=${tries}，期望 2"
fi

if [ "${fails}" -eq 0 ]; then
    printf 'test_apt_sync: PASS\n'
    exit 0
fi
printf 'test_apt_sync: FAIL (%s)\n' "${fails}" >&2
exit 1
