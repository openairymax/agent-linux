#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/unit/test_check_workflows.sh — ci/checks/check_workflows.py 规则 1、4、13–29 的负向回归
#
# 这几条规则此前只有正向：真实树常年合规，规则写错、判反或者根本没接进
# main() 都不会有人发现。本文件在一棵最小假树上逐条破坏，断言只看退出码
# 与稳定判据字符串，因此不依赖真实 workflow 的数量与预算。
#
# 真实树是否合规不在这里判：os-chk-verify 直接跑 ci/checks/check_workflows.py
# 那一条，本文件只保证这几条规则既不漏判也不误判。
#
# 用法: bash ci/tests/unit/test_check_workflows.sh
# 退出码: 0 全部通过；1 有断言失败；2 运行环境缺 PyYAML。
# ===========================================================================
set -uo pipefail

if ! python3 -c 'import yaml' 2>/dev/null; then
    printf 'test_check_workflows: 运行环境缺 PyYAML，检查器无法解析夹具；按 ci/README.md 备好解释器后重跑\n' >&2
    exit 2
fi

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd -P)"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
FX="${tmp}/fx"
SHA=11bd71901bbe5b1630ceea73d27597364c9af683
fails=0

mkdir -p "${FX}/ci/checks" "${FX}/ci/baseline" "${FX}/.github/workflows" "${FX}/tools/nightly"
cp "${ROOT}/ci/checks/check_workflows.py" "${FX}/ci/checks/check_workflows.py"
# check_gate_libs 无条件读 ci/ci.sh；本文件不判门禁库，留空文件即可。
: >"${FX}/ci/ci.sh"
# gate_callers 无条件读 ci/lint.sh；空文件等价于「lint.sh 没有调用任何门禁」。
: >"${FX}/ci/lint.sh"

ok()
{
    printf 'ok   %s\n' "$*"
}

bad()
{
    printf 'FAIL %s\n' "$*"
    fails=$((fails + 1))
}

run()
{
    python3 "${FX}/ci/checks/check_workflows.py" 2>&1
}

check()
{
    local name="$1" want="$2" got="$3" out="$4" needle="$5"

    if [ "${got}" != "${want}" ]; then
        bad "${name}（rc=${got}，期望 ${want}）"
        printf '%s\n' "${out}" >&2
        return 0
    fi
    case "${out}" in
    *"${needle}"*) ok "${name}" ;;
    *) bad "${name}（输出缺「${needle}」）"; printf '%s\n' "${out}" >&2 ;;
    esac
}

# reads <门禁> [读点...] — 往读点台账追加一行；缺省记 `-`（不读子模块）。
reads()
{
    local gate="$1"; shift
    local list='-'

    [ $# -gt 0 ] && list="$*"
    printf '%s\t%s\n' "${gate}" "${list}" >>"${FX}/ci/baseline/gate-reads.tsv"
}

# reset — 清掉本用例写过的 workflow 与说明面，预算表由 flow 重写。
reset()
{
    rm -rf "${FX}/.github"
    mkdir -p "${FX}/.github/workflows"
    rm -f "${FX}/ci/baseline/gate-owners.tsv"
    : >"${FX}/ci/baseline/gate-fixtures.tsv"
    : >"${FX}/ci/baseline/gate-reads.tsv"
    cat >"${FX}/.gitmodules" <<'GITMODULES'
[submodule "kernel"]
    path = kernel
[submodule "memory"]
    path = memory
[submodule "security"]
    path = security
[submodule "cognition"]
    path = cognition
[submodule "services"]
    path = services
[submodule "system"]
    path = system
[submodule "cloudnative"]
    path = cloudnative
[submodule "tests-linux"]
    path = tests-linux
[submodule "distro"]
    path = distro
GITMODULES
    printf 'runner:\n  label: ubuntu-24.04\n  hosted_ceiling_minutes: 360\n' \
        >"${FX}/tools/nightly/manifest.yaml"
}

# doc [规则号列表] [第 3 节清单行] [追加清单行] — 写第 3 节流水线清单与第 4 节规则表。
# 默认登记规则 1..29，与脚本自述一致；清单默认登记 demo-verify.yml 的 gate。
ROW_OK='| `demo-verify.yml` | `gate` | `ci/ci.sh` |'
doc()
{
    local nums="${1:-1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29}"
    local row="${2:-${ROW_OK}}"
    local row2="${3:-}"

    {
        printf '## 3. 流水线清单\n\n| 文件 | 作业 | 触发 |\n|------|------|------|\n'
        printf '%s\n' "${row}"
        if [ -n "${row2}" ]; then
            printf '%s\n' "${row2}"
        fi
        printf '\n## 4. 命名与结构约定\n\n| # | 规则 | 为什么 |\n|---|------|--------|\n'
        printf '| %s | 全部规则 | 占位 |\n\n## 5. 其余\n' "${nums}"
    } >"${FX}/.github/workflows/README.md"
}

# flow <文件> <运行器> <uses 引用> <uses 注释> <pr|push>
# 其余字段固定为合规形态：命名同名词、显式权限、job 超时、无内联块。
flow()
{
    local file="$1" runner="$2" ref="$3" note="$4" trig="$5"

    {
        printf 'name: %s\n' "${file%.yml}"
        printf 'on:\n  push:\n    paths:\n      - %s\n' "'ci/**'"
        if [ "${trig}" = pr ]; then
            printf '  pull_request:\n    paths:\n      - %s\n' "'ci/**'"
        fi
        printf 'permissions:\n  contents: read\n'
        if [ "${trig}" = pr ]; then
            printf 'concurrency:\n  group: ci\n  cancel-in-progress: true\n'
        fi
        printf 'jobs:\n  gate:\n    runs-on: %s\n' "${runner}"
        printf '    timeout-minutes: 30\n    steps:\n'
        printf '      - uses: %s%s\n' "${ref}" "${note}"
        printf '      - run: echo ok\n'
    } >"${FX}/.github/workflows/${file}"
    printf '%s 0 1 1\n' "${file}" >"${FX}/ci/baseline/workflow-budgets.txt"
}

reset
doc
flow demo-verify.yml ubuntu-24.04 "actions/checkout@${SHA}" " # v4" pr
out=$(run)
check "基线：合规树通过" 0 "$?" "${out}" "检查通过"

reset
doc
flow demo-verify.yml ubuntu-latest "actions/checkout@${SHA}" " # v4" pr
out=$(run)
check "规则 13：浮动运行器标签" 1 "$?" "${out}" "未钉版"

reset
doc
flow demo.yml ubuntu-24.04 "actions/checkout@${SHA}" " # v4" pr
out=$(run)
check "规则 14：非生命周期文件名" 1 "$?" "${out}" "须取生命周期名"

reset
doc
flow demo-verify.yml ubuntu-24.04 "actions/checkout@${SHA}" " # v4" push
out=$(run)
check "规则 14：-verify 不由 PR 触发" 1 "$?" "${out}" "不由 pull_request 触发"

reset
doc 1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,20,21,22,23,24,25,26,27,28,29
flow demo-verify.yml ubuntu-24.04 "actions/checkout@${SHA}" " # v4" pr
out=$(run)
check "规则 15：规则表漏登" 1 "$?" "${out}" "规则 19 未出现"

reset
doc 1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30
flow demo-verify.yml ubuntu-24.04 "actions/checkout@${SHA}" " # v4" pr
out=$(run)
check "规则 15：规则表多登" 1 "$?" "${out}" "不存在的规则 30"

reset
doc 1,2,3,4,5,6,7,8,9,10,11,12,13,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29
flow demo-verify.yml ubuntu-24.04 "actions/checkout@${SHA}" " # v4" pr
out=$(run)
check "规则 15：规则表重号" 1 "$?" "${out}" "重号 13"

reset
doc
flow demo-verify.yml ubuntu-24.04 "actions/checkout@v4" "" pr
out=$(run)
check "规则 16：action 钉浮动 tag" 1 "$?" "${out}" "未钉到 40 位提交 SHA"

reset
doc
flow demo-verify.yml ubuntu-24.04 "actions/checkout@${SHA}" "" pr
out=$(run)
check "规则 16：钉 SHA 缺版本注释" 1 "$?" "${out}" "缺少 \`# <版本>\` 注释"

reset
doc
flow demo-verify.yml ubuntu-22.04 "actions/checkout@${SHA}" " # v4" pr
out=$(run)
check "规则 17：runs-on 与清单 label 不一致" 1 "$?" "${out}" "runner.label=ubuntu-24.04 不一致"

reset
doc
rm -f "${FX}/tools/nightly/manifest.yaml"
flow demo-verify.yml ubuntu-24.04 "actions/checkout@${SHA}" " # v4" pr
out=$(run)
check "规则 17：清单缺 runner.label" 1 "$?" "${out}" "未登记 runner.label"

reset
doc
flow demo-verify.yml ubuntu-24.04 "actions/checkout@${SHA}" " # v4" pr
out=$(run)
check "规则 17：两侧一致时通过" 0 "$?" "${out}" "检查通过"

# 多架构矩阵：runs-on 指向 matrix.runner 时，登记判据落到 include 的取值上。
# 集合登记在 manifest 的 runner.labels（label 是它的单架构子集）。
matrix_labels()
{
    printf 'runner:\n  label: ubuntu-24.04\n  labels:\n    - ubuntu-24.04\n    - ubuntu-24.04-arm\n  hosted_ceiling_minutes: 360\n' \
        >"${FX}/tools/nightly/manifest.yaml"
}

# flowm <文件> <矩阵 runner 取值> — 一个两腿矩阵 job，其余字段合规。
flowm()
{
    local file="$1" runner="$2"

    {
        printf 'name: %s\n' "${file%.yml}"
        printf 'on:\n  push:\n    paths:\n      - %s\n' "'ci/**'"
        printf '  pull_request:\n    paths:\n      - %s\n' "'ci/**'"
        printf 'permissions:\n  contents: read\n'
        printf 'concurrency:\n  group: ci\n  cancel-in-progress: true\n'
        printf 'jobs:\n  gate:\n    strategy:\n      matrix:\n        include:\n'
        printf '          - arch: x86_64\n            runner: ubuntu-24.04\n'
        printf '          - arch: aarch64\n            runner: %s\n' "${runner}"
        printf '    runs-on: ${{ matrix.runner }}\n'
        printf '    timeout-minutes: 30\n    steps:\n'
        printf '      - uses: actions/checkout@%s # v4\n' "${SHA}"
    } >"${FX}/.github/workflows/${file}"
    printf '%s 0 1 2\n' "${file}" >"${FX}/ci/baseline/workflow-budgets.txt"
}

reset
doc
matrix_labels
flowm demo-verify.yml ubuntu-24.04-arm
out=$(run)
check "规则 17：矩阵取值全部已登记时通过" 0 "$?" "${out}" "检查通过"

reset
doc
matrix_labels
flowm demo-verify.yml ubuntu-22.04-arm
out=$(run)
check "规则 17：矩阵取值为未登记架构标签" 1 "$?" "${out}" "运行器 ubuntu-22.04-arm"

reset
doc
matrix_labels
flowm demo-verify.yml ubuntu-latest
out=$(run)
check "规则 13：矩阵取值为浮动标签" 1 "$?" "${out}" "未钉版"

reset
doc
mkdir -p "${FX}/tools"
printf 'def hosted(tag):\n    return tag.endswith("-latest")\n' >"${FX}/tools/scan.py"
flow demo-verify.yml ubuntu-24.04 "actions/checkout@${SHA}" " # v4" pr
out=$(run)
check "规则 18：工具里由标签形状判托管" 1 "$?" "${out}" "endswith('-latest')"

reset
doc
mkdir -p "${FX}/ci/gates"
printf 'case "${label}" in\n    *-latest) hosted=1 ;;\nesac\n' \
    >"${FX}/ci/gates/scan.sh"
flow demo-verify.yml ubuntu-24.04 "actions/checkout@${SHA}" " # v4" pr
out=$(run)
check "规则 18：门禁里用 *-latest 匹配" 1 "$?" "${out}" "case 匹配 *-latest"
rm -rf "${FX}/tools" "${FX}/ci/gates"

# 规则 19：remote-sync 的命名空间只能由调用方写明。缺 --kind 时门禁按
# heads 查，标签派发会去查不存在的同名分支，判负成「无此分支」。
# 前一条用例删掉了 tools/ 与 ci/gates/，这里补齐规则 12 与 17 的对照基准，
# 让正例只受规则 19 影响。
mkdir -p "${FX}/tools/nightly" "${FX}/ci/gates" "${FX}/ci/tests"
printf '#!/bin/sh\n# 用法: ci/gates/remote-sync.sh\n' \
    >"${FX}/ci/gates/remote-sync.sh"
: >"${FX}/ci/tests/test_remote_sync.sh"
reset
doc
reads remote-sync
flow demo-verify.yml ubuntu-24.04 "actions/checkout@${SHA}" " # v4" pr
printf '      - run: ci/ci.sh remote-sync --ref v0.0.4\n' \
    >>"${FX}/.github/workflows/demo-verify.yml"
printf 'demo-verify.yml 1 1 1\n' >"${FX}/ci/baseline/workflow-budgets.txt"
out=$(run)
check "规则 19：remote-sync 缺 --kind" 1 "$?" "${out}" "未声明 --kind"

reset
doc
reads remote-sync
flow demo-verify.yml ubuntu-24.04 "actions/checkout@${SHA}" " # v4" pr
printf '      - run: ci/ci.sh remote-sync --kind tags --ref v0.0.4\n' \
    >>"${FX}/.github/workflows/demo-verify.yml"
printf 'demo-verify.yml 1 1 1\n' >"${FX}/ci/baseline/workflow-budgets.txt"
out=$(run)
check "规则 19：显式 --kind 时通过" 0 "$?" "${out}" "检查通过"

# 规则 20：每个门禁须有调用方或登记；登记项须指向真实门禁，列数恰好三列。
# 夹具里的门禁只放用法头：判据看的是「谁引用它」，脚本内容不参与。
gate()
{
    local name="$1"; shift

    mkdir -p "${FX}/ci/gates" "${FX}/ci/tests"
    printf '#!/bin/sh\n# 用法: ci/gates/%s.sh\n' "${name}" \
        >"${FX}/ci/gates/${name}.sh"
    : >"${FX}/ci/tests/test_${name//-/_}.sh"
    reads "${name}" "$@"
}

# owners <行>... — 原样写入登记表；列数与分隔符由调用方给出的字面量决定。
owners()
{
    mkdir -p "${FX}/ci/baseline"
    printf '%s\n' "$@" >"${FX}/ci/baseline/gate-owners.tsv"
}

rm -rf "${FX}/ci/gates"
reset
doc
flow demo-verify.yml ubuntu-24.04 "actions/checkout@${SHA}" " # v4" pr
# 同名夹具不是调用方：规则 21 要求每个门禁都有夹具，若夹具也算执行入口，
# 规则 20 就对每个门禁恒真，孤儿永远判不出来。
mkdir -p "${FX}/ci/gates" "${FX}/ci/tests"
printf '#!/bin/sh\n# 用法: ci/gates/orphan.sh\n' \
    >"${FX}/ci/gates/orphan.sh"
: >"${FX}/ci/tests/test_orphan.sh"
out=$(run)
check "规则 20：无调用方且未登记" 1 "$?" "${out}" "无调用方"

rm -rf "${FX}/ci/gates"
reset
doc
flow demo-verify.yml ubuntu-24.04 "actions/checkout@${SHA}" " # v4" pr
owners "$(printf 'ghost\tmanual\t改名后遗留')"
out=$(run)
check "规则 20：登记了不存在的门禁" 1 "$?" "${out}" \
    "没有对应的 ci/gates/ghost.sh"

rm -rf "${FX}/ci/gates"
reset
doc
flow demo-verify.yml ubuntu-24.04 "actions/checkout@${SHA}" " # v4" pr
gate manual-size
owners "$(printf 'manual-size\tmanual\t需发行机构建两轮对照')"
out=$(run)
check "规则 20：已登记的真实门禁放行" 0 "$?" "${out}" "检查通过"

rm -rf "${FX}/ci/gates"
reset
doc
flow demo-verify.yml ubuntu-24.04 "actions/checkout@${SHA}" " # v4" pr
gate manual-size
owners "$(printf 'manual-size\tmanual')"
out=$(run)
check "规则 20：登记列数不为 3" 1 "$?" "${out}" "列数须为 3"

# 规则 22：第 3 节的作业名是排障归属的第一读面。作业拆并后表格不跟着改，
# 读者会按不存在的作业去找日志，失败归属就落到错的地方。
ROW_DRIFT='| `demo-verify.yml` | `old-gate` | `ci/ci.sh` |'
ROW_GHOST='| `ghost-verify.yml` | `gate` | `ci/ci.sh` |'

reset
doc 1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29 "${ROW_DRIFT}"
flow demo-verify.yml ubuntu-24.04 "actions/checkout@${SHA}" " # v4" pr
out=$(run)
check "规则 22：作业名与 YAML 漂移" 1 "$?" "${out}" "与 YAML 的"

reset
doc 1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29 "${ROW_GHOST}"
flow demo-verify.yml ubuntu-24.04 "actions/checkout@${SHA}" " # v4" pr
out=$(run)
check "规则 22：清单漏登记流水线" 1 "$?" "${out}" "第 3 节未登记 demo-verify.yml"

# 同一文件登记两行时，后一行会静默覆盖前一行的作业表，读者读到哪一行取决于
# 扫读顺序；这类重复不报，作业名漂移就可能被一行旧记录掩盖。
reset
doc 1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29 "${ROW_OK}" "${ROW_OK}"
flow demo-verify.yml ubuntu-24.04 "actions/checkout@${SHA}" " # v4" pr
out=$(run)
check "规则 22：清单重复登记流水线" 1 "$?" "${out}" "第 3 节重复登记 demo-verify.yml"

# 规则 23：构建 cloudnative 的作业必须读 kernel。判据从门禁正文取，这里造
# 一个只含 airy_build_test … cloudnative 的门禁，再让作业按两种读点各跑一次。
cn_flow()
{
    {
        printf 'name: demo-verify\n'
        printf 'on:\n  push:\n    paths:\n      - %s\n' "'ci/**'"
        printf "      - 'cloudnative'\n      - 'distro'\n      - 'kernel'\n"
        printf '  pull_request:\n    paths:\n      - %s\n' "'ci/**'"
        printf "      - 'cloudnative'\n      - 'distro'\n      - 'kernel'\n"
        printf 'permissions:\n  contents: read\n'
        printf 'concurrency:\n  group: ci\n  cancel-in-progress: true\n'
        printf 'jobs:\n  gate:\n    runs-on: ubuntu-24.04\n'
        printf '    timeout-minutes: 30\n    steps:\n'
        printf '      - uses: actions/checkout@%s # v4\n' "${SHA}"
        printf '      - run: ci/ci.sh submodules --read %s\n' "$*"
        printf '      - run: ci/ci.sh cn-build\n'
    } >"${FX}/.github/workflows/demo-verify.yml"
    printf 'demo-verify.yml 0 1 1\n' >"${FX}/ci/baseline/workflow-budgets.txt"
}

rm -rf "${FX}/ci/gates"
mkdir -p "${FX}/ci/gates" "${FX}/ci/tests"
printf '#!/bin/sh\n# 用法: ci/gates/cn-build.sh\n%s\n' \
    'airy_build_test "${CN}" "${B}" cloudnative' >"${FX}/ci/gates/cn-build.sh"
printf '#!/bin/sh\n# 用法: ci/gates/submodules.sh\n' \
    >"${FX}/ci/gates/submodules.sh"
: >"${FX}/ci/tests/test_cn_build.sh"
: >"${FX}/ci/tests/test_submodules.sh"

reset
doc
reads submodules
reads cn-build cloudnative distro kernel
cn_flow cloudnative distro
out=$(run)
check "规则 23：构建 cloudnative 的作业读点缺 kernel" 1 "$?" "${out}" \
    "读点须含 kernel"

reset
doc
reads submodules
reads cn-build cloudnative distro kernel
cn_flow cloudnative distro kernel
out=$(run)
check "规则 23：读点含 kernel 时通过" 0 "$?" "${out}" "检查通过"

# 规则 24：job 数只数「写了几条作业」，矩阵展开的实例数才是排队长度。
# 两腿矩阵在第三列眼里只是 1，把第四列压到 1 就该报「实例 2 > 预算 1」。
reset
doc
matrix_labels
flowm demo-verify.yml ubuntu-24.04-arm
printf 'demo-verify.yml 0 1 1\n' >"${FX}/ci/baseline/workflow-budgets.txt"
out=$(run)
check "规则 24：矩阵实例超预算" 1 "$?" "${out}" "矩阵实例 2 > 预算 1"

# 动态矩阵的实例数取决于运行时输入，棘轮对它无从设限，须写成显式列表。
reset
doc
matrix_labels
flowm demo-verify.yml ubuntu-24.04-arm
{
    printf 'name: demo-verify\n'
    printf 'on:\n  push:\n    paths:\n      - %s\n' "'ci/**'"
    printf '  pull_request:\n    paths:\n      - %s\n' "'ci/**'"
    printf 'permissions:\n  contents: read\n'
    printf 'concurrency:\n  group: ci\n  cancel-in-progress: true\n'
    printf 'jobs:\n  gate:\n'
    printf '    strategy:\n      matrix: ${{ fromJSON(needs.plan.outputs.m) }}\n'
    printf '    runs-on: ${{ matrix.runner }}\n'
    printf '    timeout-minutes: 30\n    steps:\n'
    printf '      - uses: actions/checkout@%s # v4\n' "${SHA}"
} >"${FX}/.github/workflows/demo-verify.yml"
printf 'demo-verify.yml 0 1 1\n' >"${FX}/ci/baseline/workflow-budgets.txt"
out=$(run)
check "规则 24：动态矩阵" 1 "$?" "${out}" "矩阵不是静态列表"

# 规则 1：单行 run 写了组合，判据就与块形态一样只在云端存在。预算为 0 时
# 任何组合都必须判红；`${{ … }}` 由 Actions 求值，不是 shell，不计入。
# 前面的用例会在假树里留下门禁与夹具，先清掉，让结论只受本组用例影响。
rm -rf "${FX}/ci/gates" "${FX}/ci/tests"
reset
doc
flow demo-verify.yml ubuntu-24.04 "actions/checkout@${SHA}" " # v4" pr
printf '      - run: echo a && echo b\n' >>"${FX}/.github/workflows/demo-verify.yml"
out=$(run)
check "规则 1：单行组合计入内联单元" 1 "$?" "${out}" "内联 shell 单元 1 > 预算 0"

reset
doc
flow demo-verify.yml ubuntu-24.04 "actions/checkout@${SHA}" " # v4" pr
cat >>"${FX}/.github/workflows/demo-verify.yml" <<'YAML'
      - run: echo fine ${{ inputs.x && '--x' || '' }}
YAML
out=$(run)
check "规则 1：表达式不算内联组合" 0 "$?" "${out}" "检查通过"

# 规则 4：装包点只能有一处实现。pip/npm 写回 YAML 与 apt-get 同罪：版本、
# 重试与硬超时都会散成多份，结论取决于上游当天状态。
reset
doc
flow demo-verify.yml ubuntu-24.04 "actions/checkout@${SHA}" " # v4" pr
printf '      - run: pip install pyyaml\n' >>"${FX}/.github/workflows/demo-verify.yml"
out=$(run)
check "规则 4：workflow 直接 pip install" 1 "$?" "${out}" "直接装包"

reset
doc
flow demo-verify.yml ubuntu-24.04 "actions/checkout@${SHA}" " # v4" pr
printf '      - run: npm install --global typescript\n' >>"${FX}/.github/workflows/demo-verify.yml"
out=$(run)
check "规则 4：workflow 直接 npm install" 1 "$?" "${out}" "直接装包"

# 规则 25：表达式只产出值。`A && '' || B` 在 A 为真时仍取 B（空串在 Actions
# 表达式里是假值），字符串经 format 拼进选项后由 shell 按空格拆参数：两者
# 都让「到底传了什么」取决于输入的空格与真假，而不是门禁的契约。
reset
doc
flow demo-verify.yml ubuntu-24.04 "actions/checkout@${SHA}" " # v4" pr
cat >>"${FX}/.github/workflows/demo-verify.yml" <<'YAML'
      - run: ci/ci.sh x ${{ inputs.on && '' || format('{0}', inputs.a) }}
YAML
out=$(run)
check "规则 25：空真分支被 || 吞掉" 1 "$?" "${out}" "空真分支被 || 吞掉"

reset
doc
flow demo-verify.yml ubuntu-24.04 "actions/checkout@${SHA}" " # v4" pr
cat >>"${FX}/.github/workflows/demo-verify.yml" <<'YAML'
      - run: ci/ci.sh x ${{ format('--opt {0}', inputs.x) }}
YAML
out=$(run)
check "规则 25：format 拼选项 token" 1 "$?" "${out}" "format() 把字符串拼成选项 token"

# 规则 26：作业级 if 只认 github/needs/vars/inputs 四个上下文。写进 matrix
# 不会让某个作业失败，而是让整条 workflow 在解析期非法：每次 push 产生 0
# 作业、结论为失败的运行，日志入口也不存在。判据只认四空格缩进的单行 if，
# 且先剥掉引号内文本，否则标签名 v0.0.5 里的 v0 会被当成命名空间。
flow_if()
{
    {
        printf 'name: demo-verify\n'
        printf 'on:\n  push:\n    paths:\n      - %s\n' "'ci/**'"
        printf '  pull_request:\n    paths:\n      - %s\n' "'ci/**'"
        printf 'permissions:\n  contents: read\n'
        printf 'concurrency:\n  group: ci\n  cancel-in-progress: true\n'
        printf 'jobs:\n  gate:\n'
        printf '    if: %s\n' "$1"
        printf '    runs-on: ubuntu-24.04\n'
        printf '    timeout-minutes: 30\n    steps:\n'
        printf '      - uses: actions/checkout@%s # v4\n' "${SHA}"
    } >"${FX}/.github/workflows/demo-verify.yml"
    printf 'demo-verify.yml 0 1 1\n' >"${FX}/ci/baseline/workflow-budgets.txt"
}

reset
doc
flow_if 'contains(needs.plan.outputs.archs, matrix.arch)'
out=$(run)
check "规则 26：作业级 if 用 matrix" 1 "$?" "${out}" \
    "作业级 if 引用了不可用上下文 matrix"

reset
doc
flow_if "github.ref == 'refs/heads/v0.0.5' && needs.plan.result == 'success'"
out=$(run)
check "规则 26：引号内的版本号不算上下文" 0 "$?" "${out}" "检查通过"

# 规则 27：checkout 之前工作区是空目录，调用仓内脚本只会 exit 127——失败
# 信息指向「文件不存在」，根因却是步骤顺序。判据只看 checkout 之前的正文，
# 注释行不参与，仓外工具（git/curl/python3）不受限。
flow_order()
{
    {
        printf 'name: demo-verify\n'
        printf 'on:\n  push:\n    paths:\n      - %s\n' "'ci/**'"
        printf '  pull_request:\n    paths:\n      - %s\n' "'ci/**'"
        printf 'permissions:\n  contents: read\n'
        printf 'concurrency:\n  group: ci\n  cancel-in-progress: true\n'
        printf 'jobs:\n  gate:\n    runs-on: ubuntu-24.04\n'
        printf '    timeout-minutes: 30\n    steps:\n'
        printf '%s\n' "$1"
        printf '      - uses: actions/checkout@%s # v4\n' "${SHA}"
        printf '      - run: echo ok\n'
    } >"${FX}/.github/workflows/demo-verify.yml"
    printf 'demo-verify.yml 0 1 1\n' >"${FX}/ci/baseline/workflow-budgets.txt"
}

reset
doc
flow_order '      - run: ci/ci.sh image-inputs --acceptance'
out=$(run)
check "规则 27：checkout 之前调用仓内脚本" 1 "$?" "${out}" \
    "在 checkout 之前调用 ci/ci.sh"

reset
doc
flow_order '      # ci/ci.sh image-inputs 要等 checkout 之后'
out=$(run)
check "规则 27：注释行不算调用" 0 "$?" "${out}" "检查通过"

reset
doc
flow_order '      - run: git fetch --tags'
out=$(run)
check "规则 27：仓外工具不受限" 0 "$?" "${out}" "检查通过"

# 规则 28：分发器与共享库是所有门禁的共同入口。声明了 paths 却漏掉其中
# 一个，改动就只会触发少数流水线，其余门禁在「分发器已变但未起」的窗口
# 里静默失效；宽泛写法 ci/** 已在前面各例里覆盖，无需单独造例。
flow_paths()
{
    {
        printf 'name: demo-verify\n'
        printf 'on:\n  push:\n    paths:\n'
        for p in "$@"; do printf '      - %s\n' "'${p}'"; done
        printf '  pull_request:\n    paths:\n'
        for p in "$@"; do printf '      - %s\n' "'${p}'"; done
        printf 'permissions:\n  contents: read\n'
        printf 'concurrency:\n  group: ci\n  cancel-in-progress: true\n'
        printf 'jobs:\n  gate:\n    runs-on: ubuntu-24.04\n'
        printf '    timeout-minutes: 30\n    steps:\n'
        printf '      - uses: actions/checkout@%s # v4\n' "${SHA}"
        printf '      - run: ci/ci.sh demo\n'
    } >"${FX}/.github/workflows/demo-verify.yml"
    printf 'demo-verify.yml 0 1 1\n' >"${FX}/ci/baseline/workflow-budgets.txt"
}

rm -rf "${FX}/ci/gates" "${FX}/ci/tests"
reset
doc
gate demo
flow_paths 'ci/gates/demo.sh'
out=$(run)
check "规则 28：paths 漏掉 ci/ci.sh" 1 "$?" "${out}" \
    "未覆盖共享入口 ci/ci.sh"

reset
doc
gate demo
flow_paths 'ci/gates/demo.sh' 'ci/ci.sh'
out=$(run)
check "规则 28：paths 漏掉 ci/lib/" 1 "$?" "${out}" \
    "未覆盖共享入口 ci/lib/"

reset
doc
gate demo
flow_paths 'ci/gates/demo.sh' 'ci/ci.sh' 'ci/lib/**'
out=$(run)
check "规则 28：分发器与共享库均覆盖时通过" 0 "$?" "${out}" "检查通过"

# 规则 29：作业读点与触发 paths 必须覆盖所调门禁实际读取的子模块。台账是
# 读点的唯一事实源，调用闭包与 c-verify --module 的动态读点一并展开；paths
# 漏掉子仓目录，子模块改动就不会触发这份判据。
# flow_r29 <checkout 额外行> <额外步骤行> <门禁调用> <paths...>
flow_r29()
{
    local checkout="$1" extra="$2" call="$3"; shift 3

    {
        printf 'name: demo-verify\n'
        printf 'on:\n  push:\n    paths:\n'
        for p in "$@"; do printf '      - %s\n' "'${p}'"; done
        printf '  pull_request:\n    paths:\n'
        for p in "$@"; do printf '      - %s\n' "'${p}'"; done
        printf 'permissions:\n  contents: read\n'
        printf 'concurrency:\n  group: ci\n  cancel-in-progress: true\n'
        printf 'jobs:\n  gate:\n    runs-on: ubuntu-24.04\n'
        printf '    timeout-minutes: 30\n    steps:\n'
        printf '      - uses: actions/checkout@%s # v4\n' "${SHA}"
        if [ -n "${checkout}" ]; then
            printf '        with: { submodules: recursive }\n'
        fi
        if [ -n "${extra}" ]; then
            printf '%s\n' "${extra}"
        fi
        printf '      - run: %s\n' "${call}"
    } >"${FX}/.github/workflows/demo-verify.yml"
    printf 'demo-verify.yml 0 1 1\n' >"${FX}/ci/baseline/workflow-budgets.txt"
}

rm -rf "${FX}/ci/gates" "${FX}/ci/tests"
reset
doc
gate demo kernel
flow_r29 rec "" 'ci/ci.sh demo' 'ci/**'
out=$(run)
check "规则 29：paths 未覆盖子模块" 1 "$?" "${out}" \
    "判据未覆盖子模块 kernel"

reset
doc
gate demo kernel
flow_r29 "" "" 'ci/ci.sh demo' 'ci/**' 'kernel'
out=$(run)
check "规则 29：作业读点不足" 1 "$?" "${out}" "读点不足，缺 kernel"

reset
doc
gate demo kernel
flow_r29 rec "" 'ci/ci.sh demo' 'ci/**' 'kernel'
out=$(run)
check "规则 29：recursive 检出覆盖读点" 0 "$?" "${out}" "检查通过"

reset
doc
gate demo kernel
gate submodules
flow_r29 "" "      - run: ci/ci.sh submodules --read kernel" \
    'ci/ci.sh demo' 'ci/**' 'kernel'
out=$(run)
check "规则 29：submodules --read 覆盖读点" 0 "$?" "${out}" "检查通过"

reset
doc
gate demo kernel
gate submodules
flow_r29 "" "      - run: ci/ci.sh submodules --assemble" \
    'ci/ci.sh demo' 'ci/**' 'kernel'
out=$(run)
check "规则 29：submodules --assemble 覆盖全部" 0 "$?" "${out}" "检查通过"

reset
doc
gate demo kernel distro system
gate submodules
flow_r29 "" "      - run: ci/ci.sh submodules" \
    'ci/ci.sh demo' 'ci/**' 'kernel' 'distro' 'system'
out=$(run)
check "规则 29：裸 submodules 默认只读 distro system" 1 "$?" "${out}" \
    "读点不足，缺 kernel"

reset
doc
gate helper kernel
gate demo
printf 'ci/ci.sh helper\n' >>"${FX}/ci/gates/demo.sh"
flow_r29 "" "" 'ci/ci.sh demo' 'ci/**' 'kernel'
out=$(run)
check "规则 29：门禁间接调用闭包展开" 1 "$?" "${out}" \
    "读点不足，缺 kernel"

reset
doc
gate c-verify
flow_r29 "" "" 'ci/ci.sh c-verify --module cloudnative' 'ci/**' 'cloudnative'
out=$(run)
check "规则 29：c-verify --module 动态读点" 1 "$?" "${out}" \
    "读点不足，缺 cloudnative"

reset
doc
gate demo kernel
rm -f "${FX}/ci/baseline/gate-reads.tsv"
flow_r29 rec "" 'ci/ci.sh demo' 'ci/**' 'kernel'
out=$(run)
check "规则 29：读点台账缺失" 1 "$?" "${out}" "门禁读点台账缺失"

reset
doc
gate demo nosuch
flow_r29 rec "" 'ci/ci.sh demo' 'ci/**' 'kernel'
out=$(run)
check "规则 29：台账未知子模块" 1 "$?" "${out}" "未知子模块读点 nosuch"

if [ "${fails}" -ne 0 ]; then
    printf 'test_check_workflows: %d 项失败\n' "${fails}" >&2
    exit 1
fi
printf 'test_check_workflows: 全部通过\n'
