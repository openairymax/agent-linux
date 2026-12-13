#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/gates/workflows.sh — workflow 薄化与命名检查的依赖入口
#
# 用法: ci/gates/workflows.sh
#
# 规则本体在 ci/checks/check_workflows.py（26 条），其中第 17、24 条要按
# Actions 的 include/exclude 语义精确展开矩阵实例，这一步用 PyYAML 解析
# YAML，所以检查器依赖 pyyaml。此前 ci/lint.sh 直接裸调检查器：本地系统
# python 碰巧装了 pyyaml，托管 runner 的 setup-python 没有，同一条判据于是
# 本地为绿、OS-CHK 以 ModuleNotFoundError 变红，结论指向「检查器坏了」，
# 而根因只是依赖没装。
#
# 先探测 import，缺了才装：系统 python 在 PEP 668 下会拒绝安装，而多数
# runner 已预装。装入点与其它门禁同源，不在 YAML 里另写一份。
#
# 退出码: 0 通过；1 判负或依赖不可用；5 参数不满足（CI_EINVAL）。
# ===========================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
# shellcheck source=../lib/log.sh
. "${ROOT}/ci/lib/log.sh"

[ "$#" -le 1 ] || { err "多余参数: ${*:2}"; exit "${CI_EINVAL}"; }
case "${1:-}" in
    '') ;;
    -h|--help) echo "用法: ci/gates/workflows.sh"; exit 0 ;;
    *) err "未知参数: $1"; exit "${CI_EINVAL}" ;;
esac

need_file "${ROOT}/ci/checks/check_workflows.py" 检查器
need_cmd python3

python3 -c 'import yaml' 2>/dev/null ||
    python3 -m pip install -q --disable-pip-version-check pyyaml ||
    die "PyYAML 不可用，且安装失败（矩阵实例展开依赖）"

python3 "${ROOT}/ci/checks/check_workflows.py" || die "workflow 薄化与命名检查未通过"
