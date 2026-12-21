#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/lib/scan_src.py — 源码遍历与扫描根的共用实现
#
# 遍历口径原先在 ci/checks/name_lint.py、ci/checks/quality_metrics.py 里各写了一份，V-06 的
# 零桩与死代码扫描如果照抄就是第三、第四份：四处都跳过 vendor/ 与 target/，
# 四处都要处理相对根，改一处必然漏改三处。这里收成一份。
#
# 两套跳过集不是冗余，口径本就不同：
#   SKIP 度量口径：tests/ 与 fixture(s)/ 里的函数名、复杂度由被测语义决定，
#        按产品标准要求只会逼人改写断言；
#   DEEP 扫描口径：零桩与死代码必须看进 tests/——`unreachable!` 的放行边界
#        正是 tests/ 目录与 `#[cfg(test)]` 模块，引用计数也要算上测试里的使用。
#
# 生成产物另按文件头判定（skip_gen）：SDK 绑定由生成器从 SSoT 派生，函数名
# 与分支形状由契约决定，按手写标准要求只会逼人改生成器或契约。判定读文件头，
# 不按路径猜——生成产物可以签入任何目录，路径规则迟早与生成器分叉。
#
# 用法: import scan_src; scan_src.sources(base, suffix, skip, skip_gen)
#
# Author: Liren Wang <wangliren@spharx.cn>
# Version: 0.0.5
# ===========================================================================

from __future__ import annotations

import re
import sys
from pathlib import Path

SKIP = frozenset(("tests", "fixture", "fixtures", "vendor", "target",
                  "__pycache__", ".git", "node_modules"))
DEEP = frozenset(("vendor", "target", "__pycache__", ".git", "node_modules"))
SUFFIX = (".sh", ".py", ".rs")
# C/C++/汇编源码面单独成一个常量，供需要的门禁并入自己的取文件面：默认面
# 不能扩大——no_stub 与 dead_code 按 rust 的语法假设解析，把 C 塞进默认面会
# 让它们拿 `unreachable!`、`#[cfg(test)]` 的口径去扫 C，判出一堆假红。
C_SUFFIX = (".c", ".h", ".cc", ".cpp", ".hpp", ".S")
GEN_RE = re.compile(r"^\s*(?:#|//|/\*|\*|;|--)?\s*(?:@generated\b|DO NOT EDIT\b)")
GEN_HEAD = 8


def generated(path: Path) -> bool:
    """生成产物：前几行的注释横幅自述 `@generated`（生成器带出的标记）。

    只认行首横幅，不在全文找关键字：本仓在注释与测试夹具里讨论这个标记，
    全文匹配会把判定器自己和它的回归一起判成生成产物。
    """
    try:
        with path.open(encoding="utf-8", errors="replace") as fp:
            head = [next(fp, "") for _ in range(GEN_HEAD)]
    except OSError:
        return False
    return any(GEN_RE.match(raw) for raw in head)


def _asset(ent: Path, suffix: tuple[str, ...], skip_gen: bool) -> bool:
    """目录项是否为待扫描的源文件；生成产物只在度量口径下跳过。"""
    if ent.suffix not in suffix or not ent.is_file():
        return False
    return not (skip_gen and generated(ent))


def sources(base: Path, suffix: tuple[str, ...] = SUFFIX,
            skip: frozenset[str] = SKIP, skip_gen: bool = False):
    """先剪枝再收集：子仓的 tests 整棵子树不必走进去再过滤。

    skip_gen 只给度量类门禁打开；头文件门禁仍要检查生成产物的 SPDX 头。
    """
    stack = [Path(base)]
    while stack:
        for ent in sorted(stack.pop().iterdir()):
            if not _push_dirs(stack, ent, skip) \
                    and _asset(ent, suffix, skip_gen):
                yield ent


def _push_dirs(stack, ent, skip):
    if not ent.is_dir():
        return False
    if ent.name not in skip:
        stack.append(ent)
    return True


def bases(argv: list[str], root: Path,
          default: tuple[str, ...]) -> tuple[list[Path], int]:
    """解析扫描根并返回 (有效根, 错误数)；相对路径按仓库根解析。

    根不存在按错误计而不是跳过：参数写错却拿到绿灯，比多一行报错更坏。
    """
    got: list[Path] = []
    bad = 0
    for name in argv or list(default):
        base = Path(name)
        if not base.is_absolute():
            base = root / name
        if not base.exists():
            print(f"error: 根不存在: {name}", file=sys.stderr)
            bad += 1
            continue
        got.append(base)
    return got, bad
