#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/unit/test_tui_sys_audit.sh — TUI 直读面取证的判据回归
#
# 取证工具的实机分支要 root、要 strace、要一个在跑的 boot-tui，开发机上
# 都不成立；判据本体是「从 strace 日志里分类路径」，用夹具日志即可全量
# 覆盖。这里断言三类结论（pass／fail／empty）与四条参数分支，以及
# `/proc/self` 的单独计数——它出现时只记 self=N，不判负。
#
# 判据的对象是取证工具而不是门禁，故落在 unit/ 而非门禁同名夹具位。
#
# 用法: bash ci/tests/unit/test_tui_sys_audit.sh
# 退出码: 0 全部通过；1 有断言失败。
# ===========================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd -P)"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
fails=0

FX="${tmp}/fx"
TOOL="${FX}/ci/tools/tui_sys_audit.sh"
mkdir -p "${FX}/ci/tools" "${FX}/ci/lib"
cp "${ROOT}/ci/tools/tui_sys_audit.sh" "${TOOL}"
cp "${ROOT}/ci/lib/log.sh" "${FX}/ci/lib/log.sh"

ok() { printf 'ok   %s\n' "$*"; }
bad() { printf 'FAIL %s\n' "$*"; fails=$((fails + 1)); }

run()
{
    env -u GITHUB_OUTPUT -u GITHUB_ENV -u GITHUB_ACTIONS \
        bash "$@" 2>&1
}

expect()
{
    local name="$1" want="$2" got="$3" out="$4"

    if [ "${got}" != "${want}" ]; then
        bad "${name}（rc=${got}，期望 ${want}）"
        printf '%s\n' "${out}" >&2
        return 0
    fi
    ok "${name}"
}

has()
{
    local name="$1" needle="$2" out="$3"

    case "${out}" in
        *"${needle}"*) ok "${name}" ;;
        *) bad "${name}（缺 ${needle}）"; printf '%s\n' "${out}" >&2 ;;
    esac
}

out="$(run "${TOOL}" --help)"
expect "工具 --help 退出 0" 0 "$?" "${out}"

out="$(run "${TOOL}" --bogus)"
expect "工具未知参数退出 5" 5 "$?" "${out}"

out="$(run "${TOOL}" --from "${tmp}/absent")"
expect "工具 --from 不存在退出 5" 5 "$?" "${out}"

out="$(run "${TOOL}" --from /dev/null --seconds 0)"
expect "工具 --seconds 0 退出 5" 5 "$?" "${out}"

sys_bad="${tmp}/sys_bad.log"
cat > "${sys_bad}" <<'EOF'
openat(AT_FDCWD, "/usr/lib64/libc.so.6", O_RDONLY|O_CLOEXEC) = 3
openat(AT_FDCWD, "/usr/share/airymax/tui/layout.toml", O_RDONLY) = 4
openat(AT_FDCWD, "/run/airymax/contracts/status.json", O_RDONLY) = 5
readlink("/proc/self/exe", "/usr/bin/boot-tui", 4096) = 17
openat(AT_FDCWD, "/sys/class/absent", O_RDONLY) = -1 ENOENT (No such file or directory)
EOF
out="$(run "${TOOL}" --from "${sys_bad}")"
expect "/sys 直读（即使 open 失败）判负" 1 "$?" "${out}"
has "失败时打印读点" "violation path=/sys/class/absent" "${out}"

benign2="${tmp}/benign2.log"
cat > "${benign2}" <<'EOF'
openat(AT_FDCWD, "/usr/lib64/libc.so.6", O_RDONLY|O_CLOEXEC) = 3
readlink("/proc/self/exe", "/usr/bin/boot-tui", 4096) = 17
openat(AT_FDCWD, "/run/airymax/contracts/model.json", O_RDONLY) = 5
EOF
out="$(run "${TOOL}" --from "${benign2}")"
expect "契约日志退出 0" 0 "$?" "${out}"
has "通过时给出 opens 计数" "verdict=pass opens=3" "${out}"
has "自省路径单独计数" "self=1" "${out}"

proc_bad="${tmp}/proc.log"
cat > "${proc_bad}" <<'EOF'
openat(AT_FDCWD, "/proc/meminfo", O_RDONLY) = 3
EOF
out="$(run "${TOOL}" --from "${proc_bad}")"
expect "/proc 直读判负" 1 "$?" "${out}"
has "/proc 读点入列" "violation path=/proc/meminfo" "${out}"

empty="${tmp}/empty.log"
: > "${empty}"
out="$(run "${TOOL}" --from "${empty}")"
expect "空日志判负" 1 "$?" "${out}"
has "空日志单独结论" "verdict=empty" "${out}"

out="$(run "${TOOL}" --pid 999999 --seconds 1)"
expect "缺失进程退出 77" 77 "$?" "${out}"

if [ "${fails}" -ne 0 ]; then
    printf 'FAIL 共 %d 项\n' "${fails}"
    exit 1
fi
printf 'PASS test_tui_sys_audit\n'
