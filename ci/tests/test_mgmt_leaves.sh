#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/test_mgmt_leaves.sh — mgmt-leaves 门禁回归夹具
#
# 钉住的判据：
#   正向：依次跑叶子 CI 聚合（--fail-on-red）、只扫本仓三组 markdown glob
#         的 markdownlint-cli2、以及 --root . 的版权头校验，四句结论齐全。
#   负向：任一子步骤非零立即退出 1 并把该步骤的失败输出透出。
#
# 用法: bash ci/tests/test_mgmt_leaves.sh
# 退出码: 0 全部通过；1 有断言失败。
# ===========================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
FX="${tmp}/fx"
STUB="${tmp}/stub"
LOG="${tmp}/calls.log"
fails=0

mkdir -p "${FX}/ci/gates" "${FX}/ci/lib" \
    "${FX}/tools/governance" "${FX}/.github" "${STUB}"
cp "${ROOT}/ci/gates/mgmt-leaves.sh" "${FX}/ci/gates/"
cp "${ROOT}/ci/lib/log.sh" "${FX}/ci/lib/"

cat >"${FX}/tools/governance/aggregate-subrepo-ci.py" <<'EOF'
import os
import sys

with open(os.environ["STUB_LOG"], "a", encoding="utf-8") as fh:
    fh.write("agg " + " ".join(sys.argv[1:]) + "\n")
if os.environ.get("AGG_FAIL") == "1":
    sys.stderr.write("FAIL: 存在红（red）子仓（--fail-on-red 已启用）\n")
    sys.exit(1)
print("OK: 聚合完成")
EOF
cat >"${FX}/tools/governance/check-copyright.py" <<'EOF'
import os
import sys

with open(os.environ["STUB_LOG"], "a", encoding="utf-8") as fh:
    fh.write("copy " + " ".join(sys.argv[1:]) + "\n")
if os.environ.get("COPY_FAIL") == "1":
    sys.stdout.write("缺失版权头的文件：\n  docs/a.md\n")
    sys.exit(1)
print("OK: 所有受检 .md 文件的第 1 行均含版权头")
EOF
cat >"${STUB}/markdownlint-cli2" <<'EOF'
#!/usr/bin/env bash
printf 'mdlint %s\n' "$*" >>"${STUB_LOG}"
if [ "${MD_FAIL:-0}" = "1" ]; then
    printf 'MD013/line-length docs/a.md\n' >&2
    exit 1
fi
printf 'markdownlint-cli2: 0 errors\n'
EOF
chmod +x "${STUB}/markdownlint-cli2"

export STUB_LOG="${LOG}" PATH="${STUB}:${PATH}"

ok() { printf 'ok   %s\n' "$*"; }
bad() { printf 'FAIL %s\n' "$*"; fails=$((fails + 1)); }

run()
{
    ( cd "${FX}" && bash ci/gates/mgmt-leaves.sh ) 2>&1
}

check()
{
    local name="$1" want="$2" got="$3" out="$4" needle="$5"
    if [ "${got}" -ne "${want}" ]; then
        bad "${name}（rc=${got}，期望 ${want}）"
        printf '%s\n' "${out}" >&2
        return 0
    fi
    case "${out}" in
    *"${needle}"*) ok "${name}" ;;
    *) bad "${name}（输出缺「${needle}」）"; printf '%s\n' "${out}" >&2 ;;
    esac
}

# 正向：三项断言全通过
: >"${LOG}"
out="$(run)"; rc=$?
check "正向退 0" 0 "${rc}" "${out}" "编排门禁通过"
for kw in "叶子子仓 CI 状态已聚合" "仓库自有 markdown 校验通过" \
          "版权头校验通过" "编排门禁通过"; do
    case "${out}" in
    *"${kw}"*) ok "结论行：${kw}" ;;
    *) bad "缺结论行：${kw}" ;;
    esac
done
grep -qF 'agg --fail-on-red' "${LOG}" &&
    ok "聚合器带 --fail-on-red" || bad "聚合器参数不符"
grep -qF 'mdlint *.md .github/**/*.md tools/**/*.md' "${LOG}" &&
    ok "markdownlint 只扫三组本仓 glob" || bad "markdownlint 参数不符"
grep -qF 'copy --root .' "${LOG}" &&
    ok "版权校验以仓库根运行" || bad "版权校验参数不符"

# 负向：三个子步骤各自失败都传出门禁
out="$(AGG_FAIL=1 run)"; rc=$?
check "叶子聚合红判负" 1 "${rc}" "${out}" "FAIL: 存在红（red）子仓"
out="$(MD_FAIL=1 run)"; rc=$?
check "markdownlint 失败判负" 1 "${rc}" "${out}" "MD013/line-length"
out="$(COPY_FAIL=1 run)"; rc=$?
check "版权头缺失判负" 1 "${rc}" "${out}" "缺失版权头的文件"

if [ "${fails}" -ne 0 ]; then
    printf 'test_mgmt_leaves: %d 项失败\n' "${fails}"
    exit 1
fi
printf 'test_mgmt_leaves: 全部通过\n'
