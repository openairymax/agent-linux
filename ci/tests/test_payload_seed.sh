#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/test_payload_seed.sh — ci/gates/payload-seed.sh 的分支回归
#
# 探针要对着实时上游取数，测试里用假 curl 顶替：它把请求的 URL 写进目标
# 文件，于是「上游变了」可以用一个盐模拟。断言五条：同输入同指纹、换架构
# 换指纹、上游变则指纹变、上游不可达时退 0 且不预热、批量探针按架构各出
# 一份缺失清单。取层侧复用假 oras，判据是完成标记只在整层校验通过后出现。
#
# 回收侧由假 curl 分流：Packages API 的请求交给一个冒牌端点，版本表从假
# oras 的目录布局反推（见 fake_oras.sh），其余请求仍按探针的 repomd 应答。
#
# 用法: bash ci/tests/test_payload_seed.sh
# 退出码: 0 全部通过；1 有断言失败。
# ===========================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
GATE="${ROOT}/ci/gates/payload-seed.sh"
PUB="${ROOT}/ci/gates/payload-publish.sh"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
fails=0

ok()
{
    printf 'ok   %s\n' "$*"
}

bad()
{
    printf 'FAIL %s\n' "$*"
    fails=$((fails + 1))
}

mkdir -p "${tmp}/store"
# shellcheck source=lib/fake_oras.sh
. "${ROOT}/ci/tests/lib/fake_oras.sh"
fake_oras_install "${tmp}/bin"

# 冒牌 GitHub Packages API：存储沿用假 oras 的布局（每个 tag 一个目录，
# manifest 注解另存 .meta/<key>.json），摘要相同的 tag 并成一个版本，与 ghcr
# 一致；版本 id 取摘要的 cksum，列表与删除按同一算法对上号，不依赖次序。
# 应答与真 curl 同一形状：响应体写标准输出、状态码缀在末三位。DELETE 回 204
# 并摘掉该版本全部 tag 的目录；FAKE_DELETE_FAIL=1 回 403。
cat >"${tmp}/packages-api.sh" <<'EOF'
#!/bin/sh
method="$1"
url="$2"
store="${FAKE_STORE:-/nonexistent}"
list="$(mktemp)"
trap 'rm -f "${list}"' EXIT
set -- $(printf '%s' "${url}" | sed -n 's#.*/orgs/\([^/?]*\)/packages/container/\([^/?]*\)/versions\(/[^?]*\)\?.*#\1 \2 \3#p')
owner="$1"
pkg="$2"
prefix="ghcr.io_${owner}_${pkg}_"
for d in "${store}/${prefix}"*; do
    [ -d "${d}" ] || continue
    if [ -f "${store}/.meta/${d##*/}.json" ]; then
        digest="$(sha256sum "${store}/.meta/${d##*/}.json" | cut -d' ' -f1)"
    else
        # 无注解的层没有 manifest 可算摘要，各算一个版本：并成一个会让
        # 回收端把不相干的 tag 当成同版本而拒绝删除。
        digest="$(printf '%s' "${d}" | sha256sum | cut -d' ' -f1)"
    fi
    printf '%s %s\n' "${digest}" "${d#"${store}/${prefix}"}" >>"${list}"
done
sort -o "${list}" "${list}"
vid_of()
{
    printf '%s' "$1" | cksum | cut -d' ' -f1
}
if [ "${method}" = "GET" ]; then
    printf '['
    first=1
    cur=""
    tags=""
    flush()
    {
        [ -n "${cur}" ] || return 0
        [ "${first}" -eq 1 ] || printf ','
        first=0
        printf '{"id":%s,"name":"sha256:%s","metadata":{"package_type":"container","container":{"tags":[%s]}}}' \
            "$(vid_of "${cur}")" "${cur}" "${tags}"
    }
    while read -r digest tag; do
        if [ "${digest}" != "${cur}" ]; then
            flush
            cur="${digest}"
            tags=""
        fi
        [ -z "${tags}" ] || tags="${tags},"
        tags="${tags}\"${tag}\""
    done <"${list}"
    flush
    printf ']\n200'
    exit 0
fi
found=""
while read -r digest _; do
    [ "$(vid_of "${digest}")" = "${3#/}" ] && found="${digest}"
done <"${list}"
if [ -z "${found}" ]; then
    printf '{"message":"Not Found"}404'
    exit 0
fi
if [ -n "${FAKE_DELETE_FAIL:-}" ]; then
    printf '{"message":"Resource not accessible by integration"}403'
    exit 0
fi
while read -r digest tag; do
    [ "${digest}" = "${found}" ] || continue
    rm -rf "${store}/${prefix}${tag}" "${store}/.meta/${prefix}${tag}.json"
done <"${list}"
printf '204'
EOF
chmod 755 "${tmp}/packages-api.sh"
export FAKE_PACKAGES_API="${tmp}/packages-api.sh"

cat >"${tmp}/bin/curl" <<'EOF'
#!/bin/sh
out=""
url=""
method="GET"
while [ $# -gt 0 ]; do
    case "$1" in
    -o) out="$2"; shift 2 ;;
    -X) method="$2"; shift 2 ;;
    -H|-w|-d|--max-time|--retry) shift 2 ;;
    -*) shift ;;
    *) url="$1"; shift ;;
    esac
done
[ -n "${FAKE_CURL_FAIL:-}" ] && exit 22
case "${url}" in
*/packages/container/*/versions*) exec sh "${FAKE_PACKAGES_API}" "${method}" "${url}" ;;
esac
printf '<repomd>%s%s</repomd>\n' "${FAKE_CURL_SALT:-}" "${url}" >"${out}"
exit 0
EOF
chmod 755 "${tmp}/bin/curl"

run()
{
    FAKE_STORE="${FAKE_STORE:-${tmp}/store}" FAKE_CURL_FAIL="${FAKE_CURL_FAIL:-}" \
        FAKE_CURL_SALT="${FAKE_CURL_SALT:-}" PATH="${tmp}/bin:${PATH}" \
        bash "${GATE}" "$@" 2>&1
}

tag_of()
{
    sed -n 's/^tag=//p' "$1" | head -1
}

run probe --arch x86_64 --output "${tmp}/o1" >/dev/null
t1="$(tag_of "${tmp}/o1")"
case "${t1}" in
seed-x86_64-*) ok "探针产出 seed-x86_64 tag" ;;
*) bad "探针 tag 形状不符: ${t1:-空}" ;;
esac

run probe --arch x86_64 --output "${tmp}/o2" >/dev/null
t2="$(tag_of "${tmp}/o2")"
[ "${t1}" = "${t2}" ] && ok "同输入同指纹" || bad "同输入指纹漂移（${t1} vs ${t2}）"

run probe --arch aarch64 --output "${tmp}/o3" >/dev/null
t3="$(tag_of "${tmp}/o3")"
[ "${t1}" != "${t3}" ] && ok "换架构换指纹" || bad "换架构指纹未变（${t3}）"

FAKE_CURL_SALT=v2 run probe --arch x86_64 --output "${tmp}/o4" >/dev/null
t4="$(tag_of "${tmp}/o4")"
[ "${t1}" != "${t4}" ] && ok "上游变则指纹变" || bad "上游变指纹未变（${t4}）"

out="$(FAKE_CURL_FAIL=1 run probe --arch x86_64 --output "${tmp}/o5")"
rc5=$?
t5="$(tag_of "${tmp}/o5")"
if [ "${rc5}" = "0" ] && [ -z "${t5}" ]; then
    ok "上游不可达退 0 且不预热"
else
    bad "上游不可达处理不符（tag=${t5:-空}）"
    printf '%s\n' "${out}" >&2
fi

# 批量探针：两架构各出一份指纹、各报一次缺失。预热作业按这一份缺失清单
# 决定只对缺的那一架构恢复缓存，故聚合键与逐架构键都要在场。
run probe --arch x86_64 --arch aarch64 --output "${tmp}/o6" >/dev/null
t6x="$(sed -n 's/^tag_x86_64=//p' "${tmp}/o6" | head -1)"
t6a="$(sed -n 's/^tag_aarch64=//p' "${tmp}/o6" | head -1)"
miss6="$(sed -n 's/^missing_archs=//p' "${tmp}/o6" | head -1)"
if [ "${t6x}" = "${t1}" ] && [ "${t6a}" = "${t3}" ]; then
    ok "批量探针按架构各出一份指纹"
else
    bad "批量探针指纹不符（${t6x:-空} / ${t6a:-空}）"
fi
[ "${miss6}" = "x86_64 aarch64" ] &&
    ok "批量探针给出逐架构缺失清单" ||
    bad "缺失清单不符（${miss6:-空}）"

out="$(run fetch --dir "${tmp}/multi" --arch x86_64 --arch aarch64)"
if [ "$?" = "5" ] && [ ! -d "${tmp}/multi" ]; then
    ok "取层拒绝多架构"
else
    bad "取层未拒绝多架构"
    printf '%s\n' "${out}" >&2
fi

mkdir -p "${tmp}/pkg"
printf 'a' >"${tmp}/pkg/a.rpm"
printf 'bb' >"${tmp}/pkg/b.rpm"
sum_a="$(sha256sum "${tmp}/pkg/a.rpm" | cut -d' ' -f1)"
sum_b="$(sha256sum "${tmp}/pkg/b.rpm" | cut -d' ' -f1)"
{
    printf '# AirymaxOS payload manifest\narch=x86_64\ncount=2\n'
    printf 'rpm %s a.rpm\n' "${sum_a}"
    printf 'rpm %s b.rpm\n' "${sum_b}"
} >"${tmp}/man.txt"

PATH="${tmp}/bin:${PATH}" FAKE_STORE="${tmp}/store" bash "${PUB}" push \
    --dir "${tmp}/pkg" --manifest "${tmp}/man.txt" --tag "${t1}" \
    --ref "ghcr.io/x/y" >/dev/null 2>&1

out="$(run fetch --dir "${tmp}/pool" --arch x86_64 --ref "ghcr.io/x/y")"
if [ -f "${tmp}/pool/.seed-complete" ]; then
    ok "整层校验通过后写完成标记"
else
    bad "未写完成标记"
    printf '%s\n' "${out}" >&2
fi

out="$(run fetch --dir "${tmp}/pool" --arch x86_64 --ref "ghcr.io/x/y")"
case "${out}" in
*已完整*) ok "已有完成标记则跳过取层" ;;
*) bad "未跳过取层"; printf '%s\n' "${out}" >&2 ;;
esac

out="$(run fetch --dir "${tmp}/pool2" --arch riscv64 --ref "ghcr.io/x/y")"
if [ "$?" = "0" ] && [ ! -f "${tmp}/pool2/.seed-complete" ]; then
    ok "层不存在时不写标记且退 0"
else
    bad "层不存在时行为不符"
    printf '%s\n' "${out}" >&2
fi

# 预热只推已有字节，判据是池的输入标签与实时指纹一致：标签对得上才推，
# 上游在两次之间变过就把旧字节挂在旧 key 上，取层构建会整层丢弃。
out="$(run warm --dir "${tmp}/pkg" --arch x86_64 --ref "ghcr.io/x/y")"
rc=$?
case "${out}" in
*无输入标签*) ok "池无输入标签时不预热" ;;
*) bad "无标签时未跳过（rc=${rc}）"; printf '%s\n' "${out}" >&2 ;;
esac

out="$(run warm --dir "${tmp}/pool" --arch x86_64 --ref "ghcr.io/x/y")"
rc=$?
if [ "${rc}" = "0" ] && case "${out}" in *跳过推送*) true ;; *) false ;; esac; then
    ok "标签一致时按当前指纹预热"
else
    bad "标签一致时未预热（rc=${rc}）"
    printf '%s\n' "${out}" >&2
fi

mkdir -p "${tmp}/stale"
cp -p "${tmp}/pool/a.rpm" "${tmp}/stale/"
printf 'tag=seed-x86_64-0000000000000000\nkey=0\n' >"${tmp}/stale/.input-key"
out="$(run warm --dir "${tmp}/stale" --arch x86_64 --ref "ghcr.io/x/y")"
case "${out}" in
*"本轮不预热"*) ok "标签陈旧时不预热" ;;
*) bad "标签陈旧时仍然推送"; printf '%s\n' "${out}" >&2 ;;
esac

mkdir -p "${tmp}/empty"
cp -p "${tmp}/pool/.input-key" "${tmp}/empty/"
out="$(run warm --dir "${tmp}/empty" --arch x86_64 --ref "ghcr.io/x/y")"
case "${out}" in
*"池内没有 RPM"*) ok "空池不预热" ;;
*) bad "空池仍然推送"; printf '%s\n' "${out}" >&2 ;;
esac

missing_of()
{
    sed -n 's/^missing=//p' "$1" | head -1
}

# 层存在时不应该再起预热（整池恢复约 2.5 GB，上游一天只变几批）。x86_64 的
# 层在前面的用例里已经推过，riscv64 的没有。
run probe --arch x86_64 --check --ref "ghcr.io/x/y" --output "${tmp}/c1" >/dev/null
[ "$(missing_of "${tmp}/c1")" = "0" ] &&
    ok "层已存在时 probe 报告无需预热" ||
    bad "层已存在时 missing 不为 0（$(missing_of "${tmp}/c1")）"

run probe --arch riscv64 --check --ref "ghcr.io/x/y" --output "${tmp}/c2" >/dev/null
[ "$(missing_of "${tmp}/c2")" = "1" ] &&
    ok "层缺失时 probe 报告需要预热" ||
    bad "层缺失时 missing 不为 1（$(missing_of "${tmp}/c2")）"

# ─── 回收（§18.8.5）：seed 层按架构留最近 KEEP 个，build- 层一个不删 ───
mkdir -p "${tmp}/gcstore/.meta"

gd()
{
    printf '%s/gcstore/%s' "${tmp}" "$(printf '%s' "ghcr.io/x/y:$1" | tr '/:' '__')"
}

# 直接摆 store 而不走 push：回收只读 manifest 注解与 tag 列表，用推送造样本
# 会让全部层落在同一秒里，先后次序不可断言。
seed_layer()
{
    local tag="$1" at="${2:-}" meta
    mkdir -p "$(gd "${tag}")"
    [ -n "${at}" ] || return 0
    meta="${tmp}/gcstore/.meta/$(printf '%s' "ghcr.io/x/y:${tag}" | tr '/:' '__').json"
    printf '{"annotations":{"org.openairymax.payload.created":"%s"},"layers":[]}\n' \
        "${at}" >"${meta}"
}

build_layer()
{
    mkdir -p "$(gd "$1")"
}

gc_run()
{
    FAKE_STORE="${tmp}/gcstore" FAKE_DELETE_FAIL="${FAKE_DELETE_FAIL:-}" \
        PATH="${tmp}/bin:${PATH}" bash "${GATE}" gc --ref "ghcr.io/x/y" "$@" 2>&1
}

n=0
while [ "${n}" -lt 6 ]; do
    seed_layer "seed-x86_64-000000000000000${n}" "2026-11-0$((n + 1))T00:00:00Z"
    n=$((n + 1))
done
seed_layer seed-aarch64-00000000000000aa 2026-10-01T00:00:00Z
seed_layer seed-aarch64-00000000000000bb 2026-10-02T00:00:00Z
build_layer build-0.0.4-00000000000000c1
build_layer build-0.0.3-00000000000000c2

out="$(gc_run --dry-run)"
if [ "$?" = "0" ] && [ -d "$(gd seed-x86_64-0000000000000000)" ] &&
    case "${out}" in *待删*) true ;; *) false ;; esac; then
    ok "dry-run 只报告待删，不动任何层"
else
    bad "dry-run 改动或未报告待删"
    printf '%s\n' "${out}" >&2
fi

out="$(gc_run)"
rc=$?
if [ "${rc}" = "0" ] &&
    [ ! -d "$(gd seed-x86_64-0000000000000000)" ] &&
    [ ! -d "$(gd seed-x86_64-0000000000000001)" ] &&
    [ -d "$(gd seed-x86_64-0000000000000002)" ] &&
    [ -d "$(gd seed-x86_64-0000000000000005)" ]; then
    ok "每架构留最近 4 个 seed 层"
else
    bad "seed 层保留不符（rc=${rc}）"
    printf '%s\n' "${out}" >&2
fi

if [ -d "$(gd seed-aarch64-00000000000000aa)" ] &&
    [ -d "$(gd seed-aarch64-00000000000000bb)" ]; then
    ok "架构之间互不影响"
else
    bad "aarch64 的层被 x86_64 的配额牵连"
fi

if [ -d "$(gd build-0.0.4-00000000000000c1)" ] &&
    [ -d "$(gd build-0.0.3-00000000000000c2)" ]; then
    ok "build- 层不参与回收"
else
    bad "build- 层被删除"
fi

# 没有创建时间注解的层排在同架构最后：无法证明新鲜的层先让位。
n=0
while [ "${n}" -lt 4 ]; do
    seed_layer "seed-riscv64-00000000000000r${n}" "2026-11-0$((n + 1))T00:00:00Z"
    n=$((n + 1))
done
seed_layer seed-riscv64-00000000000000r9
out="$(gc_run)"
if [ "$?" = "0" ] && [ ! -d "$(gd seed-riscv64-00000000000000r9)" ] &&
    [ -d "$(gd seed-riscv64-00000000000000r0)" ]; then
    ok "无注解的层优先被回收"
else
    bad "无注解层的处理不符"
    printf '%s\n' "${out}" >&2
fi

mkdir -p "${tmp}/gcstore2"
n=0
while [ "${n}" -lt 5 ]; do
    mkdir -p "${tmp}/gcstore2/$(printf '%s' "ghcr.io/x/y:seed-x86_64-fffffffffffffff${n}" | tr '/:' '__')"
    n=$((n + 1))
done
out="$(FAKE_DELETE_FAIL=1 FAKE_STORE="${tmp}/gcstore2" PATH="${tmp}/bin:${PATH}" \
    bash "${GATE}" gc --ref "ghcr.io/x/y" --keep 2 2>&1)"
rc=$?
if [ "${rc}" = "1" ] && case "${out}" in *"删除失败"*) true ;; *) false ;; esac; then
    ok "删除被拒时回收报错而不是静默通过"
else
    bad "删除失败未报错（rc=${rc}）"
    printf '%s\n' "${out}" >&2
fi

layer_in()
{
    local store="$1" ref="$2" tag="$3" key
    key="$(printf '%s' "${ref}:${tag}" | tr '/:' '__')"
    mkdir -p "${store}/${key}" "${store}/.meta"
    [ -n "${4:-}" ] || return 0
    printf '{"annotations":{"org.openairymax.payload.created":"%s"},"layers":[]}\n' \
        "${4}" >"${store}/.meta/${key}.json"
}

# ghcr 按版本删：两个 tag 同属一个版本时，只删其中一个会把保留中的那个
# 一并删掉，回收端必须拒绝并报出同版本的 tag。
mkdir -p "${tmp}/gcstore3"
layer_in "${tmp}/gcstore3" ghcr.io/x/y seed-x86_64-00000000000000aa 2026-11-01T00:00:00Z
layer_in "${tmp}/gcstore3" ghcr.io/x/y seed-x86_64-00000000000000ab 2026-11-01T00:00:00Z
out="$(FAKE_STORE="${tmp}/gcstore3" PATH="${tmp}/bin:${PATH}" \
    bash "${GATE}" gc --ref ghcr.io/x/y --keep 1 2>&1)"
rc=$?
if [ "${rc}" = "1" ] && case "${out}" in *"同属版本"*) true ;; *) false ;; esac &&
    [ -d "${tmp}/gcstore3/ghcr.io_x_y_seed-x86_64-00000000000000aa" ] &&
    [ -d "${tmp}/gcstore3/ghcr.io_x_y_seed-x86_64-00000000000000ab" ]; then
    ok "同版本含保留 tag 时拒绝删除"
else
    bad "同版本删除保护不符（rc=${rc}）"
    printf '%s\n' "${out}" >&2
fi

out="$(FAKE_STORE="${tmp}/gcstore3" PATH="${tmp}/bin:${PATH}" \
    bash "${GATE}" gc --ref ghcr.io/x/y --keep 0 2>&1)"
rc=$?
if [ "${rc}" = "0" ] && case "${out}" in *"删除 2/2"*) true ;; *) false ;; esac &&
    [ ! -d "${tmp}/gcstore3/ghcr.io_x_y_seed-x86_64-00000000000000aa" ] &&
    [ ! -d "${tmp}/gcstore3/ghcr.io_x_y_seed-x86_64-00000000000000ab" ]; then
    ok "同版本 tag 全在计划内时删一次、两条都报已删"
else
    bad "同版本整体删除不符（rc=${rc}）"
    printf '%s\n' "${out}" >&2
fi

# 非 ghcr 的 registry 没有 Packages API，仍走 OCI 的 manifest 删除。
mkdir -p "${tmp}/gcstore4"
layer_in "${tmp}/gcstore4" registry.example/x/y seed-x86_64-00000000000000ca 2026-11-01T00:00:00Z
layer_in "${tmp}/gcstore4" registry.example/x/y seed-x86_64-00000000000000cb 2026-11-02T00:00:00Z
out="$(FAKE_STORE="${tmp}/gcstore4" PATH="${tmp}/bin:${PATH}" \
    bash "${GATE}" gc --ref registry.example/x/y --keep 1 2>&1)"
rc=$?
if [ "${rc}" = "0" ] && case "${out}" in *"删除 1/1"*) true ;; *) false ;; esac &&
    [ ! -d "${tmp}/gcstore4/registry.example_x_y_seed-x86_64-00000000000000ca" ] &&
    [ -d "${tmp}/gcstore4/registry.example_x_y_seed-x86_64-00000000000000cb" ]; then
    ok "非 ghcr registry 走 OCI manifest 删除"
else
    bad "非 ghcr registry 删除不符（rc=${rc}）"
    printf '%s\n' "${out}" >&2
fi

exit "${fails}"