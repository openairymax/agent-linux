#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/gates/kernel-scope.sh — kernel/ 改动范围与 CONFIG_ 新增的双断言（AC-A5）
#
# 0.0.5 的验收判据 AC-A5 要求 kernel/ 的改动只出现在 K-01／K-02 声明的文件
# 集内，且 diff 无新增 CONFIG_*。手工 diff 审计既不可重复，也不留证据，因此
# 固化成门禁：白名单与基线写在 ci/policy/kernel-scope.toml，判定本体在
# ci/checks/kernel_scope.py，负例由 test_kernel_scope.sh 用临时仓覆盖。
#
# 白名单除卡片文件集外还含 §17.24.9／§17.24.8 裁定的 ARL 显示修复，出处逐
# 文件记在策略文件里。基线在子模块里不可达或子模块未检出时退 3（不适用），
# 不冒充通过。云端子模块按深度 1 检出，基线会随内核推进落到更深处，故云端
# 调用带 `--fetch`：由检查器按 SHA 补取基线那一个提交，补不到仍退 3。
#
# 用法: ci/gates/kernel-scope.sh [--kernel DIR] [--base REF] [--policy FILE] [--root DIR] [--fetch]
# 退出码: 0 全部合规；1 有越界文件或新增 CONFIG_*；3 子模块或基线不可达；
#         5 参数、策略文件或仓库不满足。
# ===========================================================================
set -uo pipefail

LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")/../lib" && pwd -P)"
# shellcheck source=../lib/log.sh
. "${LIB}/log.sh"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"

need_file "${ROOT}/ci/checks/kernel_scope.py" 检查器
need_cmd python3 git
python3 "${ROOT}/ci/checks/kernel_scope.py" "$@"
rc=$?
[ "${rc}" -eq 0 ] || exit "${rc}"
say "kernel/ 改动均在声明集与授权集内，且无新增 CONFIG_"
