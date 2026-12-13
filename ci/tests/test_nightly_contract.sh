#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/test_nightly_contract.sh — ci/gates/nightly-contract.sh 的契约判定回归
#
# 正向跑真实清单：它是唯一事实源，漂移时这条会红。负向在假树里改 cron：
# 清单与 workflow 各写一份触发时间，只改一侧就必须判负，否则夜间调度会
# 按一个没人复核的时间跑。
#
# 用法: bash ci/tests/test_nightly_contract.sh
# 退出码: 0 全部通过；1 有断言失败。
# ===========================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
GATE="${ROOT}/ci/gates/nightly-contract.sh"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
fails=0

ok() { printf 'ok   %s\n' "$*"; }
bad() { printf 'FAIL %s\n' "$*"; fails=$((fails + 1)); }

check()
{
    local name="$1" want="$2" rc="$3" out="$4" needle="$5"

    if [ "${rc}" != "${want}" ]; then
        bad "${name}（rc=${rc}，期望 ${want}）"
        printf '%s\n' "${out}" >&2
        return
    fi
    case "${out}" in
        *"${needle}"*) ok "${name}" ;;
        *)
            bad "${name}（输出缺「${needle}」）"
            printf '%s\n' "${out}" >&2
            ;;
    esac
}

out="$(bash "${GATE}" 2>&1)"; rc=$?
check "真实清单契约一致" 0 "${rc}" "${out}" "nightly 契约一致"

# 假树：门禁按自身位置推导仓库根，工具链跟着拷贝，清单只动一处。
FX="${tmp}/fx"
mkdir -p "${FX}/ci/gates" "${FX}/ci/lib" "${FX}/tools" "${FX}/.github/workflows"
cp "${GATE}" "${FX}/ci/gates/nightly-contract.sh"
cp "${ROOT}/ci/lib/log.sh" "${FX}/ci/lib/log.sh"
cp -r "${ROOT}/tools/nightly" "${ROOT}/tools/lib" "${FX}/tools/"
rm -rf "${FX}/tools/nightly/__pycache__"
cp "${ROOT}/.github/workflows/nightly.yml" "${FX}/.github/workflows/nightly.yml"
cp "${ROOT}/tools/README.md" "${FX}/tools/README.md" 2>/dev/null || : >"${FX}/tools/README.md"

sed -i 's/^  cron: "0 2 \* \* \*"$/  cron: "0 3 * * *"/' "${FX}/tools/nightly/manifest.yaml"

out="$(bash "${FX}/ci/gates/nightly-contract.sh" 2>&1)"; rc=$?
check "清单 cron 与 workflow 漂移判负" 1 "${rc}" "${out}" "自校验失败"

if [ "${fails}" -eq 0 ]; then
    printf '== %s passed ==\n' "$(basename "$0")"
fi
exit $(( fails > 0 ? 1 : 0 ))
