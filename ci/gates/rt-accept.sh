#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/gates/rt-accept.sh — 实时性验收的仓库级入口
#
# 用法: ci/gates/rt-accept.sh [--json] [--duration SEC] [--hard-us N] [--soft-us N]
#
# 判据本体在 ci/suites/distro/rt-accept.sh：先取 airy-rt-cap 的整机等级，再测
# 最大唤醒延迟，按 ready/soft 两档阈值判定；等级为 none 时拒收而不测量。判据
# 随 distro 子模块的 CI 套件集中存放在 ci/suites/distro/。本文件只做派发，不
# 复制任何判据，参数判定也仍在套件里。
#
# 只能在目标机上执行：托管 runner 没有实时带宽，QEMU 里 airy-rt-cap 恒为
# none，接到流水线只会得到一条 blocked 的结论。故本门禁在
# ci/baseline/gate-owners.tsv 登记为 manual，触发条件写在那一行。
#
# 退出码: 0 达标；1 超阈值；2 用法错误；4 环境不满足（未测量）。
# ===========================================================================
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
exec bash "${ROOT}/ci/suites/distro/rt-accept.sh" "$@"
