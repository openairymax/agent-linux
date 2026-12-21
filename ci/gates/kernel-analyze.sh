#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/gates/kernel-analyze.sh — Airymax 自有代码的静态检查
#
# 用法:
#   ci/gates/kernel-analyze.sh --kind checkpatch|sparse|coccinelle
#                              [--src DIR] [--log FILE]
#
# 三种检查的共同前提是「只扫 Airymax 自有代码」，不是整棵树：整树
# checkpatch/sparse/coccicheck 在单 job 时限内跑不完，而且上游代码的
# 存量告警与本仓库无关，混进来只会淹掉真正的问题。
#
# 各自的红线口径:
#   checkpatch  --strict 下只要有 ERROR/WARNING/CHECK 就返回 1，所以门禁
#               不能看退出码，必须解析 total 行的 errors 计数；只卡
#               ERROR，WARNING/CHECK 仅报告（L-11 归一化）。
#   sparse      仅对 refbuild 产出的 .o 触发 C=2，命中 Airymax 路径
#               的 warning/error 即失败。没有目标文件、make 未跑完、或
#               CHECK 行数少于目标数都直接失败——三种形态都会让「零告警」
#               只是「零检查」，是本门最危险的假绿。
#               告警本身走 ci/baseline/sparse-allow.tsv 三态判定：未登记
#               判负，登记了却没再复现也判负（陈旧）。前者禁止把新问题
#               混进来，后者禁止把登记表当垃圾桶——上下文敏感的告警（如
#               sparse 无法跨函数跟踪的动态锁集）可以带理由登记，但静态
#               可判的一律修掉，不留存量。
#               不再带 W=2：它把全局 -Werror 打开，上游头文件在本版内核里
#               必然触发一条 type-limits，prepare 在 asm-offsets 处中止，
#               sparse 一个 Airymax 文件都附着不上；编译器告警由参考构建
#               与 checkpatch 两段分别承担。
#   coccinelle  10 个脚本 × 每个存在的 Airymax 目录；coccicheck 把 SPFLAGS
#               追加在最后，用 --dir 把默认的整树扫描收窄到单个目录。日志里
#               的 spatch 命令行条数少于「脚本数 × 目录数」即判负：中途失败
#               被忽略时，剩下一段没跑的部分不能读成干净。
#
# 退出码: 0 通过；1 发现问题；5 参数不满足。
# ===========================================================================
set -uo pipefail

readonly EINVAL=5
# shellcheck source=../lib/log.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../lib" && pwd -P)/log.sh"

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
SRC="${REPO_ROOT}/kernel"
KIND=""
LOG=""
# sparse 告警登记表。夹具用 AIRY_SPARSE_ALLOW 换掉，树里只有真表。
readonly SPARSE_ALLOW="${AIRY_SPARSE_ALLOW:-${REPO_ROOT}/ci/baseline/sparse-allow.tsv}"

# 参与检查的 Airymax 目录，三个 kind 共用同一份清单。
readonly AIRY_DIRS=(
    security/airy
    kernel/superv
    kernel/syscalls
    kernel/corekern
    kernel/log
    kernel/ipc
)

# coccinelle 规则清单：misc／free／locks／null 四类里与内核并发、内存、
# 返回值语义相关的那十条。脚本数参与轮数断言，增删都要同步改。
readonly COCCI_SCRIPTS=(
    scripts/coccinelle/misc/doubleinit.cocci
    scripts/coccinelle/misc/ifcol.cocci
    scripts/coccinelle/misc/minmax.cocci
    scripts/coccinelle/misc/returnvar.cocci
    scripts/coccinelle/misc/semicolon.cocci
    scripts/coccinelle/misc/uninitialized_var.cocci
    scripts/coccinelle/free/ifnullfree.cocci
    scripts/coccinelle/locks/double_lock.cocci
    scripts/coccinelle/null/deref_null.cocci
    scripts/coccinelle/null/kmerr.cocci
)

usage()
{
    cat <<'EOF'
用法: ci/gates/kernel-analyze.sh --kind checkpatch|sparse|coccinelle
                                 [--src DIR] [--log FILE]
EOF
}

while [ "$#" -gt 0 ]; do
    case "$1" in
    -h | --help) usage; exit 0 ;;
    --kind) KIND="${2:-}"; shift 2 ;;
    --src) SRC="${2:-}"; shift 2 ;;
    --log) LOG="${2:-}"; shift 2 ;;
    *)
        note "未知参数: $1"
        usage >&2
        exit "${EINVAL}"
        ;;
    esac
done

case "${KIND}" in checkpatch | sparse | coccinelle) ;;
*)
    note "--kind 只接受 checkpatch|sparse|coccinelle"
    usage >&2
    exit "${EINVAL}"
    ;;
esac

[ -d "${SRC}" ] || die "内核源码目录不存在: ${SRC}（子模块可能未初始化）"

cd "${SRC}" || die "无法进入 ${SRC}"

# checkpatch 的检查对象：ALK 新文件目录连同两处 UAPI/内核头目录，
# 缺目录直接跳过（子模块未初始化时由调用点统一判负）。
cp_files()
{
    local d
    for d in "${AIRY_DIRS[@]}" include/uapi/linux/airymax include/airymax; do
        [ -d "${d}" ] || continue
        find "${d}" -type f \( -name '*.c' -o -name '*.h' \)
    done | LC_ALL=C sort
}

# 从 "total: N errors, M warnings, K checks" 行取一项计数；行缺失或
# 格式变化时给空串，由调用点按 0 处理，避免把空串带进算术展开。
cp_count()
{
    local kind="${1}" out="${2}" line
    line="$(printf '%s\n' "${out}" | grep -m1 '^total:' || true)"
    case "${kind}" in
    errors)
        printf '%s\n' "${line}" |
            sed -n 's/^total: \([0-9]\{1,\}\) errors.*/\1/p'
        ;;
    warnings)
        printf '%s\n' "${line}" |
            sed -n 's/.*, \([0-9]\{1,\}\) warnings.*/\1/p'
        ;;
    checks)
        printf '%s\n' "${line}" |
            sed -n 's/.*, \([0-9]\{1,\}\) checks.*/\1/p'
        ;;
    esac
}

cp_err()
{
    local f="$1" out="$2" errs="$3"

    if [ "${errs:-0}" -gt 0 ]; then
        err "checkpatch: ${f} 有 ${errs} 个 ERROR"
        printf '%s\n' "${out}" | grep '^ERROR:' >&2 || true
    fi
}

run_checkpatch()
{
    local log="${LOG:-checkpatch.log}"
    local -a files
    local f out errs warns chks
    local err_total=0 warn_total=0 chk_total=0

    mapfile -t files < <(cp_files)
    [ "${#files[@]}" -gt 0 ] || die "checkpatch 没有可检查的源文件"

    say "checkpatch 目标: ${#files[@]} 个文件"
    : >"${log}"
    for f in "${files[@]}"; do
        out="$(LC_ALL=C scripts/checkpatch.pl --strict --no-tree -f "${f}" 2>&1 || true)"
        errs="$(cp_count errors "${out}")"
        warns="$(cp_count warnings "${out}")"
        chks="$(cp_count checks "${out}")"
        err_total=$((err_total + ${errs:-0}))
        warn_total=$((warn_total + ${warns:-0}))
        chk_total=$((chk_total + ${chks:-0}))
        printf '%s\n' "${out}" >>"${log}"
        cp_err "${f}" "${out}" "${errs}"
    done
    say "checkpatch 合计: ${err_total} errors, ${warn_total} warnings, ${chk_total} checks"
    [ "${err_total}" -eq 0 ] || die "checkpatch 门禁失败（${err_total} errors）"
    say "checkpatch 通过（仅卡 ERROR，WARNING/CHECK 只报告）"
}

# 日志里命中 Airymax 路径的告警，归一成「路径<TAB>正文」并去重。行号不进
# 键：同一处代码上下移动几行，登记不该跟着失效。
sparse_hits()
{
    sed -nE 's#^((security/airy|kernel/(superv|syscalls|corekern|log|ipc))/[^:]+):[0-9]+:[0-9]+: ((warning|error): .*)$#\1\t\4#p' \
        "${1}" | LC_ALL=C sort -u
}

# 登记表参与比对的键，即前两列；注释行与空行跳过。
sparse_keys()
{
    [ -r "${SPARSE_ALLOW}" ] || die "缺少 sparse 登记表: ${SPARSE_ALLOW}"
    awk -F'\t' '/^#/ { next } NF >= 2 { print $1 "\t" $2 }' "${SPARSE_ALLOW}" |
        LC_ALL=C sort -u
}

# 三态判定：未登记的告警判负；登记了却没再复现的判「陈旧」负。
sparse_checked()
{
    local log="${1}" objs="${2}" dir new stale hit

    dir="$(mktemp -d)"
    sparse_hits "${log}" >"${dir}/hit"
    sparse_keys >"${dir}/allow"
    comm -23 "${dir}/hit" "${dir}/allow" >"${dir}/new"
    comm -13 "${dir}/hit" "${dir}/allow" >"${dir}/stale"
    hit="$(wc -l <"${dir}/allow")"
    new="$(wc -l <"${dir}/new")"
    stale="$(wc -l <"${dir}/stale")"
    if [ "${new}" -gt 0 ]; then
        sed 's/\t/ | /' "${dir}/new" >&2
        rm -rf "${dir}"
        die "sparse 有 ${new} 条未登记的告警（先评估根因，再登记或修掉）"
    fi
    if [ "${stale}" -gt 0 ]; then
        sed 's/\t/ | /' "${dir}/stale" >&2
        rm -rf "${dir}"
        die "sparse 登记表有 ${stale} 条未复现的陈旧条目，请删除"
    fi
    rm -rf "${dir}"
    say "sparse 通过（${objs} 个 Airymax 目标，${hit} 条告警均已登记评估）"
}

# sparse_objs — 收集 Airymax 目录下已有目标文件的源与被检目标，写入调用
# 方的 srcs 与 objs 数组。
sparse_objs()
{
    local d c

    for d in "${AIRY_DIRS[@]}"; do
        [ -d "${d}" ] || continue
        while IFS= read -r c; do
            [ -f "${c%.c}.o" ] || continue
            srcs+=("${c}")
            objs+=("${c%.c}.o")
        done < <(find "${d}" -name '*.c')
    done
}

run_sparse()
{
    local log="${LOG:-sparse.log}"
    local objs=() srcs=()
    local seen

    sparse_objs
    # 没有目标文件说明参考构建没跑或产物被清掉了。此时 sparse 一个文件都
    # 不碰，是最危险的假绿，必须显式失败。
    [ "${#objs[@]}" -gt 0 ] || die "找不到已编译的 Airymax 目标文件，先跑 kernel-refbuild.sh"

    # kbuild 把 sparse 挂在编译规则里：目标已是最新时整条规则都不执行，
    # 日志里只剩 prerequisite 的构建噪声，后面的告警匹配自然一条不中。
    # 改时间戳而不改内容，让这几份 .o 重编一次，sparse 随编译各跑一遍。
    touch -c -- "${srcs[@]}"

    say "sparse 目标: ${#objs[@]} 个目标文件"
    if ! make ARCH=x86_64 C=2 -j"$(nproc)" "${objs[@]}" 2>&1 | tee "${log}"; then
        die "sparse 未跑完（见 ${log}）"
    fi
    seen="$(grep -cE '^[[:space:]]*CHECK[[:space:]]' "${log}")"
    [ "${seen}" -ge "${#objs[@]}" ] ||
        die "sparse 只检查了 ${seen} 个源文件（应 ${#objs[@]} 个），判据未覆盖全部目标"

    sparse_checked "${log}" "${#objs[@]}"
}

# 存在的 Airymax 目录；一个都没有时由调用点判负。
cocci_dirs()
{
    local d

    for d in "${AIRY_DIRS[@]}"; do
        [ -d "${d}" ] && printf '%s\n' "${d}"
    done
}

# coccicheck 把 SPFLAGS 追加在最后，spatch 冲突时取最后一个选项，由此把
# 默认的 --dir $srctree 收窄到单个 Airymax 目录。
cocci_run()
{
    local s="${1}" d="${2}" log="${3}"

    [ -f "${s}" ] || die "缺少 coccinelle 脚本: ${s}"
    make -s ARCH=x86_64 coccicheck MODE=report J=1 \
        COCCI="${s}" SPFLAGS="--dir ${d}" >>"${log}" 2>&1
}

cocci_seen()
{
    local log="$1" want="$2" seen

    grep -q '^coccicheck failed' "${log}" &&
        die "coccicheck 未跑完即中止（见 ${log}）"
    # 脚本与目录两重循环一共该起多少轮 spatch，日志里就该有多少条命令行。
    # 少了说明中途失败被忽略：只看「有没有 Airymax 发现」会把没跑完的那
    # 部分当成干净。
    seen="$(grep -c 'spatch -D report' "${log}")"
    [ "${seen}" -ge "${want}" ] ||
        die "coccicheck 只跑了 ${seen} 轮（应 ${want} 轮），判据未覆盖全部脚本"
}

run_coccinelle()
{
    local log="${LOG:-cocci.log}"
    local s d want
    local -a dirs=()

    mapfile -t dirs < <(cocci_dirs)
    [ "${#dirs[@]}" -gt 0 ] || die "Airymax 目录一个都不存在，coccinelle 无从附着"
    : >"${log}"
    for s in "${COCCI_SCRIPTS[@]}"; do
        for d in "${dirs[@]}"; do
            cocci_run "${s}" "${d}" "${log}"
        done
    done
    want=$(( ${#COCCI_SCRIPTS[@]} * ${#dirs[@]} ))
    cocci_seen "${log}" "${want}"
    local pat='^(security/airy|kernel/(superv|syscalls|corekern|log|ipc))/[^:]+:[0-9]+:[0-9]+'
    if grep -E "${pat}" "${log}"; then
        die "Coccinelle 在 Airymax 代码上有发现"
    fi
    say "Coccinelle 通过（${#COCCI_SCRIPTS[@]} 脚本 × Airymax 目录）"
}

case "${KIND}" in
checkpatch) run_checkpatch ;;
sparse) run_sparse ;;
coccinelle) run_coccinelle ;;
esac
