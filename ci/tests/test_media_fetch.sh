#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/test_media_fetch.sh — media-fetch.sh 的 --skip 与镜像排序契约回归
#
# 调用方按模式传入跳过名单：空值表示不跳过，非空表示整项剔除。三种漂移
# 都会让「少下一件」变成静默行为：名单没命中却照样放行、全部被剔除后
# 空转成功、空值被当作一个真实文件名。摘要相符的复用路径不触网，因此
# 本用例可在任何机器上复跑。
#
# 镜像排序用假的 python 探测脚本与假的 curl 命令验证：只在真触网时按
# 探测输出重排，探测工具缺失时保持表序，全程不发网络请求。
#
# 用法: bash ci/tests/test_media_fetch.sh
# 退出码: 0 全部通过；1 有断言失败。
# ===========================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
GATE="${ROOT}/ci/gates/media-fetch.sh"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
fails=0

dir="${tmp}/media"
mkdir -p "${dir}"
printf 'payload\n' >"${dir}/a.iso"
sum="$(sha256sum "${dir}/a.iso" | cut -d' ' -f1)"
mirror="http://127.0.0.1:9/m"

run()
{
    out="$(bash "${GATE}" "$@" 2>&1)"
    rc=$?
}

fakebin="${tmp}/bin"
mkdir -p "${fakebin}"
curl_log="${tmp}/curl.log"
cat >"${fakebin}/curl" <<'EOF'
#!/usr/bin/env bash
for arg in "$@"; do
    url="${arg}"
done
printf '%s\n' "${url}" >>"${CURL_LOG}"
echo "curl down: ${url}" >&2
exit 22
EOF
chmod +x "${fakebin}/curl"

probe="${tmp}/probe.py"
cat >"${probe}" <<'EOF'
#!/usr/bin/env python3
import sys
roots = [a for a in sys.argv[1:] if a.startswith(("http://", "https://"))]
for root in reversed(roots):
    print(root)
EOF
slow="http://slow.invalid/m"
fast="http://fast.invalid/m"
miss="${tmp}/miss"

trace_run()
{
    : >"${curl_log}"
    out="$(env PATH="${fakebin}:${PATH}" CURL_LOG="${curl_log}" \
        MEDIA_PROBE_TOOL="${1}" MEDIA_PROBE_TIME=1 \
        bash "${GATE}" --dir "${miss}" --mirror "${slow}" \
        --mirror "${fast}" b.iso ISO/aarch64 "${sum}" 2>&1)"
    rc=$?
}

ok() { printf 'ok   %s\n' "$*"; }
bad() { printf 'FAIL %s\n' "$*"; fails=$((fails + 1)); }

check()
{
    local name="$1" want="$2" needle="$3"

    if [ "${rc}" -ne "${want}" ]; then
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

run --help
check "帮助打印用法" 0 "用法:"

run --dir "${dir}" --mirror "${mirror}" a.iso ISO/aarch64
check "三元组不完整退 5" 5 "三元组不完整"

run --dir "${dir}" --mirror "${mirror}" --skip ghost a.iso ISO/aarch64 "${sum}"
check "跳过名未命中退 5" 5 "未命中任何介质"

run --dir "${dir}" --mirror "${mirror}" --skip a.iso a.iso ISO/aarch64 "${sum}"
check "全部被剔除退 5" 5 "都被 --skip 排除"

run --dir "${dir}" --mirror "${mirror}" --skip "" a.iso ISO/aarch64 "${sum}"
check "空跳过名不生效并复用" 0 "复用已有文件"

trace_run "${probe}"
first="$(sed -n '1p' "${curl_log}")"
second="$(sed -n '2p' "${curl_log}")"
if [ "${rc}" -eq 1 ] && [ "${first}" = "${fast%/}/ISO/aarch64/b.iso" ] &&
    [ "${second}" = "${slow%/}/ISO/aarch64/b.iso" ]; then
    ok "探测输出重排为实际尝试顺序"
else
    bad "探测输出未重排尝试顺序（rc=${rc}，first=${first}，second=${second}）"
    printf '%s\n' "${out}" >&2
fi

trace_run "${tmp}/no-such-probe"
first="$(sed -n '1p' "${curl_log}")"
if [ "${rc}" -eq 1 ] && [ "${first}" = "${slow%/}/ISO/aarch64/b.iso" ]; then
    ok "探测工具缺失时保持表序"
else
    bad "探测工具缺失未保持表序（rc=${rc}，first=${first}）"
    printf '%s\n' "${out}" >&2
fi

if [ "${fails}" -ne 0 ]; then
    exit 1
fi
printf '== %s passed ==\n' "$(basename "$0")"
exit 0
