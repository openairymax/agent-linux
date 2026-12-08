#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/lib/cross.sh — 交叉工具链的登记与就绪判定
#
# 能链接的工具链不是一个包：编译器提供驱动与 libgcc，启动文件
# （Scrt1.o、crti.o）与目标 libc 由 libc6-dev-<arch>-cross 提供。只装
# 编译器时 `cargo check` 照样通过，一到链接期就报 “cannot find Scrt1.o”，
# 判据于是取决于宿主是否顺手带进了推荐包。
#
# 这里把「目标三元组 → 编译器 + libc 开发包」收成一张表，并用编译器自己
# 的 -print-file-name 回读启动文件：回读不到就按表装机再回读一次，而不是
# 假定安装成功。TUI 与用户态 C 组件共用同一张表，不各自维护一份包名。
#
# 调用约定：先 source ci/lib/log.sh（依赖 die / note），再 source 本文件。
# ===========================================================================

# 目标三元组到交叉编译驱动名的映射。只登记交付架构：未登记的目标在
# 安装任何东西之前就判错。
cross_ld()
{
    case "$1" in
        aarch64-unknown-linux-gnu) printf 'aarch64-linux-gnu-gcc\n' ;;
        riscv64gc-unknown-linux-gnu) printf 'riscv64-linux-gnu-gcc\n' ;;
        *) return 1 ;;
    esac
}

# 与 cross_ld 同批增删：前者是驱动名，这里是驱动与 libc 开发包的宿主包名。
cross_pkgs()
{
    case "$1" in
        aarch64-unknown-linux-gnu)
            printf 'gcc-aarch64-linux-gnu libc6-dev-arm64-cross\n' ;;
        riscv64gc-unknown-linux-gnu)
            printf 'gcc-riscv64-linux-gnu libc6-dev-riscv64-cross\n' ;;
        *) return 1 ;;
    esac
}

# cross_ready LD 驱动可用且启动文件可解析。gcc 找不到文件时会把参数原样
# 回显，故要同时判「不是裸文件名」与「确实是文件」。
cross_ready()
{
    local crt

    command -v "$1" >/dev/null 2>&1 || return 1
    crt="$("$1" -print-file-name=Scrt1.o 2>/dev/null)" || return 1
    [ "${crt}" != Scrt1.o ] && [ -f "${crt}" ]
}

# cross_ensure TRIPLE —— 工具链不就绪时按登记表装机，装完复判。
cross_ensure()
{
    local ld pkgs

    ld="$(cross_ld "$1")" ||
        die "未登记目标 $1 的交叉工具链（见 cross_ld）"
    cross_ready "${ld}" && return 0
    pkgs="$(cross_pkgs "$1")" ||
        die "未登记目标 $1 的宿主包（见 cross_pkgs）"
    # shellcheck source=apt.sh
    . "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)/apt.sh"
    note "补齐交叉工具链：${pkgs}"
    # shellcheck disable=SC2086  # 包名按空格拆分是本表的接口约定
    apt_sync && apt_install ${pkgs} ||
        die "交叉工具链安装失败（${pkgs}）"
    cross_ready "${ld}" ||
        die "交叉工具链不完整：${ld} 解析不到目标启动文件（${pkgs}）"
}
