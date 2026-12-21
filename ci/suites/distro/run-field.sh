#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# run-field.sh — 验收镜像内的 TUI 实机取证驱动
#
# 用法: /usr/lib/airymaxos/ci/run-field.sh
#   由 /etc/xdg/autostart/airymax-field.desktop 在会话内拉起，不需要参数。
#
# 对 0.0.5 出厂能力面的四格（probe-stale、render-slow、tty-small、
# display-zh）各开一个独立 pty 运行 boot-tui，从真实画面推出 observed，
# 调用唯一采集器 tools/tui_field_collect.sh 落成 .field，并把记录与逐格
# 剥离 ANSI 的原始帧分块写到标准输出与 stream 文件：每块一行
#   AIRYMAX-FIELD-CHUNK|<rid>|<seq>/<total>|<base64 片段>
# 一条记录常在数 KB，单行写串口会被 console 按行上限拆断，尾行丢掉前缀
# 后无法还原；分块后每块远低于该上限，接收端按 rid 重组并可精确定位缺块。
#
# 四格之后另取一次直读面证据（AC-A7 的运行时一半）：装 strace 的镜像上
# 再开一个 pty，把 boot-tui 放在 strace 下跑固定窗口，交 tools/tui_sys_audit.sh
# 判「TUI 自己有没有直读 /sys 或 /proc」。缺 strace 时只发一行 skip，不改变
# 四格的采集与判定——取证工具缺席是证据缺口，不是取证失败。
#
# 记录按「本机 + 本构建」幂等：同名 .field 已存在且 build/host 与本机
# 当前值一致时跳过；不一致说明是重装或换构建前留下的旧读数，先移入
# stale/ 保留原文件，再采本轮。用「文件存在」单独做跳过判据会把上一
# 个构建的取证冒充成本构建的结论。机器身份（os/build/arch/host/终端
# 尺寸）一律由采集器从本机读取，驱动不声明，也不转述。
#
# probe-stale 需要探针给出旧契约。产品镜像里的 airy-probe 是本版实现，
# 不会自发变旧；本格在 PATH 前面放一个只输出旧载荷的探针作为刺激，被
# 测的仍是镜像里的 boot-tui 与它渲染出的画面。
#
# 四格之前先等首启重活收尾。装机后第一次启动，kdump 没有现成映像，会
# 在会话已经起来的同时重建 initramfs（实测 aarch64 TCG 上 96 秒起、
# 581 秒收尾，其中 392–451 秒是解析可执行依赖的重段）。取证量的是
# 「机器静下来以后画面给了什么」，在这段窗口里采样只会量到一台被占满
# 的机器的抖动：同一轮里 probe-stale 用满 120 秒没等到状态面，而晚些
# 采的 display-zh 等到了。等待有界，超界照采并把 quiescent=0 写出来——
# 把「机器还在忙」当成「取证失败」会掩盖真实原因。
#
# 等待、每格耗时、以及探针格失败时的探针行原文都写进串口：
#   AIRYMAX-FIELD-WAIT busy=... waited=...
#   AIRYMAX-FIELD-READY waited=... quiescent=0|1
#   AIRYMAX-FIELD-CASE case=... result=... elapsed=...
# 卡住时只看串口就知道停在哪一步、等了多久、屏幕上原本写着什么。
#
# 采集窗口不是固定开销：首进程退出后画面已定，读完 pty 缓冲即收尾，不再
# 为同一帧空等满窗口。崩溃与卡住因此从耗时上就能分开——前者 elapsed 短，
# 后者用满窗口。
# ===========================================================================
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
COLLECT="${SELF_DIR}/tools/tui_field_collect.sh"
OUT="${AIRYMAX_FIELD_DIR:-/var/log/airymax/field}"
BOOT_ID=/proc/sys/kernel/random/boot_id

die()
{
    printf 'run-field: %s\n' "$*" >&2
    exit 1
}

finish()
{
    cat "${BOOT_ID}" >"${OUT}/done" 2>/dev/null || :
}

preflight()
{
    command -v python3 >/dev/null 2>&1 ||
        die "缺少 python3，无法创建 pty（包清单 distro/specs/airymaxos-system.spec:257）"
    command -v boot-tui >/dev/null 2>&1 ||
        die "缺少 boot-tui（包清单 distro/specs/airymaxos-system.spec:458）"
    [ -x "${COLLECT}" ] || die "缺少采集器: ${COLLECT}"
}

main()
{
    mkdir -p "${OUT}/raw" || die "无法创建 ${OUT}"
    # stream 只承载本轮记录：上一轮的 done 已被本轮覆盖，残留行会让转发
    # 把两次开机的事实混在一起。
    : >"${OUT}/stream" || die "无法重置 ${OUT}/stream"
    trap finish EXIT
    preflight
}

# Python 程序写在顶层：它是另一种语言，不是 shell 分支。放进函数会让
# while/if/except 关键字被当成 shell 判定点计入该函数的圈复杂度——度量只
# 剥离引号内字面量，不解析 heredoc 正文。
main "$@"
python3 - "${OUT}" "${COLLECT}" <<'PY'
import base64
import fcntl
import os
import pty
import re
import select
import shutil
import signal
import struct
import subprocess
import sys
import termios
import time

OUT, COLLECT = sys.argv[1], sys.argv[2]
ARCH = os.uname().machine
if ARCH == "arm64":
    ARCH = "aarch64"
CASES = ("probe-stale", "render-slow", "tty-small", "display-zh")
ANSI = re.compile(
    rb"\x1b\[[0-9;?]*[ -/]*[@-~]|\x1b\][^\x07]*(?:\x07|\x1b\\)|\x1b[@-_]")
CTRL = re.compile(rb"[\x00-\x08\x0b\x0c\x0e-\x1f]")
LIMIT = 8192
CHUNK = 512
# 首启重建 kdump 映像的进程名。等待有界：超过上限照采，只把 quiescent=0
# 与仍在忙的进程名写出来，读数是否可信由判据与现场记录一起看着办。
QUIET = ("dracut", "kdumpctl", "kexec")
QUIET_CAP = 420.0
QUIET_TICK = 10.0
# F5 重绘：停顿读端时持续送键，让绘制写满 pty 输出队列，帧时才会超限。
F5 = b"\x1b[15~"


def strip(data):
    return CTRL.sub(b"", ANSI.sub(b"", data)).decode("utf-8", "replace")


def store(path, data):
    dest = os.path.join(OUT, path)
    os.makedirs(os.path.dirname(dest), exist_ok=True)
    with open(dest, "wb") as fh:
        fh.write(data)


def emit(path, data):
    b64 = base64.b64encode(
        path.encode("ascii") + b"\n" + data).decode("ascii")
    rid = os.urandom(4).hex()
    total = (len(b64) + CHUNK - 1) // CHUNK
    with open(os.path.join(OUT, "stream"), "a", encoding="utf-8") as fh:
        for seq in range(total):
            piece = b64[seq * CHUNK:(seq + 1) * CHUNK]
            line = "AIRYMAX-FIELD-CHUNK|%s|%d/%d|%s" % (
                rid, seq + 1, total, piece)
            print(line, flush=True)
            fh.write(line + "\n")
            fh.flush()


def shim():
    dest = os.path.join(OUT, "probe-bin")
    os.makedirs(dest, exist_ok=True)
    path = os.path.join(dest, "airy-probe")
    with open(path, "w", encoding="utf-8") as fh:
        fh.write("#!/bin/sh\nprintf '%s\\n' '{\"state\":\"ok\",\"events\":[]}'\n")
    os.chmod(path, 0o755)
    return dest


def spawn(argv, cols, rows, env):
    """在独占 pty 上拉起一个会话首进程，返回 (pid, master, slave)。"""
    master, slave = pty.openpty()
    fcntl.ioctl(slave, termios.TIOCSWINSZ,
                struct.pack("HHHH", rows, cols, 0, 0))
    pid = os.fork()
    if pid == 0:
        try:
            os.close(master)
            os.setsid()
            fcntl.ioctl(slave, termios.TIOCSCTTY, 0)
            os.dup2(slave, 0)
            os.dup2(slave, 1)
            os.dup2(slave, 2)
            if slave > 2:
                os.close(slave)
            os.execvpe(argv[0], argv, env)
        finally:
            os._exit(127)
    return pid, master, slave


def launch(case, cols, rows):
    env = os.environ.copy()
    env["TERM"] = "linux"
    if case == "probe-stale":
        env["PATH"] = shim() + ":" + env.get("PATH", "/usr/bin:/bin")
    return spawn(["boot-tui"], cols, rows, env)


def reap(pid):
    """结束整个会话并回收首进程；子进程可能已自行退出。"""
    try:
        os.killpg(pid, signal.SIGTERM)
    except ProcessLookupError:
        pass
    try:
        os.waitpid(pid, 0)
    except ChildProcessError:
        pass


def exited(pid):
    """首进程是否已退出；退出后不会再有新画面。"""
    try:
        done, _ = os.waitpid(pid, os.WNOHANG)
    except ChildProcessError:
        return True
    return done == pid


def capture(case, cols, rows, need=(), total=120.0):
    pid, master, slave = launch(case, cols, rows)
    os.set_blocking(master, False)
    buf = bytearray()
    start = time.monotonic()
    storm = case == "render-slow"
    storm_end = start + 2.6
    settle_start = None
    gone = 0.0
    while time.monotonic() - start < total:
        if storm and time.monotonic() < storm_end:
            try:
                os.write(master, F5)
            except BlockingIOError:
                pass
            except OSError:
                break
            time.sleep(0.005)
            continue
        ready, _, _ = select.select([master], [], [], 0.05)
        if ready:
            try:
                chunk = os.read(master, 65536)
            except BlockingIOError:
                chunk = b""
            except OSError:
                break
            if not chunk:
                break
            buf += chunk
            if need and settle_start is None and all(m in strip(bytes(buf)) for m in need):
                settle_start = time.monotonic()
        elif gone == 0.0 and exited(pid):
            # 缓冲还要读完：先记下退出时刻，再给 0.3 秒排空 pty。
            gone = time.monotonic()
        elif gone > 0.0 and time.monotonic() - gone > 0.3:
            break
        if settle_start is not None and time.monotonic() - settle_start > 0.5:
            break
    for _ in range(20):
        try:
            os.write(master, b"q")
            break
        except BlockingIOError:
            time.sleep(0.05)
        except OSError:
            break
    time.sleep(0.3)
    reap(pid)
    return strip(bytes(buf)), slave


def probe_row(text):
    """画面上「探针」那一行的原文；返回空串说明这一行还没落屏。

    判失败时把这一行原样写进 observed：只写「探针行缺失或仍显示读数」
    无法区分「状态面还没到」与「到了但结论不同」，而这两种情况的处置
    完全不同——前者是采样窗口问题，后者是产品问题。
    """
    for line in text.splitlines():
        at = line.find("探针")
        if at >= 0:
            return line[at:].strip()[:120]
    return ""


def run_case(case):
    if case == "probe-stale":
        text, slave = capture(case, 85, 24, need=("契约载荷不合规",))
        row = probe_row(text)
        hit = "契约载荷不合规" in row
        seen = "探针=契约载荷不合规" if hit else \
            "探针行=%s" % (row or "缺（状态面未落屏）")
        return seen, "pass" if hit else "fail", slave, [text]
    if case == "render-slow":
        text, slave = capture(case, 85, 24, need=("render=slow",))
        hit = "render=slow" in text
        seen = "状态栏=render=slow" if hit else "状态栏未出现 render=slow"
        return seen, "pass" if hit else "fail", slave, [text]
    if case == "tty-small":
        low, _ = capture(case, 40, 10, need=("终端过小", "40×12"))
        fold, slave = capture(case, 40, 12, need=("q 退出",))
        a = "终端过小" in low and "40×12" in low
        b = "终端过小" not in fold and "q 退出" in fold
        hit = a and b
        seen = "40x10=单行提示并写明下限;40x12=折叠版面状态栏在屏" if hit \
            else "40x10 单行提示=%s;40x12 状态栏在屏=%s" % (a, b)
        return seen, "pass" if hit else "fail", slave, [low, fold]
    text, slave = capture(case, 85, 24,
                          need=("AirymaxOS 极境", "探针", "实时", "q 退出"))
    facts = (("标题", "AirymaxOS 极境"), ("探针", "探针"),
             ("实时", "实时"), ("页脚", "q 退出"))
    hit = all(word in text for _, word in facts)
    seen = ";".join(name + "=在屏" for name, word in facts if word in text)
    miss = [name for name, word in facts if word not in text]
    if miss:
        seen += ";" + ";".join(name + "=缺" for name in miss)
    return seen, "pass" if hit else "fail", slave, [text]


def collect(case, seen, result, slave, frames):
    frame = "\n---\n".join(frames).encode("utf-8")[:LIMIT]
    store("raw/" + ARCH + "-" + case + ".frame", frame)
    emit("raw/" + ARCH + "-" + case + ".frame", frame)
    env = os.environ.copy()
    env["TERM"] = "linux"
    env["AIRYMAX_HOST_ID"] = "acceptance-" + ARCH
    rc = subprocess.call(
        [COLLECT, "--out", OUT, "--case", case, "--observed", seen,
         "--result", result, "--note", "自动采集：验收剖面（虚拟设备）"],
        stdin=slave, env=env, close_fds=True)
    os.close(slave)
    if rc != 0:
        return
    with open(os.path.join(OUT, ARCH + "-" + case + ".field"), "rb") as fh:
        emit(ARCH + "-" + case + ".field", fh.read())


def field_value(path, key):
    try:
        with open(path, encoding="utf-8") as fh:
            for line in fh:
                if line.startswith(key + "="):
                    return line.split("=", 1)[1].strip()
    except OSError:
        pass
    return ""


def retire(path, old):
    dest = os.path.join(OUT, "stale")
    os.makedirs(dest, exist_ok=True)
    base = os.path.basename(path) + "." + \
        re.sub(r"[^A-Za-z0-9._+-]", "_", old or "unknown")
    target = os.path.join(dest, base)
    seq = 1
    while os.path.exists(target):
        target = os.path.join(dest, base + "." + str(seq))
        seq += 1
    os.replace(path, target)


def audit_trace():
    """取一次直读面证据：TUI 自身在固定窗口内有没有打开 /sys 或 /proc。"""
    tool = os.path.join(os.path.dirname(COLLECT), "tui_sys_audit.sh")
    log = os.path.join(OUT, "raw", ARCH + "-tui-syscalls.log")
    text = "AIRYMAX-TUI-AUDIT verdict=skip reason=no-strace"
    if shutil.which("strace") and os.path.exists(tool):
        os.makedirs(os.path.dirname(log), exist_ok=True)
        env = os.environ.copy()
        env["TERM"] = "linux"
        argv = ["strace", "-o", log, "-e",
                "trace=open,openat,openat2,readlink,readlinkat", "boot-tui"]
        pid, master, slave = spawn(argv, 85, 24, env)
        os.set_blocking(master, False)
        end = time.monotonic() + 3.0
        while time.monotonic() < end:
            ready, _, _ = select.select([master], [], [], 0.05)
            if ready:
                try:
                    os.read(master, 65536)
                except OSError:
                    break
        reap(pid)
        for fd in (master, slave):
            try:
                os.close(fd)
            except OSError:
                pass
        res = subprocess.run([tool, "--from", log],
                             capture_output=True, text=True, timeout=30)
        lines = [ln for ln in res.stdout.splitlines()
                 if ln.startswith("AIRYMAX-")]
        text = "\n".join(lines) or (
            "AIRYMAX-TUI-AUDIT verdict=empty reason=no-verdict rc=%d"
            % res.returncode)
    blob = (text + "\n").encode()
    store("raw/" + ARCH + "-syscalls.audit", blob)
    emit("raw/" + ARCH + "-syscalls.audit", blob)


def comm_of(pid):
    try:
        with open("/proc/" + pid + "/comm", encoding="utf-8") as fh:
            return fh.read().strip()
    except OSError:
        return ""


def busy():
    """仍在跑首启重活的进程名；空集合表示机器已静止。

    只认这三个名字：它们是首启重建 kdump 映像的整条链（kdumpctl 触发、
    dracut 干活、kexec 装载）。按 CPU 占用率判忙会把正常开机抖动也算
    进来，判据就随负载漂移了。
    """
    names = set()
    for pid in os.listdir("/proc"):
        if pid.isdigit():
            name = comm_of(pid)
            if name in QUIET:
                names.add(name)
    return sorted(names)


def say_ready(waited, names):
    """收尾一行：静止与超界都只在这里写，读法一致。"""
    if names:
        print("AIRYMAX-FIELD-READY waited=%d quiescent=0 busy=%s" % (
            waited, ",".join(names)), flush=True)
        return
    print("AIRYMAX-FIELD-READY waited=%d quiescent=1" % waited, flush=True)


def await_quiet():
    """等首启重活收尾再采样；窗口有界，超界照采并留下事实。"""
    start = time.monotonic()
    names = busy()
    while names and time.monotonic() - start < QUIET_CAP:
        print("AIRYMAX-FIELD-WAIT busy=%s waited=%d" % (
            ",".join(names), int(time.monotonic() - start)), flush=True)
        time.sleep(QUIET_TICK)
        names = busy()
    say_ready(int(time.monotonic() - start), names)


def done_before(case, stamp, host):
    """本机本构建是否已有记录；旧构建的记录先挪进 stale 再重采。"""
    dest = os.path.join(OUT, ARCH + "-" + case + ".field")
    if not os.path.exists(dest):
        return False
    if field_value(dest, "build") == stamp and \
            field_value(dest, "host") == host:
        print("run-field: 本机本构建已有记录，跳过 " + case, file=sys.stderr)
        return True
    retire(dest, field_value(dest, "build"))
    print("run-field: 旧构建记录移入 stale 后重采 " + case, file=sys.stderr)
    return False


def main():
    stamp = field_value("/etc/airymaxos-build", "BUILD_ID")
    host = "acceptance-" + ARCH
    await_quiet()
    for case in CASES:
        if done_before(case, stamp, host):
            continue
        start = time.monotonic()
        seen, result, slave, frames = run_case(case)
        print("AIRYMAX-FIELD-CASE case=%s result=%s elapsed=%d" % (
            case, result, int(time.monotonic() - start)), flush=True)
        collect(case, seen, result, slave, frames)
    audit_trace()


main()
PY
