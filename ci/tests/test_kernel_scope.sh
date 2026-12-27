#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/test_kernel_scope.sh — kernel-scope 门禁的分支回归
#
# 判据读的是内核子仓的提交历史与一份策略文件，两者都在真实树里易变；只有
# 临时仓能把分支钉死：卡片集内、授权集内、白名单外、新增 CONFIG_*、上游
# 同步豁免（逐字一致、再被 Airymax 改、上游删除同删）、基线不可达、上游
# 基线未配对或不可达、子模块未检出、策略文件缺席，逐条钉死退出码与判据名。
#
# 用法: bash ci/tests/test_kernel_scope.sh
# 退出码: 0 全部通过；1 有断言失败。
# ===========================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
PY="${ROOT}/ci/checks/kernel_scope.py"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
fails=0
POL="${tmp}/policy.toml"

mkpol()
{
    local extra=""

    if [ "$#" -ge 3 ]; then
        extra="upstream_prev = \"$2\"
upstream = \"$3\""
    fi
    cat >"${POL}" <<EOF
schema = 1
base = "$1"
${extra}
allow = ["kernel/drivers/demo.c", "kernel/drivers/Kconfig", "kernel/drivers/.kunitconfig"]
[[grant]]
path = "kernel/drivers/gpu/demo.c"
source = "§17.24.9"
EOF
}

build()
{
    REPO="${tmp}/$1"
    git init -q "${REPO}"
    git -C "${REPO}" config user.email t@example.invalid
    git -C "${REPO}" config user.name tester
    mkdir -p "${REPO}/drivers/gpu"
    printf 'static int demo;\n' >"${REPO}/drivers/demo.c"
    printf 'static int gpu;\n' >"${REPO}/drivers/gpu/demo.c"
    printf 'static int plain;\n' >"${REPO}/drivers/plain.c"
    : >"${REPO}/drivers/Kconfig"
    : >"${REPO}/drivers/.kunitconfig"
    git -C "${REPO}" add -A
    git -C "${REPO}" commit -q -m init
    BASE="$(git -C "${REPO}" rev-parse HEAD)"
    MAIN="$(git -C "${REPO}" symbolic-ref --short HEAD)"
    mkpol "${BASE}"
}

commit_all()
{
    git -C "${REPO}" add -A
    git -C "${REPO}" commit -q -m "$1"
}

# 造一个「上游出过一个提交、父仓已把上游合入」的形态：up 分支是上游侧的
# 提交，主分支回到基线；调用方再在主分支上落与上游相同的改动并跑门禁。
upstream_repo()
{
    build "$1"
    git -C "${REPO}" checkout -q -b up
    printf 'static int up;\n' >"${REPO}/drivers/up.c"
    commit_all "upstream"
    UP="$(git -C "${REPO}" rev-parse HEAD)"
    git -C "${REPO}" checkout -q "${MAIN}"
    mkpol "${BASE}" "${BASE}" "${UP}"
}

change()
{
    printf '%s\n' "$2" >>"${REPO}/$1"
    git -C "${REPO}" add -A
    git -C "${REPO}" commit -q -m "$3"
}

run()
{
    out="$(python3 "${PY}" --root "${REPO}" --kernel "${REPO}" --policy "${POL}" "$@" 2>&1)"
    code=$?
}

assert()
{
    local label="$1" want="$2" needle="$3"

    if [ "${code}" -eq "${want}" ] && grep -qF <<<"${out}" "${needle}"; then
        printf 'ok   %s\n' "${label}"
        return 0
    fi
    printf 'FAIL %s（rc=%s，期望 %s，判据「%s」）\n' "${label}" "${code}" "${want}" "${needle}"
    printf '%s\n' "${out}" >&2
    fails=$((fails + 1))
}

build pos
change drivers/demo.c 'static int more;' "card"
run
assert "卡片集内路径放行" 0 "允许集命中 1"

build grant
change drivers/gpu/demo.c 'static int more;' "grant"
run
assert "授权集路径放行" 0 "授权集命中 1"

build bad
change drivers/other.c 'static int other;' "outside"
run
assert "白名单外文件判负" 1 "命中: 无"

build cfg
change drivers/Kconfig 'CONFIG_FOO=y' "config"
run
assert "Kconfig 新增 CONFIG_ 判负" 1 "新增 CONFIG_ CONFIG_FOO=y"

# 测试配置片段不是开关：`.kunitconfig` 只选择既有符号，判据不该把它算成
# 「往内核里加了配置项」。
build kunit
change drivers/.kunitconfig 'CONFIG_DEBUG_FS=y' "kunit"
run
assert "测试片段不判新增 CONFIG_" 0 "新增 CONFIG_ 0"

# 上游同步豁免：抬稳定基线时上游 delta 会带进数千个文件，HEAD 与上游新基线
# 逐字相同的路径判「上游同步」而不判越界；被 Airymax 再改过的、以及上游删
# 且 HEAD 同删的，分别走判负与豁免两条路。
upstream_repo sync
printf 'static int up;\n' >"${REPO}/drivers/up.c"
commit_all "sync"
run
assert "上游同步逐字一致放行" 0 "上游同步 1"

printf 'static int up;\nstatic int local;\n' >"${REPO}/drivers/up.c"
commit_all "custom"
run
assert "上游文件再被 Airymax 改仍判负" 1 "命中: 无"

upstream_repo del
git -C "${REPO}" checkout -q up
git -C "${REPO}" rm -q drivers/plain.c
commit_all "upstream delete"
UP="$(git -C "${REPO}" rev-parse HEAD)"
git -C "${REPO}" checkout -q "${MAIN}"
mkpol "${BASE}" "${BASE}" "${UP}"
git -C "${REPO}" rm -q drivers/plain.c
commit_all "delete too"
run
assert "上游删除且 HEAD 同删放行" 0 "上游同步 1"

build badpair
cat >"${tmp}/pair.toml" <<EOF
schema = 1
base = "${BASE}"
upstream = "${BASE}"
allow = ["kernel/drivers/demo.c"]
EOF
run --policy "${tmp}/pair.toml"
assert "上游基线缺配对退 5" 5 "成对声明"

build unreach_up
mkpol "${BASE}" "${BASE}" "0123456789abcdef0123456789abcdef01234567"
run
assert "上游基线不可达退 3" 3 "上游基线不可达"

build unreach
run --base 0123456789abcdef0123456789abcdef01234567
assert "基线不可达退 3" 3 "不可达"

# 云端浅检出的形态：基线在检出深度之外，`--fetch` 允许门禁按 SHA 补取。
# 临时仓没有 origin，补取必然失败——此时仍须退 3，把「取不到」与「合规」
# 分开，而不是让补取逻辑把判据吞掉。
build shallow
run --fetch --base 0123456789abcdef0123456789abcdef01234567
assert "补取失败仍退 3" 3 "不可达"

build nogit
run --kernel "${tmp}/missing"
assert "子模块未检出退 3" 3 "未检出"

build nopol
run --policy "${tmp}/absent.toml"
assert "策略文件缺席退 5" 5 "策略文件不存在"

build clean
run
assert "无改动退 0" 0 "0 个改动文件"

run --bogus
assert "未知参数退 5" 5 "未知参数"

out="$(python3 "${PY}" --help 2>&1)"
code=$?
assert "帮助含用法行" 0 "用法:"

if [ "${fails}" -ne 0 ]; then
    printf 'test_kernel_scope: %d 项失败\n' "${fails}"
    exit 1
fi
printf 'test_kernel_scope: 全部通过\n'
