#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/test_kernel_airy.sh — kernel-airy 门禁回归夹具
#
# 门禁判据：assert 侧校验 12 个必备 CONFIG、CONFIG_LSM 含 airy、vmlinux 的
# .BTF 段、六个 built-in.a 齐备以及 x86_64 下 security/airy 与 kernel/superv
# 全局符号无重名；style 侧逐类校验 UAPI/内核态/Kbuild 的 SPDX 归属。
# 夹具造一棵满足全部契约的最小树，再用假 readelf/nm 与定向破坏覆盖失败分支。
#
# 用法: bash ci/tests/test_kernel_airy.sh
# 退出码: 0 全部断言通过；1 有断言失败。
# ===========================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
FX="${tmp}/fx"
fails=0
DIRS=(security/airy kernel/superv kernel/syscalls kernel/corekern kernel/log kernel/ipc)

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

# mkvalid — 造一棵满足 assert 与 style 全部契约的最小内核树
mkvalid()
{
    local src="$1" dir
    mkdir -p "${src}/include/uapi/linux/airymax" "${src}/include/airymax"
    cat >"${src}/.config" <<'CFG'
CONFIG_SECURITY=y
CONFIG_SECURITY_LANDLOCK=y
CONFIG_SECURITY_AIRY=y
CONFIG_AIRY_SYSCALL=y
CONFIG_AIRY_COREKERN=y
CONFIG_AIRY_LOG=y
CONFIG_AIRY_IPC=y
CONFIG_AIRY_AGENT_TRACING=y
CONFIG_AIRY_CAP_TABLE_SIZE=1024
CONFIG_IO_URING=y
CONFIG_USER_NS=y
CONFIG_BPF_UNPRIV_DEFAULT_OFF=y
CONFIG_LSM="landlock,lockdown,yama,integrity,airy"
CFG
    : >"${src}/vmlinux"
    printf '// SPDX-License-Identifier: GPL-2.0-only WITH Linux-syscall-note\n' \
        >"${src}/include/uapi/linux/airymax/airy.h"
    printf '# SPDX-License-Identifier: GPL-2.0\n' \
        >"${src}/include/uapi/linux/airymax/Kbuild"
    printf '// SPDX-License-Identifier: GPL-2.0-only\n' \
        >"${src}/include/airymax/airy.h"
    for dir in "${DIRS[@]}"; do
        mkdir -p "${src}/${dir}"
        : >"${src}/${dir}/built-in.a"
        printf '// SPDX-License-Identifier: GPL-2.0-only\n' \
            >"${src}/${dir}/demo.c"
        printf '// SPDX-License-Identifier: GPL-2.0-only\n' \
            >"${src}/${dir}/demo.h"
        printf '# SPDX-License-Identifier: GPL-2.0-only\n' \
            >"${src}/${dir}/Kbuild"
    done
}

mkdir -p "${FX}/ci/gates" "${FX}/ci/lib" "${FX}/bin"
cp "${ROOT}/ci/gates/kernel-airy.sh" "${FX}/ci/gates/"
cp "${ROOT}/ci/lib/log.sh" "${ROOT}/ci/lib/kernel.sh" "${FX}/ci/lib/"
mkvalid "${FX}/kernel"

cat >"${FX}/bin/readelf" <<'EOF'
#!/usr/bin/env bash
if [ "${AIRY_READELF_MODE:-ok}" = nobtf ]; then
    printf '  [ 1] .text PROGBITS 0000000000000000 000000 000010 00 AX 0 0 16\n'
else
    printf '  [12] .BTF PROGBITS 0000000000000000 001000 000100 00 A 0 0 1\n'
fi
exit 0
EOF
cat >"${FX}/bin/nm" <<'EOF'
#!/usr/bin/env bash
kind=""
for a in "$@"; do
    case "$a" in
    *security/airy/built-in.a*) kind="airy" ;;
    *kernel/superv/built-in.a*) kind="superv" ;;
    esac
done
if [ "${kind}" = airy ]; then
    printf 'security/airy/built-in.a:airy.o:0000000000000000 T airy_sec_init\n'
    if [ "${AIRY_NM_MODE:-ok}" = clash ]; then
        printf 'security/airy/built-in.a:airy.o:0000000000000010 T shared_symbol\n'
    fi
elif [ "${kind}" = superv ]; then
    printf 'kernel/superv/built-in.a:superv.o:0000000000000000 T airy_superv_init\n'
    if [ "${AIRY_NM_MODE:-ok}" = clash ]; then
        printf 'kernel/superv/built-in.a:superv.o:0000000000000010 T shared_symbol\n'
    fi
fi
exit 0
EOF
chmod +x "${FX}/bin/readelf" "${FX}/bin/nm"

# mutate NAME CMD... — 复制合规树到独立目录，在其中以相对路径执行破坏命令
mutate()
{
    local tree="${tmp}/$1"
    shift
    cp -a "${FX}/kernel" "${tree}"
    ( cd "${tree}" && "$@" ) || true
    printf '%s\n' "${tree}"
}

run()
{
    PATH="${FX}/bin:${PATH}" GITHUB_ACTIONS='' \
        bash "${FX}/ci/gates/kernel-airy.sh" "$@" 2>&1
}

out="$(run -h)"; rc=$?
check "帮助退 0" 0 "${rc}" "${out}" "用法:"

out="$(run --bogus)"; rc=$?
check "未知参数退 5" 5 "${rc}" "${out}" "未知参数"

out="$(run --kind bogus --src "${FX}/kernel")"; rc=$?
check "未知 kind 退 5" 5 "${rc}" "${out}" "未知 --kind"

out="$(run --kind assert --src "${FX}/kernel")"; rc=$?
check "assert 缺 arch 退 5" 5 "${rc}" "${out}" "assert 需要 --arch"

out="$(run --kind assert --arch x86_64 --src "${tmp}/nope")"; rc=$?
check "内核树缺席判负" 1 "${rc}" "${out}" "内核源码目录不存在"

out="$(run --kind assert --arch x86_64 --src "${FX}/kernel")"; rc=$?
check "assert x86_64 通过" 0 "${rc}" "${out}" \
    "内核归属断言通过: x86_64"

out="$(run --kind assert --arch arm64 --src "${FX}/kernel")"; rc=$?
check "assert arm64 跳过符号断言" 0 "${rc}" "${out}" \
    "arm64 不做符号断言"

t="$(mutate no-config rm -f .config)"
out="$(run --kind assert --arch x86_64 --src "${t}")"; rc=$?
check ".config 缺席判负" 1 "${rc}" "${out}" "请先跑 kernel-build.sh"

t="$(mutate no-conf sed -i '/^CONFIG_AIRY_IPC=/d' .config)"
out="$(run --kind assert --arch x86_64 --src "${t}")"; rc=$?
check "必备 CONFIG 缺失判负" 1 "${rc}" "${out}" \
    "构建产物缺少 CONFIG_AIRY_IPC"

t="$(mutate no-lsm sed -i 's/,airy//' .config)"
out="$(run --kind assert --arch x86_64 --src "${t}")"; rc=$?
check "CONFIG_LSM 缺 airy 判负" 1 "${rc}" "${out}" \
    "CONFIG_LSM 不含 airy"

out="$(AIRY_READELF_MODE=nobtf run --kind assert --arch x86_64 \
    --src "${FX}/kernel")"; rc=$?
check "缺 .BTF 段判负" 1 "${rc}" "${out}" "vmlinux 缺少 .BTF 段"

t="$(mutate no-art rm -f kernel/ipc/built-in.a)"
out="$(run --kind assert --arch x86_64 --src "${t}")"; rc=$?
check "built-in.a 缺失判负" 1 "${rc}" "${out}" \
    "缺少 kernel/ipc/built-in.a"

out="$(AIRY_NM_MODE=clash run --kind assert --arch x86_64 \
    --src "${FX}/kernel")"; rc=$?
check "全局符号冲突判负" 1 "${rc}" "${out}" \
    "security/airy 与 kernel/superv 存在同名全局符号"

out="$(run --kind style --src "${FX}/kernel")"; rc=$?
check "style 合规通过" 0 "${rc}" "${out}" "SPDX 归属断言通过"

t="$(mutate bad-core sed -i '1s/.*/\/\/ SPDX-License-Identifier: GPL-2.0/' \
    security/airy/demo.c)"
out="$(run --kind style --src "${t}")"; rc=$?
check "内核态 .c 归属错误判负" 1 "${rc}" "${out}" \
    "SPDX 归属断言失败"

t="$(mutate bad-uapi sed -i '1s/.*/\/\/ SPDX-License-Identifier: GPL-2.0-only/' \
    include/uapi/linux/airymax/airy.h)"
out="$(run --kind style --src "${t}")"; rc=$?
check "UAPI 头缺 syscall-note 判负" 1 "${rc}" "${out}" \
    "SPDX 归属断言失败"

if [ "${fails}" -ne 0 ]; then
    printf 'test_kernel_airy: %d 项失败\n' "${fails}" >&2
    exit 1
fi
printf 'test_kernel_airy: 全部通过\n'
