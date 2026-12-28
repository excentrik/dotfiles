#!/usr/bin/env python3
"""Verify the acting GitHub account and reject an existing pending review."""

from __future__ import annotations

import argparse
import json
import re
import sys
from typing import Any, Dict, List, Optional, Sequence

from pathlib import Path

from pr_common import TargetError, fail, gh_call, resolve_target, validate_artifact_dir


class CheckError(Exception):
    pass


def fail(message: str) -> "None":
    raise CheckError(message)


def call_gh(gh: str, host: str, endpoint: str) -> Any:
    return gh_call(gh, host, [endpoint])


def check_account(gh: str, host: str, expected: str) -> str:
    value = call_gh(gh, host, "user")
    if not isinstance(value, dict) or not isinstance(value.get("login"), str):
        fail("gh user response has invalid shape")
    actual = value["login"]
    if actual.casefold() != expected.casefold():
        fail("acting account mismatch: expected {}, got {}".format(expected, actual))
    return actual


def fetch_reviews(gh: str, host: str, owner: str, repo: str, number: int) -> List[Dict[str, Any]]:
    reviews: List[Dict[str, Any]] = []
    page = 1
    while True:
        endpoint = "/repos/{}/{}/pulls/{}/reviews?per_page=100&page={}".format(
            owner, repo, number, page)
        value = call_gh(gh, host, endpoint)
        if not isinstance(value, list) or any(not isinstance(item, dict) for item in value):
            fail("reviews page {} has invalid shape".format(page))
        reviews.extend(value)
        if len(value) < 100:
            break
        page += 1
        if page > 10000:
            fail("review pagination did not terminate")
    return reviews


def main(argv: Optional[Sequence[str]] = None) -> int:
    parser = argparse.ArgumentParser()
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument("--pr-url")
    group.add_argument("--host")
    parser.add_argument("--owner")
    parser.add_argument("--repo")
    parser.add_argument("--number", type=int)
    parser.add_argument("--expected-account", "--expected-snapshot-account",
                        dest="expected_account", required=True)
    parser.add_argument("--artifact-dir")
    parser.add_argument("--repo-root")
    parser.add_argument("--gh", default="gh")
    args = parser.parse_args(argv)
    if args.artifact_dir:
        validate_artifact_dir(Path(args.artifact_dir),
                              Path(args.repo_root) if args.repo_root else None)
    try:
        host, owner, repo, number = resolve_target(args)
    except TargetError as exc:
        raise CheckError(str(exc))
    if not re.fullmatch(r"[A-Za-z0-9_.-]+", args.expected_account):
        fail("invalid expected account")
    account = check_account(args.gh, host, args.expected_account)
    reviews = fetch_reviews(args.gh, host, owner, repo, number)
    for review in reviews:
        state = review.get("state")
        user = review.get("user")
        if state == "PENDING":
            if not isinstance(user, dict) or not isinstance(user.get("login"), str) or not user["login"]:
                fail("pending review has malformed user")
            if user["login"].casefold() == account.casefold():
                fail("a pending review by the acting account exists")
    print(json.dumps({"host": host, "owner": owner, "repo": repo, "number": number,
                      "acting_account": account, "review_count": len(reviews)},
                     sort_keys=True))
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except CheckError as exc:
        print("check_pending_review.py: {}".format(exc), file=sys.stderr)
        raise SystemExit(1)
