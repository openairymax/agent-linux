#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/test_release_kernel.sh — release-kernel 门禁回归夹具
#
# 门禁判据：build 按 x86_64/aarch64/riscv64/loongarch64 四腿调用
# distro/scripts/build-kernel.sh（交叉腿带 --cross）并把 RPM 收进 dist/rpm，
# 缺构建/缺 RPM 均 exit 1；matrix 要求每架构至少一个 RPM、主包与子包齐全、
# 包数精确吻合（tools 仅 x86_64）；无参数/未知子命令 exit 5。夹具用假构建
# 脚本与假 rpm 在临时树中驱动，不触发真实 RPM 构建。
#
# 用法: bash ci/tests/test_release_kernel.sh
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

mkdir -p "${FX}/ci/gates" "${FX}/ci/lib" "${FX}/distro/scripts" \
    "${FX}/bin" "${FX}/core" "${FX}/kernel"
cp "${ROOT}/ci/gates/release-kernel.sh" "${FX}/ci/gates/"
cp "${ROOT}/ci/lib/log.sh" "${FX}/ci/lib/"

for c in bash basename dirname mkdir cp ls sort grep tr cat rm chmod; do
    p="$(command -v "${c}" 2>/dev/null || true)"
    [ -n "${p}" ] && ln -s "${p}" "${FX}/core/${c}"
done

cat >"${FX}/distro/scripts/build-kernel.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${RK_ARGS_LOG:-/dev/null}"
mode="${RK_BUILD_MODE:-ok}"
out=""
arch=""
while [ "$#" -gt 0 ]; do
    case "$1" in
    --out)
        out="$2"
        shift 2
        ;;
    --arch)
        arch="$2"
        shift 2
        ;;
    *) shift ;;
    esac
done
case "${mode}" in
fail)
    echo 'build-kernel: failed' >&2
    exit 1
    ;;
norpm) exit 0 ;;
esac
mkdir -p "${out}/RPMS/${arch}"
: >"${out}/RPMS/${arch}/airymaxos-kernel-1.0-1.${arch}.rpm"
exit 0
EOF
cat >"${FX}/bin/rpmbuild" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
cat >"${FX}/bin/rpm" <<'EOF'
#!/usr/bin/env bash
dir=""
for a in "$@"; do
    case "$a" in
    *.rpm)
        dir="${a%/*}"
        break
        ;;
    esac
done
if [ -n "${dir}" ] && [ -f "${dir}/packages.txt" ]; then
    cat "${dir}/packages.txt"
    exit 0
fi
exit 1
EOF
chmod +x "${FX}/distro/scripts/build-kernel.sh" "${FX}/bin/rpmbuild" \
    "${FX}/bin/rpm"

# seed_matrix — 生成四架构齐全的 RPM 与包清单，并清理旧产物
seed_matrix()
{
    local arch
    rm -rf "${FX}/dist"
    for arch in x86_64 aarch64 riscv64 loongarch64; do
        mkdir -p "${FX}/dist/rpm/${arch}"
        : >"${FX}/dist/rpm/${arch}/airymaxos-kernel.rpm"
        {
            printf 'airymaxos-kernel %s\n' "${arch}"
            printf 'airymaxos-kernel-core %s\n' "${arch}"
            printf 'airymaxos-kernel-headers %s\n' "${arch}"
            printf 'airymaxos-kernel-devel %s\n' "${arch}"
            printf 'airymaxos-kernel-modules %s\n' "${arch}"
            if [ "${arch}" = x86_64 ]; then
                printf 'airymaxos-kernel-tools x86_64\n'
            fi
        } >"${FX}/dist/rpm/${arch}/packages.txt"
    done
}

run()
{
    local bin="$1"
    shift
    (
        cd "${FX}" &&
            PATH="${bin}:${FX}/core" GITHUB_ACTIONS='' \
                RUNNER_TEMP="${tmp}/runner" GITHUB_WORKSPACE="${FX}" \
                RK_ARGS_LOG="${tmp}/args.log" \
                "${SELF}" "${FX}/ci/gates/release-kernel.sh" "$@" 2>&1
    )
}

out="$(run "${FX}/bin" -h)"; rc=$?
check "帮助退 0" 0 "${rc}" "${out}" \
    "用法: ci/ci.sh release-kernel <build|matrix>"

out="$(run "${FX}/bin")"; rc=$?
check "无子命令退 5" 5 "${rc}" "${out}" \
    "用法: ci/ci.sh release-kernel <build|matrix>"

out="$(run "${FX}/bin" bogus)"; rc=$?
check "未知子命令退 5" 5 "${rc}" "${out}" \
    "用法: ci/ci.sh release-kernel <build|matrix>"

seed_matrix
out="$(run "${FX}/bin" matrix)"; rc=$?
check "matrix 合规通过" 0 "${rc}" "${out}" "内核 RPM 总数: 21"

seed_matrix
rm -rf "${FX}/dist/rpm/aarch64"
out="$(run "${FX}/bin" matrix)"; rc=$?
check "架构无 RPM 判负" 1 "${rc}" "${out}" \
    "aarch64 未产出任何 RPM"

seed_matrix
sed -i '/airymaxos-kernel-tools/d' \
    "${FX}/dist/rpm/x86_64/packages.txt"
out="$(run "${FX}/bin" matrix)"; rc=$?
check "缺子包判负" 1 "${rc}" "${out}" \
    "x86_64 缺少 airymaxos-kernel-tools"

seed_matrix
printf 'airymaxos-kernel-tools aarch64\n' \
    >>"${FX}/dist/rpm/aarch64/packages.txt"
out="$(run "${FX}/bin" matrix)"; rc=$?
check "多余子包判负" 1 "${rc}" "${out}" \
    "aarch64 包数 6，期望 5"

cp -a "${FX}/bin" "${tmp}/bin-norpm"
rm -f "${tmp}/bin-norpm/rpm"
out="$(run "${tmp}/bin-norpm" matrix)"; rc=$?
check "缺 rpm 命令判负" 1 "${rc}" "${out}" "缺少命令: rpm"

cp -a "${FX}/bin" "${tmp}/bin-norb"
rm -f "${tmp}/bin-norb/rpmbuild"
rm -f "${tmp}/args.log"
out="$(RK_BUILD_MODE=ok run "${tmp}/bin-norb" build)"; rc=$?
check "缺 rpmbuild 命令判负" 1 "${rc}" "${out}" "缺少命令: rpmbuild"

rm -f "${tmp}/args.log"
out="$(RK_BUILD_MODE=fail run "${FX}/bin" build)"; rc=$?
check "单腿构建失败判负" 1 "${rc}" "${out}" \
    "内核构建失败: x86_64"

out="$(RK_BUILD_MODE=norpm run "${FX}/bin" build)"; rc=$?
check "未产出 RPM 判负" 1 "${rc}" "${out}" "未产出 x86_64 RPM"

seed_matrix
rm -f "${tmp}/args.log"
out="$(RK_BUILD_MODE=ok run "${FX}/bin" build)"; rc=$?
check "build 正向通过" 0 "${rc}" "${out}" \
    "四架构内核 RPM 已就绪"
if [ -f "${tmp}/args.log" ] &&
    grep -q -- '--arch aarch64' "${tmp}/args.log" &&
    grep -q -- '--cross aarch64-linux-gnu-' "${tmp}/args.log" &&
    grep -q -- '--cross loongarch64-linux-gnu-' "${tmp}/args.log"; then
    ok "四腿参数与交叉前缀已对齐"
else
    bad "四腿参数缺 --arch/--cross"
fi
if [ -f "${FX}/dist/rpm/loongarch64/airymaxos-kernel-1.0-1.loongarch64.rpm" ]; then
    ok "RPM 已收入 dist/rpm"
else
    bad "dist/rpm 未收到 loongarch64 RPM"
fi

if [ "${fails}" -ne 0 ]; then
    printf 'test_release_kernel: %d 项失败\n' "${fails}" >&2
    exit 1
fi
printf 'test_release_kernel: 全部通过\n'
