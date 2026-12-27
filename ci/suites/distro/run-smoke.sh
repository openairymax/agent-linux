#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# run-smoke.sh — distro 组合冒烟（TAP）
#
# 用法:
#   ./run-smoke.sh <被测镜像/系统标识>
#   在已登录的 UKUI X11 桌面会话内执行；探测只读系统状态，不改配置。
#
# 环境:
#   AIRYMAX_SMOKE_WAIT  守护进程就绪等待秒数（默认 30）
#   AIRYMAX_SMOKE_HOST  期望的主机名（默认 airymax-pc，即配方值）
#   AIRYMAX_SMOKE_ROOT  只读系统视图的根前缀（默认空，即真实 /）。T1、T5–T16、
#                       T18 与 T23、T25–T27、T31 读取 /run、/usr/share、/boot、
#                       /sys、/etc、/usr/lib、/usr/bin 下的运行态标记、发行版
#                       标识、资产与随镜像交付的工具，单测在沙箱里用该前缀
#                       复核判定，装机现场保持默认值。
#                       T17 读实时块层，T31 的地址与路由取自 ip 的实时输出，
#                       两者不经该前缀。
#   AIRYMAX_SMOKE_BUILD_ID  发布清单记录的构建来源指纹。给出时要求与本机
#                       BUILD_ID 逐字相同，把「装的是这一轮产出的镜像」变成
#                       可判定事实；缺省只校验机内两处一致。
#   AIRYMAX_SMOKE_BUDGET_FILE  分层 err 的棘轮预算文件；缺省读脚本同目录
#                       baseline/err-budget。机器类别与指纹由 airy-observe 按
#                       `--root` 指向的 sysfs 现场判定，文件里没有本机所属的
#                       组即判负（最严），不因缺组放行。
#   AIRYMAX_SMOKE_BASELINE  T1 的会话组件基线；缺省读脚本同目录
#                       baseline/session-baseline.txt。缺文件即判负：名单本身
#                       就是判据，读不到就无从判定会话是否完整。
#   AIRYMAX_SMOKE_BASE_WAIT  T1 的会话收敛窗口秒数（默认 45）。本脚本与基线
#                       组件同由 XDG autostart 拉起，组件出现时刻彼此相差
#                       数秒；窗口只给时间，不放宽判据，窗口内仍未出现即
#                       判负。
#   AIRYMAX_SMOKE_IME_WAIT  T2 的输入法就绪窗口秒数（默认 240，按秒计时）。
#                       窗口覆盖守护进程与全局引擎两段，超时不再随单次
#                       命令耗时漂移（此前按睡眠次数计数，TCG 下 120 秒
#                       窗口实际拖到 243 秒仍未收口）。aarch64 TCG 实测
#                       userspace 启动 11 分 11 秒、ibus 守护进程已运行
#                       数分钟后全局引擎仍为空（验收轮 52044159474 USB 腿），
#                       即使窗口更长也修不了根因，产品侧的全局引擎兜底在
#                       im_start.sh；这里只放宽等待，不放宽判据：超时仍未
#                       就绪即负，并连同守护进程实例、会话总线地址、引擎
#                       报错、引擎清单与 preload 配置落 TAP。
#
# 覆盖:
#   T1  UKUI X11 会话：loginctl 会话属性、ukui-session 进程、X server 可达、
#       会话组件基线齐备（与 session-baseline.txt 逐项比对，缺项点名）。基线
#       每行可带判据：缺省为常驻进程，dbus:<总线名> 为按需激活的服务（进程
#       不在位时以服务声明与 Exec 可执行证明其可激活），gate:<路径> 表示组件
#       只在对应硬件存在时要求在位
#   T2  ibus 输入法：守护进程、全局引擎、会话输入法变量
#   T3  PulseAudio 音频栈：pactl 与守护进程握手
#   T4  桌面隔离 slice：user@UID.service 归属与 slice 资源参数
#   T5  内置壁纸：背景键指向内置路径，图像 sha256 与发行资产一致
#   T6  内核归属：运行的内核是包内 ALK，/boot 三件套齐全、配置一致，模块
#       带签名且内核未被未签名模块污染
#   T7  LSM 注册表：airy 只登记一次，配套 lockdown LSM 在位
#   T8  主机名：/etc/hostname、hostname 与 hostnamectl --static 三处一致
#   T9  品牌：/etc/os-release 的命名不变式（PRETTY_NAME=短名+版本）与
#       /etc/issue 首行同源，ID/代号指向本产品
#   T10 分辨率：每个 connected 输出处于 display_mode.sh 定义的策略模式；
#       报告同附 X 后端自述（驱动与回退原因）与 DRM 卡数，单模式输出时
#       仍能分辨是哪条路径在跑
#   T11 EFI 品牌：ESP 内 airymaxos 目录是完整签名套件，BootOrder 首位为本产品
#   T12 免密提权：交付账户能以 NOPASSWD 完成一次非交互提权
#   T13 免密桌面：空闲锁屏关闭，交付账户在 nopasswdlogin 组内
#   T14 运行期软件源：已安装系统的每个启用段都指向可解析的基底镜像
#   T15 启动参数：/etc/default/grub 持有 loglevel=5 plymouth.enable=0，os-prober 已关闭
#   T16 观测工具：airy-bench / airy-observe / airy-demo 自检为 ok，
#       airy-token / airy-mem / airy-perf 可执行并复现文档化缺省退出码
#   T17 系统盘布局：/ 与 /data 各挂在一个分区上，且不是同一个分区
#   T18 构建来源：os-release 的 BUILD_ID 与 /etc/airymaxos-build 逐字相同，
#       字符集与长度符合驱动写入口径；给出期望值时还要求两者相同
#   T19–T21 固件：内核日志里没有「固件表无匹配」「微码 INIT 未运行」
#       「API 版本越界」三条失败签名
#   T22 运行期控制台：本次启动的命令行与默认文件同源，systemd-vconsole-setup
#       未失败，控制台字体几何不低于 12x24（2880x1800 上的 8x16 不可读）
#   T23 系统完整性：失败单元、本次开机 err 日志（自有/平台/基底/未知四层）与
#       包集合对账三面同时干净。平台层与基底层各有一份预算，前者按机器指纹
#       记账；自有层与未知层无预算。
#   T24 桌面会话收敛：本轮冒烟全程核心进程 pid 不变，开机期没有崩溃重启；
#       判定为 churn 时同附内核段错误行（崩溃落点）与 coredumpctl 的死亡方式
#       （SIGSEGV/SIGABRT），把「崩了」推进到「怎么崩、崩在哪」
#   T25 桌面字体与图标：有字体声明 lang=zh-cn，当前图标主题与 hicolor 兜底
#       主题都能解析到 index.theme
#   T26 无线固件路径：内核按扁平名取固件，intel/iwlwifi/ 下每个文件在固件根
#       上都有同名条目；安装期日志记录的缺项（drivers 请求了、树里没有）必须
#       为 0；基底回到扁平布局时判据同样成立
#   T27 现场诊断工具：lsusb/lsof/pactl/airy-bright 随镜像交付
#   T28 网络前端闭包：kylin-nm 与控制中心三个网络模块同属一次安装，缺任一件
#       时面板网络图标与控制中心网络入口同时消失，而无线本身可用
#   T29 触控板：ACPI 有内建触控板节点时必须出现输入设备；无此硬件按能力
#       不适用通过。LPSS 的 PCI ID 缺项时总线不存在、日志无错，只能这样判
#   T30 托盘三件：网络/电量/音量各由一个托盘进程提供，且都由 autostart
#       拉起；包在而 autostart 缺时进程不自启，图标同样消失且无日志
#   T31 联机网络：全局 IPv4、默认网关与 DNS 三项同时成立。三项都取自
#       airy-observe 的 net 段，与桌面状态面板、宿主侧 net-online --live
#       同源；缺哪项报哪项，并附整个 net 段，区分断在地址、路由还是解析
#
# 判定语义:
#   0  — 全部通过
#   1  — 存在失败用例
# 探测工具由被测镜像自身提供（loginctl/pgrep/xdpyinfo 来自本项目的包组合），
# 缺失说明镜像不完整，按失败计；不以 SKIP 掩盖，因为这里没有“不支持的外
# 部测试机”这一情形。
#
# 本脚本自身由 XDG autostart 拉起，与 ibus、pulseaudio 的 autostart 条目
# 同阶段并发执行，守护进程此刻可能尚未就绪；网络也由 NetworkManager 在开机后
# 异步收敛。因此这几项探测做有界等待：AIRYMAX_SMOKE_WAIT 秒内反复探测，超时
# 仍不就绪即判失败（不放宽判定）。
# ===========================================================================
set -uo pipefail

TARGET="${1:?usage: run-smoke.sh <target-id>}"
WALLPAPER=/usr/share/backgrounds/airymaxos/qilian_photo_from_zhenyi.jpg
PAPER_DIR=/usr/share/backgrounds/airymaxos
PAPER_COUNT=3
PAPER_SHA=fee7f439834ac7dacfc75deaf80a1db1c4bc7459583248eecc87125d52a5ef18
BID_MAX=64
T23_SHOWN=8
START_WAIT="${AIRYMAX_SMOKE_WAIT:-30}"
BASE_WAIT="${AIRYMAX_SMOKE_BASE_WAIT:-45}"
IME_WAIT="${AIRYMAX_SMOKE_IME_WAIT:-240}"
HOSTNAME_WANT="${AIRYMAX_SMOKE_HOST:-airymax-pc}"
SYSROOT="${AIRYMAX_SMOKE_ROOT:-}"

# 分层 err 的棘轮预算：与脚本同目录 baseline/ 下的版本化文件。哪一层、
# 多少条由 airy-observe 判定，本脚本只负责把文件路径传下去——判定分散到
# 两处，门禁与现场工具迟早各说各话。
SELF_DIR="${BASH_SOURCE[0]%/*}"
[ "${SELF_DIR}" = "${BASH_SOURCE[0]}" ] && SELF_DIR=.
BUDGET_FILE="${AIRYMAX_SMOKE_BUDGET_FILE:-${SELF_DIR}/baseline/err-budget}"
# T1 的会话组件基线：同一目录的名单文件。判据是「逐项常在」，不是「总数够」，
# 因为总数会把「缺一个面板、多一个残留」抵成正常。
BASE_FILE="${AIRYMAX_SMOKE_BASELINE:-${SELF_DIR}/baseline/session-baseline.txt}"

# 判定者不把自己的结论当证据。上报单元（airymax-smoke-report.service）的失败
# 由本轮 TAP 判定驱动，产品就绪单元在验收 ISO 又被 mask，于是它一旦红过，
# 同一台机器上后续每一轮 T23 都会把这条旧结论再算一遍：285H 实测 11:34 的
# 失败让 11:59 及之后每轮都为红，真实根因（包漂移）被自指信号盖住。真实失败
# 单元仍由 AIRYMAX-BOOT-HEALTH 独立上报，排除它不丢证据。
readonly T23_EXCLUDE="airymax-smoke-report.service"

# TAP 与写出它的那次开机绑定，报告侧按同一 id 过滤：上一次开机的结论不能
# 用来判本次（详见 airymax-smoke-report.sh 的 fresh_tap）。
BOOT_ID=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null || true)

PASS=0
FAIL=0

tap_ok() {
    printf 'ok %s - %s\n' "$1" "$2"
    PASS=$((PASS + 1))
}

# 诊断输出常是多行（airy-observe 首行是计数，其后每行一条 err 明细）。
# printf '#   %s\n' 只会给首行加注释前缀，其余行成为无前缀的裸文本，解析器
# 视为非法行——失败现场越复杂，越容易把 TAP 本身写坏。逐行加前缀。
note_lines() {
    local line
    while IFS= read -r line; do
        printf '#   %s\n' "${line}"
    done <<<"$1"
}

tap_fail() {
    printf 'not ok %s - %s\n' "$1" "$2"
    if [ -n "${3:-}" ]; then
        note_lines "$3"
    fi
    FAIL=$((FAIL + 1))
}

probe() { # probe <编号> <名称> <探测函数>
    local id="$1" name="$2" out rc t0
    shift 2
    t0=${SECONDS}
    printf '# probe %s start: %s\n' "${id}" "${name}"
    out="$("$@" 2>&1)"
    rc=$?
    printf '# probe %s done: rc=%s %ss\n' "${id}" "${rc}" \
        "$((SECONDS - t0))"
    if [ "${rc}" -eq 0 ]; then
        tap_ok "${id}" "${name}"
        [ -n "${out}" ] && note_lines "${out}"
    else
        tap_fail "${id}" "${name}" "${out:-probe rc=${rc}}"
    fi
}

need() { # need <命令> — 探测工具随镜像交付，缺失即失败
    command -v "$1" >/dev/null 2>&1 && return 0
    printf '%s not installed\n' "$1"
    return 1
}

expect() { # expect <实际值> <期望值> <字段>
    [ "$1" = "$2" ] && return 0
    printf '%s: %s (want %s)\n' "$3" "${1:-unknown}" "$2"
    return 1
}

expect_prefix() { # expect_prefix <实际值> <期望前缀> <字段>
    case "$1" in
    "$2"*) return 0 ;;
    esac
    printf '%s: %s (want %s*)\n' "$3" "${1:-unknown}" "$2"
    return 1
}

run_out() { # run_out <命令...> — 取输出，失败时把诊断送到 stderr
    local out
    out=$("$@" 2>&1) || {
        printf '%s\n' "${out}" >&2
        return 1
    }
    printf '%s\n' "${out}"
}

want_rc() { # want_rc <期望码> <命令...> — 退出码是入口契约，错一位即判负
    local want="$1" out rc
    shift
    out=$("$@" 2>&1)
    rc=$?
    [ "${rc}" -eq "${want}" ] && return 0
    printf '%s rc=%s (want %s): %s\n' "$1" "${rc}" "${want}" "${out}"
    return 1
}

want_out() { # want_out <期望> <命令...> — 空输入下的输出也是入口契约
    local want="$1" out
    shift
    out=$(run_out "$@") || return 1
    [ "${out}" = "${want}" ] && return 0
    printf '%s output=%s (want %s)\n' "$1" "${out}" "${want}"
    return 1
}

want_ok() { # want_ok <命令...> — 自检入口以 status=ok 落户
    local out
    out=$(run_out "$@") || return 1
    case " ${out} " in
    *" status=ok "*) return 0 ;;
    esac
    printf '%s status!=ok\n' "$1"
    return 1
}

retry() { # retry <秒> <命令...> — 等待并发启动的守护进程，超时即失败
    local limit="$1" start="${SECONDS}"
    shift
    until "$@" >/dev/null 2>&1; do
        [ $((SECONDS - start)) -ge "${limit}" ] && return 1
        sleep 1
    done
}

session_prop() { # session_prop <loginctl 属性>
    loginctl show-session "${XDG_SESSION_ID}" -p "$1" --value 2>/dev/null || :
}

xorg_argv() { # xorg_argv — 正在运行的 X server 参数，无 Xorg 进程时返回非零
    local pid

    pid=$(pgrep -o -x Xorg) || return 1
    tr '\0' ' ' <"/proc/${pid}/cmdline" 2>/dev/null
}

seat_state() { # seat_state — xserver.log 末条标记，去掉前缀；无文件为空串
    sed -n 's/^AIRYMAX-XSERVER //p' \
        "${SYSROOT}/run/airymaxos/xserver.log" 2>/dev/null | tail -n 1
}

drm_cards() { # drm_cards — /sys/class/drm 下的显卡数，0 即没有 KMS 设备
    local dev="${SYSROOT}/sys/class/drm" n=0 node

    for node in "${dev}"/card[0-9]*; do
        [ -e "${node}" ] || continue
        case "${node##*/}" in
        *-*) continue ;;
        esac
        n=$((n + 1))
    done
    printf '%s' "${n}"
}

# seat_fbdev <line> <argv> — 显式 fbdev 分支：X 必须真的带 -config <conf>。
# 标记写了 fbdev 而进程没带该参数，说明落点与自述不符，按失败处理。
seat_fbdev() {
    local line="$1" argv="$2" conf

    conf=${line#*conf=}
    conf=${conf%% *}
    case " ${argv} " in
    *" -config ${conf} "*) return 0 ;;
    esac
    echo "xserver is not using ${conf}: ${line}"
    return 1
}

# seat_kms <drv> <line> <argv> — KMS 分支：不得强塞 -config，且至少一路
# 连接器就绪。驱动名与标记都可能为真，而屏幕仍可能因为连接器未点亮或模式
# 表为空而黑屏，所以回查 status 与 modes 两项实况。EDID 不参与：虚拟输出
# 按设计可以没有 EDID，modesetting 用的是连接器模式表。
seat_kms() {
    local drv="$1" line="$2" argv="$3" out

    case " ${argv} " in
    *" -config "*) echo "kms ${drv} forced a config: ${line}"; return 1 ;;
    esac
    for out in "${SYSROOT}"/sys/class/drm/card*-*; do
        [ "$(cat "${out}/status" 2>/dev/null)" = connected ] || continue
        grep -q '[^[:space:]]' "${out}/modes" 2>/dev/null || continue
        return 0
    done
    echo "marker claims kms ${drv} but no ready output: ${line}"
    return 1
}

seat_marker() { # seat_marker — 校验 xserver.log 的标记与 X 实况一致
    local log="${SYSROOT}/run/airymaxos/xserver.log" line drv argv

    [ -r "${log}" ] || {
        echo "xserver marker missing: ${log}"
        return 1
    }
    line=$(seat_state)
    drv=${line#driver=}
    drv=${drv%% *}
    # 标记是决策时的自述，argv 才是 X 实际收到的选择。两者不一致时黑屏
    # 会伪装成「已按 KMS 启动」，因此这里以运行中进程的命令行为准。
    argv=$(xorg_argv || :)
    case "${drv}" in
    fbdev) seat_fbdev "${line}" "${argv}" ;;
    none)
        echo "display reported as absent while X runs: ${line}"
        return 1
        ;;
    "")
        echo "xserver marker has no driver: ${log}"
        return 1
        ;;
    *) seat_kms "${drv}" "${line}" "${argv}" ;;
    esac
}

slice_prop() { # slice_prop <systemd 属性>
    systemctl show airymax-desktop.slice -p "$1" --value 2>/dev/null || :
}

os_rel() { # os_rel <os-release 键> — 去掉赋值两侧的引号
    sed -n "s/^$1=//p" "${SYSROOT}/etc/os-release" | tr -d '"'
}

# seat_env — 会话环境变量与 systemd 会话属性必须落在 lightdm/X11/active。
seat_envs() {
    [ -n "${DISPLAY:-}" ] || { echo "DISPLAY unset"; return 1; }
    [ -n "${XDG_SESSION_ID:-}" ] || { echo "XDG_SESSION_ID unset"; return 1; }
}

seat_env() {
    seat_envs || return 1
    expect "$(session_prop Type)" x11 "session type" || return 1
    expect_prefix "$(session_prop Service)" lightdm "session service" ||
        return 1
    expect "$(session_prop Active)" yes "session active" || return 1
}

# seat_proc — 会话进程与 X 连接实况：两者缺一都无法证明桌面真的起来了。
seat_proc() {
    pgrep -f ukui-session >/dev/null || {
        echo "ukui-session not running"
        return 1
    }
    xdpyinfo >/dev/null 2>&1 || {
        echo "X11 unreachable: ${DISPLAY}"
        return 1
    }
}

# dbus_unit <总线名> — 返回声明该名字的 .service 文件。服务可由包安装到
# 系统目录，也可由本地配置覆盖，两处都查；名字不随文件名走（上游把
# org.freedesktop.Notifications 的声明放在 org.ukui.* 文件里），只能按
# Name= 反查。
dbus_find() {
    local unit

    for unit in "$1"/*.service; do
        [ -e "${unit}" ] || continue
        grep -qx "Name=$2" "${unit}" 2>/dev/null || continue
        printf '%s\n' "${unit}"
        return 0
    done
    return 1
}

dbus_unit() {
    local dir

    for dir in "${SYSROOT}/usr/share/dbus-1/services" \
        "${SYSROOT}/etc/dbus-1/session.d"; do
        [ -d "${dir}" ] || continue
        dbus_find "${dir}" "$1" && return 0
    done
    return 1
}

# base_dbus <comm> <总线名> — 惰性服务可激活：进程在位即成立；不在位时以
# 服务声明与其 Exec 可执行证明总线能把它拉起来。通知守护进程没有 autostart，
# 只在第一条通知到来时由总线启动，空闲会话里要求它常驻是在判上游设计错。
dbus_exec() {
    case "$1" in
    /*) [ -x "${SYSROOT}$1" ] ;;
    *) command -v "$1" >/dev/null 2>&1 ;;
    esac
}

base_dbus() {
    local unit exec

    pgrep -x "$1" >/dev/null 2>&1 && return 0
    unit=$(dbus_unit "$2") || {
        echo "dbus service not declared: $2"
        return 1
    }
    exec=$(sed -n 's/^Exec=//p' "${unit}" | head -n 1)
    exec=${exec%% *}
    [ -n "${exec}" ] || {
        echo "dbus service has no Exec: ${unit}"
        return 1
    }
    dbus_exec "${exec}" || {
        echo "dbus service exec missing: ${exec}"
        return 1
    }
}

# base_diag — 缺项现场。缺的不是「进程没起」这件事，而是它为何没起：
# 会话自述的桌面名决定 OnlyShowIn 条目是否被 autostart 采纳，同族进程是否
# 在位决定是单点缺项还是整批未起。等待窗口与诊断同源，避免两处各说各话。
base_diag() {
    printf 'XDG_CURRENT_DESKTOP=%s\n' "${XDG_CURRENT_DESKTOP:-unset}"
    printf 'session procs:'
    ps -eo comm= 2>/dev/null | sort -u | grep -E '^(ukui|kylin|sni)' |
        tr '\n' ' ' | sed 's/ $//'
    printf '\n'
    auto_diag
    printf 'power supply: %s\n' \
        "$(ls "${SYSROOT}/sys/class/power_supply" 2>/dev/null | tr '\n' ' ')"
}

# auto_diag — autostart 里声明了、进程却不在位的那几条。基线读到的是内核
# 截断到 15 字节的进程名，缺项时无法回溯是哪条 .desktop 没有生效；按清单
# 反查一次，把「声明与实况」对不上的一次列全，也顺带暴露启动即退的条目。
auto_diag() {
    local f exec name

    printf 'autostart idle:'
    for f in "${SYSROOT}/etc/xdg/autostart/"*.desktop; do
        [ -r "${f}" ] || continue
        exec=$(sed -n 's/^Exec=//p' "${f}" | head -n 1)
        exec=${exec%% *}
        [ -n "${exec}" ] || continue
        name=${exec##*/}
        pgrep -x "${name:0:15}" >/dev/null 2>&1 && continue
        printf ' %s' "${name}"
    done
    printf '\n'
}

# base_gated <判据> — 该条是否因硬件缺席而免判。门控条件与被门控子系统
# 自己的启动条件同源：机器上没有这个硬件时，进程不在位不是缺项。
base_gated() {
    case "$1" in
    gate:*) [ ! -e "${SYSROOT}${1#gate:}" ] ;;
    *) return 1 ;;
    esac
}

# base_item <comm> <判据> — 单条基线判据，0 表示成立（含硬件门控）。
base_item() {
    local name="$1" kind="${2:-}"

    base_gated "${kind}" && return 0
    case "${kind}" in
    dbus:*) base_dbus "${name}" "${kind#dbus:}" ;;
    *) pgrep -x "${name}" >/dev/null 2>&1 ;;
    esac
}

# base_scan — 一轮比对，结果写入 BASE_OK / BASE_MISS / BASE_GATED。
base_scan() {
    local name kind

    BASE_OK=0 BASE_MISS="" BASE_GATED=""
    while read -r name kind; do
        case "${name}" in '' | '#'*) continue ;; esac
        if base_item "${name}" "${kind:-}"; then
            if base_gated "${kind:-}"; then
                BASE_GATED="${BASE_GATED} ${name}"
            else
                BASE_OK=$((BASE_OK + 1))
            fi
        else
            BASE_MISS="${BASE_MISS} ${name}"
        fi
    done <"${BASE_FILE}"
}

# base_report <等待秒数> — 结论与缺项现场。
base_report() {
    if [ -n "${BASE_MISS}" ]; then
        echo "session components missing:${BASE_MISS}"
        echo "session base wait: $1s"
        base_diag
        return 1
    fi
    printf 'session baseline: %s components ok' "${BASE_OK}"
    [ -z "${BASE_GATED}" ] || printf ', gated:%s' "${BASE_GATED}"
    [ "$1" -eq 0 ] || printf ' (converged in %ss)' "$1"
    printf '\n'
}

# base_check — 会话组件逐项在位。名单只有一份（session-baseline.txt），
# 桌面状态面板与验收编排读同一份；这里只做比对，不另存期望值。
# 等待窗口内逐轮重判：本脚本与组件同由 autostart 并发拉起，单点快照会把
# 「晚到」判成「缺失」，而缺项点名必须只在真的缺时出现。
base_check() {
    local waited=0

    [ -r "${BASE_FILE}" ] || {
        echo "baseline missing: ${BASE_FILE}"
        return 1
    }
    while :; do
        base_scan
        [ -z "${BASE_MISS}" ] && break
        [ "${waited}" -ge "${BASE_WAIT}" ] && break
        sleep 1
        waited=$((waited + 1))
    done
    base_report "${waited}"
}

# T1: UKUI X11 会话（lightdm 会话 + 会话进程 + 组件基线 + X server + 驱动标记）
t1_tools() {
    need loginctl || return $?
    need pgrep || return $?
    need xdpyinfo || return $?
}

t1_x11() {
    t1_tools || return $?
    seat_env || return 1
    seat_proc || return 1
    base_check || return 1
    seat_marker
}

ime_engine() { # ime_engine — 打印 ibus 全局引擎名，总线不可达时返回非零
    timeout 8 ibus engine 2>/dev/null
}

# ime_diag — 失败现场：守护进程实例（含 cmdline）、本会话拿到的总线地址、
# 引擎报错、引擎清单与 preload 配置。五项分开取证，才能区分「没起」「起在
# 别的总线上」「起了但引擎没注册」与「引擎已注册但全局为空」。
ime_diag() {
    local procs addr err engines pinyin

    procs="$(pgrep -a -x ibus-daemon 2>/dev/null | tr '\n' ';')"
    printf 'ibus-daemon: %s\n' "${procs:-none}"
    addr="${DBUS_SESSION_BUS_ADDRESS:-}"
    printf 'dbus-addr: %s\n' "${addr:-unset}"
    err="$(timeout 5 ibus engine 2>&1 | tr '\n' ';')"
    printf 'engine-err: %s\n' "${err:-none}"
    engines="$(timeout 5 ibus list-engine 2>&1 | head -n 3 | tr '\n' ';')"
    printf 'engine-list: %s\n' "${engines:-none}"
    pinyin="$(timeout 5 ibus list-engine 2>&1 | grep -i libpinyin |
        head -n 2 | tr '\n' ';')"
    printf 'engine-pinyin: %s\n' "${pinyin:-none}"
    printf 'preload: %s\n' "$(timeout 5 gsettings get \
        org.freedesktop.ibus.general preload-engines 2>&1 | head -n 1)"
}

# ime_ready — 守护进程在跑、引擎可达且非空；任一不成立打现场并判负。
# 两段共用一个按秒计的窗口：守护进程晚到时，引擎段只用剩余预算。
ime_ready() {
    local start="${SECONDS}" left

    until pgrep -x ibus-daemon >/dev/null 2>&1; do
        [ $((SECONDS - start)) -ge "${IME_WAIT}" ] && break
        sleep 1
    done
    pgrep -x ibus-daemon >/dev/null 2>&1 || {
        echo "ibus-daemon not running"
        ime_diag
        return 1
    }
    left=$((IME_WAIT - (SECONDS - start)))
    [ "${left}" -lt 0 ] && left=0
    retry "${left}" ime_engine || {
        echo "ibus engine unavailable"
        ime_diag
        return 1
    }
    [ -n "$(ime_engine)" ] || {
        echo "ibus engine: empty"
        ime_diag
        return 1
    }
}

# ime_env — 会话输入法三变量必须都指向 ibus
ime_env() {
    expect "${GTK_IM_MODULE:-}" ibus "GTK_IM_MODULE" || return 1
    expect "${QT_IM_MODULE:-}" ibus "QT_IM_MODULE" || return 1
    expect "${XMODIFIERS:-}" "@im=ibus" "XMODIFIERS" || return 1
}

# T2: 输入法（ibus 守护进程、引擎可达与会话变量）
t2_ime() {
    need pgrep || return $?
    command -v ibus >/dev/null 2>&1 || {
        echo "ibus not installed"
        return 1
    }
    ime_ready || return 1
    ime_env
}

# T3: 音频栈（PulseAudio 客户端握手）
t3_audio() {
    command -v pactl >/dev/null 2>&1 || {
        echo "pactl not installed"
        return 1
    }
    retry "${START_WAIT}" pactl info || {
        echo "PulseAudio unreachable"
        return 1
    }
}

# T4: 桌面隔离 slice（会话归属与资源参数）
#
# CPUWeight 有两个合法取值：单元钉住的基线 50，与 coexist 在 CPU 争用下写
# 入的运行时提升 200（X-05）。这里断言的是「运行时只出现这两个值」——把
# 200 判负，等于让高负载下正确的保护行为变成开机失败。
# slice_cpu — 运行时 CPUWeight 只接受基线 50 与共存提升 200 两个取值（X-05）。
slice_cpu() {
    local weight
    weight="$(slice_prop CPUWeight)"
    case "${weight}" in
    50 | 200) ;;
    *)
        echo "slice CPUWeight: ${weight:-unknown} (want 50 or 200)"
        return 1
        ;;
    esac
}

# slice_tasks — TasksMax 必须是有限值，infinity 等于隔离没有上限。
slice_tasks() {
    local tasks
    tasks="$(slice_prop TasksMax)"
    case "${tasks:-}" in
    "" | infinity)
        echo "slice TasksMax: ${tasks:-unknown}"
        return 1
        ;;
    esac
}

slice_state() {
    expect "$(systemctl show "user@${UID}.service" -p Slice --value 2>/dev/null)" \
        airymax-desktop.slice "user@ service slice" || return 1
    expect "$(systemctl is-active airymax-desktop.slice 2>/dev/null)" \
        active "slice state"
}

t4_slice() {
    need systemctl || return $?
    slice_state || return 1
    slice_cpu || return 1
    expect "$(slice_prop IOWeight)" 50 "slice IOWeight" || return 1
    slice_tasks
}

# T5: 内置壁纸（默认背景、集合大小与图像内容）
t5_hash() {
    local sum

    sum="$(sha256sum "${SYSROOT}${WALLPAPER}" 2>&1)" || {
        echo "wallpaper unreadable: ${WALLPAPER}"
        return 1
    }
    expect "${sum%% *}" "${PAPER_SHA}" "wallpaper sha256"
}

t5_wallpaper() {
    command -v gsettings >/dev/null 2>&1 || {
        echo "gsettings not installed"
        return 1
    }
    local path have
    # 判的是「发行物给的默认背景」，不是「这台机器当前用的背景」。用户改
    # 壁纸会写进自己的 dconf 库，用默认后端读出来的是他的选择——那是合法
    # 行为，拿它判失败等于把门禁挂在用户偏好上。memory 后端跳过用户库，
    # 只取 gschemas.compiled 里的默认值，也就是 override 编译后的结果；
    # override 没生效时这里读到的仍是 schema 原值，门禁照样红。
    path="$(GSETTINGS_BACKEND=memory gsettings get org.mate.background picture-filename 2>&1)" || {
        echo "org.mate.background picture-filename: ${path:-unavailable}"
        return 1
    }
    expect "${path//\'/}" "${WALLPAPER}" "default picture-filename" || return 1
    # 集合多一件说明上游壁纸包漏进镜像，少一件说明注册表指向了不存在的
    # 文件；两种情况都只在桌面会话里表现为空背景，故按目录事实计数。
    # 目录与图像按 SYSROOT 取根：schema 里记的是安装路径，单测的沙箱视图
    # 在别处，两者只在真机上重合。
    have=$(find "${SYSROOT}${PAPER_DIR}" -maxdepth 1 -type f -name '*.jpg' \
        2>/dev/null | wc -l)
    expect "$((have))" "${PAPER_COUNT}" "wallpaper set size" || return 1
    t5_hash
}

# T6: 内核归属（运行内核、/boot 三件套、配置与模块签名）
t6_kernel_id() {
    local rel

    rel="$(uname -r)"
    t6_rel "${rel}" || return 1
    t6_boot "${rel}" || return 1
    t6_sig "${rel}" || return 1
    t6_taint
}

# 发行版内核带 -alk 本地版本后缀，这是「跑的是不是自己的内核」最便宜的
# 判别。上游 openEuler 内核为 6.6.0-*.oe*，不会被误判为通过。
t6_rel() {
    local rel="$1"

    case "${rel}" in
    *-alk | *-alk.*) return 0 ;;
    esac
    echo "uname -r: ${rel} (want *-alk)"
    return 1
}

# 三件套缺一不可：镜像里的内核与配置必须成对出现，配置里两处声明决定
# 这个内核是不是产品内核，System.map 则证明符号表也跟着来了。
boot_files() {
    local rel="$1" f

    for f in "${SYSROOT}/boot/vmlinuz-${rel}" \
        "${SYSROOT}/boot/config-${rel}" \
        "${SYSROOT}/boot/System.map-${rel}"; do
        [ -s "${f}" ] || {
            echo "${f} missing"
            return 1
        }
    done
}

t6_boot() {
    local rel="$1"
    local cfg="${SYSROOT}/boot/config-${rel}"

    boot_files "${rel}" || return 1
    grep -q '^CONFIG_LOCALVERSION="-alk' "${cfg}" || {
        echo "config-${rel}: LOCALVERSION mismatch"
        return 1
    }
    grep -qx 'CONFIG_SECURITY_AIRY=y' "${cfg}" || {
        echo "config-${rel}: CONFIG_SECURITY_AIRY not set"
        return 1
    }
    grep -q ' start_kernel$' "${SYSROOT}/boot/System.map-${rel}" || {
        echo "System.map-${rel}: start_kernel absent"
        return 1
    }
}

# 模块签名是追加在 .ko 尾部的 PKCS#7 + 12 字节 module_signature + 28
# 字节魔数，不是 ELF 段；0.0.3-6 及更早按 .module_sig 段判签，对真实模块
# 恒为假。全量比对尾部魔数：漏签的模块一被加载，内核就带上 8192
# （TAINT_UNSIGNED_MODULE），打开 SIG_FORCE 后则直接被拒载。
# 魔数按字节比对：命令替换会剥掉魔数之前的 NUL 填充并静默改判，
# 且每个未签模块都会往 TAP 诊断里刷一行 shell 警告。
# 魔数含结尾换行共 28 字节；按字节比对时不能丢那一字节，否则一次
# 换行差异就被判成漏签。常规路径一次批量取尾（每文件恰 28 字节，
# 拼接后按块比对），aarch64 TCG 上逐模块起进程会把全局预算吃满，
# 只留下无卡点的 "smoke timeout"；仅当比对不一致时回到逐模块路径
# 输出缺失清单，失败必须指名道姓。
t6_sig() {
    local rel="$1" dir total sig hex want

    dir="${SYSROOT}/usr/lib/modules/${rel}"
    sig="$(printf '%s\n' '~Module signature appended~' | od -An -tx1 | tr -d ' \n')"
    total="$(find "${dir}" -name '*.ko' -print0 2>/dev/null |
        tr -cd '\0' | wc -c)"
    [ "${total}" -gt 0 ] || {
        echo "no module under /usr/lib/modules/${rel}"
        return 1
    }
    hex="$(find "${dir}" -name '*.ko' -exec tail -q -c 28 {} + 2>/dev/null |
        od -An -tx1 | tr -d ' \n')"
    want="$(awk -v s="${sig}" -v n="${total}" \
        'BEGIN { while (n-- > 0) printf "%s", s }')"
    [ "${hex}" = "${want}" ] && return 0
    t6_sig_bad "${dir}" "${total}"
}

t6_sig_bad() {
    local dir="$1" total="$2" ko bad=0 sig tailhex

    sig="$(printf '%s\n' '~Module signature appended~' | od -An -tx1 | tr -d ' \n')"
    while IFS= read -r -d '' ko; do
        tailhex="$(tail -c 28 "${ko}" 2>/dev/null | od -An -tx1 | tr -d ' \n')"
        [ "${tailhex}" = "${sig}" ] && continue
        printf 'unsigned module: %s\n' "${ko}"
        bad=$((bad + 1))
    done < <(find "${dir}" -name '*.ko' -print0 2>/dev/null)
    echo "${bad}/${total} modules unsigned"
    return 1
}

# 污点位 8192 只有「加载过未签名模块」会置起来，因此它是签名判据的旁证：
# 模块文件齐签但位已置，说明这台机器上跑的内核被别处的模块污染过。
t6_taint() {
    local taint

    taint="$(cat "${SYSROOT}/proc/sys/kernel/tainted" 2>/dev/null)" || {
        echo "tainted unreadable: ${SYSROOT}/proc/sys/kernel/tainted"
        return 1
    }
    case "${taint}" in
    ''|*[!0-9]*)
        echo "tainted: not a decimal integer (${taint})"
        return 1
        ;;
    esac
    [ $((taint & 8192)) -eq 0 ] || {
        echo "kernel tainted by unsigned module (tainted=${taint})"
        return 1
    }
}

# T7: LSM 注册表（同名模块只能登记一次）
t7_lsm_registry() {
    local list seen
    list="$(cat "${SYSROOT}/sys/kernel/security/lsm" 2>&1)" || {
        echo "lsm registry unreadable: ${list}"
        return 1
    }
    # security_add_hooks() 顺带把模块名写进这张表，而 lsm_append() 只与
    # 末尾名字去重。补充钩子若在 late_initcall 里以同名二次注册，"airy"
    # 就会出现两次：这不是两个模块，而是同一个模块被登记了两遍。
    seen="$(printf '%s\n' "${list}" | tr ',' '\n' | grep -cx 'airy')"
    [ "${seen}" -eq 1 ] || {
        echo "airy registered ${seen} time(s): ${list}"
        return 1
    }
    # airy_lockdown 是独立命名的一层（只挂 locked_down），随产品内核交付。
    printf '%s\n' "${list}" | tr ',' '\n' | grep -qx 'airy_lockdown' || {
        echo "airy_lockdown absent: ${list}"
        return 1
    }
}

# T8: 主机名（三处读取必须同值：静态文件、内核名、hostnamectl 静态字段；
# 0.0.3 靠 sysctl.d 在内核层回写，任一环脱钩都会让现场看到两个名字）
t8_probe() {
    local kern stat

    kern=$(hostname) || {
        echo "hostname probe failed"
        return 1
    }
    expect "${kern}" "${HOSTNAME_WANT}" "kernel hostname" || return 1
    stat=$(hostnamectl --static) || {
        echo "hostnamectl probe failed"
        return 1
    }
    expect "${stat}" "${HOSTNAME_WANT}" "static hostname" || return 1
}

t8_hostname() {
    local file="${SYSROOT}/etc/hostname" name
    [ -r "${file}" ] || {
        echo "${file} unreadable"
        return 1
    }
    name=$(cat "${file}")
    expect "${name}" "${HOSTNAME_WANT}" "hostname" || return 1
    t8_probe
}

# 品牌短名通道只接受可打印 ASCII：它同时是引导菜单条目名、ISO 卷标与
# NVRAM 的通道，非 ASCII 会让 GRUB 的 unicode.pf2 整段不显示。
t9_ascii_brand() {
    case "$1" in
    ''|*[!A-Za-z0-9._-]*) return 1 ;;
    esac
    return 0
}

# NAME 允许空格（「<brand> <flavor>」是常见写法），其余同短名。
t9_ascii_name() {
    case "$1" in
    ''|*[!A-Za-z0-9._\ -]*) return 1 ;;
    esac
    return 0
}

# VERSION_ID 必须是 X.Y.Z。
t9_ver() {
    case "$1" in
    [0-9]*.[0-9]*.[0-9]*) return 0 ;;
    esac
    echo "os-release VERSION_ID: ${1:-absent} (want X.Y.Z)"
    return 1
}

# 两层展示名的可执行不变式：PRETTY_NAME 必须逐字等于「<ASCII 短名> <版本
# 号>」。逐字断言品牌串会把某一版的命名写死在探针里，命名调整即整条判定
# 失效；断言不变式既锁住格式又随 os-release 一起演进。
t9_pretty() {
    local pretty="$1" dist="$2" ver="$3"

    if ! t9_ascii_brand "${dist}"; then
        echo "os-release PRETTY_NAME: ${pretty:-absent} (want '<brand> <version>')"
        return 1
    fi
    expect "${dist} ${ver}" "${pretty}" "os-release PRETTY_NAME"
}

# NAME 与 PRETTY_NAME 同一通道：openEuler 的 /etc/grub.d/10_linux 把 NAME
# 原样写进引导菜单标题，而 GRUB 只加载不含 CJK 字形的 unicode.pf2，非
# ASCII 会整段不显示。故 NAME 必须是 ASCII 且以同一短名起头——底座名
# （openEuler）在此判失败。
t9_name() {
    local name="$1" dist="$2"

    if ! t9_ascii_name "${name}"; then
        echo "os-release NAME: ${name:-absent} (want ASCII '<brand>...')"
        return 1
    fi
    expect_prefix "${name}" "${dist}" "os-release NAME"
}

# t9_brand_fmt：版本号、两层展示名与登录前品牌面（/etc/issue 首行）。
t9_brand_fmt() {
    local ver pretty dist name

    ver="$(os_rel VERSION_ID)"
    t9_ver "${ver}" || return 1
    pretty="$(os_rel PRETTY_NAME)"
    dist="${pretty%% *}"
    t9_pretty "${pretty}" "${dist}" "${ver}" || return 1
    name="$(os_rel NAME)"
    t9_name "${name}" "${dist}" || return 1
    # 登录前的品牌面与 os-release 同一事实源：/etc/issue 首行逐字等于
    # PRETTY_NAME。文件缺失时 sed 给出空串，由 expect 报出差异。
    expect "$(sed -n 1p "${SYSROOT}/etc/issue")" "${pretty}" "issue 首行"
}

# T9: 品牌（os-release 是发行版身份的唯一载体，桌面与会话代理都读它）
t9_brand() {
    local file="${SYSROOT}/etc/os-release"

    [ -r "${file}" ] || {
        echo "${file} unreadable"
        return 1
    }
    expect "$(os_rel ID)" airymaxos "os-release ID" || return 1
    expect "$(os_rel VERSION_CODENAME)" openairymax "os-release codename" ||
        return 1
    t9_brand_fmt
}

# T10: 分辨率（会话输出必须处于策略模式，策略单点在 display_mode.sh）
t10_display() {
    local script="${SYSROOT}/usr/lib/airymaxos/desktop/display_mode.sh"
    local out rc
    need xrandr || return $?
    [ -x "${script}" ] || {
        echo "${script} not installed"
        return 1
    }
    # 会话内的收敛是并发的有界过程（xinitrc.d 钩子 + autostart 守护），本
    # 探测同样等待到同一个上界再判定，避免把「尚未收敛」误判成「策略失效」。
    if retry "${START_WAIT}" "${script}" --check; then
        # 通过不等于自适应生效：唯一模式的输出由驱动固定成单一模式，策略
        # 无从切换。--report 把每个输出的结论（policy / single-mode / drift）
        # 摊平进 TAP，验收才能区分「策略选对了」与「硬件只给一个模式」。
        # 后端自述与 DRM 卡数同属一件事的上游：同为单模式时，fbdev 与
        # modesetting 的运行期语义完全不同（前者没有 RandR 输出），桌面组件
        # 崩不崩、崩在哪一层只能靠这两项区分，故一并在本行给出。
        printf 'report=%s xserver=%s drm=%s\n' \
            "$("${script}" --report 2>&1 | tr '\n' ';')" \
            "$(seat_state)" "$(drm_cards)"
        return 0
    fi
    out=$("${script}" --check 2>&1)
    rc=$?
    # 诊断压成一行：TAP 只有首行带 "#   " 前缀，多行会被判定器丢掉。
    # 偏差与完整拓扑由 --check 自带；journal 补策略自身的切换结果，guard
    # 计数回答「守护进程是否还在窗口内」——三者合起来才能区分「选错」、
    # 「切不动」与「根本没人在守」。
    printf '%s | guard=%s log=%s\n' \
        "$(printf '%s' "${out}" | tr '\n' ';')" \
        "$(pgrep -fc 'display_mode\.sh --guard' 2>/dev/null || echo 0)" \
        "$(journalctl -t airymaxos-display -n 6 --no-pager -o short-iso \
            2>/dev/null | tr '\n' ';')"
    return "${rc}"
}

# ESP 以 fstab 的 umask=077 挂载为 drwx------ root root：交付账户读不到目录
# 项，`[ -f ]` 随之以 EACCES 静默为假，把权限问题报成「文件缺失」。探测因此
# 先看父目录是否可读，读不到就经 sudo -n 复核（T12 已证该路径可用）。
esp_ok() { # esp_ok <绝对路径> — 存在且非空
    if [ -r "$(dirname "$1")" ]; then
        [ -s "$1" ]
        return
    fi
    sudo -n test -s "$1" 2>/dev/null
}

# ESP 品牌目录对交付账户的可达方式，是 T11 归因的关键：readable 说明文件
# 真缺，sudo 说明只是权限，denied 说明连提权都不可用。
esp_state() {
    local dir="${SYSROOT}/boot/efi/EFI/airymaxos"
    [ -r "${dir}" ] && {
        printf 'readable'
        return 0
    }
    if sudo -n test -r "${dir}" 2>/dev/null; then
        printf 'sudo'
        return 0
    fi
    printf 'denied'
}

# 只读复核时 NVRAM 属于宿主，BootCurrent 无意义；在线时它与 BootOrder 首位
# 合起来才能区分「条目没置顶」与「置顶了但固件没选它」。
t11_boot() {
    [ -n "${SYSROOT}" ] && return 0
    efibootmgr 2>/dev/null | sed -n 's/^BootCurrent: *//p' | tr -d ' \n'
}

# T11 失败时的单行事实。TAP 只保留 probe 输出的第一行，诊断必须压成一行；
# 状态文件区分「没做」与「做了但没留痕」，品牌日志末行给出直接原因，esp
# 给出探测方式的归因，boot 给出固件实际选中的条目。
t11_facts() {
    local st="${SYSROOT}/var/lib/airymaxos/efi-brand"
    local lg="${SYSROOT}/var/log/airymax/efi-brand.log"
    local s=absent l=- b
    [ -s "${st}" ] && s=ok
    [ -s "${lg}" ] && l=$(tail -n 1 "${lg}" | tr -s '[:space:]' ' ' |
        cut -c1-96)
    b=$(t11_boot)
    printf ' state=%s log=%s esp=%s boot=%s' "${s}" "${l}" "$(esp_state)" \
        "${b:--}"
}

# t11_loader <品牌目录> —— 从实际落盘的 shim 名派生配对件与回退 CSV，结论
# 写进 tl_shim 与 tl_grub、tl_csv。固件按自身架构取回退文件，shim 也只从
# 自身目录取同后缀的二级加载器：x86_64 是 shimx64.efi/grubx64.efi/BOOTX64.CSV，
# aarch64 是 shimaa64.efi/grubaa64.efi/BOOTAA64.CSV。名字随架构变，判据不
# 维护架构表——与安装期 efi_brand.sh 同一口径。写死 x86 名字会把每个非 x86
# 交付判负（run 44883012580 的 aarch64 两腿：品牌状态与 NVRAM 条目都在，
# 只是文件名不同）。
t11_loader() {
    local -a shims=()
    local sfx name

    if [ -r "$1" ]; then
        shopt -s nullglob
        shims=("$1"/shim*.efi)
        shopt -u nullglob
    else
        # ESP 目录按 umask=077 挂载为 root 独占，交付账户列不出内容，glob
        # 恒为空；此时经 sudo -n 取同一集合，判定口径仍是「有且仅有一套
        # shim」（run 44911662647 三条 UEFI 腿即因 glob 不可读而误判）。
        while IFS= read -r name; do
            shims+=("$1/${name}")
        done < <(sudo -n ls -1 "$1" 2>/dev/null |
            sed -n '/^shim[[:alnum:]]*\.efi$/p')
    fi
    [ "${#shims[@]}" -eq 1 ] || return 1
    tl_shim=${shims[0]##*/}
    sfx=${tl_shim#shim}
    sfx=${sfx%.efi}
    [ -n "${sfx}" ] || return 1
    tl_grub="grub${sfx}.efi"
    tl_csv="BOOT$(printf '%s' "${sfx}" | tr '[:lower:]' '[:upper:]').CSV"
}

# T11: EFI 品牌（安装期品牌化把 NVRAM 首选项换成 AirymaxOS，ESP 内是一整套
# 已签名二级加载器；shim 只从自身目录取同后缀的 grub，缺一即不可引导）
# 校验 ESP 内二级加载器三件与品牌状态，只读不改 NVRAM。
t11_files() {
    local esp="$1" f

    t11_loader "${esp}" || {
        echo "${esp}/shim*.efi set is empty or ambiguous$(t11_facts)"
        return 1
    }
    for f in "${tl_shim}" "${tl_grub}" "${tl_csv}"; do
        esp_ok "${esp}/${f}" && continue
        echo "${esp}/${f} missing$(t11_facts)"
        return 1
    done
    esp_ok "${SYSROOT}/var/lib/airymaxos/efi-brand" || {
        echo "efi-brand state missing$(t11_facts)"
        return 1
    }
}

# 校验 NVRAM 的 BootOrder 首项指向 AirymaxOS。
t11_order() {
    local out first

    need efibootmgr || return $?
    out=$(efibootmgr 2>/dev/null) || {
        echo "efibootmgr failed$(t11_facts)"
        return 1
    }
    first=$(printf '%s\n' "${out}" | sed -n 's/^BootOrder: *//p' |
        cut -d, -f1)
    printf '%s\n' "${out}" | grep -q "^Boot${first}\* AirymaxOS" || {
        echo "BootOrder head=${first}: $(printf '%s\n' "${out}" |
            grep "^Boot${first}")$(t11_facts)"
        return 1
    }
}

t11_efi_brand() {
    local esp="${SYSROOT}/boot/efi/EFI/airymaxos"

    if [ ! -d "${SYSROOT}/sys/firmware/efi" ]; then
        echo "non-EFI target: no NVRAM entry to brand"
        return 0
    fi
    t11_files "${esp}" || return 1
    # 只读复核时 NVRAM 属于宿主而非被测系统，到此为止。
    [ -n "${SYSROOT}" ] && return 0
    t11_order
}

# T12: 免密提权（amuser 交付为空口令，而空口令在 sudo 的 PAM 栈里不是可用
# 的交互凭据；缺了 NOPASSWD，装机后没有任何非交互提权路径，从桌面上却看不出
# 异常。这里直接以交付账户身份试一次，不读配置文件）
nopw_offline() {
    local f="$1"

    [ -f "${f}" ] || {
        echo "${f} missing"
        return 1
    }
    grep -qxF 'amuser ALL=(ALL) NOPASSWD: ALL' "${f}" || {
        echo "policy line absent in ${f}"
        return 1
    }
    echo "policy file ok (offline check)"
}

t12_nopw() {
    local f="${SYSROOT}/etc/sudoers.d/90-airymax"

    if [ -n "${SYSROOT}" ]; then
        nopw_offline "${f}"
        return $?
    fi
    need sudo || return $?
    sudo -n true 2>&1 || {
        echo "sudo -n refused: policy not in effect"
        return 1
    }
    echo "sudo -n ok without password"
}

# T13: 免密桌面（空口令账户一旦被空闲锁屏拦住，解锁框就成了口令墙：锁屏挡
# 不住任何人，只把「开机即桌面」变成「每五分钟输一次口令」。策略以 dconf
# 系统库交付，键文件在位但未 dconf update 时不会生效，所以这里必须读实际
# 键值，而不是看文件是否存在）
#
# 空闲激活与睡眠锁定是另外两个独立入口：285H 实测只关前两个键时，空闲 5
# 分钟仍会拉起 ukui-screensaver-dialog 盖住桌面，合盖唤醒则停在锁屏问句。
# 四个键必须在镜像上同时为 false，缺一即复发。键名只在此登记一次，离线与
# 在线两条腿都从这里取，避免一处加键、另一处漏检。
T13_KEYS=(idle-lock-enabled lock-enabled idle-activation-enabled \
    sleep-activation-enabled)

# t13_file <键文件> — 离线腿：镜像上的 dconf 键文件必须逐键为 false。
t13_file() {
    local f="$1" key
    [ -f "${f}" ] || {
        echo "${f} missing"
        return 1
    }
    for key in "${T13_KEYS[@]}"; do
        grep -qxF "${key}=false" "${f}" || {
            echo "${key} not disabled in ${f}"
            return 1
        }
    done
}

# t13_live — 在线腿：读运行中 dconf 的实际键值，再核对免密登录组。
t13_live() {
    local key
    need dconf || return $?
    for key in "${T13_KEYS[@]}"; do
        expect "$(dconf read "/org/ukui/screensaver/${key}" 2>&1)" false \
            "${key}" || return 1
    done
    id -nG amuser 2>/dev/null | tr ' ' '\n' | grep -qxF nopasswdlogin || {
        echo "amuser not in nopasswdlogin"
        return 1
    }
}

t13_nopw_desk() {
    if [ -n "${SYSROOT}" ]; then
        t13_file "${SYSROOT}/etc/dconf/db/local.d/00-airymax-screensaver" ||
            return 1
        echo "screensaver policy ok (offline check)"
        return 0
    fi
    t13_live
}

# T14: 运行期软件源（安装期的仓库闭包写在 kickstart 里，装完之后 dnf 只认
# /etc/yum.repos.d：地址若带 $releasever，dnf 会把它展开成产品版本而不是基底
# 版本，路径不存在，系统装完就再没有可用的源。冷启动腿没有网络，镜像可达性
# 已由安装腿的 url 行证明，这里只断结构：有启用段、地址是基底镜像的绝对形式
# 而不是版本变量、各段落在同一台镜像上）
repo_rows() { # repo_rows <repo 文件> — 每个 baseurl 一行：段 <TAB> 启用 <TAB> 主址
    # 键次序在 ini 里无约束（enabled 通常写在 baseurl 之后），因此先按段收集，
    # 到 END 再按出现次序输出；缺 enabled 的段按 dnf 缺省为启用。
    awk '
        /^[[:space:]]*\[/ {
            sec = $0
            gsub(/[][[:space:]]/, "", sec)
            order[++n] = sec
            next
        }
        /^[[:space:]]*enabled[[:space:]]*=/ {
            sub(/^[^=]*=[[:space:]]*/, "")
            en[sec] = $0
            next
        }
        /^[[:space:]]*baseurl[[:space:]]*=/ {
            sub(/^[^=]*=[[:space:]]*/, "")
            split($0, url, /[[:space:]]+/)
            if (!(sec in addr))
                addr[sec] = url[1]
        }
        END {
            for (i = 1; i <= n; i++) {
                s = order[i]
                if (s in addr)
                    print s "\t" (s in en ? en[s] : 1) "\t" addr[s]
            }
        }
    ' "$1"
}

# 启用段的 baseurl 必须是 https 的 openEuler 镜像目录：别的写法要么指向
# 安装时的版本目录，要么根本取不到包。
repo_url_ok() {
    case "$1" in
    https://*/openEuler-[0-9]*/*) return 0 ;;
    esac
    return 1
}

repo_host() {
    local host="${1#https://}"

    printf '%s\n' "${host%%/*}"
}

# 逐段核对启用项：baseurl 合规、所有段同源，末行给出汇总。诊断直接写
# stdout，与判定行同通道，TAP 里能就地看到是哪一段出的问题。
t14_host() {
    local sec="$1" host="$2" want="$3"

    if [ -z "${want}" ]; then
        return 0
    fi
    if [ "${host}" = "${want}" ]; then
        return 0
    fi
    printf 'section %s host: %s (want %s)\n' "${sec}" "${host}" "${want}"
    return 1
}

t14_row() {
    local sec="$1" url="$2" host

    if ! repo_url_ok "${url}"; then
        printf 'section %s baseurl: %s\n' "${sec}" "${url:--}"
        return 1
    fi
    host="$(repo_host "${url}")"
    t14_host "${sec}" "${host}" "${T14_HOST}" || return 1
    T14_HOST="${T14_HOST:-${host}}"
}

t14_rows() {
    local file="$1" rows="$2" sec en url use=0

    T14_HOST=""
    while IFS=$'\t' read -r sec en url; do
        [ "${en}" = 1 ] || continue
        use=$((use + 1))
        t14_row "${sec}" "${url}" || return 1
    done <<<"${rows}"
    [ "${use}" -gt 0 ] || {
        echo "no enabled section in ${file}"
        return 1
    }
    printf '%s enabled section(s) on %s\n' "${use}" "${T14_HOST}"
}

t14_repos() {
    local file="${SYSROOT}/etc/yum.repos.d/airymaxos.repo" rows
    [ -r "${file}" ] || {
        echo "${file} unreadable"
        return 1
    }
    grep -qF '$releasever' "${file}" && {
        echo "${file}: \$releasever does not name the base release"
        return 1
    }
    rows="$(repo_rows "${file}")" || {
        echo "${file}: unparsable"
        return 1
    }
    t14_rows "${file}" "${rows}"
}

# T15 启动参数：bootloader --append 只进安装器写的那份 grub.cfg，
# /etc/default/grub 才是此后每次 grub2-mkconfig 的输入。缺参数的表现是
# 「装完有启动画面、升级一次又逐行滚日志」，所以在默认文件上判定；同时
# 断言 os-prober 已关闭，否则同盘其他发行版的内核会并进本产品菜单。
#
# 期望按剖面不再分叉：0.0.4 起启动路径上没有 plymouth，两个剖面都要求
# plymouth.enable=0 与 loglevel=5，并把 rhgb/quiet 判为未收敛。桌面剖面过去
# 独有的 rhgb quiet 正是把启动信息藏起来的那条路径——285H 卡在 plymouth 的
# oneshot 单元上时，屏幕既没有进展也没有原因。
#
# 控制台顺序一并判定：/dev/console 落在命令行里最后一个 console= 上。
# 285H 现场的 "tty0 ttyS0" 让 VT 让位给串口，systemd-vconsole-setup 锁不住
# /dev/console，桌面就绪门禁每个启动周期失败——这条只在默认文件上才看得
# 出来，装完当天不重启不会暴露。
#
# cons_check <命令行> <来源> —— 控制台集合的判定只有这一处：默认文件与运行期
# 命令行必须是同一套，否则「装完当天正常、重启后失声」会被两个口径各自放过。
cons_case() {
    case " ${1} " in
    *" console=${2},115200 "*) return 0 ;;
    esac
    printf '%s lacks the serial console\n' "$3"
    return 1
}

cons_tail() {
    [ "${1##* }" = "console=tty0" ] || {
        printf '%s: primary console is %s, not tty0\n' "$2" "${1##* }"
        return 1
    }
    [ "$(printf '%s\n' "${1}" | wc -w)" -eq 2 ] || {
        printf '%s carries a foreign console\n' "$2"
        return 1
    }
}

cons_check() {
    local cons ser=ttyS0

    if [ "$(uname -m)" = aarch64 ]; then
        ser=ttyAMA0
    fi
    cons=$(printf '%s\n' "$1" | tr ' ' '\n' | grep '^console=' |
        tr '\n' ' ') || {
        printf '%s lacks console=\n' "$2"
        return 1
    }
    cons=${cons% }
    cons_case "${cons}" "${ser}" "$2" || return 1
    cons_tail "${cons}" "$2"
}

# t15_args_line <file> — GRUB_CMDLINE_LINUX 的值（去引号），多次赋值取首条。
t15_args_line() {
    sed -n 's/^GRUB_CMDLINE_LINUX="\(.*\)"$/\1/p' "$1" | head -n 1
}

# t15_has <line> <tok> — 命令行里是否有这个参数，前后以空格为界。
t15_has() {
    case " $1 " in
    *" $2 "*) return 0 ;;
    esac
    return 1
}

# t15_rules <file> <line> — 逐行日志口径：两个剖面都要 loglevel=5 与
# plymouth.enable=0，且旧画面参数 rhgb/quiet 必须摘掉。任何一处不合口径
# 都说明安装末期的 grub_args.sh 没跑到。
t15_rules() {
    local file="$1" line="$2" tok

    for tok in loglevel=5 plymouth.enable=0; do
        t15_has "${line}" "${tok}" && continue
        printf '%s: GRUB_CMDLINE_LINUX lacks %s\n' "${file}" "${tok}"
        return 1
    done
    for tok in rhgb quiet; do
        t15_has "${line}" "${tok}" || continue
        printf '%s: GRUB_CMDLINE_LINUX still carries %s\n' "${file}" "${tok}"
        return 1
    done
}

# t15_cfg_lines <file> — 与剖面无关的两行配置：关掉 os-prober，菜单停留
# 归一为 1 秒（285H 分段 3.78s 里 3s 在 loader 段，由 grub_args.sh 收敛）。
t15_cfg_lines() {
    local file="$1" want why

    while IFS='|' read -r want why; do
        grep -qxF "${want}" "${file}" || {
            printf '%s: %s\n' "${file}" "${why}"
            return 1
        }
    done <<'EOF'
GRUB_DISABLE_OS_PROBER=true|os-prober not disabled
GRUB_TIMEOUT=1|menu timeout not normalized
EOF
}

t15_post() {
    cons_check "$2" GRUB_CMDLINE_LINUX || return 1
    t15_brand_cfg || return 1
    t15_cfg_lines "$1" || return 1
}

t15_boot_args() {
    local file="${SYSROOT}/etc/default/grub" line

    [ -r "${file}" ] || {
        echo "${file} unreadable"
        return 1
    }
    line=$(t15_args_line "${file}")
    t15_rules "${file}" "${line}" || return 1
    t15_post "${file}" "${line}" || return 1
    printf 'args="%s"\n' "${line}"
}

# 引导期读的是品牌副本：EFI 下 grub 的 $prefix 取自被加载的 grubx64.efi
# 所在目录，NVRAM 指向 \EFI\airymaxos。生成件与副本不一致时，改参数与内核
# 升级在下一次重启都不生效（285H 取证，D-07）。生成件不在场即非 EFI 装机，
# 不判定。
t15_brand_cfg() {
    local gen="${SYSROOT}/boot/efi/EFI/openEuler/grub.cfg"
    local brand="${SYSROOT}/boot/efi/EFI/airymaxos/grub.cfg"
    [ -f "${gen}" ] || return 0
    [ -f "${brand}" ] || {
        echo "brand grub.cfg absent"
        return 1
    }
    cmp -s "${gen}" "${brand}" || {
        echo "brand grub.cfg differs from the generated one"
        return 1
    }
}

# T16 观测工具：airy-bench、airy-observe、airy-demo 与三个 obs CLI
# （airy-token/airy-mem/airy-perf）随发行包装进 /usr/bin。前三个是现场演示与
# 故障定位入口，obs CLI 对应验收条目 CA-066/072/074，装机后跑不起来等于没装。
# 这里只断言它们在装机系统内可直接执行：bench 与 demo 取 --check，observe 取
# --static --root（只读文件）。obs CLI 以空根触发缺快照路径——token/mem 期望
# 退出 3，perf 对不存在的报告期望退出 4；有 agent 时数值随负载变化，不进判定。
# 空根下三个 obs CLI 的缺快照断言：token/mem 得空集，perf 报退出码 4。
t16_obs_cli() {
    local tmp="$1"

    if ! want_out '[]' airy-token --root "${tmp}" top --json ||
        ! want_out '[]' airy-mem --root "${tmp}" top --json ||
        ! want_rc 4 airy-perf report --input "${tmp}/none.perf.data"; then
        rm -rf "${tmp}"
        return 1
    fi
    rm -rf "${tmp}"
}

t16_need_tools() {
    local tool

    for tool in airy-bench airy-observe airy-demo airy-token airy-mem airy-perf; do
        need "${tool}" || return 1
    done
}

t16_ready() {
    local out

    want_ok airy-bench --check || return 1
    want_ok airy-demo --check || return 1
    out=$(run_out airy-observe --static --root "${SYSROOT:-/}") || return 1
}

t16_checks() {
    local tmp

    t16_ready || return 1
    tmp=$(mktemp -d) || return 1
    # 内核按需创建 agents 子树，空根目录就是「还没有 Agent 上报」：入口必须
    # 返回空集而不是错误，把「未创建」当故障会让首装机器上的观测命令全部失败。
    # perf 的报告输入不存在仍是错误，退出码 4。
    t16_obs_cli "${tmp}" || return 1
}

t16_obs_tools() {
    t16_need_tools || return 1
    t16_checks || return 1
    printf 'bench=ok demo=ok observe=ok token=ok mem=ok perf=ok\n'
}

# T17 系统盘布局：安装器把系统与数据放在两个独立分区上，数据分区才能单独
# 扩容、单独重建而不动系统分区。判据取实际挂载源（findmnt）与设备类型
# （lsblk），不读安装期写的计划文件：计划与落地不一致正是要抓的回归。
# btrfs 子卷在 findmnt 里表现为 `/dev/sda2[/@data]`，与系统同一分区，不能
# 当作独立数据分区，因此还要求挂载源本身是 part。
t17_tools() { # 两个块层探测工具都随镜像交付，缺一件就无法判定
    need findmnt || return $?
    need lsblk
}

t17_src() { # t17_src <变量> <挂载点> <失败说明> — findmnt 的实际挂载源
    local -n out="$1"

    out="$(findmnt -n -o SOURCE "$2" 2>&1)" || {
        printf '%s: %s\n' "$3" "${out:-no source}"
        return 1
    }
}

t17_mounts() { # t17_mounts <root 变量> <data 变量> — 两个挂载点的源一起取
    t17_src "$1" / 'findmnt /' || return 1
    t17_src "$2" /data '/data not mounted'
}

t17_type() { # t17_type <变量> <设备> — lsblk 报告的设备类型
    local -n out="$1"

    out="$(lsblk -n -o TYPE "$2" 2>&1)" || {
        printf 'lsblk %s: %s\n' "$2" "${out:-no type}"
        return 1
    }
}

t17_parts() { # t17_parts <root 设备> <data 设备> — 两者都必须是分区
    local rtype dtype

    t17_type rtype "$1" || return 1
    t17_type dtype "$2" || return 1
    expect "${rtype}" part "TYPE $1" || return 1
    expect "${dtype}" part "TYPE $2"
}

part_count() {
    local n

    n="$(lsblk -n -o TYPE 2>/dev/null | grep -cx part)" || n=0
    printf '%s' "${n}"
}

t17_layout() {
    local root="$1" data="$2" parts

    [ "${root}" != "${data}" ] || {
        printf '/ and /data share %s\n' "${root}"
        return 1
    }
    t17_parts "${root}" "${data}" || return 1
    parts="$(part_count)"
    [ "${parts}" -ge 2 ] || {
        echo "lsblk partitions: ${parts} (want >=2)"
        return 1
    }
    printf '%s=part %s=part partitions=%s\n' "${root}" "${data}" "${parts}"
}

t17_disk_layout() {
    local root data

    t17_tools || return 1
    t17_mounts root data || return 1
    t17_layout "${root}" "${data}"
}

# T18 构建来源：镜像文件名在下载、改名、经 U 盘传递之后不再可追溯，构建号
# 是回查「这份系统由哪次构建产出」的唯一机内线索。两处标识由同一个宏写入，
# 不同即说明有一侧被单独替换或漏写；字符集与长度按驱动写入口径判定，避免
# 把空串或带引号的畸形值当成有效指纹。
id_error() {
    local id="$1"

    case "${id}" in
    ''|*[!A-Za-z0-9._+-]*)
        printf 'airymaxos-build: %s (want [A-Za-z0-9._+-]+)\n' \
            "${id:-absent}"
        ;;
    *)
        if [ "${#id}" -gt "${BID_MAX}" ]; then
            printf 'build id length: %s (want <=%s)\n' \
                "${#id}" "${BID_MAX}"
        fi
        ;;
    esac
}

t18_env() {
    [ -n "${AIRYMAX_SMOKE_BUILD_ID:-}" ] || return 0
    expect "$1" "${AIRYMAX_SMOKE_BUILD_ID}" "release build id"
}

t18_build_id() {
    local file="${SYSROOT}/etc/airymaxos-build" id err

    [ -r "${file}" ] || {
        echo "${file} unreadable"
        return 1
    }
    id="$(sed -n 's/^BUILD_ID=//p' "${file}" | head -n 1)"
    err="$(id_error "${id}")"
    [ -z "${err}" ] || {
        printf '%s\n' "${err}"
        return 1
    }
    expect "$(os_rel BUILD_ID)" "${id}" "os-release BUILD_ID" || return 1
    t18_env "${id}" || return 1
    printf 'build_id=%s\n' "${id}"
}

# T19–T21 固件三条判据。判据只能来自内核日志：驱动没找到固件时不会留下任何
# 文件，期望文件名只存在于模块自报（modinfo）里，两者唯一的交集是本次开机的
# 载入记录。三条签名各占一项，而不是合成一项：它们对应三种不同的现场处置
# （补固件包、更新微码、对齐 API 版本），合成一项就把「哪一类」退回到人工读
# 日志。三条都以「驱动仍然加载成功」收场，模块列表与 sysfs 都看不出，只看
# 模块表会全部判过；日志读不到时同样判负，因为「没有证据」不等于「载入成功」。
fw_clean() { # fw_clean <失败签名> <现象>
    local log bad
    need dmesg || return 1
    log=$(dmesg 2>/dev/null) || {
        printf 'kernel log unreadable: cannot rule out %s\n' "$2"
        return 1
    }
    bad=$(printf '%s\n' "${log}" | grep -Ei "$1")
    [ -z "${bad}" ] || {
        printf '%s\n' "${bad}"
        return 1
    }
}

t19_fw_blob() {
    fw_clean 'no suitable firmware found' 'a driver without its blob'
}

t20_fw_ucode() {
    fw_clean 'failed to run init ucode' 'stale CPU microcode'
}

# T21 判的是「无线设备有没有真的拿到固件」，不是「固件有没有比内核新」。
# 驱动遇到自己不认识的 API 标志组时先打一条 IWL_WARN、再忽略该组继续载入
# （iwl-drv.c 的 iwl_set_ucode_api_flags 越界即 return），随发行版固件比
# 内核新而来的告警因此是常态：2026-11-06 的 285H 在告警之后
# loaded firmware version 83.ec13314b.0、PNVM 与 PHC 全部就绪、无线可用。
# 以告警为签名会把常态判成缺陷，让本项长期为红。改判正证据：内核枚举到的
# 每个 iwlwifi 设备都必须有一行 loaded firmware version —— 设备在而固件没
# 载入时，无论日志用哪句话解释（载入失败、根本没有可用的 blob、模块被退
# 回旧版本），这台机器的无线能力都不可用。
fw_miss() {
    local log="$1" devs="$2" bdf miss=""

    for bdf in ${devs}; do
        case "${log}" in
        *"iwlwifi ${bdf}: loaded firmware version"*) continue ;;
        esac
        miss="${miss} ${bdf}"
    done
    printf '%s' "${miss}"
}

t21_fw_api() {
    local log devs miss ver=""

    need dmesg || return 1
    log=$(dmesg 2>/dev/null) || {
        printf 'kernel log unreadable: cannot rule out an unloaded wireless firmware\n'
        return 1
    }
    devs=$(printf '%s\n' "${log}" \
        | sed -n 's/^.*iwlwifi \([0-9a-f:.]*\): .*/\1/p' \
        | sort -u)
    [ -n "${devs}" ] || {
        echo "no iwlwifi device"
        return 0
    }
    # 匹配用 bash 自身，不经管道：set -o pipefail 下 printf | grep -q 会把
    # 「命中即退出」读成失败——grep 关掉管道后 printf 收到 SIGPIPE，整条管道
    # 的退出码取 141，于是有命中也被判成缺项。日志越大越容易撞上，285H 上
    # 同一台干净机器前后两轮 T21 一次过、一次红即由此而来。
    miss="$(fw_miss "${log}" "${devs}")"
    [ -z "${miss}" ] || {
        printf 'wireless device without loaded firmware:%s\n' "${miss}"
        return 1
    }
    ver=$(printf '%s\n' "${log}" \
        | sed -n 's/^.*iwlwifi [0-9a-f:.]*: loaded firmware version \([^ ]*\).*/\1/p' \
        | head -n 1)
    printf 'wireless firmware loaded: %s\n' "${ver}"
}

# 控制台字体的判据取几何，不取名字：同一个名字在不同 kbd 包里可以换尺寸，
# 只比对字符串时字体改小仍会通过，而那正是 285H 的现场——九行阶段行已全为
# ASCII，字号却还是 8x16。PSF2 头在偏移 24/28 给出真实 height/width；PSF1
# 没有尺寸字段（固定 8 列），在任何 2880 宽容量的屏幕上都不足，因此这里要求
# PSF2，指过去也判失败。
t22_font_name() { # t22_font_name <变量> <vconsole.conf> — FONT 的最后一次赋值
    local -n out="$1"
    local conf="$2"

    [ -r "${conf}" ] || {
        printf '%s unreadable\n' "${conf}"
        return 1
    }
    out=$(sed -n 's/^[[:space:]]*FONT="\{0,1\}\([^"]*\)"\{0,1\}[[:space:]]*$/\1/p' \
        "${conf}" | tail -n 1)
    [ -n "${out}" ] || {
        printf '%s carries no FONT\n' "${conf}"
        return 1
    }
}

t22_font_file() { # t22_font_file <变量> <字体名> — 四种后缀里首个可读的文件
    local -n out="$1"
    local dir="${SYSROOT}/usr/lib/kbd/consolefonts" path

    for path in "${dir}/$2.psfu.gz" "${dir}/$2.psf.gz" "${dir}/$2.psfu" \
        "${dir}/$2.psf"; do
        [ -r "${path}" ] || continue
        out="${path}"
        return 0
    done
    printf 'font %s is absent from %s\n' "$2" "${dir}"
    return 1
}

t22_font_head() { # t22_font_head <变量> <文件> — 头部 32 字节的十进制列
    local -n out="$1"

    case "$2" in
    *.gz) out=$(zcat "$2" 2>/dev/null | od -An -tu1 -N32 | tr -s ' \n' ' ') ;;
    *) out=$(od -An -tu1 -N32 "$2" 2>/dev/null | tr -s ' \n' ' ') ;;
    esac
}

# od 每 16 字节换一行，先用 tr 摊平再交给 read：read 只吃一行，分行时
# 数组会只有 16 个元素，几何字段永远读不到。
psf_geom() {
    local font="$1" w="$2" h="$3"

    [ "${w}" -ge 12 ] && [ "${h}" -ge 24 ] || {
        printf 'console font %s is %sx%s, below 12x24\n' "${font}" "${w}" "${h}"
        return 1
    }
    printf 'console font %s: %sx%s\n' "${font}" "${w}" "${h}"
}

t22_psf2() { # t22_psf2 <字体名> <文件> <十进制头部> — PSF2 魔数与几何下限
    local font="$1" file="$2" h w
    local -a head=()

    read -r -a head <<<"$3"
    [ "${#head[@]}" -eq 32 ] && [ "${head[0]}" -eq 114 ] &&
        [ "${head[1]}" -eq 181 ] || {
        printf '%s is not a PSF2 font\n' "${file}"
        return 1
    }
    h=$(( head[24] + head[25] * 256 + head[26] * 65536 + head[27] * 16777216 ))
    w=$(( head[28] + head[29] * 256 + head[30] * 65536 + head[31] * 16777216 ))
    psf_geom "${font}" "${w}" "${h}"
}

t22_font_geom() { # t22_font_geom <vconsole.conf> — 控制台字体几何
    local conf="$1" font file hdr

    t22_font_name font "${conf}" || return 1
    t22_font_file file "${font}" || return 1
    t22_font_head hdr "${file}"
    t22_psf2 "${font}" "${file}" "${hdr}"
}

# T22 运行期控制台：默认文件只说明「下一次 grub2-mkconfig 会写出什么」，而
# HW-05 的现场是已启动的内核带着三处 console=（含 ttyAMA0），
# systemd-vconsole-setup 锁不住 /dev/console 而每轮启动失败。只查默认文件时，
# 「装完当天正常、重启后失声」会一直躲过冒烟。判据取本次启动的命令行与单元
# 状态：前者证明默认文件真的被应用，后者证明 VT 拿到了 /dev/console，两者
# 缺一都不能说明台面上的机器已经收敛。
t22_console() {
    local file="${SYSROOT}/proc/cmdline" line state
    need systemctl || return 1
    [ -r "${file}" ] || {
        echo "${file} unreadable"
        return 1
    }
    line=$(tr -d '\n' <"${file}")
    cons_check "${line}" /proc/cmdline || return 1
    state=$(systemctl show systemd-vconsole-setup.service -p ActiveState \
        --value 2>/dev/null)
    expect "${state}" active systemd-vconsole-setup || return 1
    t22_font_geom "${SYSROOT}/etc/vconsole.conf"
}

# T23 系统完整性：0.0.4 判据①要三个面同时干净——失败单元为 0、本次开机
# err 日志在分层口径内、实际包集合与装机时写下的交付集合差为 0。三件事各自
# 有独立证据源，只看其中一件都会漏：单元失败但日志停在 info、日志刷错但没有
# 单元失败、包被悄悄换成旧版本，都是 0.0.3 里真实发生过的形态。
#
# err 不能一刀切。基底与上游组件本身就会周期性打印 err（rtkit 拿不到实时
# 优先级、ACPI 表重复、LDAP 插件找不到 schema），在真机上消除不掉；一律判
# 失败只会让本项长期为红，失去信号价值。判定因此在 airy-observe system 内部
# 分四层：产品自有单元（airymax-、airy- 前缀）与读不到归属的条目必须为 0；
# 平台层（ACPI 表、热区）与基底层各有一份预算，互不挪用，平台层还按机器
# 指纹记账（同一块盘换到另一台机器不继承额度）。
#
# 判定取 airy-observe system 的 state，不在这里二次解析 systemctl 与 rpm：
# 同一套判定只能有一份实现，否则门禁与现场工具迟早各说各话。预算同样不写死
# 在脚本里，由同目录的版本化文件给出；机器类别与指纹取自本机 sysfs。
t23_inventory() {
    local out
    need airy-observe || return 1
    out=$(airy-observe system --manifest "${SYSROOT}/etc/airymaxos-packages" \
        --root "${SYSROOT}/sys" --budget-file "${BUDGET_FILE}" \
        --exclude "${T23_EXCLUDE}" 2>&1) || {
        printf '%s\n' "${out}"
        return 1
    }
    case " ${out} " in
    *" state=ok "*) ;;
    *)
        printf '%s\n' "${out}"
        case "${out}" in
        *"dumped core"*)
            core_trace
            kern_trace
            sess_trace
            ;;
        esac
        return 1
        ;;
    esac
    # 状态干净不等于没发生过 err：外来条目在预算之内时 state 仍是 ok。
    # 只留首行计数，「base=2」就永远说不清是哪两条，err-budget 的棘轮
    # 只能靠猜着收紧。首行之后补上本轮 err 明细（上限 8 行，超出以一行
    # 告知剩余条数），计数与明细对得上，棘轮才有可依据的证据。
    printf '%s\n' "${out}" | head -n 1
    printf '%s\n' "${out}" | awk -v max="${T23_SHOWN}" '
        /^error / { n++; if (n <= max) print; next }
        END { if (n > max) printf "... %d more error rows\n", n - max }'
}

# T24 桌面会话收敛：T23 只回答「到现在为止有没有 err」，答不了「本轮观测里
# 组件有没有再被重新拉起」。2026-11-02 验收镜像实测：开机 4.5–8.0 s 之间
# ukui-panel 与 ukui-settings-daemon 崩溃重启二十余次，8 s 后自行停止，桌面
# 最终可用——只看单元与最终状态，这种「先乱后稳」会被全部漏掉，而它正是
# 用户看到桌面短暂闪烁、任务栏图标丢失的直接原因。
#
# 判据取本轮冒烟的首尾快照：pid 非空且逐字相同。pid 变化即进程被重新拉起，
# 无论中间隔了几秒。采样点选在冒烟首尾而不是额外 sleep，是因为覆盖窗口越长
# 越能抓住 churn，且不额外增加运行时长。
# comm 由内核按 15 字节截断（ukui-settings-daemon 实际是 ukui-settings-d，
# peony-qt-desktop 是 peony-qt-deskto），名称以 285H 实测的 /proc 名为准。
SESSION_PROCS="ukui-panel ukui-kwin_x11 ukui-settings-d peony-qt-deskto"

# churn 只说明进程被重新拉起过，说明不了它是怎么死的。本镜像的 systemd 未
# 编入 elfutils，journal 里只有「dumped core」，既没有栈也没有信号；而
# coredumpctl list 的 SIG 列取自 journal 字段、不经栈解析，是这台机器上唯一
# 可靠的死亡方式证据（SIGSEGV 与 SIGABRT 指向完全不同的根因方向）。读系统
# 日志需要特权，用 T12 已证实的免密提权；取不到就安静跳过——诊断能力不足
# 不能反过来改变判定。
core_fetch() {
    local out

    if ! out=$(coredumpctl list --no-pager 2>/dev/null); then
        command -v sudo >/dev/null 2>&1 || return 0
        out=$(sudo -n coredumpctl list --no-pager 2>/dev/null) || return 0
    fi
    printf '%s\n' "${out}"
}

core_trace() {
    local out

    command -v coredumpctl >/dev/null 2>&1 || return 0
    out=$(core_fetch)
    # 首行是列名；只取最近六条，现场要的是「最近的死法」而不是全量账本。
    # 账本为空时不能落下一行空的 core:，否则诊断块里会出现没有内容的字段。
    out=$(printf '%s\n' "${out}" | grep -v '^TIME' | tail -n 6)
    [ -z "${out}" ] && return 0
    printf '%s\n' "${out}" | sed 's/^/core: /'
}

# 死法之外还要「死在哪」。内核在进程死于信号时一定打印一行段错误记录，带
# 出错地址与 ip 落在哪个库的哪个偏移（in LIB[base+off]），这条消息由内核
# 直接写 ring buffer，不经 systemd 的 ELF 解析，所以 elfutils 缺编不影响它。
# 2026-11-05 验收里 boot.log 一条 segfault 都没有，是因为 quiet 把
# console_loglevel 压到 4，而该消息属 level 4——证据一直在，只是没上串口。
#
# ASLR 每次开机更换基址，同一处崩溃的 ip/sp/库基址每次不同；去重前先抹掉这三
# 个易变字段，只留进程名、出错地址、错误码与「库内偏移」，否则二十余条同一现场
# 的记录会把诊断块占满。arm64 的措辞与 x86 不同（unhandled ... fault 或
# CPU: N PID: N Comm: 开头的寄存器转储），一并收。
# dmesg 不可读时安静跳过：诊断能力不足不能反过来改变判定。
kern_trace() {
    local log
    log=$(dmesg 2>/dev/null)
    if [ -z "${log}" ] && command -v sudo >/dev/null 2>&1; then
        log=$(sudo -n dmesg 2>/dev/null) || return 0
    fi
    [ -z "${log}" ] && return 0
    printf '%s\n' "${log}" \
        | grep -Ei 'segfault at|traps:|unhandled .*fault|fatal signal|CPU: [0-9]+ PID: [0-9]+ Comm: ' \
        | sed -E -e 's/^\[[^]]*\] //' -e 's/\[[0-9]+\]:/:/' \
                 -e 's/ (ip|sp) [0-9a-f]+//g' -e 's/\[[0-9a-f]+\+/[+/' \
        | awk '!seen[$0]++' | tail -n 6 | sed 's/^/kern: /'
}

proc_pid() { # proc_pid <comm> — 取第一个同名进程的 pid，无进程则空
    pgrep -x "$1" 2>/dev/null | head -n 1
}

# 死法之外还需要「死之前说了什么」。本镜像的会话日志不在 journal 里：
# lightdm 写自己的文件，X 服务器写 Xorg 日志，会话内进程的 stderr 落
# ~/.xsession-errors。2026-11-05 的验收里 ukui-panel 在 journal 中一句输出
# 都没有，只剩一条 SIGSEGV——没有这三份文件，根因只能靠猜。
#
# 每份只取末尾若干行：串口带宽有限，诊断块淹没开机日志就等于没有诊断。
sess_read() {
    local out

    out=$(tail -n 25 -- "$1" 2>/dev/null)
    if [ -z "${out}" ] && command -v sudo >/dev/null 2>&1; then
        out=$(sudo -n tail -n 25 -- "$1" 2>/dev/null) || return 0
    fi
    printf '%s' "${out}"
}

_sess_tail() { # _sess_tail <文件> — 末尾 25 行，缺文件或不可读则静默
    local out

    [ -f "$1" ] || return 0
    out=$(sess_read "$1")
    [ -z "${out}" ] && return 0
    printf '%s\n' "${out}" | sed "s|^|sess: ${1##*/}: |"
}

sess_trace() {
    local f
    for f in /var/log/lightdm/lightdm.log /home/amuser/.xsession-errors; do
        _sess_tail "${f}"
    done
    # X 服务器的日志名带序号，取最新的一份：序号取决于还有哪些旧日志存活。
    f=$(ls -t /var/log/Xorg.*.log 2>/dev/null | head -n 1)
    [ -n "${f}" ] && _sess_tail "${f}"
    return 0
}

session_snap() { # session_snap — 核心进程 pid 快照，缺失记为 absent
    local name pid out=""
    for name in ${SESSION_PROCS}; do
        pid=$(proc_pid "${name}")
        out="${out}${out:+ }${name}=${pid:-absent}"
    done
    printf '%s\n' "${out}"
}

t24_session() {
    local now
    need pgrep || return 1
    now=$(session_snap)
    case "${now}" in
    *absent*)
        printf 'not running at end: %s\n' "${now}"
        kern_trace
        core_trace
        sess_trace
        return 1
        ;;
    esac
    [ "${now}" = "${SESSION_AT_START}" ] && {
        printf 'stable %s\n' "${now}"
        return 0
    }
    printf 'churn: start %s\n' "${SESSION_AT_START}"
    printf 'churn: end   %s\n' "${now}"
    kern_trace
    core_trace
    sess_trace
    return 1
}

# T25 桌面字体与图标：会话能起来不等于桌面能用。0.0.4 首装现场的文本全是
# 方框、面板与开始菜单图标空白，而当时的 TAP 全绿——包组只声明了会话与
# 主题，没有任何字体包，也没有图标兜底主题；字体缺失由 fontconfig 按 lang
# 静默回退（回退到同样不含汉字的西文字体），图标缺失由 Qt 静默画成空白，
# 两者都不会让会话启动失败，因此只能在装完之后按解析结果判。
#
# 判据取「解析到了什么」而不是「装了哪些包」：包在而没有字体声明 lang、
# 主题名指向不存在的目录，都是同样的坏桌面；字体来自哪个包并不重要。
# 字体判断也不能只看 fc-list 的首行——gnome/ukui 用的是显式族名与字号，
# 族名缺失时 fontconfig 静默回退，桌面照样能显示汉字但西文汉字分属两套
# 度量。这里直查 GSettings 的四个字体键：正文/文档/等宽族必须解析到自身
# 且覆盖 zh-cn，正文与 UKUI 的族名与字号必须一致，sans-serif 落到正文族。
# hicolor 必须单独断言：ukui 主题只覆盖自己命名的图标，第三方 .desktop 的
# 图标全部落在 hicolor 上，缺它时开始菜单与任务栏照样是空白格。
desk_tools() {
    need fc-list || return 1
    need fc-match || return 1
    need gsettings || return 1
}

t25_fam_ok() {
    local label="$1" fam="$2" got

    got=$(fc-match -f '%{family[0]}\n' "${fam}" 2>/dev/null)
    [ "${got}" = "${fam}" ] || {
        echo "${label}: '${fam}' resolves to '${got:-nothing}'"
        return 1
    }
    fc-match -f '%{lang}\n' "${fam}" 2>/dev/null |
        tr '|' '\n' | grep -qx 'zh-cn' || {
        echo "${label}: '${fam}' lacks zh-cn coverage"
        return 1
    }
}

t25_set_font() {
    local label="$1" schema="$2" key="$3" out

    out=$(gsettings get "${schema}" "${key}" 2>/dev/null) || {
        echo "${label}: gsettings ${schema} ${key} unavailable"
        return 1
    }
    out=${out//\'/}
    T25_FAM=${out% *}
    T25_SZ=${out##* }
    case "${T25_SZ}" in
        ''|*[!0-9]*)
            echo "${label}: '${out}' has no point size"
            return 1
            ;;
    esac
    t25_fam_ok "${label}" "${T25_FAM}"
}

t25_set_fam() {
    local label="$1" schema="$2" key="$3" out

    out=$(gsettings get "${schema}" "${key}" 2>/dev/null) || {
        echo "${label}: gsettings ${schema} ${key} unavailable"
        return 1
    }
    T25_FAM=${out//\'/}
    t25_fam_ok "${label}" "${T25_FAM}"
}

t25_fam_ukui() {
    local ui uisz

    t25_set_fam 'ukui font' org.ukui.style system-font || return 1
    ui=${T25_FAM}
    [ "${ui}" = "$1" ] || {
        echo "ukui font '${ui}' != gtk '$1'"
        return 1
    }
    uisz=$(gsettings get org.ukui.style system-font-size 2>/dev/null) || {
        echo "org.ukui.style system-font-size unavailable"
        return 1
    }
    uisz=${uisz//\'/}
    [ "${uisz}" = "$2" ] || {
        echo "ukui size ${uisz} != gtk $2"
        return 1
    }
}

t25_sans_ok() {
    local got

    got=$(fc-match -f '%{family[0]}\n' 'sans-serif:lang=zh-cn' 2>/dev/null)
    [ "${got}" = "$1" ] || {
        echo "sans-serif resolves to '${got:-nothing}', want '$1'"
        return 1
    }
}

t25_body_font() {
    local gtkfam gtksz docfam docsz

    t25_set_font 'gtk font' org.mate.interface font-name || return 1
    gtkfam=${T25_FAM}
    gtksz=${T25_SZ}
    t25_set_font 'document font' org.mate.interface \
        document-font-name || return 1
    docfam=${T25_FAM}
    docsz=${T25_SZ}
    [ "${docfam}" = "${gtkfam}" ] || {
        echo "document font '${docfam}' != gtk '${gtkfam}'"
        return 1
    }
    [ "${docsz}" = "${gtksz}" ] || {
        echo "document size ${docsz} != gtk ${gtksz}"
        return 1
    }
    t25_fam_ukui "${gtkfam}" "${gtksz}" || return 1
    t25_sans_ok "${gtkfam}" || return 1
    printf 'body font: %s %s\n' "${gtkfam}" "${gtksz}"
}

t25_mono_font() {
    t25_set_font 'monospace font' org.mate.interface \
        monospace-font-name || return 1
    printf 'mono font: %s %s\n' "${T25_FAM}" "${T25_SZ}"
}

t25_desk_assets() {
    local fam theme file

    desk_tools || return 1
    fam=$(fc-list :lang=zh-cn family 2>/dev/null | head -n 1) || {
        echo "fc-list failed"
        return 1
    }
    [ -n "${fam}" ] || {
        echo "no font declares lang=zh-cn"
        return 1
    }
    theme=$(gsettings get org.ukui.style icon-theme-name 2>/dev/null) || {
        echo "org.ukui.style icon-theme-name unavailable"
        return 1
    }
    theme=${theme//\'/}
    file="${SYSROOT}/usr/share/icons/${theme}/index.theme"
    [ -s "${file}" ] || {
        echo "icon theme '${theme}' has no index.theme"
        return 1
    }
    file="${SYSROOT}/usr/share/icons/hicolor/index.theme"
    [ -s "${file}" ] || {
        echo "hicolor fallback theme missing"
        return 1
    }
    printf 'zh font: %s\nicon theme: %s\n' "${fam}" "${theme}"
    t25_body_font || return 1
    t25_mono_font || return 1
}

# T26 的第二半：安装期补齐的缺项必须为 0。fw-flat.sh 只把「驱动请求了、
# 树里也有」的那些补成入口名，请求了而树里没有的会以
# miss name=<名> rel=<路径> 落进日志；check 复核的是清单本身与产物的关系，
# 「驱动要的东西不存在」对它永远成立，于是这条缺陷此前一路全绿到真机才发作
# （285H 首装：卡枚举正常、固件取不到，NetworkManager 报未发现设备）。
#
# 日志按段追加：每轮安装先写一行 <ISO8601> fw-flat apply，其后是本轮输出。
# 只认最后一段——旧段里记的缺项可能已被后续轮次补齐，拿它判据会让已经修好
# 的机器永远红；反过来，最后一段缺失说明这一轮没跑完，同样不能放行。
fw_miss_fail() {
    local line="$1" log="$2" seg="$3" names

    printf 'T26 FAIL %s log=%s\n' "${line}" "${log}"
    names=$(printf '%s\n' "${seg}" | sed -n 's/^\(miss name=.*\)/\1/p')
    [ -n "${names}" ] && printf '%s\n' "${names}"
}

t26_fw_miss() { # t26_fw_miss <日志> — 打 flat=/miss= 与缺项原文，缺项非零即失败
    local log="$1" seg line miss

    [ -r "${log}" ] || {
        printf 'firmware-flat log missing: %s\n' "${log}"
        return 1
    }
    seg=$(sed -n '/^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9]Z fw-flat apply$/,$p' \
        "${log}")
    [ -n "${seg}" ] || seg=$(cat "${log}")
    # 整行留着：exempt= 是判据的一部分，它说明 miss=0 是「都补齐了」还是
    # 「都落在本版硬件矩阵之外」。截成 flat=/miss= 两项会把这两种混成一条
    # 证据，下一轮翻 TAP 的人看不出差别。
    line=$(printf '%s\n' "${seg}" |
        sed -n '/^flat=[0-9][0-9]* miss=[0-9][0-9]*/p' | tail -n 1)
    [ -n "${line}" ] || {
        printf 'firmware-flat log has no flat= line: %s\n' "${log}"
        printf '%s\n' "${seg}" | sed -n 's/^\(fail=.*\)/\1/p'
        return 1
    }
    miss=$(printf '%s\n' "${line}" | sed 's/^.* miss=\([0-9][0-9]*\).*/\1/')
    [ "${miss}" = 0 ] || {
        fw_miss_fail "${line}" "${log}" "${seg}"
        return 1
    }
    printf '%s\n' "${line}"
}

# T26 无线固件路径：内核的 iwlwifi 只按扁平文件名取固件（modinfo -F
# firmware 列出的都是 iwlwifi-<家族>-<版本>.ucode），而 SP3 的 linux-firmware
# 已按上游新布局把 Intel Wi-Fi 固件移入 intel/iwlwifi/，顶层不留兼容链接。
# 驱动加载时逐个文件报 error -2，最后以 no suitable firmware found 收场：
# lspci 有卡、rfkill 全开、NetworkManager 却报「未发现 Wi-Fi 设备」。T19 判
# 的是内核日志，而验收跑在 QEMU 里没有 Intel 网卡，驱动根本不加载，这条缺陷
# 因此一路全绿到真机才发作。
#
# 判据与 W-N1 的 SSoT 同源：安装期 %posttrans 由 fw-flat.sh 把驱动请求名补成
# 固件根上的入口，清单 firmware-flat.list 每行「入口名 树内相对路径」。这里调
# 随镜像交付的同一个脚本 check 复核清单，测试与产品不各写一套。旧实现要求
# intel/iwlwifi/ 下每个文件在根上都有同名条目，比契约更严：该目录里只有被驱动
# 请求的那部分是内核会去取的，其余是更高 API 的现成资源，判据因此永远为负。
#
# 清单缺失说明 %posttrans 没在目标系统跑过（0.0.4 首装即此形态），失败行同时
# 带出安装期自证日志的最后一行；清单为空说明基底本身就是扁平布局，此时是否
# 必须在根上见到 iwlwifi-*.ucode 由该架构的硬件矩阵决定（t26_flat_root）。
fw_tail() {
    [ -r "$1" ] && tail -n 1 "$1"
}

t26_wifi_fw() {
    local root="${SYSROOT}/usr/lib/firmware" out
    local tool="${SYSROOT}/usr/libexec/airymaxos/fw-flat.sh"
    local list="${SYSROOT}/usr/share/airymaxos/firmware/firmware-flat.list"
    local fwlog="${SYSROOT}/var/log/airymaxos/firmware-flat.log"

    [ -x "${tool}" ] || {
        echo "fw-flat.sh missing: ${tool}"
        return 1
    }
    if ! out=$("${tool}" check "${root}" --list "${list}" 2>&1); then
        printf '%s\n' "${out}"
        fw_tail "${fwlog}"
        return 1
    fi
    printf '%s\n' "${out}"
    t26_fw_miss "${fwlog}" || return 1
    case "${out}" in
    rows=0*) t26_flat_root "${root}" ;;
    esac
}

# t26_flat_root ROOT —— 清单为空说明本轮没有需要补的入口。此时根上有没有
# 扁平名，取决于该架构模块树请求了什么；Intel Wi-Fi 属 x86_64 硬件矩阵，
# 其余架构的模块不请求 iwlwifi，用 x86 的器件表去要求别的架构即判负（run
# 44883012580 的 aarch64 两腿：flat=0 miss=0 exempt=34，全部请求名都在豁免
# 表内，根上没有 iwlwifi-*.ucode 属预期）。非 x86 架构显式打印理由，判据
# 不静默放宽。
t26_flat_root() {
    local root=$1 f n=0 arch

    arch=$(uname -m)
    if [ "${arch}" != x86_64 ]; then
        printf 'rows=0: %s modules request no flat entry;' "${arch}"
        printf ' Intel Wi-Fi outside this arch matrix\n'
        return 0
    fi
    for f in "${root}"/iwlwifi-*.ucode; do
        [ -e "${f}" ] || continue
        n=$((n + 1))
    done
    [ "${n}" -gt 0 ] || {
        echo "no iwlwifi firmware at firmware root"
        return 1
    }
    printf 'iwlwifi flat files: %s\n' "${n}"
}

# 现场诊断工具闭包（0.0.4 台账 P-01）：0.0.3 在 B50 与 285H 首启后网络不通，
# 现场既没有 lsusb 枚举 USB 网卡、也没有 lsof 查 socket 归属，只能靠猜。
# 四个入口按本镜像实际技术栈选取，不照抄通用清单：
#   lsusb       ← usbutils（基底 OS 仓）；USB 网卡与无线 dongle 是否被枚举
#   lsof        ← lsof（基底 OS 仓）；NetworkManager/dhclient 的 socket 归属
#   pactl       ← pulseaudio（本镜像音频栈，comps 显式声明）
#   airy-bright ← airymaxos-system（背光；基底五仓均无 brightnessctl，以
#                 filelists 实测为证，本产品自带的调节入口即闭包）
t27_field_tools() {
    local tool miss=

    for tool in lsusb lsof pactl airy-bright; do
        [ -x "${SYSROOT}/usr/bin/${tool}" ] || miss="${miss} ${tool}"
    done
    [ -z "${miss}" ] || {
        printf 'not in image:%s\n' "${miss}"
        return 1
    }
    printf 'field tools: lsusb lsof pactl airy-bright\n'
}

# 网络前端闭包（0.0.4 台账 D-08）：面板的 statusnotifier 白名单按名等待
# kylin-nm，控制中心的网络模块也由同一包提供。两者同时缺席时右下角网络
# 图标整块消失、控制中心没有网络入口，而无线本身仍然可用——只看 nmcli
# 或网络连通性会漏判，所以这里按文件判闭包。
t28_net_front() {
    local bin="${SYSROOT}/usr/bin/kylin-nm" mod
    local miss=""

    [ -x "${bin}" ] || miss=" kylin-nm"
    for mod in libnetconnect.so libwlanconnect.so libmobilehotspot.so; do
        [ -f "${SYSROOT}/usr/lib64/ukui-control-center/${mod}" ] ||
            miss="${miss} ${mod}"
    done
    [ -z "${miss}" ] || {
        printf 'not in image:%s\n' "${miss}"
        return 1
    }
    printf 'net front: kylin-nm + 3 ukcc modules\n'
}

# 计数一类 sysfs 设备，目录缺失按 0：诊断只陈述观测到的数量。
cnt_of() {
    local -a paths=()

    shopt -s nullglob
    # shellcheck disable=SC2206  # 第二参数是 glob 模式，需展开匹配。
    paths=("$1"/$2)
    shopt -u nullglob
    printf '%s\n' "${#paths[@]}"
}

# 触控板的第二段判据：内核绑定不等于桌面可用。闭包里的遗留 synaptics
# 驱动（ukui-settings-daemon 的硬依赖）在 Xorg 里排在 libinput 之后，会把
# 每块触控板接走；它面对 I2C-HID 触控板拿不到压力，点击与手势全失效，
# 而 /proc/bus/input/devices 一切正常（285H 实测）。所以有 X 日志时再按
# 「谁在驱动这块板」判一次：synaptics 命中即失败，libinput 命中才通过。
drv_report() {
    local pad="$1" log="$2"

    if grep -qF "Using input driver 'synaptics' for '${pad}'" "${log}"; then
        printf 'touchpad: 内核已绑定，但 X 驱动为 synaptics（%s）\n' "${pad}"
        printf '%s\n' '  遗留驱动不认 I2C-HID 的压力与指宽，点击与手势会整体失效'
        printf '%s\n' '  应由 /etc/X11/xorg.conf.d/90-airymax-touchpad.conf 改派 libinput'
        return 1
    fi
    if grep -qF "'libinput' for '${pad}'" "${log}"; then
        printf 'touchpad: input device present, X 驱动 libinput\n'
        return 0
    fi
    printf 'touchpad: input device present, X 日志未见触控板驱动记录（%s）\n' \
        "${pad}"
    return 1
}

t29_drv_owner() {
    local dev="$1" log="${SYSROOT}/var/log/Xorg.0.log" pad

    pad="$(sed -n 's/^N: Name="\(.*[Tt]ouchpad.*\)"$/\1/p' "${dev}" | head -1)"
    if [ ! -r "${log}" ]; then
        printf 'touchpad: input device present (X 未启动，驱动归属未判)\n'
        return 0
    fi
    [ -n "${pad}" ] || {
        printf 'touchpad: input device present, X 日志未见触控板驱动记录（%s）\n' \
            "未解析到设备名"
        return 1
    }
    drv_report "${pad}" "${log}"
}

# 触控板（0.0.4 台账 HW-02）：内建触控板挂在 ACPI 的 I2C 控制器下，由
# intel-lpss 建总线、i2c-hid 枚举。LPSS 的 PCI ID 缺项时总线根本不存在，
# 触控板无声消失，日志里也没有错误——只能按「ACPI 有硬件、输入子系统
# 无设备」判定。无此硬件的机型按能力不适用通过，不记为掩盖。
tpad_acpi() {
    local path

    for path in "${SYSROOT}"/sys/bus/acpi/devices/*/path; do
        [ -r "${path}" ] || continue
        case "$(cat "${path}")" in
        *.TPAD | *.TPD0 | *.TPD1) return 0 ;;
        esac
    done
    return 1
}

t29_touchpad() {
    local dev="${SYSROOT}/proc/bus/input/devices"
    local i2c hid

    tpad_acpi || {
        printf 'no i2c-hid touchpad in ACPI\n'
        return 0
    }
    if grep -qi touchpad "${dev}" 2>/dev/null; then
        t29_drv_owner "${dev}"
        return
    fi
    # 失败时把链路三段的数量一并给出：0 个适配器是控制器没绑上，有适配器
    # 无 HID 设备是 i2c-hid 客户端没实例化，有 HID 设备无输入是 hid 驱动没接。
    # 三种断点对应三套修法，只报「无设备」等于让人重跑一遍同样的猜测。
    i2c="$(cnt_of "${SYSROOT}/sys/bus/i2c/devices" 'i2c-*')"
    hid="$(cnt_of "${SYSROOT}/sys/bus/hid/devices" '*')"
    printf 'ACPI 有触控板节点，输入子系统无设备（i2c 适配器 %s 个，HID 设备 %s 个）\n' \
        "${i2c}" "${hid}"
    return 1
}

# 托盘三件（0.0.4 台账 D-08 的同族）：右下角的网络、电量、音量各由一个
# 托盘进程提供，进程由 autostart 条目拉起。包在而 autostart 缺时进程不自启，
# 图标消失且没有任何日志——因此按「可执行 + autostart」双件判定。
tray_autostart() {
    local pair bin unit
    local miss=""

    for pair in \
        kylin-nm:kylin-nm \
        ukui-power-manager-tray:ukui-power-manager-tray \
        ukui-volume-control-applet-qt:ukui-volume-control-applet; do
        bin="${pair%%:*}"
        unit="${pair##*:}"
        [ -x "${SYSROOT}/usr/bin/${bin}" ] || miss="${miss} ${bin}"
        [ -r "${SYSROOT}/etc/xdg/autostart/${unit}.desktop" ] ||
            miss="${miss} ${unit}.desktop"
    done
    [ -z "${miss}" ] || {
        printf 'not in image:%s\n' "${miss}"
        return 1
    }
}

# 电量托盘按硬件收口：没有电池时它没有显示对象，上游在「起手即退」的
# 退出路径上偶发空指针崩溃（验收轮 UEFI 光盘腿留下 print-fatal-signals
# 转储与 dumped core，同轮另两条腿未复现）。75-airymax-power-tray.sh 在
# 会话拉起前落一条带 X-AirymaxOS-Gate 标记的 Hidden 条目抑制它。这里判
# 两件事：有电池时不得有抑制条目，没有电池时必须有一条——抑制条目丢了
# 就是崩溃回来，多出来就是托盘在该在的机器上消失，两种都只在装机后才可见。
has_battery() {
    grep -qsx Battery "${SYSROOT}"/sys/class/power_supply/*/type
}

t30_tray() {
    local drop

    tray_autostart || return 1
    drop="${XDG_CONFIG_HOME:-${HOME}/.config}/autostart/ukui-power-manager-tray.desktop"
    if has_battery; then
        [ ! -e "${drop}" ] || {
            printf 'power tray gated although battery is present\n'
            return 1
        }
    else
        grep -qx 'Hidden=true' "${drop}" 2>/dev/null || {
            printf 'power tray not gated without battery:%s\n' "${drop}"
            return 1
        }
    fi
    printf 'tray: nm, power, volume entry points present\n'
}

obs_field() { # obs_field <报告> <键> — airy-observe 报告里该键的取值
    local line

    line=$(printf '%s\n' "$1" |
        sed -n "s/^AIRYMAX-OBSERVE $2=//p" | head -n 1)
    line=${line%\"}
    printf '%s' "${line#\"}"
}

# 点分十进制 IPv4：net.ipv4 的取值形如 "eth0=192.168.7.20,eth1=…"，先按
# 逗号分项、去掉接口名，再验四段且每段不超过 255。任一段不是数字或越界
# 即整项作废，不做「看起来像地址」的宽松匹配。
v4_ok() {
    local octet n=0

    for octet in $(printf '%s' "$1" | tr '.' ' '); do
        case ${octet} in
        '' | *[!0-9]*) return 1 ;;
        esac
        [ "${octet}" -le 255 ] || return 1
        n=$((n + 1))
    done
    [ "${n}" -eq 4 ]
}

has_v4() {
    local cand

    for cand in $(printf '%s' "$1" | tr ',' ' '); do
        v4_ok "${cand#*=}" && return 0
    done
    return 1
}

# 联机网络的判据：全局 IPv4、租约来源、默认网关、DNS 四项同时成立。四项
# 都取自 airy-observe 的 net 段，与桌面状态面板、宿主侧 net-online --live
# 同一份来源；缺哪项报哪项，并附整个 net 段，区分断在地址、来源、路由还是
# 解析。
#
# 判来源而不只判「有没有地址」：装机现场静态地址与租约在报告上都是一个
# IPv4，区别只在续约——租约到期会消失并重新协商，静态项不会。宿主侧
# net-online --live 另把网关能否 ping 通当第五项，这里不复述：guest 里
# ICMP 被上游网络丢弃是常态，把 ping 不通判成断网会在能上网的机器上报红。
# 可达性因此只归宿主侧，两侧共用同一个 net 段作证据。
net_ready() { # net_ready <报告>
    local ipv4 src gw dns

    ipv4=$(obs_field "$1" net.ipv4)
    src=$(obs_field "$1" net.src)
    gw=$(obs_field "$1" net.gw)
    dns=$(obs_field "$1" net.dns)
    [ "${src:-absent}" = dhcp ] && has_v4 "${ipv4}" && has_v4 "${gw}" &&
        [ "${dns:-absent}" != absent ] && [ "${dns}" != none ]
}

t31_net_why() {
    local rc out ipv4 src gw dns

    out=$(airy-observe --section net --root "${SYSROOT:-/}" 2>&1)
    rc=$?
    ipv4=$(obs_field "${out}" net.ipv4)
    src=$(obs_field "${out}" net.src)
    gw=$(obs_field "${out}" net.gw)
    dns=$(obs_field "${out}" net.dns)
    printf '网络未就绪：地址 %s，来源 %s，网关 %s，DNS %s\n' \
        "${ipv4:-absent}" "${src:-absent}" "${gw:-absent}" "${dns:-absent}"
    [ "${rc}" -eq 0 ] || printf 'airy-observe --section net rc=%s\n' "${rc}"
    printf '%s\n' "${out}"
}

net_try() {
    local out

    out=$(airy-observe --section net --root "${SYSROOT:-/}" 2>/dev/null) || return 1
    net_ready "${out}" || return 1
    printf 'net: ipv4=%s src=%s gw=%s dns=%s\n' \
        "$(obs_field "${out}" net.ipv4)" \
        "$(obs_field "${out}" net.src)" \
        "$(obs_field "${out}" net.gw)" \
        "$(obs_field "${out}" net.dns)"
}

t31_net_live() {
    local waited=0

    need airy-observe || return 1
    while :; do
        net_try && return 0
        [ "${waited}" -ge "${START_WAIT}" ] && break
        sleep 1
        waited=$((waited + 1))
    done
    t31_net_why
    return 1
}

printf 'TAP version 14\n'
printf '1..31\n'
printf '# AirymaxOS distro smoke: target=%s date=%s\n' \
    "${TARGET}" "$(date -u '+%FT%TZ')"
printf '# ownership: budget-file=%s\n' "${BUDGET_FILE}"
printf '# boot=%s\n' "${BOOT_ID}"

# T24 的首快照必须在任何探测之前取：探测本身会起子进程、耗时数秒，晚取就会
# 把「开机期 churn」错当成本轮观测内的稳定，判据也就失去意义。
SESSION_AT_START=$(session_snap)

probe 1 "T1 ukui x11 session" t1_x11
probe 2 "T2 ibus input method" t2_ime
probe 3 "T3 pulseaudio stack" t3_audio
probe 4 "T4 desktop slice" t4_slice
probe 5 "T5 built-in wallpaper" t5_wallpaper
probe 6 "T6 kernel identity" t6_kernel_id
probe 7 "T7 lsm registry" t7_lsm_registry
probe 8 "T8 product hostname" t8_hostname
probe 9 "T9 release brand" t9_brand
probe 10 "T10 display mode policy" t10_display
probe 11 "T11 efi boot brand" t11_efi_brand
probe 12 "T12 passwordless elevation" t12_nopw
probe 13 "T13 passwordless desktop" t13_nopw_desk
probe 14 "T14 installed dnf sources" t14_repos
probe 15 "T15 durable boot arguments" t15_boot_args
probe 16 "T16 observer tools selfcheck" t16_obs_tools
probe 17 "T17 system disk layout" t17_disk_layout
probe 18 "T18 build provenance" t18_build_id
probe 19 "T19 firmware blob present" t19_fw_blob
probe 20 "T20 cpu microcode loaded" t20_fw_ucode
probe 21 "T21 firmware api match" t21_fw_api
probe 22 "T22 runtime console state" t22_console
probe 23 "T23 system inventory" t23_inventory
probe 24 "T24 desktop session steady" t24_session
probe 25 "T25 desktop fonts and icons" t25_desk_assets
probe 26 "T26 wireless firmware layout" t26_wifi_fw
probe 27 "T27 field diagnostic tools" t27_field_tools
probe 28 "T28 network front closure" t28_net_front
probe 29 "T29 builtin touchpad" t29_touchpad
probe 30 "T30 tray entry points" t30_tray
probe 31 "T31 network bring-up live" t31_net_live

# M1.5 的两条内核判据在这里只留读数，不进 1..31：判据侧要的是同一次开机上
# 的原始值（实例是否存在、写入计数、探针读数、548 的返回），而不是被冒烟
# 计划合并掉的一个布尔。窗口按探针的口径开：记录两个开关的原值、启用实例、
# 清缓冲，调用之后再读计数，最后把开关原样回写，机器状态不留改动。全部输出
# 为 TAP 注释行，宿主机按 AIRYMAX-TAP| 还原 smoke.tap 后与发行自证册逐项
# 对账；探针缺失只说明这一层证据没取到，不改变上面 31 条的结论。
M15_SEC=/sys/kernel/security/airy

m15_sh()
{
    local out

    out=$(sudo -n sh -c "$1" 2>&1) || out="${out} rc=$?"
    printf '# m15 %s: %s\n' "$2" "${out//$'\n'/ }"
}

# 实例所在 tracefs：新挂载点优先，内核只给 debugfs 兼容路径时退回旧点。
# tracefs 根目录是 0700 root，非特权的 -d 一律判不存在，会把「实例在、
# 当前用户看不见」误记成「实例缺失」，因此可见性判断与读写一样走 sudo。
m15_tf()
{
    local root

    for root in /sys/kernel/tracing /sys/kernel/debug/tracing; do
        sudo -n test -d "${root}/instances/agent_trace" || continue
        printf '%s' "${root}/instances/agent_trace"
        return 0
    done
    return 1
}

# 每条判据各开一个窗口：先清缓冲再动手，读数只覆盖这一次动作。写入侧计数
# 与事件头计数分开给出，两者不一致本身就是证据，因此不互相修正；判决策略
# 事件单独点出，用来区分「没有发生」和「发生了但没有 IPC」。
m15_win()
{
    m15_sh "echo > ${M15_T}/trace && echo 1 > ${M15_T}/tracing_on && echo armed" "${1}_arm"
    m15_sh "$2" "${1}_run"
    m15_sh "grep -m1 entries-written ${M15_T}/trace" "${1}_entries"
    m15_sh "awk '/airy_ipc_send:/ {n++} END {print n + 0}' ${M15_T}/trace" "${1}_ipc"
    m15_sh "awk '/airy_policy_decision:/ {n++} END {print n + 0}' ${M15_T}/trace" "${1}_policy"
    m15_sh "awk '/airy_policy_decision:/ && /verdict=1/ {n++} END {print n + 0}' ${M15_T}/trace" "${1}_policy_deny"
}

m15_ev()
{
    local prev on M15_T M15_PY

    [ -d "${M15_SEC}" ] || { printf '# m15 host: 无 airy 设备面\n'; return 0; }
    M15_T=$(m15_tf) || {
        printf '# m15 trace: instances/agent_trace 缺失\n'
        return 0
    }
    prev=$(sudo -n cat "${M15_T}/events/airy/enable" 2>/dev/null)
    on=$(sudo -n cat "${M15_T}/tracing_on" 2>/dev/null)
    m15_sh "echo 1 > ${M15_T}/events/airy/enable && echo enabled" enable
    # call 窗口跑一次完整的 548 鉴权往返：io_uring_cmd CAP_REQUEST 绑定自身槽
    # 后，用 FREEZE(0x0005)+dst_task=1024 触发鉴权，越界目标在鉴权通过后固定
    # 返回 -AIRY_ECAP_OVERFLOW(84) 并发射 airy_ipc_send，因此与运行次数无关，
    # 同一开机重复执行不会因槽号与 epoch 漂移而失真。绑定的 agent_id 只从
    # trace 的 src= 读取，不假设为 1；随后以该 id 写 file_open deny 规则并验证
    # open 被拒。cap_used 的注册/释放回落与 /proc/sys/agentrt 只读一并判定。
    M15_PY=$(mktemp /tmp/airymax-m15.XXXXXX.py) || {
        printf '# m15 call: 无法创建 548 用例临时文件\n'
        return 0
    }
    cat >"${M15_PY}" <<'PY'
"""KRN-01 实机冒烟：548 往返、cap_used 生命周期、策略 deny 与通道口径。"""
import ctypes
import errno
import mmap
import os
import re
import signal
import struct
import sys
import time

CAP_USED = "/proc/sys/kernel/airy/cap_used"
POLICY = "/sys/kernel/security/airy/policy"
AGENTRT = "/proc/sys/agentrt/present"
TRACE_DEF = "/sys/kernel/tracing/instances/agent_trace/trace"
MAGIC = 0x41524531
OP_FREEZE = 0x0005
OP_CAP_REQUEST = 0x0010
PERMS_ALL = 0x7F
BADGE = (1 << 48) | (0x5A17C0DE << 16) | PERMS_ALL
AID_BAD = 1024  # AIRY_CAP_MAX_AGENTS，越界固定 -AIRY_ECAP_OVERFLOW
ERR_OVERFLOW = 84

libc = ctypes.CDLL(None, use_errno=True)
libc.syscall.restype = ctypes.c_long


class SqOffsets(ctypes.Structure):
    _fields_ = [
        ("head", ctypes.c_uint32), ("tail", ctypes.c_uint32),
        ("ring_mask", ctypes.c_uint32), ("ring_entries", ctypes.c_uint32),
        ("flags", ctypes.c_uint32), ("dropped", ctypes.c_uint32),
        ("array", ctypes.c_uint32), ("resv1", ctypes.c_uint32),
        ("resv2", ctypes.c_uint64),
    ]


class CqOffsets(ctypes.Structure):
    _fields_ = [
        ("head", ctypes.c_uint32), ("tail", ctypes.c_uint32),
        ("ring_mask", ctypes.c_uint32), ("ring_entries", ctypes.c_uint32),
        ("overflow", ctypes.c_uint32), ("cqes", ctypes.c_uint32),
        ("flags", ctypes.c_uint32), ("resv1", ctypes.c_uint32),
        ("resv2", ctypes.c_uint64),
    ]


class RingParams(ctypes.Structure):
    _fields_ = [
        ("sq_entries", ctypes.c_uint32), ("cq_entries", ctypes.c_uint32),
        ("flags", ctypes.c_uint32), ("sq_thread_cpu", ctypes.c_uint32),
        ("sq_thread_idle", ctypes.c_uint32), ("features", ctypes.c_uint32),
        ("wq_fd", ctypes.c_uint32), ("resv", ctypes.c_uint32 * 3),
        ("sq_off", SqOffsets), ("cq_off", CqOffsets),
    ]


def die(msg):
    print("KRN01_FAIL " + msg, flush=True)
    sys.exit(1)


def cap_used():
    with open(CAP_USED, "r", encoding="ascii") as fp:
        return int(fp.read().strip())


def submit_cap_request():
    """在 /dev/null 上发一次 io_uring_cmd CAP_REQUEST，绑定当前任务到槽。"""
    fd_null = os.open("/dev/null", os.O_RDONLY)
    p = RingParams()
    p.flags = 1 << 10  # IORING_SETUP_SQE128
    ctypes.set_errno(0)
    ring_fd = libc.syscall(ctypes.c_long(425), ctypes.c_ulong(8),
                           ctypes.byref(p))
    if ring_fd < 0:
        raise OSError(ctypes.get_errno(), "io_uring_setup")
    sq_sz = p.sq_off.array + p.sq_entries * 4
    cq_sz = p.cq_off.cqes + p.cq_entries * 16
    single = p.features & 1
    sq_mm = mmap.mmap(ring_fd, sq_sz, mmap.MAP_SHARED,
                      mmap.PROT_READ | mmap.PROT_WRITE, offset=0)
    if single:
        cq_mm = sq_mm
    else:
        cq_mm = mmap.mmap(ring_fd, cq_sz, mmap.MAP_SHARED,
                          mmap.PROT_READ | mmap.PROT_WRITE,
                          offset=0x8000000)
    sqes_mm = mmap.mmap(ring_fd, p.sq_entries * 128, mmap.MAP_SHARED,
                        mmap.PROT_READ | mmap.PROT_WRITE, offset=0x10000000)
    tail = struct.unpack_from("<I", sq_mm, p.sq_off.tail)[0]
    sq_mask = struct.unpack_from("<I", sq_mm, p.sq_off.ring_mask)[0]
    idx = tail & sq_mask
    sqe = bytearray(128)
    struct.pack_into("<BBHiQQIIQHHi", sqe, 0, 46, 0, 0, fd_null,
                     OP_CAP_REQUEST, 0, 0, 0, 0x4B524E3031, 0, 0, 0)
    struct.pack_into("<Q", sqe, 48, BADGE)
    sqes_mm[idx * 128:(idx + 1) * 128] = sqe
    struct.pack_into("<I", sq_mm, p.sq_off.array + idx * 4, idx)
    struct.pack_into("<I", sq_mm, p.sq_off.tail, tail + 1)

    ctypes.set_errno(0)
    ret = libc.syscall(ctypes.c_long(426), ctypes.c_int(ring_fd),
                       ctypes.c_uint(1), ctypes.c_uint(1),
                       ctypes.c_uint(1), ctypes.c_void_p(0),
                       ctypes.c_size_t(0))
    if ret < 0:
        raise OSError(ctypes.get_errno(), "io_uring_enter")

    cq_head = struct.unpack_from("<I", cq_mm, p.cq_off.head)[0]
    cq_tail = struct.unpack_from("<I", cq_mm, p.cq_off.tail)[0]
    if cq_head == cq_tail:
        raise RuntimeError("no cqe")
    cq_mask = struct.unpack_from("<I", cq_mm, p.cq_off.ring_mask)[0]
    cqe = p.cq_off.cqes + (cq_head & cq_mask) * 16
    user_data = struct.unpack_from("<Q", cq_mm, cqe)[0]
    res = struct.unpack_from("<i", cq_mm, cqe + 8)[0]
    sq_mm.close()
    if not single:
        cq_mm.close()
    sqes_mm.close()
    os.close(ring_fd)
    os.close(fd_null)
    if user_data != 0x4B524E3031:
        raise RuntimeError("cqe user_data=%#x" % user_data)
    return res


def call_548():
    """已绑定徽章发一次 548 FREEZE，dst 越界固定 -ECAP_OVERFLOW。"""
    hdr = ctypes.create_string_buffer(128)
    struct.pack_into("<IHH", hdr, 0, MAGIC, OP_FREEZE, 0)
    struct.pack_into("<QQQ", hdr, 8, 0, 1, os.getpid())
    struct.pack_into("<QQ", hdr, 32, AID_BAD, BADGE)
    ctypes.set_errno(0)
    ret = libc.syscall(ctypes.c_long(548), ctypes.c_ulong(BADGE),
                       ctypes.c_void_p(ctypes.addressof(hdr)))
    return ret, ctypes.get_errno()


def agent_from_trace(trace_path):
    """从 trace 取本次 FREEZE/dst=0 往返的 src，即绑定的 agent_id。"""
    pat = re.compile(r"airy_ipc_send:\s+src=(\d+)\s+dst=0\s+op=5\b")
    aid = None
    with open(trace_path, "r", encoding="utf-8", errors="replace") as fp:
        for line in fp:
            hit = pat.search(line)
            if hit:
                aid = int(hit.group(1))
    return aid


def child_main(ready_w, go548_r, done548_w, go_open_r):
    try:
        signal.alarm(0)
        res = submit_cap_request()
        print("KRN01 cap_request_res=%d" % res, flush=True)
        if res != 0:
            die("cap_request_res=%d" % res)
        os.write(ready_w, b"B")
        os.read(go548_r, 1)
        ret, err = call_548()
        print("KRN01 syscall548_ret=%d errno=%d" % (ret, err),
              flush=True)
        if ret != -1 or err != ERR_OVERFLOW:
            die("syscall548 ret=%d errno=%d" % (ret, err))
        os.write(done548_w, b"D")
        os.read(go_open_r, 1)
        try:
            os.close(os.open("/dev/null", os.O_RDONLY))
            die("open_after_deny_not_blocked")
        except OSError as exc:
            print("KRN01 open_errno=%d" % exc.errno, flush=True)
            if exc.errno != errno.EACCES:
                die("open_errno=%d" % exc.errno)
        os._exit(0)
    except SystemExit:
        os._exit(1)
    except Exception as exc:  # noqa: BLE001
        print("KRN01_CHILD_EXC %r" % (exc,), flush=True)
        os._exit(1)


def kill_child(pid):
    try:
        os.kill(pid, 9)
        os.waitpid(pid, 0)
    except OSError:
        pass


def main():
    trace_path = sys.argv[1] if len(sys.argv) > 1 else TRACE_DEF
    if os.geteuid() != 0:
        die("not_root")
    signal.signal(signal.SIGALRM, lambda *_: die("timeout"))
    signal.alarm(20)
    base = cap_used()
    print("KRN01 cap_used_base=%d" % base, flush=True)

    ready_r, ready_w = os.pipe()
    go548_r, go548_w = os.pipe()
    done548_r, done548_w = os.pipe()
    go_open_r, go_open_w = os.pipe()
    pid = os.fork()
    if pid == 0:
        os.close(ready_r)
        os.close(go548_w)
        os.close(done548_r)
        os.close(go_open_w)
        child_main(ready_w, go548_r, done548_w, go_open_r)

    os.close(ready_w)
    os.close(go548_r)
    os.close(done548_w)
    os.close(go_open_r)
    os.read(ready_r, 1)
    bound = cap_used()
    print("KRN01 cap_used_bound=%d" % bound, flush=True)
    if bound != base + 1:
        kill_child(pid)
        die("cap_used_bound=%d" % bound)

    os.write(go548_w, b"G")
    os.read(done548_r, 1)
    aid = agent_from_trace(trace_path)
    print("KRN01 agent_id=%s" % (aid,), flush=True)
    if aid is None or aid == 0:
        kill_child(pid)
        die("agent_id=%s" % (aid,))

    rule = "rule file_open agent_id=%d deny\n" % aid
    with open(POLICY, "w", encoding="ascii") as fp:
        wrote = fp.write(rule)
    print("KRN01 policy_wrote=%d" % wrote, flush=True)
    if wrote != len(rule):
        kill_child(pid)
        die("policy_wrote=%d" % wrote)

    try:
        with open(AGENTRT, "w", encoding="ascii") as fp:
            fp.write("0")
        kill_child(pid)
        die("agentrt_writable")
    except OSError as exc:
        print("KRN01 agentrt_errno=%d" % exc.errno, flush=True)
        if exc.errno not in (errno.EACCES, errno.EROFS):
            kill_child(pid)
            die("agentrt_errno=%d" % exc.errno)

    os.write(go_open_w, b"G")
    _, status = os.waitpid(pid, 0)
    if not os.WIFEXITED(status) or os.WEXITSTATUS(status) != 0:
        die("child_status=%d" % status)
    after = cap_used()
    for _ in range(100):
        if after == base:
            break
        time.sleep(0.02)
        after = cap_used()
    print("KRN01 cap_used_after=%d" % after, flush=True)
    if after != base:
        die("cap_used_after=%d" % after)
    print("KRN01_OK cap_used=%d->%d->%d agent=%s open_errno=13"
          % (base, bound, after, aid), flush=True)


main()
PY
    m15_win call "python3 ${M15_PY} ${M15_T}/trace"
    rm -f "${M15_PY}"
    m15_win wx 'python3 -c "
import ctypes
l = ctypes.CDLL(None, use_errno=True)
l.mmap.restype = ctypes.c_void_p
l.mmap.argtypes = [ctypes.c_void_p, ctypes.c_size_t, ctypes.c_int,
                   ctypes.c_int, ctypes.c_int, ctypes.c_long]
p = l.mmap(None, 4096, 3, 0x22, -1, 0)
if p == ctypes.c_void_p(-1).value:
    print(\"w2x mmap-fail\", ctypes.get_errno())
else:
    ctypes.set_errno(0)
    r = l.mprotect(ctypes.c_void_p(p), 4096, 7)
    print(\"w2x\", r, ctypes.get_errno())
"'
    m15_sh "printf '%s\n' '${prev:-0}' > ${M15_T}/events/airy/enable; printf '%s\n' '${on:-0}' > ${M15_T}/tracing_on; echo restored" restore
    m15_sh 'command -v airy-probe >/dev/null && airy-probe status --json || echo missing' probe
}

m15_ev

printf '# summary: pass=%d fail=%d\n' "${PASS}" "${FAIL}"
[ "${FAIL}" -eq 0 ]
