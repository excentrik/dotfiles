#!/usr/bin/env python3
"""Capture all review threads and comments for a pull request."""

from __future__ import annotations

import argparse
import hashlib
import json
import sys
from pathlib import Path
from typing import Any, Dict, List, Optional, Sequence, Tuple

from pr_common import (TargetError, exclusive_write, fail, gh_call,
                       resolve_target, validate_artifact_dir)


class ThreadError(Exception):
    pass


def query(outer: bool, cursor: Optional[str] = None,
          thread_id: Optional[str] = None) -> str:
    if thread_id:
        return ("query($threadId:ID!,$cursor:String){node(id:$threadId){id ... on "
                "PullRequestReviewThread{comments(first:100,after:$cursor){nodes{"
                "author{login}databaseId body createdAt}pageInfo{hasNextPage endCursor}}}}}")
    after = ",after:$cursor" if cursor else ""
    decl = ",$cursor:String" if cursor else ""
    return ("query($owner:String!,$name:String!,$number:Int!" + decl + "){viewer{login}repository("
            "owner:$owner,name:$name){pullRequest(number:$number){headRefOid "
            "reviewThreads(first:100" + after + "){nodes{id isResolved isOutdated path line "
            "originalLine originalStartLine diffSide startLine startDiffSide comments(first:100)"
            "{nodes{author{login}databaseId body createdAt}pageInfo{hasNextPage endCursor}}}"
            "pageInfo{hasNextPage endCursor}}}}}")


def do_query(gh: str, host: str, q: str, variables: Dict[str, Any]) -> Dict[str, Any]:
    args = ["graphql", "-f", "query=" + q]
    for key, value in variables.items():
        args += [("-F" if isinstance(value, int) else "-f"), "{}={}".format(key, value)]
    value = gh_call(gh, host, args)
    if not isinstance(value, dict):
        fail("GraphQL response is not an object")
    if value.get("errors"):
        fail("GraphQL returned errors with partial data")
    return value


def validate_connection(value: Any, label: str) -> Tuple[List[Any], Dict[str, Any]]:
    if not isinstance(value, dict) or not isinstance(value.get("nodes"), list):
        fail("{} has invalid nodes".format(label))
    info = value.get("pageInfo")
    if not isinstance(info, dict) or not isinstance(info.get("hasNextPage"), bool):
        fail("{} has invalid pageInfo".format(label))
    if info["hasNextPage"] and (
            not isinstance(info.get("endCursor"), str) or not info["endCursor"]):
        fail("{} has invalid endCursor".format(label))
    return value["nodes"], info


def parse_comment(raw: Any, seen: set, thread_id: str) -> Dict[str, Any]:
    if not isinstance(raw, dict) or not isinstance(raw.get("databaseId"), int):
        fail("comment has invalid shape")
    cid = raw["databaseId"]
    if cid in seen:
        fail("duplicate comment databaseId")
    seen.add(cid)
    author = raw.get("author")
    login = author.get("login") if isinstance(author, dict) else None
    return {"author": {"login": login} if isinstance(login, str) else None,
            "databaseId": cid, "body": raw.get("body"), "createdAt": raw.get("createdAt")}


def main(argv: Optional[Sequence[str]] = None) -> int:
    parser = argparse.ArgumentParser()
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument("--pr-url")
    group.add_argument("--host")
    parser.add_argument("--owner")
    parser.add_argument("--repo")
    parser.add_argument("--number", type=int)
    parser.add_argument("--artifact-dir", required=True)
    parser.add_argument("--output", required=True)
    parser.add_argument("--expected-head")
    parser.add_argument("--repo-root")
    parser.add_argument("--gh", default="gh")
    args = parser.parse_args(argv)
    try:
        host, owner, repo, number = resolve_target(args)
    except TargetError as exc:
        raise ThreadError(str(exc))
    directory = validate_artifact_dir(Path(args.artifact_dir),
                                       Path(args.repo_root) if args.repo_root else None)
    if args.expected_head is not None and not args.expected_head.strip():
        raise ThreadError("expected head SHA must not be empty")
    threads: List[Dict[str, Any]] = []
    seen_threads: set = set()
    seen_comments: set = set()
    gaps: List[str] = []
    outer_complete = True
    cursor: Optional[str] = None
    acting_account = None
    observed_head = None
    while True:
        value = do_query(args.gh, host, query(True, cursor),
                         {"owner": owner, "name": repo, "number": number,
                          "cursor": cursor or ""})
        try:
            repository = value["data"]["repository"]
            pr = repository["pullRequest"]
            connection = pr["reviewThreads"]
            acting_account = value["data"]["viewer"]["login"]
            observed_head = pr["headRefOid"]
        except (KeyError, TypeError):
            fail("outer reviewThreads response has invalid shape")
        if not isinstance(acting_account, str) or not acting_account:
            fail("viewer login is invalid")
        if not isinstance(observed_head, str) or not observed_head:
            fail("headRefOid is invalid")
        if args.expected_head is not None and args.expected_head != observed_head:
            fail("head SHA does not match expected snapshot")
        nodes, pinfo = validate_connection(connection, "outer reviewThreads")
        for raw in nodes:
            if not isinstance(raw, dict) or not isinstance(raw.get("id"), str) or not raw["id"]:
                fail("thread response has invalid node")
            thread_id = raw["id"]
            if thread_id in seen_threads:
                fail("duplicate thread id")
            seen_threads.add(thread_id)
            item = {key: raw.get(key) for key in (
                "id", "isResolved", "isOutdated", "path", "line", "originalLine",
                "originalStartLine", "diffSide", "startLine", "startDiffSide")}
            item["complete"] = True
            comments: List[Dict[str, Any]] = []
            page_nodes, cinfo = validate_connection(raw.get("comments"),
                                                     "comments for {}".format(thread_id))
            comments.extend(parse_comment(c, seen_comments, thread_id) for c in page_nodes)
            comment_cursor = cinfo.get("endCursor")
            while cinfo["hasNextPage"]:
                old_cursor = comment_cursor
                try:
                    node_value = do_query(args.gh, host, query(False, thread_id=thread_id),
                                           {"threadId": thread_id, "cursor": comment_cursor})
                    node = node_value.get("data", {}).get("node")
                    if not isinstance(node, dict) or node.get("id") != thread_id:
                        fail("wrong-node response for thread {}".format(thread_id))
                    page_nodes, cinfo = validate_connection(
                        node.get("comments"), "comments page for {}".format(thread_id))
                    comments.extend(parse_comment(c, seen_comments, thread_id) for c in page_nodes)
                    comment_cursor = cinfo.get("endCursor")
                except TargetError as exc:
                    item["complete"] = False
                    gaps.append("thread {} incomplete: {}".format(thread_id, exc))
                    break
                if cinfo["hasNextPage"] and comment_cursor == old_cursor:
                    item["complete"] = False
                    gaps.append("stalled comment cursor for thread {}".format(thread_id))
                    break
            item["comments"] = comments
            root = comments[0] if comments else None
            root_login = root.get("author", {}).get("login") if root and root.get("author") else None
            item["root_author_verified"] = isinstance(root_login, str) and bool(root_login)
            unverified = [c["databaseId"] for c in comments[1:]
                          if not c.get("author") or not c["author"].get("login")]
            if unverified:
                item["unverified_reply_authors"] = unverified
                gaps.append("unverifiable reply author for thread {}".format(thread_id))
            if not item["root_author_verified"] and comments:
                gaps.append("unverifiable root author for thread {}".format(thread_id))
            threads.append(item)
        if not pinfo["hasNextPage"]:
            break
        next_cursor = pinfo["endCursor"]
        if next_cursor == cursor:
            fail("stalled outer thread cursor")
        cursor = next_cursor
    incomplete = [thread["id"] for thread in threads if not thread.get("complete", True)]
    payload = {"threads": threads, "outer_complete": outer_complete,
               "acting_account": acting_account, "head_oid": observed_head,
               "incomplete_thread_ids": incomplete,
               "coverage_gaps": sorted(set(gaps))}
    data = json.dumps(payload, sort_keys=True).encode("utf-8")
    output = exclusive_write(directory, args.output, data)
    print(json.dumps({"output": {"path": str(output), "sha256": hashlib.sha256(data).hexdigest()},
                      "outer_complete": outer_complete, "thread_count": len(threads),
                      "incomplete_thread_ids": incomplete,
                      "coverage_gaps": sorted(set(gaps)),
                      "acting_account": acting_account, "head_oid": observed_head}, sort_keys=True))
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except (ThreadError, TargetError) as exc:
        print("fetch_pr_threads.py: {}".format(exc), file=sys.stderr)
        raise SystemExit(1)
