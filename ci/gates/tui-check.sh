#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/gates/tui-check.sh — TUI 工作区的编译期判据
#
# 用法:
#   ci/gates/tui-check.sh --kind fmt|clippy|test|cross [--target TRIPLE]
#
# 格式、静态检查与单元测试此前只以文档里的 cargo 命令存在：shell 与
# python 的门禁「本地能跑 = CI 能跑」，rust 这一侧没有对应入口。收进本
# 门禁之后，开发者与 runner 执行的是同一条命令，判据也只有一份。
#
# 工具链版本不在这里再声明一次：system/tui/rust-toolchain.toml 是唯一
# 事实源，rustup 按它选版本并装齐 components。本门禁只断言实际生效的
# 编译器与钉版一致——发行版 cargo 没有 rustup 时直接判错，避免换一套
# 编译器跑出「取决于机器」的结论。
#
# 所有 cargo 调用都带 --offline 与 --locked：离线源由 rust-vendor 门禁
# 保证，落在白名单之外的依赖在无网环境里第一步就失败。产物写到 TMPDIR
# 下的独立目标目录，不在源码树里留 target/。
#
# cross 做真实构建（含链接）：check 只暴露类型错误，链接期的符号缺失、
# 特性组合冲突与目标 libc 不匹配只有 build 才会失败。交叉链接器由
# cross_linker 按目标登记，缺链器时判错而不是静默退回 check；真机行为
# 仍由装机验收承担。
#
# 退出码: 0 通过；1 判定失败；5 参数不满足。
# ===========================================================================
set -uo pipefail

readonly EINVAL=5
readonly KINDS="fmt clippy test cross build"
# shellcheck source=../lib/log.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../lib" && pwd -P)/log.sh"
# shellcheck source=../lib/tui_gate.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../lib" && pwd -P)/tui_gate.sh"

KIND=""
TARGET=""

usage()
{
    cat <<'EOF'
用法: ci/gates/tui-check.sh --kind fmt|clippy|test|cross|build [--target TRIPLE]
EOF
}

stage_fmt()
{
    cargo_run fmt --all --check
}

stage_clippy()
{
    cargo_run clippy --offline --locked --workspace --all-targets -- -D warnings
}

stage_test()
{
    cargo_run test --offline --locked --workspace --all-targets
}

stage_build()
{
    cargo_run build --offline --locked --workspace
}

# 目标三元组到交叉链接器的登记表。只登记交付架构：未登记的目标在装
# 标准库之前就判错，避免「能 check 不能链接」被当成通过。
cross_linker()
{
    case "$1" in
        aarch64-unknown-linux-gnu) printf 'aarch64-linux-gnu-gcc\n' ;;
        riscv64gc-unknown-linux-gnu) printf 'riscv64-linux-gnu-gcc\n' ;;
        *) return 1 ;;
    esac
}

# 链接器到宿主包名的映射。只覆盖 cross_linker 的返回值，二者同批增删。
cross_pkg()
{
    case "$1" in
        aarch64-linux-gnu-gcc) printf 'gcc-aarch64-linux-gnu\n' ;;
        riscv64-linux-gnu-gcc) printf 'gcc-riscv64-linux-gnu\n' ;;
        *) return 1 ;;
    esac
}

# 链接器缺失时按目标装机。rustup 的 target add 已在本门禁内装标准库，
# 链接器同属目标工具链；放在同一处，workflow 才能保持零内联块。
ensure_ld()
{
    local ld pkg

    command -v "$1" >/dev/null 2>&1 && return 0
    ld="$1"
    pkg="$(cross_pkg "${ld}")" || die "未登记链接器 ${ld} 的宿主包"
    # shellcheck source=../lib/apt.sh
    . "${ROOT}/ci/lib/apt.sh"
    apt_sync && apt_install_min "${pkg}" ||
        die "交叉链接器 ${ld} 安装失败（包 ${pkg}）"
}

stage_cross()
{
    local ld var

    need_cmd rustup
    ld="$(cross_linker "${TARGET}")" ||
        die "未登记目标 ${TARGET} 的交叉链接器（见 cross_linker）"
    ensure_ld "${ld}"
    need_cmd "${ld}"
    rustup target add --toolchain "${PIN}" "${TARGET}" >/dev/null ||
        die "无法安装目标 ${TARGET}（需要 rustup 与对应预编译标准库）"
    var="CARGO_TARGET_$(printf '%s' "${TARGET}" | tr 'a-z-' 'A-Z_')_LINKER"
    export "${var}=${ld}"
    cargo_run build --offline --locked --workspace --target "${TARGET}"
}

run_kind()
{
    case "${KIND}" in
        fmt) stage_fmt ;;
        clippy) stage_clippy ;;
        test) stage_test ;;
        cross) stage_cross ;;
        build) stage_build ;;
    esac
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --kind) KIND="${2:-}"; shift 2 ;;
        --target) TARGET="${2:-}"; shift 2 ;;
        --root) tui_root "$1" "${2:-}"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) err "未知参数: $1"; exit "${EINVAL}" ;;
    esac
done

[ -n "${KIND}" ] || { usage >&2; exit "${EINVAL}"; }
case " ${KINDS} " in
    *" ${KIND} "*) ;;
    *) err "--kind 只接受 ${KINDS}"; exit "${EINVAL}" ;;
esac
if [ "${KIND}" = cross ] && [ -z "${TARGET}" ]; then
    err "cross 需要 --target TRIPLE"
    exit "${EINVAL}"
fi

tui_setup "${BASH_SOURCE[0]}"

group "tui: ${KIND}${TARGET:+ ${TARGET}}"
if ! run_kind; then
    endgroup
    die "TUI 判据未通过: ${KIND}"
fi
endgroup
say "TUI ${KIND} 通过"
