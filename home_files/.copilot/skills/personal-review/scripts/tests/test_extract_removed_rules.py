import hashlib
import importlib.util
import json
import os
import stat
import subprocess
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from personal_review_test_support import (
    SCRIPTS,
    TemporaryDirectoryTestCase,
    isolated_environment,
    make_private_directory,
    run_python_script,
)


SCRIPT = SCRIPTS / "extract_removed_rules.py"
sys.path.insert(0, str(SCRIPT.parent))
SPEC = importlib.util.spec_from_file_location("extract_removed_rules", SCRIPT)
EXTRACTOR = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = EXTRACTOR
SPEC.loader.exec_module(EXTRACTOR)

DIFF_NAME = "review.diff"
RULE = "The API must preserve cursor progress."


def file_diff(hunks, old="a/docs/policy.md", new="b/docs/policy.md", *,
              headers=True, metadata=""):
    file_headers = f"--- {old}\n+++ {new}\n" if headers else ""
    return f"diff --git {old} {new}\n{metadata}{file_headers}{hunks}"


def replacement(removed=RULE, added=RULE, line=1):
    return f"@@ -{line} +{line} @@\n-{removed}\n+{added}\n"


def build_report(diff):
    return EXTRACTOR.build_report(diff.encode("utf-8"), DIFF_NAME)


class ExtractRemovedRulesTests(unittest.TestCase):
    def test_report_schema_preserves_left_ranges_and_capture_layer(self):
        layer = "staged HEAD-to-index"
        diff = f"BEGIN LAYER: {layer}\n" + file_diff(
            "@@ -21,4 +21 @@\n"
            "-The API must preserve cursor progress because the client relies\n"
            "-on the server returning the next page token.\n"
            "-2. Never silently reuse an existing artifact name.\n"
            "-Confirm the source digest before review.\n"
            "+The caller now verifies cursor state.\n"
        ) + f"END LAYER: {layer}\n"
        report = build_report(diff)

        self.assertEqual(set(report), {
            "diff_path", "diff_sha256", "diff_lines", "files_with_removals",
            "skipped_files_with_removals", "removed_items", "summary",
        })
        self.assertEqual(report["diff_path"], DIFF_NAME)
        self.assertEqual(report["diff_sha256"], hashlib.sha256(diff.encode()).hexdigest())
        self.assertEqual(report["diff_lines"], len(diff.splitlines()))
        self.assertEqual(report["files_with_removals"], ["docs/policy.md"])
        self.assertEqual(report["summary"], {
            "total_removed_items": 3, "unmatched_count": 3, "likely_relocated_count": 0,
            "skipped_files_count": 0, "normative_count": 3, "code_block_count": 0,
        })
        rules = report["removed_items"]
        self.assertEqual([(r["start_line"], r["end_line"]) for r in rules],
                         [(21, 22), (23, 23), (24, 24)])
        self.assertIn("next page token", rules[0]["text"])
        for rule in rules:
            with self.subTest(rule=rule["id"]):
                self.assertEqual(set(rule), {
                    "id", "path", "layer", "start_line", "end_line", "side",
                    "kind", "text", "text_truncated", "status", "candidate_matches",
                })
                self.assertEqual((rule["side"], rule["layer"]), ("LEFT", layer))
                self.assertIs(rule["text_truncated"], False)

    def test_normative_boundaries_keywords_and_truncation(self):
        for boundary in ("", "## A separate section"):
            with self.subTest(boundary=boundary):
                report = build_report(file_diff(
                    "@@ -1,3 +1 @@\n-The first rule must be preserved\n"
                    f"-{boundary}\n-The second rule must be preserved.\n"
                    "+The rules are reorganized.\n"
                ))
                self.assertEqual(report["summary"]["normative_count"], 2)
                self.assertEqual([(r["start_line"], r["end_line"])
                                  for r in report["removed_items"]], [(1, 1), (3, 3)])

        for keyword in ("always", "avoid", "ensure", "ensures", "should", "every"):
            with self.subTest(keyword=keyword):
                text = f"The operator {keyword} preserve meaningful tokens."
                report = build_report(file_diff(f"@@ -1 +0,0 @@\n-{text}\n"))
                self.assertEqual(report["summary"]["normative_count"], 1)
                self.assertEqual([(r["kind"], r["text"]) for r in report["removed_items"]],
                                 [("normative_rule", text)])

        with self.subTest(case="500-character cap"):
            text = "The API must " + "preserve " * 80 + "cursor progress."
            item, = build_report(file_diff(f"@@ -1 +0,0 @@\n-{text}\n"))["removed_items"]
            self.assertEqual(item["text"], text[:500])
            self.assertIs(item["text_truncated"], True)

    def test_fenced_blocks_within_and_across_hunks(self):
        layer = "unstaged index-to-worktree"
        cases = (
            ("single hunk", f"=== BEGIN LAYER: {layer} ===\n",
             "@@ -8,4 +8 @@\n-```sh\n-never-overwrite --output result.json\n"
             "-verify-that-the-digest-matches\n-```\n+See the updated workflow.\n",
             f"=== END LAYER: {layer} ===\n",
             [("code_block", 8, 11)], "never-overwrite --output result.json", layer),
            ("contiguous hunks", f"BEGIN LAYER: {layer}\n",
             "@@ -10,2 +10,0 @@\n-```sh\n-removed command in first hunk\n"
             "@@ -12,2 +10,0 @@\n-removed command in second hunk\n-```\n",
             f"END LAYER: {layer}\n",
             [("code_block", 10, 11), ("code_block", 12, 13)],
             "removed command in second hunk", layer),
            ("gap between hunks", "",
             "@@ -10,2 +10,0 @@\n-```sh\n-removed command in first hunk\n"
             "@@ -100 +98,0 @@\n-The API must preserve cursor progress after the gap.\n",
             "", [("code_block", 10, 11), ("normative_rule", 100, 100)], "after the gap", None),
        )
        for name, begin, hunks, end, expected, text, expected_layer in cases:
            with self.subTest(case=name):
                report = build_report(begin + file_diff(hunks) + end)
                items = report["removed_items"]
                self.assertEqual([(i["kind"], i["start_line"], i["end_line"]) for i in items],
                                 expected)
                kinds = [kind for kind, _, _ in expected]
                self.assertEqual(report["summary"]["code_block_count"], kinds.count("code_block"))
                self.assertEqual(report["summary"]["normative_count"], kinds.count("normative_rule"))
                self.assertEqual(report["summary"]["total_removed_items"], len(expected))
                self.assertIn(text, items[-1]["text"])
                self.assertEqual(items[-1]["layer"], expected_layer)

    def test_lexical_and_multiline_relocation_candidates(self):
        with self.subTest(case="lexical matches and unmatched removals"):
            report = build_report(file_diff(
                f"@@ -4,2 +4,2 @@\n-{RULE}\n-Never include raw access tokens in logs.\n"
                "+The pagination helper must preserve cursor progress.\n"
                "+Logging now records request duration only.\n"
            ))
            self.assertEqual(report["summary"]["likely_relocated_count"], 1)
            self.assertEqual(report["summary"]["unmatched_count"], 1)
            matched, unmatched = report["removed_items"]
            self.assertEqual(matched["status"], "likely_relocated")
            candidate = matched["candidate_matches"][0]
            self.assertEqual(set(candidate), {"path", "line", "score", "layer"})
            self.assertEqual((candidate["path"], candidate["line"]), ("docs/policy.md", 4))
            self.assertGreaterEqual(candidate["score"], 0.35)
            self.assertEqual(candidate["layer"], "")
            self.assertEqual(unmatched["status"], "unmatched")
            self.assertEqual(unmatched["candidate_matches"], [])

        with self.subTest(case="two removed lines relocated to one added line"):
            diff = file_diff(
                "@@ -1,2 +1 @@\n"
                "-The API must preserve cursor\n"
                "-progress across every response.\n"
                "+The API must preserve cursor progress across every response.\n"
            )
            item, = build_report(diff)["removed_items"]
            self.assertEqual(item["status"], "likely_relocated")
            self.assertEqual(item["candidate_matches"], [
                {"path": "docs/policy.md", "line": 1, "score": 1.0, "layer": ""}
            ])

        with self.subTest(case="one removed line reflowed over three added lines"):
            diff = file_diff(
                "@@ -1 +1,3 @@\n"
                "-The API must preserve cursor progress across every response.\n"
                "+The API must preserve cursor\n"
                "+progress across every\n"
                "+response.\n"
            )
            item, = build_report(diff)["removed_items"]
            self.assertEqual(item["status"], "likely_relocated")
            self.assertEqual(item["candidate_matches"], [
                {"path": "docs/policy.md", "line": 1, "score": 1.0, "layer": ""}
            ])

        with self.subTest(case="tighter windows win score ties before overlap filtering"):
            diff = file_diff(
                "@@ -1 +0,0 @@\n"
                "-The API must preserve cursor progress.\n"
            ) + file_diff(
                "@@ -0,0 +1,2 @@\n"
                "+The API must preserve cursor progress.\n"
                "+The API must preserve cursor progress.\n",
                old="/dev/null", new="b/docs/policy.md",
            )
            item, = build_report(diff)["removed_items"]
            self.assertEqual(item["candidate_matches"], [
                {"path": "docs/policy.md", "line": line, "score": 1.0, "layer": ""}
                for line in (1, 2)
            ])

        with self.subTest(case="same path and line in separate capture layers"):
            diff = file_diff("@@ -4 +0,0 @@\n-" + RULE + "\n")
            layers = ("staged HEAD-to-index", "unstaged index-to-worktree")
            for layer in layers:
                diff += (
                    f"BEGIN LAYER: {layer}\n"
                    + file_diff(f"@@ -0,0 +4 @@\n+{RULE}\n")
                    + f"END LAYER: {layer}\n"
                )
            item, = build_report(diff)["removed_items"]
            self.assertEqual(item["candidate_matches"], [
                {
                    "path": "docs/policy.md", "line": 4, "score": 1.0, "layer": layer
                }
                for layer in layers
            ])

        with self.subTest(case="should remains a matching token"):
            item, = build_report(file_diff(replacement("Should.", "Should.")))["removed_items"]
            self.assertEqual(item["status"], "likely_relocated")

        lines = [
            "The API must preserve cursor progress while clients traverse the result,",
            "while retaining each continuation token supplied by the server, which clients should save,",
            "and each subsequent request must use that saved token until",
            "the final page is returned.",
        ]
        removed = file_diff("@@ -1,4 +0,0 @@\n" + "".join(f"-{line}\n" for line in lines))
        for copies, starts in ((1, [1]), (2, [1, 5]), (4, [1, 5, 9])):
            with self.subTest(paragraph_copies=copies):
                added = (
                    "diff --git a/docs/new.md b/docs/new.md\n--- /dev/null\n+++ b/docs/new.md\n"
                    f"@@ -0,0 +1,{4 * copies} @@\n"
                    + "".join(f"+{line}\n" for line in lines * copies)
                )
                report = build_report(removed + added)
                self.assertEqual(report["summary"]["normative_count"], 1)
                item, = report["removed_items"]
                self.assertEqual(item["text"], "\n".join(lines))
                self.assertEqual(item["status"], "likely_relocated")
                self.assertEqual(item["candidate_matches"], [
                    {"path": "docs/new.md", "line": line, "score": 1.0, "layer": ""}
                    for line in starts
                ])

    def test_reports_non_prose_removals_as_skipped(self):
        paths = ["CODEOWNERS", "scripts/start.sh", "src/runtime.py"]
        diff = file_diff(replacement("/docs/ @old-team", "/docs/ @new-team"),
                         "a/CODEOWNERS", "b/CODEOWNERS")
        diff += "".join(file_diff(replacement("Never trust input.", "Validate it."),
                                  f"a/{path}", f"b/{path}") for path in paths[1:])
        report = build_report(diff)
        self.assertEqual(report["files_with_removals"], [])
        self.assertEqual(report["skipped_files_with_removals"], paths)
        self.assertEqual(report["removed_items"], [])
        self.assertEqual(report["summary"]["total_removed_items"], 0)
        self.assertEqual(report["summary"]["skipped_files_count"], len(paths))

    def test_diff_paths_with_quotes_spaces_renames_and_prefixes(self):
        cases = (
            ("quoted spaces", '"a/docs/policy notes.md"', '"b/docs/policy notes.md"',
             "docs/policy notes.md", "docs/policy notes.md", (True,), ""),
            ("unquoted spaces", "a/my doc.md", "b/my doc.md", "my doc.md", "my doc.md",
             (True, False), ""),
            ("unquoted rename", "a/old policy.md", "b/new policy.md",
             "old policy.md", "new policy.md", (True,), ""),
            ("UTF-8 octal", r'"a/caf\303\251.md"', r'"b/caf\303\251.md"',
             "café.md", "café.md", (True, False), ""),
            ("UTF-8 raw with escape", '"a/café\\tpolicy.md"', '"b/café\\tpolicy.md"',
             "café\tpolicy.md", "café\tpolicy.md", (True, False), ""),
            ("mnemonic prefixes", "i/docs/old.md", "w/docs/new.md",
             "docs/old.md", "docs/new.md", (True, False), ""),
            ("JSON-fallback rename", '"a/docs/old policy.md"', '"b/docs/new policy.md"',
             "docs/old policy.md", "docs/new policy.md", (False,),
             "similarity index 100%\nrename from docs/old policy.md\nrename to docs/new policy.md\n"),
            ("JSON-fallback rename with unquoted spaces", "a/docs/old policy.md",
             "b/docs/new policy.md", "docs/old policy.md", "docs/new policy.md", (False,),
             "rename from docs/old policy.md\nrename to docs/new policy.md\n"),
        )
        for case, old, new, old_path, new_path, header_modes, metadata in cases:
            for headers in header_modes:
                with self.subTest(case=case, file_headers=headers):
                    report = build_report(file_diff(replacement(line=7), old, new,
                                                    headers=headers, metadata=metadata))
                    self.assertEqual(report["files_with_removals"], [old_path])
                    item, = report["removed_items"]
                    self.assertEqual((item["path"], item["start_line"]), (old_path, 7))
                    self.assertEqual(item["candidate_matches"][0]["path"], new_path)

    def test_path_whitespace_and_mixed_quoted_rename_headers(self):
        cases = (
            ("trailing space with file headers",
             file_diff(replacement(line=3), "a/policy.md ", "b/policy.md "),
             "policy.md ", "policy.md "),
            ("trailing space without file headers",
             file_diff(replacement(line=3), "a/policy.md ", "b/policy.md ",
                       headers=False),
             "policy.md ", "policy.md "),
            ("leading space", file_diff(
                replacement(line=3), "a/ policy.md", "b/ policy.md"),
             " policy.md", " policy.md"),
            ("unquoted old and quoted new",
             'diff --git a/old notes.md "b/caf\\303\\251.md"\n'
             'rename from old notes.md\nrename to "caf\\303\\251.md"\n'
             '--- a/old notes.md\n+++ "b/caf\\303\\251.md"\n'
             + replacement(line=3),
             "old notes.md", "café.md"),
            ("quoted old and unquoted new",
             'diff --git "a/caf\\303\\251.md" b/new notes.md\n'
             'rename from "caf\\303\\251.md"\nrename to new notes.md\n'
             '--- "a/caf\\303\\251.md"\n+++ b/new notes.md\n'
             + replacement(line=3),
             "café.md", "new notes.md"),
        )
        for name, diff, old_path, new_path in cases:
            with self.subTest(case=name):
                removed, added, _ = EXTRACTOR.parse_unified_diff(diff)
                self.assertEqual(removed[0].path, old_path)
                self.assertEqual(added[0].path, new_path)

        mixed = build_report(cases[-2][1])
        self.assertEqual(mixed["removed_items"][0]["path"], "old notes.md")
        reverse = build_report(cases[-1][1])
        self.assertEqual(reverse["removed_items"][0]["path"], "café.md")

    def test_hunk_content_is_not_mistaken_for_headers_or_end_of_hunk(self):
        with self.subTest(case="header-like content"):
            removed, added, _ = EXTRACTOR.parse_unified_diff(file_diff(
                replacement("-- Never discard the complete policy.",
                            "++ Never discard the complete policy.")
            ))
            self.assertEqual([r.text for r in removed], ["-- Never discard the complete policy."])
            self.assertEqual([r.text for r in added], ["++ Never discard the complete policy."])

        with self.subTest(case="diff.suppressBlankEmpty"):
            diff = file_diff(
                "@@ -1,2 +1,2 @@\n-Never discard the prior rule.\n\n+Preserve the updated rule.\n"
            )
            _, added, _ = EXTRACTOR.parse_unified_diff(diff)
            self.assertEqual([(r.line_number, r.text) for r in added],
                             [(2, "Preserve the updated rule.")])
            report = build_report(diff)
            self.assertEqual(report["summary"]["total_removed_items"], 1)
            self.assertEqual(report["removed_items"][0]["text"], "Never discard the prior rule.")

    def test_invalid_hunks_and_layer_markers_fail_closed(self):
        for diff, error in (
            (file_diff("@@ unsupported @@\n"), "unsupported or malformed unified-diff hunk header"),
            (file_diff("@@ -1,2 +1,2 @@\n-Never discard this rule.\n"),
             "unified-diff hunk ended before its declared line counts"),
            (file_diff("@@ -1 +1 @@\n-Never discard this rule.\n+Preserve this rule.\n"
                       "-Extra removed line.\n"),
             "unexpected hunk content outside declared counts"),
            (file_diff("@@ -1 +1 @@\n-Never discard this rule.\n+Preserve this rule.\n"
                       "+Extra added line.\n"),
             "unexpected hunk content outside declared counts"),
            (file_diff("@@ -1 +1 @@\n-Never discard this rule.\n+Preserve this rule.\n"
                       " Extra context line.\n"),
             "unexpected hunk content outside declared counts"),
            (replacement(), "unified-diff hunk is missing file headers"),
            ("BEGIN LAYER: first\nBEGIN LAYER: second\n", "nested capture layer markers are invalid"),
            ("BEGIN LAYER: first\nEND LAYER: second\n",
             "capture layer end marker does not match its begin marker"),
        ):
            with self.subTest(error=error):
                with self.assertRaisesRegex(EXTRACTOR.ExtractError, error):
                    EXTRACTOR.parse_unified_diff(diff)

        with self.subTest(case="headerless hunk in second layer"):
            diff = (
                "BEGIN LAYER: first\n"
                + file_diff(replacement())
                + "END LAYER: first\n"
                + "BEGIN LAYER: second\n"
                + "@@ -1 +1 @@\n"
            )
            with self.assertRaisesRegex(
                EXTRACTOR.ExtractError, "unified-diff hunk is missing file headers"
            ):
                EXTRACTOR.parse_unified_diff(diff)

        with self.subTest(case="no newline marker after hunk"):
            removed, added, _ = EXTRACTOR.parse_unified_diff(file_diff(
                "@@ -1 +1 @@\n-Never discard this rule.\n+Preserve this rule.\n"
                "\\ No newline at end of file\n"
            ))
            self.assertEqual([item.text for item in removed], ["Never discard this rule."])
            self.assertEqual([item.text for item in added], ["Preserve this rule."])


class ExtractRemovedRulesCliTests(TemporaryDirectoryTestCase):
    def setUp(self):
        super().setUp()
        self.diff = self.root / DIFF_NAME
        self.diff.write_bytes(file_diff(replacement()).encode("utf-8"))
        self.git_env = isolated_environment(self.root)

    def run_cli(self, *args, diff=None):
        return run_python_script(
            SCRIPT, "--diff", diff or self.diff, *args,
            env=self.git_env, timeout=5)

    def assert_cli_error(self, error, *args, diff=None):
        result = self.run_cli(*args, diff=diff)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(error, result.stderr)

    def test_digest_and_artifact_argument_validation(self):
        digest = hashlib.sha256(self.diff.read_bytes()).hexdigest()
        result = self.run_cli("--expected-sha256", digest)
        self.assertEqual(result.returncode, 0, result.stderr)
        report = json.loads(result.stdout)
        self.assertEqual(report["diff_sha256"], digest)
        self.assertEqual(report["summary"]["total_removed_items"], 1)

        for args, error in (
            (("--expected-sha256", "0" * 64), "does not match"),
            (("--expected-sha256", ""), "64 hexadecimal"),
            (("--artifact-dir", self.root), "must be supplied together"),
            (("--output", "rules.json"), "must be supplied together"),
            (("--repo-root", self.root), "requires --artifact-dir and --output"),
        ):
            with self.subTest(args=args):
                self.assert_cli_error(error, *args)

    def test_diff_input_must_be_a_regular_non_symlink_file(self):
        link, directory, fifo, missing = [
            self.root / name for name in ("symlink", "directory", "fifo", "missing")
        ]
        link.symlink_to(self.diff)
        directory.mkdir()
        os.mkfifo(fifo)
        for path in (link, directory, fifo, missing):
            with self.subTest(kind=path.name):
                self.assert_cli_error("regular non-symlink", diff=path)

    def test_artifact_output_is_private_and_never_overwritten(self):
        artifact = make_private_directory(self.root / "artifacts")
        args = ("--artifact-dir", artifact, "--output")
        output = artifact / "rules.json"
        result = self.run_cli(*args, output.name)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(stat.S_IMODE(output.stat().st_mode), 0o600)
        self.assertIn("removed_items", json.loads(output.read_text(encoding="utf-8")))

        output.write_text("preserve existing artifact", encoding="utf-8")
        link = artifact / "linked.json"
        link.symlink_to(output)
        for path in (output, link):
            with self.subTest(output=path.name):
                self.assert_cli_error("already exists", *args, path.name)
                self.assertEqual(output.read_text(encoding="utf-8"), "preserve existing artifact")
        self.assertTrue(link.is_symlink())

    def test_artifact_directory_inside_repo_is_rejected(self):
        repo = self.root / "repo"
        result = subprocess.run(["git", "init", "-q", str(repo)], capture_output=True,
                                text=True, timeout=5, env=self.git_env)
        self.assertEqual(result.returncode, 0, result.stderr)
        artifact = make_private_directory(repo / "artifacts")
        self.assert_cli_error("outside repository and worktrees",
                              "--artifact-dir", artifact, "--output", "rules.json",
                              "--repo-root", repo)
        self.assertFalse((artifact / "rules.json").exists())


if __name__ == "__main__":
    unittest.main()
