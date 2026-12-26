#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/test_release_sign.sh — release-sign 门禁回归夹具
#
# 钉住的判据：
#   正向：probe 做一次真签+验签；key 从 sec 记录取指纹导出非空公钥；
#         artifacts 为 RPM 与 5 份固定物料逐一写 .asc；manifest 先由
#         release_manifest.py 生成摘要清单与 notes 再签名两者。
#   负向：缺 --ver/--tag 与未知命令退 5；未知参数、缺 gpg、验签失败、
#         签名失败、无密钥/导出失败/空公钥、清单或 notes 生成失败退 1。
#
# 用法: bash ci/tests/test_release_sign.sh
# 退出码: 0 全部通过；1 有断言失败。
# ===========================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
FX="${tmp}/fx"
STUB="${tmp}/stub"
LOG="${tmp}/calls.log"
fails=0

mkdir -p "${FX}/ci/gates" "${FX}/ci/lib" "${FX}/dist/rpm" \
    "${FX}/tools/release-engineering" "${STUB}"
cp "${ROOT}/ci/gates/release-sign.sh" "${FX}/ci/gates/"
cp "${ROOT}/ci/lib/log.sh" "${FX}/ci/lib/"

cat >"${STUB}/gpg" <<'EOF'
#!/usr/bin/env bash
printf 'gpg %s\n' "$*" >>"${STUB_LOG}"
mode=""
out=""
args=("$@")
i=0
while [ "${i}" -lt "${#args[@]}" ]; do
    case "${args[$i]}" in
        --list-secret-keys) mode="list" ;;
        --export)           mode="export" ;;
        --detach-sign)      mode="sign" ;;
        --verify)           mode="verify" ;;
        -o)                 out="${args[$((i + 1))]}" ;;
    esac
    i=$((i + 1))
done
case "${mode}" in
    sign)
        [ "${GPG_SIGN_FAIL:-0}" = "0" ] || exit 1
        infile="${args[$((${#args[@]} - 1))]}"
        printf 'SIGNATURE(%s)\n' "${infile}" >"${out}"
        ;;
    verify) [ "${GPG_VERIFY_FAIL:-0}" = "0" ] || exit 1 ;;
    list)
        [ "${GPG_NO_KEY:-0}" = "0" ] || exit 0
        printf 'sec:u:4096:1:ABCDEF0123456789:1700000000::::::\n'
        ;;
    export)
        [ "${GPG_EXPORT_FAIL:-0}" = "0" ] || exit 1
        [ "${GPG_EMPTY_EXPORT:-0}" = "0" ] || exit 0
        printf -- '-----BEGIN PGP PUBLIC KEY BLOCK-----\nfake\n-----END PGP PUBLIC KEY BLOCK-----\n'
        ;;
    *) exit 1 ;;
esac
EOF
chmod +x "${STUB}/gpg"

cat >"${FX}/tools/release-engineering/release_manifest.py" <<'EOF'
import os
import sys

args = sys.argv[1:]
if "--checksums" in args:
    if os.environ.get("RM_FAIL_CHK") == "1":
        sys.exit(1)
    mode = "checksums"
elif "--notes" in args:
    if os.environ.get("RM_FAIL_NOTES") == "1":
        sys.exit(1)
    mode = "notes"
else:
    sys.exit(2)
out = args[args.index("--output") + 1]
skip = {"--output", "--version", out}
version = args[args.index("--version") + 1] if "--version" in args else ""
assets = [a for a in args if a not in skip and not a.startswith("--")
          and a != version]
with open(out, "w", encoding="utf-8") as fh:
    if mode == "checksums":
        for a in assets:
            fh.write(f"0  {a}\n")
    else:
        fh.write(f"version={version}\n")
EOF

export STUB_LOG="${LOG}" PATH="${STUB}:${PATH}"

ok() { printf 'ok   %s\n' "$*"; }
bad() { printf 'FAIL %s\n' "$*"; fails=$((fails + 1)); }

run()
{
    ( cd "${FX}" && bash ci/gates/release-sign.sh "$@" ) 2>&1
}

check()
{
    local name="$1" want="$2" got="$3" out="$4" needle="$5"
    if [ "${got}" -ne "${want}" ]; then
        bad "${name}（rc=${got}，期望 ${want}）"
        printf '%s\n' "${out}" >&2
        return 0
    fi
    case "${out}" in
    *"${needle}"*) ok "${name}" ;;
    *) bad "${name}（输出缺「${needle}」）"; printf '%s\n' "${out}" >&2 ;;
    esac
}

# 正向：probe 真签+验签
: >"${LOG}"
out="$(run probe)"; rc=$?
check "probe 正向退 0" 0 "${rc}" "${out}" "签名能力自检通过"
grep -q -- '--detach-sign' "${LOG}" && ok "probe 实际调用签名" || bad "probe 未签名"
grep -q -- '--verify' "${LOG}" && ok "probe 调用验签" || bad "probe 未验签"

# 正向：key 导出公钥
out="$(run key --ver 1.0.0)"; rc=$?
check "key 正向退 0" 0 "${rc}" "${out}" "已导出发行公钥: agent-linux-1.0.0-gpg-key.asc"
if [ -s "${FX}/agent-linux-1.0.0-gpg-key.asc" ]; then
    ok "公钥非空落盘"
else
    bad "公钥为空"
fi

# 正向：artifacts 签 RPM 与 5 份物料
printf 'rpm-a\n' >"${FX}/dist/rpm/a.rpm"
printf 'rpm-b\n' >"${FX}/dist/rpm/b.rpm"
for f in "agent-linux-sdk-1.0.0.tar.gz" "airy-flash-1.0.0.pyz" \
         "agent-linux-1.0.0.tar.xz" "agent-linux-1.0.0-airy-defconfig.tar.xz" \
         "agent-linux-1.0.0-abi-report.md"; do
    printf 'payload\n' >"${FX}/${f}"
done
out="$(run artifacts --ver 1.0.0)"; rc=$?
check "artifacts 正向退 0" 0 "${rc}" "${out}" "已签名 7 份物料"
missing=0
for f in dist/rpm/a.rpm dist/rpm/b.rpm "agent-linux-sdk-1.0.0.tar.gz" \
         "airy-flash-1.0.0.pyz" "agent-linux-1.0.0.tar.xz" \
         "agent-linux-1.0.0-airy-defconfig.tar.xz" \
         "agent-linux-1.0.0-abi-report.md"; do
    [ -s "${FX}/${f}.asc" ] || missing=$((missing + 1))
done
[ "${missing}" -eq 0 ] && ok "每份物料均有 .asc" || bad "缺 ${missing} 份 .asc"

# 正向：manifest 生成摘要与 notes 并签名
out="$(run manifest --ver 1.0.0 --tag v1.0.0)"; rc=$?
check "manifest 正向退 0" 0 "${rc}" "${out}" "agent-linux-1.0.0-release-notes.md.asc"
SUM="${FX}/agent-linux-1.0.0.sha256sum"
NOTES="${FX}/agent-linux-1.0.0-release-notes.md"
if [ -s "${SUM}" ] && [ -s "${SUM}.asc" ] &&
   [ -s "${NOTES}" ] && [ -s "${NOTES}.asc" ]; then
    ok "摘要与 notes 均已签"
else
    bad "摘要/notes 或其 .asc 缺失"
fi
grep -qF 'agent-linux-sdk-1.0.0.tar.gz' "${SUM}" &&
    ok "摘要覆盖 SDK" || bad "摘要缺 SDK"
if grep -qF 'oci-image-' "${SUM}"; then
    bad "摘要混入未挂发布页的 OCI tar，sha256sum -c 会误报缺件"
else
    ok "摘要不纳入未发布的 OCI tar"
fi
grep -qxF 'version=1.0.0' "${NOTES}" &&
    ok "notes 版本正确" || bad "notes 版本不符"

# 负向：参数与用法
out="$(run)"; rc=$?
check "缺子命令退 5" 5 "${rc}" "${out}" "用法:"
out="$(run bogus)"; rc=$?
check "未知子命令退 5" 5 "${rc}" "${out}" "用法:"
out="$(run probe --bogus)"; rc=$?
check "未知参数判负" 1 "${rc}" "${out}" "未知参数: --bogus"
out="$(run --help)"; rc=$?
check "帮助退 0" 0 "${rc}" "${out}" "用法:"
out="$(run key)"; rc=$?
check "key 缺 --ver 退 5" 5 "${rc}" "${out}" "缺少 --ver"
out="$(run artifacts)"; rc=$?
check "artifacts 缺 --ver 退 5" 5 "${rc}" "${out}" "缺少 --ver"
out="$(run manifest --ver 1.0.0)"; rc=$?
check "manifest 缺 --tag 退 5" 5 "${rc}" "${out}" "缺少 --tag"

# 负向：gpg 能力与物料
out="$(GPG_VERIFY_FAIL=1 run probe)"; rc=$?
check "验签失败判负" 1 "${rc}" "${out}" "签名自检失败：私钥不可用"
mkdir -p "${tmp}/nogpg"
for c in basename dirname mktemp rm cp sed cat; do
    ln -sf "$(command -v "${c}")" "${tmp}/nogpg/${c}"
done
out="$(cd "${FX}" && PATH="${tmp}/nogpg" /usr/bin/bash \
    ci/gates/release-sign.sh probe 2>&1)"; rc=$?
check "缺 gpg 判负" 1 "${rc}" "${out}" "缺少命令: gpg"
out="$(GPG_SIGN_FAIL=1 run artifacts --ver 1.0.0)"; rc=$?
check "签名失败判负" 1 "${rc}" "${out}" "签名失败: dist/rpm/a.rpm"
rm -f "${FX}/agent-linux-1.0.0-abi-report.md"
out="$(run artifacts --ver 1.0.0)"; rc=$?
check "缺待签文件判负" 1 "${rc}" "${out}" "缺少待签文件: agent-linux-1.0.0-abi-report.md"
printf 'payload\n' >"${FX}/agent-linux-1.0.0-abi-report.md"

# 负向：公钥导出
out="$(GPG_NO_KEY=1 run key --ver 1.0.0)"; rc=$?
check "无私钥判负" 1 "${rc}" "${out}" "密钥环里没有私钥，无法导出发行公钥"
out="$(GPG_EXPORT_FAIL=1 run key --ver 1.0.0)"; rc=$?
check "导出失败判负" 1 "${rc}" "${out}" "导出公钥失败"
out="$(GPG_EMPTY_EXPORT=1 run key --ver 1.0.0)"; rc=$?
check "空公钥判负" 1 "${rc}" "${out}" "导出的公钥为空: agent-linux-1.0.0-gpg-key.asc"

# 负向：清单生成
out="$(RM_FAIL_CHK=1 run manifest --ver 1.0.0 --tag v1.0.0)"; rc=$?
check "摘要清单失败判负" 1 "${rc}" "${out}" "生成摘要清单失败"
out="$(RM_FAIL_NOTES=1 run manifest --ver 1.0.0 --tag v1.0.0)"; rc=$?
check "notes 失败判负" 1 "${rc}" "${out}" "生成 release notes 失败"

if [ "${fails}" -ne 0 ]; then
    printf 'test_release_sign: %d 项失败\n' "${fails}"
    exit 1
fi
printf 'test_release_sign: 全部通过\n'
