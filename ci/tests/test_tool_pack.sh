#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/test_tool_pack.sh — ci/gates/tool-pack.sh 的回归夹具
#
# 钉住的判据：
#   负向：缺 --out / --version、未知参数退 5；缺 sdk/、缺烧录工具源文件、
#         SOURCE_DATE_EPOCH 非整数、pyz 自报版本与发行版号不一致、缺子命令，
#         均判 1 并给出对应语义关键字。
#   正向：在隔离 FX 树中放入最小 sdk/ 与假 tools/flash 源，门禁完成确定性
#         两次打包、版本对账与五个子命令探活后返回 0。
#
# 用法: bash ci/tests/test_tool_pack.sh
# 退出码: 0 全部通过；1 有断言失败。
# ===========================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
FX="${tmp}/fx"
GATE="${FX}/ci/gates/tool-pack.sh"
OUT="${tmp}/out"
fails=0

ok() { printf 'ok   %s\n' "$*"; }
bad() { printf 'FAIL %s\n' "$*"; fails=$((fails + 1)); }

seed()
{
    rm -rf "${FX}" "${OUT}"
    mkdir -p "${FX}/ci/gates" "${FX}/ci/lib" "${FX}/sdk/python" \
        "${FX}/tools/flash"
    cp "${ROOT}/ci/gates/tool-pack.sh" "${GATE}"
    cp "${ROOT}/ci/lib/log.sh" "${FX}/ci/lib/log.sh"
    printf '# fake sdk\n' >"${FX}/sdk/python/__init__.py"
    printf '# fake flash types\n' >"${FX}/tools/flash/flash_types.py"
    mkflash "1.2.3" "fetch plan write verify check"
}

mkflash()
{
    local ver="$1" cmds="$2"

    {
        printf 'import sys\n'
        printf 'VERSION = "%s"\n' "${ver}"
        printf 'CMDS = "%s".split()\n' "${cmds}"
        cat <<'PY'
def main():
    args = sys.argv[1:]
    if args == ["--version"]:
        print("airy-flash " + VERSION)
        return 0
    if len(args) == 2 and args[1] == "--help" and args[0] in CMDS:
        return 0
    print("unknown", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main())
PY
    } >"${FX}/tools/flash/airy_flash.py"
}

run() { bash "${GATE}" "$@" 2>&1; }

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

seed

out="$(run)"; rc=$?
check "缺 --out 退 5" 5 "${rc}" "${out}" "缺少 --out"

out="$(run --out "${OUT}")"; rc=$?
check "缺 --version 退 5" 5 "${rc}" "${out}" "缺少 --version"

out="$(run --out "${OUT}" --version 1.2.3 --bogus)"; rc=$?
check "未知参数退 5" 5 "${rc}" "${out}" "未知参数"

out="$(run --help)"; rc=$?
check "帮助退 0" 0 "${rc}" "${out}" "用法:"

# 负向：缺 sdk/ 目录
seed
rm -rf "${FX}/sdk"
out="$(run --out "${OUT}" --version 1.2.3)"; rc=$?
check "缺 sdk 目录判负" 1 "${rc}" "${out}" "缺少 sdk/"

# 负向：缺烧录工具源文件
seed
rm -f "${FX}/tools/flash/airy_flash.py"
out="$(run --out "${OUT}" --version 1.2.3)"; rc=$?
check "缺源文件判负" 1 "${rc}" "${out}" "缺少源文件"

# 负向：SOURCE_DATE_EPOCH 非整数
seed
out="$(SOURCE_DATE_EPOCH=abc run --out "${OUT}" --version 1.2.3)"; rc=$?
check "时间戳非法判负" 1 "${rc}" "${out}" "SOURCE_DATE_EPOCH 须为非负整数"

# 负向：自报版本与发行版号不一致
seed
mkflash "0.0.1" "fetch plan write verify check"
out="$(run --out "${OUT}" --version 1.2.3)"; rc=$?
check "版本不一致判负" 1 "${rc}" "${out}" "自报"

# 负向：缺少子命令
seed
mkflash "1.2.3" "fetch plan verify check"
out="$(run --out "${OUT}" --version 1.2.3)"; rc=$?
check "缺子命令判负" 1 "${rc}" "${out}" "缺少 write 子命令"

# 正向：确定性打包 + 版本对账 + 子命令探活全部通过
seed
out="$(run --out "${OUT}" --version 1.2.3)"; rc=$?
check "正向打包退 0" 0 "${rc}" "${out}" "子命令齐全"
if [ -f "${OUT}/agent-linux-sdk-1.2.3.tar.gz" ] &&
    [ -f "${OUT}/airy-flash-1.2.3.pyz" ]; then
    ok "两份产物已落盘"
else
    bad "产物未落盘"
fi

if [ "${fails}" -ne 0 ]; then
    printf 'test_tool_pack: %d 项失败\n' "${fails}"
    exit 1
fi
printf 'test_tool_pack: 全部通过\n'
