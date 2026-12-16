#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/test_session_switch.sh — session-switch 门禁回归夹具
#
# 钉住的判据（S-1…S-9 用假 BIN/假 systemd 工具在用户命名空间内隔离驱动）：
#   正向：9 条用例全部 ok——幂等不动 boot-tui、GUI 切换增就绪标记且前台
#         等于 loginctl 取到的 tty、TUI 恢复 tpgid、注销回落有 reason=logout、
#         持锁双入口均 rc=3 state=busy 且不改状态页、故障注入回滚 desired=tui
#         并留下 switch=failed:、非法参数 rc=2 零单元动作、非 root 授权切换、
#         删目录后自建 755 root 的 /run/airymaxos/session。
#   负向：非 root 退 5「需要 root」；缺 /usr/bin/airy-session-mode 退 5；
#         fgconsole 与 tty 不一致时 S-2 判负并汇总退 1。
#
# 用法: bash ci/tests/test_session_switch.sh
# 退出码: 0 全部通过；1 有断言失败。
# ===========================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
STUB="${tmp}/stub"
LOG="${tmp}/calls.log"
fails=0

mkdir -p "${STUB}" "${tmp}/idnonroot" "${tmp}/work"
cat >"${tmp}/idnonroot/id" <<'EOF'
#!/usr/bin/env bash
[ "${1:-}" = "-u" ] && { echo 1000; exit 0; }
exec /usr/bin/id "$@"
EOF
cat >"${STUB}/systemctl" <<'EOF'
#!/usr/bin/env bash
printf 'systemctl %s\n' "$*" >>"${STUB_LOG}"
case "${1:-}" in
    is-active)
        unit="${@: -1}"
        if [ "${unit}" = "boot-tui.service" ] &&
           [ "$(cat "${STUB_DIR}/mode" 2>/dev/null)" = "tui" ]; then
            exit 0
        fi
        exit 3
        ;;
    reset-failed) exit 0 ;;
    show)
        case "$*" in
        *ActiveEnterTimestamp*)
            echo "ActiveEnterTimestamp=Mon 2026-01-01 00:00:00 UTC" ;;
        *MainPID*) echo 4242 ;;
        *) exit 1 ;;
        esac
        ;;
    *) exit 1 ;;
esac
EOF
cat >"${STUB}/journalctl" <<'EOF'
#!/usr/bin/env bash
unit=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        -u) unit="$2"; shift 2 ;;
        *) shift ;;
    esac
done
[ -n "${unit}" ] || exit 0
f="${STUB_STATE}/journal/${unit}"
[ -f "${f}" ] && cat "${f}"
exit 0
EOF
cat >"${STUB}/loginctl" <<'EOF'
#!/usr/bin/env bash
printf 'loginctl %s\n' "$*" >>"${STUB_LOG}"
case "${1:-}" in
    list-sessions) echo "42 1000 amuser seat0 tty1 active" ;;
    terminate-session)
        mkdir -p "${STUB_STATE}/journal" "${STUB_DIR}"
        printf 'tui\n' >"${STUB_DIR}/mode"
        printf 'tui\n' >"${STUB_DIR}/desired"
        printf 'AIRYMAX-SESSION-MODE reason=logout\n' \
            >>"${STUB_STATE}/journal/airy-session-switch@tui.service"
        ;;
esac
exit 0
EOF
cat >"${STUB}/fgconsole" <<'EOF'
#!/usr/bin/env bash
if [ "${STUB_BAD_FG:-0}" = "1" ]; then
    echo 2
else
    echo 1
fi
EOF
cat >"${STUB}/ps" <<'EOF'
#!/usr/bin/env bash
pid=1
while [ "$#" -gt 0 ]; do
    case "$1" in
        -p) pid="$2"; shift 2 ;;
        *) shift ;;
    esac
done
echo "${pid}"
EOF
cat >"${STUB}/runuser" <<'EOF'
#!/usr/bin/env bash
printf 'runuser %s\n' "$*" >>"${STUB_LOG}"
while [ "$#" -gt 0 ]; do
    case "$1" in
        -u) shift 2 ;;
        --) shift; break ;;
        *) break ;;
    esac
done
exec "$@"
EOF
cat >"${STUB}/stat" <<'EOF'
#!/usr/bin/env bash
if [ "${1:-}" = "-c" ] && [ "${2:-}" = "%a %U" ]; then
    target="${@: -1}"
    [ -d "${target}" ] || exit 1
    echo "755 root"
    exit 0
fi
exec /usr/bin/stat "$@"
EOF
cat >"${STUB}/sleep" <<'EOF'
#!/usr/bin/env bash
if [ "${1:-0}" -ge 60 ] 2>/dev/null; then
    exec /usr/bin/sleep "$1"
fi
exit 0
EOF
chmod +x "${STUB}"/* "${tmp}/idnonroot/id"

cat >"${tmp}/airy-session-mode" <<'EOF'
#!/usr/bin/env bash
DIR="${STUB_DIR:-/run/airymaxos/session}"
STATE="${STUB_STATE}"
J="${STATE}/journal"
mkdir -p "${J}" "${DIR}"
chmod 755 "${DIR}"

if [ "${1:-}" = "--switch" ]; then
    arg="${2:-}"
else
    arg="${1:-}"
fi
case "${arg}" in
    tui|gui) ;;
    *) exit 2 ;;
esac

if [ -f "${DIR}/.switching" ]; then
    holder="$(cat "${DIR}/.switching" 2>/dev/null || true)"
    if [ -n "${holder}" ] && [ -d "/proc/${holder}" ]; then
        echo "state=busy"
        exit 3
    fi
fi

if [ "${arg}" = "gui" ] &&
   grep -q 'xserver-command=/bin/false' \
       /etc/lightdm/lightdm.conf.d/50-airymax.conf 2>/dev/null; then
    echo "switch=failed: injected" >>"${J}/airy-session-switch@gui.service"
    printf 'tui\n' >"${DIR}/mode"
    printf 'tui\n' >"${DIR}/desired"
    exit 1
fi

printf '%s\n' "${arg}" >"${DIR}/mode"
printf '%s\n' "${arg}" >"${DIR}/desired"
if [ "${arg}" = "gui" ]; then
    echo "AIRYMAX-SESSION-MODE switch=gui" \
        >>"${J}/airy-session-switch@gui.service"
    echo "AIRYMAX-DESKTOP-READY ready" >>"${J}/airymax-desktop-ready.service"
else
    echo "AIRYMAX-SESSION-MODE switch=tui" \
        >>"${J}/airy-session-switch@tui.service"
fi
exit 0
EOF
chmod +x "${tmp}/airy-session-mode"

export STUB_LOG="${LOG}" STUB_DIR="/run/airymaxos/session"
export PATH="${STUB}:/usr/bin:/bin"

ok() { printf 'ok   %s\n' "$*"; }
bad() { printf 'FAIL %s\n' "$*"; fails=$((fails + 1)); }

mkns()
{
    local n="$1"
    mkdir -p "${n}/bin_u" "${n}/bin_w" "${n}/etc_u" "${n}/etc_w" \
        "${n}/run" "${n}/fx/ci/gates" "${n}/fx/ci/lib"
    cp "${ROOT}/ci/gates/session-switch.sh" "${n}/fx/ci/gates/"
    cp "${ROOT}/ci/lib/log.sh" "${n}/fx/ci/lib/"
    cp "${tmp}/airy-session-mode" "${n}/airy-session-mode"
}

# 在独立挂载命名空间内取得 root 能力：优先无特权用户命名空间，
# 宿主禁用 unprivileged userns 时回退到免密 sudo 的挂载命名空间。
ns_unshare()
{
    if unshare -rm true 2>/dev/null; then
        unshare -rm "$@"
        return
    fi
    if command -v sudo >/dev/null 2>&1 && sudo -n true 2>/dev/null; then
        sudo -n env "PATH=${PATH}" "STUB_LOG=${STUB_LOG:-}" \
            "STUB_DIR=${STUB_DIR:-}" "STUB_STATE=${STUB_STATE:-}" \
            "TMPDIR=${TMPDIR:-}" "STUB_BAD_FG=${STUB_BAD_FG:-0}" \
            unshare -m "$@"
        return
    fi
    echo "session-switch 夹具需要用户命名空间或免密 sudo" >&2
    return 5
}

# 在独立命名空间内：overlay /usr/bin 注入假 BIN，overlay /etc 注入
# 假 lightdm 配置，bind 假 /run；真实宿主目录不受影响。
ns_run()
{
    local n="$1" withbin="$2"
    ns_unshare bash -c '
        set -e
        mount -t overlay overlay \
            -o "lowerdir=/usr/bin,upperdir=$1/bin_u,workdir=$1/bin_w" /usr/bin
        mount -t overlay overlay \
            -o "lowerdir=/etc,upperdir=$1/etc_u,workdir=$1/etc_w" /etc
        mount --bind "$1/run" /run
        if [ "$2" = yes ]; then
            cp "$1/airy-session-mode" /usr/bin/airy-session-mode
            chmod +x /usr/bin/airy-session-mode
        fi
        mkdir -p /etc/lightdm/lightdm.conf.d
        printf "xserver-command=/usr/bin/Xorg\n" \
            > /etc/lightdm/lightdm.conf.d/50-airymax.conf
        bash "$1/fx/ci/gates/session-switch.sh"
    ' _ "${n}" "${withbin}"
}

# 负向：非 root 前置
out="$(PATH="${tmp}/idnonroot:${PATH}" bash \
    "${ROOT}/ci/gates/session-switch.sh" 2>&1)"; rc=$?
if [ "${rc}" -eq 5 ] && case "${out}" in *"需要 root"*) true ;; *)
    false ;; esac; then
    ok "非 root 退 5"
else
    bad "非 root 前置不符（rc=${rc}）: ${out}"
fi

# 负向：缺 BIN 前置
mkns "${tmp}/ns_miss"
out="$(ns_run "${tmp}/ns_miss" no 2>&1)"; rc=$?
if [ "${rc}" -eq 5 ] && case "${out}" in
    *"缺 /usr/bin/airy-session-mode"*) true ;; *) false ;; esac; then
    ok "缺 BIN 退 5"
else
    bad "缺 BIN 前置不符（rc=${rc}）: ${out}"
fi

# 正向：S-1…S-9 全绿
mkns "${tmp}/ns_pos"
mkdir -p "${tmp}/state_pos/journal"
export STUB_STATE="${tmp}/state_pos" TMPDIR="${tmp}/work"
out="$(ns_run "${tmp}/ns_pos" yes 2>&1)"; rc=$?
if [ "${rc}" -eq 0 ] && case "${out}" in
    *"session-switch: 全部通过"*) true ;; *) false ;; esac; then
    ok "正向退 0 且全部通过"
else
    bad "正向失败（rc=${rc}）"
    printf '%s\n' "${out}" >&2
fi
oks="$(printf '%s\n' "${out}" | grep -c 'S-[1-9] .*: ok' || true)"
[ "${oks}" = "9" ] && ok "9 条用例逐条 ok" || bad "ok 行数=${oks}"

# 负向：fgconsole 与 logseat tty 不一致时判负退 1
mkns "${tmp}/ns_bad"
mkdir -p "${tmp}/state_bad/journal"
export STUB_STATE="${tmp}/state_bad" STUB_BAD_FG=1
out="$(ns_run "${tmp}/ns_bad" yes 2>&1)"; rc=$?
unset STUB_BAD_FG || true
if [ "${rc}" -eq 1 ] && case "${out}" in
    *"S-2 TUI转GUI: FAIL"*"条判据失败"*) true ;; *) false ;; esac; then
    ok "fg 不一致时 S-2 判负并汇总退 1"
else
    bad "判负路径不符（rc=${rc}）"
    printf '%s\n' "${out}" >&2
fi

if [ "${fails}" -ne 0 ]; then
    printf 'test_session_switch: %d 项失败\n' "${fails}"
    exit 1
fi
printf 'test_session_switch: 全部通过\n'
