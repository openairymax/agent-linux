#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/gates/python-verify.sh — tools/ 下 Python 工具链的统一门禁
#
# 用法:
#   ci/gates/python-verify.sh --kind abi|codegen|dsl|farm|oschk
#
# 每个 kind 对应一组 requirements-dev.txt、若干 pytest 目录，以及（多数
# kind）一条漂移检查命令。这些步骤此前散在 4 个 workflow 的内联 shell 里：
# 同一份依赖装在 4 处各写一遍，改一处要跑 4 条云端流水线才能确认，本地
# 无法复现。收进 gate 后，runner 与开发者执行的是同一条命令。
#
# abi / codegen / dsl / farm 四个 kind 保留给本地定向调试（只装一份依赖、
# 只跑一组用例）；CI 一律走 oschk，由它收全部工具套件与统一门禁。此前四者
# 各占一个 workflow，同一套 checkout + setup-python + pip 在四条流水线里
# 各写一遍，改一行 gate 要等四轮云端排队才能确认。
#
# oschk 同时收集 system 子仓的单元测试：那些用例断言的是装机后的启动
# 契约（unit 排序、首次启动闸门、健康自检分档），与 OS 门禁同类，却是
# 全仓唯一只能手工执行的一组，长期没有进入任何流水线。
#
# 退出码: 0 通过；1 检查失败；5 参数不满足。
# ===========================================================================
set -uo pipefail

readonly EINVAL=5
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
# shellcheck source=../lib/log.sh
. "${ROOT}/ci/lib/log.sh"

usage()
{
    cat <<'EOF'
用法: ci/gates/python-verify.sh --kind abi|codegen|dsl|farm|oschk
EOF
}

KIND=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        --kind) KIND="${2:-}"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) err "未知参数: $1"; exit "${EINVAL}" ;;
    esac
done

[ -n "${KIND}" ] || { usage >&2; exit "${EINVAL}"; }

REQS=()
TESTS=()
CHECK=()
HINT=""

# 登记一个工具目录：依赖清单与用例目录各自按存在与否收录，这样复用上游
# 依赖（如 dsl 借 codegen 的环境）或缺清单的工具不必逐个特判。
add_tool()
{
    local dir="tools/$1"

    [ -d "${dir}" ] || { err "工具目录不存在: ${dir}"; return 1; }
    [ -f "${dir}/requirements-dev.txt" ] && REQS+=("${dir}/requirements-dev.txt")
    [ -d "${dir}/tests" ] && TESTS+=("${dir}/tests/")
    return 0
}

case "${KIND}" in
    abi)
        REQS=(tools/abi-check/requirements-dev.txt)
        TESTS=(tools/abi-check/tests/)
        CHECK=(python3 tools/abi-check/abi_check.py --check)
        HINT="syscall ABI 漂移（OS-IRON-001）：核对四个权威源与 abi_baseline.json"
        ;;
    codegen)
        REQS=(tools/codegen/requirements-dev.txt)
        TESTS=(tools/codegen/tests/)
        CHECK=(python3 tools/codegen/run_codegen.py --check)
        HINT="codegen 产物漂移（R-01/R-02/IRON-9）：本地跑 make codegen 后提交结果"
        ;;
    dsl)
        # dsl 单向复用 codegen 的确定性渲染环境（codegen_io / codegen_types），
        # 依赖取自 codegen 的 requirements-dev.txt。
        REQS=(tools/codegen/requirements-dev.txt)
        TESTS=(tools/dsl/tests/)
        CHECK=(python3 tools/dsl/dsl_compile.py --check)
        HINT="策略 DSL 产物漂移（IRON-9）：本地跑 make -C tools/dsl 后提交结果"
        ;;
    farm)
        REQS=(tools/qemu-farm/requirements-dev.txt)
        TESTS=(tools/qemu-farm/tests/)
        HINT="QEMU farm 单元与端到端用例"
        ;;
    oschk)
        # OS-CHK 的检查器逐个复用下列工具的入口；缺任一依赖，对应门禁在
        # CI 恒为 ERROR 而本地不可见，故依赖必须在此装齐。集合以目录为单位
        # 声明，新增工具只加一行，不再维护两份平行清单。
        for tool in os-chk governance codegen abi-check dsl sc-tri-compile qemu-farm \
                    checkpatch defconfig-matrix ci-matrix btf-integration \
                    kbuild-version release-engineering nightly repo-scaffold \
                    rollback flash osaccrt; do
            add_tool "${tool}" || die "工具目录缺失: tools/${tool}"
        done
        # system 子仓只有用例没有依赖清单。
        TESTS+=(system/tests/)
        # 全仓工具清单守卫（README 聚合表与 commands.tsv 双向校验）无自有
        # 依赖，随本组一次 pytest 执行。
        TESTS+=(tools/tests/)
        CHECK=(python3 tools/os-chk/os_chk.py --check)
        HINT="OS-CHK 统一门禁（P0/P1 阻断）：python3 tools/os-chk/os_chk.py --verbose"
        ;;
    *)
        err "--kind 只接受 abi|codegen|dsl|farm|oschk"
        exit "${EINVAL}"
        ;;
esac

cd "${ROOT}" || die "无法进入仓库根: ${ROOT}"

# 依赖装进仓库外的虚拟环境：系统 python3 常被标成 externally-managed
# （PEP 668），pip 直接拒绝安装；ensurepip 被拆成单独的包时，venv 里连
# pip 都没有。两条路径都由 ci/lib/pyenv.sh 处理，装好后虚拟环境的 bin 在
# PATH 首位，下面的 pip、pytest 与漂移检查跑的是同一个解释器，也与
# tools/venv-bootstrap.sh 引导出的本地环境一致。
. "${ROOT}/ci/lib/pyenv.sh"
venv="$(pyenv_home)"
pyenv_guard "${venv}" "${ROOT}"
pyenv_has_pip "${venv}" || pyenv_make "${venv}"
export PATH="${venv}/bin:${PATH}"

group "${KIND}: 依赖"
for r in "${REQS[@]}"; do
    [ -f "${r}" ] || die "缺少依赖清单: ${r}"
    python3 -m pip install -q -r "${r}" || die "依赖安装失败: ${r}"
done
say "已安装 ${#REQS[@]} 份依赖清单"
endgroup

group "${KIND}: pytest"
python3 -m pytest "${TESTS[@]}" -q || die "pytest 失败（${KIND}）"
endgroup

if [ "${#CHECK[@]}" -gt 0 ]; then
    group "${KIND}: 漂移检查"
    "${CHECK[@]}" || die "${HINT}"
    say "通过：${HINT}"
    endgroup
fi
