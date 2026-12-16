#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/test_tests_linux.sh — tests-linux 门禁回归夹具
#
# 钉住的判据：
#   负向：缺少 AIRY_HDR_ROOT 时必须拒绝配置路径失败退 1；UAPI 头导出失败、
#         编译失败、ctest 失败、用例数不足、缺少契约用例、缺 unit 标签均退 1；
#         缺 make 前置工具退 1。
#   正向：伪造 make/cmake/ctest 在隔离 FX 树中模拟 headers_install、出树配置、
#         编译、四个契约用例与 unit 标签，门禁退 0 并输出通过语。
#
# 用法: bash ci/tests/test_tests_linux.sh
# 退出码: 0 全部断言通过；1 有断言失败。
# ===========================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
FX="${tmp}/fx"
BIN="${tmp}/bin"
BUILD="${tmp}/build"
fails=0

ok() { printf 'ok   %s\n' "$*"; }
bad() { printf 'FAIL %s\n' "$*"; fails=$((fails + 1)); }

seed()
{
    rm -rf "${FX}" "${BIN}" "${BUILD}"
    mkdir -p "${FX}/ci/gates" "${FX}/ci/lib" "${FX}/kernel" \
        "${FX}/tests-linux" "${BIN}"
    cp "${ROOT}/ci/gates/tests-linux.sh" "${FX}/ci/gates/"
    cp "${ROOT}/ci/lib/log.sh" "${ROOT}/ci/lib/verify.sh" "${FX}/ci/lib/"

    cat >"${BIN}/make" <<'EOF'
#!/usr/bin/env bash
if [ "${FAKE_MAKE_FAIL:-0}" = 1 ]; then
    exit 1
fi
for a in "$@"; do
    case "$a" in
    INSTALL_HDR_PATH=*)
        d="${a#INSTALL_HDR_PATH=}"
        mkdir -p "${d}/include/linux/airymax"
        touch "${d}/include/linux/airymax/ipc.h"
        ;;
    esac
done
exit 0
EOF

    cat >"${BIN}/cmake" <<'EOF'
#!/usr/bin/env bash
case " $* " in
*" -S "*)
    case " $* " in
    *" -DAIRY_HDR_ROOT="*) exit 0 ;;
    *) exit 1 ;;
    esac
    ;;
esac
if [ "${FAKE_CMAKE_BUILD_FAIL:-0}" = 1 ]; then
    exit 1
fi
exit 0
EOF

    cat >"${BIN}/ctest" <<'EOF'
#!/usr/bin/env bash
case " $* " in
*" -N "*)
    n="${FAKE_CTEST_TOTAL:-4}"
    printf 'Total Tests: %s\n' "${n}"
    printf '  Test #1: test_ipc_magic\n'
    printf '  Test #2: test_log_ring_uapi\n'
    printf '  Test #3: test_superv_uapi\n'
    if [ "${FAKE_CTEST_DROP_ERROR:-0}" != 1 ]; then
        printf '  Test #4: test_error_codes\n'
    fi
    exit 0
    ;;
*" --print-labels "*)
    printf 'Test Labels:\n'
    [ "${FAKE_CTEST_NO_LABEL:-0}" = 1 ] || printf '  unit\n'
    exit 0
    ;;
esac
if [ "${FAKE_CTEST_FAIL:-0}" = 1 ]; then
    exit 1
fi
exit 0
EOF

    chmod +x "${BIN}/make" "${BIN}/cmake" "${BIN}/ctest"
}

run()
{
    PATH="${BIN}:${PATH}" AIRY_TESTS_BUILD_ROOT="${BUILD}" \
        GITHUB_ACTIONS='' bash "${FX}/ci/gates/tests-linux.sh" "$@" 2>&1
}

check()
{
    local name="$1" want="$2" got="$3" out="$4" needle="$5"

    if [ "${got}" != "${want}" ]; then
        bad "${name}（rc=${got}，期望 ${want}）"
        printf '%s\n' "${out}" >&2
        return
    fi
    if [ -n "${needle}" ] && ! grep -qF <<<"${out}" -- "${needle}"; then
        bad "${name}（输出缺「${needle}」）"
        printf '%s\n' "${out}" >&2
        return
    fi
    ok "${name}"
}

# 正向：导出头 → 配置 → 构建 → ctest → 套件形态 → 拒绝路径全通
seed
out="$(run)"; rc=$?
check "合规树退 0" 0 "${rc}" "${out}" "tests-linux 门禁通过"
grep -qF <<<"${out}" "缺少导出头时配置被拒绝" &&
    ok "缺 AIRY_HDR_ROOT 被拒绝" || bad "拒绝路径未执行"

# 负向：UAPI 头导出失败
seed
out="$(FAKE_MAKE_FAIL=1 run)"; rc=$?
check "导出头失败判负" 1 "${rc}" "${out}" "UAPI 头导出失败"

# 负向：出树构建失败
seed
out="$(FAKE_CMAKE_BUILD_FAIL=1 run)"; rc=$?
check "构建失败判负" 1 "${rc}" "${out}" "tests-linux 构建失败"

# 负向：用例未通过
seed
out="$(FAKE_CTEST_FAIL=1 run)"; rc=$?
check "ctest 失败判负" 1 "${rc}" "${out}" "单元用例未通过"

# 负向：用例数少于 4
seed
out="$(FAKE_CTEST_TOTAL=3 run)"; rc=$?
check "用例数不足判负" 1 "${rc}" "${out}" "少于 4"

# 负向：缺契约用例
seed
out="$(FAKE_CTEST_DROP_ERROR=1 run)"; rc=$?
check "缺契约用例判负" 1 "${rc}" "${out}" "缺少用例 test_error_codes"

# 负向：缺 unit 标签
seed
out="$(FAKE_CTEST_NO_LABEL=1 run)"; rc=$?
check "缺 unit 标签判负" 1 "${rc}" "${out}" "未登记 unit 标签"

# 负向：前置工具缺失（隔离 PATH 中只保留假 cmake/ctest，不放 make）
seed
NOPATH="${tmp}/nopath"
rm -rf "${NOPATH}"
mkdir -p "${NOPATH}"
for c in bash rm mkdir sed grep tail dirname cat; do
    ln -s "$(command -v "${c}")" "${NOPATH}/${c}"
done
ln -s "${BIN}/cmake" "${NOPATH}/cmake"
ln -s "${BIN}/ctest" "${NOPATH}/ctest"
out="$(PATH="${NOPATH}" AIRY_TESTS_BUILD_ROOT="${BUILD}" \
    GITHUB_ACTIONS='' bash "${FX}/ci/gates/tests-linux.sh" 2>&1)"; rc=$?
check "缺 make 退 1" 1 "${rc}" "${out}" "缺少命令"

if [ "${fails}" -eq 0 ]; then
    printf '== %s passed ==\n' "$(basename "$0")"
fi
exit $((fails > 0 ? 1 : 0))
