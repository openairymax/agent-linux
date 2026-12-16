#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/test_release_prune.sh — release-prune 门禁回归夹具
#
# 钉住的判据：
#   正向：按 agent-linux-*.sha256sum 算期望集（扣除 oci-image-*），演练
#         无令牌可跑且只列「待删除」不发 DELETE；真删时 DELETE 退 204 后
#         报「已删除」；页面与期望集一致时不删；Release 404 视为无需清理。
#   负向：缺 --tag/--repo/目录/令牌、清单缺失或不唯一退 5；未知参数退 5；
#         读接口 500 与 DELETE 500 退 1 且指明失败对象。
#
# 用法: bash ci/tests/test_release_prune.sh
# 退出码: 0 全部通过；1 有断言失败。
# ===========================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
FX="${tmp}/fx"
STUB="${tmp}/stub"
BODY="${tmp}/body"
LOG="${tmp}/calls.log"
fails=0

mkdir -p "${FX}/ci/gates" "${FX}/ci/lib" "${FX}/dist" "${STUB}"
cp "${ROOT}/ci/gates/release-prune.sh" "${FX}/ci/gates/"
cp "${ROOT}/ci/lib/log.sh" "${FX}/ci/lib/"
cp "${ROOT}/ci/lib/release_assets.sh" "${FX}/ci/lib/"

cat >"${STUB}/curl" <<'EOF'
#!/usr/bin/env bash
method="GET" out="" url=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        -X) method="$2"; shift 2 ;;
        -o) out="$2"; shift 2 ;;
        -w|-H|--data-binary) shift 2 ;;
        -sS|-sSL|-L) shift ;;
        *) url="$1"; shift ;;
    esac
done
printf '%s %s\n' "${method}" "${url}" >>"${STUB_LOG}"
if [ "${method}" = "DELETE" ]; then
    code="${STUB_DEL_CODE:-204}"
else
    code="${STUB_CODE:-200}"
fi
if [ -n "${out}" ] && [ "${out}" != "/dev/null" ]; then
    if [ "${method}" = "GET" ]; then
        cp "${STUB_BODY}" "${out}"
    else
        : >"${out}"
    fi
fi
printf '%s' "${code}"
EOF
chmod +x "${STUB}/curl"
export STUB_BODY="${BODY}" STUB_LOG="${LOG}" PATH="${STUB}:${PATH}"
unset GITHUB_TOKEN GH_TOKEN GITHUB_REPOSITORY || true

SUMS="agent-linux-0.0.4.sha256sum"
NOTES="agent-linux-0.0.4-release-notes.md"
{
    printf '%064d  %s\n' 0 a.rpm
    printf '%064d  %s\n' 0 a.rpm.asc
    printf '%064d  %s\n' 0 b.rpm
    printf '%064d  %s\n' 0 b.rpm.asc
    printf '%064d  %s\n' 0 oci-image-v0.0.4.tar
} >"${FX}/dist/${SUMS}"
WANT=("${SUMS}" "${SUMS}.asc" "${NOTES}" "${NOTES}.asc"
      a.rpm a.rpm.asc b.rpm b.rpm.asc)

assets()
{
    printf '{"assets":['
    local i=0 name
    for name in "$@"; do
        [ "${i}" -gt 0 ] && printf ','
        printf '{"id":%d,"name":"%s"}' "$((i + 1))" "${name}"
        i=$((i + 1))
    done
    printf ']}'
}

ok() { printf 'ok   %s\n' "$*"; }
bad() { printf 'FAIL %s\n' "$*"; fails=$((fails + 1)); }

run()
{
    ( cd "${FX}" && bash ci/gates/release-prune.sh \
        --tag v0.0.4 --repo o/r --dir "${FX}/dist" "$@" ) 2>&1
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

# 正向：演练只列陈旧项，不发 DELETE，且无令牌允许
assets "${WANT[@]}" c.rpm >"${BODY}"
: >"${LOG}"
out="$(STUB_CODE=200 run --dry-run)"; rc=$?
check "演练退 0 并列陈旧项" 0 "${rc}" "${out}" "待删除 c.rpm"
case "${out}" in
*"演练: 本次发布 8 项，陈旧 1 项"*) ok "演练统计正确" ;;
*) bad "演练统计不符"; printf '%s\n' "${out}" >&2 ;;
esac
grep -q '^DELETE ' "${LOG}" && bad "演练不应发 DELETE" || ok "演练只读"

# 正向：真删 204
: >"${LOG}"
out="$(GITHUB_TOKEN=x STUB_DEL_CODE=204 run)"; rc=$?
check "真删退 0" 0 "${rc}" "${out}" "已删除 c.rpm"
grep -q '^DELETE .*/releases/assets/9$' "${LOG}" &&
    ok "DELETE 指向陈旧资产 id" || bad "DELETE 目标不符"
case "${out}" in
*"已清理陈旧 1 项"*) ok "清理统计正确" ;;
*) bad "清理统计不符" ;;
esac

# 正向：GH_TOKEN 等价可用
: >"${LOG}"
out="$(GH_TOKEN=y STUB_DEL_CODE=204 run)"; rc=$?
check "GH_TOKEN 可用" 0 "${rc}" "${out}" "已删除 c.rpm"

# 正向：页面与期望集一致时零删除
assets "${WANT[@]}" >"${BODY}"
: >"${LOG}"
out="$(GITHUB_TOKEN=x run)"; rc=$?
check "一致时退 0" 0 "${rc}" "${out}" "已清理陈旧 0 项"
grep -q '^DELETE ' "${LOG}" && bad "一致时不应 DELETE" || ok "一致时无删除"

# 正向：Release 不存在按无需清理处理
: >"${LOG}"
out="$(GITHUB_TOKEN=x STUB_CODE=404 run)"; rc=$?
check "Release 404 退 0" 0 "${rc}" "${out}" "尚未建立，无需清理"

# 负向：删除失败与读接口失败
assets "${WANT[@]}" c.rpm >"${BODY}"
out="$(GITHUB_TOKEN=x STUB_DEL_CODE=500 run)"; rc=$?
check "DELETE 失败退 1" 1 "${rc}" "${out}" "删除 c.rpm 失败: HTTP 500"
out="$(STUB_CODE=500 run --dry-run)"; rc=$?
check "读接口 500 退 1" 1 "${rc}" "${out}" "读取 Release v0.0.4 失败: HTTP 500"

# 负向：参数与前置条件
out="$(cd "${FX}" && bash ci/gates/release-prune.sh --repo o/r 2>&1)"; rc=$?
check "缺 --tag 退 5" 5 "${rc}" "${out}" "缺少 --tag"
out="$(cd "${FX}" && bash ci/gates/release-prune.sh --tag v0.0.4 2>&1)"; rc=$?
check "缺 --repo 退 5" 5 "${rc}" "${out}" "缺少 --repo"
out="$(cd "${FX}" && bash ci/gates/release-prune.sh --tag v0.0.4 \
    --repo o/r --dir /nonexistent 2>&1)"; rc=$?
check "目录不存在退 5" 5 "${rc}" "${out}" "目录不存在"
out="$(cd "${FX}" && GITHUB_TOKEN='' GH_TOKEN='' \
    bash ci/gates/release-prune.sh \
    --tag v0.0.4 --repo o/r --dir "${FX}/dist" 2>&1)"; rc=$?
check "真删缺令牌退 5" 5 "${rc}" "${out}" "缺少 GITHUB_TOKEN"
out="$(bash ci/gates/release-prune.sh --tag v0.0.4 --repo o/r --bogus 2>&1)"; rc=$?
check "未知参数退 5" 5 "${rc}" "${out}" "未知参数: --bogus"
out="$(bash ci/gates/release-prune.sh --help 2>&1)"; rc=$?
check "帮助退 0" 0 "${rc}" "${out}" "用法:"

# 负向：期望集来源不满足
mkdir -p "${FX}/empty" "${FX}/two"
out="$(STUB_CODE=200 run --dry-run --dir "${FX}/empty")"; rc=$?
check "缺摘要清单退 5" 5 "${rc}" "${out}" "未找到摘要清单"
cp "${FX}/dist/${SUMS}" "${FX}/two/${SUMS}"
cp "${FX}/dist/${SUMS}" "${FX}/two/agent-linux-0.0.5.sha256sum"
out="$(STUB_CODE=200 run --dry-run --dir "${FX}/two")"; rc=$?
check "摘要清单不唯一退 5" 5 "${rc}" "${out}" "摘要清单应恰好一份"

if [ "${fails}" -ne 0 ]; then
    printf 'test_release_prune: %d 项失败\n' "${fails}"
    exit 1
fi
printf 'test_release_prune: 全部通过\n'
