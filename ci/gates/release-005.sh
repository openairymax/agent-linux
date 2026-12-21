#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/gates/release-005.sh — 0.0.5 发版自证
#
# 用法:
#   ci/gates/release-005.sh [--root DIR] [--tag TAG] [--rpm DIR]
#                            [--sbom FILE] [--evidence DIR] [--out DIR]
#   ci/gates/release-005.sh --static [...]
#   ci/gates/release-005.sh --ledger
#
# 发版自证回答的不是「功能写完了吗」，而是「这一版能不能挂发行 tag」。
# 它只消费已经存在的门禁与产物，不新增任何检查：0.0.4 的一处真实事故正是
# 发版脚本与 CI 判据分叉，同一版在两侧得到不同结论。因此本 gate 的全部
# 判据都来自 §9 的 QG 与 §15 的 AC，逐条对应、不复写。
#
# 判据六组：
#   版本一致性：distro/release/os-release 的 VERSION_ID 与 release.spec 的
#     airy_version 同源，且基线为 0.0.5；给 --tag 时 tag 去前缀、去 -rcN 后
#     必须同一基线。两侧各说各话时，产物名与包内版本会一直漂到装机才暴露。
#   供应链四件套：工具链钉版与 rust-toolchain.toml 一致、工作区唯一
#     Cargo.lock、vendor/ 与 .cargo/config.toml 齐备、给 --sbom 时组件数与
#     Cargo.lock 条目相等。
#   资产台账：非 Cargo 运行时资产的字节与摘要必须与 system/tui/assets.ledger
#     逐字相等（词典源 words.tsv 构建期生成 base.dict；帧缓冲字模图集
#     cjk-glyphs.bin 编进 boot-tui，提供 VT 不支持的中文双宽字形）。
#     模型资产按 F-07 移出本版发行范围，其摘要契约由资产包 manifest 在运行期
#     强制，此处不为不随包的资产伪造摘要。
#   打包清单：本脚本要断言的路径表先与 distro/specs 的安装规则对齐——两处
#     手抄的路径一旦漂移，静态口径会照常全绿，直到装机才暴露。给 --rpm 时再
#     用 rpm -qlpv 逐条断言 §14.16 的目标路径。入口二进制不在脚本里另抄一份
#     文件名表：清单从 system/units 的 ExecStart 推导，单元引用的 /usr/bin
#     路径缺一个就是开机降级（0.0.5 的 session-choice 以 203/EXEC 失败即此）。
#     入口必须是真实二进制（-rwx），不能是软链——软链会让 %{_bindir} 出现
#     「同一条目两种形态」，%check 的 test -L 断言随之误判。systemctl 由
#     systemd 提供，不在发行包内，推导时排除。
#   归属册：缺口账上不许再留「0.0.5」，即每条缺口都已落成已实现或移出。
#     判据本身只有一份实现（ci/ci.sh completeness --release），此处只取结论，
#     不另判一遍。归属册住在 docs-closed、只随开发机持有：发版口径下缺席即
#     判负——把缺席读成通过，等于让「开放项 > 0」的拦截只在有人把册子带进
#     来的机器上成立，而发版机恰恰最容易漏带；static 口径只核对仓库事实，
#     缺席写明「不构成发版结论」并放行。
#   门禁全集：默认（发版口径）按 §10「发版只跑既有门禁的全集并归档输出」
#     逐个执行 ci/ci.sh，日志落 --out；tui-field 用 --evidence 指向的实机
#     读数，夹具不计入。--static 只核对仓库事实，明确不构成发版结论。
#
# 退出码: 0 通过；1 任一判据不成立；5 参数不满足（发版口径缺 --tag/--rpm/
# --evidence 时即退 5，不把「少给了输入」降级成「通过」）。
# ===========================================================================
set -uo pipefail

# shellcheck source=../lib/log.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../lib" && pwd -P)/log.sh"

readonly BASE=0.0.5
readonly ASSETS=assets.ledger
readonly DICT_SRC=crates/boot-ime/data/words.tsv
readonly GLYPH_SRC=crates/boot-tui/data/cjk-glyphs.bin
readonly GATES=(no-stub dead-code lang-lock coupling-scan tui-frame
                ime-corpus input-matrix tui-e2e)
readonly UNITS=(/usr/lib/systemd/system/boot-tui.service
                /usr/lib/systemd/system/airy-session-choice.service
                /usr/lib/systemd/system/airy-session-switch@.service
                /usr/lib/systemd/system/airy-session-logout.path
                /usr/lib/systemd/system/lightdm.service.d/10-airymax-session-choice.conf
                /usr/lib/systemd/system/airymax-desktop-ready.service.d/20-airymax-session-mode.conf
                /usr/lib/systemd/system/plymouth-quit.service.d/10-airymax-plymouth-quit.conf)
readonly FILES=(/usr/lib/airymaxos/desktop/airy-session-cond.sh
                /usr/lib/airymaxos/desktop/airy-session-state
                /usr/lib/airymaxos/desktop/airy-session-cleanup.sh
                /usr/share/polkit-1/rules.d/50-airy-session-switch.rules
                /etc/airymaxos/system/tui/approvals.d
                /usr/bin/airy-token
                /usr/bin/airy-mem
                /usr/bin/airy-perf)

ROOT=""
TAG=""
RPMDIR=""
SBOM=""
FIELD=""
OUT="${TMPDIR:-/tmp}/airy-release-005"
STATIC=0
LEDGER=0
BAD=0

usage()
{
    cat <<'EOF'
用法: ci/gates/release-005.sh [--root DIR] [--tag TAG] [--rpm DIR]
                              [--sbom FILE] [--evidence DIR] [--out DIR]
      ci/gates/release-005.sh --static [...]
      ci/gates/release-005.sh --ledger
EOF
}

fail()
{
    err "$*"
    BAD=$(( BAD + 1 ))
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --root) need_dir "$1" "${2:-}"; ROOT="$2"; shift 2 ;;
        --tag) TAG="${2:-}"; [ -n "${TAG}" ] || { err "--tag 需要取值"; exit 5; }; shift 2 ;;
        --rpm) need_dir "$1" "${2:-}"; RPMDIR="$2"; shift 2 ;;
        --sbom) [ -f "${2:-}" ] || { err "--sbom 文件不存在: ${2:-}"; exit 5; }
                SBOM="$2"; shift 2 ;;
        --evidence) need_dir "$1" "${2:-}"; FIELD="$2"; shift 2 ;;
        --out) OUT="${2:-}"; [ -n "${OUT}" ] || { err "--out 需要取值"; exit 5; }; shift 2 ;;
        --static) STATIC=1; shift ;;
        --ledger) LEDGER=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) err "未知参数: $1"; exit 5 ;;
    esac
done

[ -n "${ROOT}" ] || ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
TUIDIR="${ROOT}/system/tui"
mkdir -p "${OUT}" || { err "无法建立输出目录: ${OUT}"; exit 5; }

if [ "${STATIC}" -eq 0 ] && [ "${LEDGER}" -eq 0 ]; then
    for pair in "tag:${TAG}" "rpm:${RPMDIR}" "evidence:${FIELD}"; do
        [ -n "${pair#*:}" ] || { err "发版口径缺 --${pair%%:*}"
                                 exit 5; }
    done
fi

# ver_tree —— 树内版本声明的单一来源；缺声明时返回空，由调用方判负。
ver_tree()
{
    sed -n 's/^VERSION_ID="\([^"]*\)".*/\1/p' \
        "${ROOT}/distro/release/os-release"
}

# ver_spec —— release.spec 的版本宏；spec 缺失同样返回空。
ver_spec()
{
    sed -n 's/^%global[[:space:]]\{1,\}airy_version[[:space:]]\{1,\}//p' \
        "${ROOT}/distro/specs/airymaxos-release.spec"
}

ver_check()
{
    local tree spec

    group "版本一致性"
    tree="$(ver_tree)"
    spec="$(ver_spec)"
    if [ "${tree}" != "${BASE}" ]; then
        fail "os-release VERSION_ID=${tree:-缺失}，0.0.5 发版要求 ${BASE}"
    fi
    if [ "${spec}" != "${tree}" ]; then
        fail "release.spec airy_version=${spec:-缺失} 与 VERSION_ID=${tree:-缺失} 不同源"
    fi
    if [ -n "${TAG}" ]; then
        local base="${TAG#v}"
        base="${base%%-*}"
        [ "${base}" = "${tree}" ] || fail "tag ${TAG} 的基线 ${base} 与树内版本 ${tree} 不同源"
    fi
    endgroup
}

# pin_of —— 工具链钉版只从 ci/lib/tui_gate.sh 读，避免第三份副本。
pin_of()
{
    sed -n 's/^readonly[[:space:]]\{1,\}PIN=//p' "${ROOT}/ci/lib/tui_gate.sh"
}

# ch_of —— rust-toolchain.toml 的 channel 取值。
ch_of()
{
    sed -n 's/^channel[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p' \
        "${TUIDIR}/rust-toolchain.toml" 2>/dev/null
}

lock_check()
{
    local n

    n="$(find "${TUIDIR}" -name Cargo.lock -not -path '*/vendor/*' \
         -not -path '*/target/*' | wc -l)"
    [ "${n}" -eq 1 ] || fail "工作区 Cargo.lock 数量为 ${n}，应为 1"
}

vend_check()
{
    [ -f "${TUIDIR}/.cargo/config.toml" ] || fail "缺少 system/tui/.cargo/config.toml"
    [ -d "${TUIDIR}/vendor" ] || fail "缺少 system/tui/vendor"
    [ -f "${TUIDIR}/vendor.ledger" ] || fail "缺少 system/tui/vendor.ledger"
}

tool_check()
{
    local pin ch

    pin="$(pin_of)"
    ch="$(ch_of)"
    [ -n "${pin}" ] || { fail "ci/lib/tui_gate.sh 未声明 PIN"; return 0; }
    [ "${ch}" = "${pin}" ] ||
        fail "rust-toolchain.toml channel=${ch:-缺失} 与钉版 ${pin} 不一致"
}

# sbom_check —— 组件数必须与 Cargo.lock 条目相等（AC-S3）。
sbom_check()
{
    local n lock_num

    [ -n "${SBOM}" ] || return 0
    lock_num="$(grep -c '^\[\[package\]\]' "${TUIDIR}/Cargo.lock")"
    n="$(python3 - "${SBOM}" <<'PY'
import json
import sys

with open(sys.argv[1], encoding="utf-8") as fh:
    doc = json.load(fh)
items = doc.get("components") or doc.get("packages") or []
print(len(items))
PY
)" || { fail "SBOM 无法解析: ${SBOM}"; return 0; }
    [ "${n}" = "${lock_num}" ] ||
        fail "SBOM 组件数 ${n} 与 Cargo.lock 条目 ${lock_num} 不等"
}

supply_check()
{
    group "供应链四件套"
    tool_check
    lock_check
    vend_check
    sbom_check
    endgroup
}

# asset_emit —— 台账钉住「在场非 Cargo 资产」的字节与摘要，source 列相对
# system/tui。模型资产不在此列：它不随本版发行（F-07），摘要由资产包 manifest
# 在运行期校验，这里不写一个无法验证的占位值。
asset_emit()
{
    local f="${TUIDIR}/${DICT_SRC}"
    local g="${TUIDIR}/${GLYPH_SRC}"

    printf '# system/tui/%s 由 ci/gates/release-005.sh --ledger 生成，不手改。\n' \
        "${ASSETS}"
    printf '# name\tversion\tsource\tbytes\tsha256\n'
    printf 'ime-dict-source\t1\t%s\t%s\t%s\n' "${DICT_SRC}" \
        "$(stat -c %s "${f}")" "$(sha256sum "${f}" | cut -d' ' -f1)"
    printf 'cjk-glyph-atlas\t1\t%s\t%s\t%s\n' "${GLYPH_SRC}" \
        "$(stat -c %s "${g}")" "$(sha256sum "${g}" | cut -d' ' -f1)"
}

# asset_check —— 台账与实物逐字相等；词典源到 base.dict 的生成关系另断一次，
# 台账里写「来自 words.tsv」才有意义。缺文件与失配分开报，避免把「没生成
# 台账」误诊成「词典被改了」。
asset_need()
{
    local f="${TUIDIR}/${DICT_SRC}" g="${TUIDIR}/${GLYPH_SRC}"

    [ -f "${f}" ] || { fail "缺少 system/tui/${DICT_SRC}"; return 1; }
    [ -f "${g}" ] || { fail "缺少 system/tui/${GLYPH_SRC}"; return 1; }
    [ -f "${TUIDIR}/${ASSETS}" ] ||
        { fail "缺少 system/tui/${ASSETS}；执行 --ledger 生成"; return 1; }
}

asset_check()
{
    local tmp spec

    group "资产台账"
    if asset_need; then
        tmp="$(mktemp)"
        asset_emit >"${tmp}"
        diff -q "${TUIDIR}/${ASSETS}" "${tmp}" >/dev/null ||
            fail "资产台账与 ${DICT_SRC} / ${GLYPH_SRC} 实际内容不一致"
        rm -f "${tmp}"
    fi
    spec="${ROOT}/distro/specs/airymaxos-system.spec"
    grep -q "dict-build ${DICT_SRC} target/base.dict" "${spec}" 2>/dev/null ||
        fail "打包规则未从 ${DICT_SRC} 生成 base.dict"
    endgroup
}

# unit_bins —— 入口二进制清单从单元推导，不另抄文件名表。单元 Exec* 的首
# token 落在 /usr/bin 的，发行包就必须交付该路径：0.0.5 的 session-choice
# 以 203/EXEC 降级，正是单元先于二进制进镜像。systemctl 由 systemd 提供，
# 不在发行包内，推导时排除。取不到任何条目说明单元树缺失，判负而不是跳过。
unit_bins()
{
    local dir="${ROOT}/system/units" unit

    [ -d "${dir}" ] || return 0
    while IFS= read -r unit; do
        sed -n -E \
            's/^[[:space:]]*Exec[A-Za-z]*[[:space:]]*=[[:space:]]*[-@+!:]*(.*)$/\1/p' \
            "${unit}"
    done < <(find "${dir}" -maxdepth 1 -type f -name '*.service' | sort) |
        awk 'NF { print $1 }' |
        awk '$0 ~ /^\/usr\/bin\// && $0 != "/usr/bin/systemctl"' | sort -u
}

# rpm_list —— 合并发行包与系统包的文件清单，供逐条断言。取件走递归查找：
# 发布机下载的制品按上传时的相对路径落盘（out/rpms/RPMS/<arch>/），与
# release-channel 的取件方式保持一致；只认这两个包，内核包不在断言范围。
rpm_list()
{
    local f

    [ -d "${RPMDIR}" ] || return 0
    while IFS= read -r -d '' f; do
        rpm -qlpv "${f}" 2>/dev/null
    done < <(find "${RPMDIR}" -type f \
        \( -name 'airymaxos-release-*.rpm' -o -name 'airymaxos-system-*.rpm' \) \
        -print0 2>/dev/null | sort -z)
}

# rpm_find LIST PATH —— 输出该路径的权限串；不存在时输出空。
rpm_find()
{
    awk -v p="$2" '$NF == p { print $1; exit }' <<<"$1"
}

rpm_bins()
{
    local list="$1" bins p mode

    bins="$(unit_bins)"
    if [ -z "${bins}" ]; then
        fail "无法从 system/units 推导入口二进制"
        return 0
    fi
    while IFS= read -r p; do
        mode="$(rpm_find "${list}" "${p}")"
        case "${mode}" in
            '') fail "发行包缺 ${p}" ;;
            -rwx*) ;;
            *) fail "${p} 不是可执行文件（${mode}）" ;;
        esac
    done <<<"${bins}"
}

rpm_paths()
{
    local list="$1" p

    for p in "${UNITS[@]}" "${FILES[@]}"; do
        [ -n "$(rpm_find "${list}" "${p}")" ] || fail "发行包缺 ${p}"
    done
}

rpm_themes()
{
    local list="$1" themes

    themes="$(awk '$NF ~ /^\/usr\/share\/airymaxos\/system\/tui\/themes\/.+\.toml$/ { n++ } END { print n + 0 }' <<<"${list}")"
    [ "${themes}" -gt 0 ] ||
        fail "发行包缺 /usr/share/airymaxos/system/tui/themes/*.toml"
}

rpm_check()
{
    local list

    [ -n "${RPMDIR}" ] || return 0
    need_cmd rpm
    group "打包清单"
    list="$(rpm_list)"
    [ -n "${list}" ] || { fail "${RPMDIR} 内无发行包（airymaxos-release/system）"; endgroup; return 0; }

    rpm_bins "${list}"
    rpm_paths "${list}"
    rpm_themes "${list}"
    endgroup
}

gate_need()
{
    local g

    group "门禁脚本登记"
    for g in "${GATES[@]}" tui-field; do
        [ -f "${ROOT}/ci/gates/${g}.sh" ] || fail "缺少 ci/gates/${g}.sh"
    done
    endgroup
}

# spec_norm —— 把打包规则里的路径宏还原成安装后的绝对路径。
# UNITS/FILES 是手抄的路径表，与 spec 一旦漂移，静态口径照样全绿，
# 直到装机才发现 203/EXEC。归一后逐条比对，两张表就必须同源。
spec_norm()
{
    sed -e 's#%{buildroot}##g' \
        -e 's#%{_unitdir}#/usr/lib/systemd/system#g' \
        -e 's#%{_sysconfdir}#/etc#g' \
        -e 's#%{_datadir}#/usr/share#g' \
        -e 's#%{_bindir}#/usr/bin#g' \
        -e 's#%{_sbindir}#/usr/sbin#g' \
        -e 's#%{_presetdir}#/usr/lib/systemd/system-preset#g' \
        -e 's#%{_tmpfilesdir}#/usr/lib/tmpfiles.d#g' \
        "${ROOT}"/distro/specs/*.spec
}

# src_check —— 本 gate 要求交付的每个路径，打包规则里都必须登记。
src_check()
{
    local p specs

    group "交付路径登记"
    specs="$(spec_norm)"
    for p in "${UNITS[@]}" "${FILES[@]}"; do
        grep -qF -- "${p}" <<<"${specs}" || fail "distro/specs 未登记交付: ${p}"
    done
    endgroup
}

# complete_check —— 归属册的发布口径。判据只有 completeness 那一份实现；
# 不在场按模式分流：发版口径缺册即判负（否则「开放项 > 0」的拦截只在带了
# 册子的机器上成立），static 口径只核对仓库事实，写明确不构成结论。
complete_check()
{
    local doc="${ROOT}/../docs/docs-closed/agent-linux-dev/10-references/completeness-audit.md"
    local rc=0

    group "归属册发布口径"
    if [ ! -f "${doc}" ]; then
        if [ "${STATIC}" -eq 1 ]; then
            note "归属册未检出（docs-closed 仅开发机持有），本项不构成发版结论"
        else
            fail "发版口径缺归属册：${doc}"
        fi
    else
        bash "${ROOT}/ci/ci.sh" completeness --release --doc "${doc}" \
            >"${OUT}/completeness.log" 2>&1 || rc=$?
        if [ "${rc}" -eq 0 ]; then
            say "通过（日志 ${OUT}/completeness.log）"
        else
            fail "归属册仍有未落项 rc=${rc}（日志 ${OUT}/completeness.log）"
        fi
    fi
    endgroup
}

gate_one()
{
    local g="$1" rc=0

    if [ "${g}" = tui-field ]; then
        bash "${ROOT}/ci/ci.sh" tui-field --input "${FIELD}" \
            >"${OUT}/${g}.log" 2>&1 || rc=$?
        return "${rc}"
    fi
    bash "${ROOT}/ci/ci.sh" "${g}" >"${OUT}/${g}.log" 2>&1 || rc=$?
    return "${rc}"
}

gate_run()
{
    local g rc

    for g in "${GATES[@]}" tui-field; do
        group "发版门禁 ${g}"
        rc=0
        gate_one "${g}" || rc=$?
        if [ "${rc}" -eq 0 ]; then
            say "通过（日志 ${OUT}/${g}.log）"
        else
            err "失败 rc=${rc}（日志 ${OUT}/${g}.log）"
            BAD=$(( BAD + 1 ))
        fi
        endgroup
    done
}

if [ "${LEDGER}" -eq 1 ]; then
    asset_emit >"${TUIDIR}/${ASSETS}"
    say "资产台账已重写: system/tui/${ASSETS}"
    exit 0
fi

ver_check
supply_check
asset_check
complete_check
gate_need
src_check
rpm_check

if [ "${STATIC}" -eq 0 ]; then
    gate_run
else
    warn "static 模式：只核对仓库事实，不构成发版结论"
fi

{
    printf 'ver=%s\n' "$(ver_tree)"
    printf 'tag=%s\n' "${TAG:-none}"
    printf 'mode=%s\n' "$([ "${STATIC}" -eq 1 ] && echo static || echo release)"
    printf 'result=%s\n' "$([ "${BAD}" -eq 0 ] && echo pass || echo fail)"
    printf 'out=%s\n' "${OUT}"
} >"${OUT}/release-005-summary.txt"

[ "${BAD}" -eq 0 ] || die "发版自证有 ${BAD} 项不成立（汇总 ${OUT}/release-005-summary.txt）"
say "发版自证通过（0.0.5，汇总 ${OUT}/release-005-summary.txt）"
