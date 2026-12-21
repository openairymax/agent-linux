#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/checks/kernel_scope.py — kernel/ 改动范围与 CONFIG_ 新增的双断言（AC-A5）
#
# AC-A5 要求 0.0.5 的 kernel/ 改动只出现在 K-01／K-02 声明的文件集内，且
# Kconfig 里无新增 CONFIG_*。此前这条判据只写在任务方案里，评审靠手工 diff
# 审计；手工审计不可重复，也无法在 CI 里留下证据，因此落成本检查器。
#
# 白名单为什么含授权集：
#   K-01／K-02 的卡片文件集是「本版任务声明会碰的 kernel/ 路径」。但
#   §17.24.9 另行裁定了 ARL-H 显示启用修复（4 个文件），§17.24.8 判定修正 1
#   追加 intel_pch.c。这些改动不属于任何卡片，却已被任务方案逐文件授权。
#   若白名单只收卡片集，本门禁会把已授权的修复判成越界；若直接放行 i915/
#   整片目录，又会把未授权改动一起放过。故拆成 allow（卡片）与 grant
#   （逐文件 + 出处）两张表，命中哪张在汇总行里分开计数。
#
# 退出码 3 的语义：基线提交在子模块里不可达（浅克隆、历史被裁剪）或子模块
# 根本没检出时，本判据无从比较。「不适用」不是通过——退 3 并打印原因，调用
# 方必须把它与 0 区分对待。
#
# `--fetch` 给云端检出用：子模块按深度 1 取，基线随内核推进落到更深处就会
# 不可达，判据随即退 3。门禁本身不发网络请求（本地树有完整历史，也不该为
# 一次判定去连远端），故补取只在显式给 `--fetch` 时发生，且只补基线那一个
# 提交——内核树的全量历史以 GB 计，加深整条检出比补一跳贵得多。补取失败仍
# 退 3，不把「取不到」当成「合规」。
#
# 用法: python3 ci/checks/kernel_scope.py [--kernel DIR] [--base REF] [--policy FILE] [--root DIR] [--fetch]
# 退出码: 0 全部合规；1 有越界文件或新增 CONFIG_*；3 子模块或基线不可达；
#         5 参数、策略文件或仓库不满足。
#
# Author: Liren Wang <wangliren@spharx.cn>
# Version: 0.0.5
# ===========================================================================
from __future__ import annotations

import re
import sys
import tomllib
from functools import partial
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from lib.cli import parser
from lib.gitcmd import git

ROOT = Path(__file__).resolve().parents[2]
POLICY = Path("ci") / "policy" / "kernel-scope.toml"
REV = re.compile(r"^(?!.*\.\.)[0-9A-Za-z][0-9A-Za-z._/-]*$")
CONFIG = re.compile(r"^\+CONFIG_")


def hit(path: str, pat: str) -> bool:
    """单个路径是否落在白名单内：精确文件或目录前缀。"""
    return path.startswith(pat) if pat.endswith("/") else path == pat


def strip(pat: str) -> str:
    """剥掉卡片里的 `kernel/` 前缀；diff 给的是子模块内相对路径。"""
    return pat[len("kernel/"):] if pat.startswith("kernel/") else pat


def need(cond: bool, msg: str) -> None:
    """条件不成立即抛 ValueError，把校验写成平铺的断言。"""
    if not cond:
        raise ValueError(msg)


def legal(base) -> bool:
    """基线是否是可以直接交给 git 的单条引用。"""
    return isinstance(base, str) and REV.match(base) is not None


def _grant(item) -> dict:
    need(isinstance(item, dict), "grant 每项须为表")
    need(isinstance(item.get("path"), str), "grant 每项须含 path")
    need(isinstance(item.get("source"), str), "grant 每项须含 source")
    return {"path": strip(item["path"]), "source": item["source"]}


def grants(items) -> list[dict]:
    """校验授权表：每项必须带 path 与出处。"""
    need(isinstance(items, list), "grant 须为表数组")
    return [_grant(item) for item in items]


def read(path: Path) -> dict:
    """读策略文件并校验结构；不合法时抛 ValueError。"""
    data = tomllib.loads(path.read_text(encoding="utf-8"))
    need(data.get("schema") == 1, "schema 须为 1")
    need(legal(data.get("base")), "base 须为单条提交引用")
    allow = data.get("allow")
    need(isinstance(allow, list) and allow, "allow 须为非空数组")
    return {
        "base": data["base"],
        "allow": [strip(pat) for pat in allow],
        "grant": grants(data.get("grant")),
    }


def policy_of(opt) -> tuple[dict | None, int]:
    """读策略；缺失或不可解析时表为 None，由调用点退 5。"""
    path = opt.policy or opt.root / POLICY
    if not path.is_file():
        return None, fail(f"策略文件不存在: {path}", 5)
    try:
        table = read(path)
    except (OSError, ValueError) as exc:
        return None, fail(f"策略文件不可解析: {path}: {exc}", 5)
    return table, 0


def fetch_base(kernel: Path, base: str) -> bool:
    """按 SHA 补取基线这一个提交；成功返回 True。

    浅克隆里 `cat-file` 失败并不代表提交不存在，只代表它没被取下来。
    """
    return git(kernel, "fetch", "--quiet", "--depth=1", "origin", base) is not None


def has(kernel: Path, base: str) -> bool:
    """基线提交在当前树里是否可达。"""
    return git(kernel, "cat-file", "-e", f"{base}^{{commit}}") is not None


def diff(kernel: Path, base: str) -> list[str] | None:
    """基线到 HEAD 的改动文件；范围不可读返回 None。"""
    text = git(kernel, "diff", "--name-only", "--no-renames", f"{base}..HEAD")
    return None if text is None else [line.strip() for line in text.splitlines()
                                      if line.strip()]


def configs(kernel: Path, base: str) -> list[str] | None:
    """Kconfig 文件里新增的 CONFIG_* 行。

    只看 `Kconfig*`：`.kunitconfig` 一类的测试配置片段是在**选择**既有符号，
    并不新增开关。把它算进判据，会把「给 KUnit 打开一个早已存在的选项」判成
    「新增配置开关」，而那正是本版铁律②要拦的东西的反面——铁律禁的是往
    Kconfig 里加开关来分叉实现。
    """
    text = git(kernel, "diff", "--no-renames", f"{base}..HEAD")
    if text is None:
        return None
    out: list[str] = []
    here = False
    for line in text.splitlines():
        if line.startswith("+++ "):
            here = Path(line[4:].strip()).name.startswith("Kconfig")
        elif here:
            out.extend(filter(CONFIG.match, (line,)))
    return out


def _kind(path: str, allow: list[str], paths: list[str]) -> str:
    if any(map(partial(hit, path), allow)):
        return "allow"
    if any(map(partial(hit, path), paths)):
        return "grant"
    return ""


def judge(files: list[str], allow: list[str], grant: list[dict]) -> tuple[list[str], int, int]:
    """逐文件归类；返回 (越界明细, 允许集命中数, 授权集命中数)。"""
    paths = [item["path"] for item in grant]
    kinds = [_kind(path, allow, paths) for path in files]
    bad = [f"{path}（命中: 无）" for path, kind in zip(files, kinds) if not kind]
    return bad, kinds.count("allow"), kinds.count("grant")


def fail(msg: str, code: int) -> int:
    """打印原因并回传退出码。"""
    print(msg, file=sys.stderr)
    return code


def parse(argv: list[str]):
    """参数面：内核目录、基线、策略文件与仓库根。"""
    ap = parser(
        "ci/checks/kernel_scope.py",
        "用法: ci/checks/kernel_scope.py [--kernel DIR] [--base REF] "
        "[--policy FILE] [--root DIR] [--fetch]",
        "kernel/ 改动范围与 CONFIG_ 新增的双断言。")
    ap.add_argument("--kernel", type=Path)
    ap.add_argument("--base")
    ap.add_argument("--policy", type=Path)
    ap.add_argument("--root", type=Path, default=ROOT)
    ap.add_argument("--fetch", action="store_true",
                    help="基线不可达时按 SHA 从子模块 origin 补取")
    return ap.parse_args(argv)


def tree_of(opt) -> Path:
    """内核子模块目录，相对路径按仓库根展开。"""
    kernel = opt.kernel or Path("kernel")
    return kernel if kernel.is_absolute() else opt.root / kernel


def checked(kernel: Path) -> bool:
    """该目录确实以 git 仓库形式检出。"""
    return kernel.is_dir() and git(kernel, "rev-parse", "--git-dir") is not None


def _reach(kernel: Path, base: str, fetch: bool) -> bool:
    return has(kernel, base) or (fetch and fetch_base(kernel, base)
                                 and has(kernel, base))


def base_of(opt, kernel: Path, table: dict) -> tuple[str | None, int]:
    """基线引用；不可达且补取失败时按不适用返回 (None, 3)。"""
    base = opt.base or table["base"]
    if not legal(base):
        return None, fail(f"kernel-scope: 基线不是合法引用: {base}", 5)
    if not _reach(kernel, base, opt.fetch):
        return None, fail(f"kernel-scope: 基线提交不可达: {base}，不适用", 3)
    return base, 0


def ctx(opt):
    """解析出 (内核目录, 基线, 策略表)；前置条件不成立时返回 (None, 退出码)。"""
    table, code = policy_of(opt)
    if table is None:
        return None, code
    kernel = tree_of(opt)
    if not checked(kernel):
        return None, fail(f"kernel-scope: 子模块未检出: {kernel}，不适用", 3)
    base, code = base_of(opt, kernel, table)
    if base is None:
        return None, code
    return (kernel, base, table), 0


def audit(kernel: Path, base: str, table: dict) -> int:
    """取 diff、归类、打印明细并给出退出码。"""
    files = diff(kernel, base)
    adds = configs(kernel, base)
    if files is None or adds is None:
        return fail(f"kernel-scope: 无法读取 {base}..HEAD 的 diff", 5)
    bad, nallow, ngrant = judge(files, table["allow"], table["grant"])
    for line in bad:
        print(f"kernel-scope: 越界 {line}", file=sys.stderr)
    for line in adds:
        print(f"kernel-scope: 新增 CONFIG_ {line[1:]}", file=sys.stderr)
    print(f"kernel-scope: {len(files)} 个改动文件，允许集命中 {nallow}，"
          f"授权集命中 {ngrant}，新增 CONFIG_ {len(adds)}，越界 {len(bad)}")
    return int(any((bad, adds)))


def main(argv: list[str]) -> int:
    got, code = ctx(parse(argv))
    return code if got is None else audit(*got)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
