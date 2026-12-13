#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/gates/nightly-contract.sh — nightly 契约清单的自校验
#
# 用法: ci/gates/nightly-contract.sh
#
# tools/nightly/manifest.yaml 登记「夜间跑什么、helper 是否落地、运行器标签
# 是什么」，nightly.py --check 把清单与调度器的解析逻辑对一遍。契约漂移要
# 在秒级暴露：它此前是一条 `pip install && python3 … --check` 的单行组合，
# 只能靠云端 job 验证，而且组合形态逃过了内联计数（check_workflows 第 1 条）。
#
# pyyaml 是该工具的清单解析依赖。先探测 import，缺了才装：系统 python 在
# PEP 668 下会拒绝安装，而多数 runner 已经预装。装入点与其它门禁同源，
# 不在 YAML 里另写一份。
#
# 退出码: 0 契约一致；1 契约漂移或依赖不可用；5 参数不满足。
# ===========================================================================
set -uo pipefail

readonly EINVAL=5
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
# shellcheck source=../lib/log.sh
. "${ROOT}/ci/lib/log.sh"

while [ "$#" -gt 0 ]; do
    case "$1" in
        -h|--help) echo "用法: ci/gates/nightly-contract.sh"; exit 0 ;;
        *) err "未知参数: $1"; exit "${EINVAL}" ;;
    esac
done

cd "${ROOT}" || die "无法进入仓库根: ${ROOT}"
[ -f tools/nightly/nightly.py ] || die "缺少 tools/nightly/nightly.py"

python3 -c 'import yaml' 2>/dev/null ||
    python3 -m pip install -q --disable-pip-version-check pyyaml ||
    die "PyYAML 不可用，且安装失败（清单解析依赖）"

python3 tools/nightly/nightly.py --check || die "nightly 契约清单自校验失败"
say "nightly 契约一致"
