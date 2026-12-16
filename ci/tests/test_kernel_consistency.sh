#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/test_kernel_consistency.sh — kernel-consistency 门禁回归夹具
#
# 门禁判据：--kind 只接受五类子检查与 all；specver 透传 build-kernel
# --check-version 退出码；matrix/abi/codegen 透传校验器退出码；uapi 要求
# headers_install 成功且每个导出头在假 cc 下自包含编译通过；任一子检查失败
# 最终统一以 exit 1 报「一致性校验未通过」。夹具用假校验器与假 make/cc
# 在临时树中驱动，不跑真实代码生成或头文件安装。
#
# 用法: bash ci/tests/test_kernel_consistency.sh
# 退出码: 0 全部断言通过；1 有断言失败。
# ===========================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
FX="${tmp}/fx"
fails=0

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
    "${FX}/tools/ci-matrix" "${FX}/tools/abi-check" "${FX}/tools/codegen" \
    "${FX}/kernel" "${FX}/bin"
cp "${ROOT}/ci/gates/kernel-consistency.sh" "${FX}/ci/gates/"
cp "${ROOT}/ci/lib/log.sh" "${FX}/ci/lib/"

cat >"${FX}/distro/scripts/build-kernel.sh" <<'EOF'
#!/usr/bin/env bash
if [ "${1:-}" = --check-version ]; then
    if [ "${CONS_VER_MODE:-ok}" = drift ]; then
        echo '内核版本漂移: Makefile 6.6.99，配方 6.6.98' >&2
        exit 5
    fi
    echo '6.6.99'
    exit 0
fi
exit 5
EOF
mkpy() {
    local file="$1" var="$2"
    printf '#!/usr/bin/env python3\nimport os, sys\nsys.exit(1 if os.environ.get("%s") == "fail" else 0)\n' \
        "${var}" >"${file}"
}
mkpy "${FX}/tools/ci-matrix/ci_matrix.py" "CONS_MATRIX_MODE"
mkpy "${FX}/tools/abi-check/abi_check.py" "CONS_ABI_MODE"
mkpy "${FX}/tools/codegen/run_codegen.py" "CONS_CODEGEN_MODE"

cat >"${FX}/bin/make" <<'EOF'
#!/usr/bin/env bash
inst=""
for a in "$@"; do
    case "$a" in
    INSTALL_HDR_PATH=*) inst="${a#*=}" ;;
    esac
done
if [ "${CONS_MAKE_MODE:-ok}" = fail ]; then
    echo 'make: headers_install failed' >&2
    exit 2
fi
[ -n "${inst}" ] || exit 1
mkdir -p "${inst}/include/linux/airymax"
printf '/* SPDX-License-Identifier: GPL-2.0-only WITH Linux-syscall-note */\n#define AIRY_UAPI_OK 1\n' \
    >"${inst}/include/linux/airymax/airy.h"
if [ "${CONS_MAKE_MODE:-ok}" = nonsc ]; then
    printf '/* AIRY_NON_SC */\nint airy_non_sc(void);\n' \
        >"${inst}/include/linux/airymax/bad.h"
fi
exit 0
EOF
cat >"${FX}/bin/cc" <<'EOF'
#!/usr/bin/env bash
inc="" src=""
for a in "$@"; do
    case "$a" in
    -I*) inc="${a#-I}" ;;
    *.c) src="$a" ;;
    esac
done
hdr=""
if [ -n "${src}" ] && [ -f "${src}" ]; then
    hdr="$(sed -n 's/^#include <\(.*\)>$/\1/p' "${src}" | head -n 1)"
fi
if [ -n "${hdr}" ] && [ -f "${inc}/${hdr}" ] &&
    grep -q 'AIRY_NON_SC' "${inc}/${hdr}"; then
    echo "error: 'airy_non_sc' undeclared (header ${hdr})" >&2
    exit 1
fi
exit 0
EOF
chmod +x "${FX}/distro/scripts/build-kernel.sh" "${FX}/bin/make" \
    "${FX}/bin/cc"

run()
{
    PATH="${FX}/bin:${PATH}" GITHUB_ACTIONS='' \
        bash "${FX}/ci/gates/kernel-consistency.sh" "$@" 2>&1
}

out="$(run -h)"; rc=$?
check "帮助退 0" 0 "${rc}" "${out}" "用法:"

out="$(run --bogus)"; rc=$?
check "未知参数退 5" 5 "${rc}" "${out}" "未知参数"

out="$(run --kind bogus)"; rc=$?
check "非法 kind 退 5" 5 "${rc}" "${out}" "--kind 只接受"

out="$(run --kind specver)"; rc=$?
check "specver 合规通过" 0 "${rc}" "${out}" \
    "一致性校验通过（kind=specver）"
case "${out}" in
*"内核版本 6.6.99"*) ok "specver 打印版本" ;;
*) bad "specver 未打印版本" ;;
esac

out="$(CONS_VER_MODE=drift run --kind specver)"; rc=$?
check "specver 版本漂移判负" 1 "${rc}" "${out}" \
    "一致性校验未通过（kind=specver）"

out="$(run --kind matrix)"; rc=$?
check "matrix 合规通过" 0 "${rc}" "${out}" \
    "一致性校验通过（kind=matrix）"

out="$(CONS_MATRIX_MODE=fail run --kind matrix)"; rc=$?
check "matrix 漂移判负" 1 "${rc}" "${out}" \
    "一致性校验未通过（kind=matrix）"

out="$(run --kind abi)"; rc=$?
check "abi 合规通过" 0 "${rc}" "${out}" \
    "一致性校验通过（kind=abi）"

out="$(CONS_ABI_MODE=fail run --kind abi)"; rc=$?
check "abi 漂移判负" 1 "${rc}" "${out}" \
    "一致性校验未通过（kind=abi）"

out="$(run --kind codegen)"; rc=$?
check "codegen 合规通过" 0 "${rc}" "${out}" \
    "一致性校验通过（kind=codegen）"

out="$(CONS_CODEGEN_MODE=fail run --kind codegen)"; rc=$?
check "codegen 漂移判负" 1 "${rc}" "${out}" \
    "一致性校验未通过（kind=codegen）"

out="$(run --kind uapi)"; rc=$?
check "uapi 自包含通过" 0 "${rc}" "${out}" \
    "一致性校验通过（kind=uapi）"

out="$(CONS_MAKE_MODE=fail run --kind uapi)"; rc=$?
check "headers_install 失败判负" 1 "${rc}" "${out}" \
    "headers_install 失败"

out="$(CONS_MAKE_MODE=nonsc run --kind uapi)"; rc=$?
check "非自包含头判负" 1 "${rc}" "${out}" \
    "非自包含: bad.h"
case "${out}" in
*"一致性校验未通过（kind=uapi）"*) ok "uapi 失败汇总退出" ;;
*) bad "uapi 失败未走统一判负" ;;
esac

out="$(run --kind all)"; rc=$?
check "all 合规通过" 0 "${rc}" "${out}" \
    "一致性校验通过（kind=all）"

out="$(CONS_MATRIX_MODE=fail run --kind all)"; rc=$?
check "all 任一子检查失败判负" 1 "${rc}" "${out}" \
    "一致性校验未通过（kind=all）"

if [ "${fails}" -ne 0 ]; then
    printf 'test_kernel_consistency: %d 项失败\n' "${fails}" >&2
    exit 1
fi
printf 'test_kernel_consistency: 全部通过\n'
