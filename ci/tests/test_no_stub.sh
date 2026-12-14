#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ci/tests/test_no_stub.sh — ci/gates/no-stub.sh 的分支回归
#
# 真实树上零命中是常态，判据只能靠负例驱动：逐条造出 todo!()、unimplemented!()、
# 产品代码的 unreachable!()、unsafe 与恒 Ok(()) 的函数，断言每条都判负；再造出
# 注释、字符串、测试上下文与 vendor/ 里的同名形态，断言不误判。unsafe 的豁免另有
# 三条：登记且带 SAFETY 说明放行，缺登记、缺说明各判负。
#
# 非 Rust 三门（Go／Python／TypeScript）各有一条自述形态，负例与「注释里的不算、
# 块注释里的不算」的放行例成对出现。
#
# 用法: bash ci/tests/test_no_stub.sh
# 退出码: 0 全部通过；1 有断言失败。
# ===========================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
GATE="${ROOT}/ci/gates/no-stub.sh"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
fails=0

FX="${tmp}/fx"
mkdir -p "${FX}/ci/gates" "${FX}/ci/lib" "${FX}/ci/checks"
cp "${GATE}" "${FX}/ci/gates/no-stub.sh"
cp "${ROOT}/ci/lib/log.sh" "${FX}/ci/lib/log.sh"
cp "${ROOT}/ci/lib/dirs.sh" "${FX}/ci/lib/dirs.sh"
cp "${ROOT}/ci/lib/gate.sh" "${FX}/ci/lib/gate.sh"
cp "${ROOT}/ci/lib/__init__.py" "${FX}/ci/lib/__init__.py"
cp "${ROOT}/ci/lib/rs_src.py" "${FX}/ci/lib/rs_src.py"
cp "${ROOT}/ci/lib/scan_src.py" "${FX}/ci/lib/scan_src.py"
cp "${ROOT}/ci/checks/no_stub.py" "${FX}/ci/checks/no_stub.py"

ok()
{
    printf 'ok   %s\n' "$*"
}

bad()
{
    printf 'FAIL %s\n' "$*"
    fails=$((fails + 1))
}

run()
{
    bash "${FX}/ci/gates/no-stub.sh" "$@" 2>&1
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

fresh()
{
    rm -rf "${tmp}/src"
    mkdir -p "${tmp}/src"
}

fresh
cat >"${tmp}/src/lib.rs" <<'EOF'
//! 文档里提到 todo!()、unsafe 与 unreachable!() 都不算命中。

pub fn add(a: u8, b: u8) -> u8 {
    let note = "这个字符串里也有 todo!() 和 unsafe { }";
    println!("{note}");
    a + b
}

pub fn life<'a>(v: &'a str) -> usize {
    v.len()
}
EOF
out="$(run "${tmp}/src")"
check "合规树判通过" 0 "$?" "${out}" "0 issue(s)"

fresh
printf 'pub fn later() -> u8 {\n    todo!()\n}\n' >"${tmp}/src/a.rs"
out="$(run "${tmp}/src")"
check "todo! 判拒绝" 1 "$?" "${out}" "S001"

fresh
printf 'pub fn later() -> u8 {\n    unimplemented!()\n}\n' >"${tmp}/src/a.rs"
out="$(run "${tmp}/src")"
check "unimplemented! 判拒绝" 1 "$?" "${out}" "S002"

fresh
printf 'pub fn pick(v: Option<u8>) -> u8 {\n    match v {\n        Some(x) => x,\n        None => unreachable!(),\n    }\n}\n' >"${tmp}/src/a.rs"
out="$(run "${tmp}/src")"
check "产品代码 unreachable! 判拒绝" 1 "$?" "${out}" "S003"

fresh
mkdir -p "${tmp}/src/tests"
printf 'fn pick(v: Option<u8>) -> u8 {\n    match v {\n        Some(x) => x,\n        None => unreachable!(),\n    }\n}\n' >"${tmp}/src/tests/it.rs"
out="$(run "${tmp}/src")"
check "tests 目录的 unreachable! 放行" 0 "$?" "${out}" "0 issue(s)"

fresh
cat >"${tmp}/src/a.rs" <<'EOF'
pub fn n() -> u8 {
    1
}

#[cfg(test)]
mod tests {
    fn pick(v: Option<u8>) -> u8 {
        match v {
            Some(x) => x,
            None => unreachable!(),
        }
    }
}
EOF
out="$(run "${tmp}/src")"
check "cfg(test) 模块的 unreachable! 放行" 0 "$?" "${out}" "0 issue(s)"

fresh
printf 'pub fn boom() {\n    unsafe { std::ptr::null::<u8>(); }\n}\n' >"${tmp}/src/a.rs"
out="$(run "${tmp}/src")"
check "unsafe 判拒绝" 1 "$?" "${out}" "S004"

# 豁免要两条同时成立：登记册里有这个文件，且每处 unsafe 上方有 SAFETY 说明。
# 少任何一条都判负，且消息要指出缺的是哪条——两条都缺时按「未登记」报，
# 因为它才是必须先补的那条。
fresh
cat >"${tmp}/src/UNSAFE.md" <<'EOF'
# unsafe 豁免登记

| 文件 | 理由 |
|---|---|
| `a.rs` | 计数分配器原样转交系统分配器 |
EOF
cat >"${tmp}/src/a.rs" <<'EOF'
// SAFETY: 原样转交系统分配器，不改变指针与布局语义。
unsafe impl Send for Counter {}
EOF
out="$(run "${tmp}/src")"
check "登记且带 SAFETY 的 unsafe 放行" 0 "$?" "${out}" "0 issue(s)"

# 登记册按文件就近生效：子树里的册子只管这一段子树，条目相对册子所在目录。
# 整仓扫描时各子树各带各的册子，靠的就是这条，而不是把路径挤进一份总册。
fresh
mkdir -p "${tmp}/src/sub"
cat >"${tmp}/src/sub/UNSAFE.md" <<'EOF'
| 文件 | 理由 |
|---|---|
| `a.rs` | 子树内的计数分配器同样原样转交系统分配器 |
EOF
cat >"${tmp}/src/sub/a.rs" <<'EOF'
// SAFETY: 原样转交系统分配器，不改变指针与布局语义。
unsafe impl Send for Counter {}
EOF
out="$(run "${tmp}/src")"
check "子树册子登记后放行" 0 "$?" "${out}" "0 issue(s)"

# 上溯以仓根为界：仓外的册子不给仓内文件背书，否则谁都能在树外放一张
# 总册把整仓的 unsafe 一次性放行。
fresh
cat >"${tmp}/UNSAFE.md" <<'EOF'
| 文件 | 理由 |
|---|---|
| `src/a.rs` | 写在扫描根之外，不该生效 |
EOF
cat >"${tmp}/src/a.rs" <<'EOF'
// SAFETY: 原样转交系统分配器，不改变指针与布局语义。
unsafe impl Send for Counter {}
EOF
out="$(run "${tmp}/src")"
check "仓外的册子不生效" 1 "$?" "${out}" "UNSAFE.md"

fresh
cat >"${tmp}/src/UNSAFE.md" <<'EOF'
# unsafe 豁免登记

| 文件 | 理由 |
|---|---|
| `a.rs` | 计数分配器原样转交系统分配器 |
EOF
printf 'unsafe impl Send for Counter {}\n' >"${tmp}/src/a.rs"
out="$(run "${tmp}/src")"
check "登记但缺 SAFETY 判拒绝" 1 "$?" "${out}" "// SAFETY:"

fresh
cat >"${tmp}/src/a.rs" <<'EOF'
// SAFETY: 原样转交系统分配器，不改变指针与布局语义。
unsafe impl Send for Counter {}
EOF
out="$(run "${tmp}/src")"
check "带 SAFETY 但未登记判拒绝" 1 "$?" "${out}" "UNSAFE.md"

fresh
printf 'pub fn tick() -> Result<(), ()> {\n    Ok(())\n}\n' >"${tmp}/src/a.rs"
out="$(run "${tmp}/src")"
check "恒 Ok(()) 判拒绝" 1 "$?" "${out}" "S005"

fresh
printf 'pub fn tick(n: u8) -> Result<(), u8> {\n    if n == 0 {\n        return Ok(());\n    }\n    Err(n)\n}\n' >"${tmp}/src/a.rs"
out="$(run "${tmp}/src")"
check "有分支的 Ok(()) 放行" 0 "$?" "${out}" "0 issue(s)"

fresh
mkdir -p "${tmp}/src/vendor" "${tmp}/src/target"
printf 'pub fn later() -> u8 {\n    todo!()\n}\n' >"${tmp}/src/vendor/a.rs"
printf 'pub fn later() -> u8 {\n    todo!()\n}\n' >"${tmp}/src/target/a.rs"
out="$(run "${tmp}/src")"
check "vendor 与 target 不参与扫描" 0 "$?" "${out}" "0 issue(s)"

# 非 Rust 三门各一条自述形态，注释里的不算、字符串里的算：判据在去注释后的
# 文本上匹配，字符串保留——语料本身就写在字符串里。
fresh
printf 'package airyx\n\nfunc Later() byte {\n\tpanic("not implemented")\n}\n' \
    >"${tmp}/src/a.go"
out="$(run "${tmp}/src")"
check "Go panic 自述未实现判拒绝" 1 "$?" "${out}" "G001"

fresh
printf 'package airyx\n\nfunc Later() byte {\n\tpanic("boom")\n}\n' \
    >"${tmp}/src/a.go"
out="$(run "${tmp}/src")"
check "Go 非桩 panic 放行" 0 "$?" "${out}" "0 issue(s)"

fresh
printf 'def later():\n    # raise NotImplementedError\n    return 1\n' \
    >"${tmp}/src/a.py"
out="$(run "${tmp}/src")"
check "Python 注释里的自述放行" 0 "$?" "${out}" "0 issue(s)"

fresh
printf 'def later():\n    raise NotImplementedError\n' >"${tmp}/src/a.py"
out="$(run "${tmp}/src")"
check "Python raise NotImplementedError 判拒绝" 1 "$?" "${out}" "G002"

fresh
printf 'export function later(): void {\n  throw new Error("not implemented");\n}\n' \
    >"${tmp}/src/a.ts"
out="$(run "${tmp}/src")"
check "TypeScript throw 自述未实现判拒绝" 1 "$?" "${out}" "G003"

fresh
printf '/*\n  throw new Error("not implemented");\n*/\nexport const x = 1;\n' \
    >"${tmp}/src/a.ts"
out="$(run "${tmp}/src")"
check "TypeScript 块注释里的自述放行" 0 "$?" "${out}" "0 issue(s)"

# 守护入口按 crate 嵌套路径放置：扫描必须走到 crates/<名>/src/ 与
# crates/<名>/tests/，不能只扫工作区根下的一层。
fresh
mkdir -p "${tmp}/src/crates/airy-tui-exec/src"
printf 'fn main() -> Result<(), ()> {\n    todo!()\n}\n' \
    >"${tmp}/src/crates/airy-tui-exec/src/daemon.rs"
out="$(run "${tmp}/src")"
check "守护入口漏实现判拒绝" 1 "$?" "${out}" "S001"

fresh
mkdir -p "${tmp}/src/crates/boot-ime/tests/daemon"
printf 'fn main() {\n    todo!()\n}\n' \
    >"${tmp}/src/crates/boot-ime/tests/daemon/main.rs"
out="$(run "${tmp}/src")"
check "集成测试桩用例判拒绝" 1 "$?" "${out}" "S001"

mkdir -p "${FX}/src"
printf 'pub fn add(a: u8, b: u8) -> u8 {\n    a + b\n}\n' >"${FX}/src/lib.rs"
out="$(cd "${FX}" && bash ci/gates/no-stub.sh src 2>&1)"
check "相对路径按仓库根解析" 0 "$?" "${out}" "0 issue(s)"

out="$(run "${tmp}/nope")"
check "目录不存在退 5" 5 "$?" "${out}" "目录不存在"

out="$(run --bogus)"
check "未知参数退 5" 5 "$?" "${out}" "未知参数"

out="$(run --help)"
check "帮助退 0" 0 "$?" "${out}" "用法"

mv "${FX}/ci/checks/no_stub.py" "${tmp}/no_stub.py"
out="$(run "${tmp}/src")"
check "缺少检查器退 5" 5 "$?" "${out}" "缺少检查器"
mv "${tmp}/no_stub.py" "${FX}/ci/checks/no_stub.py"

if [ "${fails}" -ne 0 ]; then
    printf 'test_no_stub: %d 项失败\n' "${fails}"
    exit 1
fi
printf 'test_no_stub: 全部通过\n'
