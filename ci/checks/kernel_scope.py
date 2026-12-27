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
# 上游同步豁免：窗口内抬 Linux 稳定基线时，上游 6.6.x→6.6.y 的改动会以数千
# 个文件出现在 base..HEAD 里，而那些改动既非 Airymax 所为，也不该逐文件写进
# grant。策略文件用 `upstream_prev` 与 `upstream` 记上一轮与本轮的上游基线：
# 某路径在上游两版 delta 里动过，且 HEAD 的 blob 与上游新基线逐字相同（含
# 双方都不存在，即上游删除、HEAD 也删了），判为纯上游同步（汇总行单独计
# 「上游同步」），不算越界。前置条件仍是窗口内确实改过——没动过的文件不进
# 入候选。文件被 Airymax 另作定制（blob 不等于上游）、或窗口内由 Airymax
# 删除而 HEAD 仍在，都不命中豁免，仍须 allow／grant 逐文件裁定，取严。
#
# 用法: python3 ci/checks/kernel_scope.py [--kernel DIR] [--base REF] [--policy FILE] [--root DIR] [--fetch]
# 退出码: 0 全部合规；1 有越界文件或新增 CONFIG_*；3 子模块、基线或上游基线
#         不可达；5 参数、策略文件或仓库不满足。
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
    up = data.get("upstream")
    prev = data.get("upstream_prev")
    need(up is None or legal(up), "upstream 须为单条提交引用")
    need(prev is None or legal(prev), "upstream_prev 须为单条提交引用")
    need((up is None) == (prev is None), "upstream 与 upstream_prev 须成对声明")
    allow = data.get("allow")
    need(isinstance(allow, list) and allow, "allow 须为非空数组")
    return {
        "base": data["base"],
        "upstream": up,
        "upstream_prev": prev,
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


def blobs(kernel: Path, rev: str) -> dict[str, str] | None:
    """某个提交里「路径→对象摘要」的全表；读不到返回 None。"""
    text = git(kernel, "ls-tree", "-r", "-z", rev)
    if text is None:
        return None
    out: dict[str, str] = {}
    for item in text.split("\0"):
        if not item:
            continue
        meta, _, path = item.partition("\t")
        out[path] = meta.rsplit(" ", 1)[-1]
    return out


def delta(kernel: Path, prev: str, up: str) -> set[str] | None:
    """上游两次基线之间改动的路径集；读不到返回 None。"""
    text = git(kernel, "diff", "--name-only", "--no-renames", f"{prev}..{up}")
    return None if text is None else {line.strip() for line in text.splitlines()
                                      if line.strip()}


def synced(heads: dict[str, str], ups: dict[str, str] | None,
           moved: set[str] | None) -> set[str]:
    """纯上游同步的路径：上游 delta 动过且 HEAD 与上游基线逐字一致。

    双方都不存在（上游删除、HEAD 也删了）同样算一致，故空值比较也算命中。
    """
    if ups is None or moved is None:
        return set()
    return {path for path in moved if heads.get(path) == ups.get(path)}


def configs(kernel: Path, base: str, skip: set[str]) -> list[str] | None:
    """Kconfig 文件里新增的 CONFIG_* 行。

    只看 `Kconfig*`：`.kunitconfig` 一类的测试配置片段是在**选择**既有符号，
    并不新增开关。把它算进判据，会把「给 KUnit 打开一个早已存在的选项」判成
    「新增配置开关」，而那正是本版铁律②要拦的东西的反面——铁律禁的是往
    Kconfig 里加开关来分叉实现。与上游基线逐字相同的 Kconfig（纯同步）同样
    略过，否则抬一次稳定基线就会因上游自己加符号而判负。

    取数限定在 `Kconfig*` 路径上：全量 diff 在抬过基线的窗口里要把三千多个
    文件的 patch 读一遍（实测 27s），限定路径后只读二十来个（4s），判据
    完全一样。
    """
    text = git(kernel, "diff", "--no-renames", f"{base}..HEAD", "--",
               ":(glob)**/Kconfig*")
    if text is None:
        return None
    out: list[str] = []
    here = False
    for line in text.splitlines():
        if line.startswith("+++ "):
            path = line[4:].strip().removeprefix("b/")
            here = Path(path).name.startswith("Kconfig") and path not in skip
        elif here:
            out.extend(filter(CONFIG.match, (line,)))
    return out


def _kind(path: str, allow: list[str], paths: list[str]) -> str:
    if any(map(partial(hit, path), allow)):
        return "allow"
    if any(map(partial(hit, path), paths)):
        return "grant"
    return ""


def judge(files: list[str], allow: list[str], grant: list[dict],
          sync: set[str]) -> tuple[list[str], int, int, int]:
    """逐文件归类；返回 (越界明细, 允许集数, 授权集数, 上游同步数)。"""
    paths = [item["path"] for item in grant]
    kinds = []
    for path in files:
        kind = _kind(path, allow, paths) or ("sync" if path in sync else "")
        kinds.append(kind)
    bad = [f"{path}（命中: 无）" for path, kind in zip(files, kinds) if not kind]
    return (bad, kinds.count("allow"), kinds.count("grant"),
            kinds.count("sync"))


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
                    help="基线或上游基线不可达时按 SHA 从子模块 origin 补取")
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


def upstream_of(opt, kernel: Path, table: dict):
    """上游新旧基线引用；未声明返回 (None, None, 0)，声明的取不到退 3。"""
    up, prev = table["upstream"], table["upstream_prev"]
    if up is None:
        return None, None, 0
    for ref in (prev, up):
        if not _reach(kernel, ref, opt.fetch):
            return None, None, fail(f"kernel-scope: 上游基线不可达: {ref}，不适用", 3)
    return up, prev, 0


def ctx(opt):
    """解析出 (内核目录, 基线, 策略表, 上游对)；不成立时返回 (None, 退出码)。"""
    table, code = policy_of(opt)
    if table is None:
        return None, code
    kernel = tree_of(opt)
    if not checked(kernel):
        return None, fail(f"kernel-scope: 子模块未检出: {kernel}，不适用", 3)
    base, code = base_of(opt, kernel, table)
    if base is None:
        return None, code
    up, prev, code = upstream_of(opt, kernel, table)
    if code:
        return None, code
    return (kernel, base, table, (prev, up) if up else None), 0


def upstream_data(kernel: Path, upair):
    """上游 blob 表与两版之间的 delta；未声明上游时返回两个 None。"""
    if not upair:
        return None, None
    return blobs(kernel, upair[1]), delta(kernel, upair[0], upair[1])


def report(files: list[str], adds: list[str], bad: list[str],
           nallow: int, ngrant: int, nsync: int) -> int:
    """明细落 stderr、汇总落 stdout，回传判定结果。"""
    for line in bad:
        print(f"kernel-scope: 越界 {line}", file=sys.stderr)
    for line in adds:
        print(f"kernel-scope: 新增 CONFIG_ {line[1:]}", file=sys.stderr)
    print(f"kernel-scope: {len(files)} 个改动文件，允许集命中 {nallow}，"
          f"授权集命中 {ngrant}，上游同步 {nsync}，新增 CONFIG_ {len(adds)}，"
          f"越界 {len(bad)}")
    return int(any((bad, adds)))


def audit(kernel: Path, base: str, table: dict, upair) -> int:
    """取 diff 与树表、归类，交报告落证据并给出退出码。"""
    files = diff(kernel, base)
    heads = blobs(kernel, "HEAD")
    ups, moved = upstream_data(kernel, upair)
    if files is None or heads is None or (upair and None in (ups, moved)):
        return fail(f"kernel-scope: 无法读取 {base}..HEAD 的树与 diff", 5)
    keep = synced(heads, ups, moved)
    adds = configs(kernel, base, keep)
    if adds is None:
        return fail(f"kernel-scope: 无法读取 {base}..HEAD 的 diff", 5)
    bad, nallow, ngrant, nsync = judge(files, table["allow"], table["grant"],
                                      keep)
    return report(files, adds, bad, nallow, ngrant, nsync)


def main(argv: list[str]) -> int:
    got, code = ctx(parse(argv))
    return code if got is None else audit(*got)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
