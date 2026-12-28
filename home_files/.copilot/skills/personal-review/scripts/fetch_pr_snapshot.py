#!/usr/bin/env python3
"""Capture a PR diff and immutable compare metadata."""

from __future__ import annotations

import argparse
import hashlib
import json
import re
import sys
from pathlib import Path
from typing import Any, Dict, List, Optional, Sequence, Tuple

from extract_removed_rules import (GIT_NEW_PATH_PREFIXES, ExtractError,
                                   _decode_quoted_path, _take_quoted_path,
                                   parse_rename_path)
from pr_common import (TargetError, exclusive_write, fail, gh_call,
                       quote_git_path, resolve_target, validate_artifact_dir)


class SnapshotError(Exception):
    pass


def parse_diff_paths(diff: bytes) -> List[Tuple[str, str]]:
    result = []
    for line in diff.decode("utf-8", "surrogateescape").splitlines():
        if not line.startswith("diff --git "):
            continue
        try:
            paths = _parse_diff_header_paths(line)
        except ExtractError:
            continue
        if paths is not None:
            result.append(paths)
    return result


def _parse_diff_header_paths(line: str) -> Optional[Tuple[str, str]]:
    if not line.startswith("diff --git "):
        raise ExtractError("malformed unified-diff git header")
    remainder = line[len("diff --git "):]
    if remainder.startswith('"'):
        old_part, remaining = _take_quoted_path(remainder)
        if not remaining.startswith(" "):
            raise ExtractError("malformed unified-diff git header")
        new_remainder = remaining[1:]
        if new_remainder.startswith('"'):
            new_part, trailing = _take_quoted_path(new_remainder)
            if trailing:
                raise ExtractError("malformed unified-diff git header")
        else:
            new_part = new_remainder
    elif '"' in remainder:
        quote_index = remainder.index('"')
        if quote_index == 0 or remainder[quote_index - 1] != " ":
            raise ExtractError("malformed unified-diff git header")
        old_part = remainder[:quote_index - 1]
        new_part, trailing = _take_quoted_path(remainder[quote_index:])
        if trailing:
            raise ExtractError("malformed unified-diff git header")
    else:
        separators = remainder.count(" ")
        if separators == 0:
            raise ExtractError("malformed unified-diff git header")
        if separators > 1:
            return _identical_unquoted_pair(remainder)
        old_part, new_part = remainder.split(" ")

    return (_decode_diff_path(old_part, "a/"),
            _decode_diff_path(new_part, "b/"))


def _identical_unquoted_pair(value: str) -> Optional[Tuple[str, str]]:
    paths = set()
    for prefix in GIT_NEW_PATH_PREFIXES:
        separator = " " + prefix
        offset = 0
        while (split_at := value.find(separator, offset)) >= 0:
            old_path = value[:split_at]
            new_path = prefix + value[split_at + len(separator):]
            try:
                old_name = _decode_diff_path(old_path, "a/")
                new_name = _decode_diff_path(new_path, prefix)
            except ExtractError:
                old_name = new_name = None
            if old_name is not None and old_name == new_name:
                paths.add(old_name)
            offset = split_at + 1
    path = next(iter(paths)) if len(paths) == 1 else None
    return (path, path) if path is not None else None


def _decode_diff_path(part: str, prefix: str) -> str:
    path = _decode_quoted_path(part) if part.startswith('"') else part
    if not path.startswith(prefix) or len(path) == len(prefix):
        raise ExtractError("malformed unified-diff git header")
    return path[len(prefix):]


def _decoded_rename_path(value: str) -> Optional[str]:
    try:
        return parse_rename_path(value)
    except ExtractError:
        return None


def _record_rename(record: Dict[str, Any], line: str,
                   rename_paths: Dict[str, Optional[str]],
                   current_pair: Optional[Tuple[str, str]],
                   records: Dict[Tuple[str, str], Dict[str, Any]]
                   ) -> Optional[Tuple[str, str]]:
    kind, label = ("from", "rename from ") if line.startswith(
        "rename from ") else ("to", "rename to ")
    path = _decoded_rename_path(line[len(label):])
    record["markers"].add(label + (path if path is not None else line[len(label):]))
    rename_paths[kind] = path
    if not all(rename_paths.values()):
        return current_pair
    if current_pair is not None:
        return current_pair
    renamed_pair = (rename_paths["from"], rename_paths["to"])
    records[renamed_pair] = record
    return renamed_pair


def _diff_records(diff: bytes) -> Dict[Tuple[str, str], Dict[str, Any]]:
    records: Dict[Tuple[str, str], Dict[str, Any]] = {}
    current_record = None
    current_pair = None
    rename_paths: Dict[str, Optional[str]] = {"from": None, "to": None}
    for line in diff.decode("utf-8", "surrogateescape").splitlines():
        if line.startswith("diff --git "):
            paths = parse_diff_paths((line + "\n").encode("utf-8", "surrogateescape"))
            current_pair = paths[0] if paths else None
            current_record = {"hunks": [], "markers": set(), "binary": False}
            rename_paths = {"from": None, "to": None}
            if current_pair:
                records[current_pair] = current_record
        elif current_record:
            record = current_record
            if line.startswith("@@ "):
                record["hunks"].append([line, []])
            elif record["hunks"]:
                record["hunks"][-1][1].append(line)
            if not record["hunks"] and line.startswith(("rename from ", "rename to ")):
                current_pair = _record_rename(
                    record, line, rename_paths, current_pair, records)
            elif not record["hunks"] and line.startswith(
                    ("new file mode ", "deleted file mode ")):
                record["markers"].add(line)
            if line.startswith(("Binary files ", "GIT binary patch")):
                record["binary"] = True
    for record in records.values():
        for hunk in record["hunks"]:
            while hunk[1] and hunk[1][-1] == "":
                hunk[1].pop()
    return records


def _patch_hunks(patch: str) -> List[List[Any]]:
    hunks: List[List[Any]] = []
    for line in patch.splitlines():
        if line.startswith("@@ "):
            hunks.append([line, []])
        elif hunks:
            hunks[-1][1].append(line)
    for hunk in hunks:
        while hunk[1] and hunk[1][-1] == "":
            hunk[1].pop()
    return hunks


def patch_for_file(item: Dict[str, Any]) -> bytes:
    filename = str(item.get("filename", ""))
    previous = item.get("previous_filename")
    left, right = previous or filename, filename
    lines = ["diff --git {} {}".format(
        quote_git_path("a/" + left), quote_git_path("b/" + right))]
    status = item.get("status")
    if status == "renamed":
        lines += ["similarity index {}".format(item.get("similarity", 100)),
                  "rename from {}".format(quote_git_path(left)),
                  "rename to {}".format(quote_git_path(right))]
    if status == "added" and item.get("mode"):
        lines.append("new file mode {}".format(item["mode"]))
    elif status == "removed" and item.get("mode"):
        lines.append("deleted file mode {}".format(item["mode"]))
    patch = item.get("patch")
    if isinstance(patch, str) and patch:
        lines.append(patch.rstrip("\n"))
    return ("\n".join(lines) + "\n").encode("utf-8", "surrogateescape")


def inventory(files: List[Dict[str, Any]]) -> List[Dict[str, Any]]:
    return [{"path": item.get("filename"), "status": item.get("status"),
             "previous_filename": item.get("previous_filename"),
             "has_patch": isinstance(item.get("patch"), str) and bool(item["patch"])}
            for item in files]


def graphql(gh: str, host: str, owner: str, repo: str, number: int) -> Dict[str, Any]:
    query = ("query($owner:String!,$name:String!,$number:Int!){repository("
             "owner:$owner,name:$name){pullRequest(number:$number){headRefOid "
             "baseRefOid changedFiles author{login}}}}")
    value = gh_call(gh, host, ["graphql", "-f", "query=" + query, "-f",
                               "owner=" + owner, "-f", "name=" + repo,
                               "-F", "number={}".format(number)])
    if not isinstance(value, dict) or value.get("errors"):
        fail("snapshot GraphQL response contains errors")
    try:
        pr = value["data"]["repository"]["pullRequest"]
    except (KeyError, TypeError, ValueError):
        fail("snapshot GraphQL response is missing PR metadata")
    if not isinstance(pr, dict):
        fail("snapshot GraphQL response is missing PR metadata")
    if "author" not in pr:
        fail("snapshot GraphQL response has invalid author")
    author = pr["author"]
    if author is None:
        author_login = None
    elif isinstance(author, dict):
        author_login = author.get("login")
        if (not isinstance(author_login, str)
                or not re.fullmatch(r"[A-Za-z0-9_.-]+", author_login)):
            fail("snapshot GraphQL response has invalid author")
    else:
        fail("snapshot GraphQL response has invalid author")
    try:
        return {"head": pr["headRefOid"], "base": pr["baseRefOid"],
                "changed": int(pr["changedFiles"]), "author": author_login}
    except (KeyError, TypeError, ValueError):
        fail("snapshot GraphQL response is missing PR metadata")


def _compare_gap(files: List[Dict[str, Any]], diff: bytes) -> List[str]:
    gaps: List[str] = []
    records = _diff_records(diff)
    expected: Dict[Tuple[str, str], Dict[str, Any]] = {}
    for item in files:
        name = item.get("filename")
        if not isinstance(name, str):
            gaps.append("compare file has invalid filename")
            continue
        pair = (str(item.get("previous_filename") or name), name)
        expected[pair] = item
        if pair not in records:
            gaps.append("saved diff is missing compare file {}".format(name))
            continue
        record = records[pair]
        status = item.get("status")
        if status != "renamed" and any(m.startswith(("rename from ", "rename to "))
                                      for m in record["markers"]):
            gaps.append("unexpected rename metadata for {}".format(name))
        if status == "renamed" and ("rename from {}".format(pair[0]) not in record["markers"]
                                     or "rename to {}".format(pair[1]) not in record["markers"]):
            gaps.append("rename metadata mismatch for {}".format(name))
        if status != "added" and any(m.startswith("new file mode ") for m in record["markers"]):
            gaps.append("unexpected new-file mode for {}".format(name))
        if status == "added" and not any(m.startswith("new file mode ") for m in record["markers"]):
            gaps.append("new-file mode mismatch for {}".format(name))
        if status != "removed" and any(m.startswith("deleted file mode ") for m in record["markers"]):
            gaps.append("unexpected deleted-file mode for {}".format(name))
        if status == "removed" and not any(m.startswith("deleted file mode ") for m in record["markers"]):
            gaps.append("deleted-file mode mismatch for {}".format(name))
        if item.get("patch") and not record["hunks"]:
            gaps.append("hunk header mismatch for {}".format(name))
        if isinstance(item.get("patch"), str) and item["patch"]:
            expected_hunks = _patch_hunks(item["patch"])
            if expected_hunks and expected_hunks != record["hunks"]:
                gaps.append("hunk header mismatch for {}".format(name))
        if item.get("changes") == 0 and record["binary"]:
            gaps.append("binary marker mismatch for pure rename {}".format(name))
        if record["binary"] and item.get("patch"):
            gaps.append("binary marker present for patched file {}".format(name))
    for pair in set(records) - set(expected):
        gaps.append("saved diff contains paths absent from compare inventory")
    return gaps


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
    parser.add_argument("--require-non-author", action="store_true")
    pair = parser.add_mutually_exclusive_group(required=True)
    pair.add_argument("--first-capture", action="store_true")
    pair.add_argument("--expected-base")
    parser.add_argument("--expected-head")
    parser.add_argument("--repo-root", dest="repo_root")
    parser.add_argument("--gh", default="gh")
    args = parser.parse_args(argv)
    if args.first_capture and (args.expected_base or args.expected_head):
        parser.error("--first-capture cannot be combined with expected SHAs")
    if not args.first_capture and (not args.expected_base or not args.expected_head):
        fail("expected-base and expected-head are required together")
    try:
        host, owner, repo, number = resolve_target(args)
    except TargetError as exc:
        raise SnapshotError(str(exc))
    artifact = validate_artifact_dir(Path(args.artifact_dir),
                                     Path(args.repo_root) if args.repo_root else None)
    try:
        account = gh_call(args.gh, host, ["user", "--jq", ".login"], json_output=False)
        acting = account.decode("utf-8", "replace").strip()
        if not acting or not re.fullmatch(r"[A-Za-z0-9_.-]+", acting):
            fail("gh user returned an invalid login")
        snapshot = graphql(args.gh, host, owner, repo, number)
        if (args.require_non_author
                and (snapshot["author"] is None
                     or snapshot["author"].casefold() == acting.casefold())):
            fail("cannot create hosted review: PR author is missing or matches acting account")
        if not args.first_capture and (args.expected_base != snapshot["base"]
                                       or args.expected_head != snapshot["head"]):
            fail("SHA pair does not match expected snapshot")
        endpoint = "/repos/{}/{}/compare/{}...{}".format(
            owner, repo, snapshot["base"], snapshot["head"])
        diff_failed = False
        try:
            diff = gh_call(args.gh, host,
                           ["-H", "Accept: application/vnd.github.v3.diff", endpoint],
                           json_output=False)
        except TargetError:
            diff_failed = True
            diff = b""
        compare = gh_call(args.gh, host, [endpoint])
        if not isinstance(compare, dict):
            fail("compare response has invalid shape")
        files = compare.get("files")
        if not isinstance(files, list) or any(not isinstance(item, dict) for item in files):
            fail("compare response has invalid files inventory")
        gaps: List[str] = []
        if 0 < snapshot["changed"] <= 300 and (
                not files or len(files) != snapshot["changed"]):
            gaps.append("compare inventory count does not match changedFiles")
        assembled = False
        if diff_failed:
            diff = b"".join(patch_for_file(item) for item in files)
            assembled = True
            gaps.append("compare diff request failed; assembled from JSON patches")
        gaps.extend(_compare_gap(files, diff))
        if snapshot["changed"] > 300:
            gaps.append("changedFiles exceeds compare API cap of 300")
        for item in files:
            if not item.get("patch"):
                gaps.append("missing patch for {}".format(item.get("filename")))
        merge_obj = compare.get("merge_base_commit")
        merge_base = merge_obj.get("sha") if isinstance(merge_obj, dict) else None
        if not isinstance(merge_base, str):
            gaps.append("merge_base_commit.sha unavailable")
            merge_base = None
        data = bytes(diff)
        output = exclusive_write(artifact, args.output, data)
        metadata = {
            "acting_account": acting, "host": host, "owner": owner, "repo": repo,
            "number": number, "pr_author": snapshot["author"],
            "head_oid": snapshot["head"], "base_oid": snapshot["base"],
            "merge_base_oid": merge_base, "merge_base_verified": False,
            "changed_files_count": snapshot["changed"],
            "output": {"path": str(output), "sha256": hashlib.sha256(data).hexdigest(),
                       "newline_count": data.count(b"\n")},
            "inventory": inventory(files), "assembled_from_json": assembled,
            "complete": not gaps, "coverage_gaps": sorted(set(gaps)),
        }
        print(json.dumps(metadata, sort_keys=True))
        return 0
    except TargetError as exc:
        raise SnapshotError(str(exc))


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except (SnapshotError, TargetError) as exc:
        print("fetch_pr_snapshot.py: {}".format(exc), file=sys.stderr)
        raise SystemExit(1)
