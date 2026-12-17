#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/checks/card_budget.py — 单卡行数预算对账（供 ci/gates/card-budget.sh 调用）
#
# 施工图纸把每张卡定为净新增 50 行，并要求「一张卡 = 一次提交」。本检查
# 从提交取增删行数，与本卡声明的行数比对：偏差超过容差，或越过单卡上限，
# 即判负。判定对象由调用方指定——只有作者知道哪一次提交是一张卡，所以
# 未给范围时按「不适用」收场，不拿历史提交冒充卡片。
#
# 合并提交与子模块指针不是卡片：前者把多条历史并成一条，后者改的是指针
# 而非文本；两者都跳过并留痕。二进制文件没有行数概念，同样不入账。
#
# 与 wp_scope.py 的分工：那边判「改动落在产出物内」，这边判「改动量在卡片
# 预算内」；两者都只读提交，不改工作树、不碰索引。
#
# 退出码: 0 全部在预算内；1 有越界；3 未指定判定对象或无可判提交；5 用法或环境错误。
# ===========================================================================

from __future__ import annotations

import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from lib.cli import parser
from lib.gitcmd import git

DECLARED = 50
CAP = 300
TOLERANCE = 20
SHORT = 7
NA = 3
EINVAL = 5


def revs(root: Path, opt) -> list[str] | None:
    """把 --range 或 --commit 展开成按时间正序的提交列表。"""
    if opt.range:
        text = git(root, "rev-list", "--reverse", opt.range)
        return None if text is None else text.split()
    text = git(root, "rev-parse", "--verify", f"{opt.commit}^{{commit}}")
    return None if text is None else [text.strip()]


def merging(root: Path, sha: str) -> bool:
    """两个以上父提交即合并提交；按合并的两侧分别计行会重复入账。"""
    text = git(root, "rev-list", "--parents", "-n", "1", sha) or ""
    return len(text.split()) > 2


def _is_gitlink(line: str) -> bool:
    meta, _, _ = line.partition("\t")
    return line.startswith(":") and "160000" in meta.split()[:2]


def pointers(root: Path, sha: str) -> set[str]:
    """本次提交里改动的子模块指针路径；mode 160000 是 gitlink 的判据。"""
    text = git(root, "show", "--pretty=format:", "--raw", "--no-renames", sha) or ""
    return {line.partition("\t")[2] for line in text.splitlines()
            if _is_gitlink(line)}


NUMSTAT = re.compile(r"^(\d+)\t(\d+)\t(.*)$")


def _count_line(pair: re.Match[str], skip: set[str]) -> tuple[int, int] | None:
    return None if pair.group(3) in skip else (int(pair.group(1)),
                                                int(pair.group(2)))


def _numstat_rows(text: str, skip: set[str]) -> list[tuple[int, int]]:
    """把 numstat 文本逐行解析成 (增, 删) 列表，跳过指针路径与非匹配行。"""
    rows: list[tuple[int, int]] = []
    for line in text.splitlines():
        hit = NUMSTAT.match(line)
        row = _count_line(hit, skip) if hit else None
        if row:
            rows.append(row)
    return rows


def delta(root: Path, sha: str) -> tuple[int, int] | None:
    """返回 (净新增行, 文本行数)；净新增为增行减删行，文本行数用于判空。"""
    text = git(root, "show", "--pretty=format:", "--numstat", "--no-renames", sha)
    if text is None:
        return None
    rows = _numstat_rows(text, pointers(root, sha))
    add = sum(row[0] for row in rows)
    dele = sum(row[1] for row in rows)
    return add - dele, add + dele


def judge(sha: str, net: int, opt) -> list[str]:
    """按声明行数与单卡上限判一条提交，返回全部越界理由。"""
    drift = abs(net - opt.declared) * 100
    pct = drift // opt.declared
    short = sha[:SHORT]
    checks = (
        (net > opt.cap,
         f"{short}: 净新增 {net} 行，超过单卡上限 {opt.cap} 行"),
        (drift > opt.declared * opt.tolerance,
         f"{short}: 净新增 {net} 行，偏离声明 {opt.declared} 行 {pct}%"),
    )
    return [msg for hit, msg in checks if hit]


def bounds(opt) -> int | None:
    """数值参数的边界；越界返回退出码，合法返回 None。"""
    if opt.declared <= 0 or opt.cap <= 0 or opt.tolerance < 0:
        print("card-budget: 声明行数、上限须为正，容差不得为负", file=sys.stderr)
        return EINVAL
    if opt.range and opt.commit:
        print("card-budget: --range 与 --commit 只能取一个", file=sys.stderr)
        return EINVAL
    return None


def opts():
    """命令行面；判定参数都有默认值，与判定逻辑分开。"""
    core = parser("card-budget",
                  "用法: card_budget.py [--root DIR] [--commit REV | --range A..B] "
                  "[--declared N] [--cap N] [--tolerance PCT]",
                  "单卡净新增行数与声明值的对账")
    core.add_argument("--root", type=Path, default=Path.cwd())
    core.add_argument("--commit", default="")
    core.add_argument("--range", default="")
    core.add_argument("--declared", type=int, default=DECLARED)
    core.add_argument("--cap", type=int, default=CAP)
    core.add_argument("--tolerance", type=int, default=TOLERANCE)
    return core.parse_args()


def scan(opt, shas: list[str]) -> tuple[int, int, list[str], int]:
    """逐条入卡判；返回 (判过, 跳过, 越界理由, 退出码)。"""
    judged = skipped = 0
    bad: list[str] = []
    for sha in shas:
        if merging(opt.root, sha):
            print(f"card-budget: {sha[:SHORT]} 合并提交，不入卡判")
            skipped += 1
            continue
        pair = delta(opt.root, sha)
        if pair is None:
            print(f"card-budget: 取不到改动行数: {sha[:SHORT]}", file=sys.stderr)
            return judged, skipped, bad, EINVAL
        net, lines = pair
        if lines == 0:
            print(f"card-budget: {sha[:SHORT]} 无文本改动，不入卡判")
            skipped += 1
            continue
        judged += 1
        print(f"card-budget: {sha[:SHORT]} 净新增 {net} 行（声明 {opt.declared}）")
        bad += judge(sha, net, opt)
    return judged, skipped, bad, 0


def report(judged: int, skipped: int, bad: list[str], err: int) -> int:
    """把逐条结论收成退出码；不适用与判负各有独立出口。"""
    if err:
        return err
    if judged == 0:
        print("card-budget: 范围内没有可判提交", file=sys.stderr)
        return NA
    for msg in bad:
        print(msg, file=sys.stderr)
    print(f"card-budget: 判 {judged} 个提交，跳过 {skipped} 个，判负 {len(bad)} 条")
    return int(bool(bad))


def _sources(opt) -> tuple[int, list[str]]:
    """把选项展开成提交列表；缺对象、取不到范围与空范围各有出口。"""
    label = opt.range or opt.commit
    if not label:
        print("card-budget: 未指定判定对象，逐卡判定由作者给出提交或范围",
              file=sys.stderr)
        return NA, []
    shas = revs(opt.root, opt)
    if shas is None:
        print(f"card-budget: 取不到提交范围: {label}", file=sys.stderr)
        return EINVAL, []
    if not shas:
        print(f"card-budget: 范围内没有提交: {opt.range}", file=sys.stderr)
        return NA, []
    return 0, shas


def main() -> int:
    opt = opts()
    bad_arg = bounds(opt)
    if bad_arg is not None:
        return bad_arg
    rc, shas = _sources(opt)
    if rc:
        return rc
    return report(*scan(opt, shas))


if __name__ == "__main__":
    sys.exit(main())
