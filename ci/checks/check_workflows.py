#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
"""ci/checks/check_workflows.py —— 守住 workflow 薄化与命名约束

二十九条规则：

1. 结构上限：每个 workflow 的 job 数 ≤ 预算，内联 shell 单元数 ≤ 预算
   （预算见 ci/baseline/workflow-budgets.txt，只许下调）。内联单元既包括
   ``run: |`` / ``run: >`` 块，也包括写了组合的单行 ``run:``——``a && b``、
   ``x; y``、管道与 ``$(…)`` 把判据留在 YAML 里，与块形态一样只能靠云端
   job 验证。``${{ … }}`` 由 Actions 求值，不是 shell，先剥掉再判。
2. 棘轮：内联块数不得高于 git HEAD 中的同名文件——调低预算才算迁移，
   把逻辑抄回 YAML 会让这条规则变红。
3. 已迁移文件（内联预算为 0）不得出现被 gate 收编的模式：宿主清理、
   docker load、摘要校验、qemu 安装、串口 TAP 解析。
4. 任何 workflow 都不得直接装包（apt-get / pip install / npm install）：
   acquire 超时、重试、定点版本与整步硬超时只在 ci/lib/ 一处实现，写回
   YAML 就会重新长出「镜像不响应、一步烧光 240min 预算」的 run，也会让
   「今天能编、明天不能编」取决于上游镜像当天的状态。
5. 命名约定：文件名须为 kebab-case ``<scope>[-<scope>…].yml``，且顶层
   ``name:`` 必须与文件同名词——UI 显示名与文件路径只允许一处事实源，
   否则 ``gh workflow run``、Actions 列表与文档会对不上。
6. 门禁脚本只能调用它 source 的库函数。``need_cmd`` 原在 host.sh，四个
   未 source 它的 gate 调用时只得到 "command not found"，前置校验静默
   失效（run 40478538815）；构建期间才发现等于白烧一轮。
7. 最小权限：顶层必须显式声明 ``permissions:``，且不得出现
   ``write-all`` / ``*: write``。未声明时令牌权限由仓库设置决定，
   同一份 YAML 在不同仓库里权限不同，审查时无从判断。
8. 每个 job 必须有 ``timeout-minutes:``。缺省是 360 分钟，等于没有上限；
   acquire 卡死、串口等不到终态这类故障会一路烧到配额尽头。
9. PR 触发的 workflow 必须有 ``concurrency:`` 且按 PR 取消旧轮。
   两次 push 间隔短于 job 时长时，旧 run 的结论对新 HEAD 没有意义，
   却会和它抢同一批并发额度，排障时也容易读到旧 run 的日志。
10. ``pull_request`` 的 paths 必须是 ``push`` 的 paths 子集。PR 侧多出来的
   判据意味着该文件合并后不再被校验：门禁脚本自己改了、评审阶段看不到
   结论，只能在 main 上事后发现（ssot-verify 曾如此）。
11. paths 不得落进子模块内部（``<gitlink>/**``）。父仓 diff 里子模块只
   呈现为目录名一项，内部 glob 永远不命中，写上去只是让人以为覆盖了
   （kernel-verify 的 ``kernel/**`` 就是这样一条死判据）。
12. workflow 里调用的每个 ``ci/ci.sh <gate>`` 都必须在 ``ci/gates/<gate>.sh``
   真实存在，且该脚本自带 ``# 用法:`` 头——分发器按文件名解析，名字写错
   会在 checkout 与 runner 预热之后才以 exit 2 暴露，而 ``--list`` 的自动
   登记表也会漏项。判据在本地一秒可查，没有理由留给云端。
13. 每个 ``runs-on:`` 必须钉成 ``<发行版>-<YY.MM>`` 的镜像标签，不得用
   ``-latest``。浮动标签会在不改变本仓任何一行的情况下换掉编译器、
   shellcheck 与 Python 版本，于是「门禁结论取决于跑的那一天」：0.0.3
   的 SC2034 就是这样在本地与 runner 上分别成立与不成立的。托管运行器
   按架构分标签（``ubuntu-24.04`` / ``ubuntu-24.04-arm``），两者都钉到
   同一发行版的小版本，架构后缀只区分指令集，不引入浮动。
14. 文件名分两族，语义即用法：``*-verify`` 是阻断型门禁，必须由
   ``pull_request`` 触发（否则它的结论不进入合并判断，等于没拦住）；
   其余只能是生命周期名 ``image-build`` / ``nightly`` / ``release`` /
   ``payload-seed``。读名字就知道会红，也读得出它何时跑。
   ``payload-seed`` 是唯一按周期预热制品、不产出镜像的生命周期：它的
   触发面与 ``image-build`` 无关，混进 ``nightly`` 只会让测试日志与
   预热日志互相淹没。
15. 本文件的规则号与 ``.github/workflows/README.md`` 第 4 节的表格必须
   一一对应。规则表长期写着「十二条」而脚本已有十三条：读者按错版本
   执行，新增规则也没有人知道。表格每行首列登记它对应的规则号，缺失、
   多余与重号都判红——文档因此不能再单独演化。
16. 每个 ``uses:`` 都必须钉到 40 位提交 SHA，并带 ``# <版本>`` 注释。浮动
   tag（``@v4``）是可被上游重新指向的引用：同一条 workflow 在两次运行之间
   可以换掉代码，而日志里看不出任何差别。钉 SHA 把「升级」变成一次显式
   提交，``# v4`` 只是给人读的溯源标签。本地 action（``./…``）与
   ``docker://`` 镜像不受此约束——前者随本仓检出一同变化，后者由摘要
   另行约束。
17. 每个 ``runs-on:`` 必须落在 ``tools/nightly/manifest.yaml`` 的
   ``runner.labels`` 集合内。运行器版本此前散落在两处：``ceeea8e`` 把
   workflow 全部钉到 ``ubuntu-24.04``，而 nightly 契约清单仍写浮动标签，
   靠 run 40864072696 失败之后人工对齐。同一个事实只允许一个取值，改一侧
   就必须同时改另一侧，否则本地一秒即可发现，而不是等云端预热完再报。
   多架构矩阵的 job 写成 ``runs-on: ${{ matrix.runner }}``，此时矩阵
   ``include`` 里每一项的 ``runner`` 取值都必须已登记——表达式只是把
   取值搬到同一文件的另一处，登记判据不因此放宽。
18. 门禁、库、工具与 workflow 都不得由名称形状推语义：不得把「标签以
   ``-latest`` 结尾」当成「托管运行器」，也不得在比较、``case`` 匹配或
   GitHub 表达式里写 ``*-latest``。托管运行器的两种合法写法（``ubuntu-24.04``
   与 ``ubuntu-latest``）都表示托管，自托管标签则任意命名——形状与语义
   之间没有蕴含关系。0.0.3 的 run 40864072696 就是这样把自托管的
   ``-latest`` 标签判成托管，随后按托管上限去等一个永远不会到来的空位。
   制品类型（``.asc``/``.rpm``/``.ko``）与包名前缀是命名契约，不在此列。
19. 调用 ``ci/ci.sh remote-sync`` 必须显式给出 ``--kind``。门禁缺省按
   ``heads`` 查 ``refs/heads/<ref>``，而 ``github.ref_name`` 把 ``refs/``
   前缀剥掉之后标签与分支无法区分：标签派发时它去查根本不存在的
   ``refs/heads/v0.0.4``，判负为「无此分支」（run 42335415156 即如此，
   代价是整轮组装在第一步就落空）。命名空间是调用方的已知事实，必须由
   调用方写明，而不是让门禁去猜。
20. 每个 ``ci/gates/*.sh`` 都必须有执行入口：workflow、``ci/lint.sh`` 或
   其它门禁里的 ``ci/ci.sh <gate>``、直接 ``bash .../ci/gates/<gate>.sh``，
   或在 ``ci/baseline/gate-owners.tsv`` 登记。同名的
   ``ci/tests/test_<gate>.sh`` 只是回归夹具，不算执行入口——第 21 条要求
   每个门禁都有夹具，若夹具也算调用方，这条规则就对所有门禁恒真。
   反向同样成立：登记的每个名字都要
   有对应的 ``ci/gates/<name>.sh``，且每行列数恰好为 3，否则改名之后登记
   悬空，读者仍以为它有人执行。缺了这条，门禁会静默漂成无人执行的文档：
   当前树里 alk-size、system-inventory、session-switch 与 closure-pool 四个
   脚本没有自动调用方，判据再对也拦不住任何合入，直到有人重读目录才发现。
21. 每个 ``ci/gates/*.sh`` 必须有同名夹具 ``ci/tests/test_<name>.sh``（至少
   一条负向与一条正向），或在 ``ci/baseline/gate-fixtures.tsv`` 登记豁免。
   登记项须指向真实门禁、类别取自 static/daemon/host/build，且补上夹具后
   删除该行。只有正向一侧的门禁在真实树上常年为绿，判负路径从未被触发；
   判据写反、退出码漂移都看不出来，等同于没有判据。
22. ``.github/workflows/README.md`` 第 3 节每个流水线登记的作业名，必须与
   对应 YAML 的 ``jobs:`` 键逐项一致（含顺序）；漏登记、多登记与改名都
   判红。第 3 节是排障时判断「失败该归到哪个作业」的第一读面：作业拆开
   或合并之后表格不跟着改，读者会按一个已经不存在或已改名的作业去找
   日志，归属结论就指向了错的地方。``os-chk-verify`` 拆成三个作业后表格
   仍长期只写一个，正是这条规则要拦住的形态。
23. 跑「构建 cloudnative」门禁的作业，其 ``ci/ci.sh submodules --read``
   必须含 kernel。cloudnative 在 configure 阶段就要求整棵树的契约头
   ``kernel/include/uapi/linux/airymax/ipc.h``（agentctl 读它），读点少了
   kernel，作业要等到 CMake 才以一句找不到头文件终止，结论指向 CMake，
   而根因在 YAML 的读点。哪些门禁构建 cloudnative，从 ``ci/gates/*.sh``
   的 ``airy_build_test … cloudnative`` 现场取，新增门禁自动纳入，不在
   这里点名单。
24. 每个 workflow 的矩阵展开实例数 ≤ 预算，且 ``strategy.matrix`` 必须
   是静态列表。job 数只数「写了几条作业」，一条 24 格矩阵照样只算一个；
   真正决定排队长度与失败面的是实例数。实例按 Actions 的 include/exclude
   合并语义精确展开，``matrix: ${{ fromJSON(...) }}`` 直接判负——实例数
   取决于运行时输入时，棘轮无从设限，评审也看不出这一轮会排多少格。
25. 表达式只产出值，不产出参数 token：禁止 ``format('--opt {0}', inputs.x)``
   与 ``A && '' || B``。前者把一个可能含空格的字符串拼成未加引号的选项，
   shell 会按空格拆成多个参数；后者在 A 为真时仍取 B（空串在 Actions
   表达式里是假值），「某种模式下少传一项」的行为因此固定成相反的一侧，
   而日志里看不出任何异常。字符串输入须整值传入（``env:`` 或加引号的
   表达式），布尔输入才允许决定一个文字旗标在不在。

26. job 级 ``if:`` 只能引用 ``github``、``needs``、``vars``、``inputs`` 四个
   上下文。GitHub 的可用性表对 ``jobs.<job_id>.if`` 只登记这四个；引用
   ``matrix``、``steps``、``env``、``secrets`` 等会让整条 workflow 在解析
   期被判非法——不是某个作业失败，而是每次 push 都产生一条 0 作业、结论
   为失败的运行，运行名退化成文件路径，日志也无处可取。``payload-seed``
   自 §17.24.88 起就长期处于这个形态：作业级 ``if`` 里写着
   ``contains(needs.probe.outputs.missing_archs, matrix.arch)``，于是定时
   预热从未起跑，而失败信息里没有任何指向 YAML 的线索。要按矩阵格取舍，
   把同一个表达式下移到该作业的每个 step（step 级 ``if`` 允许 ``matrix``），
   代价只是未命中的格起来空转几秒。

27. 调用仓内脚本的步骤必须排在 ``actions/checkout`` 之后。checkout 之前
   工作区是空目录，``ci/ci.sh`` 一类的调用只会拿到 "No such file or
   directory"（exit 127）：失败信息指向缺文件，根因却是步骤顺序，一轮
   镜像装配在第一个步骤就落空，后续各腿全部因为拿不到产物而连带失败。
   本轮 image-build 运行 49157827494 即如此——输入校验步骤被上移到
   checkout 之前，两条架构的 ISO 都没产出。仓外工具（``git``、``curl``、
   ``python3``）不受此限，判据只看仓内路径的调用。

28. 声明了 ``paths`` 的 workflow，只要步骤里调用 ``ci/ci.sh``，触发面就必须
   同时覆盖 ``ci/ci.sh`` 与 ``ci/lib/``。分发器与共享库是所有门禁的共同入口：
   改一行只被 ``os-chk`` 与 ``gate-set`` 看到、其余门禁不重跑，判据就会在
   「分发器变了但流水线没起」的窗口里静默失效。宽泛写法 ``ci/**`` 与
   ``ci/*`` 视为已覆盖；无 ``paths``（全量触发或仅手动派发）不受此限。

29. 作业读点与触发 paths 必须覆盖所调门禁实际读取的子模块。哪些门禁读哪个
   子模块登记在 ``ci/baseline/gate-reads.tsv``；门禁间接调用的其它门禁按
   调用闭包展开，``c-verify --module <子模块>`` 的动态读点也计入。作业须用
   ``submodules: recursive``、``ci/ci.sh submodules --assemble``（覆盖全部）
   或 ``--read <集合>``（裸调用默认 ``distro system``）覆盖读点并集，否则
   构建要等到缺头文件或空目录才失败；声明了 ``paths`` 的 workflow 还必须在
   每个带 paths 的触发器里列出这些子模块目录，否则子模块改动不会触发判据。
   读点少一项，门禁对真实改动是失明的；paths 少一项，门禁在该改动上根本
   不会被询问。

为什么需要它：这些约束此前只存在于文档里，没有执行者。78 段内联 shell
就是这样一段段长出来的——每一次单看都合理，合起来就没有人能在本地验证。
"""

from __future__ import annotations

import itertools
import re
import subprocess
import sys
from collections import Counter
from functools import partial
from operator import itemgetter
from pathlib import Path

import yaml
from yaml.nodes import MappingNode, SequenceNode

ROOT = Path(__file__).resolve().parent.parent.parent
WORKFLOWS = ROOT / ".github" / "workflows"
BUDGETS = ROOT / "ci" / "baseline" / "workflow-budgets.txt"
# 门禁归属登记：没有自动调用方的门禁必须在这里写清为什么只能手工执行。
GATE_OWNERS = ROOT / "ci" / "baseline" / "gate-owners.tsv"
# 夹具豁免登记：判据读取宿主现场或构建产物时，写清为什么造不出坏输入。
GATE_FIXTURES = ROOT / "ci" / "baseline" / "gate-fixtures.tsv"
# 门禁读点台账：workflow 作业的 checkout 读点与 paths 对照的唯一事实源。
GATE_READS = ROOT / "ci" / "baseline" / "gate-reads.tsv"
LINT = ROOT / "ci" / "lint.sh"
TESTS = ROOT / "ci" / "tests"

# 所有 workflow 都适用的禁令：(正则, 应改用的入口)
ALWAYS_FORBIDDEN = [
    (re.compile(r"\bapt-get\b"), "ci/lib/apt.sh apt_sync/apt_install"),
    (re.compile(r"\bpip3?\s+install\b"), "ci/lib/pyenv.sh pyenv_ensure"),
    (re.compile(r"\bnpm\s+(?:install|i)\b"), "门禁自备工具链（sdk-verify --lang ts）"),
]

# 内联预算为 0 的文件里不允许再出现的模式：(正则, 应改用的 gate)
FORBIDDEN = [
    (re.compile(r"/usr/share/dotnet"), "ci/lib/host.sh free_disk"),
    (re.compile(r"docker\s+load"), "ci/ci.sh container-load"),
    (re.compile(r"sha256sum\s+-c"), "ci/ci.sh iso-checksum | image-verify"),
    (re.compile(r"AIRYMAX-TAP\|"), "ci/ci.sh tap-extract"),
]

RUN_BLOCK = re.compile(r"^(\s*)(?:-\s*)?run:\s*[|>]")
RUN_LINE = re.compile(r"^\s*(?:-\s*)?run:\s*(\S.*)$")
# GitHub 表达式由 Actions 求值，不是 shell：先剥掉再判，否则每个「按输入
# 拼参数」的 gate 调用（`${{ cond && '--x' || '' }}`）都会被误判为内联逻辑。
EXPR = re.compile(r"\$\{\{.*?\}\}")
# 单行 run 里的 shell 组合：串接、管道、命令替换与重定向。单个 gate 调用
# 没有这些形态，只是派遣；出现其中任何一个，判据就已经写进了 YAML。
SHELL_OP = re.compile(r"&&|\|\||[;|`]|\$\(|>>?(?!=)")

# 命名约定：kebab-case 文件名，顶层 name: 与文件同名词。
NAME_FILE = re.compile(r"^[a-z0-9]+(?:-[a-z0-9]+)*\.yml$")
NAME_TOP = re.compile(r"^name:\s*(\S+)\s*$", re.MULTILINE)

CILIB = ROOT / "ci" / "lib"
CIGATES = ROOT / "ci" / "gates"
SOURCE_LIB = re.compile(r"lib/([a-z0-9_-]+)\.sh")
FUNC_DEF = re.compile(r"^([a-z][a-z0-9_]*)\(\)", re.MULTILINE)
# 命令位：行首，或 if/then/elif/else/while/until/do 之后，或 && || ; | 之后。
# 名字后紧跟 = 的是变量赋值（`bad=0` 这类累加器），不是函数调用；不排除
# 会把「门禁自己记账」误报成「调用了没 source 的库函数」。
FUNC_CALL = re.compile(
    r"(?:^|[;&|]\s*|\b(?:if|then|elif|else|while|until|do)\s+)"
    r"([a-z][a-z0-9_]*)(?![\w=])", re.MULTILINE)

# 权限与并发：只看列 0 的顶层键，避免把 job 内同名片段当成顶层声明。
TOP_PERM = re.compile(r"^permissions:", re.MULTILINE)
PERM_WILD = re.compile(
    r"^\s*(?:permissions:\s*write-all|\*:\s*(?:read|write))\s*$", re.MULTILINE)
TOP_CONC = re.compile(r"^concurrency:", re.MULTILINE)
CANCEL_IN = re.compile(r"^  cancel-in-progress:\s*(.+?)\s*$", re.MULTILINE)
PR_TRIGGER = re.compile(r"^  pull_request(?:_target)?:", re.MULTILINE)
# 触发器段内的三类行：新增 paths: 段、切到同级键、paths 条目。判据只认
# 手写的四空格缩进，故不交给 YAML 解析器（``on`` 会被读成布尔真值）。
TRIG_PATHS = re.compile(r"^\s+paths:\s*$")
TRIG_SUB = re.compile(r"^\s+[\w-]+:")
TRIG_ITEM = re.compile(r"^\s+-\s*'?([^'\s]+)'?\s*$")
PATH_RUN = re.compile(
    r"^[^\S\n]+paths:[^\S\n]*\n"
    r"((?:(?!^[^\S\n]+[\w-]+:)[\s\S])*)", re.MULTILINE)
PATH_ITEM = re.compile(
    r"^[^\S\n]+-[^\S\n]*'?([^'\s]+)'?[^\S\n]*$", re.MULTILINE)
JOB_TIMEOUT = re.compile(r"^    timeout-minutes:\s*\S")
# 一级 job 名：two-space 缩进的 ``<name>:``，不含值。
JOB_HEAD = re.compile(r"^  ([A-Za-z0-9_-]+):\s*$")

# 门禁引用：ci/ci.sh 后面紧跟的门禁名（``--list``、``-h`` 等选项不算）。
GATE_REF = re.compile(r"ci/ci\.sh[\"']?\s+([a-z][a-z0-9-]*)(?![./\w-])")
# 直接执行：``bash .../ci/gates/<name>.sh``。只认 bash/sh 命令位的调用，
# 赋值与注释里出现的路径不是执行者。
GATE_RUN = re.compile(
    r"(?:^|[;&|]|\b(?:if|then|do|else))\s*(?:bash|sh)\s+[^#\n]*?ci/gates/([a-z0-9-]+)\.sh",
    re.MULTILINE)
# 编排表条目：gate-set.sh 的 STEPS 由 ``bash ci/ci.sh "${argv[@]}"`` 执行，
# 门禁名只出现在表里，须按表格式识别；否则真实执行者会被判成孤儿。
SET_SPEC = re.compile(r"^\s*'QG-\d+\|([a-z0-9-]+)(?:\s|')", re.MULTILINE)
GATE_USAGE = re.compile(r"^# 用法:", re.MULTILINE)

# 构建 cloudnative 的门禁调用：读点集合的必要性由门禁正文现场决定，不按
# 名字点名单，新增门禁自动纳入第 23 条。
CN_BUILD = re.compile(r"^\s*airy_build_test\s+\S+\s+\S+\s+cloudnative\s*$",
                      re.MULTILINE)
# 作业内的读点声明：``ci/ci.sh submodules --read <子仓>...``。
READ_SET = re.compile(r"submodules\s+--read\s+([^\n#]*)")
# 子模块读点的四种写法的现场形态：checkout 选项、全量装配、按需读取、裸调用。
SUB_REC = re.compile(r"submodules:\s*['\"]?recursive['\"]?\b")
SUB_CALL = re.compile(r"ci/ci\.sh[\"']?\s+submodules\b([^\n]*)")
CV_MOD = re.compile(
    r"ci/ci\.sh[\"']?\s+c-verify\b[^\n]*?--module\s+([a-z][a-z0-9-]*)")
DEFAULT_READS = frozenset({"distro", "system"})
BREAK_TOK = re.compile(r"^[-#]|[;&|$`]")

# 供应链：uses: 只认 40 位提交 SHA，且要带 ``# <版本>`` 溯源注释。
USES = re.compile(r"^(\s*)(?:- )?uses:\s*(\S+)\s*(#\s*\S+)?\s*$")
USES_REMOTE = re.compile(
    r"^(\s*)(?:- )?uses:\s*(?!\./|docker://)(\S+)\s*(#\s*\S+)?\s*$")
PINNED = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._/-]*@[0-9a-f]{40}$")

# 运行器：只认钉版镜像标签（ubuntu-24.04）。浮动标签会在本仓一行未改的
# 情况下换掉编译器、shellcheck 与 Python 版本，门禁结论就取决于跑的那天。
RUNS_ON = re.compile(r"^\s*runs-on:\s*(.+?)\s*$", re.MULTILINE)
# 架构限定的托管标签与基标签同属钉版：后缀只区分指令集。
RUNNER_TAG = re.compile(r"^[a-z]+-\d{2}\.\d{2}(?:-arm)?$")
# 矩阵取值由 strategy.matrix.include 承载，登记判据在 wf_label_rule 里补判。
MATRIX_RUNNER = re.compile(r"^\$\{\{\s*matrix\.runner\s*\}\}$")

# 运行器版本的唯一事实源：nightly 契约清单的 runner.label / runner.labels。
NIGHTLY = ROOT / "tools" / "nightly" / "manifest.yaml"
RUNNER_ONE = re.compile(r"^  label:\s*(\S+)\s*$")
RUNNER_ITEM = re.compile(r"^    -\s*(\S+)\s*$")
# 矩阵 include 条目里的 runner 键：既可写成 ``- runner: X``，也可与其它键
# 并列写在条目内。
INCLUDE_RUNNER = re.compile(r"^\s*(?:-\s*)?runner:\s*(\S+)\s*$")

# 多远程同 sha 门禁的调用点：命名空间（heads/tags）只能由调用方给出。
REMOTE_SYNC = "ci/ci.sh remote-sync"

# 仓内脚本调用：首段是仓库顶层真实目录，且带至少一个后续路径段。checkout
# 之前工作区是空目录，这类调用只可能 exit 127，因此顺序即判据。
REPO_PATH = re.compile(
    r"(?<![\w./-])(?:ci|distro|system|services|sdk|memory|security|cognition"
    r"|cloudnative|kernel|tools|tests-linux)/[\w./-]+")
CHECKOUT = "actions/checkout"

# 形状推语义：把「名字长什么样」当成「它是什么」。托管与否只有清单的字段
# 能回答，标签形状与语义之间没有蕴含关系。
LATEST_SHAPE = [
    (re.compile(r"""\.endswith\(\s*['"]-latest['"]"""), "endswith('-latest')"),
    (re.compile(r"""\bin\s+['"]?\*-latest"""), "case 匹配 *-latest"),
    (re.compile(r"""[=!]=\s*['"]?\*-latest"""), "比较 *-latest"),
    (re.compile(r"""(?:contains|startsWith|endsWith)\([^)]*['"]-latest['"]"""),
     "表达式 contains/endsWith '-latest'"),
    (re.compile(r"""['"]-latest['"]\s+in\b"""), "'-latest' in"),
]

# 文件名词族：*-verify 是阻断型门禁，其余只能是生命周期名。
LIFECYCLE = ("image-build", "nightly", "release", "payload-seed")

# 文档一致性：模块 docstring 的规则号 ↔ README 第 4 节表格首列的规则号。
RULE_DOC = re.compile(r"^(\d+)\. ", re.MULTILINE)
RULE_ROW = re.compile(r"^\|\s*([\d,\s]+?)\s*\|")

# 表达式空真分支：Actions 表达式按 JavaScript 真值判真假，空串为假，因此
# `A && '' || B` 在 A 为真时仍取 B。「真时不传参数」不能用这个形状。
FALSY_BRANCH = re.compile(r"&&\s*''\s*\|\|")
# 字符串输入拼成选项：`format('--opt {0}', inputs.x)` 求值后是一个未加引号
# 的 token，含空格的输入会被 shell 拆成多个参数。
FMT_OPTION = re.compile(r"format\(\s*['\"]--")
# 作业级 if：四空格缩进且值是单行。step 级 if 在六空格以下，不会被这里命中；
# 作业级 if 的可用上下文只有 github/needs/vars/inputs（GitHub «Contexts
# reference» 的可用性表），写进别的上下文整条 workflow 都判非法。
JOB_IF = re.compile(r"^    if:\s*(\S.*?)\s*$", re.MULTILINE)
JOB_IF_CTX = frozenset({"github", "needs", "vars", "inputs"})
# 表达式里的上下文引用：取点号链的**首段**（``needs.plan.result`` 的上下文是
# ``needs``，不是 ``plan``）。判前先剥掉引号内的文本，否则标签名 v0.0.5 里的
# v0 会被当成命名空间。
CTX_CHAIN = re.compile(r"\b([A-Za-z][A-Za-z0-9_-]*)(?:\.[A-Za-z0-9_.-]+)+")
QUOTED = re.compile(r"'[^']*'|\"[^\"]*\"")

# 第 3 节流水线清单：``| `file.yml` | `job`、`job` | …``。只取第二列，
# 后两列是自由文本，其中的反引号写的是路径与门禁名，不参与作业归属。
DOC_ROW = re.compile(r"^\|\s*`([A-Za-z0-9][A-Za-z0-9._-]*\.yml)`\s*\|([^|]*)\|")


def _block_after(lines: list[str], start: int, indent: int) -> int:
    """run 块正文的结束下标：首个非空且缩进不深于块头的行。"""
    return next((i for i in range(start + 1, len(lines))
                 if all((lines[i].strip(),
                         len(lines[i]) - len(lines[i].lstrip()) <= indent))),
                len(lines))


def _inline_unit(line: str) -> bool:
    """单行 ``run:`` 是否含 shell 组合（先剥 Actions 表达式）。"""
    m = RUN_LINE.match(line)
    if m is None:
        return False
    return SHELL_OP.search(EXPR.sub("", m.group(1))) is not None


def count_inline(text: str) -> int:
    """统计内联 shell 单元：块形态与带 shell 组合的单行 ``run:``。

    块形态按缩进找段尾；单行形态只看该行本身。``${{ … }}`` 是 Actions 的
    表达式，剥掉之后再判组合，免得把「按输入拼参数」误当成 shell 逻辑。
    """
    lines = text.splitlines()
    units, i = 0, 0
    while i < len(lines):
        m = RUN_BLOCK.match(lines[i])
        if m is not None:
            units += 1
            i = _block_after(lines, i, len(m.group(1)))
            continue
        units += int(_inline_unit(lines[i]))
        i += 1
    return units


def _job_marks(rows: list[tuple[int, str]]) -> list[tuple[int, str]]:
    """jobs 段内一级 job 头的位置与名字。"""
    return [(i, hit.group(1)) for i, (_, s) in enumerate(rows)
            if (hit := JOB_HEAD.match(s)) is not None]


def job_rows(text: str) -> list[tuple[str, int, list[tuple[int, str]]]]:
    """按 ``jobs:`` 解析一级 job：返回 (job 名, 首行行号, [(行号, 正文行)])。

    ``jobs:`` 的段切分与触发器、矩阵共用 block_at：三处都是「首个键到下一个
    同/浅缩进键为止」，各写一份会把空行与顶格注释的处理方式拖成三套。
    行号随行返回：步骤顺序、门禁归属这类判据的位置即语义，报错必须指到行。
    """
    rows = block_at(text, "jobs")
    marks = _job_marks(rows)
    ends = [i for i, _ in marks[1:]] + [len(rows)]
    return [(name, rows[i][0], rows[i + 1:end])
            for (i, name), end in zip(marks, ends)]


def job_blocks(text: str) -> list[tuple[str, int, list[str]]]:
    """只要正文的形态：任务数、超时与门禁归属都按正文判，不关心行号。"""
    return [(job, no, list(map(itemgetter(1), rows)))
            for job, no, rows in job_rows(text)]


def count_jobs(text: str) -> int:
    """统计 ``jobs:`` 下的一级 job 名。"""
    return len(job_blocks(text))


def _as_map(node) -> dict:
    """把映射节点摊成 {键: 值节点}；非映射一律当空映射。"""
    if not isinstance(node, MappingNode):
        return {}
    return {k.value: v for k, v in node.value}


def _as_vals(node) -> list:
    """标量取值；序列节点摊平，映射节点原样留给 include 的合并判据。"""
    if not isinstance(node, SequenceNode):
        return [node.value]
    return [v.value for v in node.value]


def _fits(combo: dict, entry: dict) -> bool:
    """条目的每个键都要么不存在、要么取值相同，才算能并进这个组合。"""
    return all(combo.get(k, v) == v for k, v in entry.items())


def _merge(combos: list[dict], entry: dict) -> bool:
    """把一条 include 并入某个组合；无处可并时返回 False。

    合并条件与 Actions 一致：条目不覆盖该组合已有的任何同名键（既有维度
    取值，也有先前 include 写入的键）。没有维度时组合集合为空，include 自己
    就是组合，故直接追加。
    """
    for combo in combos:
        if _fits(combo, entry):
            combo.update(entry)
            return True
    return False


def _cross(dims: list[tuple[str, list]]) -> list[dict]:
    """维度笛卡尔积；没有维度时得到一个空组合，供 include 追加。"""
    keys = list(map(itemgetter(0), dims))
    return [dict(zip(keys, pick))
            for pick in itertools.product(*map(itemgetter(1), dims))]


def _sieve(combos: list[dict], exc: list[dict]) -> list[dict]:
    """按 exclude 逐条剔除：命中条目全部键值对的组合整条移出。"""
    for entry in exc:
        combos = [c for c in combos if not _fits(c, entry)]
    return combos


def _expand(dims: list[tuple[str, list]], inc: list[dict],
            exc: list[dict]) -> int:
    """按 Actions 语义展开矩阵：维度笛卡尔积，再并入 include、剔除 exclude。"""
    combos = _cross(dims)
    for entry in inc:
        if not _merge(combos, entry):
            combos.append(dict(entry))
    return len(_sieve(combos, exc))


def _dim_pairs(matrix: MappingNode) -> list[tuple[str, list]]:
    """矩阵的维度取值：排除 include/exclude，且只取静态序列。"""
    return [(k.value, _as_vals(v)) for k, v in matrix.value
            if all((k.value not in ("include", "exclude"),
                    isinstance(v, SequenceNode)))]


def _job_count(spec) -> int:
    """单个 job 的实例数；静态矩阵按 Actions 语义展开。"""
    matrix = _as_map(_as_map(spec).get("strategy")).get("matrix")
    if matrix is None:
        return 1
    if not isinstance(matrix, MappingNode):
        raise ValueError("矩阵不是静态列表")
    return _expand(_dim_pairs(matrix), _entries(matrix, "include"),
                   _entries(matrix, "exclude"))


def job_instances(text: str) -> int:
    """矩阵展开后的作业实例总数。

    只看静态矩阵：``matrix: ${{ fromJSON(...) }}`` 的实例数取决于运行时输入，
    棘轮对它无从设限，故判负并要求写成显式列表。维度与 ``include``/
    ``exclude`` 的展开按 Actions 的合并语义做，不按行数点条目——本文件的
    预算本来就该拦「多加了一条腿」这件事。
    """
    jobs = _as_map(_as_map(yaml.compose(text)).get("jobs"))
    return sum(map(_job_count, jobs.values()))


def _entries(matrix: MappingNode, key: str) -> list[dict]:
    """取出 ``include`` / ``exclude`` 的条目：每项是一层键到标量的映射。"""
    for k, v in matrix.value:
        if all((k.value == key, isinstance(v, SequenceNode))):
            return [{kk.value: _as_vals(vv)[0] for kk, vv in item.value}
                    for item in v.value]
    return []


def wild_lines(text: str) -> list[tuple[int, str]]:
    """权限通配行：``write-all`` 与 ``*: write`` 让令牌范围不再可审。"""
    return [(no, s) for no, s in enumerate(text.splitlines(), 1)
            if PERM_WILD.search(s)]


def perm_errors(name: str, text: str) -> list[str]:
    """顶层 ``permissions:`` 须显式声明，且逐项列出。"""
    errors: list[str] = []
    if not TOP_PERM.search(text):
        errors.append(f"{name}: 缺少顶层 permissions:（须显式声明 contents: read 起的权限集）")
    for no, s in wild_lines(text):
        errors.append(f"{name}:{no}: 权限通配（{s.strip()}），须逐项列出")
    return errors


def timeout_errors(name: str, text: str) -> list[str]:
    """每个 job 都要有 ``timeout-minutes:``：缺省 360 分钟等于没有上限。"""
    return [f"{name}:{no}: job {job} 缺少 timeout-minutes（默认 360 分钟等于无上限）"
            for job, no, body in job_blocks(text)
            if not any(JOB_TIMEOUT.match(s) for s in body)]


def conc_errors(name: str, text: str) -> list[str]:
    """PR 触发的 workflow 必须按 PR 取消旧轮，否则旧结论会与新 HEAD 抢额度。"""
    if not PR_TRIGGER.search(text):
        return []
    if not TOP_CONC.search(text):
        return [f"{name}: PR 触发但缺少顶层 concurrency:"]
    m = CANCEL_IN.search(text)
    if m is None or m.group(1) != "true":
        return [f"{name}: PR 触发的 concurrency 须 cancel-in-progress: true"]
    return []


def check_policy(name: str, text: str) -> list[str]:
    """最小权限、job 级超时、PR 并发：三条都是「缺了就静默退化」的默认值。"""
    return perm_errors(name, text) + timeout_errors(name, text) + conc_errors(name, text)


def load_budgets() -> dict[str, tuple[int, int, int]]:
    out: dict[str, tuple[int, int, int]] = {}
    for raw in BUDGETS.read_text().splitlines():
        line = raw.split("#", 1)[0].strip()
        if not line:
            continue
        parts = line.split()
        if len(parts) != 4:
            raise SystemExit(f"ci/baseline/workflow-budgets.txt 格式错误: {raw!r}")
        name, inline, jobs, inst = parts
        out[name] = (int(inline), int(jobs), int(inst))
    return out


def head_inline(name: str) -> int | None:
    """git HEAD 中同一文件的内联块数；不在版本控制里则返回 None。"""
    try:
        blob = subprocess.run(
            ["git", "-C", str(ROOT), "show", f"HEAD:.github/workflows/{name}"],
            capture_output=True, text=True, check=True,
        ).stdout
    except (subprocess.CalledProcessError, FileNotFoundError):
        return None
    return count_inline(blob)


def trigger_paths(text: str, key: str) -> list[str]:
    """取出某个触发器下 ``paths:`` 的条目。

    只认同级缩进的键切换，不引入 YAML 解析器：workflow 的实际形态是手写的
    四空格缩进，PyYAML 会把 ``on`` 读成布尔真值，反而多一层歧义。段的切分
    与 ``matrix.include`` 共用 block_at：两处都是「首个 ``key:`` 到下一个
    同/浅缩进键为止」，各写一份会把注释与空行的处理方式再度拉开。
    """
    return path_items([s for _, s in block_at(text, key)])


def path_items(block: list[str]) -> list[str]:
    """块内 ``paths:`` 段的条目；同级键截断段落，空白与注释行跳过。"""
    text = "\n".join(block)
    return [m.group(1)
            for run in PATH_RUN.findall(text)
            for m in PATH_ITEM.finditer(run)]


def _in_submodule(name: str, key: str, paths: list[str]) -> list[str]:
    """判据路径不得伸进子模块内部；列目录名本身是对的。"""
    errors: list[str] = []
    for p in paths:
        for d in submodule_paths():
            # 列子模块目录名本身是对的（gitlink 指针变化就长这样），
            # 错的只有伸进内部的 glob。
            if p.startswith(d + "/"):
                errors.append(
                    f"{name}: {key} 判据 {p} 落在子模块 {d} 内部，"
                    "父仓 diff 只呈现目录名，该 glob 永不命中")
    return errors


def check_triggers(name: str, text: str) -> list[str]:
    """PR 判据必须是 post-merge 判据的子集，且不得落进子模块内部。"""
    pr = trigger_paths(text, "pull_request")
    push = trigger_paths(text, "push")
    errors = [
        f"{name}: pull_request 判据 {p} 未进入 push 判据（合并后不再校验）"
        for p in pr if push and p not in push
    ]
    for key, paths in (("pull_request", pr), ("push", push)):
        errors.extend(_in_submodule(name, key, paths))
    return errors


def shared_missing(paths: list[str], need: str) -> bool:
    """paths 是否覆盖共享入口 need（ci/ci.sh 或 ci/lib/）。"""
    if any(p in ("ci/**", "ci/*", "**") for p in paths):
        return False
    if need == "ci/ci.sh":
        return "ci/ci.sh" not in paths
    return not any(p.startswith("ci/lib/") for p in paths)


def check_shared(name: str, text: str) -> list[str]:
    """调用分发器的 workflow，paths 必须覆盖分发器与共享库。"""
    if "ci/ci.sh" not in code_lines(text):
        return []
    errors: list[str] = []
    for key in ("pull_request", "push"):
        paths = trigger_paths(text, key)
        if not paths:
            continue
        errors.extend(
            f"{name}: {key} 判据未覆盖共享入口 {need}"
            "（调用 ci/ci.sh 的流水线须随分发器与库一起重跑）"
            for need in filter(partial(shared_missing, paths),
                               ("ci/ci.sh", "ci/lib/")))
    return errors


def submodule_paths() -> list[str]:
    """父仓子模块目录名：.gitmodules 是唯一事实源。"""
    path = ROOT / ".gitmodules"
    if not path.exists():
        return []
    return re.findall(r"^\s*path\s*=\s*(\S+)\s*$", path.read_text(), re.MULTILINE)


def check_name(name: str, text: str) -> list[str]:
    """命名约定：kebab-case 文件名，且顶层 ``name:`` 与文件同名词。"""
    if not NAME_FILE.match(name):
        return [f"{name}: 文件名须为 kebab-case 的 <scope>[-<scope>…].yml"]
    stem = name[:-4]
    m = NAME_TOP.search(text)
    if m is None:
        return [f"{name}: 缺少顶层 name:（须等于文件名 {stem}）"]
    if m.group(1) != stem:
        return [f"{name}: 顶层 name: 为 {m.group(1)}，须等于文件名 {stem}"]
    return []


def check_gate_libs() -> list[str]:
    """门禁只能调用它 source 的库函数，缺失会在构建中途才暴露。"""
    home = lib_home()
    errors: list[str] = []
    for path in gate_scripts():
        errors.extend(lib_calls(path, home))
    return errors


def lib_home() -> dict[str, str]:
    """函数名 → 定义它的 ci/lib 文件名；同名只记最先遍历到的一份。"""
    home: dict[str, str] = {}
    for path in CILIB.glob("*.sh"):
        for name in FUNC_DEF.findall(path.read_text()):
            home.setdefault(name, path.name)
    return home


def gate_scripts() -> list[Path]:
    """受审脚本：ci/gates/*.sh 与分发器 ci/ci.sh。"""
    return sorted(CIGATES.glob("*.sh")) + [ROOT / "ci" / "ci.sh"]


def code_lines(text: str) -> str:
    """去掉整行注释：注释里提到的调用不算调用。"""
    return "\n".join(
        "" if line.lstrip().startswith("#") else line
        for line in text.splitlines())


def lib_calls(path: Path, home: dict[str, str]) -> list[str]:
    """列出该脚本里既未定义、也未 source 的库函数调用。"""
    text = path.read_text()
    sourced = set(SOURCE_LIB.findall(text))
    local = set(FUNC_DEF.findall(text))
    rel = path.relative_to(ROOT)
    errors: list[str] = []
    for name in sorted(set(FUNC_CALL.findall(code_lines(text)))):
        lib = home.get(name)
        if lib is None or name in local or lib[:-3] in sourced:
            continue
        errors.append(f"{rel}: 调用 {name}() 但未 source ci/lib/{lib}")
    return errors


def check_gate_refs(name: str, text: str) -> list[str]:
    """引用的门禁必须存在且自带 ``# 用法:`` 头（分发器按文件名解析）。

    只看正文行：说明性的注释里写一个门禁名是常态（解释某一步为什么必须
    排在 checkout 之后就会写），把它当调用会在评审改注释时判红。
    """
    errors: list[str] = []
    for gate in sorted(set(GATE_REF.findall(code_lines(text)))):
        path = CIGATES / f"{gate}.sh"
        if not path.exists():
            errors.append(
                f"{name}: 调用 ci/ci.sh {gate}，但 ci/gates/{gate}.sh 不存在"
                "（分发器会以 exit 2 终止）")
            continue
        if not GATE_USAGE.search(path.read_text()):
            errors.append(
                f"{name}: 门禁 {gate} 缺少「# 用法:」头，ci/ci.sh --list 会漏项")
    return errors


def cn_gates() -> set[str]:
    """构建 cloudnative 的门禁名：从门禁正文取，不按名字点名单。"""
    return {p.stem for p in CIGATES.glob("*.sh")
            if CN_BUILD.search(code_lines(p.read_text()))}


def body_calls(body: list[str]) -> set[str]:
    out: set[str] = set()
    for line in body:
        out.update(GATE_REF.findall(line))
    return out


def body_kernel(body: list[str]) -> bool:
    reads = [r.split() for r in READ_SET.findall("\n".join(body))]
    return any("kernel" in r for r in reads)


def read_errors(name: str, text: str) -> list[str]:
    """构建 cloudnative 的作业必须把 kernel 放进读点。

    cloudnative 一次配置整棵树，agentctl 读 [SC] 契约头；少取 kernel 时
    CMake 会在 configure 阶段判负，失败指向的地方是构建系统而不是 YAML。
    判据只看「该作业调用了哪个门禁」，与作业名、门禁名无关。
    """
    need = cn_gates()
    errors: list[str] = []
    for job, no, body in job_blocks(text):
        hits = body_calls(body) & need
        if not hits:
            continue
        if body_kernel(body):
            continue
        errors.append(
            f"{name}:{no}: 作业 {job} 跑构建 cloudnative 的门禁 "
            f"{'/'.join(sorted(hits))}，读点须含 kernel"
            "（agentctl 读 kernel/include/uapi/linux/airymax/ipc.h）")
    return errors


def parse_owners() -> tuple[dict[str, tuple[str, int]], list[str]]:
    """读门禁归属登记：名字 → (归属类型, 行号)，另返回格式错误。

    制表符恰好三列；``#`` 开头与空行是注释。行号一并返回，反向校验才能
    指出是哪一行登记悬空。注释剔除沿用 code_lines，与 workflow 侧同一口径。
    """
    if not GATE_OWNERS.exists():
        return {}, []
    rel = GATE_OWNERS.relative_to(ROOT)
    owners: dict[str, tuple[str, int]] = {}
    errors: list[str] = []
    for no, raw in enumerate(code_lines(GATE_OWNERS.read_text()).splitlines(), 1):
        parts = raw.split("\t")
        if not raw.strip():
            continue
        if len(parts) != 3:
            errors.append(
                f"{rel}:{no}: 列数须为 3（门禁名/归属类型/理由），实际 {len(parts)}")
            continue
        owners[parts[0].strip()] = (parts[1].strip(), no)
    return owners, errors


def test_gate(path: Path) -> str:
    """回归夹具名 → 被测门禁名：``test_x_y.sh`` 对应门禁 ``x-y``。"""
    return path.stem[len("test_"):].replace("_", "-")


def gate_callers() -> set[str]:
    """有执行入口的门禁名：workflow、lint.sh 与其它门禁里的真实调用。

    注释里提到的名字不算调用：本判据要回答的是「谁真的执行它」，而不是
    「谁在文中提过它」。同名夹具也不算——它是第 21 条的回归覆盖；若把
    夹具当调用方，第 20 条就对每个有夹具的门禁恒真，孤儿永远判不出来。
    """
    out: set[str] = set()
    for job in (*WORKFLOWS.glob("*.yml"), LINT):
        out.update(GATE_REF.findall(code_lines(job.read_text())))
    for gate in CIGATES.glob("*.sh"):
        text = code_lines(gate.read_text())
        out.update(GATE_REF.findall(text))
        out.update(GATE_RUN.findall(text))
        out.update(SET_SPEC.findall(text))
    return out


def bad_reads(reads: list[str], subs: set[str]) -> list[str]:
    return [s for s in reads if s not in subs]


def read_row(rel: Path, no: int, raw: str,
             subs: set[str]) -> tuple[str, set[str]] | str:
    """解析台账一行：合法返回 (门禁, 读点)，否则返回错误消息。"""
    parts = raw.split("\t")
    if len(parts) != 2:
        return f"{rel}:{no}: 列数须为 2（门禁名/读点），实际 {len(parts)}"
    gate = parts[0].strip()
    if not (CIGATES / f"{gate}.sh").exists():
        return f"{rel}:{no}: 登记的门禁 {gate} 无对应 ci/gates/{gate}.sh"
    reads = parts[1].strip().split()
    if reads == ["-"]:
        reads = []
    bad = bad_reads(reads, subs)
    if bad:
        return (f"{rel}:{no}: 未知子模块读点 {', '.join(bad)}"
                "（须来自 .gitmodules）")
    return gate, set(reads)


def parse_reads() -> tuple[dict[str, set[str]], list[str]]:
    """读门禁读点台账：门禁名 → 直接读取的子模块集合，另返回格式错误。"""
    if not GATE_READS.exists():
        return {}, ["ci/baseline/gate-reads.tsv: 文件不存在（门禁读点台账缺失）"]
    rel = GATE_READS.relative_to(ROOT)
    subs = set(submodule_paths())
    out: dict[str, set[str]] = {}
    errors: list[str] = []
    rows = enumerate(code_lines(GATE_READS.read_text()).splitlines(), 1)
    for no, raw in filter(lambda row: bool(row[1].strip()), rows):
        row = read_row(rel, no, raw, subs)
        if isinstance(row, str):
            errors.append(row)
            continue
        gate, reads = row
        if gate in out:
            errors.append(f"{rel}:{no}: 门禁 {gate} 重复登记")
            continue
        out[gate] = reads
    return out, errors


def gate_needs(gate: str, ledger: dict[str, set[str]],
               cache: dict[str, set[str]]) -> set[str]:
    """门禁及其间接调用门禁的读点并集。"""
    if gate in cache:
        return cache[gate]
    need = set(ledger.get(gate, set()))
    cache[gate] = need
    path = CIGATES / f"{gate}.sh"
    if not path.exists():
        return need
    text = code_lines(path.read_text())
    refs = set(GATE_REF.findall(text))
    refs.update(GATE_RUN.findall(text))
    refs.update(SET_SPEC.findall(text))
    for ref in refs:
        if ref != gate:
            need |= gate_needs(ref, ledger, cache)
    return need


def _read_names(toks: list[str], subs: list[str]) -> set[str]:
    """解析 --read 之后的子模块名，遇到下一个选项或 shell 组合符即止。"""
    out: set[str] = set()
    for tok in toks:
        if BREAK_TOK.search(tok):
            break
        clean = tok.strip("'\"")
        if clean in subs:
            out.add(clean)
    return out


def sub_cover(line: str, subs: list[str]) -> set[str]:
    """一行的 submodules 调用覆盖了哪些子模块。"""
    m = SUB_CALL.search(line)
    if not m:
        return set()
    rest = m.group(1)
    if re.search(r"(?<!\S)--assemble\b", rest):
        return set(subs)
    toks = rest.split()
    if "--read" not in toks:
        return DEFAULT_READS & set(subs)
    return _read_names(toks[toks.index("--read") + 1:], subs)


def job_cover(body: list[str], subs: list[str]) -> set[str]:
    """作业实际覆盖的子模块读点。"""
    out: set[str] = set()
    for line in body:
        if line.lstrip().startswith("#"):
            continue
        if SUB_REC.search(line):
            return set(subs)
        out |= sub_cover(line, subs)
    return out


def job_needs(body: list[str], ledger: dict[str, set[str]],
              cache: dict[str, set[str]],
              subs: list[str]) -> tuple[set[str], set[str]]:
    """作业调用的门禁需要的子模块读点，以及门禁名集合。"""
    need: set[str] = set()
    gates: set[str] = set()
    for line in filter(lambda row: not row.lstrip().startswith("#"), body):
        found = set(GATE_REF.findall(line))
        found.update(GATE_RUN.findall(line))
        gates |= found
        for gate in found:
            need |= gate_needs(gate, ledger, cache)
        need.update(m for m in CV_MOD.findall(line) if m in subs)
    return need, gates


def job_reads(name: str, text: str, ledger: dict[str, set[str]],
              cache: dict[str, set[str]],
              subs: list[str]) -> tuple[list[str], set[str]]:
    """逐个作业核对读点覆盖，返回错误与全部作业的读点并集。"""
    errors: list[str] = []
    all_need: set[str] = set()
    for job, no, body in job_blocks(text):
        need, gates = job_needs(body, ledger, cache, subs)
        if not need:
            continue
        all_need |= need
        miss = sorted(need - job_cover(body, subs))
        if miss:
            errors.append(
                f"{name}:{no}: 作业 {job} 读点不足，缺 {', '.join(miss)}"
                f"（门禁 {'/'.join(sorted(gates))} 读取这些子模块，须由"
                " checkout submodules: recursive 或 ci/ci.sh submodules"
                " --read/--assemble 覆盖）")
    return errors, all_need


def path_hit(paths: list[str], want: str) -> bool:
    return any(p in ("**", "*") for p in paths) or want in paths


def trigger_reads(name: str, text: str, all_need: set[str]) -> list[str]:
    """触发 paths 须覆盖作业读点需要的全部子模块。"""
    errors: list[str] = []
    for key in ("pull_request", "push"):
        paths = trigger_paths(text, key)
        if not paths:
            continue
        for d in sorted(all_need):
            if path_hit(paths, d):
                continue
            errors.append(
                f"{name}: {key} 判据未覆盖子模块 {d}"
                "（作业读点需要它，子模块改动不会触发本流水线）")
    return errors


def check_reads(name: str, text: str) -> list[str]:
    """作业读点与触发 paths 必须覆盖所调门禁需要的子模块。"""
    ledger, parse_errors = parse_reads()
    if parse_errors:
        return []
    subs = submodule_paths()
    cache: dict[str, set[str]] = {}
    errors, all_need = job_reads(name, text, ledger, cache, subs)
    errors += trigger_reads(name, text, all_need)
    return errors


def reads_errors() -> list[str]:
    """台账须覆盖所有有调用方的门禁。"""
    ledger, errors = parse_reads()
    for gate in sorted(gate_callers() - set(ledger)):
        errors.append(
            f"ci/baseline/gate-reads.tsv: 门禁 {gate} 有调用方但未登记读点")
    return errors


def gate_owned() -> list[str]:
    """每个门禁须有调用方或登记；登记项须指向真实门禁。"""
    owners, errors = parse_owners()
    gates = {p.stem for p in CIGATES.glob("*.sh")}
    for name in sorted(gates - gate_callers() - set(owners)):
        errors.append(
            f"ci/gates/{name}.sh: 无调用方且未在 "
            "ci/baseline/gate-owners.tsv 登记（接线，或登记为 manual）")
    for name, (_, no) in owners.items():
        if not (CIGATES / f"{name}.sh").exists():
            errors.append(
                f"ci/baseline/gate-owners.tsv:{no}: 登记的 {name} 没有对应的 "
                f"ci/gates/{name}.sh（改名后登记悬空）")
    return errors


def fx_row(no: int, raw: str,
           classes: set[str]) -> tuple[tuple[str, tuple[str, int]] | None, str | None]:
    cols = raw.split("\t")
    if len(cols) != 3:
        return None, f"ci/baseline/gate-fixtures.tsv:{no}: 列数 {len(cols)} ≠ 3"
    if cols[1] not in classes:
        return None, (f"ci/baseline/gate-fixtures.tsv:{no}: 类别 {cols[1]} 不在 "
                      "static/daemon/host/build")
    return (cols[0], (cols[1], no)), None


def fx_skip(raw: str) -> bool:
    return not raw.strip() or raw.lstrip().startswith("#")


def parse_fixtures() -> tuple[dict[str, tuple[str, int]], list[str]]:
    """夹具豁免登记：三列、类别受限；注释与空行跳过。"""
    exempt: dict[str, tuple[str, int]] = {}
    errors: list[str] = []
    if not GATE_FIXTURES.exists():
        return exempt, [f"{GATE_FIXTURES.name}: 文件不存在，豁免无从对照"]
    classes = {"static", "daemon", "host", "build"}
    for no, s in enumerate(GATE_FIXTURES.read_text().splitlines(), 1):
        if fx_skip(s):
            continue
        item, err = fx_row(no, s, classes)
        if err:
            errors.append(err)
        else:
            exempt[item[0]] = item[1]
    return exempt, errors


def exempt_bad(exempt: dict[str, tuple[str, int]], gates: set[str],
               have: set[str]) -> list[str]:
    out: list[str] = []
    for name, (_, no) in exempt.items():
        if name not in gates:
            out.append(
                f"ci/baseline/gate-fixtures.tsv:{no}: 登记的 {name} 没有对应 "
                "门禁（改名后登记悬空）")
        elif name in have:
            out.append(
                f"ci/baseline/gate-fixtures.tsv:{no}: {name} 已有同名夹具，"
                "删除该豁免行")
    return out


def fixture_owned() -> list[str]:
    """缺夹具的门禁须登记豁免；登记项须指向真实门禁，补上夹具即删行。"""
    exempt, errors = parse_fixtures()
    gates = {p.stem for p in CIGATES.glob("*.sh")}
    have = {test_gate(p) for p in TESTS.glob("test_*.sh")}
    for name in sorted(gates - have - set(exempt)):
        errors.append(
            f"ci/gates/{name}.sh: 缺同名夹具 "
            f"ci/tests/test_{name.replace('-', '_')}.sh 且未在 "
            "ci/baseline/gate-fixtures.tsv 登记")
    return errors + exempt_bad(exempt, gates, have)


def check_pins(name: str, text: str) -> list[str]:
    """每个 uses: 钉 40 位 SHA 并带版本注释；本地 action 与镜像除外。"""
    errors: list[str] = []
    for no, s in enumerate(text.splitlines(), 1):
        m = USES_REMOTE.match(s)
        if m is None:
            continue
        ref = m.group(2)
        if not PINNED.match(ref):
            errors.append(
                f"{name}:{no}: {ref} 未钉到 40 位提交 SHA（浮动 tag 可被上游重指）")
            continue
        if m.group(3) is None:
            errors.append(
                f"{name}:{no}: {ref} 缺少 `# <版本>` 注释，升级时无从判断基线")
    return errors


def runs_on_all(text: str) -> list[tuple[int, str]]:
    """每一处 ``runs-on`` 的 (行号, 取值)；矩阵表达式也在内。"""
    return [(no, m.group(1))
            for no, s in enumerate(text.splitlines(), 1)
            for m in [RUNS_ON.match(s)] if m]


def runs_on_tags(text: str) -> list[tuple[int, str]]:
    """字面量 ``runs-on`` 取值；``matrix.runner`` 由 runner_refs 单独取。"""
    return [(no, tag) for no, tag in runs_on_all(text)
            if not MATRIX_RUNNER.match(tag)]


def uses_matrix(text: str) -> bool:
    """``runs-on`` 是否引用 matrix.runner（取值因此搬到 include 里）。"""
    return any(MATRIX_RUNNER.match(tag) for _, tag in runs_on_all(text))


def check_runner(name: str, text: str) -> list[str]:
    """运行器必须钉版：浮动标签会在两次运行之间换掉整条工具链。

    矩阵表达式不单独放行：它的取值搬到同文件的 ``matrix.include`` 后，
    由 runner_refs 取出来套同一条判据；登记集合另由 wf_label_rule 判。
    """
    pairs = runs_on_tags(text) + runner_refs(text)
    return [
        f"{name}:{no}: runs-on: {tag} 未钉版（须为 <发行版>-<YY.MM>，"
        "浮动标签会换掉编译器与 shellcheck 版本）"
        for no, tag in pairs if not RUNNER_TAG.match(tag)
    ]


def runner_labels() -> set[str]:
    """nightly 契约清单登记的运行器标签集合；清单缺失或无登记返回空集。

    ``runner.label`` 是单架构时期的写法，``runner.labels`` 是它的超集；
    两者并存时按并集处理，读旧清单的行为不变。
    """
    if not NIGHTLY.exists():
        return set()
    return set(runner_tags(block_at(NIGHTLY.read_text(), "runner")))


def block_at(text: str, key: str) -> list[tuple[int, str]]:
    """首个 ``key:`` 段的 (行号, 正文行)；同缩进或更浅的键即段尾。

    workflow 与清单都不交给 YAML 解析器：本仓只依赖标准库，而 ``on`` 这类
    键会被安全解析器读成布尔真值。缩进分段对这两处的一层嵌套已经足够。
    """
    hit = re.search(rf"^([ ]*){key}:[ ]*$", text, re.M)
    if hit is None:
        return []
    tail = text[hit.end() + 1:]
    stop = re.search(rf"^[ ]{{0,{len(hit.group(1))}}}\S", tail, re.M)
    body = tail[:stop.start()] if stop is not None else tail
    first = text.count("\n", 0, hit.end()) + 2
    return list(enumerate(body.splitlines(), first))


def runner_tags(rows: list[tuple[int, str]]) -> list[str]:
    """runner 段内 ``label:`` 的单值与 ``labels:`` 的列表项。"""
    out: list[str] = []
    for _, s in rows:
        m = RUNNER_ONE.match(s) or RUNNER_ITEM.match(s)
        if m is not None:
            out.append(m.group(1))
    return out


def runner_refs(text: str) -> list[tuple[int, str]]:
    """``strategy.matrix.include`` 里 ``runner`` 键的 (行号, 取值)。

    按 ``include:`` 段的缩进块取键值；块外的 ``runner:`` 不属于矩阵，
    扫描不到。
    """
    return [(no, m.group(1))
            for no, s in block_at(text, "include")
            for m in [INCLUDE_RUNNER.match(s)] if m]


def _label_text(labels: set[str]) -> str:
    """错误信息里的登记集合：单标签沿用 ``runner.label=X`` 的旧写法。"""
    if len(labels) == 1:
        return f"runner.label={next(iter(labels))}"
    return "runner.labels=[" + ", ".join(sorted(labels)) + "]"


def wf_label_rule(name: str, text: str, labels: set[str]) -> list[str]:
    """runs-on 的取值必须落在清单登记集合内：同一事实只能有一个取值。

    ``matrix.include`` 里的取值由 runner_refs 取出，与字面量套同一条判据：
    表达式只是把取值搬到同文件的另一处，登记义务不因此消失。表达式存在却
    取不到任何取值，说明 include 被写坏，这与「取值未登记」是两回事。
    """
    errors = [
        f"{name}:{no}: 运行器 {tag} 与 tools/nightly/manifest.yaml 的 "
        f"{_label_text(labels)} 不一致（两处各自演化，改一侧不会带出另一侧）"
        for no, tag in runs_on_tags(text) + runner_refs(text) if tag not in labels
    ]
    if uses_matrix(text) and not runner_refs(text):
        return errors + [f"{name}: runs-on 用 matrix.runner 表达式，但矩阵 "
                         "include 里没有 runner 取值（表达式不能凭空取值）"]
    return errors


def shape_sites() -> list[Path]:
    """形状判定的扫描面：门禁、库、工具与 workflow 本体（不含自测）。"""
    out = sorted(CIGATES.glob("*.sh")) + sorted(CILIB.glob("*.sh"))
    out += [p for p in sorted(ROOT.glob("tools/**/*.py"))
            if "tests" not in p.parts and p.name != "check_workflows.py"]
    return out + sorted(WORKFLOWS.glob("*.yml"))


def check_shape(name: str, text: str) -> list[str]:
    """禁止由名称形状推语义：托管与否只能读清单字段。

    按整段文本匹配而不是整行：``case "$label" in`` 的匹配式在下一行，
    逐行扫描会漏掉这种最常见的 shell 写法。
    """
    hits: set[tuple[int, str]] = set()
    for pat, what in LATEST_SHAPE:
        for m in pat.finditer(text):
            hits.add((text.count("\n", 0, m.start()) + 1, what))
    return [f"{name}:{no}: 由标签形状推语义（{what}），"
            "托管性须读 tools/nightly/manifest.yaml 的字段"
            for no, what in sorted(hits)]


def check_family(name: str, text: str) -> list[str]:
    """命名即语义：*-verify 必须阻断合并，其余只能是生命周期名。"""
    stem = name[:-4]
    if stem.endswith("-verify"):
        if not PR_TRIGGER.search(text):
            return [f"{name}: 名为 *-verify 却不由 pull_request 触发，"
                    "其结论不进入合并判断"]
        return []
    if stem not in LIFECYCLE:
        return [f"{name}: 非阻断型流水线须取生命周期名 "
                f"{' / '.join(LIFECYCLE)}，否则读名字判断不出它何时跑"]
    return []


def check_ref_kind(name: str, text: str) -> list[str]:
    """remote-sync 的 ref 命名空间必须由调用方写明。

    门禁缺省查 ``refs/heads/<ref>``；``github.ref_name`` 已把 ``refs/`` 前缀
    剥掉，标签派发时它会去查不存在的同名分支，判负成「无此分支」。
    """
    errors: list[str] = []
    for no, s in enumerate(text.splitlines(), 1):
        if REMOTE_SYNC not in s or s.lstrip().startswith("#"):
            continue
        if "--kind" in s:
            continue
        errors.append(
            f"{name}:{no}: remote-sync 未声明 --kind（缺省查 refs/heads/，"
            "标签派发必然判「无此分支」）")
    return errors


def _pre_ckout(rows: list[tuple[int, str]]) -> list[tuple[int, str]]:
    """作业步骤里 checkout 之前的那一段；没有 checkout 时取全部。"""
    cut = next(
        (i for i, (_, s) in enumerate(rows)
         if (m := USES.match(s)) is not None
         and m.group(2).startswith(CHECKOUT)), len(rows))
    return rows[:cut]


def check_order(name: str, text: str) -> list[str]:
    """checkout 之前不得调用仓内脚本：工作区为空，调用只会 exit 127。

    只看 checkout 之前那段正文，注释行不参与——说明文字里写路径是常态，
    判它等于逼人把注释删掉。``uses:`` 是 action 引用，由第 16 条单独管。
    """
    errors: list[str] = []
    for job, _, rows in job_rows(text):
        for no, s in _pre_ckout(rows):
            if s.lstrip().startswith("#"):
                continue
            hit = REPO_PATH.search(s)
            if hit is not None:
                errors.append(
                    f"{name}:{no}: 作业 {job} 在 checkout 之前调用 {hit.group(0)}"
                    "（工作区为空，必然 exit 127；该步骤须排在 checkout 之后）")
    return errors


def rule_numbers() -> list[int]:
    """本文件 docstring 登记的规则号。"""
    return sorted({int(n) for n in RULE_DOC.findall(__doc__ or "")})


def check_doc(name: str = "README.md") -> list[str]:
    """README 第 4 节的规则号必须覆盖脚本全部规则，且不重号。"""
    path = WORKFLOWS / name
    if not path.exists():
        return [f"{name}: 文件不存在，规则表无从对账"]
    lines = path.read_text().splitlines()
    start = _doc_start(lines)
    if start is None:
        return [f"{name}: 缺少第 4 节规则表"]
    return _doc_errors(name, rule_numbers(), _doc_seen(lines, start))


def _doc_start(lines: list[str]) -> int | None:
    """第 4 节的起始行号；节标题写作 `## 4.` 起头。"""
    return next((i for i, s in enumerate(lines) if s.startswith("## 4.")), None)


def _doc_seen(lines: list[str], start: int) -> list[int]:
    """第 4 节内登记的规则号，遇到下一个二级标题即止。"""
    seen: list[int] = []
    for s in lines[start + 1:]:
        if s.startswith("## "):
            break
        m = RULE_ROW.match(s)
        if m is not None:
            seen.extend(int(x) for x in re.findall(r"\d+", m.group(1)))
    return seen


def _rule_gap(name: str, declared: list[int], seen: list[int]) -> list[str]:
    """规则表与脚本之间漏登记或多登记的条目。"""
    errors = [f"{name}: 规则 {n} 未出现在第 4 节表格（新增规则须同步登记）"
              for n in declared if n not in seen]
    errors += [f"{name}: 第 4 节表格登记了不存在的规则 {n}"
               for n in seen if n not in declared]
    return errors


def _doc_errors(name: str, declared: list[int], seen: list[int]) -> list[str]:
    """双向对账：漏登记与多登记都说明规则表与脚本脱节，重号另报。"""
    errors = _rule_gap(name, declared, seen)
    dup = sorted({n for n in seen if seen.count(n) > 1})
    if dup:
        errors.append(f"{name}: 第 4 节表格重号 {', '.join(map(str, dup))}")
    return errors


def _section_rows(lines: list[str], start: int) -> list[tuple[str, list[str]]]:
    """节内每行的 (文件名, 作业名表)，遇到下一个二级标题即止。"""
    rows: list[tuple[str, list[str]]] = []
    for s in lines[start + 1:]:
        if s.startswith("## "):
            break
        m = DOC_ROW.match(s)
        if m is not None:
            rows.append((m.group(1), re.findall(r"`([^`]+)`", m.group(2))))
    return rows


def doc_rows(name: str = "README.md") -> list[tuple[str, list[str]]] | None:
    """第 3 节登记的 (文件名, 作业名表)；整节缺失时返回 None。"""
    path = WORKFLOWS / name
    if not path.exists():
        return []
    lines = path.read_text().splitlines()
    start = next((i for i, s in enumerate(lines) if s.startswith("## 3.")), None)
    if start is None:
        return None
    return _section_rows(lines, start)


def doc_dups(rows: list[tuple[str, list[str]]], files: list[str],
             name: str) -> list[str]:
    """同一文件重复登记、登记了不存在的文件，这两类都判红。"""
    count = Counter(map(itemgetter(0), rows))
    dup = map(lambda kv: f"{name}: 第 3 节重复登记 {kv[0]}",
              filter(lambda kv: kv[1] > 1, count.items()))
    missing = map(lambda f: f"{name}: 第 3 节登记了不存在的 {f} 的作业归属",
                  filter(lambda f: f not in files, count))
    return list(dup) + list(missing)


def doc_drift(fname: str, want: list[str], name: str) -> list[str]:
    """单个文件的登记作业名与 YAML ``jobs:`` 键不一致时判红。"""
    actual = [job for job, _, _ in job_blocks((WORKFLOWS / fname).read_text())]
    if want == actual:
        return []
    return [f"{name}: {fname} 作业登记 {want} 与 YAML 的 {actual} 不一致"]


def doc_missing(files: list[str], seen: dict[str, list[str]],
                name: str) -> list[str]:
    return [f"{name}: 第 3 节未登记 {f} 的作业归属"
            for f in files if f not in seen]


def doc_seen_drift(files: list[str], seen: dict[str, list[str]],
                   name: str) -> list[str]:
    out: list[str] = []
    for f in files:
        if f in seen:
            out += doc_drift(f, seen[f], name)
    return out


def check_job_doc(files: list[str], name: str = "README.md") -> list[str]:
    """第 3 节的作业名必须与 workflow 的 ``jobs:`` 键逐项一致。

    表格是排障时的第一读面：作业拆开或合并后表格不跟着改，读者会按一个
    不存在或已改名的作业去找日志，失败归属就指向了错的地方。这里要求
    文件名与作业名两侧互为对照，漏登记、多登记、改名与顺序漂移都判红。
    """
    rows = doc_rows(name)
    if rows is None:
        return [f"{name}: 缺少第 3 节流水线清单（作业归属无处登记）"]
    seen = dict(rows)
    errors = doc_dups(rows, files, name)
    errors += doc_missing(files, seen, name)
    errors += doc_seen_drift(files, seen, name)
    return errors


def check_registry(budgets: dict[str, tuple[int, int, int]],
                   files: list[str]) -> list[str]:
    """预算表与文件集合互为对照：少登记会静默放宽，多登记会掩盖改名。"""
    errors = [f"{name}: 未登记预算（请写入 ci/baseline/workflow-budgets.txt）"
              for name in files if name not in budgets]
    errors += [f"{name}: 预算已登记但文件不存在"
               for name in budgets if name not in files]
    return errors


def over_cap(name: str, label: str, value: int, limit: int) -> str | None:
    if value > limit:
        return f"{name}: {label} {value} > 预算 {limit}"
    return None


def cap_bad(name: str, inline: int, jobs: int, inst: int,
            budget: tuple[int, int, int]) -> list[str]:
    max_inline, max_jobs, max_inst = budget
    out: list[str] = []
    for msg in (over_cap(name, "内联 shell 单元", inline, max_inline),
                over_cap(name, "job 数", jobs, max_jobs),
                over_cap(name, "矩阵实例", inst, max_inst)):
        if msg:
            out.append(msg)
    if jobs == 0:
        out.append(f"{name}: 没有解析到任何 job")
    return out


def wf_size(name: str, inline: int, jobs: int, inst: int,
            budget: tuple[int, int, int], base: int | None) -> list[str]:
    """规模判据：内联、job 数与矩阵实例数都不得超预算。

    job 数只数「几条作业」，矩阵展开后的实例数才是排队长度与并发额度：一条
    四维矩阵可以在一行里把 8 格变成 48 格，而 job 数一格不变。实例数单独
    设上限，改矩阵就必须改预算，评审时才看得到代价。
    """
    errors = cap_bad(name, inline, jobs, inst, budget)
    max_inline = budget[0]
    if base is not None and inline > max(base, max_inline):
        errors.append(f"{name}: 内联单元由 HEAD 的 {base} 增至 {inline}（棘轮回退）")
    return errors


def hits(name: str, text: str, rules, tpl: str) -> list[str]:
    """逐行套一组 (正则, 入口)：命中的行号与入口写进同一条错误。"""
    out: list[str] = []
    for pat, entry in rules:
        for no, s in enumerate(text.splitlines(), 1):
            if pat.search(s):
                out.append(f"{name}:{no}: " + tpl.format(pat=pat.pattern,
                                                        entry=entry))
    return out


def wf_ban(name: str, text: str, max_inline: int) -> list[str]:
    """已迁移文件不得回流被 gate 收编的模式；apt-get 在任何文件都禁止。"""
    errors: list[str] = []
    if max_inline == 0:
        errors += hits(name, text, FORBIDDEN,
                       "已收编逻辑回流（{pat}），应走 {entry}")
    return errors + hits(name, text, ALWAYS_FORBIDDEN, "workflow 直接装包，应走 {entry}")


def expr_errors(name: str, text: str) -> list[str]:
    """表达式只产出值，不产出参数 token。

    两类形状都让「传了什么」取决于输入的空格与真假，而不是门禁的契约：
    ``A && '' || B`` 恒取 B（空串在 Actions 表达式里是假值）；
    ``format('--opt {0}', inputs.x)`` 把字符串拼成未加引号的选项 token，
    含空格时会被 shell 拆成多个参数。
    """
    errors: list[str] = []
    for no, line in enumerate(text.splitlines(), 1):
        if FALSY_BRANCH.search(line):
            errors.append(f"{name}:{no}: 表达式空真分支被 || 吞掉（A && '' || B 恒取 B）")
        if FMT_OPTION.search(line):
            errors.append(f"{name}:{no}: format() 把字符串拼成选项 token")
    return errors


def job_if_errors(name: str, text: str) -> list[str]:
    """作业级 ``if:`` 只许引用 github/needs/vars/inputs 四个上下文。

    判据只认四空格缩进的单行 ``if:``：作业属性都在这个缩进上，step 的
    ``if:`` 更深。引用不可用上下文不会让某个作业失败，而是让整条 workflow
    在解析期非法——运行里 0 个作业、结论为失败，日志入口也不存在。
    """
    errors: list[str] = []
    for m in JOB_IF.finditer(text):
        ctx = {c.lower() for c in CTX_CHAIN.findall(QUOTED.sub(" ", m.group(1)))}
        unused = sorted(ctx - JOB_IF_CTX)
        if unused:
            line = text.count("\n", 0, m.start()) + 1
            errors.append(
                f"{name}:{line}: 作业级 if 引用了不可用上下文 {', '.join(unused)}"
                "（只允许 github/needs/vars/inputs，条件须下移到 step）")
    return errors


def wf_checks(name: str, text: str, labels: set[str]) -> list[str]:
    """单个 workflow 的静态判据（规模与回流禁令由 wf_size/wf_ban 负责）。"""
    errors = check_name(name, text)
    errors += check_family(name, text)
    errors += check_runner(name, text)
    if labels:
        errors += wf_label_rule(name, text, labels)
    errors += check_policy(name, text)
    errors += check_triggers(name, text)
    errors += check_shared(name, text)
    errors += check_gate_refs(name, text)
    errors += read_errors(name, text)
    errors += check_reads(name, text)
    errors += check_ref_kind(name, text)
    errors += check_order(name, text)
    errors += expr_errors(name, text)
    errors += job_if_errors(name, text)
    return errors + check_pins(name, text)


def wf_file(name: str, text: str, budgets: dict[str, tuple[int, int, int]],
            labels: set[str]) -> tuple[list[str], int]:
    """一个文件的完整判定；未登记预算时只做静态判据（登记本身另判）。"""
    inline = count_inline(text)
    errors = wf_checks(name, text, labels)
    if name not in budgets:
        return errors, inline
    budget = budgets[name]
    try:
        inst = job_instances(text)
    except ValueError as exc:
        return errors + [f"{name}: {exc}"], inline
    errors += wf_size(name, inline, count_jobs(text), inst, budget,
                      head_inline(name))
    return errors + wf_ban(name, text, budget[0]), inline


def scan_workflows(files: list[str],
                   budgets: dict[str, tuple[int, int, int]]) -> tuple[list[str], int]:
    """全树扫描：先判跨文件契约（库调用、规则表、形状、预算登记），
    再逐个文件判定。

    顺序即错误报告顺序：跨文件问题只出现一次，排在单文件问题之前。
    """
    errors = check_gate_libs() + check_doc() + check_job_doc(files)
    errors += gate_owned() + fixture_owned() + reads_errors()
    labels = runner_labels()
    if not labels:
        errors.append(
            "tools/nightly/manifest.yaml: 未登记 runner.label，runs-on 无对照基准")
    for path in shape_sites():
        errors.extend(
            check_shape(str(path.relative_to(ROOT)), path.read_text()))
    errors += check_registry(budgets, files)
    total = 0
    for name in files:
        got, inline = wf_file(name, (WORKFLOWS / name).read_text(), budgets, labels)
        errors += got
        total += inline
    return errors, total


def main() -> int:
    files = sorted(p.name for p in WORKFLOWS.glob("*.yml"))
    errors, total = scan_workflows(files, load_budgets())
    if errors:
        print("workflow 薄化与命名检查未通过:", file=sys.stderr)
        for e in errors:
            print(f"  - {e}", file=sys.stderr)
        return 1

    print(f"workflow 薄化与命名检查通过: {len(files)} 个文件, 内联 shell 单元合计 {total}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
