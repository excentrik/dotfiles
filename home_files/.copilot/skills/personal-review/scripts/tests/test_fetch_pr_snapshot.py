import json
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
    make_private_directory,
    run_python_script,
    write_executable,
)


SCRIPT = SCRIPTS / "fetch_pr_snapshot.py"
sys.path.insert(0, str(ROOT / "scripts"))
import fetch_pr_snapshot


class SnapshotTests(TemporaryDirectoryTestCase):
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
            "if 'user' in a: print('me'); raise SystemExit\n"
            "if 'graphql' in a:\n"
            " if not graphql_queries_are_balanced(a): raise SystemExit(1)\n"
            " query=next(arg[6:] for arg in a if arg.startswith('query='))\n"
            " pr={'headRefOid':'h'*40,'baseRefOid':'b'*40,'changedFiles':"
            "int(os.environ.get('CHANGED','1'))}\n"
            " if 'author' in graphql_selection_fields(query, ('repository', 'pullRequest')):\n"
            "  author_fields=graphql_selection_fields(query, ('repository', 'pullRequest', 'author'))\n"
            "  mode=os.environ.get('AUTHOR_MODE','login')\n"
            "  if mode=='null': pr['author']=None\n"
            "  elif mode=='missing': pass\n"
            "  elif mode=='scalar': pr['author']='octocat'\n"
            "  else:\n"
            "   author={}\n"
            "   if '__typename' in author_fields: author['__typename']='User'\n"
            "   if 'login' in author_fields:\n"
            "    if mode=='malformed': author['login']=42\n"
            "    elif mode=='whitespace': author['login']='   '\n"
            "    else: author['login']=os.environ.get('AUTHOR_LOGIN','author-user')\n"
            "   pr['author']=author\n"
            " print(json.dumps({'data': {'repository': {'pullRequest': pr}}})); raise SystemExit\n"
            "if '-H' in a:\n"
            " if os.environ.get('DIFF_FAIL'): raise SystemExit(7)\n"
            " print('diff --git a/file.txt b/file.txt\\n@@ -1 +1 @@\\n-old\\n+new\\n'); raise SystemExit\n"
            "files=[{'filename':'file.txt','status':'modified','patch':'@@ -1 +1 @@\\n-old\\n+new'}]\n"
            "if os.environ.get('MISSING'): files=[{'filename':'missing.bin','status':'modified'}]\n"
            "print(json.dumps({'merge_base_commit':{'sha':'m'*40},'files':files}))\n"
        )
        self.calls = self.root / "calls"

    def run_script(self, *extra, env=None, first_capture=True,
                   expected_base=None, expected_head=None, output="capture.diff"):
        e = fake_gh_environment(self.calls, **(env or {}))
        command = [
            "--host", "github.com", "--owner", "o", "--repo", "r",
            "--number", "1", "--artifact-dir", str(self.artifact),
            "--output", output, "--gh", str(self.gh)]
        if first_capture:
            command.append("--first-capture")
        else:
            command.extend(["--expected-base", expected_base or "b" * 40,
                            "--expected-head", expected_head or "h" * 40])
        command.extend(extra)
        return run_python_script(SCRIPT, *command, env=e)

    def test_snapshot_capture_and_guards(self):
        result = self.run_script("--first-capture", "--expected-head", "wrong")
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(self.calls.exists())
        result = self.run_script(first_capture=False, expected_base="wrong",
                                 expected_head="wrong")
        self.assertNotEqual(result.returncode, 0)
        result = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)
        metadata = json.loads(result.stdout)
        self.assertEqual(metadata["merge_base_oid"], "m" * 40)
        self.assertEqual(metadata["pr_author"], "author-user")
        self.assertFalse(metadata["assembled_from_json"])
        self.assertTrue(metadata["complete"])
        self.assertIn("--hostname github.com", self.calls.read_text())
        self.assertNotEqual(self.run_script().returncode, 0)

    def test_pr_author_metadata_for_self_null_and_valid_logins(self):
        cases = (
            ("non-author", {}, "author-user"),
            ("self-authored", {"AUTHOR_LOGIN": "me"}, "me"),
            ("null-author", {"AUTHOR_MODE": "null"}, None),
            ("valid-login", {"AUTHOR_LOGIN": "author.user_1"}, "author.user_1"),
        )
        for name, env, expected in cases:
            with self.subTest(author_case=name):
                result = self.run_script(env=env, output=name + ".diff")
                self.assertEqual(result.returncode, 0, result.stderr)
                metadata = json.loads(result.stdout)
                self.assertEqual(metadata["pr_author"], expected)

    def test_missing_or_malformed_author_fails_closed(self):
        for mode in ("missing", "malformed", "whitespace", "scalar"):
            with self.subTest(author_mode=mode):
                result = self.run_script(env={"AUTHOR_MODE": mode})
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("invalid author", result.stderr)

        result = self.run_script(env={"AUTHOR_LOGIN": "author\nuser"})
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("snapshot GraphQL response has invalid author", result.stderr)

    def test_author_typename_selection_does_not_satisfy_login_requirement(self):
        query = "query { repository { pullRequest { author{__typename} } } }"
        pull_request_fields = graphql_selection_fields(
            query, ("repository", "pullRequest"))
        author_fields = graphql_selection_fields(
            query, ("repository", "pullRequest", "author"))
        self.assertIn("author", pull_request_fields)
        self.assertEqual(author_fields, {"__typename"})
        self.assertNotIn("login", author_fields)

        response = {
            "data": {
                "repository": {
                    "pullRequest": {
                        "headRefOid": "h" * 40,
                        "baseRefOid": "b" * 40,
                        "changedFiles": 1,
                        "author": {"__typename": "User"},
                    }
                }
            }
        }
        with mock.patch.object(fetch_pr_snapshot, "gh_call", return_value=response):
            with self.assertRaisesRegex(
                    fetch_pr_snapshot.TargetError, "invalid author"):
                fetch_pr_snapshot.graphql("gh", "github.com", "o", "r", 1)

    def test_aliased_login_is_not_treated_as_a_login_response_key(self):
        query = ("query { repoAlias: repository { pullRequest { author { "
                 "username: # response alias must not expose the schema field\n"
                 "login } } } }")
        author_fields = graphql_selection_fields(
            query, ("repoAlias", "pullRequest", "author"))
        self.assertEqual(author_fields, {"username"})
        self.assertNotIn("login", author_fields)
        self.assertEqual(graphql_selection_fields(query), {"repoAlias"})
        self.assertEqual(graphql_selection_fields(query, "repository"), set())
        self.assertEqual(graphql_selection_fields(
            query, ("repository", "pullRequest", "author")), set())

    def test_require_non_author_allows_only_a_verified_different_author(self):
        result = self.run_script(
            "--require-non-author", env={"AUTHOR_LOGIN": "author-user"},
            output="different-author.diff")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads(result.stdout)["pr_author"], "author-user")

        for login in ("me", "ME"):
            with self.subTest(pr_author=login):
                result = self.run_script(
                    "--require-non-author", env={"AUTHOR_LOGIN": login},
                    output="self-authored-" + login + ".diff")
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(
                    "cannot create hosted review: PR author is missing or matches acting account",
                    result.stderr)

        result = self.run_script(
            "--require-non-author", env={"AUTHOR_MODE": "null"},
            output="null-author-required.diff")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(
            "cannot create hosted review: PR author is missing or matches acting account",
            result.stderr)

    def test_json_fallback_records_coverage(self):
        result = self.run_script(env={"DIFF_FAIL": "1", "MISSING": "1", "CHANGED": "301"})
        self.assertEqual(result.returncode, 0, result.stderr)
        metadata = json.loads(result.stdout)
        self.assertTrue(metadata["assembled_from_json"])
        self.assertFalse(metadata["complete"])
        self.assertTrue(any("300" in gap for gap in metadata["coverage_gaps"]))
        self.assertTrue(any("missing patch" in gap for gap in metadata["coverage_gaps"]))

    def test_graphql_errors_and_diff_reconciliation(self):
        with mock.patch.object(fetch_pr_snapshot, "gh_call",
                               return_value={"errors": [{"message": "bad"}],
                                             "data": {"repository": {}}}):
            with self.assertRaises(fetch_pr_snapshot.TargetError):
                fetch_pr_snapshot.graphql("gh", "github.com", "o", "r", 1)

        diff = ('diff --git "a/old name" "b/new name"\n'
                'rename from old name\nrename to new name\n'
                '@@ -1 +1 @@\n-old\n+new\n').encode()
        self.assertEqual(fetch_pr_snapshot.parse_diff_paths(diff),
                         [("old name", "new name")])
        gaps = fetch_pr_snapshot._compare_gap(
            [{"filename": "new name", "previous_filename": "old name",
              "status": "renamed", "patch": "@@ -2 +2 @@\n-x\n+y"}], diff)
        self.assertTrue(any("hunk header" in gap for gap in gaps))
        empty = fetch_pr_snapshot._compare_gap(
            [{"filename": "new name", "previous_filename": "old name",
              "status": "renamed", "patch": "@@ -1 +1 @@\n-old\n+new"}],
            diff.replace(b"-old\n+new\n", b""))
        self.assertTrue(any("hunk" in gap for gap in empty))

    def test_quoted_git_paths_reconcile_with_compare_inventory(self):
        entries = (
            ("café.md", "modified", None, "@@ -1 +1 @@\n-old\n+new"),
            ("naïve.md", "renamed", "café.md", "@@ -1 +1 @@\n-before\n+after"),
            ('tab\t"quote.md', "modified", None, "@@ -1 +1 @@\n-a\n+b"),
        )
        quoted = (
            b'"a/caf\\303\\251.md"',
            b'"b/caf\\303\\251.md"',
            b'"a/na\\303\\257ve.md"',
            b'"b/na\\303\\257ve.md"',
            b'"a/tab\\t\\"quote.md"',
            b'"b/tab\\t\\"quote.md"',
        )
        diff = (
            b"diff --git " + quoted[0] + b" " + quoted[1]
            + b"\n--- " + quoted[0] + b"\n+++ " + quoted[1]
            + b"\n@@ -1 +1 @@\n-old\n+new\n"
            + b"diff --git " + quoted[0] + b" " + quoted[3]
            + b"\nsimilarity index 50%\nrename from "
            + b'"caf\\303\\251.md"\nrename to "na\\303\\257ve.md"'
            + b"\n--- " + quoted[0] + b"\n+++ " + quoted[3]
            + b"\n@@ -1 +1 @@\n-before\n+after\n"
            + b"diff --git " + quoted[4] + b" " + quoted[5]
            + b"\n--- " + quoted[4] + b"\n+++ " + quoted[5]
            + b"\n@@ -1 +1 @@\n-a\n+b\n"
        )
        files = [
            {"filename": name, "status": status, "previous_filename": previous,
             "patch": patch}
            for name, status, previous, patch in entries
        ]
        self.assertEqual(
            fetch_pr_snapshot.parse_diff_paths(diff),
            [("café.md", "café.md"), ("café.md", "naïve.md"),
             ('tab\t"quote.md', 'tab\t"quote.md')])
        self.assertEqual(fetch_pr_snapshot._compare_gap(files, diff), [])

        renamed_patch = fetch_pr_snapshot.patch_for_file(files[1])
        self.assertIn(b'diff --git "a/caf\\303\\251.md" "b/na\\303\\257ve.md"',
                      renamed_patch)
        self.assertIn(b'rename from "caf\\303\\251.md"', renamed_patch)
        self.assertIn(b'rename to "na\\303\\257ve.md"', renamed_patch)
        self.assertEqual(
            fetch_pr_snapshot._compare_gap(
                [files[1]], renamed_patch),
            [])

        graphql_response = {
            "data": {"repository": {"pullRequest": {
                "headRefOid": "h" * 40, "baseRefOid": "b" * 40,
                "changedFiles": len(files), "author": {"login": "author-user"}}}}
        }
        compare = {"files": files, "merge_base_commit": {"sha": "m" * 40}}
        with mock.patch.object(
                fetch_pr_snapshot, "gh_call",
                side_effect=[b"me\n", graphql_response, diff, compare]):
            from contextlib import redirect_stdout
            from io import StringIO

            stdout = StringIO()
            with redirect_stdout(stdout):
                status = fetch_pr_snapshot.main([
                    "--host", "github.com", "--owner", "o", "--repo", "r",
                    "--number", "1", "--artifact-dir", str(self.artifact),
                    "--output", "quoted.diff", "--first-capture"])
        self.assertEqual(status, 0)
        metadata = json.loads(stdout.getvalue())
        self.assertTrue(metadata["complete"])
        self.assertEqual(metadata["coverage_gaps"], [])

    def test_mixed_quoted_renames_and_trailing_space_paths_reconcile(self):
        patch = "@@ -1 +1 @@\n-old\n+new"
        files = [
            {"filename": "café.md", "previous_filename": "old notes.md",
             "status": "renamed", "patch": patch},
            {"filename": "new notes.md", "previous_filename": "café.md",
             "status": "renamed", "patch": patch},
            {"filename": "policy.md ", "status": "modified", "patch": patch},
        ]
        raw_diff = (
            b'diff --git a/old notes.md "b/caf\\303\\251.md"\n'
            b"similarity index 100%\nrename from old notes.md\n"
            b'rename to "caf\\303\\251.md"\n'
            b"@@ -1 +1 @@\n-old\n+new\n"
            b'diff --git "a/caf\\303\\251.md" b/new notes.md\n'
            b"similarity index 100%\n"
            b'rename from "caf\\303\\251.md"\nrename to new notes.md\n'
            b"@@ -1 +1 @@\n-old\n+new\n"
            b"diff --git a/policy.md  b/policy.md \n"
            b"@@ -1 +1 @@\n-old\n+new\n"
        )
        self.assertEqual(fetch_pr_snapshot.parse_diff_paths(raw_diff), [
            ("old notes.md", "café.md"),
            ("café.md", "new notes.md"),
            ("policy.md ", "policy.md "),
        ])
        self.assertEqual(fetch_pr_snapshot._compare_gap(files, raw_diff), [])

        assembled = b"".join(
            fetch_pr_snapshot.patch_for_file(item) for item in files)
        self.assertEqual(fetch_pr_snapshot._compare_gap(files, assembled), [])
        self.assertIn(
            b'diff --git a/old notes.md "b/caf\\303\\251.md"', assembled)
        self.assertIn(
            b'diff --git "a/caf\\303\\251.md" b/new notes.md', assembled)
        self.assertIn(
            b"diff --git a/policy.md  b/policy.md \n", assembled)

    def test_leading_space_paths_and_mismatched_rename_headers(self):
        leading_space_diff = (
            b"diff --git a/ name b/ name\n"
            b"@@ -1 +1 @@\n-old\n+new\n")
        leading_space_file = {
            "filename": " name", "status": "modified",
            "patch": "@@ -1 +1 @@\n-old\n+new",
        }
        self.assertEqual(
            fetch_pr_snapshot.parse_diff_paths(leading_space_diff),
            [(" name", " name")])
        self.assertEqual(
            fetch_pr_snapshot._compare_gap(
                [leading_space_file], leading_space_diff),
            [])

        multi_space_diff = (
            b"diff --git a/two words.txt b/two words.txt\n"
            b"@@ -1 +1 @@\n-old\n+new\n")
        multi_space_file = {
            "filename": "two words.txt", "status": "modified",
            "patch": "@@ -1 +1 @@\n-old\n+new",
        }
        self.assertEqual(
            fetch_pr_snapshot.parse_diff_paths(multi_space_diff),
            [("two words.txt", "two words.txt")])
        self.assertEqual(
            fetch_pr_snapshot._compare_gap([multi_space_file], multi_space_diff),
            [])

        ambiguous_rename_diff = (
            b"diff --git a/old words.txt b/new words.txt\n"
            b"rename from old words.txt\nrename to new words.txt\n"
            b"@@ -1 +1 @@\n-old\n+new\n")
        ambiguous_rename_file = {
            "filename": "new words.txt", "previous_filename": "old words.txt",
            "status": "renamed", "patch": "@@ -1 +1 @@\n-old\n+new",
        }
        self.assertEqual(
            fetch_pr_snapshot.parse_diff_paths(ambiguous_rename_diff), [])
        self.assertEqual(
            fetch_pr_snapshot._compare_gap(
                [ambiguous_rename_file], ambiguous_rename_diff),
            [])

        mismatched_rename_diff = (
            b"diff --git a/unrelated b/unrelated\n"
            b"rename from old.txt\nrename to new.txt\n"
            b"@@ -1 +1 @@\n-old\n+new\n")
        renamed_file = {
            "filename": "new.txt", "previous_filename": "old.txt",
            "status": "renamed", "patch": "@@ -1 +1 @@\n-old\n+new",
        }
        gaps = fetch_pr_snapshot._compare_gap(
            [renamed_file], mismatched_rename_diff)
        self.assertTrue(
            any("missing compare file new.txt" in gap for gap in gaps), gaps)


if __name__ == "__main__":
    unittest.main()
