#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/checks/name_lint.py — 函数名长度门禁（N001，覆盖 shell、python、rust 与 C）
#
# 0.0.4 收尾时全仓有 139 个函数名超过 15 字节，改完之后没有任何机制拦住
# 回潮：下一个 helper 只要叫 airy_assets_wanted，规范就被重新拉开一档，而
# 所有门禁照样全绿。本条把「函数名一般不超过 15 字节」变成提交期判据。
#
# 判据只有一条：函数名（不含括号与参数）超过 LIMIT 字节即 N001。字节数而
# 非字符数——过长的名字几乎都是英文词堆叠，用 utf-8 字节数与规范原文的
# 「15 字节」口径一致，也避免多字节标识符上出现两套度量。
#
# shell 按定义行取值：`name()` 与 `function name()` 两种写法都要认，`{` 可
# 与本行同行也可另起一行，故只判到右括号为止。python 走 AST：注释、字符串
# 与文档里的 `foo()` 不是定义，逐行正则会误判；ast 同时覆盖类方法、嵌套
# 函数与装饰器定义，判定口径与解释器的名字表一致。
#
# python 文件解析不了按缺陷计（E001），不静默跳过：语法坏的 .py 只会出现在
# 未提交完成的改动里，跳过等于给「门禁绿」开一个后门。
#
# rust 同样按定义行取值，但测试模块除外：`#[cfg(test)] mod tests` 里的用例名
# 由被测语义决定，写成 rejects_unknown_channel 才是好名字。判定口径取「紧邻
# 的 `#[cfg(test)]` + `mod …{` 起至文件末尾不再计入」，也就是把测试模块作为
# 文件的最后一项——这条不是权宜：括号配平要正确处理 raw string 与嵌套注释，
# 行级扫描做不到，与其在词法上猜，不如把结构约束写进编码规范并在此断言。
# 该判据与 quality_metrics.py 共用 ci/lib/rs_src.py 一份实现。
#
# C/C++/汇编只并入本门禁的取文件面，不并进 ci/lib/scan_src.py 的默认 SUFFIX：
# 默认面是 no_stub 与 dead_code 的输入，它们按 rust 的语法假设解析，扩默认面
# 等于让那两道门禁拿 `unreachable!`/`#[cfg(test)]` 的口径去读 C。扫描根同样
# 不扩：cloudnative/、security/、cognition/、memory/、tests-linux/ 不在本条
# 的根面里，C 侧先按现有根面清偿；一次把根面与语言面同时拉开，回潮与改名的
# 因果就再也分不清了。
#
# C 按定义行判定，三条同时成立才算一个定义：行首无缩进（顶层）、行尾是 `{`
# 或 `)`（函数体同行或签名换行后收在参数表末行）、左括号前最后一个标识符即
# 名字。结构体/枚举定义与变量初始化没有左括号，天然不进判定；`#define` 等预
# 处理行、else/do 之类的控制关键字，以及 `EXPORT_SYMBOL(`、`MODULE_LICENSE(`
# 这类全大写宏调用都要放过——宏调用的「名字」是宏而非函数，故要求被认出的名
# 字不是全大写标识符。行级近似而不做完整词法：C 的函数头可以跨行、可以被属性
# 与宏包裹，真要判准得展开预处理并配平括号，那等于在本机重写半个编译器。近似
# 只会漏判（名字行以逗号结尾、右括号后紧跟注释），不会误判——漏判由评审与
# c-verify 作业兜底，误判则会让门禁长期为红而被人关掉。
#
# 不扫 tests/ 与 fixture(s)/：那里的函数名由被测语义决定（本门禁自己的回归就
# 要故意造长名），按产品代码标准要求只会逼着人为了过门禁改写断言。
# 不扫 vendor/ 与 target/：前者是第三方源码快照，规范只约束自有代码；后者是
# 构建产物，扫它等于让一次成功构建把门禁拖红。
# 不扫文件头自述 `@generated` / `DO NOT EDIT` 的生成产物：SDK 绑定由生成器
# 从 SSoT 派生，名字由契约决定，判红只会逼人改生成器或契约。
# distro/ 由本门禁一并覆盖，其 run-lint.sh 不再放第二份实现：同一判据写两
# 遍，改阈值时必然漏改一处。
#
# 用法: python3 ci/checks/name_lint.py [根...]（缺省 ci tools distro system sdk services）
#       覆盖面: .sh .py .rs 与 C/C++/汇编源码（.c .h .cc .cpp .hpp .S）
# 退出码: 0 通过；1 有超长名或文件读不出来（解析失败按缺陷计，不静默跳过）。
#
# Author: Liren Wang <wangliren@spharx.cn>
# Version: 0.0.5
# ===========================================================================

from __future__ import annotations

import ast
import re
import sys
from pathlib import Path

# 定义行与测试模块边界的判据与 quality_metrics.py 共用一份（ci/lib/rs_src.py）：
# 两份实现必然在某个边界上分叉，而两道门禁都绿时没人会发现。
# 判定器位于 ci/checks/，把上级 ci/ 加入 sys.path：共用库 `lib` 与同层
# 的 `no_stub` 都按包名导入，夹具树也保持同一布局。
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from lib import lint_drive, rs_src, scan_src

ROOT = Path(__file__).resolve().parent.parent.parent
LIMIT = 15
DEFAULT = ("ci", "tools", "distro", "system", "sdk", "services")

SH_DEF = re.compile(
    r"^\s*(?:function\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*\(\s*\)"
    r"|^\s*function\s+([A-Za-z_][A-Za-z0-9_]*)\s*(?:\{|$)")
PY_DEF = (ast.FunctionDef, ast.AsyncFunctionDef)

# C 定义行的三段判据：行尾收在 `{`/`)`、左括号前是「返回类型 + 名字」、名字不是
# 控制关键字也不是全大写标识符。C_NAME 取左括号前最后一个标识符；C_HEAD 保证
# 这一段只由标识符/空白/星号构成，`#define`、赋值与逗号表达式因此进不来。
C_CTRL = frozenset(("if", "for", "while", "switch", "return", "sizeof",
                    "else", "do", "case", "goto", "typedef", "defined"))
C_NAME = re.compile(r"([A-Za-z_][A-Za-z0-9_]*)$")
C_HEAD = re.compile(r"[A-Za-z_][A-Za-z0-9_ \t\*]*$")
C_LINE = re.compile(r"^[A-Za-z_][^(]*\(.*[)}]$")


def _sh_line(lineno: int, raw: str) -> list[tuple[int, str]]:
    match = SH_DEF.match(raw)
    return [] if match is None else [(lineno, match.group(match.lastindex))]


def _sh(path: Path) -> list[tuple[int, str]]:
    text = path.read_text(encoding="utf-8", errors="replace")
    return [hit for lineno, raw in enumerate(text.splitlines(), 1)
            for hit in _sh_line(lineno, raw)]


def _py(path: Path) -> list[tuple[int, str]]:
    # read_text 与 ast.parse 的两次读盘合并：AST 只认 str，错误信息里要行号，
    # 交给 SyntaxError 自己带出，调用方按缺陷计。
    tree = ast.parse(path.read_text(encoding="utf-8", errors="replace"))
    return [(node.lineno, node.name) for node in ast.walk(tree)
            if isinstance(node, PY_DEF)]


def _rs(path: Path) -> list[tuple[int, str]]:
    lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
    return rs_src.defs(rs_src.split_tests(lines))


def _c_head(line: str) -> str:
    """取定义行左括号前的片段；不是顶层定义行时返回空串。

    顶层定义的形状是「行首无缩进 + 行尾收在 `{`/`)` + 左括号前有名字」，这三条
    拆在这里判，`_c` 只负责按行推进与注释状态。
    """
    if not C_LINE.match(line):
        return ""
    return line.split("(", 1)[0].rstrip()


def _c_name(head: str) -> str | None:
    if not C_HEAD.fullmatch(head):
        return None
    name = C_NAME.search(head)
    # 只有类型没有名字（`void (*fn)(int)` 的前半段）时 tokens 不足两个。
    if not all((name, len(head.split()) >= 2)):
        return None
    text = name.group(1)
    if any((text in C_CTRL, text.isupper())):
        return None
    return text


def _c_live(text: str) -> list[tuple[int, str]]:
    """按行推进并跳过块注释；保留原始行号。"""
    live = []
    in_comment = False
    for lineno, raw in enumerate(text.splitlines(), 1):
        line = raw.rstrip()
        # 块注释整段跳过：注释里的散文以 `)` 收尾是很常见的排版，按定义行读
        # 会把它当成签名。只跟踪块注释的开合，不跟踪字符串——行级近似里
        # `"/*"` 这种字面量最多让门禁漏判一段，不会把散文判成函数名。
        if in_comment:
            in_comment = "*/" not in line
            continue
        if line.startswith("/*"):
            in_comment = "*/" not in line[2:]
            continue
        live.append((lineno, line))
    return live


def _c(path: Path) -> list[tuple[int, str]]:
    text = path.read_text(encoding="utf-8", errors="replace")
    return [(lineno, name) for lineno, line in _c_live(text)
            for name in (_c_name(_c_head(line)),) if name]


def judge(path: Path) -> list[tuple[int, str]]:
    readers = {".rs": _rs, ".py": _py}
    if path.suffix in scan_src.C_SUFFIX:
        return _c(path)
    return readers.get(path.suffix, _sh)(path)


def _too_long(path: Path, lineno: int, name: str) -> int:
    size = len(name.encode("utf-8"))
    if size > LIMIT:
        print(f"{path}:{lineno}: N001 {name} ({size} bytes > {LIMIT})")
        return 1
    return 0


def _scan_one(path: Path) -> int:
    files = 1
    try:
        found = judge(path)
    except OSError as exc:
        print(f"{path}: {exc}", file=sys.stderr)
        return 1
    except SyntaxError as exc:
        print(f"{path}:{exc.lineno}: E001 cannot parse ({exc.msg})",
              file=sys.stderr)
        return 1
    return sum(_too_long(path, lineno, name) for lineno, name in found)


def scan_base(base: Path) -> tuple[int, int]:
    sources = scan_src.sources(base, suffix=scan_src.SUFFIX + scan_src.C_SUFFIX,
                               skip_gen=True)
    items = list(sources)
    return len(items), sum(map(_scan_one, items))


def main(argv: list[str]) -> int:
    return lint_drive.run("name", argv or list(DEFAULT), scan_base, ROOT)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
