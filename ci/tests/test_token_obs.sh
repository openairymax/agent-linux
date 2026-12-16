#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/test_token_obs.sh — token-obs 门禁回归夹具
#
# 钉住的判据：
#   负向：缺入口源码退 5；UAPI 窗口偏离、内核键数不足 20、入口出现第二份
#         指标字面量、公共鉴权缺 SEND、入口落历史留存、CLI 缺失快照码偏离
#         均判 1。
#   正向：伪造 make/cmake 导出头并产出 airy-token，隔离 FX 树满足 UAPI、
#         内核接线、20 键对齐、边界断言，CLI 文本/JSON/TOP 与失败路径成立，
#         门禁退 0。
#
# 用法: bash ci/tests/test_token_obs.sh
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
    mkdir -p "${FX}/ci/gates" "${FX}/ci/lib" "${FX}/system/obs/token" \
        "${FX}/system/obs/common" "${FX}/kernel/include/uapi/linux/airymax" \
        "${FX}/kernel/kernel/obs" "${FX}/tools/tap" "${FX}/kernel" "${BIN}"
    cp "${ROOT}/ci/gates/token-obs.sh" "${FX}/ci/gates/"
    cp "${ROOT}/ci/lib/log.sh" "${ROOT}/ci/lib/apt.sh" "${ROOT}/ci/lib/obs.sh" \
        "${FX}/ci/lib/"

    cat >"${FX}/system/obs/token/airy_token.c" <<'EOF'
// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2025-2026 SPHARX Ltd.
#include <stdio.h>
#include "obs_view.h"
int main(void)
{
    const char *sort_key = "total_tokens_total";
    obs_scan(".");
    obs_json("{\"x\":1}");
    (void)sort_key;
    return 0;
}
EOF

    cat >"${FX}/system/obs/token/CMakeLists.txt" <<'EOF'
# SPDX-License-Identifier: GPL-2.0-only
add_executable(airy-token airy_token.c ../common/obs_view.c)
target_include_directories(airy_token PRIVATE ${AIRY_HDR_ROOT})
EOF

    cat >"${FX}/system/obs/common/obs_view.c" <<'EOF'
// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2025-2026 SPHARX Ltd.
int obs_parse(const char *s) { return s ? 1 : 0; }
int obs_json(const char *s) { return s ? 1 : 0; }
EOF
    printf '// SPDX-License-Identifier: GPL-2.0-only\n' \
        >"${FX}/system/obs/common/obs_view.h"

    cat >"${FX}/kernel/include/uapi/linux/airymax/token.h" <<'EOF'
/* SPDX-License-Identifier: GPL-2.0-only */
#ifndef _AIRY_TOKEN_H
#define _AIRY_TOKEN_H
#define AIRY_TOKEN_ABI 1
#define AIRY_TOKEN_WINDOW_NS 60000000000ULL
#define AIRY_TOKEN_BUDGET_WINDOW_NS 3600000000000ULL
#define AIRY_TOKEN_SOFT_PPM 800000U
#define AIRY_TOKEN_IOC_REPORT 1
#define AIRY_TOKEN_IOC_QUERY 2
#define AIRY_TOKEN_IOC_BUDGET 3
struct airy_token_stats { __u32 v; };
struct airy_token_delta { __u32 v; __u32 pad; };
struct airy_token_budget { __u32 v; };
_Static_assert(sizeof(struct airy_token_stats) == 4, "s");
_Static_assert(sizeof(struct airy_token_delta) == 8, "d");
_Static_assert(sizeof(struct airy_token_budget) == 4, "b");
#endif
EOF

    cat >"${FX}/kernel/kernel/obs/Kbuild" <<'EOF'
obj-y += airy_token.o
obj-y += airy_token_test.o
EOF
    cat >"${FX}/kernel/kernel/obs/airy_token.h" <<'EOF'
/* SPDX-License-Identifier: GPL-2.0-only */
int airy_tok_add(void);
EOF
    cat >"${FX}/kernel/kernel/obs/airy_token.c" <<'EOF'
/* SPDX-License-Identifier: GPL-2.0-only */
#include <linux/fs.h>
static void emit(struct seq_file *m, void *a)
{
    seq_printf(m, "agent_id: %u\n", 1);
    seq_printf(m, "report_time_ns: %llu\n", 1ULL);
    seq_printf(m, "input_tokens_total: %llu\n", 1ULL);
    seq_printf(m, "output_tokens_total: %llu\n", 1ULL);
    seq_printf(m, "cache_hit_tokens_total: %llu\n", 1ULL);
    seq_printf(m, "reasoning_tokens_total: %llu\n", 1ULL);
    seq_printf(m, "total_tokens_total: %llu\n", 1ULL);
    seq_printf(m, "billable_tokens_total: %llu\n", 1ULL);
    seq_printf(m, "window_tokens_total: %llu\n", 1ULL);
    seq_printf(m, "window_start_ns: %llu\n", 1ULL);
    seq_printf(m, "window_duration_s: %u\n", 60);
    seq_printf(m, "budget_tokens: %llu\n", 1ULL);
    seq_printf(m, "budget_used: %llu\n", 1ULL);
    seq_printf(m, "budget_ratio_ppm: %u\n", 1U);
    seq_printf(m, "budget_period_s: %u\n", 3600);
    seq_printf(m, "cache_hit_ratio_ppm: %u\n", 1U);
    seq_printf(m, "output_input_ratio_ppm: %u\n", 1U);
    seq_printf(m, "reasoning_overhead_ppm: %u\n", 1U);
    seq_printf(m, "alert_state: %s\n", "NORMAL");
    seq_printf(m, "updated_ns: %llu\n", 1ULL);
    proc_create_single_data(TOK_FILE, 0444, NULL, airy_token_show, a);
    airy_obs_agent_dir(a->agent_id, true);
    airy_obs_self();
    airy_obs_supervise();
    airy_tok_ratio(1, 2);
}
EOF
    cat >"${FX}/kernel/kernel/obs/airy_token_test.c" <<'EOF'
/* SPDX-License-Identifier: GPL-2.0-only */
static struct kunit_suite airy_token_suite = { .name = "airy_token" };
kunit_test_suites(&airy_token_suite);
EOF
    cat >"${FX}/kernel/kernel/obs/airy_obs_core.c" <<'EOF'
/* SPDX-License-Identifier: GPL-2.0-only */
#define CAP_SYS_PTRACE 19
void airy_obs_core(void)
{
    airy_agent_id(current);
    AIRY_CAP_PERM_SEND;
    AIRY_CAP_PERM_SUPERVISE;
    airy_token_init();
}
EOF
    cat >"${FX}/kernel/kernel/obs/airy_obs_proc.c" <<'EOF'
/* SPDX-License-Identifier: GPL-2.0-only */
void airy_obs_proc(void) { airy_obs_agent_dir(1, true); }
EOF
    printf 'ok 36 airy_token\n' >"${FX}/tools/tap/kunit-tap-baseline.tap"

    cat >"${BIN}/make" <<'EOF'
#!/usr/bin/env bash
for a in "$@"; do
    case "$a" in
    INSTALL_HDR_PATH=*)
        d="${a#INSTALL_HDR_PATH=}"
        mkdir -p "${d}/include/linux/airymax"
        ;;
    esac
done
exit 0
EOF
    printf '#!/usr/bin/env bash\nexit 0\n' >"${BIN}/cc"
    cat >"${BIN}/cmake" <<'EOF'
#!/usr/bin/env bash
case " $* " in
*" -S "*) exit 0 ;;
*" --build "*)
    [ "${FAKE_BUILD_FAIL:-0}" = 1 ] && exit 1
    b="$2"
    mkdir -p "${b}"
    cat >"${b}/airy-token" <<'EOD'
#!/usr/bin/env bash
root=""; dev=""; json=0; n=""; args=()
while [ "$#" -gt 0 ]; do
    case "$1" in
    --root) root="$2"; shift 2 ;;
    --dev) dev="$2"; shift 2 ;;
    --json) json=1; shift ;;
    -n) n="$2"; shift 2 ;;
    *) args+=("$1"); shift ;;
    esac
done
cmd="${args[0]:-}"
case "${cmd}" in
show)
    [ "${#args[@]}" -ge 2 ] || exit 2
    id="${args[1]}"
    f="${root}/agents/${id}/token_stats"
    if [ ! -f "${f}" ]; then
        [ "${FAKE_BIN_BAD:-0}" = 1 ] && exit 0
        exit 3
    fi
    if [ "${json}" = 1 ]; then
        tot="$(awk '/^total_tokens_total:/{print $2; exit}' "${f}")"
        alert="$(awk '/^alert_state:/{print $2; exit}' "${f}")"
        printf '{"agent_id":%s,"total_tokens_total":%s,"alert_state":"%s"}\n' \
            "${id}" "${tot}" "${alert}"
    else
        cat "${f}"
    fi
    ;;
top)
    [ -d "${root}" ] || exit 3
    entries="$(for d in "${root}"/agents/*; do
        [ -d "${d}" ] || continue
        f="${d}/token_stats"
        [ -f "${f}" ] || continue
        id="$(awk '/^agent_id:/{print $2; exit}' "${f}")"
        tot="$(awk '/^total_tokens_total:/{print $2; exit}' "${f}")"
        printf '%s %s\n' "${tot}" "${id}"
    done | sort -k1,1nr -k2,2n)"
    if [ "${json}" = 1 ]; then
        if [ -z "${entries}" ]; then
            echo "[]"
        else
            printf '['
            first=1
            while read -r tot id; do
                [ -n "${id}" ] || continue
                [ "${first}" = 1 ] || printf ','
                first=0
                printf '{"agent_id":%s,"total_tokens":%s}' "${id}" "${tot}"
            done <<<"${entries}"
            printf ']\n'
        fi
    else
        printf 'AGENT\tTOTAL_TOKENS\n'
        if [ -n "${n}" ]; then
            entries="$(printf '%s\n' "${entries}" | head -n "${n}")"
        fi
        while read -r tot id; do
            [ -n "${id}" ] || continue
            printf '%s\t%s\n' "${id}" "${tot}"
        done <<<"${entries}"
    fi
    ;;
report)
    [ "${#args[@]}" -ge 6 ] || exit 2
    case "${args[2]}" in
    *[!0-9]*) exit 2 ;;
    esac
    [ "${#args[2]}" -le 9 ] || exit 2
    [ "${args[2]}" -le 1000000 ] 2>/dev/null || exit 2
    [ -n "${dev}" ] && [ ! -e "${dev}" ] && exit 4
    exit 0
    ;;
budget)
    [ "${#args[@]}" -ge 3 ] || exit 2
    [ "${args[2]}" = 0 ] && exit 2
    [ -n "${dev}" ] && [ ! -e "${dev}" ] && exit 4
    exit 0
    ;;
*) exit 2 ;;
esac
EOD
    chmod +x "${b}/airy-token"
    exit 0
    ;;
esac
exit 0
EOF
    chmod +x "${BIN}/make" "${BIN}/cc" "${BIN}/cmake"
}

run()
{
    PATH="${BIN}:${PATH}" GITHUB_ACTIONS='' \
        bash "${FX}/ci/gates/token-obs.sh" "$@" 2>&1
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

# 正向：静态契约 + 出树构建 + CLI 全路径
seed
out="$(run)"; rc=$?
check "合规树退 0" 0 "${rc}" "${out}" "token 计量门禁通过"

# 负向：缺入口源码退 5
seed
rm -f "${FX}/system/obs/token/airy_token.c"
out="$(run)"; rc=$?
check "缺入口源码退 5" 5 "${rc}" "${out}" "token 入口源码"

# 负向：UAPI 窗口偏离 60 秒
seed
sed -i 's/60000000000ULL/30000000000ULL/' \
    "${FX}/kernel/include/uapi/linux/airymax/token.h"
out="$(run)"; rc=$?
check "窗口偏离判负" 1 "${rc}" "${out}" "观测窗口不是 60 秒"

# 负向：内核快照键不足 20
seed
sed -i '/seq_printf(m, "alert_state:/d' \
    "${FX}/kernel/kernel/obs/airy_token.c"
out="$(run)"; rc=$?
check "键数不足判负" 1 "${rc}" "${out}" "内核快照键数不是 20"

# 负向：入口出现第二份指标字面量
seed
printf 'const char *extra = "input_tokens_total";\n' \
    >>"${FX}/system/obs/token/airy_token.c"
out="$(run)"; rc=$?
check "重复指标字面量判负" 1 "${rc}" "${out}" "入口出现 2 个指标名字面量"

# 负向：公共鉴权缺 SEND
seed
sed -i '/AIRY_CAP_PERM_SEND;/d' "${FX}/kernel/kernel/obs/airy_obs_core.c"
out="$(run)"; rc=$?
check "缺 SEND 鉴权判负" 1 "${rc}" "${out}" "公共鉴权未校验 SEND 权限"

# 负向：入口落历史留存
seed
printf '/* /var/log/airy/x */\n' \
    >>"${FX}/system/obs/token/airy_token.c"
out="$(run)"; rc=$?
check "入口留存判负" 1 "${rc}" "${out}" "入口负责历史留存"

# 负向：CLI 缺失快照退出码偏离
seed
out="$(FAKE_BIN_BAD=1 run)"; rc=$?
check "缺失快照码偏离判负" 1 "${rc}" "${out}" "期望 3"

if [ "${fails}" -eq 0 ]; then
    printf '== %s passed ==\n' "$(basename "$0")"
fi
exit $((fails > 0 ? 1 : 0))
