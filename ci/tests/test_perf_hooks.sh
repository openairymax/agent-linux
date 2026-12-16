#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/test_perf_hooks.sh — perf-hooks 门禁回归夹具
#
# 钉住的判据：
#   负向：缺源码退 5；统计口径偏离（非 99Hz）、边界违约（含 system(）、只读
#         约束违约（写 irq_balancing）均判 1；伪造编译失败判 1。
#   正向：伪造 cmake/cc 与隔离 FX 树中的合规源码，门禁静态断言与出树构建
#         全通，命令入口拒绝路径（--help=0、坏参=2、缺输入=4）成立，退 0。
#
# 用法: bash ci/tests/test_perf_hooks.sh
# 退出码: 0 全部断言通过；1 有断言失败。
# ===========================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
FX="${tmp}/fx"
BIN="${tmp}/bin"
fails=0

ok() { printf 'ok   %s\n' "$*"; }
bad() { printf 'FAIL %s\n' "$*"; fails=$((fails + 1)); }

seed()
{
    rm -rf "${FX}" "${BIN}"
    mkdir -p "${FX}/ci/gates" "${FX}/ci/lib" "${FX}/system/obs/perf" "${BIN}"
    cp "${ROOT}/ci/gates/perf-hooks.sh" "${FX}/ci/gates/"
    cp "${ROOT}/ci/lib/log.sh" "${ROOT}/ci/lib/apt.sh" "${ROOT}/ci/lib/obs.sh" \
        "${FX}/ci/lib/"
    printf '# SPDX-License-Identifier: GPL-2.0-only\n' \
        >"${FX}/system/obs/perf/CMakeLists.txt"
    {
        printf '// SPDX-License-Identifier: GPL-2.0-only\n'
        printf '// Copyright (C) 2025-2026 SPHARX Ltd.\n'
        printf '#include <stdio.h>\n#include <unistd.h>\n'
        printf '#define PF_FREQ 99\n#define PF_TOP 20\n'
        printf '#define PF_IRQ "/proc/sys/kernel/irq_balancing"\n'
        printf '#define PF_LOG "/var/log/airy/perf.json"\n'
        printf 'static const char *ev = "cycles,instructions,cache-misses,"\n'
        printf '    "branch-misses,branch-instructions";\n'
        printf 'static int run(void)\n{\n'
        printf '    char *argv[] = { "airymax-perf", "stat", "-x,", "-o", "--call-graph", "dwarf", NULL };\n'
        printf '    FILE *f = fopen(PF_IRQ, "r");\n'
        printf '    if (f) { fclose(f); }\n'
        printf '    printf("{\\"overhead\\":0,\\"symbol\\":\\"s\\",\\"dso\\":\\"d\\"}\\n");\n'
        printf '    execvp("airymax-perf", argv);\n'
        printf '    (void)ev; (void)argc;\n'
        printf '    return 0;\n}\n'
    } >"${FX}/system/obs/perf/airy_perf.c"

    cat >"${BIN}/cc" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
    cat >"${BIN}/cmake" <<'EOF'
#!/usr/bin/env bash
case " $* " in
*" -S "*)
    [ "${FAKE_CONF_FAIL:-0}" = 1 ] && exit 1
    exit 0
    ;;
*" --build "*)
    [ "${FAKE_BUILD_FAIL:-0}" = 1 ] && exit 1
    b="$2"
    mkdir -p "${b}"
    cat >"${b}/airy-perf" <<'EOD'
#!/usr/bin/env bash
case "${1:-}" in
--help) echo "usage: airy-perf"; exit 0 ;;
stat)
    shift
    dur=""; out=""
    while [ "$#" -gt 0 ]; do
        case "$1" in
        --duration) dur="${2:-}"; shift 2 ;;
        --out) out="${2:-}"; shift 2 ;;
        *) shift ;;
        esac
    done
    [ -n "${dur}" ] && [ "${dur}" != 0 ] || exit 2
    [ -n "${out}" ] && printf 'cycles,100\n' >"${out}"
    exit 0
    ;;
report)
    shift
    while [ "$#" -gt 0 ]; do
        case "$1" in
        --input) [ -f "${2:-}" ] || exit 4; shift 2 ;;
        *) shift ;;
        esac
    done
    exit 0
    ;;
*) exit 2 ;;
esac
EOD
    chmod +x "${b}/airy-perf"
    exit 0
    ;;
esac
exit 0
EOF
    chmod +x "${BIN}/cc" "${BIN}/cmake"
}

run()
{
    PATH="${BIN}:${PATH}" GITHUB_ACTIONS='' \
        bash "${FX}/ci/gates/perf-hooks.sh" "$@" 2>&1
}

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

# 正向：静态契约 + 出树构建 + 命令行拒绝路径全通
seed
out="$(run)"; rc=$?
check "合规树退 0" 0 "${rc}" "${out}" "perf 采样入口门禁通过"

# 负向：缺源码前置（退 5）
seed
rm -f "${FX}/system/obs/perf/airy_perf.c"
out="$(run)"; rc=$?
check "缺源码退 5" 5 "${rc}" "${out}" "缺少采样入口源码"

# 负向：采样频率偏离 99Hz
seed
sed -i 's/#define PF_FREQ 99/#define PF_FREQ 199/' \
    "${FX}/system/obs/perf/airy_perf.c"
out="$(run)"; rc=$?
check "采样频率偏离判负" 1 "${rc}" "${out}" "采样频率不是 99Hz"

# 负向：边界违约，出现 system(
seed
printf '\n/* x */\nint bad(void) { return system("ls"); }\n' \
    >>"${FX}/system/obs/perf/airy_perf.c"
out="$(run)"; rc=$?
check "出现 system( 判负" 1 "${rc}" "${out}" "经 shell 启动外部命令"

# 负向：只读约束违约，写 irq_balancing
seed
sed -i 's/fopen(PF_IRQ, "r")/fopen(PF_IRQ, "w")/' \
    "${FX}/system/obs/perf/airy_perf.c"
out="$(run)"; rc=$?
check "写 irq_balancing 判负" 1 "${rc}" "${out}" "写入了 irq_balancing"

# 负向：伪造编译失败
seed
out="$(FAKE_BUILD_FAIL=1 run)"; rc=$?
check "编译失败判负" 1 "${rc}" "${out}" "编译失败"

if [ "${fails}" -eq 0 ]; then
    printf '== %s passed ==\n' "$(basename "$0")"
fi
exit $((fails > 0 ? 1 : 0))
