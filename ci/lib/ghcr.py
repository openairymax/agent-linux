#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later OR Apache-2.0
# SPDX-FileCopyrightText: 2025-2026 SPHARX Ltd.
# ===========================================================================
# ghcr.py — GitHub Packages 容器版本的列举与按版本删除
#
# ghcr 不接受 registry 侧的 manifest 删除（oras 回 "unsupported: The
# operation is unsupported."），删除只能走 Packages REST API。它的单位是
# 版本：同一版本挂着的其它 tag 会一并消失，而回收判据按 tag 算——所以先取
# 全量版本表，只有版本的每个 tag 都在计划内才删，否则留着并报失败：宁可多
# 占一层，不可删掉还在保留名单里的层。
#
# 请求走 curl 而不是 urllib：令牌只发给 API 主机，302 到对象存储时 curl 不带
# Authorization 跟过去。响应体写标准输出、状态码缀在末三位，省掉中间文件。
#
#   ghcr.py --owner OWNER --pkg PKG --plan FILE [--token TOKEN] [--api URL]
#
# 结果逐 tag 一行 "ok<TAB>tag" 或 "fail<TAB>tag<TAB>原因"；版本表取不到时
# 计划内每个 tag 各回一行失败。两个计划内的 tag 指向同一版本时只删一次，两条
# 都报已删；版本表里没有的 tag 报失败而不是当作已删——registry 说它在、版本
# 表说它不在，两头对不上时不替任何一头下结论。
#
# 退出码恒为 0：失败与否只由结果行传递，非零退出只表示本模块没有跑起来。
# ===========================================================================

import argparse
import json
import os
import subprocess
import sys
import urllib.parse

PER_PAGE = 100
API_DEFAULT = "https://api.github.com"


def call(curl, method, path):
    """一次 API 调用，返回 (状态码, 响应体)。

    状态码恒为三位，curl 自身失败时为 000；此时响应体为空，改用 curl 的
    一行报错代替，定因时才分得清是链路、域名还是鉴权。
    """
    proc = subprocess.run(curl + ["-X", method, path],
                          capture_output=True, text=True)
    body = proc.stdout[:-3]
    return proc.stdout[-3:], body or " ".join(proc.stderr.split())[:200]


def message(body):
    """响应体里的 message，折叠成一行并截断；不是 JSON 对象时原样折叠。"""
    try:
        body = json.loads(body)["message"]
    except (ValueError, KeyError, TypeError):
        pass
    return " ".join(str(body).split())[:200]


def page(curl, api, base, no):
    """版本表的一页；取不到或形状不对时抛 RuntimeError，原因带 API 原话。"""
    code, body = call(curl, "GET", "%s%s?per_page=%d&page=%d" % (api, base, PER_PAGE, no))
    if code != "200":
        raise RuntimeError("HTTP %s: %s" % (code, message(body)))
    try:
        items = json.loads(body)
    except ValueError:
        raise RuntimeError("版本表不是 JSON: %s" % message(body)) from None
    if not isinstance(items, list):
        raise RuntimeError("版本表不是数组: %s" % message(body))
    return items


def _field(obj, key, empty):
    return obj.get(key) or empty


def _index(items, by_tag):
    """把一页版本按各自挂的 tag 收入索引，同版本下的 tag 共用一份列表。"""
    for item in items:
        meta = _field(item, "metadata", {})
        tags = _field(_field(meta, "container", {}), "tags", [])
        for tag in tags:
            by_tag[tag] = (item.get("id"), tags)


def versions(curl, api, base):
    """全量版本表，按 tag 索引：tag -> (版本 id, 该版本全部 tag)。"""
    by_tag = {}
    no = 1
    while True:
        items = page(curl, api, base, no)
        _index(items, by_tag)
        if len(items) < PER_PAGE:
            return by_tag
        no += 1


def drop(curl, api, base, vid):
    """删一个版本；404 视为已不在：调用方要的是「它不再挂着」，不是「这次删成功过」。"""
    code, body = call(curl, "DELETE", "%s%s/%s" % (api, base, vid))
    if code in ("204", "404"):
        return "ok", ""
    return "fail", "HTTP %s: %s" % (code, message(body))


def _guard(entry, plan):
    vid, tags = entry
    others = sorted(set(tags) - set(plan))
    if not others:
        return vid, ""
    why = "与 %s 同属版本 %s，后者不在本轮计划内，按版本删会连带" % (
        " ".join(others), vid)
    return vid, why


def _drop_one(curl, api, base, vid, deleted):
    if vid in deleted:
        return ""
    state, why = drop(curl, api, base, vid)
    if state == "fail":
        return why
    deleted.add(vid)
    return ""


def prune(curl, api, base, plan, by_tag):
    """按计划删版本，逐 tag 产出 (状态, tag, 原因)；同版本只删一次。"""
    deleted = set()
    for tag in plan:
        entry = by_tag.get(tag)
        if entry is None:
            yield "fail", tag, "Packages 版本表里没有这个 tag"
            continue
        vid, why = _guard(entry, plan)
        if why:
            yield "fail", tag, why
            continue
        msg = _drop_one(curl, api, base, vid, deleted)
        if msg:
            yield "fail", tag, msg
            continue
        yield "ok", tag, ""


def read_plan(path):
    """计划文件里的 tag，每行一个。"""
    with open(path, encoding="utf-8") as fh:
        return [line.strip() for line in fh if line.strip()]


def emit(state, tag, why=""):
    """一行结果：状态、tag、原因（有才写），制表符分隔。"""
    sys.stdout.write("%s\t%s%s\n" % (state, tag, "\t" + why if why else ""))


def _api_default():
    return os.environ.get("GITHUB_API_URL") or API_DEFAULT


def _curl(token):
    curl = ["curl", "-sS", "-w", "%{http_code}",
            "-H", "Accept: application/vnd.github+json",
            "-H", "X-GitHub-Api-Version: 2022-11-28"]
    if token:
        curl += ["-H", "Authorization: Bearer " + token]
    return curl


def main(argv):
    ap = argparse.ArgumentParser(prog="ghcr.py")
    ap.add_argument("--token", default="")
    ap.add_argument("--api", default=_api_default())
    ap.add_argument("--owner", required=True)
    ap.add_argument("--pkg", required=True)
    ap.add_argument("--plan", required=True)
    ns = ap.parse_args(argv)
    base = "/orgs/%s/packages/container/%s/versions" % (
        urllib.parse.quote(ns.owner, safe=""), urllib.parse.quote(ns.pkg, safe=""))
    curl = _curl(ns.token)
    plan = read_plan(ns.plan)
    try:
        rows = list(prune(curl, ns.api, base, plan, versions(curl, ns.api, base)))
    except RuntimeError as exc:
        rows = [("fail", tag, str(exc)) for tag in plan]
    for row in rows:
        emit(*row)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
