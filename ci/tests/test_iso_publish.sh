#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/test_iso_publish.sh — ci/gates/iso-publish.sh 的分支回归
#
# 钉住的判据：
#   负向：--out 缺失、块大小非数字或低于下限退 5；缺 ISO、缺校验和、
#         摘要不符、ISO 名与架构不符、同 tag 切分不同、oras push 失败退 1。
#   正向：隔离 FX 树内用假 oras 落盘 manifest，2.2MB ISO 切 3 块后完成
#         push、远端逐块 digest 复核与账本制品校验；二次运行幂等跳过；
#         --force 允许替换；无 --tag 退 0 且仅提示跳过。
#
# 用法: bash ci/tests/test_iso_publish.sh
# 退出码: 0 全部通过；1 有断言失败。
# ===========================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
FX="${tmp}/fx"
fails=0

ok() { printf 'ok   %s\n' "$*"; }
bad() { printf 'FAIL %s\n' "$*"; fails=$((fails + 1)); }

mkdir -p "${FX}/ci/gates" "${FX}/ci/lib" "${tmp}/bin" "${tmp}/store"
cp "${ROOT}/ci/gates/iso-publish.sh" "${FX}/ci/gates/"
cp "${ROOT}/ci/lib/log.sh" "${FX}/ci/lib/"

cat >"${tmp}/bin/oras" <<'EOF'
#!/usr/bin/env python3
import hashlib
import json
import os
import sys

store = os.environ["ORAS_STORE"]
os.makedirs(store, exist_ok=True)
argv = sys.argv[1:]


def slot(ref):
    return os.path.join(store, hashlib.sha1(ref.encode()).hexdigest() + ".json")


if not argv:
    sys.exit(1)
if argv[0] == "login":
    sys.stdin.read()
    sys.exit(0)
if argv[0] == "manifest" and len(argv) >= 3 and argv[1] == "fetch":
    path = slot(argv[2])
    if not os.path.exists(path):
        sys.stderr.write("manifest unknown\n")
        sys.exit(1)
    sys.stdout.write(open(path, encoding="utf-8").read())
    sys.exit(0)
if argv[0] == "push":
    if os.environ.get("FAKE_ORAS_FAIL_PUSH"):
        sys.stderr.write("push denied\n")
        sys.exit(1)
    i = 1
    media = ""
    anns = {}
    while i < len(argv):
        if argv[i] == "--artifact-type":
            media = argv[i + 1]
            i += 2
        elif argv[i] == "--annotation":
            key, val = argv[i + 1].split("=", 1)
            anns[key] = val
            i += 2
        else:
            break
    ref = argv[i]
    layers = []
    for spec in argv[i + 1:]:
        fname = spec.rsplit(":", 1)[0]
        data = open(os.path.join(os.getcwd(), fname), "rb").read()
        layers.append({
            "mediaType": "application/octet-stream",
            "digest": "sha256:" + hashlib.sha256(data).hexdigest(),
            "size": len(data),
        })
    manifest = {
        "schemaVersion": 2,
        "mediaType": media,
        "annotations": anns,
        "layers": layers,
    }
    with open(slot(ref), "w", encoding="utf-8") as fh:
        json.dump(manifest, fh)
    sys.exit(0)
sys.exit(1)
EOF
chmod 755 "${tmp}/bin/oras"

mkiso()
{
    local dir="$1" bytes="$2"
    mkdir -p "${dir}"
    head -c "${bytes}" /dev/zero >"${dir}/airymaxos-desktop-x86_64.iso"
    ( cd "${dir}" && sha256sum airymaxos-desktop-x86_64.iso \
        >airymaxos-desktop-x86_64.iso.sha256 )
}

mkiso "${tmp}/out/desktop/iso" 2200000
mkiso "${tmp}/out2/desktop/iso" 2300000
mkdir -p "${tmp}/empty/desktop/iso"
mkdir -p "${tmp}/nosum/desktop/iso"
printf 'iso' >"${tmp}/nosum/desktop/iso/airymaxos-desktop-x86_64.iso"
mkdir -p "${tmp}/badsum/desktop/iso"
printf 'iso' >"${tmp}/badsum/desktop/iso/airymaxos-desktop-x86_64.iso"
printf '%s  airymaxos-desktop-x86_64.iso\n' \
    "0000000000000000000000000000000000000000000000000000000000000000" \
    >"${tmp}/badsum/desktop/iso/airymaxos-desktop-x86_64.iso.sha256"

run()
{
    PATH="${tmp}/bin:${PATH}" ORAS_STORE="${tmp}/store" \
        FAKE_ORAS_FAIL_PUSH="${FAKE_ORAS_FAIL_PUSH:-}" \
        bash "${FX}/ci/gates/iso-publish.sh" "$@" 2>&1
}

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

out="$(run --tag v1)"; rc=$?
check "缺 --out 退 5" 5 "${rc}" "${out}" "用法: ci/gates/iso-publish.sh"

out="$(run --out "${tmp}/out" --tag v1 --chunk-size abc)"; rc=$?
check "块大小非数字退 5" 5 "${rc}" "${out}" "用法: ci/gates/iso-publish.sh"

out="$(run --out "${tmp}/out" --tag v1 --chunk-size 1024)"; rc=$?
check "块大小低于下限退 5" 5 "${rc}" "${out}" "小于下限 1048576"

out="$(run --out "${tmp}/out" --chunk-size 1048576)"; rc=$?
check "未指定 tag 退 0" 0 "${rc}" "${out}" "未指定 --tag，跳过 OCI 发布"

out="$(run --out "${tmp}/empty" --tag v1 --chunk-size 1048576)"; rc=$?
check "缺 ISO 退 1" 1 "${rc}" "${out}" "缺少 ISO:"

out="$(run --out "${tmp}/out" --tag v1 --arch aarch64 --chunk-size 1048576)"; rc=$?
check "ISO 名与架构不符退 1" 1 "${rc}" "${out}" "ISO 名与 --arch aarch64 不符"

out="$(run --out "${tmp}/nosum" --tag v1 --chunk-size 1048576)"; rc=$?
check "缺校验和退 1" 1 "${rc}" "${out}" "缺少 ISO 校验和:"

out="$(run --out "${tmp}/badsum" --tag v1 --chunk-size 1048576)"; rc=$?
check "摘要不符退 1" 1 "${rc}" "${out}" "ISO 摘要与其 .sha256 不符"

FAKE_ORAS_FAIL_PUSH=1 run --out "${tmp}/out" --tag v9.9.9 \
    --chunk-size 1048576 >"${tmp}/pushfail.out" 2>&1; rc=$?
out="$(cat "${tmp}/pushfail.out")"
check "oras push 失败退 1" 1 "${rc}" "${out}" "oras push 失败:"

out="$(run --out "${tmp}/out" --tag v1.0.0 --chunk-size 1048576)"; rc=$?
check "首次发布退 0" 0 "${rc}" "${out}" "远端校验通过: 3 块逐块 digest 一致"
ref="${tmp}/out/desktop/iso/iso-oci.txt"
[ -f "${ref}" ] &&
    grep -qx 'ref=ghcr.io/openairymax/airymaxos-iso' "${ref}" &&
    grep -qx 'chunks=3' "${ref}" &&
    grep -q '^part=0000 sha256=' "${ref}" &&
    grep -q '^part=0002 sha256=' "${ref}" &&
    grep -qx 'ledger=oras pull ghcr.io/openairymax/airymaxos-iso:v1.0.0-ledger -o .' "${ref}" &&
    grep -qx 'pull=oras pull ghcr.io/openairymax/airymaxos-iso:v1.0.0 -o .' "${ref}" &&
    ok "iso-oci.txt 引用记录完整" || bad "iso-oci.txt 内容不符"

out="$(run --out "${tmp}/out" --tag v1.0.0 --chunk-size 1048576)"; rc=$?
check "同切分幂等退 0" 0 "${rc}" "${out}" "已发布同一份切分，跳过上传"
case "${out}" in
*"已是同一份账本，跳过上传"*) ok "账本幂等跳过" ;;
*) bad "账本未跳过重传" ;;
esac

out="$(run --out "${tmp}/out2" --tag v1.0.0 --chunk-size 1048576)"; rc=$?
check "同 tag 切分不同退 1" 1 "${rc}" "${out}" "已存在但切分不同"

out="$(run --out "${tmp}/out2" --tag v1.0.0 --chunk-size 1048576 --force)"; rc=$?
check "--force 替换退 0" 0 "${rc}" "${out}" "远端校验通过: 3 块逐块 digest 一致"

if [ "${fails}" -eq 0 ]; then
    printf '== %s passed ==\n' "$(basename "$0")"
fi
exit $((fails > 0 ? 1 : 0))
