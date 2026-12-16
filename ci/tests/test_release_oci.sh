#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/test_release_oci.sh — release-oci 门禁回归夹具
#
# 钉住的判据：
#   正向：build 以 git 末次提交时间补 SOURCE_DATE_EPOCH 并调用 docker
#         build/save，落出 oci-image-<tag>.tar；publish 依次 login、load、
#         push，且 cosign 必须在 push 之后才签。
#   负向：缺子命令/--tag/--ver/令牌退 5；未知参数、docker 各步失败与
#         cosign 失败退 1 并给出可定位的判据串。
#
# 用法: bash ci/tests/test_release_oci.sh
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

mkdir -p "${FX}/ci/gates" "${FX}/ci/lib" "${FX}/ci/container" "${STUB}"
cp "${ROOT}/ci/gates/release-oci.sh" "${FX}/ci/gates/"
cp "${ROOT}/ci/lib/log.sh" "${FX}/ci/lib/"
: >"${FX}/ci/container/Containerfile.agent-base"

cat >"${STUB}/docker" <<'EOF'
#!/usr/bin/env bash
printf 'docker %s\n' "$*" >>"${STUB_LOG}"
case "$1" in
    build) [ "${DOCKER_BUILD_FAIL:-0}" = 0 ] || exit 1 ;;
    save)
        [ "${DOCKER_SAVE_FAIL:-0}" = 0 ] || exit 1
        out=""
        while [ "$#" -gt 0 ]; do
            [ "$1" = "-o" ] && out="$2"
            shift
        done
        printf 'fake-image-layer\n' >"${out}"
        ;;
    login) cat >/dev/null; [ "${DOCKER_LOGIN_FAIL:-0}" = 0 ] || exit 1 ;;
    load)  [ "${DOCKER_LOAD_FAIL:-0}" = 0 ] || exit 1 ;;
    push)  [ "${DOCKER_PUSH_FAIL:-0}" = 0 ] || exit 1 ;;
    *) exit 1 ;;
esac
EOF
cat >"${STUB}/cosign" <<'EOF'
#!/usr/bin/env bash
printf 'cosign %s\n' "$*" >>"${STUB_LOG}"
[ "${COSIGN_FAIL:-0}" = 0 ] || exit 1
EOF
cat >"${STUB}/git" <<'EOF'
#!/usr/bin/env bash
printf 'git %s\n' "$*" >>"${STUB_LOG}"
case "$1" in
    log) printf '1700000000\n' ;;
    *) exit 1 ;;
esac
EOF
chmod +x "${STUB}/docker" "${STUB}/cosign" "${STUB}/git"
export STUB_LOG="${LOG}" PATH="${STUB}:${PATH}"

ok() { printf 'ok   %s\n' "$*"; }
bad() { printf 'FAIL %s\n' "$*"; fails=$((fails + 1)); }

run()
{
    ( cd "${FX}" && bash ci/gates/release-oci.sh "$@" ) 2>&1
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

# 正向：build 默认取 git 末次提交时间补 SOURCE_DATE_EPOCH
: >"${LOG}"
out="$(run build --tag v0.0.4 --ver 0.0.4)"; rc=$?
check "build 正向退 0" 0 "${rc}" "${out}" "已导出 oci-image-v0.0.4.tar"
[ -f "${FX}/oci-image-v0.0.4.tar" ] && ok "tar 已落盘" || bad "未生成 tar"
grep -qF 'SOURCE_DATE_EPOCH=1700000000' "${LOG}" &&
    ok "默认 SOURCE_DATE_EPOCH 取提交时间" || bad "SOURCE_DATE_EPOCH 未补"
grep -qF 'AIRY_VERSION=0.0.4' "${LOG}" &&
    ok "版本号传入构建" || bad "AIRY_VERSION 未传"
grep -qF 'Containerfile.agent-base' "${LOG}" &&
    ok "使用基础镜像配方" || bad "未用 Containerfile.agent-base"

# 正向：显式 SOURCE_DATE_EPOCH 覆盖
: >"${LOG}"
out="$(cd "${FX}" && SOURCE_DATE_EPOCH=42 bash ci/gates/release-oci.sh \
    build --tag v0.0.5 --ver 0.0.5 2>&1)"; rc=$?
check "显式 epoch 构建退 0" 0 "${rc}" "${out}" "已导出 oci-image-v0.0.5.tar"
grep -qF 'SOURCE_DATE_EPOCH=42' "${LOG}" &&
    ok "显式 SOURCE_DATE_EPOCH 透传" || bad "显式 epoch 未透传"

# 正向：publish 顺序 login→load→push→cosign
: >"${LOG}"
out="$(cd "${FX}" && GITHUB_TOKEN=tok bash ci/gates/release-oci.sh \
    publish --tag v0.0.4 2>&1)"; rc=$?
check "publish 正向退 0" 0 "${rc}" "${out}" "已发布 ghcr.io/openairymax/airymaxos:v0.0.4"
lp="$(grep -n '^docker push' "${LOG}" | head -n1 | cut -d: -f1)"
ls="$(grep -n '^cosign sign' "${LOG}" | head -n1 | cut -d: -f1)"
if [ -n "${lp}" ] && [ -n "${ls}" ] && [ "${lp}" -lt "${ls}" ]; then
    ok "cosign 在 push 之后签名"
else
    bad "签名顺序错误（push=${lp:-无} sign=${ls:-无}）"
fi
grep -qF 'docker login ghcr.io' "${LOG}" && ok "先登录 ghcr" || bad "未登录 ghcr"
grep -qF 'docker load -i oci-image-v0.0.4.tar' "${LOG}" &&
    ok "先载入本地 tar" || bad "未载入 tar"

# 负向：参数与前置
out="$(run)"; rc=$?
check "缺子命令退 5" 5 "${rc}" "${out}" "用法:"
out="$(run bogus --tag x)"; rc=$?
check "未知子命令退 5" 5 "${rc}" "${out}" "用法:"
out="$(run build --tag x --bogus)"; rc=$?
check "未知参数判负" 1 "${rc}" "${out}" "未知参数: --bogus"
out="$(run build --ver 0.0.4)"; rc=$?
check "缺 --tag 退 5" 5 "${rc}" "${out}" "缺少 --tag"
out="$(run build --tag v0.0.4)"; rc=$?
check "build 缺 --ver 退 5" 5 "${rc}" "${out}" "缺少 --ver"

# 负向：构建/导出失败
out="$(DOCKER_BUILD_FAIL=1 run build --tag v0.0.4 --ver 0.0.4)"; rc=$?
check "docker build 失败判负" 1 "${rc}" "${out}" "镜像构建失败"
out="$(DOCKER_SAVE_FAIL=1 run build --tag v0.0.4 --ver 0.0.4)"; rc=$?
check "docker save 失败判负" 1 "${rc}" "${out}" "镜像导出失败"

# 负向：publish 令牌与各步
out="$(run publish --tag v0.0.4)"; rc=$?
check "publish 缺令牌退 5" 5 "${rc}" "${out}" "缺少 GITHUB_TOKEN"
out="$(GITHUB_TOKEN=tok DOCKER_LOGIN_FAIL=1 run publish --tag v0.0.4)"; rc=$?
check "ghcr 登录失败判负" 1 "${rc}" "${out}" "ghcr 登录失败"
out="$(GITHUB_TOKEN=tok DOCKER_LOAD_FAIL=1 run publish --tag v0.0.4)"; rc=$?
check "载入失败判负" 1 "${rc}" "${out}" "镜像载入失败"
out="$(GITHUB_TOKEN=tok DOCKER_PUSH_FAIL=1 run publish --tag v0.0.4)"; rc=$?
check "推送失败判负" 1 "${rc}" "${out}" "镜像推送失败"
out="$(GITHUB_TOKEN=tok COSIGN_FAIL=1 run publish --tag v0.0.4)"; rc=$?
check "cosign 失败判负" 1 "${rc}" "${out}" "cosign 签名失败"

# 正负：帮助
out="$(run build --help)"; rc=$?
check "帮助退 0" 0 "${rc}" "${out}" "用法: ci/ci.sh release-oci"

if [ "${fails}" -ne 0 ]; then
    printf 'test_release_oci: %d 项失败\n' "${fails}"
    exit 1
fi
printf 'test_release_oci: 全部通过\n'
