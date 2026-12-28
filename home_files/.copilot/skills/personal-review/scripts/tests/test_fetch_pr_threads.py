import json
import subprocess
import sys
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
from personal_review_test_support import (
    ROOT,
    SCRIPTS,
    TemporaryDirectoryTestCase,
    fake_gh_environment,
    graphql_selection_fields,
    graphql_queries_are_balanced,
    make_private_directory,
    run_python_script,
    write_executable,
)


sys.path.insert(0, str(ROOT / "scripts"))
import fetch_pr_threads
from pr_common import TargetError, gh_call


SCRIPT = SCRIPTS / "fetch_pr_threads.py"


class ThreadTests(TemporaryDirectoryTestCase):
    def setUp(self):
        super().setUp()
        self.artifact = make_private_directory(self.root / "artifacts")
        self.gh = self.root / "gh"
        write_executable(
            self.gh,
            "#!/usr/bin/env python3\n"
            "import json, os, sys\n"
            "from personal_review_test_support import graphql_queries_are_balanced, graphql_selection_fields\n"
            "a=sys.argv\n"
            "open(os.environ['FAKE_CALLS'],'a').write(' '.join(a)+'\\n')\n"
            "if not graphql_queries_are_balanced(a): raise SystemExit(1)\n"
            "query=next(arg[6:] for arg in a if arg.startswith('query='))\n"
            "top_level_fields=graphql_selection_fields(query)\n"
            "thread_query='threadId=T1' in a\n"
            "if os.environ.get('ERROR'):\n"
            " print(json.dumps({'errors':[{'message':'partial'}], 'data':{}})); raise SystemExit\n"
            "if os.environ.get('WRONG') and thread_query:\n"
            " print(json.dumps({'data':{'node':{'id':'wrong','comments':{'nodes':[],"
            "'pageInfo':{'hasNextPage':False}}}}})); raise SystemExit\n"
            "if thread_query:\n"
            " print(json.dumps({'data':{'node':{'id':'T1','comments':{'nodes':["
            "{'author':{'login':'reviewer'},'databaseId':2,'body':'more','createdAt':'now'}],"
            "'pageInfo':{'hasNextPage':False,'endCursor':'C2'}}}}})); raise SystemExit\n"
            "threads=[{'id': 'T1', 'isResolved': False, 'isOutdated': False, "
            "'path': 'x', 'line': 1, 'originalLine': 1, 'originalStartLine': None, "
            "'diffSide': 'RIGHT', 'startLine': None, 'startDiffSide': None, "
            "'comments': {'nodes': [{'author': None, 'databaseId': 1, "
            "'body': 'issue', 'createdAt': 'now'}], "
            "'pageInfo': {'hasNextPage': True, 'endCursor': 'C1'}}}, "
            "{'id': 'T2', 'isResolved': False, 'isOutdated': False, "
            "'path': 'y', 'line': 2, 'originalLine': 2, 'originalStartLine': None, "
            "'diffSide': 'RIGHT', 'startLine': None, 'startDiffSide': None, "
            "'comments': {'nodes': [], 'pageInfo': {'hasNextPage': False, 'endCursor': None}}}]\n"
            "data={'repository': {'pullRequest': {'headRefOid': 'h' * 40, 'reviewThreads': "
            "{'nodes': threads, 'pageInfo': {'hasNextPage': False, 'endCursor': None}}}}}\n"
            "if 'viewer' in top_level_fields: data['viewer']={'login':'me'}\n"
            "print(json.dumps({'data': data}))\n"
        )
        self.calls = self.root / "calls"

    def run_script(self, *extra, env=None):
        e = fake_gh_environment(self.calls, **(env or {}))
        return run_python_script(
            SCRIPT, "--host", "github.com", "--owner", "o", "--repo", "r",
            "--number", "1", "--artifact-dir", self.artifact,
            "--output", "threads.json", "--gh", self.gh, *extra, env=e)

    def test_comment_pagination_unverifiable_author_and_exclusive_output(self):
        result = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)
        payload = json.loads((self.artifact / "threads.json").read_text())
        self.assertEqual(len(payload["threads"][0]["comments"]), 2)
        self.assertFalse(payload["threads"][0]["root_author_verified"])
        self.assertIn("--hostname github.com", self.calls.read_text())
        self.assertNotEqual(self.run_script().returncode, 0)

    def test_graphql_error_fails_closed_and_inner_wrong_node_isolated(self):
        self.assertNotEqual(self.run_script(env={"ERROR": "1"}).returncode, 0)
        result = self.run_script(env={"WRONG": "1"})
        self.assertEqual(result.returncode, 0, result.stderr)
        payload = json.loads((self.artifact / "threads.json").read_text())
        self.assertEqual(payload["incomplete_thread_ids"], ["T1"])
        self.assertTrue(any("T1" in gap for gap in payload["coverage_gaps"]))
        self.assertEqual([thread["id"] for thread in payload["threads"]], ["T1", "T2"])

    def test_empty_expected_head_is_rejected_before_graphql(self):
        for expected_head in ("", " \t"):
            with self.subTest(expected_head=expected_head):
                result = self.run_script("--expected-head", expected_head)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("expected head SHA must not be empty", result.stderr)
        self.assertFalse(self.calls.exists())

    def test_graphql_brace_validation(self):
        for argument, expected in (
            ("query={}", True),
            ("query={", False),
            ("query=}", False),
        ):
            with self.subTest(argument=argument):
                self.assertEqual(graphql_queries_are_balanced([argument]), expected)
        self.assertFalse(graphql_queries_are_balanced([]))

    def test_graphql_selection_fields_respect_brace_depth(self):
        query = ("query{repository(owner:\"o\"){pullRequest(number:1){"
                 "headRefOid author{login}}}}")
        self.assertEqual(graphql_selection_fields(query), {"repository"})
        self.assertIn("author", graphql_selection_fields(query, "pullRequest"))

        nested_viewer = "query{repository(owner:\"o\"){viewer{login}}}"
        self.assertNotIn("viewer", graphql_selection_fields(nested_viewer))

    def test_connection_parsing_and_timeout_fail_closed(self):
        with self.assertRaises(TargetError):
            fetch_pr_threads.validate_connection(
                {"nodes": None, "pageInfo": {"hasNextPage": False}},
                "comments")
        with self.assertRaises(TargetError):
            fetch_pr_threads.validate_connection(
                {"nodes": [], "pageInfo": {"hasNextPage": True, "endCursor": ""}},
                "comments")
        seen = set()
        root = fetch_pr_threads.parse_comment(
            {"databaseId": 10, "author": None, "body": "root"}, seen, "T")
        reply = fetch_pr_threads.parse_comment(
            {"databaseId": 11, "author": None, "body": "reply"}, seen, "T")
        self.assertIsNone(root["author"])
        self.assertIsNone(reply["author"])
        self.assertFalse(root["author"])
        with self.assertRaises(TargetError):
            fetch_pr_threads.parse_comment(
                {"databaseId": 11, "author": {"login": "x"}}, seen, "T")
        with mock.patch("pr_common.subprocess.run",
                        side_effect=subprocess.TimeoutExpired(["gh", "api"], 60)):
            with self.assertRaises(TargetError):
                gh_call("gh", "github.com", ["user"], timeout=60)


if __name__ == "__main__":
    unittest.main()
