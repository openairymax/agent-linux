#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/checks/quality_metrics.py — 代码度量棘轮（重复率与圈复杂度）
#
# 用法: python3 ci/checks/quality_metrics.py --check [--dir DIR ...] [--base FILE]
#       python3 ci/checks/quality_metrics.py --update [--dir DIR ...] [--base FILE]
#
# 0.0.2 与 0.0.3 的方案都把「重复率 < 3%、圈复杂度 < 2.5」写进 QG-01/QG-02，
# 但没人实现过判定——没有判据的目标值等于没有目标。0.0.4 把它落成棘轮式门禁：
#
#   · 未登记的函数，单函数圈复杂度不得超过 LIMIT_CC（10，Sonar 默认上限）；
#   · 未登记的重复片段（连续 WINDOW 行规范化窗口）一律判红；
#   · 存量超标函数与重复窗口按基线登记，只减不增：--update 拒绝抬高数量；
#   · 均值只报告、不判负：判定点总量与函数数登记进基线，每次运行打印均值及
#     其与 2.5 目标的差额，但不作阻断条件。2026-11-29 的 C3-01 实测暴露了硬
#     均值判定的失效面：守护入口、编解码与 CLI 这类错误处理密集的新子系统，
#     均值天然在 4.3 左右，任何新增都会把全树均值抬过基线；此时只剩两条路——
#     把新代码拆成大量 cc≤2 的碎片，或改动与本卡无关的存量来抵消，两条都损害
#     可读性，且第二条会把单卡的评审面扩大到全仓。
#   · 因此硬判据保留两条：未登记函数单函数 ≤ 10、未登记重复片段一律判红；新增
#     代码的 2.5 目标按 §9 QG-05 ④ 由评审与 R-03 跟踪，不再由全树均值代判。
#
# 为什么不直接按 2.5 判全树：存量里的守护入口、编解码与 CLI 天然分支密集，一次
# 压到 2.5 只能靠机械拆函数，与「边开发边测试、稳定性优先」相冲突。棘轮让存量
# 欠账不再增加，新代码的质量由单函数上限与评审把关；均值与 2.5 的差额每次运行
# 都打印，这里不抄具体读数——抄进注释的数会随代码漂移，读者无从分辨它是哪一轮。
#
# 口径与边界：
#   · 只量 shell、python 与 rust——与 ci/checks/name_lint.py 同一交付面（ci tools
#     distro system sdk services），kernel 是上游树、不参与本仓度量（ALK-01 亦
#     要求内核侧零改动）；
#   · 文件头自述 `@generated` / `DO NOT EDIT` 的生成产物不量：SDK 绑定由生成器
#     从 SSoT 派生，函数名与分支形状由契约决定，判红只会逼人改生成器或契约；
#   · tests/fixture(s) 不量：那里的重复与分支是刻意构造的负例；vendor/target
#     不量：第三方快照不是自有代码，构建产物把门禁拖红没有意义；
#   · 注释不算代码：shell 的整行 `#`、python 的文档字符串、rust 的 `//` 与
#     `/* */` 都剔除。规范要求每个文件带中文文件头，若把它计进重复率，压低
#     数字的唯一办法就是删掉规范要求的文件头——度量不该逼人违规；
#   · 圈复杂度是判定点计数（McCabe）：python 走 AST（if/for/while/except/
#     ifexp/assert/comprehension/bool 运算），shell 走行内关键字与 &&/||，
#     rust 走 if/for/while/loop、match 臂、&&/|| 与后缀 `?`；rust 先剥掉
#     注释与字符串字面量再计数，函数体按缩进分段（定义行至同缩进的 `}`），
#     文件末尾的 `#[cfg(test)]` 模块与 name_lint 同一口径排除；
#     shell 同样先剥掉引号内的字面量再计数（引号可跨行）：内嵌 awk 程序
#     原文里的 `if`、`||` 属于另一种语言，算进 shell 分支是把「写了多少
#     awk」误读成「shell 有多绕」；heredoc 正文同一道理按数据整段跳过，
#     正文里的 `name()` 也不会被当成函数定义；
#     嵌套定义的判定点只计入它自己，不摊给外层；
#   · 重复窗口按内容登记：改名会让旧窗口退役、新窗口登记，因此 --update
#     只比总量——数量不增即可换登记，数量增加即判红；
#   · 全由 import 组成的窗口不计重复：import 是声明不是逻辑，两个模块从
#     标准库取同样几个名字，判红只会逼人把 import 拆散或改写。
#
# 退出码: 0 通过（或已更新基线）；1 有判据不满足；2 参数不合法。
# ===========================================================================
import argparse
import ast
import hashlib
import json
import re
import sys
from collections import Counter
from functools import partial
from operator import itemgetter
from pathlib import Path

# 定义行与测试模块边界与 name_lint.py 共用一份（ci/lib/rs_src.py）：两份实现
# 必然在某个边界上分叉，而两道门禁都绿时没人会发现。
# 判定器位于 ci/checks/，把上级 ci/ 加入 sys.path：共用库 `lib` 与同层
# 的 `no_stub` 都按包名导入，夹具树也保持同一布局。
_CI = Path(__file__).resolve().parent.parent
if str(_CI) not in sys.path:
    sys.path.insert(0, str(_CI))

from lib import rs_src, scan_src

LIMIT_CC = 10
WINDOW = 6
TARGET_CC = 2.5
TARGET_DUP = 0.03
DEFAULT = ("ci", "tools", "distro", "system", "sdk", "services")
PY_DEF = (ast.FunctionDef, ast.AsyncFunctionDef)
# 可携带文档字符串的节点：模块、类、函数。
DOC_NODES = PY_DEF + (ast.Module, ast.ClassDef)
PY_STEP = (ast.If, ast.For, ast.AsyncFor, ast.While, ast.IfExp,
           ast.Assert, ast.ExceptHandler)
PY_IMPORT = re.compile(r"^(?:from\s+\S+\s+import\s+.+|import\s+\S+)$")
SH_DEF = re.compile(r"^\s*(?:function\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*\(\s*\)")
SH_STEP = re.compile(r"(?<![\w-])(?:if|elif|for|while|until|case)(?![\w-])|&&|\|\|")
# heredoc 起始：`<<` 后接可带引号的定界符，`<<-` 记一个制表符缩进位。
# 前后断言排掉 `<<<`（here-string）与 `<<=`（算术左移赋值）；裸定界符只认
# 标识符起始，`<< 2`（左移）因此不会命中。
HEREDOC = re.compile(
    r"(?<!<)<<(?!<)(-?)(?:'([^']*)'|\"([^\"]*)\"|\\([A-Za-z_][A-Za-z0-9_]*)"
    r"|([A-Za-z_][A-Za-z0-9_]*))")
SCAFFOLD = frozenset(("fi", "done", "then", "else", "esac", "do", "{", "}"))

# 判定点：if/for/while/loop 按词边界；match 臂按 `=>`；布尔运算按出现次数；
# 后缀 `?` 只认紧跟标识符或右括号的写法，避免把 `?Sized` 这类约束边界算进来。
RS_STEP = re.compile(
    r"(?<![\w.])(?:if|for|while|loop)(?![\w])"
    r"|=>|&&|\|\||(?<=[\w)\]])[?]")
RS_MARKS = ("//",)
RS_PAD = SCAFFOLD | frozenset(("};",))


def _py_w(cur) -> int:
    if isinstance(cur, ast.BoolOp):
        return len(cur.values) - 1
    if isinstance(cur, ast.comprehension):
        return 1 + len(cur.ifs)
    return int(isinstance(cur, PY_STEP))


def py_cc(node):
    """判定点计数；嵌套定义的判定点不摊给外层。"""
    total = 0
    stack = list(ast.iter_child_nodes(node))
    while stack:
        cur = stack.pop()
        if isinstance(cur, PY_DEF):
            continue
        total += _py_w(cur)
        stack.extend(ast.iter_child_nodes(cur))
    return total


def _doc_span(node):
    """节点首条语句若是文档字符串，返回它占据的行号范围。"""
    if not isinstance(node, DOC_NODES) or not node.body:
        return ()
    first = node.body[0]
    if not isinstance(first, ast.Expr):
        return ()
    const = first.value
    if not all((isinstance(const, ast.Constant),
                isinstance(getattr(const, "value", None), str))):
        return ()
    return range(first.lineno, max(first.end_lineno, first.lineno) + 1)


def doc_rows(tree):
    """文档字符串占据的行号集合。

    文档字符串是注释的 python 形态：项目规范要求每个文件带中文文件头，
    那是必须写的东西，不是可以合并的代码。把它算进重复率，唯一能压低
    数字的做法就是删掉规范要求的文件头——度量反而逼人违规，所以按注释
    剔除，与 shell 侧的整行 `#` 同一口径。
    """
    rows = set()
    for node in ast.walk(tree):
        rows.update(_doc_span(node))
    return rows


def py_scan(path):
    """一次解析产出 (函数清单, 规范化行)；语法错误向上抛给调用点计缺陷。"""
    text = path.read_text(encoding="utf-8", errors="replace")
    tree = ast.parse(text)
    got = [(n.name, 1 + py_cc(n))
           for n in ast.walk(tree) if isinstance(n, PY_DEF)]
    return got, norm(text.splitlines(), doc_rows(tree))


def sh_end(line, here):
    """heredoc 正文是否在此行收束；`<<-` 允许前导制表符。"""
    delim, dash = here
    return (line.lstrip("\t") if dash else line).rstrip() == delim


def sh_quoted(line, i, state):
    """跳过引号内的一个字符，返回 (下一位置, 新的引号状态)。"""
    if all((line[i] == "\\", state == '"')):
        return i + 2, state
    return (i + 1, None) if line[i] == state else (i + 1, state)


def sh_mark(line, i, here):
    """在 `<<` 处登记 heredoc 定界符，返回其后下标；不是 heredoc 时返回 None。

    定界符可能自带引号（`<<'EOF'`），必须在剥引号之前登记，剥完就只剩
    `<<` 两个字符。`<<<` 是 here-string、`<<=` 与算术左移都不是 heredoc，
    正则已排除。
    """
    hit = HEREDOC.match(line, i)
    if not hit:
        return None
    delim = next(filter(None, hit.groups()[1:]), None)
    here.append((delim, hit.group(1) == "-"))
    return hit.end()


def sh_line(line, state, here):
    """剥掉引号内的字面量，返回 (剩余 shell 文本, 跨行引号状态)。

    引号里的 `if`、`&&` 不是 shell 判定点：内嵌 awk 程序只能用单引号书写，
    且常跨多行（closure.sh 的 cl_total 因此被虚增 8 点，均值棘轮随即判红
    正确代码）。双引号内只有 `$` 展开是 shell，这里按字面量整体剥掉——
    展开里的分支极少，真出现时会被漏计，代价远小于按行剥离造成的虚增。
    引号状态必须跨行传递；双引号内的单引号是字面字符，不能当作引号起点。
    起点处的 heredoc 由 sh_mark 登记进 here，供调用方整段跳过正文。
    """
    out, i = [], 0
    while i < len(line):
        ch = line[i]
        if state:
            i, state = sh_quoted(line, i, state)
        elif ch in "'\"":
            state, i = ch, i + 1
        else:
            end = sh_mark(line, i, here)
            if end is None:
                out.append(ch)
                i += 1
            else:
                i = end
    return "".join(out), state


def sh_emit(out, name, cc):
    """收束一个已开启的函数；没有函数体开启时是空操作。"""
    if not name:
        return
    out.append((name, cc))


def sh_here(line, here):
    """消费一行 heredoc 正文；该行仍属正文时返回 True。"""
    if not here:
        return False
    if sh_end(line, here[0]):
        here.pop(0)
    return True


def sh_scan(line, state, here):
    """跳过整行注释后解析一行，返回 (shell 代码, 跨行引号状态)。"""
    if line.lstrip().startswith("#"):
        return "", state
    return sh_line(line, state, here)


def sh_lines(text, here):
    for line in text.splitlines():
        if sh_here(line, here):
            continue
        yield line


def sh_funcs(path):
    """行内关键字近似；`}` 顶格行视为函数结束，避免把尾部调用段计入最后一个函数。

    heredoc 正文整段跳过：正文是数据不是脚本，里面既可能有 `name()` 形态的
    说明或调用行（会被当成函数定义，凭空多出函数名），也可能有内嵌 python／
    awk 的 `if`／`&&`（会被记到外层函数头上，att_facts 因此虚增 5 点）。
    正文之外的部分照旧按行计数，`cat <<EOF` 那一行仍在代码里。开头与
    函数体之外的两处注释判断统一由 sh_scan 承担。
    """
    out, name, cc, state, here = [], None, 1, None, []
    text = path.read_text(encoding="utf-8", errors="replace")
    for line in sh_lines(text, here):
        hit = SH_DEF.match(line)
        if hit:
            sh_emit(out, name, cc)
            name, cc, state = hit.group(1), 1, None
            continue
        if name is None:
            sh_scan(line, None, here)
            continue
        if line.startswith("}"):
            out.append((name, cc))
            name, cc, state = None, 1, None
            continue
        code, state = sh_scan(line, state, here)
        cc += len(SH_STEP.findall(code))
    sh_emit(out, name, cc)
    return out


def norm(rows, skip=(), marks=("#",), pad=SCAFFOLD):
    """规范化：去空白、整行注释与脚手架行；skip 是剔掉的行号（文档字符串）。

    marks 与 pad 按语言给：shell/python 的注释符是 `#`，rust 是 `//`；
    rust 另把 `};` 视作脚手架，单行块尾不该凑满一个重复窗口。
    """
    out = []
    for no, raw in enumerate(rows, 1):
        line = raw.strip()
        if no in skip:
            continue
        if all((line, not line.startswith(marks), line not in pad)):
            out.append(line)
    return out


def code_lines(path):
    """shell 侧的有效行；python 的文档字符串处理见 py_scan。"""
    return norm(path.read_text(encoding="utf-8", errors="replace").splitlines())


RS_TOK = re.compile(r'\\.|"', re.S)


def rs_lit(raw, i):
    """跳过字符串字面量，返回其后下标；转义吞掉下一个字符。"""
    for hit in RS_TOK.finditer(raw, i + 1):
        if hit.group() == '"':
            return hit.end()
    return len(raw)


def _rs_tok(raw, i):
    if raw.startswith("//", i):
        return len(raw), 0
    if raw.startswith("/*", i):
        return i + 2, 1
    if raw[i] == '"':
        return rs_lit(raw, i), 0
    return None, 0


def _rs_skip(raw, i, deep):
    """识别注释与字面量起点：命中返回 (跳过后的下标, 新深度)，否则
    返回 (None, 当前深度)。行注释与未闭合的块注释都以行尾为界。"""
    if not deep:
        return _rs_tok(raw, i)
    end = raw.find("*/", i)
    return (len(raw), deep) if end < 0 else (end + 2, deep - 1)


def _rs_line(raw, deep):
    """剥一行：注释整段丢弃，词法字面量跳过，其余正文按原样保留。"""
    buf, i = [], 0
    while i < len(raw):
        pos, depth = _rs_skip(raw, i, deep)
        if pos is None:
            buf.append(raw[i])
            i += 1
            continue
        deep = depth
        i = pos
    return "".join(buf), deep


def rs_strip(lines):
    """剥掉注释与字符串字面量，保留行结构；块注释的嵌套深度跨行传递。

    字符串里的 `if` 或 `||` 不是判定点，注释里的更是；不剥会按正文行数虚增
    复杂度。行结构必须保留：函数体的缩进分段依赖行首空白。
    """
    out, deep = [], 0
    for raw in lines:
        line, deep = _rs_line(raw, deep)
        out.append(line)
    return out


def rs_close(raw, indent):
    """同缩进的 `}` 收束函数体；更深的 `}` 属于内层块。"""
    code = raw.lstrip()
    return all((len(raw) - len(code) <= indent, code.startswith("}")))


def _rs_open(hit, raw):
    """拆出定义行的函数名、缩进与同行剩余正文。"""
    name = hit.group(2)
    indent = len(hit.group(1))
    return name, indent, raw[hit.end():]


def _rs_inline(name, body):
    """同行有体就地结算：声明返回空表，单行函数返回单元素表，
    需要按缩进继续扫描的多行体重返 None。"""
    if body.strip().endswith(";"):
        return []
    if all(("{" in body, "}" in body)):
        return [(name, 1 + len(RS_STEP.findall(body)))]
    return None


def _rs_head(out, raw, hit, name, cc):
    """定义行入口：先落定在编函数，再取新函数名与缩进；同行有函数体
    就地结算，否则留待按缩进续扫。返回携新状态。"""
    if name:
        out.append((name, cc))
    name, indent, body = _rs_open(hit, raw)
    inline = _rs_inline(name, body)
    if inline is not None:
        out.extend(inline)
        name = None
    return name, indent, 1


def _rs_emit(out, name, cc) -> None:
    if name:
        out.append((name, cc))


def rs_funcs(lines):
    """按缩进分段取函数圈复杂度；无体的声明行（`;` 结尾）不计。

    单行函数 `fn f() {}` 的定义行同时是出口，就地结算；多行签名（`where`
    换行）不影响分段，因为出口判据是缩进而不是括号配平。
    """
    out, name, indent, cc = [], None, 0, 1
    for raw in lines:
        hit = rs_src.RS_DEF.match(raw)
        if hit:
            name, indent, cc = _rs_head(out, raw, hit, name, cc)
        elif name is None:
            continue
        elif rs_close(raw, indent):
            out.append((name, cc))
            name, cc = None, 1
        else:
            cc += len(RS_STEP.findall(raw))
    _rs_emit(out, name, cc)
    return out


def rs_scan(path):
    """一次读盘产出 (函数清单, 规范化行)；口径见文件头。"""
    text = path.read_text(encoding="utf-8", errors="replace")
    plain = rs_strip(rs_src.split_tests(text.splitlines()))
    return rs_funcs(plain), norm(plain, marks=RS_MARKS, pad=RS_PAD)


def windows(lines, skip=frozenset()):
    """连续 WINDOW 行窗口的摘要，用于重复片段登记。

    skip 是「不计入重复」的行下标：全为 import 的窗口只有声明、没有逻辑，
    两个模块都从标准库取同样几个名字不构成复制粘贴。把这种窗口判红，唯一
    的改法是把 import 拆散或换写法，只会让代码更难读。
    """
    for i in range(len(lines) - WINDOW + 1):
        if all((skip, skip.issuperset(range(i, i + WINDOW)))):
            continue
        blob = "\n".join(lines[i:i + WINDOW])
        yield hashlib.sha1(blob.encode("utf-8")).hexdigest()


def py_imports(rows):
    """规范化行里 import 语句的下标集合，含括号内的续行。"""
    out, depth = [], 0
    for i, row in enumerate(rows):
        if any((depth, PY_IMPORT.match(row))):
            out.append(i)
            depth = max(depth + row.count("(") - row.count(")"), 0)
    return frozenset(out)


def _scan_py(path):
    got, rows = py_scan(path)
    return got, rows, py_imports(rows)


def _scan_rs(path):
    got, rows = rs_scan(path)
    return got, rows, frozenset()


def _scan_sh(path):
    return sh_funcs(path), code_lines(path), frozenset()


SCANNERS = {".py": _scan_py, ".rs": _scan_rs}


def scan(roots):
    """返回 (函数清单, 重复窗口计数, 有效行数, 缺陷)。"""
    funcs, dup, lines, bad = [], Counter(), 0, 0
    for base in roots:
        for path in scan_src.sources(base, skip_gen=True):
            try:
                got, rows, skip = SCANNERS.get(path.suffix, _scan_sh)(path)
            except SyntaxError as exc:
                print("%s:%s: E002 cannot parse (%s)" % (path, exc.lineno, exc.msg),
                      file=sys.stderr)
                bad += 1
                continue
            lines += len(rows)
            funcs += [(str(path), name, cc) for name, cc in got]
            dup.update(windows(rows, skip))
    return funcs, dup, lines, bad


def over_names(funcs):
    """超出单函数上限的函数名集合（按名登记：文件与行号会漂移）。"""
    return sorted({name for _, name, cc in funcs if cc > LIMIT_CC})


def dup_hashes(dup):
    return {h for h, n in dup.items() if n > 1}


def ratio(funcs):
    """判定点总量与函数数；空树按 (0, 1)，避免除零把门禁变成崩溃。"""
    return sum(map(itemgetter(2), funcs)), max(1, len(funcs))


def mean_rise(funcs, base):
    """均值抬高且总量未下降时返回四元组，否则 None。

    只用于报告：整数交叉相乘判比例，不经浮点——两侧都是计数，浮点比较在
    4 位小数上的抖动足以让同一次重构在本地与 CI 得到相反结论。
    """
    cur, n = ratio(funcs)
    old, m = base.get("cc_sum"), base.get("cc_funcs")
    if None in (old, m):
        return None
    if all((cur > old, cur * m > old * n)):
        return cur, n, float(old) / m, float(cur) / n
    return None


def report(funcs, dup, lines, base):
    """打印度量、目标差额与最差点位。"""
    total_cc, nfunc = ratio(funcs)
    mean = float(total_cc) / nfunc
    dupl = (sum(dup.values()) - len(dup)) * WINDOW
    rate = float(dupl) / max(1, lines)
    print("度量: 函数 %d 个，有效行 %d 行" % (len(funcs), lines))
    print("  圈复杂度均值 %.2f（目标 < %.1f），超 %d 的函数 %d 个（基线 %d 个）"
          % (mean, TARGET_CC, LIMIT_CC, len(over_names(funcs)), len(base["over"])))
    print("  重复率 %.2f%%（目标 < %.0f%%），重复窗口 %d 个（基线 %d 个）"
          % (rate * 100, TARGET_DUP * 100, len(dup_hashes(dup)), len(base["dup"])))
    top = sorted(funcs, key=lambda f: -f[2])[:5]
    for path, name, cc in top:
        print("  最复杂: %s:%s cc=%d" % (path, name, cc))


def seat(funcs):
    """函数名 -> (路径, 圈复杂度)，同一名字取最差的一处，便于报出落点。"""
    worst = {}
    for path, name, cc in funcs:
        if cc > worst.get(name, ("", 0))[1]:
            worst[name] = (path, cc)
    return worst


def check(funcs, dup, base):
    """判红项：新的超标函数名、新的重复窗口。"""
    fails = 0
    known = set(base["over"])
    worst = seat(funcs)
    for name in over_names(funcs):
        if name in known:
            continue
        path, cc = worst[name]
        fails += 1
        print("quality/cc: %s:%s cc=%d 超过 %d，且未在基线登记"
              % (path, name, cc, LIMIT_CC))
    known_dup = set(base["dup"])
    for hit in sorted(dup_hashes(dup) - known_dup):
        fails += 1
        print("quality/dup: 新的重复片段 %s（窗口 %d 行）" % (hit[:12], WINDOW))
    rise = mean_rise(funcs, base)
    if rise:
        print("quality/mean: 圈复杂度均值 %.2f -> %.2f（目标 < %.1f，仅报告，不阻断）"
              % (rise[2], rise[3], TARGET_CC))
    return fails


def _gate_over(over, base, fresh):
    if all((not fresh, len(over) > len(base["over"]))):
        print("quality/cc: 超标函数 %d -> %d，基线只降不升"
              % (len(base["over"]), len(over)))
        return 1
    return 0


def _gate_dup(hashes, base, fresh):
    if all((not fresh, len(hashes) > len(base["dup"]))):
        print("quality/dup: 重复窗口 %d -> %d，基线只降不升"
              % (len(base["dup"]), len(hashes)))
        return 1
    return 0


def _write_base(over, hashes, funcs, base, path):
    for name in sorted(set(over) - set(base["over"])):
        print("登记超标函数: %s" % name)
    for name in sorted(set(base["over"]) - set(over)):
        print("退役超标函数: %s" % name)
    cc_sum, cc_funcs = ratio(funcs)
    data = {"version": 1, "window": WINDOW, "limit_cc": LIMIT_CC,
            "cc_sum": cc_sum, "cc_funcs": cc_funcs,
            "over": over, "dup": hashes}
    path.write_text(json.dumps(data, indent=2, ensure_ascii=False) + "\n",
                    encoding="utf-8")
    print("基线已写入 %s" % path)


def update(funcs, dup, base, path, fresh):
    """只减不增：数量增加即拒绝，同量换登记（改名）放行；首次建档不受此限。"""
    over = over_names(funcs)
    hashes = sorted(dup_hashes(dup))
    fails = _gate_over(over, base, fresh) + _gate_dup(hashes, base, fresh)
    if fails:
        return fails
    _write_base(over, hashes, funcs, base, path)
    return 0


def load(path):
    if not path.is_file():
        return {"version": 1, "window": WINDOW, "limit_cc": LIMIT_CC,
                "over": [], "dup": []}
    return json.loads(path.read_text(encoding="utf-8"))


def _root_dir(root, name):
    path = root / name
    return path if path.is_dir() else None


def roots_of(args, root):
    if args.dir:
        return [Path(d) for d in args.dir]
    return list(filter(None, map(partial(_root_dir, root), DEFAULT)))


def main(argv):
    root = Path(__file__).resolve().parent.parent.parent
    ap = argparse.ArgumentParser(add_help=True, description="代码度量棘轮")
    ap.add_argument("--check", action="store_true", help="按基线判定（默认）")
    ap.add_argument("--update", action="store_true", help="重写基线，只降不升")
    ap.add_argument("--dir", action="append", default=[], help="待量目录，可重复")
    ap.add_argument("--base", default="", help="基线文件，默认 ci/baseline/quality-baseline.json")
    args = ap.parse_args(argv)

    base_path = Path(args.base or root / "ci/baseline/quality-baseline.json")
    base = load(base_path)
    funcs, dup, lines, bad = scan(roots_of(args, root))
    report(funcs, dup, lines, base)
    if args.update:
        return update(funcs, dup, base, base_path, not base_path.exists())
    fails = check(funcs, dup, base) + bad
    if fails:
        print("quality: %d 项判据未满足（存量修复用重构，基线不抬高）" % fails,
              file=sys.stderr)
        return 1
    print("quality: 棘轮通过")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
