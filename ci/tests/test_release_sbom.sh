#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/test_release_sbom.sh — release-sbom 门禁回归夹具
#
# 钉住的判据：
#   正向：只扫 kernel 与 7 个登记子仓共 8 份分片，合并器收到 --name、
#         缺省命名空间 https://airymaxos.com/spdx/agent-linux-<ver> 与
#         --namespace 覆盖值，产出 sbom-agent-linux-<ver>.spdx.json。
#   负向：缺 --ver 退 5；未知参数、缺 syft、内核扫描失败、子仓扫描失败、
#         合并失败退 1 并指明具体环节。
#
# 用法: bash ci/tests/test_release_sbom.sh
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
    "${FX}/tools/release-engineering" "${STUB}"
cp "${ROOT}/ci/gates/release-sbom.sh" "${FX}/ci/gates/"
cp "${ROOT}/ci/lib/log.sh" "${FX}/ci/lib/"

cat >"${STUB}/syft" <<'EOF'
#!/usr/bin/env bash
repo="${1:-}"
printf 'syft %s\n' "$*" >>"${STUB_LOG}"
[ "${SYFT_FAIL:-}" != "${repo}" ] || exit 1
out=""
for arg in "$@"; do
    case "${arg}" in
        spdx-json=*) out="${arg#spdx-json=}" ;;
    esac
done
[ -n "${out}" ] || exit 1
printf '{"spdxVersion":"SPDX-2.3","name":"%s"}\n' "${repo}" >"${out}"
EOF
chmod +x "${STUB}/syft"

cat >"${FX}/tools/release-engineering/merge_sbom.py" <<'EOF'
import os
import sys

args = sys.argv[1:]
if os.environ.get("MERGE_FAIL") == "1":
    sys.stderr.write("MERGE-SBOM: 输入分片不一致\n")
    sys.exit(1)
name = namespace = output = ""
parts = []
i = 0
while i < len(args):
    a = args[i]
    if a == "--name":
        name = args[i + 1]; i += 2
    elif a == "--namespace":
        namespace = args[i + 1]; i += 2
    elif a == "--output":
        output = args[i + 1]; i += 2
    else:
        parts.append(a); i += 1
for p in parts:
    if not os.path.isfile(p):
        sys.stderr.write(f"缺少分片: {p}\n")
        sys.exit(1)
with open(output, "w", encoding="utf-8") as fh:
    fh.write(f"name={name}\nnamespace={namespace}\n")
    for p in parts:
        fh.write(f"part={p}\n")
print(f"MERGE-SBOM: PASS — {len(parts)} 分片")
EOF

export STUB_LOG="${LOG}" PATH="${STUB}:${PATH}"

ok() { printf 'ok   %s\n' "$*"; }
bad() { printf 'FAIL %s\n' "$*"; fails=$((fails + 1)); }

run()
{
    ( cd "${FX}" && bash ci/gates/release-sbom.sh "$@" ) 2>&1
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

# 正向：默认命名空间，8 个来源
: >"${LOG}"
out="$(run --ver 0.0.4)"; rc=$?
check "默认扫描合并退 0" 0 "${rc}" "${out}" "SBOM 已合并: sbom-agent-linux-0.0.4.spdx.json（8 个来源）"
OUT="${FX}/sbom-agent-linux-0.0.4.spdx.json"
[ -s "${OUT}" ] && ok "合并产物已落盘" || bad "未生成合并产物"
grep -qF 'name=agent-linux-0.0.4' "${OUT}" &&
    ok "name 传入合并器" || bad "name 未传"
grep -qF 'namespace=https://airymaxos.com/spdx/agent-linux-0.0.4' "${OUT}" &&
    ok "缺省命名空间正确" || bad "缺省命名空间不符"
scans="$(grep -c '^syft ' "${LOG}")"
[ "${scans}" -eq 8 ] && ok "逐仓扫描 8 次" || bad "扫描次数=${scans}"
grep -q '^syft kernel ' "${LOG}" && ok "扫描 kernel" || bad "未扫 kernel"
for repo in memory security cognition services system cloudnative tests-linux; do
    grep -q "^syft ${repo} " "${LOG}" ||
        bad "未扫子仓 ${repo}"
    grep -qF "part=sbom-${repo}.spdx.json" "${OUT}" ||
        bad "合并输入缺 ${repo}"
done
ok "7 个登记子仓均入列"

# 正向：--namespace 覆盖
: >"${LOG}"
out="$(run --ver 1.2.3 --namespace https://ex/ns)"; rc=$?
check "自定义命名空间退 0" 0 "${rc}" "${out}" "（8 个来源）"
OUT="${FX}/sbom-agent-linux-1.2.3.spdx.json"
grep -qxF 'namespace=https://ex/ns' "${OUT}" &&
    ok "--namespace 覆盖生效" || bad "--namespace 未覆盖"

# 负向：参数与工具
out="$(run)"; rc=$?
check "缺 --ver 退 5" 5 "${rc}" "${out}" "缺少 --ver"
out="$(run --ver 0.0.4 --bogus)"; rc=$?
check "未知参数判负" 1 "${rc}" "${out}" "未知参数: --bogus"
out="$(run --help)"; rc=$?
check "帮助退 0" 0 "${rc}" "${out}" "用法:"

# 负向：缺 syft（PATH 不含桩目录）
out="$(cd "${FX}" && PATH="/usr/bin:/bin" bash ci/gates/release-sbom.sh \
    --ver 0.0.4 2>&1)"; rc=$?
check "缺 syft 判负" 1 "${rc}" "${out}" "缺少命令: syft"

# 负向：扫描与合并失败
out="$(SYFT_FAIL=kernel run --ver 0.0.4)"; rc=$?
check "kernel 扫描失败判负" 1 "${rc}" "${out}" "内核子仓扫描失败"
out="$(SYFT_FAIL=memory run --ver 0.0.4)"; rc=$?
check "子仓扫描失败判负" 1 "${rc}" "${out}" "子仓扫描失败: memory"
out="$(MERGE_FAIL=1 run --ver 0.0.4)"; rc=$?
check "合并失败判负" 1 "${rc}" "${out}" "SBOM 合并失败"

if [ "${fails}" -ne 0 ]; then
    printf 'test_release_sbom: %d 项失败\n' "${fails}"
    exit 1
fi
printf 'test_release_sbom: 全部通过\n'
