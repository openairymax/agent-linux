#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/gates/pool-prune.sh — 按闭包清单清理池内旧快照遗留的 RPM
#
# 用法: ci/gates/pool-prune.sh --dir DIR [--lock FILE]
#
# 闭包池是跨轮次累积的目录：新快照解出的包被吸收进池，旧快照的包仍留在
# 原处。清单只点名当轮事务的包，旧包既不进载荷也不参与离线重放，却一直
# 占着 Actions 缓存配额——x86_64 池因此涨到 4.36 GiB，七项缓存合计
# 10.21 GiB 越过 10 GiB 配额，LRU 驱逐掉 aarch64 介质缓存，重下一件
# 1.6 GiB 介质耗了 35 分钟（run 49910554333）。
#
# 以清单为保留集删除顶层 *.rpm：清单、完成标记、输入标签等非 RPM 文件
# 一律保留。清单缺失时判不出保留集，只报告并退 0，不删任何字节——池能否
# 离线重放是下一轮的事，不能靠猜。只应在构建成功后调用：失败轮次里新吸收
# 的包尚未写进清单，此时清理会删掉下一轮要用的字节。
#
# 退出码: 0 正常（含无目录、无清单的跳过路径）；5 参数或清单不满足。
# ===========================================================================
set -uo pipefail

EINVAL=5
DIR=""
LOCK=""

usage()
{
    cat <<'EOF'
用法: ci/gates/pool-prune.sh --dir DIR [--lock FILE]

  --dir DIR   闭包池目录（必填）
  --lock FILE 闭包清单；缺省取池目录顶层首份 closure-*.lock
EOF
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --dir) DIR="${2:-}"; shift 2 ;;
        --lock) LOCK="${2:-}"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) printf 'error: 未知参数: %s\n' "$1" >&2; exit "${EINVAL}" ;;
    esac
done

[ -n "${DIR}" ] || { printf 'error: --dir 必填\n' >&2; exit "${EINVAL}"; }
[ -d "${DIR}" ] || {
    printf '池目录不存在，跳过清理: %s\n' "${DIR}"
    exit 0
}

if [ -n "${LOCK}" ]; then
    [ -f "${LOCK}" ] || {
        printf 'error: 清单不存在: %s\n' "${LOCK}" >&2
        exit "${EINVAL}"
    }
else
    LOCK="$(find "${DIR}" -maxdepth 1 -type f -name 'closure-*.lock' \
        -print -quit 2>/dev/null)"
fi
[ -n "${LOCK}" ] || {
    printf '无闭包清单，跳过清理: %s\n' "${DIR}"
    exit 0
}

declare -A keep=()
while IFS= read -r base; do
    [ -n "${base}" ] && keep["${base}"]=1
done < <(awk '{print $2}' "${LOCK}")

kept=0
removed=0
while IFS= read -r rpm; do
    base="${rpm##*/}"
    if [ -n "${keep[${base}]:-}" ]; then
        kept=$((kept + 1))
        continue
    fi
    rm -f -- "${rpm}" && removed=$((removed + 1))
done < <(find "${DIR}" -maxdepth 1 -type f -name '*.rpm' | LC_ALL=C sort)

printf '池清理: 删除 %d 个旧包，保留 %d 个（清单 %s）\n' \
    "${removed}" "${kept}" "${LOCK}"
exit 0
