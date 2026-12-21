#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
"""attest_check.py — 校验 in-toto / SLSA v1 构建证明

为什么单独成文件：校验器同时服务三处——生成后自检、发布前复核、装机侧
反查。任何一处走不同实现都会让「证明有效」出现两种口径，因此判据只允许
有一份。内嵌在 gate 的 heredoc 里时它既不能被单测直接覆盖，也无法按证据
链分段阅读；做成模块之后，每段判据一个函数，入口只负责顺序与退出码。

判据按证据链分段：
  1. 文档类型：_type 必须是 in-toto Statement v1，predicateType 必须是
     SLSA provenance v1——换了文档类型，后面的字段名都不再具有意义。
  2. subject 集合：逐项文件名非空、sha256 合法、不重名；给出对照清单时
     还要求名字集合相等且逐项摘要相等。跳过某一项与改掉某一项同属一类
     错误，不能只查「清单里的都对得上」。发行资产类证明另要求集合含 SPDX
     与 Rust 两份 SBOM：SBOM 不含资产摘要，「同 digest」只能由同一份清单、
     同一份证明绑定成立。
  3. 构建信息：buildId 形状合法且不是占位值 unset，与本轮期望一致，
     并且证明里有源码提交——没有提交的证明回答不了「从哪来」。

退出码: 0 证明有效；1 证明无效；2 用法错误。
"""

import json
import re
import sys

STMT_TYPE = "https://in-toto.io/Statement/v1"
PRED_TYPE = "https://slsa.dev/provenance/v1"
DIGEST = re.compile(r"[0-9a-f]{64}")
BUILD_ID = re.compile(r"[A-Za-z0-9._+-]{1,64}")
# 发行资产里的两类 SBOM：合并后的 SPDX 与 Rust 依赖的 CycloneDX。
SBOM_PATS = (
    (re.compile(r"sbom-agent-linux-.+\.spdx\.json"), "SPDX SBOM"),
    (re.compile(r"sbom-agent-linux-.+-rust\.cdx\.json"), "Rust SBOM"),
)
MISS = "-"
LIMIT = 3


def load(path):
    """读证明；缺失或不是 JSON 都属于「证明无效」，不属于用法问题。"""
    try:
        with open(path, encoding="utf-8") as fh:
            return json.load(fh)
    except Exception as exc:
        print("证明不可读: %s (%s)" % (path, exc), file=sys.stderr)
        sys.exit(1)


def check_doc(st, errs):
    if st.get("_type") != STMT_TYPE:
        errs.append("_type 不是 in-toto Statement v1")
    if st.get("predicateType") != PRED_TYPE:
        errs.append("predicateType 不是 SLSA v1")


def _field(item, key):
    return item.get(key) or ""


def _digest_of(item):
    digest = item.get("digest") or {}
    return digest.get("sha256") or ""


def _subject_one(item, label, errs):
    """校验单个 subject 条目，返回 (name, digest) 或 None。"""
    name = _field(item, "name")
    digest = _digest_of(item)
    if not name:
        errs.append("subject 缺文件名字")
        return None
    if not DIGEST.fullmatch(digest):
        errs.append("%s 缺合法 sha256: %s" % (label, name))
        return None
    return name, digest


def scan_subject(st, label, errs):
    """逐项收进 {文件名: 摘要}；重名本身就是错，不做后写覆盖前写。"""
    have = {}
    for item in st.get("subject") or []:
        got = _subject_one(item, label, errs)
        if got is None:
            continue
        name, digest = got
        if name in have:
            errs.append("%s 重复出现: %s" % (label, name))
        else:
            have[name] = digest
    return have


def scan_want(subj_file):
    """对照清单是「名字\\t摘要」逐行；缺省时返回空表，由调用方决定是否比对。"""
    want = {}
    if not subj_file:
        return want
    with open(subj_file, encoding="utf-8") as fh:
        for line in fh:
            name, digest = line.rstrip("\n").split("\t")
            want[name] = digest
    return want


def _pick(items):
    return items or MISS


def _diff(have, want):
    return (sorted(set(want) - set(have))[:LIMIT],
            sorted(set(have) - set(want))[:LIMIT])


def _common(have, want):
    return sorted(set(have) & set(want))


def cmp_sets(have, want, label, errs):
    """集合相等且逐项摘要相等；报告只列前三项，够定位又不刷屏。"""
    if set(have) != set(want):
        missing, extra = _diff(have, want)
        errs.append("%s 集合与证明不符（缺 %s，多 %s）"
                    % (label, _pick(missing), _pick(extra)))
    for name in _common(have, want):
        if have[name] != want[name]:
            errs.append("%s 摘要与证明不符: %s" % (label, name))


def _build_internal(pred):
    """取构建谓词的内参表；缺失时以空表继续，由后续断言各自报缺。"""
    return (pred.get("buildDefinition") or {}).get("internalParameters") or {}


def _check_bid(got, bid, errs):
    """buildId 必须是合法形状、非占位、与期望一致。"""
    if not BUILD_ID.fullmatch(got) or got == "unset":
        errs.append("buildId 非法: %r" % got)
    if bid and got != bid:
        errs.append("buildId 不符: 期望 %s，证明为 %s" % (bid, got))


def check_build(pred, bid, errs):
    """buildId 是本轮自述，必须形状合法、非占位、与期望一致。"""
    internal = _build_internal(pred)
    got = internal.get("buildId") or ""
    _check_bid(got, bid, errs)
    if not internal.get("commit"):
        errs.append("缺少源码提交")
    return got


def check_sbom(have, errs):
    """发行资产集合必须含两类 SBOM。

    SBOM 由源码扫描生成，文档内部没有资产摘要，「同 digest」只能落在「与
    资产同处一份摘要清单、同被一份证明绑定」这一事实上。清单少一项，证明
    就少一项；把这条判据写在这里，绑定才不再只是文档里的说法。
    """
    for pat, label in SBOM_PATS:
        if not any(pat.fullmatch(name) for name in have):
            errs.append("资产集合缺少 %s" % label)


def report(have, got):
    subject = (",".join(have.values())[:64] if len(have) == 1
               else "%d 项" % len(have))
    print("AIRYMAX-ATTEST-PASS buildId=%s subject=%s name=%s"
          % (got, subject, ",".join(sorted(have)[:3])))


def predicate(st):
    """证明里的构建谓词；缺失时以空表继续，让后续断言各自报缺。"""
    return st.get("predicate") or {}


def _params(st):
    """证明谓词里的外部参数；缺失时逐层回落为空表。"""
    return ((predicate(st).get("buildDefinition") or {})
            .get("externalParameters") or {})


def _scan_pair(have, subj_file, label, errs):
    """有期望清单时逐项对账；集合为空单独判负。"""
    if subj_file:
        cmp_sets(have, scan_want(subj_file), label, errs)
    if not have:
        errs.append("%s 集合为空" % label)


def scan(st, kind, subj_file, errs):
    """按证明声明的产物类型统计 subject 集合，并核对期望清单。"""
    kind = _params(st).get("kind") or kind
    label = "ISO" if kind == "iso" else "资产"
    have = scan_subject(st, label, errs)
    _scan_pair(have, subj_file, label, errs)
    if kind == "rel":
        check_sbom(have, errs)
    return have


def run(argv):
    path, subj_file, bid, kind = argv
    st = load(path)
    errs = []
    check_doc(st, errs)
    have = scan(st, kind, subj_file, errs)
    got = check_build(predicate(st), bid, errs)
    if not errs:
        report(have, got)
        return 0
    for err in errs:
        print("证明无效: " + err, file=sys.stderr)
    return 1


def main(argv):
    if len(argv) != 5:
        print("用法: attest_check.py FILE [SUBJECT_FILE] [BUILD_ID] [KIND]",
              file=sys.stderr)
        return 2
    return run(argv[1:5])


if __name__ == "__main__":
    sys.exit(main(sys.argv))
