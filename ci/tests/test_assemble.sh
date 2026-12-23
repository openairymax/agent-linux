#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/test_assemble.sh — ci/gates/assemble.sh 的分支回归
#
# 钉住的判据：
#   负向：必填缺失、完整组装缺 --media/--iso-base、--rpms-only 与
#         --acceptance 互斥均退 5；基础 ISO 缺失、容器内组装失败退 1。
#   正向：隔离 FX 树内用假 docker 捕获实参，完整组装传递 /src、/out、
#         /media 与工具链包清单（经环境变量传入，含括号的能力名不进入
#         bash -c 脚本文本）；--rpms-only 不挂 /media，追加 --skip-iso
#         与 --spec-dir，且无 --iso-base。
#
# 用法: bash ci/tests/test_assemble.sh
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

mkdir -p "${FX}/ci/gates" "${FX}/ci/lib" "${FX}/ci/container" \
    "${tmp}/src" "${tmp}/media" "${tmp}/cache" "${tmp}/out" "${tmp}/bin"
cp "${ROOT}/ci/gates/assemble.sh" "${FX}/ci/gates/"
for f in log.sh profile.sh progress.sh; do
    cp "${ROOT}/ci/lib/${f}" "${FX}/ci/lib/"
done
printf '# 工具链包清单\nfake-pkg-a\nfake-pkg-b\npkgconfig(demo)\n' \
    >"${FX}/ci/container/build-packages.txt"
printf 'iso' >"${tmp}/media/base.iso"

cat >"${tmp}/bin/docker" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" >"${FAKE_DOCKER_LOG}"
exit "${FAKE_DOCKER_RC:-0}"
EOF
chmod 755 "${tmp}/bin/docker"
printf '#!/bin/sh\nexec %s 0.05\n' "$(command -v sleep)" >"${tmp}/bin/sleep"
chmod 755 "${tmp}/bin/sleep"

run()
{
    PATH="${tmp}/bin:${PATH}" FAKE_DOCKER_LOG="${tmp}/docker.log" \
        FAKE_DOCKER_RC="${1:-0}" \
        bash "${FX}/ci/gates/assemble.sh" "${@:2}" 2>&1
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

out="$(run 0 --src "${tmp}/src" --out "${tmp}/out" --dnf-cache "${tmp}/cache")"; rc=$?
check "缺必填退 5" 5 "${rc}" "${out}" "--image/--src/--out/--dnf-cache 均为必填"

out="$(run 0 --image img --src "${tmp}/src" --out "${tmp}/out" \
    --dnf-cache "${tmp}/cache")"; rc=$?
check "完整组装缺介质参数退 5" 5 "${rc}" "${out}" "--media/--iso-base 为必填"

out="$(run 0 --image img --src "${tmp}/src" --out "${tmp}/out" \
    --dnf-cache "${tmp}/cache" --rpms-only --acceptance)"; rc=$?
check "rpms-only 与 acceptance 互斥" 5 "${rc}" "${out}" "--rpms-only 与 --acceptance 互斥"

out="$(run 0 --image img --src "${tmp}/src" --out "${tmp}/out" \
    --media "${tmp}/media" --iso-base nope.iso --dnf-cache "${tmp}/cache")"; rc=$?
check "基础 ISO 缺失退 1" 1 "${rc}" "${out}" "基础 ISO 不存在"

out="$(run 9 --image img --src "${tmp}/src" --out "${tmp}/out" \
    --media "${tmp}/media" --iso-base base.iso --dnf-cache "${tmp}/cache")"; rc=$?
check "容器内组装失败退 1" 1 "${rc}" "${out}" "容器内组装失败"

out="$(run 0 --image img --src "${tmp}/src" --out "${tmp}/out" \
    --media "${tmp}/media" --iso-base base.iso --dnf-cache "${tmp}/cache")"; rc=$?
check "完整组装退 0" 0 "${rc}" "${out}" "组装完成"
grep -qx -- "${tmp}/src:/src:ro" "${tmp}/docker.log" &&
    grep -qx -- "${tmp}/out:/out" "${tmp}/docker.log" &&
    grep -qx -- "${tmp}/media:/media:ro" "${tmp}/docker.log" &&
    grep -qx -- 'AIRYMAX_PKGS=fake-pkg-a fake-pkg-b pkgconfig(demo)' \
        "${tmp}/docker.log" &&
    [ "$(grep -c -- 'pkgconfig(demo)' "${tmp}/docker.log")" -eq 1 ] &&
    grep -qx -- '--iso-base' "${tmp}/docker.log" &&
    grep -qx -- "/media/base.iso" "${tmp}/docker.log" &&
    ok "完整组装挂载与环境已透传" || bad "完整组装参数不完整"

out="$(run 0 --image img --src "${tmp}/src" --out "${tmp}/out" \
    --dnf-cache "${tmp}/cache" --rpms-only)"; rc=$?
check "--rpms-only 退 0" 0 "${rc}" "${out}" "组装完成"
grep -qx -- '--skip-iso' "${tmp}/docker.log" &&
    grep -qx -- '--spec-dir' "${tmp}/docker.log" &&
    ! grep -qx -- '--iso-base' "${tmp}/docker.log" &&
    ok "--rpms-only 跳过 ISO 与内核" || bad "--rpms-only 参数不符"

if [ "${fails}" -eq 0 ]; then
    printf '== %s passed ==\n' "$(basename "$0")"
fi
exit $((fails > 0 ? 1 : 0))
