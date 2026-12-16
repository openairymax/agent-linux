#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/checks/path_contract.py — 契约消费面不直读系统节点
#
# 会话层读状态只有四个 `--json` 来源，这条约定在运行时由
# ci/tools/tui_sys_audit.sh 对着 strace 日志判；但运行时取证要 root、要
# 一台跑起来的机器，普通推送判不了。于是同一条约定需要一份静态判据：
# 只要消费面源码里出现 `/sys` 或 `/proc` 字面量，就说明有人绕过了契约。
#
# 哪些文件算「消费面」是本节唯一的口径：适配层（airy-adapters）、
# 意图层（intent）与引导 TUI 的状态面（status/frame/trace_view/net_view/
# input）。引导早期的会话选择不在内——那时还没有任何契约可读，
# console/active 与 /proc/cmdline 是引导自身必需的事实来源。
#
# 只扫字符串字面量，不扫注释：注释里写清「这里为什么不能读 /sys」是
# 好事，不该被判负。判据是出现即判负，不做路径白名单——白名单会让下一次
# 新增节点时默认放行。
#
# 用法: path_contract.py [--root DIR]
# 退出码: 0 无命中；1 有命中；5 用法或环境错误。
# ===========================================================================

from __future__ import annotations

import argparse
import re
import sys
from pathlib import Path

SURFACE = (
    "system/tui/crates/airy-adapters/src",
    "system/tui/crates/intent/src",
    "system/tui/crates/boot-tui/src/status.rs",
    "system/tui/crates/boot-tui/src/frame.rs",
    "system/tui/crates/boot-tui/src/trace_view.rs",
    "system/tui/crates/boot-tui/src/net_view.rs",
    "system/tui/crates/boot-tui/src/input",
)
NODES = ("/sys/", "/proc/")
LIT = re.compile(r'"([^"\\]*(?:\\.[^"\\]*)*)"')


def _under(path: Path) -> list[Path]:
    """目录取全部 .rs，单文件取自身，其余忽略。"""
    if path.is_dir():
        return sorted(path.rglob("*.rs"))
    return [path] if path.is_file() else []


def files(root: Path) -> list[Path]:
    return [p for item in SURFACE for p in _under(root / item)]


def _hits_line(no: int, line: str) -> list[tuple[int, str]]:
    code = line.split("//", 1)[0]
    return [(no, lit) for lit in LIT.findall(code)
            if any(node in lit for node in NODES)]


def hits(text: str) -> list[tuple[int, str]]:
    return [hit for no, line in enumerate(text.splitlines(), 1)
            for hit in _hits_line(no, line)]


def _scan_one(path: Path, root: Path) -> int:
    text = path.read_text(encoding="utf-8", errors="replace")
    rel = path.relative_to(root)
    found = hits(text)
    for no, lit in found:
        print(f"violation {rel}:{no}: {lit}")
    return len(found)


def scan(root: Path) -> int:
    return sum(_scan_one(path, root) for path in files(root))


def main(argv: list[str]) -> int:
    ap = argparse.ArgumentParser(add_help=True)
    ap.add_argument("--root", default=".")
    args = ap.parse_args(argv)
    root = Path(args.root).resolve()
    if not (root / "system/tui").is_dir():
        print(f"error: {root} 下没有 system/tui", file=sys.stderr)
        return 5
    total = scan(root)
    if total:
        print(f"verdict=fail hits={total}")
        return 1
    print(f"verdict=pass files={len(files(root))}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
