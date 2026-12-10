#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# AirymaxOS CI 共享设施：git 调用包装
#
# 多个检查器都要在仓库或子模块里取一条 git 命令的输出，并区分「命令执行失败」
# 与「结果为空」。三处各写一份时，异常元组与返回值语义很容易漂移，判据随之
# 在不同门禁上给出不同结论。这里收敛成唯一实现：调用方只决定失败时落哪个
# 退出码，不再各自处理异常。
#
# 用法: from lib.gitcmd import git
#       text = git(root, "diff", "--name-only", "A..B")   # 失败为 None
#
# Copyright (c) 2025-2026 SPHARX Ltd. All Rights Reserved.
import subprocess
from pathlib import Path


def git(root: Path, *args: str) -> str | None:
    """执行 `git -C root <args>`；成功返回 stdout，失败返回 None。"""
    try:
        done = subprocess.run(("git", "-C", str(root)) + args, check=True,
                              capture_output=True, text=True)
    except (OSError, subprocess.CalledProcessError):
        return None
    return done.stdout
