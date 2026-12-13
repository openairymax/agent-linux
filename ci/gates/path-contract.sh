#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# 判负型（rc=1 阻断合并）
# ===========================================================================
# ci/gates/path-contract.sh — 契约消费面的静态判据（QG-07）
#
# 用法:
#   ci/gates/path-contract.sh [DIR...]（缺省 system/tui，相对当前目录）
#
# 「状态面只走四个 `--json`」原先只有运行时一半判据：ci/tools/tui_sys_audit.sh
# 从 strace 日志里分类路径。那份取证要 root、要一台跑起来的机器，普通推送
# 拿不到结论，于是这条约定在合并前形同建议。本门禁补上静态一半：消费面
# 源码出现 `/sys` 或 `/proc` 字面量即判负。
#
# 消费面的名单与判据本体在 ci/checks/path_contract.py，本文件只做参数
# 校验与退出码归一，不重复实现判定。
#
# 退出码: 0 无命中；1 有命中；5 参数或环境不满足。
# ===========================================================================
set -uo pipefail

# shellcheck source=../lib/log.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../lib" && pwd -P)/log.sh"
# shellcheck source=../lib/gate.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../lib" && pwd -P)/gate.sh"

# shellcheck disable=SC2034  # ROOT 由 gate.sh 的 gate_py 读取
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"

gate_py ci/checks/path_contract.py "$@"
say "契约消费面未直读 /sys 与 /proc"
exit 0
