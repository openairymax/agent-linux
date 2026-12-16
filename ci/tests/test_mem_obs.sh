#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/test_mem_obs.sh — mem-obs 门禁回归夹具
#
# 钉住的判据：
#   负向：缺入口目录退 5；窗口口径偏离、TAP 基线缺 suite、字面键缺项、内核
#         侧出现历史留存、CLI 缺失快照退出码偏离均判 1。
#   正向：伪造 make/cmake 导出头并产出 airy-mem，隔离 FX 树满足 UAPI、内核
#         接线、48 键字段面与边界断言，CLI 文本/JSON/TOP 与四类失败码成立，
#         门禁退 0。
#
# 用法: bash ci/tests/test_mem_obs.sh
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
    mkdir -p "${FX}/ci/gates" "${FX}/ci/lib" "${FX}/system/obs/mem" \
        "${FX}/system/obs/common" "${FX}/kernel/include/uapi/linux/airymax" \
        "${FX}/kernel/kernel/obs" "${FX}/tools/tap" "${FX}/kernel" "${BIN}"
    cp "${ROOT}/ci/gates/mem-obs.sh" "${FX}/ci/gates/"
    cp "${ROOT}/ci/lib/log.sh" "${ROOT}/ci/lib/apt.sh" "${ROOT}/ci/lib/obs.sh" \
        "${FX}/ci/lib/"

    cat >"${FX}/system/obs/mem/airy_mem.c" <<'EOF'
// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2025-2026 SPHARX Ltd.
#include <stdio.h>
#include "obs_view.h"
int main(void)
{
    const char *sort_key = "used_kb";
    obs_scan(".");
    obs_json("{\"x\":1}");
    (void)sort_key;
    return 0;
}
EOF

    cat >"${FX}/system/obs/mem/CMakeLists.txt" <<'EOF'
# SPDX-License-Identifier: GPL-2.0-only
add_executable(airy-mem airy_mem.c ../common/obs_view.c)
target_include_directories(airy_mem PRIVATE ${AIRY_HDR_ROOT})
EOF

    cat >"${FX}/system/obs/common/obs_view.c" <<'EOF'
// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2025-2026 SPHARX Ltd.
int obs_parse(const char *s) { return s ? 1 : 0; }
int obs_json(const char *s) { return s ? 1 : 0; }
EOF
    printf '// SPDX-License-Identifier: GPL-2.0-only\n' \
        >"${FX}/system/obs/common/obs_view.h"

    cat >"${FX}/kernel/include/uapi/linux/airymax/mem.h" <<'EOF'
/* SPDX-License-Identifier: GPL-2.0-only */
#ifndef _AIRY_MEM_H
#define _AIRY_MEM_H
#define AIRY_MEM_ABI 1
#define AIRY_MEM_LEVELS 4U
#define AIRY_MEM_WINDOW_NS 60000000000ULL
#define AIRY_MEM_SOFT_PPM 800000U
#define AIRY_MEM_DEGRADE_PPM 950000U
#define AIRY_MEM_IOC_REPORT 1
#define AIRY_MEM_IOC_GAUGE 2
#define AIRY_MEM_IOC_QUOTA 3
#define AIRY_MEM_IOC_QUERY 4
struct airy_mem_delta { __u32 v; __u8 pad[3]; };
struct airy_mem_gauge { __u32 v; __u8 pad[3]; };
struct airy_mem_quota { __u32 v; };
struct airy_mem_stats { __u32 v; };
_Static_assert(sizeof(struct airy_mem_delta) == 8, "d");
_Static_assert(sizeof(struct airy_mem_gauge) == 8, "g");
_Static_assert(sizeof(struct airy_mem_quota) == 4, "q");
_Static_assert(sizeof(struct airy_mem_stats) == 4, "s");
#endif
EOF

    cat >"${FX}/kernel/kernel/obs/Kbuild" <<'EOF'
obj-y += airy_mem.o
obj-y += airy_mem_test.o
EOF
    cat >"${FX}/kernel/kernel/obs/airy_mem.c" <<'EOF'
/* SPDX-License-Identifier: GPL-2.0-only */
#include <linux/fs.h>
static void emit(struct seq_file *m, void *a)
{
    mem_row(m, "agent_id", 1);
    mem_row(m, "report_time_ns", 2);
    mem_row(m, "window_duration_s", 3);
    mem_row(m, "used_kb", 4);
    mem_row(m, "quota_kb", 5);
    mem_row(m, "usage_ppm", 6);
    mem_row(m, "alert_state", 7);
    mem_row(m, "updated_ns", 8);
    mem_lines(m, "l1");
    mem_lines(m, "l2");
    mem_lines(m, "l3");
    mem_lines(m, "l4");
    seq_printf(m, "%s_access_total: 0\n", "x");
    seq_printf(m, "%s_hit_total: 0\n", "x");
    seq_printf(m, "%s_hit_ppm: 0\n", "x");
    seq_printf(m, "%s_lat_avg_ns: 0\n", "x");
    seq_printf(m, "%s_lat_p99_ns: 0\n", "x");
    seq_printf(m, "%s_evict_total: 0\n", "x");
    seq_printf(m, "%s_evict_ppm: 0\n", "x");
    seq_printf(m, "%s_used_kb: 0\n", "x");
    seq_printf(m, "l2_page_in_total: 0\n");
    seq_printf(m, "l2_page_out_total: 0\n");
    seq_printf(m, "l2_fill_avg_ns: 0\n");
    seq_printf(m, "l3_read_bytes: 0\n");
    seq_printf(m, "l3_write_bytes: 0\n");
    seq_printf(m, "l4_decomp_avg_ns: 0\n");
    seq_printf(m, "l4_pattern_add_total: 0\n");
    seq_printf(m, "l4_pattern_drop_total: 0\n");
    proc_create_single_data(MEM_FILE, 0444, NULL, airy_mem_show, a);
    airy_obs_agent_dir(a->agent_id, true);
    airy_obs_ppm(1, 2);
    airy_obs_self();
    airy_obs_supervise();
}
EOF
    cat >"${FX}/kernel/kernel/obs/airy_mem.h" <<'EOF'
/* SPDX-License-Identifier: GPL-2.0-only */
int airy_mem_init(void);
EOF
    cat >"${FX}/kernel/kernel/obs/airy_mem_test.c" <<'EOF'
/* SPDX-License-Identifier: GPL-2.0-only */
static struct kunit_suite airy_mem_suite = { .name = "airy_mem" };
kunit_test_suites(&airy_mem_suite);
EOF
    cat >"${FX}/kernel/kernel/obs/airy_obs_core.c" <<'EOF'
/* SPDX-License-Identifier: GPL-2.0-only */
#define CAP_SYS_PTRACE 19
void airy_obs_core(void) { airy_mem_init(); }
EOF
    printf 'ok 36 airy_token\nok 37 airy_mem\n' \
        >"${FX}/tools/tap/kunit-tap-baseline.tap"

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
    cat >"${BIN}/cc" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
    cat >"${BIN}/cmake" <<'EOF'
#!/usr/bin/env bash
case " $* " in
*" -S "*) exit 0 ;;
*" --build "*)
    [ "${FAKE_BUILD_FAIL:-0}" = 1 ] && exit 1
    b="$2"
    mkdir -p "${b}"
    cat >"${b}/airy-mem" <<'EOD'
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
    f="${root}/agents/${id}/memory_stats"
    if [ ! -f "${f}" ]; then
        [ "${FAKE_BIN_BAD:-0}" = 1 ] && exit 0
        exit 3
    fi
    if [ "${json}" = 1 ]; then
        used="$(awk '/^used_kb:/{print $2; exit}' "${f}")"
        alert="$(awk '/^alert_state:/{print $2; exit}' "${f}")"
        printf '{"agent_id":%s,"used_kb":%s,"alert_state":"%s"}\n' \
            "${id}" "${used}" "${alert}"
    else
        cat "${f}"
    fi
    ;;
top)
    [ -d "${root}" ] || exit 3
    entries="$(for d in "${root}"/agents/*; do
        [ -d "${d}" ] || continue
        f="${d}/memory_stats"
        [ -f "${f}" ] || continue
        id="$(awk '/^agent_id:/{print $2; exit}' "${f}")"
        used="$(awk '/^used_kb:/{print $2; exit}' "${f}")"
        printf '%s %s\n' "${used}" "${id}"
    done | sort -k1,1nr -k2,2n)"
    if [ "${json}" = 1 ]; then
        if [ -z "${entries}" ]; then
            echo "[]"
        else
            printf '['
            first=1
            while read -r used id; do
                [ -n "${id}" ] || continue
                [ "${first}" = 1 ] || printf ','
                first=0
                printf '{"agent_id":%s,"used_kb":%s}' "${id}" "${used}"
            done <<<"${entries}"
            printf ']\n'
        fi
    else
        printf 'AGENT\tUSED_KB\n'
        if [ -n "${n}" ]; then
            printf '%s\n' "${entries}" | head -n "${n}" |
                while read -r used id; do
                    [ -n "${id}" ] || continue
                    printf '%s\t%s\n' "${id}" "${used}"
                done
        else
            printf '%s\n' "${entries}" |
                while read -r used id; do
                    [ -n "${id}" ] || continue
                    printf '%s\t%s\n' "${id}" "${used}"
                done
        fi
    fi
    ;;
quota)
    [ "${#args[@]}" -ge 3 ] || exit 2
    [ -n "${dev}" ] && [ ! -e "${dev}" ] && exit 4
    exit 0
    ;;
gauge)
    [ "${#args[@]}" -ge 4 ] || exit 2
    [ -n "${dev}" ] && [ ! -e "${dev}" ] && exit 4
    case "${args[2]}" in
    1|2|3|4) exit 0 ;;
    *) exit 2 ;;
    esac
    ;;
report)
    [ "${#args[@]}" -ge 5 ] || exit 2
    [ -n "${dev}" ] && [ ! -e "${dev}" ] && exit 2
    exit 0
    ;;
*) exit 2 ;;
esac
EOD
    chmod +x "${b}/airy-mem"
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
        bash "${FX}/ci/gates/mem-obs.sh" "$@" 2>&1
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
check "合规树退 0" 0 "${rc}" "${out}" "记忆计量门禁通过"

# 负向：缺入口目录退 5
seed
rm -rf "${FX}/system/obs/mem"
out="$(run)"; rc=$?
check "缺入口目录退 5" 5 "${rc}" "${out}" "--src 目录不存在"

# 负向：观测窗口偏离 60 秒
seed
sed -i 's/60000000000ULL/30000000000ULL/' \
    "${FX}/kernel/include/uapi/linux/airymax/mem.h"
out="$(run)"; rc=$?
check "窗口偏离判负" 1 "${rc}" "${out}" "观测窗口不是 60 秒"

# 负向：TAP 基线缺 suite
seed
sed -i '/^ok 37 airy_mem$/d' "${FX}/tools/tap/kunit-tap-baseline.tap"
out="$(run)"; rc=$?
check "TAP 缺 suite 判负" 1 "${rc}" "${out}" "TAP 基线未登记新 suite"

# 负向：字段面缺分层专属键
seed
sed -i '/l2_page_in_total:/d' "${FX}/kernel/kernel/obs/airy_mem.c"
out="$(run)"; rc=$?
check "字段面缺键判负" 1 "${rc}" "${out}" "缺少键 l2_page_in_total"

# 负向：内核侧落历史留存
seed
printf '/* /var/log/airy/x */\n' >>"${FX}/kernel/kernel/obs/airy_mem.c"
out="$(run)"; rc=$?
check "内核留存判负" 1 "${rc}" "${out}" "内核负责历史留存"

# 负向：CLI 缺失快照退出码偏离
seed
out="$(FAKE_BIN_BAD=1 run)"; rc=$?
check "缺失快照码偏离判负" 1 "${rc}" "${out}" "期望 3"

if [ "${fails}" -eq 0 ]; then
    printf '== %s passed ==\n' "$(basename "$0")"
fi
exit $((fails > 0 ? 1 : 0))
