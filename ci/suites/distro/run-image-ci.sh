#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# run-image-ci.sh — 镜像 CI 编排入口
#
# 把 RPM 构建、内核构建、ISO 组装、ISO 完整性、装机验收串成一条可重复
# 门禁，任何一段失败即整体失败。各段产物保存在同一输出目录，清单位于
# image-ci-manifest.txt，避免在编排层复制子驱动的清单（SSoT）。
#
# 边界：run-smoke.sh 必须在已登录的桌面会话内运行，属于桌面验收
# （TV-02），不由本脚本从宿主机驱动；本脚本只负责安装/启动链。
# --acceptance 把冒烟夹具注入 B 轮验收 ISO，由镜像内会话自动执行，
# 宿主机仍只观测串口标记 AIRYMAX-SMOKE-PASS/FAIL。
#
# 退出码：0 全部通过；1 存在失败；5 参数不满足；6 产物目录不可用；
#         77 缺少 QEMU 工具链（装机段跳过）。
# ===========================================================================
set -uo pipefail

readonly EINVAL=5
readonly SKIP=77
SUITE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
CI_ROOT="$(cd "${SUITE_DIR}/../.." && pwd -P)"
REPO_ROOT="$(cd "${CI_ROOT}/.." && pwd -P)"
readonly SUITE_DIR CI_ROOT REPO_ROOT
readonly DISTRO_ROOT="${REPO_ROOT}/distro"

# shellcheck source=../scripts/lib/outdir.sh
. "${DISTRO_ROOT}/scripts/lib/outdir.sh"
# shellcheck source=../scripts/lib/arch.sh
. "${DISTRO_ROOT}/scripts/lib/arch.sh"
# shellcheck source=../scripts/lib/iso.sh
. "${DISTRO_ROOT}/scripts/lib/iso.sh"
# shellcheck source=../scripts/lib/log.sh
. "${DISTRO_ROOT}/scripts/lib/log.sh"

OUT=""
ISO=""
ISO_BASE=""
ISO_SUM=""
KS=""
ARCH=""
PROFILE="minimal"
FIRMWARE="bios"
RUNS=3
JOBS=""
KERNEL=""
KER_RPMS=""
INSTALL_TIMEOUT=3600
BOOT_TIMEOUT=300
MAX_BOOT=""
SPEC_DIRS=()
SRC_DIRS=()
RPMS_DIRS=()
ADDS=()
SKIP_RPMS=0
SKIP_KERNEL=0
SKIP_ISO=0
SKIP_INSTALL=0
ACCEPTANCE=0
CLOSURE=auto

PASS=0
FAIL=0
ENV_SKIP=0
BLOCK=""
ROWS=()
TIMES=()

now()
{
    printf '%s' "${EPOCHSECONDS:-$(date +%s)}"
}

# 段耗时入账：同一个 180 分钟的组装 step 里，一次 16.5 分钟、一次 45 分钟
# 仍未结束，混成一步时只有一个总耗时，看不出慢在取闭包还是慢在组 ISO
# （CI-08）。每段结束即打印一行，按时间顺序就能对上流水线日志。
seg()
{
    local name="$1" t0 elapsed rc=0
    shift
    t0="$(now)"
    "$@" || rc=$?
    elapsed=$(( $(now) - t0 ))
    TIMES+=("${name}=${elapsed}")
    printf '# timing: %s=%ss\n' "${name}" "${elapsed}"
    return "${rc}"
}

usage()
{
    cat <<'EOF'
用法: ci/suites/distro/run-image-ci.sh --out DIR (--iso PATH | --iso-base PATH) [选项]

  --out DIR          产物根目录（必须在源码区之外，必填）
  --iso PATH         预构建 ISO；给出时跳过组装段
  --iso-base PATH    基础 ISO，供组装段注入 kickstart
  --ks FILE          kickstart，缺省随 --profile（minimal/desktop）
  --arch ARCH        x86_64 或 aarch64，缺省宿主架构
  --profile NAME     minimal 或 desktop，缺省 minimal
  --firmware FW      bios、uefi 或 both，缺省 bios
  --runs N           每种固件的安装轮次，缺省 3
  --spec-dir DIR     传给 build-rpms 的配方目录，可重复
  --src-dir DIR      传给 build-rpms 的额外源码搜索目录，可重复；
                     配方自身的 source-root 声明已覆盖常规布局
  --rpms DIR         传给 build-desktop 的 RPM 目录，可重复；
                     跳过构建段时必须显式给出（两剖面共用）
  --add PATH         传给 build-iso 的附加文件或目录，可重复
  --acceptance       生成 desktop 验收 ISO：自动登录、会话内冒烟并输出
                     AIRYMAX-SMOKE-PASS；仅 desktop，与 --ks 互斥，
                     需 --iso-base 重新组装
  --kernel DIR       内核源码树，缺省 build-kernel 的默认值
  --kernel-rpms DIR  复用已发布的内核 RPM 目录，替代内核构建段；目录内
                     必须含 airymaxos-kernel/-core/-modules。与 --kernel、
                     --skip-kernel 互斥
  --jobs N           并行度，缺省由子驱动决定
  --install-timeout S  装机超时秒数，缺省 3600
  --boot-timeout S     启动硬超时秒数，缺省 300
  --max-boot S         启动墙钟上限秒数；缺省不传，交给 install-test.sh
                       按 boot marker 决定（login: 腿 30s，GUI 腿不设上限）
  --skip-rpms        跳过 RPM 构建段
  --skip-kernel      跳过内核构建段
  --skip-iso         跳过 ISO 组装段（需配合 --iso）
  --skip-install     跳过装机段
  --closure          强制收割安装闭包（缺省 desktop 剖面开启）
  --no-closure       关闭安装闭包收割，装机回退公网仓库（仅限调试）
  -h, --help         显示本帮助

产物:
  DIR/rpms/                   build-rpms 产物与清单
  DIR/kernel/                 build-kernel 产物与清单
  DIR/iso/                    minimal 镜像产物与清单
  DIR/payload/                minimal 离线仓库与载荷清单
  DIR/desktop/                desktop 离线载荷与镜像产物
  DIR/acceptance/             验收 kickstart（仅 --acceptance）
  DIR/logs/                   各段日志与 install-test TAP
  DIR/image-ci-manifest.txt   五段结果与 ISO 摘要
EOF
}

die()
{
    printf 'run-image-ci: %s\n' "$*" >&2
    exit "${EINVAL}"
}

optarg()
{
    [ "$2" -ge 2 ] || die "$1 缺少参数"
}

need_num()
{
    case "$2" in
    ''|*[!0-9]*) die "$1 必须是非负整数: $2" ;;
    esac
}

parse_args()
{
    while [ $# -gt 0 ]; do
        case "$1" in
        --out) optarg "$1" "$#"; OUT="$2"; shift 2 ;;
        --iso) optarg "$1" "$#"; ISO="$2"; shift 2 ;;
        --iso-base) optarg "$1" "$#"; ISO_BASE="$2"; shift 2 ;;
        --ks) optarg "$1" "$#"; KS="$2"; shift 2 ;;
        --arch) optarg "$1" "$#"; ARCH="$2"; shift 2 ;;
        --profile) optarg "$1" "$#"; PROFILE="$2"; shift 2 ;;
        --firmware) optarg "$1" "$#"; FIRMWARE="$2"; shift 2 ;;
        --runs) optarg "$1" "$#"; need_num "$1" "$2"; RUNS="$2"; shift 2 ;;
        --spec-dir) optarg "$1" "$#"; SPEC_DIRS+=("$2"); shift 2 ;;
        --src-dir) optarg "$1" "$#"; SRC_DIRS+=("$2"); shift 2 ;;
        --rpms) optarg "$1" "$#"; RPMS_DIRS+=("$2"); shift 2 ;;
        --add) optarg "$1" "$#"; ADDS+=("$2"); shift 2 ;;
        --acceptance) ACCEPTANCE=1; shift ;;
        --kernel) optarg "$1" "$#"; KERNEL="$2"; shift 2 ;;
        --kernel-rpms) optarg "$1" "$#"; KER_RPMS="$2"; shift 2 ;;
        --jobs) optarg "$1" "$#"; JOBS="$2"; shift 2 ;;
        --install-timeout)
            optarg "$1" "$#"; need_num "$1" "$2"; INSTALL_TIMEOUT="$2"; shift 2 ;;
        --boot-timeout)
            optarg "$1" "$#"; need_num "$1" "$2"; BOOT_TIMEOUT="$2"; shift 2 ;;
        --max-boot)
            optarg "$1" "$#"; need_num "$1" "$2"; MAX_BOOT="$2"; shift 2 ;;
        --skip-rpms) SKIP_RPMS=1; shift ;;
        --skip-kernel) SKIP_KERNEL=1; shift ;;
        --skip-iso) SKIP_ISO=1; shift ;;
        --skip-install) SKIP_INSTALL=1; shift ;;
        --closure) CLOSURE=1; shift ;;
        --no-closure) CLOSURE=0; shift ;;
        -h|--help) usage; exit 0 ;;
        *) die "未知参数: $1" ;;
        esac
    done
}

# 校验按「取值域 → 互斥 → 输入文件 → 依赖开关 → 路径派生」五段各自成函数，
# 判定顺序与原单函数逐条一致：调用方仍然只会看到第一个错误。
check_args()
{
    chk_base
    chk_acc
    chk_ker
    chk_iso
    chk_need
    chk_inst
    chk_fw
    chk_rpms
    chk_ks
}

# 三个封闭集合的取值域：架构、固件、剖面各一个 case。
chk_base()
{
    [ -n "${OUT}" ] || die "--out 必填"
    case "${ARCH}" in
    x86_64|aarch64) ;;
    *) die "不支持的架构: ${ARCH}" ;;
    esac
    case "${FIRMWARE}" in
    bios|uefi|both) ;;
    *) die "不支持的固件: ${FIRMWARE}" ;;
    esac
    case "${PROFILE}" in
    minimal|desktop) ;;
    *) die "不支持的镜像剖面: ${PROFILE}" ;;
    esac
}

# 验收夹具只能叠在 desktop 剖面上，且必须由 --iso-base 重新组装。
acc_args()
{
    [ "${PROFILE}" = desktop ] || die "--acceptance 仅支持 desktop 剖面"
    [ -z "${KS}" ] || die "--acceptance 与 --ks 互斥"
    [ -z "${ISO}" ] ||
        die "--acceptance 需要 --iso-base 重新组装镜像"
}

chk_acc()
{
    if [ "${ACCEPTANCE}" -eq 1 ]; then
        acc_args
    fi
    [ "${RUNS}" -ge 1 ] || die "--runs 必须大于 0"
}

# 复用已发布内核 RPM 时目录必须存在，且与两条内核来源互斥。
chk_ker()
{
    [ -n "${KER_RPMS}" ] || return 0
    [ -d "${KER_RPMS}" ] || die "内核 RPM 目录不存在: ${KER_RPMS}"
    [ "${SKIP_KERNEL}" -eq 0 ] || die "--kernel-rpms 与 --skip-kernel 互斥"
    [ -z "${KERNEL}" ] || die "--kernel-rpms 与 --kernel 互斥"
}

# 显式给出的 ISO 路径必须指向真实文件：拼写错误不该拖到组装段才暴露。
chk_iso()
{
    [ -z "${ISO}" ] || [ -f "${ISO}" ] || die "ISO 不存在: ${ISO}"
    [ -z "${ISO_BASE}" ] || [ -f "${ISO_BASE}" ] ||
        die "基础 ISO 不存在: ${ISO_BASE}"
}

no_iso()
{
    [ -z "${ISO}" ] && [ -z "${ISO_BASE}" ]
}

# 组装与装机两条腿各自需要 ISO；跳过组装只能靠显式 --iso 补位。
chk_need()
{
    if [ "${SKIP_ISO}" -eq 0 ] && no_iso; then
        die "需要 --iso 或 --iso-base（或显式 --skip-iso）"
    fi
    if [ "${SKIP_INSTALL}" -eq 0 ] && no_iso; then
        die "装机段需要可用 ISO"
    fi
}

chk_inst()
{
    [ "${SKIP_INSTALL}" -eq 0 ] || return 0
    [ "${SKIP_ISO}" -eq 1 ] || return 0
    [ -n "${ISO}" ] || die "--skip-iso 且未给出 --iso 时无法执行装机段"
}

# aarch64 没有 BIOS 固件路径，只能走 uefi。固件是装机段启动虚拟机的参数，
# 组装段既不启虚拟也不读它；--skip-install 时它没有参与任何判据，据此判负
# 会把「只组装」误拦成参数错误（run 44639509467 的 aarch64 腿即如此）。
chk_fw()
{
    [ "${SKIP_INSTALL}" -eq 0 ] || return 0
    if [ "${ARCH}" = aarch64 ] && [ "${FIRMWARE}" != uefi ]; then
        die "aarch64 仅支持 uefi 固件"
    fi
}

# 组装段要现成 RPM：要么由本脚本构建，要么显式给 --rpms。
rpms_skip()
{
    [ "${SKIP_ISO}" -ne 0 ] && return 0
    [ -n "${ISO}" ] && return 0
    [ "${SKIP_RPMS}" -eq 1 ] || return 0
    [ "${SKIP_KERNEL}" -eq 1 ] || return 0
    return 1
}

chk_rpms()
{
    rpms_skip && return 0
    [ "${#RPMS_DIRS[@]}" -ne 0 ] || \
        die "组装 ISO 需 --rpms 目录，或启用 RPM/内核构建段"
}

chk_ks()
{
    if [ -z "${KS}" ]; then
        if [ "${PROFILE}" = desktop ]; then
            KS="${DISTRO_ROOT}/kickstart/airymaxos-workstation.ks"
        else
            KS="${DISTRO_ROOT}/kickstart/airymaxos-minimal.ks"
        fi
    fi
    default_specs
}

# 上游重建配方位于 ukui-patches/，不在 build-rpms 的缺省 specs 下；未显式
# 给出 --spec-dir 时按仓库布局补齐各重建目录。显式给出时完全由调用方决定，
# 不再追加，避免"传了参数还偷偷多编一个包"。
default_specs()
{
    local dir
    if [ "${#SPEC_DIRS[@]}" -ne 0 ]; then
        return 0
    fi
    for dir in "${DISTRO_ROOT}/specs" \
        "${DISTRO_ROOT}/ukui-patches/ukui-control-center" \
        "${DISTRO_ROOT}/ukui-patches/ukui-settings-daemon" \
        "${DISTRO_ROOT}/ukui-patches/ukui-sidebar" \
        "${DISTRO_ROOT}/ukui-patches/peony" \
        "${DISTRO_ROOT}/ukui-patches/ukui-media" \
        "${DISTRO_ROOT}/system-patches/gtk3"; do
        if [ -d "${dir}" ]; then
            SPEC_DIRS+=("${dir}")
        fi
    done
}

# airymaxos-system 的 Source 分布在 distro 之外的子树里，搜索根由配方的
# spec-lint source-root 声明，build-rpms 直接读它，本脚本不再另列一份。

# 验收夹具不得进入产品配方：生成组合 kickstart 到构建目录，并随 ISO
# 注入会话内冒烟脚本。产品 ISO 与验收 ISO 的差异仅限本函数。
accept_ks()
{
    local out="${OUT}/acceptance/airymaxos-acceptance.ks"
    mkdir -p "${OUT}/acceptance" || die "无法创建验收产物目录"
    python3 "${DISTRO_ROOT}/tools/gen_accept_ks.py" \
        --base "${KS}" \
        --overlay "${SUITE_DIR}/kickstart/acceptance.part" \
        --out "${out}" || die "无法生成验收 kickstart"
    KS="${out}"
    ADDS+=("${SUITE_DIR}/run-smoke.sh")
    # T23 的棘轮预算与脚本保持 baseline/ 相对布局：缺它脚本按 0 判定，验收
    # 会在此处直接暴露「预算没随镜像交付」，而不是悄悄放宽。
    ADDS+=("${SUITE_DIR}/baseline/err-budget")
    # T1 的会话组件基线同理：判据来自这份名单，缺文件时脚本只能判「无法
    # 取证」。两处声明（此处与 ks 片段的安装清单）由 AcceptFixtureTest 对账。
    ADDS+=("${SUITE_DIR}/baseline/session-baseline.txt")
    ADDS+=("${SUITE_DIR}/fixtures")
    # 实机取证驱动、唯一采集器与采集器依赖的日志原语。采集器按自身路径读
    # ../lib/log.sh，不复制第二份实现；验收片段把它们装到 ci/tools 与
    # ci/lib 两个目录，层级与仓库内一致。
    ADDS+=("${SUITE_DIR}/run-field.sh")
    ADDS+=("${CI_ROOT}/tools/tui_field_collect.sh")
    ADDS+=("${CI_ROOT}/tools/tui_sys_audit.sh")
    ADDS+=("${CI_ROOT}/lib/log.sh")
}

tap_ok()
{
    printf 'ok %s - %s\n' "$1" "$2"
    PASS=$((PASS + 1))
}

tap_skip()
{
    printf 'ok %s - %s # SKIP %s\n' "$1" "$2" "$3"
}

tap_fail()
{
    printf 'not ok %s - %s\n' "$1" "$2"
    [ -n "${3:-}" ] && printf '#   %s\n' "$3"
    FAIL=$((FAIL + 1))
}

rpm_args()
{
    local d
    RPM_ARGS=(--out "${OUT}/rpms" --arch "${ARCH}")
    for d in "${SPEC_DIRS[@]}"; do
        RPM_ARGS+=(--spec-dir "$d")
    done
    for d in "${SRC_DIRS[@]}"; do
        RPM_ARGS+=(--src-dir "$d")
    done
    if [ -n "${JOBS}" ]; then
        RPM_ARGS+=(--jobs "${JOBS}")
    fi
}

kern_args()
{
    KERN_ARGS=(--out "${OUT}/kernel" --arch "${ARCH}")
    if [ -n "${KERNEL}" ]; then
        KERN_ARGS+=(--kernel "${KERNEL}")
    fi
    if [ -n "${JOBS}" ]; then
        KERN_ARGS+=(--jobs "${JOBS}")
    fi
}

# 闭包收割让装机只读 ISO 内仓库。desktop 剖面缺省开启：产品目标是离线
# 可装，而不是在装机现场依赖公网镜像；minimal 保持按需，便于用小载荷
# 快速验证组装链。
want_closure()
{
    case "${CLOSURE}" in
    1) return 0 ;;
    0) return 1 ;;
    auto) [ "${PROFILE}" = desktop ] ;;
    esac
}

# media_repos — 组装 ISO 载荷仓库与附加项。--skip-rpms/--skip-kernel 只抑制
# "构建"，不抑制"载荷"：产物目录里已有的包仍须进 ISO，否则闭包求解找不到
# airymaxos-system 之类的本地包，复跑就会退化成必须全量重建。
media_kernel()
{
    if [ -n "${KER_RPMS}" ]; then
        MEDIA_ARGS+=(--rpms "${KER_RPMS}")
    elif [ -d "${OUT}/kernel/RPMS" ]; then
        MEDIA_ARGS+=(--rpms "${OUT}/kernel/RPMS")
    fi
}

media_repos()
{
    local a
    for a in "${RPMS_DIRS[@]}"; do
        MEDIA_ARGS+=(--rpms "$a")
    done
    if [ -d "${OUT}/rpms/RPMS" ]; then
        MEDIA_ARGS+=(--rpms "${OUT}/rpms/RPMS")
    fi
    media_kernel
    for a in "${ADDS[@]}"; do
        MEDIA_ARGS+=(--add "$a")
    done
}

# media_out — desktop 剖面产出到独立子目录；minimal 复用输出根，并显式声明
# 内核三包为必需载荷，缺包时在组装前失败而不是装出一张不能启动的盘。
media_out()
{
    if [ "${PROFILE}" = desktop ]; then
        MEDIA_ARGS+=(--out "${OUT}/desktop")
    else
        MEDIA_ARGS+=(--out "${OUT}" --require airymaxos-kernel \
            --require airymaxos-kernel-core \
            --require airymaxos-kernel-modules)
    fi
}

media_args()
{
    MEDIA_ARGS=(--iso "${ISO_BASE}" --ks "${KS}" --arch "${ARCH}")
    media_out
    if want_closure; then
        MEDIA_ARGS+=(--closure)
    fi
    media_repos
}

iso_build()
{
    media_args
    "${DISTRO_ROOT}/scripts/build-desktop.sh" "${MEDIA_ARGS[@]}"
}

stage_rpm()
{
    if [ "${SKIP_RPMS}" -eq 1 ]; then
        tap_skip 1 "rpm build" "requested"
        ROWS+=("rpm=skip")
        return 0
    fi
    rpm_args
    if "${DISTRO_ROOT}/scripts/build-rpms.sh" "${RPM_ARGS[@]}" \
        >"${LOGS}/build-rpms.log" 2>&1; then
        tap_ok 1 "rpm build"
        ROWS+=("rpm=pass")
    else
        log_tail "${LOGS}/build-rpms.log" 12 '#   '
        tap_fail 1 "rpm build" "see ${LOGS}/build-rpms.log"
        ROWS+=("rpm=fail")
        BLOCK="rpm build failed"
    fi
}

# 复用发行资产里的内核包：镜像与 Release 由同一次内核构建产出，载荷中
# 的内核哈希才能与发行校验和逐条对齐。缺包直接判失败，不回落就地构建，
# 否则两条链路又各自产出一份同名不同哈希的内核包。
kern_reuse()
{
    local pkg
    for pkg in airymaxos-kernel airymaxos-kernel-core airymaxos-kernel-modules; do
        if ! compgen -G "${KER_RPMS}/${pkg}-[0-9]*.rpm" >/dev/null; then
            tap_fail 2 "kernel payload" "${pkg} 不在 ${KER_RPMS}"
            ROWS+=("kernel=fail")
            return 0
        fi
    done
    tap_skip 2 "kernel build" "reuse ${KER_RPMS}"
    ROWS+=("kernel=reuse")
}

stage_kern()
{
    if [ -n "${KER_RPMS}" ]; then
        kern_reuse
        return 0
    fi
    if [ "${SKIP_KERNEL}" -eq 1 ]; then
        tap_skip 2 "kernel build" "requested"
        ROWS+=("kernel=skip")
        return 0
    fi
    kern_args
    if "${DISTRO_ROOT}/scripts/build-kernel.sh" "${KERN_ARGS[@]}" \
        >"${LOGS}/build-kernel.log" 2>&1; then
        tap_ok 2 "kernel build"
        ROWS+=("kernel=pass")
    else
        log_tail "${LOGS}/build-kernel.log" 12 '#   '
        tap_fail 2 "kernel build" "see ${LOGS}/build-kernel.log"
        ROWS+=("kernel=fail")
        BLOCK="${BLOCK:-kernel build failed}"
    fi
}

iso_locate()
{
    local dir="$1" name
    name="$(iso_name "${dir}")" || return 1
    ISO="${dir}/${name}"
    [ -f "${ISO}" ] || return 1
}

iso_prebuilt()
{
    [ "${SKIP_ISO}" -eq 1 ] || [ -n "${ISO}" ]
}

iso_dir()
{
    if [ "${PROFILE}" = desktop ]; then
        printf '%s\n' "${OUT}/desktop/iso"
    else
        printf '%s\n' "${OUT}/iso"
    fi
}

stage_iso()
{
    local dir log="${LOGS}/build-desktop.log"
    if iso_prebuilt; then
        tap_skip 3 "iso assembly" "prebuilt"
        ROWS+=("iso=skip")
        return 0
    fi
    # 上游段失败后 ISO 必然缺载荷：闭包求解找不到本地包时会在每个镜像根
    # 上重试一遍，把一次 9 秒的编译错误放大成七十余分钟的空转
    # （run 42039949529）。载荷不全的组装不可能产出可用镜像，就地记账并
    # 跳过，让失败只留在根因段。
    if [ -n "${BLOCK}" ]; then
        tap_fail 3 "iso assembly" "blocked: ${BLOCK}"
        ROWS+=("iso=blocked")
        return 0
    fi
    dir="$(iso_dir)"
    # tee 而不是只重定向：闭包拉取的进度行必须实时出现在流水线输出里。
    # 此前这一段只写文件，80 分钟的静默与「已经挂死」在 CI 控制台完全同形
    # （run 40839355885）。pipefail 已开启，管道退出码即组装段的退出码。
    if iso_build 2>&1 | tee "${log}" && iso_locate "${dir}"; then
        tap_ok 3 "iso assembly"
        ROWS+=("iso=pass")
    else
        log_tail "${log}" 12 '#   '
        tap_fail 3 "iso assembly" "see ${log}"
        ROWS+=("iso=fail")
    fi
}

sum_ok()
{
    local want name got rest
    [ -f "${ISO}.sha256" ] ||
        { printf 'missing %s.sha256\n' "${ISO}" >&2; return 1; }
    read -r want name <"${ISO}.sha256"
    read -r got rest <<<"$(sha256sum "${ISO}")"
    [ "${want}" = "${got}" ] ||
        { printf 'sha256 mismatch\n' >&2; return 1; }
    [ "${name}" = "$(basename "${ISO}")" ] ||
        { printf 'sha256 filename mismatch\n' >&2; return 1; }
}

# 完整性校验只依赖 ISO 本身，与是否执行装机段无关。此前把 --skip-install
# 一并当成跳过理由，导致「只出镜像不装机」的常用路径连 sha256 都不核，
# 产物一旦损坏要等到装机现场才暴露。
stage_sum()
{
    if [ -z "${ISO}" ] || [ ! -f "${ISO}" ]; then
        tap_skip 4 "iso checksum" "no iso"
        ROWS+=("checksum=skip")
        return 0
    fi
    if sum_ok; then
        tap_ok 4 "iso checksum"
        ROWS+=("checksum=pass")
    else
        tap_fail 4 "iso checksum" "see ${ISO}.sha256"
        ROWS+=("checksum=fail")
    fi
}

inst_args()
{
    INST_ARGS=(--iso "${ISO}" --out "${OUT}/install" --arch "${ARCH}"
               --firmware "${FIRMWARE}" --runs "${RUNS}"
               --install-timeout "${INSTALL_TIMEOUT}"
               --boot-timeout "${BOOT_TIMEOUT}")
    [ -n "${MAX_BOOT}" ] && INST_ARGS+=(--max-boot "${MAX_BOOT}")
    if [ "${ACCEPTANCE}" -eq 1 ]; then
        INST_ARGS+=(--boot-marker AIRYMAX-SMOKE-PASS)
    elif [ "${PROFILE}" = desktop ]; then
        # 联机就绪与桌面就绪同属「装完可用」：桌面起来但
        # 网络不通的镜像在交付上是残缺的，两个标记都出现才收尾。
        INST_ARGS+=(--boot-marker AIRYMAX-DESKTOP-READY
                    --boot-marker AIRYMAX-NET-READY)
    fi
}

stage_inst()
{
    local rc
    if [ "${SKIP_INSTALL}" -eq 1 ]; then
        tap_skip 5 "install test" "requested"
        ROWS+=("install=skip")
        return 0
    fi
    if [ -n "${BLOCK}" ]; then
        tap_skip 5 "install test" "blocked: ${BLOCK}"
        ROWS+=("install=skip")
        return 0
    fi
    inst_args
    "${DISTRO_ROOT}/scripts/install-test.sh" "${INST_ARGS[@]}" \
        >"${LOGS}/install-test.log" 2>&1
    rc=$?
    case "${rc}" in
    0) tap_ok 5 "install test"; ROWS+=("install=pass") ;;
    77) tap_skip 5 "install test" "QEMU toolchain unavailable"
        ROWS+=("install=skip"); ENV_SKIP=1 ;;
    *) log_tail "${LOGS}/install-test.log" 12 '#   '
       tap_fail 5 "install test" "see ${LOGS}/install-test.log"
       ROWS+=("install=fail") ;;
    esac
}

sde_get()
{
    if [ -n "${SOURCE_DATE_EPOCH:-}" ]; then
        printf '%s' "${SOURCE_DATE_EPOCH}"
        return 0
    fi
    git -C "${DISTRO_ROOT}" log -1 --pretty=%ct 2>/dev/null || true
}

# 发布清单要能回答「这份 ISO 由哪次构建产出」。指纹由 rpm 阶段解析并写进
# build-manifest.txt，这里只搬运、不重新推导：两处各自推导在跳过 rpm 阶段
# 复跑时会给出不同答案，清单就失去了归因价值。
bid_get()
{
    local f="${OUT}/rpms/build-manifest.txt"
    [ -f "${f}" ] || return 0
    sed -n 's/^build_id=//p' "${f}" | head -n 1
}

# 命中率与段耗时成对入账（T-GOV-10）：光有耗时，读者只知道这一段慢，
# 不知道慢在取包还是慢在别处。闭包段已把结算行写进 build-desktop.log，
# 这里只取最后一行搬运，不重算——重算要么再读一遍 2.5 GB，要么换一套
# 判据而与日志里那一行对不上。
hit_row()
{
    local log="${LOGS}/build-desktop.log" h t p
    [ -f "${log}" ] || return 0
    read -r h t p < <(sed -n \
        's/^closure: 缓存池命中 \([0-9]*\)\/\([0-9]*\)（\([0-9]*\)%）$/\1 \2 \3/p' \
        "${log}" | tail -n 1)
    [ -n "${p:-}" ] || return 0
    printf 'hit closure=%s/%s pct=%s\n' "$h" "$t" "$p"
}

manifest_iso()
{
    [ -n "${ISO}" ] && [ -f "${ISO}" ] || return 0
    printf 'iso %s %s\n' "${ISO_SUM}" "$(basename "${ISO}")"
}

manifest()
{
    local row sde bid total=0
    sde="$(sde_get)"
    bid="$(bid_get)"
    for row in "${TIMES[@]}"; do
        total=$((total + ${row#*=}))
    done
    {
        printf '# AirymaxOS image CI manifest\n'
        printf 'arch=%s\nprofile=%s\nfirmware=%s\nruns=%s\nmax_boot=%s\n' \
            "${ARCH}" "${PROFILE}" "${FIRMWARE}" "${RUNS}" "${MAX_BOOT:-auto}"
        printf 'acceptance=%s\n' "${ACCEPTANCE}"
        printf 'source_date_epoch=%s\n' "${sde:-unset}"
        printf 'build_id=%s\n' "${bid:-unset}"
        for row in "${ROWS[@]}"; do
            printf 'stage %s\n' "${row}"
        done
        for row in "${TIMES[@]}"; do
            printf 'time %s\n' "${row}"
        done
        printf 'time accounted=%d\n' "${total}"
        hit_row
        manifest_iso
        if [ "${FAIL}" -eq 0 ]; then
            printf 'result=pass\n'
        else
            printf 'result=fail\n'
        fi
    } >"${OUT}/image-ci-manifest.txt"
}

# prep <参数...> — 解析参数并落定输出目录。out_guard 的退出码原样回传，
# 调用方按它退出，使「拒绝覆盖旧产物」与「参数不合法」的码值不被吞掉。
prep()
{
    parse_args "$@"
    if [ -z "${ARCH}" ]; then
        ARCH="$(host_arch)"
    fi
    check_args
    OUT="$(out_guard run-image-ci "${OUT}")" || return $?
    LOGS="${OUT}/logs"
    mkdir -p "${LOGS}" || die "无法创建日志目录: ${LOGS}"
    if [ "${ACCEPTANCE}" -eq 1 ]; then
        accept_ks
    fi
}

# sde_env — 把构建时间戳固定下来，同一输入才有可复现的字节。
sde_env()
{
    local sde

    sde="$(sde_get)"
    [ -n "${sde}" ] || return 0
    SOURCE_DATE_EPOCH="${sde}"
    export SOURCE_DATE_EPOCH
}

# banner — TAP 头与本次构建的口径注记。
banner()
{
    printf 'TAP version 14\n1..5\n'
    printf '# AirymaxOS image CI: arch=%s profile=%s firmware=%s\n' \
        "${ARCH}" "${PROFILE}" "${FIRMWARE}"
    # 工具链在容器入口装完，耗时由 assemble.sh 经环境变量递进来；本脚本
    # 自己看不到那一段，重新计时只会得到「从 run-image-ci 起算」的假数。
    if [ -n "${AIRY_TOOLCHAIN_S:-}" ]; then
        TIMES+=("toolchain=${AIRY_TOOLCHAIN_S}")
        printf '# timing: toolchain=%ss\n' "${AIRY_TOOLCHAIN_S}"
    fi
}

# wrapup — 收尾：记录 ISO 摘要、写出清单与汇总行，并把判定落成退出码。
wrapup()
{
    ISO_SUM=""
    if [ -n "${ISO}" ] && [ -f "${ISO}" ]; then
        read -r ISO_SUM _ <<<"$(sha256sum "${ISO}")"
    fi
    manifest
    printf '# summary: pass=%d fail=%d\n' "${PASS}" "${FAIL}"
    if [ "${FAIL}" -gt 0 ]; then
        return 1
    fi
    [ "${ENV_SKIP}" -eq 0 ] || return "${SKIP}"
    return 0
}

main()
{
    prep "$@" || return $?
    sde_env
    banner
    seg rpm stage_rpm
    seg kern stage_kern
    seg iso stage_iso
    seg checksum stage_sum
    seg install stage_inst
    wrapup
}

main "$@"
