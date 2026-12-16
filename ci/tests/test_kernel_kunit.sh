#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/test_kernel_kunit.sh — kernel-kunit 门禁回归夹具
#
# 门禁判据：源码树必须位于所有 in-tree 构建之前（无 .config/vmlinux）、
# kunit.py 运行退出码为 0、真实 kunit_tap_diff.py 比对基线不得漂移。
# 夹具在临时树里放假 kunit.py 与基线，由环境变量控制其输出 KTAP，覆盖
# 运行失败、套件缺失、新增 not ok 与合规路径，不编译任何内核代码。
#
# 用法: bash ci/tests/test_kernel_kunit.sh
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

mkdir -p "${FX}/ci/gates" "${FX}/ci/lib" "${FX}/tools/tap" \
    "${FX}/kernel/security/airy" "${FX}/kernel/tools/testing/kunit"
cp "${ROOT}/ci/gates/kernel-kunit.sh" "${FX}/ci/gates/"
cp "${ROOT}/ci/lib/log.sh" "${FX}/ci/lib/"
cp "${ROOT}/tools/tap/kunit_tap_diff.py" "${FX}/tools/tap/"

cat >"${FX}/tools/tap/kunit-tap-baseline.tap" <<'EOF'
# Subtest: airy_lockdown
    ok 1 - basic
ok 1 - airy_lockdown
EOF

cat >"${FX}/kernel/tools/testing/kunit/kunit.py" <<'EOF'
#!/usr/bin/env bash
case "${KUNIT_STUB:-ok}" in
fail)
    echo 'kunit.py: build failed' >&2
    exit 2
    ;;
drift)
    printf '# Subtest: other_suite\n    ok 1 - x\nok 1 - other_suite\n'
    ;;
notok)
    printf '# Subtest: airy_lockdown\n    not ok 1 - basic\nnot ok 1 - airy_lockdown\n'
    ;;
*)
    printf '# Subtest: airy_lockdown\n    ok 1 - basic\nok 1 - airy_lockdown\n'
    ;;
esac
exit 0
EOF
chmod +x "${FX}/kernel/tools/testing/kunit/kunit.py"

run()
{
    GITHUB_ACTIONS='' bash "${FX}/ci/gates/kernel-kunit.sh" "$@" 2>&1
}

TAP="${tmp}/kunit.tap"
out="$(run -h)"; rc=$?
check "帮助退 0" 0 "${rc}" "${out}" "用法:"

out="$(run --bogus)"; rc=$?
check "未知参数退 5" 5 "${rc}" "${out}" "未知参数"

out="$(run --src "${tmp}/nope" --tap "${TAP}")"; rc=$?
check "内核树缺席判负" 1 "${rc}" "${out}" "内核源码目录不存在"

mkdir -p "${tmp}/nocfg"
out="$(run --src "${tmp}/nocfg" --tap "${TAP}")"; rc=$?
check "缺 security/airy 判负" 1 "${rc}" "${out}" "缺少 KUnit 配置目录"

cp -a "${FX}/kernel" "${tmp}/dirty"
: >"${tmp}/dirty/.config"
out="$(run --src "${tmp}/dirty" --tap "${TAP}")"; rc=$?
check "in-tree .config 判负" 1 "${rc}" "${out}" \
    "源码树已有 in-tree 构建产物"

out="$(KUNIT_STUB=fail run --src "${FX}/kernel" --tap "${TAP}")"; rc=$?
check "KUnit 运行失败判负" 1 "${rc}" "${out}" "KUnit 运行失败"

out="$(KUNIT_STUB=drift run --src "${FX}/kernel" --tap "${TAP}")"; rc=$?
check "套件缺失判负" 1 "${rc}" "${out}" "KUnit 结果与基线漂移"

out="$(KUNIT_STUB=notok run --src "${FX}/kernel" --tap "${TAP}")"; rc=$?
check "新增 not ok 判负" 1 "${rc}" "${out}" "KUnit 结果与基线漂移"

out="$(run --src "${FX}/kernel" --tap "${TAP}")"; rc=$?
check "合规树通过" 0 "${rc}" "${out}" "KUnit 通过并与基线一致"
if [ -s "${TAP}" ]; then
    ok "TAP 输出已落盘"
else
    bad "TAP 输出为空"
fi

if [ "${fails}" -ne 0 ]; then
    printf 'test_kernel_kunit: %d 项失败\n' "${fails}" >&2
    exit 1
fi
printf 'test_kernel_kunit: 全部通过\n'
