#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/test_release_deps.sh — release-deps 门禁回归夹具
#
# 门禁判据：apt update 与宿主/交叉依赖安装各阶段失败均以 exit 1 判负，
# clang/llvm-strip 与三架构交叉 strip 缺任一报「缺少命令」，通过时补齐
# loongarch 无版本号 gcc 链接并报 18 宿主包/3 套交叉工具链就绪。夹具用假
# apt-get/sudo 与隔离 PATH 驱动，假 sudo 只记录 ln 调用、绝不写宿主。
#
# 用法: bash ci/tests/test_release_deps.sh
# 退出码: 0 全部断言通过；1 有断言失败。
# ===========================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
FX="${tmp}/fx"
fails=0
SELF="$(command -v bash)"

ok() { printf 'ok   %s\n' "$*"; }
bad() { printf 'FAIL %s\n' "$*"; fails=$((fails + 1)); }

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

mkdir -p "${FX}/ci/gates" "${FX}/ci/lib" "${FX}/bin" "${FX}/core" \
    "${tmp}/apt-src"
cp "${ROOT}/ci/gates/release-deps.sh" "${FX}/ci/gates/"
cp "${ROOT}/ci/lib/log.sh" "${ROOT}/ci/lib/apt.sh" "${FX}/ci/lib/"

for c in bash basename dirname id mkdir mktemp rm timeout; do
    p="$(command -v "${c}")"
    ln -s "${p}" "${FX}/core/${c}"
done

cat >"${FX}/bin/sudo" <<'EOF'
#!/usr/bin/env bash
if [ "${1:-}" = ln ]; then
    printf '%s\n' "$*" >>"${RELEASE_DEPS_LOG:-/dev/null}"
    exit 0
fi
exec "$@"
EOF
cat >"${FX}/bin/apt-get" <<'EOF'
#!/usr/bin/env bash
mode="${RELEASE_DEPS_APT:-ok}"
has_update=0
has_install=0
cross=0
for a in "$@"; do
    [ "${a}" = update ] && has_update=1
    [ "${a}" = install ] && has_install=1
    [ "${a}" = gcc-aarch64-linux-gnu ] && cross=1
done
if [ "${mode}" = update-fail ] && [ "${has_update}" -eq 1 ]; then
    echo 'E: failed to update' >&2
    exit 100
fi
if [ "${mode}" = install-fail ] && [ "${has_install}" -eq 1 ]; then
    echo 'E: failed to install' >&2
    exit 100
fi
if [ "${mode}" = cross-fail ] && [ "${cross}" -eq 1 ]; then
    echo 'E: failed cross gcc' >&2
    exit 100
fi
exit 0
EOF
for tool in clang llvm-strip loongarch64-linux-gnu-gcc-13 \
    aarch64-linux-gnu-strip riscv64-linux-gnu-strip \
    loongarch64-linux-gnu-strip; do
    printf '#!/usr/bin/env bash\nexit 0\n' >"${FX}/bin/${tool}"
done
chmod +x "${FX}/bin/apt-get" "${FX}/bin/sudo" "${FX}/bin/"*

run()
{
    local bin="$1"
    shift
    PATH="${bin}:${FX}/core" APT_TIMEOUT=5 APT_TRIES=1 \
        APT_SRC_DIR="${tmp}/apt-src" \
        RELEASE_DEPS_LOG="${tmp}/sudo.log" GITHUB_ACTIONS='' \
        "${SELF}" "${FX}/ci/gates/release-deps.sh" "$@" 2>&1
}

out="$(run "${FX}/bin" -h)"; rc=$?
check "帮助退 0" 0 "${rc}" "${out}" "用法: ci/ci.sh release-deps"

out="$(run "${FX}/bin" --bogus)"; rc=$?
check "未知参数判负" 1 "${rc}" "${out}" "未知参数"

out="$(RELEASE_DEPS_APT=update-fail run "${FX}/bin")"; rc=$?
check "apt update 失败判负" 1 "${rc}" "${out}" "apt update 失败"

out="$(RELEASE_DEPS_APT=install-fail run "${FX}/bin")"; rc=$?
check "宿主依赖安装失败判负" 1 "${rc}" "${out}" "宿主依赖安装失败"

out="$(RELEASE_DEPS_APT=cross-fail run "${FX}/bin")"; rc=$?
check "交叉工具链安装失败判负" 1 "${rc}" "${out}" \
    "交叉工具链安装失败"

cp -a "${FX}/bin" "${tmp}/bin-noclang"
rm -f "${tmp}/bin-noclang/clang"
out="$(run "${tmp}/bin-noclang")"; rc=$?
check "缺 clang 判负" 1 "${rc}" "${out}" "缺少命令: clang"

cp -a "${FX}/bin" "${tmp}/bin-nostrip"
rm -f "${tmp}/bin-nostrip/riscv64-linux-gnu-strip"
out="$(run "${tmp}/bin-nostrip")"; rc=$?
check "缺交叉 strip 判负" 1 "${rc}" "${out}" \
    "缺少命令: riscv64-linux-gnu-strip"

rm -f "${tmp}/sudo.log"
out="$(run "${FX}/bin")"; rc=$?
check "合规路径通过" 0 "${rc}" "${out}" \
    "内核构建工具链就绪（18 个宿主包, 3 套交叉工具链）"
if [ -f "${tmp}/sudo.log" ] &&
    grep -q '^ln -sf .*loongarch64-linux-gnu-gcc-13 /usr/local/bin/loongarch64-linux-gnu-gcc$' \
        "${tmp}/sudo.log"; then
    ok "loongarch 无版本号链接调用已对齐"
else
    bad "sudo ln 调用参数不符（宿主未被写入）"
fi

if [ "${fails}" -ne 0 ]; then
    printf 'test_release_deps: %d 项失败\n' "${fails}" >&2
    exit 1
fi
printf 'test_release_deps: 全部通过\n'
