#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/test_gate_evidence.sh — ci/gates/gate-evidence.sh 的分支回归
#
# 取件与核验全是网络分支，只能用夹具驱动：替身 curl 按 URL 回放运行列表、
# 制品列表与制品 zip，逐条造出缺门、行数不足、判定不符、制品过期、无成功
# 轮次、轮次结论不符与提交不符，断言退出码与判定语句。
#
# 用法: bash ci/tests/test_gate_evidence.sh
# 退出码: 0 全部通过；1 有断言失败。
# ===========================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
fails=0
SHA=0123456789abcdef0123456789abcdef01234567

ok()
{
    printf 'ok   %s\n' "$*"
}

bad()
{
    printf 'FAIL %s\n' "$*"
    fails=$((fails + 1))
}

run()
{
    ( cd "${ROOT}" && env -u LD_LIBRARY_PATH PATH="${tmp}/bin:${PATH}" \
        GITHUB_TOKEN=x GITHUB_REPOSITORY=o/r \
        MODE="${MODE:-ok}" ZIP="${ZIP:-}" \
        bash ci/gates/gate-evidence.sh --tag v0.0.5 --sha "${SHA}" \
        --out "${tmp}/out" --api http://fake "$@" 2>&1 )
}

check()
{
    local name="$1" want="$2" got="$3" out="$4" needle="$5"

    if [ "${got}" != "${want}" ]; then
        bad "${name}（rc=${got}，期望 ${want}）"
        printf '%s\n' "${out}" >&2
        return 0
    fi
    case "${out}" in
    *"${needle}"*) ok "${name}" ;;
    *) bad "${name}（输出缺「${needle}」）"; printf '%s\n' "${out}" >&2 ;;
    esac
}

# zip —— 造一份制品：ARG 为 ok 时十门齐备，其余按变体删减或改判定。
zip()
{
    local mode="${1:-ok}"

    rm -rf "${tmp}/stage" "${tmp}/out" "${tmp}/a.zip"
    mkdir -p "${tmp}/stage"
    python3 - "${tmp}/stage" "${tmp}/a.zip" "${mode}" <<'PY'
import os
import sys
import zipfile

stage, out, mode = sys.argv[1], sys.argv[2], sys.argv[3]
ids = ["QG-01", "QG-02", "QG-03", "QG-04", "QG-05",
       "QG-06", "QG-07", "QG-08", "QG-09", "QG-10"]
rows = []
for gid in ids:
    rc, verdict = "0", "通过"
    if mode == "rc1" and gid == "QG-07":
        rc, verdict = "1", "判负"
    rows.append((gid, rc, verdict))
if mode == "short":
    rows = rows[:-1]
lines = ["# qg\tsteps\trc\tverdict"]
lines += [f"{g}\tstep\t{rc}\t{v}" for g, rc, v in rows]
with open(os.path.join(stage, "summary.tsv"), "w", encoding="utf-8") as fh:
    fh.write("\n".join(lines) + "\n")
kept = ids[:-1] if mode == "missing" else ids
for gid in kept:
    d = os.path.join(stage, gid)
    os.makedirs(d, exist_ok=True)
    with open(os.path.join(d, "gate.log"), "w", encoding="utf-8") as fh:
        fh.write(f"{gid} gate output\n")
with zipfile.ZipFile(out, "w") as zf:
    for root, _, files in os.walk(stage):
        for name in sorted(files):
            p = os.path.join(root, name)
            zf.write(p, os.path.relpath(p, stage))
    if mode == "slip":
        zf.writestr("../evil.txt", "escaped\n")
PY
}

# fake —— 替身 curl：按 URL 回放 JSON 与制品；MODE 决定回放哪一种。
fake()
{
    mkdir -p "${tmp}/bin" "${tmp}/api"
    cat >"${tmp}/bin/curl" <<'EOF'
#!/bin/sh
out=""
url=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        -o) out="$2"; shift 2 ;;
        -w|-H) shift 2 ;;
        -sSL|-sS|-s) shift ;;
        *) url="$1"; shift ;;
    esac
done
code=200
case "${url}" in
*workflows/gate-set-verify.yml/runs*)
    if [ "${MODE}" = "norun" ]; then
        body='{"total_count":0,"workflow_runs":[]}'
    else
        body='{"total_count":1,"workflow_runs":[{"id":777}]}'
    fi
    ;;
*/actions/runs/777/artifacts*)
    if [ "${MODE}" = "expired" ]; then
        body='{"total_count":1,"artifacts":[{"id":4242,"name":"gate-set-evidence","expired":true}]}'
    elif [ "${MODE}" = "noart" ]; then
        body='{"total_count":0,"artifacts":[]}'
    else
        body='{"total_count":1,"artifacts":[{"id":4242,"name":"gate-set-evidence","expired":false}]}'
    fi
    ;;
*/actions/runs/777)
    if [ "${MODE}" = "runbad" ]; then
        body='{"head_sha":"'"${SHA}"'","conclusion":"failure"}'
    elif [ "${MODE}" = "runsha" ]; then
        body='{"head_sha":"ffffffffffffffffffffffffffffffffffffffff","conclusion":"success"}'
    else
        body='{"head_sha":"'"${SHA}"'","conclusion":"success"}'
    fi
    ;;
*/actions/artifacts/4242/zip)
    cat "${ZIP}" >"${out}"
    printf '%s' 200
    exit 0
    ;;
*)
    code=500
    body='{}'
    ;;
esac
if [ -n "${out}" ]; then
    printf '%s' "${body}" >"${out}"
else
    printf '%s' "${body}"
fi
printf '%s' "${code}"
EOF
    chmod +x "${tmp}/bin/curl"
}

fake
zip
export SHA

out="$(MODE=ok ZIP="${tmp}/a.zip" run)"
check "十门齐备判通过" 0 "$?" "${out}" "门禁证据齐备"
[ -f "${tmp}/out/provenance.txt" ] && ok "出处落盘" || bad "缺 provenance.txt"
grep -q "run: 777" "${tmp}/out/provenance.txt" 2>/dev/null &&
    ok "出处含运行号" || bad "出处缺运行号"

zip missing
out="$(MODE=ok ZIP="${tmp}/a.zip" run)"
check "缺一门日志判拒绝" 1 "$?" "${out}" "缺 gate.log"

zip short
out="$(MODE=ok ZIP="${tmp}/a.zip" run)"
check "摘要行数不足判拒绝" 1 "$?" "${out}" "summary.tsv 应为"

zip rc1
out="$(MODE=ok ZIP="${tmp}/a.zip" run)"
check "判定不符判拒绝" 1 "$?" "${out}" "rc=1 verdict=判负"

zip
out="$(MODE=expired ZIP="${tmp}/a.zip" run)"
check "制品过期判拒绝" 1 "$?" "${out}" "已过保留期"

out="$(MODE=noart ZIP="${tmp}/a.zip" run)"
check "缺制品判拒绝" 1 "$?" "${out}" "没有 gate-set-evidence 制品"

out="$(MODE=norun ZIP="${tmp}/a.zip" run)"
check "无成功轮次退 5" 5 "$?" "${out}" "没有成功的"

zip
out="$(MODE=runbad ZIP="${tmp}/a.zip" run --run 777)"
check "轮次结论不符判拒绝" 1 "$?" "${out}" "结论是 failure"

out="$(MODE=runsha ZIP="${tmp}/a.zip" run --run 777)"
check "轮次提交不符退 5" 5 "$?" "${out}" "与 --sha 不同"

zip slip
out="$(MODE=ok ZIP="${tmp}/a.zip" run)"
check "目录外条目判拒绝" 1 "$?" "${out}" "制品条目不合法"
[ -f "${tmp}/evil.txt" ] && bad "目录外条目已落盘" || ok "目录外条目未落盘"

if [ "${fails}" -ne 0 ]; then
    printf 'test_gate_evidence: %d 项失败\n' "${fails}"
    exit 1
fi
printf 'test_gate_evidence: 全部通过\n'
