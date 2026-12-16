#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/test_container_load.sh — ci/gates/container-load.sh 的分支回归
#
# 钉住的判据：
#   负向：--file 缺失退 5；镜像文件不存在退 1；docker load 输出无
#         Loaded image 行退 1；容器内 os-release 不是 openEuler 退 1。
#   正向：假 docker 返回 openEuler 镜像，门禁打印就绪并把镜像名写入
#         CI_ENV_FILE（默认键与 --env-key 均验证）。
#
# 用法: bash ci/tests/test_container_load.sh
# 退出码: 0 全部通过；1 有断言失败。
# ===========================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
FX="${tmp}/fx"
fails=0

ok() { printf 'ok   %s\n' "$*"; }
bad() { printf 'FAIL %s\n' "$*"; fails=$((fails + 1)); }

mkdir -p "${FX}/ci/gates" "${FX}/ci/lib" "${tmp}/bin"
cp "${ROOT}/ci/gates/container-load.sh" "${FX}/ci/gates/"
cp "${ROOT}/ci/lib/log.sh" "${FX}/ci/lib/"
printf 'tar' >"${tmp}/image.tar"

cat >"${tmp}/bin/docker" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${FAKE_DOCKER_LOG}"
case "$1" in
load)
    if [ -n "${FAKE_LOAD_FAIL:-}" ]; then
        echo "Error: invalid tar archive" >&2
        exit 1
    fi
    printf '%s\n' "${FAKE_LOAD_OUT:-Loaded image: openeuler-build:latest}"
    ;;
run)
    exit "${FAKE_RUN_RC:-0}"
    ;;
esac
EOF
chmod 755 "${tmp}/bin/docker"

run()
{
    PATH="${tmp}/bin:${PATH}" FAKE_DOCKER_LOG="${tmp}/docker.log" \
        CI_ENV_FILE="${tmp}/env" FAKE_LOAD_OUT="${1:-Loaded image: openeuler-build:latest}" \
        FAKE_LOAD_FAIL="${FAKE_LOAD_FAIL:-}" FAKE_RUN_RC="${FAKE_RUN_RC:-0}" \
        bash "${FX}/ci/gates/container-load.sh" "${@:2}" 2>&1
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

out="$(run 'Loaded image: openeuler-build:latest')"; rc=$?
check "缺 --file 退 5" 5 "${rc}" "${out}" "--file 必填"

out="$(run 'Loaded image: openeuler-build:latest' --file "${tmp}/nope.tar")"; rc=$?
check "镜像文件不存在退 1" 1 "${rc}" "${out}" "镜像文件不存在"

FAKE_LOAD_FAIL=1 run 'Loaded image: openeuler-build:latest' --file "${tmp}/image.tar" >"${tmp}/out1" 2>&1; rc=$?
out="$(cat "${tmp}/out1")"
check "无法解析镜像名退 1" 1 "${rc}" "${out}" "无法解析镜像名"

FAKE_RUN_RC=1 run 'Loaded image: openeuler-build:latest' --file "${tmp}/image.tar" >"${tmp}/out2" 2>&1; rc=$?
out="$(cat "${tmp}/out2")"
check "非 openEuler 退 1" 1 "${rc}" "${out}" "容器镜像不是 openEuler"

out="$(run 'Loaded image: openeuler-build:latest' --file "${tmp}/image.tar")"; rc=$?
check "openEuler 镜像退 0" 0 "${rc}" "${out}" "构建镜像就绪: openeuler-build:latest"
grep -qx 'AIRYMAX_BUILD_IMAGE=openeuler-build:latest' "${tmp}/env" &&
    grep -q 'run --rm openeuler-build:latest grep' "${tmp}/docker.log" &&
    ok "默认环境键与身份校验命令已钉住" || bad "默认环境键或 docker 调用不符"

out="$(run 'Loaded image: openeuler-build:latest' --file "${tmp}/image.tar" --env-key CUSTOM_IMG)"; rc=$?
check "自定义环境键退 0" 0 "${rc}" "${out}" "构建镜像就绪: openeuler-build:latest"
grep -qx 'CUSTOM_IMG=openeuler-build:latest' "${tmp}/env" &&
    ok "--env-key 写入环境文件" || bad "--env-key 未写入环境文件"

if [ "${fails}" -eq 0 ]; then
    printf '== %s passed ==\n' "$(basename "$0")"
fi
exit $((fails > 0 ? 1 : 0))
