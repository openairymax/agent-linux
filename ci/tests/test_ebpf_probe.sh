#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/test_ebpf_probe.sh — ebpf-probe 门禁回归夹具
#
# 钉住的判据：
#   负向：缺内核目录/探针源码退 5；缺挂载面、非 static 符号定义、tracepoint
#         上下文顺序漂移、非 ringbuf、defconfig 缺项、字节码超 64KB 或缺 .BTF
#         段均判 1。
#   正向：伪造 clang/cmake/pkg-config/readelf 在隔离 FX 树中满足静态契约并
#         产出小体积带 .BTF 的 airy_probe.bpf.o，门禁退 0。
#
# 用法: bash ci/tests/test_ebpf_probe.sh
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
    local arch k
    rm -rf "${FX}" "${BIN}"
    mkdir -p "${FX}/ci/gates" "${FX}/ci/lib" "${FX}/kernel/include/trace/events" \
        "${FX}/kernel/security/airy" "${FX}/kernel/kernel/syscalls" \
        "${FX}/system/obs/ebpf" "${BIN}"
    cp "${ROOT}/ci/gates/ebpf-probe.sh" "${FX}/ci/gates/"
    cp "${ROOT}/ci/lib/log.sh" "${ROOT}/ci/lib/apt.sh" "${ROOT}/ci/lib/obs.sh" \
        "${FX}/ci/lib/"
    printf '# SPDX-License-Identifier: GPL-2.0-only\n' \
        >"${FX}/system/CMakeLists.txt"

    cat >"${FX}/system/obs/ebpf/airy_probe.bpf.c" <<'EOF'
// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2025-2026 SPHARX Ltd.
#define SEC(name) __attribute__((section(name), used))
#define __u32 unsigned int
#define ST_MAX 8

struct pd_ctx {
    __u32 agent_id;
    __u32 action;
    __u32 result;
};
struct enf_ctx {
    __u32 agent_id;
    __u32 action;
};

#define BPF_MAP_TYPE_RINGBUF 27
#define BPF_MAP_TYPE_PERCPU_ARRAY 6

struct {
    int type;
    int max_entries;
} rb SEC("maps") = { BPF_MAP_TYPE_RINGBUF, max_entries, 1U << 22 };

struct {
    int type;
    int max_entries;
} counts SEC("maps") = { BPF_MAP_TYPE_PERCPU_ARRAY, max_entries, ST_MAX };

char _license[] SEC("license") = "GPL";
#define AIRY_TRACE_PAIR(sym, ctx) \
    SEC("kprobe/" #sym) int probe_##sym(void) { return 0; } \
    SEC("kretprobe/" #sym) int retprobe_##sym(void) { return 0; }

AIRY_TRACE_PAIR(airy_cap_check, pd_ctx)
AIRY_TRACE_PAIR(airy_clt_serve, pd_ctx)
AIRY_TRACE_PAIR(airy_sched_ctl, pd_ctx)
AIRY_TRACE_PAIR(airy_invoke_dispatch, pd_ctx)

SEC("tracepoint/airy/airy_policy_decision")
int tp_pd(void) { return 0; }

SEC("tracepoint/airy/airy_superv_enforce")
int tp_enf(void) { return 0; }

static void emit(void)
{
    void *e = bpf_ringbuf_reserve(&rb, 32, 0);
    if (e) {
        bpf_ringbuf_submit(e, 0);
    }
}
EOF

    cat >"${FX}/system/obs/ebpf/airy_bpf.c" <<'EOF'
// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2025-2026 SPHARX Ltd.
#include <stdio.h>
#define LOG_PATH "/var/log/airymaxos/bpf-load.log"
static void cleanup(void *link, void *rb, void *obj)
{
    bpf_link__destroy(link);
    ring_buffer__free(rb);
    bpf_object__close(obj);
}
static void setup(void)
{
    libbpf_set_print(NULL);
    (void)LOG_PATH;
    (void)cleanup;
}
int main(void) { setup(); return 0; }
EOF

    cat >"${FX}/system/obs/ebpf/CMakeLists.txt" <<'EOF'
# SPDX-License-Identifier: GPL-2.0-only
add_executable(airy-bpf airy_bpf.c)
target_compile_options(airy_bpf PRIVATE -g -O2 -target bpf)
install(TARGETS airy-bpf DESTINATION bin)
install(FILES airy_probe.bpf.o DESTINATION lib/airymaxos/bpf)
EOF

    cat >"${FX}/kernel/include/trace/events/airy.h" <<'EOF'
TRACE_EVENT(airy_policy_decision,
	TP_PROTO(unsigned int id, unsigned int action, unsigned int result),
	TP_ARGS(id, action, result),
	TP_STRUCT__entry(
		__field(u32, agent_id)
		__field(u32, action)
		__field(u32, result)
	),
	TP_fast_assign(
		__entry->agent_id = id;
	)
);
TRACE_EVENT(airy_superv_enforce,
	TP_PROTO(unsigned int id, unsigned int action),
	TP_ARGS(id, action),
	TP_STRUCT__entry(
		__field(u32, agent_id)
		__field(u32, action)
	),
	TP_fast_assign(
		__entry->agent_id = id;
	)
);
EOF

    printf 'int airy_cap_check(int a) { return a; }\n' \
        >"${FX}/kernel/security/airy/airy_cap_check.c"
    printf 'int airy_clt_serve(int a) { return a; }\n' \
        >"${FX}/kernel/kernel/syscalls/airy_clt.c"
    printf 'int airy_sched_ctl(int a) { return a; }\n' \
        >"${FX}/kernel/kernel/syscalls/airy_sched.c"
    printf 'int airy_invoke_dispatch(int a) { return a; }\n' \
        >"${FX}/kernel/kernel/syscalls/airy_syscalls.c"
    printf 'int airy_policy(void) { trace_airy_policy_decision(1, 2, 3); return 0; }\n' \
        >"${FX}/kernel/security/airy/airy_policy.c"
    printf 'int airy_notify(void) { trace_airy_superv_enforce(1, 2); return 0; }\n' \
        >"${FX}/kernel/security/airy/airy_die_notify.c"

    for arch in x86 arm64 riscv loongarch; do
        mkdir -p "${FX}/kernel/arch/${arch}/configs"
        : >"${FX}/kernel/arch/${arch}/configs/airy_defconfig"
        for k in BPF BPF_SYSCALL BPF_JIT BPF_JIT_ALWAYS_ON BPF_EVENTS \
            BPF_UNPRIV_DEFAULT_OFF DEBUG_INFO_BTF KPROBES; do
            printf 'CONFIG_%s=y\n' "${k}" \
                >>"${FX}/kernel/arch/${arch}/configs/airy_defconfig"
        done
    done

    printf '#!/usr/bin/env bash\nexit 0\n' >"${BIN}/clang"
    printf '#!/usr/bin/env bash\nexit 0\n' >"${BIN}/pkg-config"
    cat >"${BIN}/readelf" <<'EOF'
#!/usr/bin/env bash
if [ "${FAKE_NO_BTF:-0}" = 1 ]; then
    echo " [ 1] .text PROGBITS 0000000000000000 000040 000010 00 AX 0 0 8"
    exit 0
fi
echo " [ 5] .BTF PROGBITS 0000000000000000 000200 000040 00 A 0 0 8"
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
    if [ "${FAKE_OBJ_BIG:-0}" = 1 ]; then
        head -c 70000 /dev/zero >"${b}/airy_probe.bpf.o"
    else
        printf 'fakebpf' >"${b}/airy_probe.bpf.o"
    fi
    printf '#!/usr/bin/env bash\nexit 0\n' >"${b}/airy-bpf"
    chmod +x "${b}/airy-bpf"
    exit 0
    ;;
esac
exit 0
EOF
    chmod +x "${BIN}/clang" "${BIN}/pkg-config" "${BIN}/readelf" "${BIN}/cmake"
}

run()
{
    PATH="${BIN}:${PATH}" GITHUB_ACTIONS='' \
        bash "${FX}/ci/gates/ebpf-probe.sh" "$@" 2>&1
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

# 正向：静态契约 + 出树构建 + 产物段/体积全通
seed
out="$(run)"; rc=$?
check "合规树退 0" 0 "${rc}" "${out}" "可编程探针门禁通过"

# 负向：缺内核目录退 5
seed
rm -rf "${FX}/kernel"
out="$(run)"; rc=$?
check "缺内核目录退 5" 5 "${rc}" "${out}" "--src 目录不存在"

# 负向：缺探针源码退 5
seed
rm -f "${FX}/system/obs/ebpf/airy_probe.bpf.c"
out="$(run)"; rc=$?
check "缺探针源码退 5" 5 "${rc}" "${out}" "缺少探针源码"

# 负向：非 static 符号定义不可挂 kprobe
seed
printf 'static int airy_cap_check(int a) { return a; }\n' \
    >"${FX}/kernel/security/airy/airy_cap_check.c"
out="$(run)"; rc=$?
check "非 static 符号判负" 1 "${rc}" "${out}" "未以非 static 符号定义"

# 负向：tracepoint 上下文成员顺序漂移
seed
sed -i '/struct pd_ctx {/,/};/ { s/__u32 action;/__u32 swapped;/ }' \
    "${FX}/system/obs/ebpf/airy_probe.bpf.c"
out="$(run)"; rc=$?
check "上下文顺序漂移判负" 1 "${rc}" "${out}" "字段顺序与 airy_policy_decision 不一致"

# 负向：事件通道不是 ringbuf
seed
sed -i 's/BPF_MAP_TYPE_RINGBUF/BPF_MAP_TYPE_ARRAY/' \
    "${FX}/system/obs/ebpf/airy_probe.bpf.c"
out="$(run)"; rc=$?
check "非 ringbuf 判负" 1 "${rc}" "${out}" "事件通道不是 ringbuf"

# 负向：defconfig 缺配置项
seed
sed -i '/^CONFIG_BPF_SYSCALL=y$/d' \
    "${FX}/kernel/arch/arm64/configs/airy_defconfig"
out="$(run)"; rc=$?
check "defconfig 缺项判负" 1 "${rc}" "${out}" "arm64 未开启 CONFIG_BPF_SYSCALL"

# 负向：字节码超 64 KB
seed
out="$(FAKE_OBJ_BIG=1 run)"; rc=$?
check "字节码超限判负" 1 "${rc}" "${out}" "超过 64 KB"

# 负向：字节码缺 .BTF 段
seed
out="$(FAKE_NO_BTF=1 run)"; rc=$?
check "缺 .BTF 段判负" 1 "${rc}" "${out}" "字节码缺少 .BTF 段"

if [ "${fails}" -eq 0 ]; then
    printf '== %s passed ==\n' "$(basename "$0")"
fi
exit $((fails > 0 ? 1 : 0))
