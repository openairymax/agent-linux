#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/lib/host.sh — 宿主环境准备原语
#
# 这些动作此前以多行 shell 的形式复制在 image-build / kernel-verify / airy-verify /
# release 四个 workflow 里，改一处要改四处，且本地无法执行也就无法验证。
# 收敛到此处后，YAML 只需一行调用。
# ===========================================================================

# / 的可用块数（KiB）。用 -P -k 而不是 -h：-P 固定字段位，第 4 列恒为
# 可用块数；-h 给的是人类可读串，两次数值无法相减。
avail_kb()
{
    df -Pk / | awk 'NR == 2 { print $4 }'
}

# 秒级时间戳，只用于计时：EPOCHSECONDS 免去每项一次 date 的 fork。
now_sec()
{
    printf '%s' "${EPOCHSECONDS:-$(date +%s)}"
}

# 托管 runner 预装的工具链，逐项独立。此前整串写死在 rm 的参数里，无法
# 单独计时，也无法判断某一棵是否还值得删。
FREE_TARGETS=(
    /usr/share/dotnet
    /usr/local/lib/android
    /opt/ghc
    /opt/hostedtoolcache/CodeQL
    /usr/local/share/boost
    /usr/local/.ghcup
    /usr/share/swift
)

# 这七棵树最多占 30G；镜像流水线要落一个 4G ISO 加两 G 载荷，不清理就在
# 组装尾段 ENOSPC，而且失败点在 ISO 生成之后，前面十几分钟的编译全白费。
#
# 前后各取一次可用空间并打印差值：清理列表是照镜像快照抄的，runner 镜像
# 换版后某些路径会消失、某些会变大，只看事后的绝对值无法判断这一步还值不
# 值得占流水线时间（W-3）。差值为零或为负说明清理已无效，该删的条目该重估。
#
# 并发删除：七棵树互不相干，串行时每一步都在等同一块盘，96 秒里大半是元
# 数据操作排队。并发把等待重叠起来，收尾按耗时倒序列出每一项，于是「哪一
# 棵树是长杆」和「哪一棵已经不值这几秒」都能从日志里直接读出来，而不是靠
# 猜着裁剪（CI-16 要求裁剪前先有实测）。
#
# 只在 GITHUB_ACTIONS=true 时执行：这些路径属于宿主自己的安装，本地开发者
# 不该因为跑一次门禁就被删掉 /usr/share/dotnet。
free_report()
{
    local tmp="$1" elapsed path

    while read -r elapsed path; do
        say "  ${elapsed}s ${path}"
    done < <(sort -rn "${tmp}")
}

_free_clean()
{
    local path="$1" tmp="$2" spent

    spent="$(now_sec)"
    sudo rm -rf "${path}"
    printf '%s %s\n' "$(( $(now_sec) - spent ))" "${path}" >>"${tmp}"
}

_free_batch()
{
    local tmp="$1" path pid
    local -a pids=()

    for path in "${FREE_TARGETS[@]}"; do
        [ -e "${path}" ] || continue
        (
            _free_clean "${path}" "${tmp}"
        ) &
        pids+=("$!")
    done
    for pid in "${pids[@]}"; do
        wait "${pid}" || warn "有一条清理失败，见上方 rm 的报错"
    done
}

free_disk()
{
    local before after gained tmp

    if [ "${GITHUB_ACTIONS:-}" != true ]; then
        note "非 CI 环境，跳过 runner 磁盘清理"
        return 0
    fi
    group "free runner disk"
    before="$(avail_kb)"
    tmp="$(mktemp)"

    _free_batch "${tmp}"

    after="$(avail_kb)"
    gained=$(( (after - before) / 1024 ))
    free_report "${tmp}"
    rm -f "${tmp}"
    say "清理释放 ${gained} MiB（/${after} MiB 可用）"
    df -h /
    endgroup
}

# UEFI 固件的落点随发行版与包版本而变，枚举只写在这里：
#   * Ubuntu 24.04 起 ovmf 只提供 4M 形态（OVMF_CODE_4M.fd），不带 4M 的
#     OVMF_CODE.fd 已从包里删除——曾按旧名判定，装完仍报「缺少 UEFI 固件」；
#   * Debian 的 ovmf 另给合并镜像 /usr/share/ovmf/OVMF.fd（无 VARS 分离）；
#   * Fedora 系在 /usr/share/edk2/ovmf，qemu 自带一份在 /usr/share/qemu。
# 用 glob 而不是枚举文件名：固件命名还会随 edk2 版本增删，判据只关心「有没有
# 一份可读的 UEFI code 镜像」。distro/scripts/install-test.sh 的装机段用
# 同一组模式做探测，两处必须一致，否则这里判就绪而装机段仍降级。
# aarch64 的固件是 AAVMF（包 qemu-efi-aarch64），落点与 x86 的 ovmf 不同；
# 架构缺省 x86_64，跨架构装机必须显式传入，否则会用 x86 固件去开 ARM 机器。
uefi_fw_paths()
{
    case "${1:-x86_64}" in
    aarch64)
        printf '%s\n' \
            /usr/share/AAVMF/AAVMF_CODE*.fd \
            /usr/share/edk2/aarch64/QEMU_EFI*.fd \
            /usr/share/qemu-efi-aarch64/QEMU_EFI.fd
        ;;
    *)
        printf '%s\n' \
            /usr/share/OVMF/OVMF_CODE*.fd \
            /usr/share/ovmf/OVMF.fd \
            /usr/share/edk2/ovmf/OVMF_CODE*.fd \
            /usr/share/qemu/OVMF.fd
        ;;
    esac
}

# 输出第一份可读固件的路径；都没有返回 1。未命中的 glob 保持字面量，
# [ -r ] 自然判负，不需要 nullglob。
uefi_fw_code()
{
    local p

    while IFS= read -r p; do
        [ -r "${p}" ] || continue
        printf '%s\n' "${p}"
        return 0
    done < <(uefi_fw_paths "${1:-x86_64}")
    return 1
}

# 托管 runner 的 /dev/kvm 存在但默认只有 root 可读写。可写时直接使用，
# 不可写再尝试 chmod；两处都失败不算错误——install-test.sh 会自行回退
# TCG，只是耗时上升。
kvm_state()
{
    [ -r /dev/kvm ] && [ -w /dev/kvm ] && return 0
    sudo -n chmod 666 /dev/kvm 2>/dev/null || return 2
    return 1
}

enable_kvm()
{
    # 跨架构没有可用的 KVM：x86 宿主上的 aarch64 只能走 TCG。先判这一条，
    # 免得日志同时打印「KVM 可用」与装机段的 TCG 回落，让排障人员以为加速
    # 生效而只怀疑超时。
    if [ "${1:-}" != "" ] && [ "$1" != "$(uname -m)" ]; then
        say "目标架构 $1 与宿主 $(uname -m) 不同，加速器固定为 TCG"
        return 0
    fi
    if [ ! -e /dev/kvm ]; then
        warn "/dev/kvm 不可用，回退 TCG（耗时显著上升）"
        return 0
    fi
    kvm_state
    case "$?" in
    0) say "KVM 可用（权限已满足）" ;;
    1) say "KVM 可用（已放开权限）" ;;
    *) warn "/dev/kvm 存在但不可授权，回退 TCG" ;;
    esac
}
