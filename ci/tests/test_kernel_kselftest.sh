#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/test_kernel_kselftest.sh — kernel-kselftest 门禁回归夹具
#
# 门禁判据：参数与 bzImage 前置、fake make 产出的 run_kselftest.sh 与
# kselftest-list.txt 契约、目标均有用例、剔除项必须在清单内、目录预算落盘、
# vng 运行退出码、真实 parse_tap.py 对 TAP 的 not ok 判定。夹具把门禁与库
# 复制进临时树，假 make/vng 只在临时 install 目录写文件，不碰仓库源码。
#
# 用法: bash ci/tests/test_kernel_kselftest.sh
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

# fakes — 假 make 与假 vng，只写临时 install 目录并输出可控 TAP
fakes()
{
    mkdir -p "${FX}/ci/gates" "${FX}/ci/lib" "${FX}/tools/tap" \
        "${FX}/kernel/arch/x86/boot" "${FX}/bin"
    cp "${ROOT}/ci/gates/kernel-kselftest.sh" "${FX}/ci/gates/"
    cp "${ROOT}/ci/lib/log.sh" "${FX}/ci/lib/"
    cp "${ROOT}/tools/tap/parse_tap.py" "${FX}/tools/tap/"
    : >"${FX}/kernel/arch/x86/boot/bzImage"

    cat >"${FX}/bin/make" <<'EOF'
#!/usr/bin/env bash
mode="${KSFT_MAKE_MODE:-ok}"
[ "${mode}" = fail ] && { echo 'make: kselftest build failed' >&2; exit 2; }
inst=""
targets=""
while [ "$#" -gt 0 ]; do
    case "$1" in
    KSFT_INSTALL_PATH=*) inst="${1#*=}" ;;
    TARGETS=*) targets="${1#*=}" ;;
    esac
    shift
done
[ -n "${inst}" ] || exit 1
mkdir -p "${inst}"
printf '#!/bin/sh\nexec true\n' >"${inst}/run_kselftest.sh"
chmod +x "${inst}/run_kselftest.sh"
: >"${inst}/kselftest-list.txt"
for t in ${targets}; do
    [ "${mode}" = missing-target ] && [ "${t}" = pidfd ] && continue
    mkdir -p "${inst}/${t}"
    printf '%s:main_%s\n' "${t}" "${t}" >>"${inst}/kselftest-list.txt"
done
if [ "${mode}" != missing-target ]; then
    mkdir -p "${inst}/pidfd"
    printf 'pidfd:pidfd_test\n' >>"${inst}/kselftest-list.txt"
fi
if [ "${mode}" != noskip ]; then
    printf 'seccomp:seccomp_benchmark\nrseq:run_param_test.sh\n' \
        >>"${inst}/kselftest-list.txt"
fi
exit 0
EOF
    cat >"${FX}/bin/vng" <<'EOF'
#!/usr/bin/env bash
if [ "${KSFT_VNG_MODE:-ok}" = notok ]; then
    printf 'TAP version 13\n1..2\nok 1 main_seccomp\nnot ok 2 pidfd_test\n'
else
    printf 'TAP version 13\n1..2\nok 1 main_seccomp\nok 2 pidfd_test\n'
fi
exit 0
EOF
    chmod +x "${FX}/bin/make" "${FX}/bin/vng"
}

run()
{
    PATH="${FX}/bin:${PATH}" GITHUB_ACTIONS='' \
        bash "${FX}/ci/gates/kernel-kselftest.sh" "$@" 2>&1
}

fakes
INST="${tmp}/inst"
TAP="${tmp}/kselftest.tap"

out="$(run -h)"; rc=$?
check "帮助退 0" 0 "${rc}" "${out}" "用法:"

out="$(run --bogus)"; rc=$?
check "未知参数退 5" 5 "${rc}" "${out}" "未知参数"

out="$(run --src "${tmp}/nope" --no-kvm)"; rc=$?
check "内核树缺席退 1" 1 "${rc}" "${out}" "内核源码目录不存在"

out="$(run --src "${FX}/kernel" --targets "" --no-kvm)"; rc=$?
check "空 targets 退 5" 5 "${rc}" "${out}" "--targets 不能为空"

out="$(run --src "${FX}/kernel" --wall abc --no-kvm)"; rc=$?
check "非正整数 wall 退 5" 5 "${rc}" "${out}" "--wall 需为正整数"

mkdir -p "${tmp}/nobz"
out="$(run --src "${tmp}/nobz" --no-kvm)"; rc=$?
check "缺 bzImage 判负" 1 "${rc}" "${out}" "缺少 bzImage"

out="$(KSFT_MAKE_MODE=fail run --src "${FX}/kernel" \
    --install "${INST}" --tap "${TAP}" --no-kvm)"; rc=$?
check "安装失败判负" 1 "${rc}" "${out}" "kselftest 构建/安装失败"

out="$(KSFT_MAKE_MODE=missing-target run --src "${FX}/kernel" \
    --install "${INST}" --tap "${TAP}" --no-kvm)"; rc=$?
check "目标未产出用例判负" 1 "${rc}" "${out}" "目标未产出用例"

out="$(KSFT_MAKE_MODE=noskip run --src "${FX}/kernel" \
    --install "${INST}" --tap "${TAP}" --no-kvm)"; rc=$?
check "剔除项不在清单内判负" 1 "${rc}" "${out}" \
    "要剔除的用例不在清单内"

out="$(KSFT_VNG_MODE=notok run --src "${FX}/kernel" \
    --install "${INST}" --tap "${TAP}" --no-kvm)"; rc=$?
check "TAP 出现 not ok 判负" 1 "${rc}" "${out}" \
    "kselftest TAP 解析发现 not ok"

out="$(run --src "${FX}/kernel" --install "${INST}" \
    --tap "${TAP}" --no-kvm)"; rc=$?
check "合规路径通过" 0 "${rc}" "${out}" "kselftest 通过（"
if [ -f "${INST}/pidfd/settings" ] &&
    grep -qx 'timeout=240' "${INST}/pidfd/settings"; then
    ok "目录预算已落盘"
else
    bad "目录预算未落盘"
fi
if grep -q 'seccomp:seccomp_benchmark' "${INST}/kselftest-list.txt"; then
    bad "剔除项仍在清单中"
else
    ok "剔除项已从清单移除"
fi

out="$(run --src "${FX}/kernel" --targets "seccomp" --skip "" \
    --install "${INST}" --tap "${TAP}" --no-kvm)"; rc=$?
check "自定义 targets 与空 skip 通过" 0 "${rc}" "${out}" \
    "kselftest 通过（seccomp；剔除 无）"

if [ "${fails}" -ne 0 ]; then
    printf 'test_kernel_kselftest: %d 项失败\n' "${fails}" >&2
    exit 1
fi
printf 'test_kernel_kselftest: 全部通过\n'
