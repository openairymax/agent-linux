#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/test_kernel_analyze.sh — kernel-analyze 的 sparse 段回归
#
# 这段判据曾经只看「日志里有没有 Airymax 形状的告警」：make 在上游头文件
# 处中止、或目标已是最新而根本没编，日志里都不会有这类行，于是「零告警」
# 被读成「通过」，实际一个文件都没检查。坏输入造在真实树上要编整棵内核，
# 故这里用两件替身把它钉死：假内核树给出确定的目标集合，假 make 回放
# sparse 在真实构建里的可观测产出。
#
# 用法: bash ci/tests/test_kernel_analyze.sh
# 退出码: 0 全部通过；1 有断言失败。
# ===========================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
GATE="${ROOT}/ci/gates/kernel-analyze.sh"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
fails=0

mkdir -p "${tmp}/bin"
cat >"${tmp}/bin/make" <<'EOF'
#!/usr/bin/env bash
mode="${STUB:-ok}"
for arg in "$@"; do
    if [ "${arg}" = coccicheck ]; then
        [ "${mode}" = cocci-none ] || printf 'spatch -D report --very-quiet\n'
        exit 0
    fi
done
if [ "${mode}" = fail ]; then
    printf 'make[2]: *** [scripts/Makefile.build:116] Error 1\n' >&2
    exit 2
fi
n=0
for arg in "$@"; do
    case "${arg}" in
    *.o)
        printf '  CHECK   %s\n' "${arg%.o}.c"
        n=$((n + 1))
        [ "${mode}" = short ] && break
        ;;
    esac
done
[ "${mode}" = warn ] &&
    printf "security/airy/demo.c:12:5: warning: symbol 'x' was not declared.\n"
exit 0
EOF
chmod +x "${tmp}/bin/make"

# 门禁按 AIRY_DIRS 找 .c 配 .o；两组足够区分「检查了两个」与「没检查」。
tree()
{
    local root="${tmp}/$1" objs="${2:-obj}"

    mkdir -p "${root}/security/airy" "${root}/kernel/ipc"
    : >"${root}/security/airy/demo.c"
    : >"${root}/kernel/ipc/demo.c"
    if [ "${objs}" = obj ]; then
        : >"${root}/security/airy/demo.o"
        : >"${root}/kernel/ipc/demo.o"
    fi
}

run()
{
    local kind="${2:-sparse}"

    STUB="$1" PATH="${tmp}/bin:${PATH}" \
        bash "${GATE}" --kind "${kind}" --src "${SRC}" --log "${tmp}/$1.log" \
        >"${tmp}/$1.out" 2>&1
    code=$?
}

assert()
{
    local label="$1" want="$2" needle="$3"

    if [ "${code}" -eq "${want}" ] && grep -qF "${needle}" "${tmp}/$4.out"; then
        printf 'ok   %s\n' "${label}"
        return 0
    fi
    printf 'FAIL %s（rc=%s，期望 %s，判据「%s」）\n' "${label}" "${code}" "${want}" "${needle}"
    cat "${tmp}/$4.out" >&2
    fails=$((fails + 1))
}

tree full
SRC="${tmp}/full"
run ok
assert "两目标各检查一次即通过" 0 "sparse 通过（2 个 Airymax 目标各检查一次）" ok

run warn
assert "Airymax 告警判负" 1 "sparse 在 Airymax 代码上报告了问题" warn

run fail
assert "make 未跑完判负" 1 "sparse 未跑完" fail

run short
assert "检查数少于目标数判负" 1 "只检查了 1 个源文件（应 2 个）" short

tree noobj bare
SRC="${tmp}/noobj"
run noobj
assert "没有目标文件判负" 1 "找不到已编译的 Airymax 目标文件" noobj

# coccinelle 段先要求十个脚本都在树里，内容无关：判据数的是 spatch 起了
# 多少轮。假 make 每被调一次回放一行命令行，正好对应一次真实调用。
cocci()
{
    local d="${SRC}/scripts/coccinelle"

    mkdir -p "${d}/misc" "${d}/free" "${d}/locks" "${d}/null"
    : >"${d}/misc/doubleinit.cocci"
    : >"${d}/misc/ifcol.cocci"
    : >"${d}/misc/minmax.cocci"
    : >"${d}/misc/returnvar.cocci"
    : >"${d}/misc/semicolon.cocci"
    : >"${d}/misc/uninitialized_var.cocci"
    : >"${d}/free/ifnullfree.cocci"
    : >"${d}/locks/double_lock.cocci"
    : >"${d}/null/deref_null.cocci"
    : >"${d}/null/kmerr.cocci"
}

SRC="${tmp}/full"
cocci
run cocci-ok coccinelle
assert "脚本与目录逐一跑完即通过" 0 "Coccinelle 通过" cocci-ok

run cocci-none coccinelle
assert "spatch 轮数不足判负" 1 "只跑了 0 轮（应 20 轮）" cocci-none

if [ "${fails}" -ne 0 ]; then
    printf 'test_kernel_analyze: %d 项失败\n' "${fails}"
    exit 1
fi
printf 'test_kernel_analyze: 全部通过\n'
