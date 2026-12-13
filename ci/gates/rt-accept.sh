#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/gates/rt-accept.sh — 实时性验收的仓库级入口
#
# 用法: ci/gates/rt-accept.sh [--json] [--duration SEC] [--hard-us N] [--soft-us N]
#
# 判据本体在 distro/ci/rt-accept.sh：先取 airy-rt-cap 的整机等级，再测最大
# 唤醒延迟，按 ready/soft 两档阈值判定；等级为 none 时拒收而不测量。实现留在
# 子仓——子仓可以单独检出与验收，判据搬到父仓会让它反过来依赖父仓。本文件
# 只做派发，不复制任何判据，参数判定也仍在子仓里。
#
# 只能在目标机上执行：托管 runner 没有实时带宽，QEMU 里 airy-rt-cap 恒为
# none，接到流水线只会得到一条 blocked 的结论。故本门禁在
# ci/baseline/gate-owners.tsv 登记为 manual，触发条件写在那一行。
#
# 退出码: 0 达标；1 超阈值；2 用法错误；4 环境不满足（未测量）。
# ===========================================================================
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
exec bash "${ROOT}/distro/ci/rt-accept.sh" "$@"
