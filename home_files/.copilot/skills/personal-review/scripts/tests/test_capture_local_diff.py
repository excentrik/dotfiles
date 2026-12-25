import hashlib
import json
import os
import stat
import struct
import subprocess
import sys
import unittest
from contextlib import redirect_stdout
from io import StringIO
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
from personal_review_test_support import (
    ROOT,
    SCRIPTS,
    TemporaryDirectoryTestCase,
    isolated_environment,
    make_private_directory,
    run_python_script,
)


SCRIPT = SCRIPTS / "capture_local_diff.py"
sys.path.insert(0, str(ROOT / "scripts"))
import capture_local_diff
import pr_common
from pr_common import TargetError, validate_artifact_dir


class CaptureTests(TemporaryDirectoryTestCase):
    def setUp(self):
        super().setUp()
        self.home = make_private_directory(self.root / "home")
        self.env = isolated_environment(self.home)
        self.repo = self.root / "repo"
        self.repo.mkdir()
        self.artifact = make_private_directory(self.root / "artifacts")
        self.git("init", "-q")
        self.git("config", "user.name", "Test User")
        self.git("config", "user.email", "test@example.com")
        (self.repo / "tracked.txt").write_bytes(b"base\n")
        self.git("add", "tracked.txt")
        self.git("commit", "-qm", "base")
        self.base = self.git("rev-parse", "HEAD")

    def git(self, *args):
        result = subprocess.run(
            ["git", "-c", "commit.gpgsign=false", "-C", str(self.repo), *args],
            env=self.env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=True)
        return result.stdout.decode().strip()

    def git_info_path(self, name):
        path = Path(self.git("rev-parse", "--git-path", "info/" + name))
        return path if path.is_absolute() else self.repo / path

    def capture(self, mode="all local content", merge=None, output="capture.diff",
                artifact=None, include_base=True, base=None, expected_head=None):
        arguments = ["--repo", self.repo, "--expected-head",
                     expected_head or self.git("rev-parse", "HEAD"), "--mode", mode,
                     "--artifact-dir", artifact or self.artifact, "--output", output]
        if include_base:
            arguments.extend(["--base", base or self.base,
                              "--merge-base", merge or self.base])
        return run_python_script(SCRIPT, *arguments, env=self.env)

    def test_all_local_content_layers_modes_and_artifacts(self):
        (self.repo / "tracked.txt").write_bytes(b"committed\n")
        self.git("commit", "-qam", "committed change")
        (self.repo / "tracked.txt").write_bytes(b"work\r\nno-final")
        staged = self.repo / "staged.txt"
        staged.write_bytes(b"staged\n")
        self.git("add", "staged.txt")
        dash = self.repo / "-"
        dash.write_bytes(b"dash\n")
        self.git("add", "--", "-")
        script = self.repo / "run.sh"
        script.write_bytes(b"#!/bin/sh\n")
        script.chmod(0o755)
        result = self.capture()
        self.assertEqual(result.returncode, 0, result.stderr)
        output = (self.artifact / "capture.diff").read_bytes()
        self.assertIn(b"BEGIN LAYER: committed merge-base-to-HEAD", output)
        self.assertIn(b"BEGIN LAYER: staged HEAD-to-index", output)
        self.assertNotIn(b"staged merge-base-to-index", output)
        committed = output[output.index(b"BEGIN LAYER: committed"):
                           output.index(b"END LAYER: committed")]
        staged_layer = output[output.index(b"BEGIN LAYER: staged"):
                              output.index(b"END LAYER: staged")]
        self.assertIn(b"tracked.txt", committed)
        self.assertIn(b"staged.txt", staged_layer)
        self.assertIn(b"a/- b/-", output)
        self.assertIn(b"new file mode 100755", output)
        metadata = json.loads(result.stdout)
        entries = {item["path"]: item for item in metadata["captured_worktree"]}
        self.assertEqual(set(entries), {"tracked.txt", "run.sh"})
        for path, expected in {"tracked.txt": b"work\r\nno-final",
                               "run.sh": b"#!/bin/sh\n"}.items():
            captured = Path(entries[path]["captured_path"])
            self.assertEqual(stat.S_IMODE(captured.stat().st_mode), 0o600)
            self.assertEqual(captured.read_bytes(), expected)

    def test_unstaged_headers_modes_and_deletions(self):
        plain = self.repo / "plain.txt"
        space = self.repo / "space name.txt"
        deleted = self.repo / "deleted.txt"
        for path in (plain, space, deleted):
            path.write_bytes((path.name + "\n").encode())
            self.git("add", path.name)
        self.git("commit", "-qm", "files")
        self.base = self.git("rev-parse", "HEAD")
        plain.write_bytes(b"plain changed\n")
        space.write_bytes(b"space changed\n")
        space.chmod(0o755)
        deleted.write_bytes(b"changed before delete\n")
        deleted.unlink()
        result = self.capture()
        self.assertEqual(result.returncode, 0, result.stderr)
        output = (self.artifact / "capture.diff").read_text()
        self.assertIn("diff --git a/space name.txt b/space name.txt", output)
        self.assertIn("old mode 100644", output)
        self.assertIn("new mode 100755", output)
        self.assertEqual(output.count("old mode"), 1)
        self.assertIn("--- a/deleted.txt", output)
        self.assertIn("/dev/null", output)
        self.assertIn("plain.txt", output)
        executable = self.repo / "executable.sh"
        executable.write_bytes(b"#!/bin/sh\nexit 0\n")
        executable.chmod(0o755)
        self.git("add", "executable.sh")
        self.git("commit", "-qm", "executable")
        self.base = self.git("rev-parse", "HEAD")
        executable.write_bytes(b"#!/bin/sh\nexit 10\n")
        executable.chmod(0o755)
        executable_artifact = self.root / "executable-artifacts"
        executable_artifact.mkdir(mode=0o700)
        result = self.capture(output="executable.diff",
                              artifact=executable_artifact)
        self.assertEqual(result.returncode, 0, result.stderr)
        executable_diff = (executable_artifact / "executable.diff").read_text()
        executable_section = executable_diff[
            executable_diff.index("diff --git a/executable.sh"):
            executable_diff.index("diff --git a/plain.txt")
        ]
        self.assertIn("+exit 10", executable_section)
        self.assertNotIn("old mode", executable_section)

    def test_diff_no_index_preserves_hunk_headers_and_quotes_paths(self):
        diff = capture_local_diff.diff_no_index(
            self.repo, self.artifact, "markers.txt", b"-- removed\n",
            b"++ added\n", "markers", 1, 0o100644, 0o100644)
        self.assertIn(b"--- removed\n", diff)
        self.assertIn(b"+++ added\n", diff)
        self.assertEqual(diff.count(b"--- a/markers.txt\n"), 1)
        self.assertEqual(diff.count(b"+++ b/markers.txt\n"), 1)

        paths = (
            ("tab\tfile.txt", b'"a/tab\\tfile.txt"', b'"b/tab\\tfile.txt"'),
            ('quote"name.txt', b'"a/quote\\"name.txt"', b'"b/quote\\"name.txt"'),
            ("café.md", b'"a/caf\\303\\251.md"', b'"b/caf\\303\\251.md"'),
            ("line\nbreak.txt", b'"a/line\\nbreak.txt"', b'"b/line\\nbreak.txt"'),
        )
        for index, (path, left, right) in enumerate(paths, start=1):
            with self.subTest(path=path):
                content = capture_local_diff.diff_no_index(
                    self.repo, self.artifact, path, b"before\n", b"after\n",
                    "quoted-content", index, 0o100644, 0o100644)
                self.assertTrue(content.startswith(
                    b"diff --git " + left + b" " + right + b"\n"))
                self.assertIn(b"--- " + left + b"\n", content)
                self.assertIn(b"+++ " + right + b"\n", content)

                mode_only = capture_local_diff.diff_no_index(
                    self.repo, self.artifact, path, b"same\n", b"same\n",
                    "quoted-mode", index, 0o100644, 0o100755)
                self.assertEqual(
                    mode_only,
                    b"diff --git " + left + b" " + right
                    + b"\nold mode 100644\nnew mode 100755\n")

    def test_diff_no_index_rewrites_binary_paths_and_deleted_executable_mode(self):
        binary = capture_local_diff.diff_no_index(
            self.repo, self.artifact, "binary.dat", b"\x00old",
            b"\x00new", "binary", 1, 0o100644, 0o100644)
        self.assertIn(
            b"Binary files a/binary.dat and b/binary.dat differ\n", binary)
        self.assertNotIn(b"binary-1-old", binary)
        self.assertNotIn(b"binary-1-new", binary)

        deleted = capture_local_diff.diff_no_index(
            self.repo, self.artifact, "deleted.sh", b"#!/bin/sh\n", None,
            "deleted", 1, 0o100755, None)
        self.assertIn(b"deleted file mode 100755\n", deleted)
        self.assertNotIn(b"deleted file mode 100644\n", deleted)

    def test_parse_worktree_roots_rejects_truncated_output(self):
        for output in (b"worktree /repo", b""):
            with self.subTest(output=output):
                with self.assertRaisesRegex(
                        ValueError, "truncated Git worktree list"):
                    pr_common.parse_worktree_roots(output)

    def test_executable_mode_only_changes_are_captured_in_local_layers(self):
        executable = self.repo / "mode.sh"
        executable.write_bytes(b"#!/bin/sh\n")
        executable.chmod(0o644)
        self.git("add", "mode.sh")
        self.git("commit", "-qm", "add non-executable script")
        self.base = self.git("rev-parse", "HEAD")

        for old_mode, new_mode in ((0o644, 0o755), (0o755, 0o644)):
            executable.chmod(new_mode)
            for index, mode in enumerate(
                    ("all local content", "local changes only")):
                with self.subTest(old_mode=old_mode, new_mode=new_mode, mode=mode):
                    artifact = make_private_directory(
                        self.root / "mode-artifacts-{}-{}".format(new_mode, index))
                    result = self.capture(
                        mode, artifact=artifact,
                        output="mode-{}-{}.diff".format(new_mode, index))
                    self.assertEqual(result.returncode, 0, result.stderr)
                    diff = (artifact / "mode-{}-{}.diff".format(
                        new_mode, index)).read_bytes()
                    self.assertIn(b"diff --git a/mode.sh b/mode.sh\n", diff)
                    self.assertIn(
                        "old mode {:06o}\n".format(
                            0o100644 if old_mode == 0o644 else 0o100755).encode(),
                        diff)
                    self.assertIn(
                        "new mode {:06o}\n".format(
                            0o100644 if new_mode == 0o644 else 0o100755).encode(),
                        diff)
            if new_mode == 0o755:
                executable.chmod(0o755)
                self.git("add", "mode.sh")
                self.git("commit", "-qm", "make script executable")
                self.base = self.git("rev-parse", "HEAD")

    def test_core_filemode_false_ignores_raw_chmod_change(self):
        script = self.repo / "mode.sh"
        script.write_bytes(b"#!/bin/sh\n")
        script.chmod(0o644)
        self.git("add", "mode.sh")
        self.git("commit", "-qm", "add script")
        self.base = self.git("rev-parse", "HEAD")
        self.git("config", "core.filemode", "false")
        script.chmod(0o755)

        result = self.capture("local changes only", include_base=False)
        self.assertEqual(result.returncode, 0, result.stderr)
        output = (self.artifact / "capture.diff").read_bytes()
        unstaged = output[
            output.index(b"BEGIN LAYER: unstaged index-to-worktree"):
            output.index(b"END LAYER: unstaged index-to-worktree")]
        self.assertNotIn(b"diff --git a/mode.sh b/mode.sh", unstaged)
        self.assertNotIn(b"old mode", unstaged)

        script.write_bytes(b"#!/bin/sh\nchanged\n")
        self.artifact = make_private_directory(
            self.root / "filemode-false-content-artifacts")
        result = self.capture("local changes only", include_base=False,
                              output="content.diff")
        self.assertEqual(result.returncode, 0, result.stderr)
        content_diff = (self.artifact / "content.diff").read_bytes()
        self.assertIn(b"+changed\n", content_diff)
        self.assertNotIn(b"old mode", content_diff)
        self.assertNotIn(b"new mode", content_diff)

    def test_relative_artifact_directory_resolves_outside_repo_cwd(self):
        relative_artifact = "relative-artifacts"
        make_private_directory(self.root / relative_artifact)
        arguments = [
            "--repo", str(self.repo), "--expected-head", self.git("rev-parse", "HEAD"),
            "--base", self.base, "--merge-base", self.base,
            "--mode", "all local content", "--artifact-dir", relative_artifact,
            "--output", "relative.diff",
        ]
        result = subprocess.run(
            [sys.executable, "-B", str(SCRIPT), *arguments], cwd=self.root,
            env=self.env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue((self.root / relative_artifact / "relative.diff").is_file())
        self.assertFalse((self.repo / relative_artifact).exists())

    def test_colon_prefixed_path_uses_its_own_indexed_blob(self):
        special = self.repo / "0:payload"
        payload = self.repo / "payload"
        special.write_bytes(b"zero-stage baseline\n")
        payload.write_bytes(b"payload baseline\n")
        self.git("add", "--", "0:payload", "payload")
        self.git("commit", "-qm", "add colon-prefixed path")
        self.base = self.git("rev-parse", "HEAD")

        special.write_bytes(b"zero-stage changed\n")
        result = self.capture("local changes only", include_base=False)
        self.assertEqual(result.returncode, 0, result.stderr)

        output = (self.artifact / "capture.diff").read_bytes()
        unstaged = output[
            output.index(b"BEGIN LAYER: unstaged index-to-worktree"):
            output.index(b"END LAYER: unstaged index-to-worktree")]
        self.assertIn(b"diff --git a/0:payload b/0:payload", unstaged)
        self.assertIn(b"-zero-stage baseline\n", unstaged)
        self.assertIn(b"+zero-stage changed\n", unstaged)
        self.assertNotIn(b"payload baseline", unstaged)
        self.assertNotIn(b"/dev/null", unstaged)

    def test_partially_staged_file_uses_blob_size_not_cached_stat_size(self):
        lines = ["line-{}".format(index) for index in range(30)]
        tracked = self.repo / "tracked.txt"
        tracked.write_text("\n".join(lines) + "\n")
        self.git("add", "tracked.txt")
        self.git("commit", "-qm", "add many lines")
        self.base = self.git("rev-parse", "HEAD")

        lines[1] = "staged-line-1"
        lines[25] = "worktree-line-25"
        tracked.write_text("\n".join(lines) + "\n")
        patch = (
            b"diff --git a/tracked.txt b/tracked.txt\n"
            b"--- a/tracked.txt\n"
            b"+++ b/tracked.txt\n"
            b"@@ -2,3 +2,3 @@\n"
            b"-line-1\n"
            b"+staged-line-1\n"
            b" line-2\n"
            b" line-3\n"
        )
        result = subprocess.run(
            ["git", "-C", str(self.repo), "apply", "--cached", "-"],
            input=patch, env=self.env, stdout=subprocess.PIPE,
            stderr=subprocess.PIPE, check=False)
        self.assertEqual(result.returncode, 0, result.stderr)

        captured = self.capture("local changes only", include_base=False)
        self.assertEqual(captured.returncode, 0, captured.stderr)
        output = (self.artifact / "capture.diff").read_bytes()
        unstaged = output[
            output.index(b"BEGIN LAYER: unstaged index-to-worktree"):
            output.index(b"END LAYER: unstaged index-to-worktree")]
        self.assertIn(b"staged-line-1", output)
        self.assertIn(b"-line-25", unstaged)
        self.assertIn(b"+worktree-line-25", unstaged)

    def test_staged_only_uses_merge_base_and_excludes_worktree(self):
        (self.repo / "branch.txt").write_bytes(b"branch\n")
        self.git("add", "branch.txt")
        self.git("commit", "-qm", "branch change")
        staged = self.repo / "staged.txt"
        staged.write_bytes(b"staged\n")
        self.git("add", "staged.txt")
        (self.repo / "tracked.txt").write_bytes(b"unstaged\n")
        (self.repo / "untracked.txt").write_bytes(b"untracked\n")
        result = self.capture("staged only", merge=self.base)
        self.assertEqual(result.returncode, 0, result.stderr)
        output = (self.artifact / "capture.diff").read_bytes()
        self.assertIn(b"branch.txt", output)
        self.assertIn(b"staged.txt", output)
        self.assertNotIn(b"unstaged", output)
        self.assertNotIn(b"untracked.txt", output)

    def test_local_changes_only_captures_three_local_layers_without_base(self):
        (self.repo / "tracked.txt").write_bytes(b"committed\n")
        self.git("commit", "-qam", "committed change")
        staged = self.repo / "staged.txt"
        staged.write_bytes(b"staged content\n")
        self.git("add", "staged.txt")
        (self.repo / "tracked.txt").write_bytes(b"unstaged content\n")
        (self.repo / "untracked.txt").write_bytes(b"untracked content\n")

        result = self.capture("local changes only", include_base=False)
        self.assertEqual(result.returncode, 0, result.stderr)
        output = (self.artifact / "capture.diff").read_bytes()
        self.assertIn(b"BEGIN LAYER: staged HEAD-to-index", output)
        self.assertIn(b"BEGIN LAYER: unstaged index-to-worktree", output)
        self.assertIn(b"BEGIN LAYER: non-ignored untracked files", output)
        self.assertNotIn(b"committed merge-base-to-HEAD", output)
        self.assertNotIn(b"committed content", output)
        metadata = json.loads(result.stdout)
        self.assertEqual(metadata["layers"], [
            "staged HEAD-to-index", "unstaged index-to-worktree",
            "non-ignored untracked files"])
        self.assertIsNone(metadata["snapshot"]["base"])
        self.assertIsNone(metadata["snapshot"]["merge_base"])
        self.assertEqual(metadata["untracked"], ["untracked.txt"])
        self.assertEqual({item["path"] for item in metadata["captured_worktree"]},
                         {"tracked.txt", "untracked.txt"})

    def test_local_changes_only_rejects_partial_base_pair(self):
        for arguments in (
            ["--base", self.base],
            ["--merge-base", self.base],
        ):
            with self.subTest(arguments=arguments):
                result = run_python_script(
                    SCRIPT, "--repo", self.repo, "--expected-head",
                    self.git("rev-parse", "HEAD"), "--mode", "local changes only",
                    "--artifact-dir", self.artifact, "--output", "partial.diff",
                    *arguments, env=self.env)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("--base and --merge-base must be supplied together",
                              result.stderr)

    def test_commits_only_excludes_index_and_worktree_and_requires_base(self):
        (self.repo / "tracked.txt").write_bytes(b"committed content\n")
        self.git("commit", "-qam", "committed change")
        (self.repo / "tracked.txt").write_bytes(b"unstaged content\n")
        staged = self.repo / "staged.txt"
        staged.write_bytes(b"staged content\n")
        self.git("add", "staged.txt")
        (self.repo / "untracked.txt").write_bytes(b"untracked content\n")

        missing = self.capture("commits only", include_base=False,
                              output="missing-base.diff")
        self.assertNotEqual(missing.returncode, 0)
        self.assertIn("--base and --merge-base are required for commits only",
                      missing.stderr)

        result = self.capture("commits only", output="commits.diff")
        self.assertEqual(result.returncode, 0, result.stderr)
        output = (self.artifact / "commits.diff").read_bytes()
        self.assertIn(b"BEGIN LAYER: committed merge-base-to-HEAD", output)
        self.assertIn(b"committed content", output)
        self.assertNotIn(b"staged content", output)
        self.assertNotIn(b"unstaged content", output)
        self.assertNotIn(b"untracked content", output)
        metadata = json.loads(result.stdout)
        self.assertEqual(metadata["layers"], ["committed merge-base-to-HEAD"])
        self.assertEqual(metadata["captured_worktree"], [])
        self.assertEqual(metadata["untracked"], [])
        self.assertIsNone(metadata["pinned_index"])

    def test_trailing_space_repository_captures_local_and_committed_layers(self):
        repository = self.root / "repo trailing "
        repository.mkdir()

        def git(*args):
            return subprocess.run(
                ["git", "-c", "commit.gpgsign=false", "-C", str(repository), *args],
                env=self.env, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                check=True).stdout.decode().strip()

        git("init", "-q")
        git("config", "user.name", "Test User")
        git("config", "user.email", "test@example.com")
        tracked = repository / "tracked.txt"
        tracked.write_bytes(b"initial content\n")
        git("add", "tracked.txt")
        git("commit", "-qm", "base")
        base = git("rev-parse", "HEAD")
        tracked.write_bytes(b"committed content\n")
        git("commit", "-qam", "committed change")
        head = git("rev-parse", "HEAD")

        tracked.write_bytes(b"unstaged content\n")
        (repository / "staged.txt").write_bytes(b"staged content\n")
        git("add", "staged.txt")
        (repository / "visible.txt").write_bytes(b"untracked content\n")
        (repository / "ignored.txt").write_bytes(b"ignored content\n")
        (repository / ".git" / "info" / "exclude").write_text("ignored.txt\n")

        cases = (
            ("all local content", "all", [
                "committed merge-base-to-HEAD", "staged HEAD-to-index",
                "unstaged index-to-worktree", "non-ignored untracked files"]),
            ("commits only", "commits", ["committed merge-base-to-HEAD"]),
        )
        for mode, suffix, expected_layers in cases:
            with self.subTest(mode=mode):
                artifact = make_private_directory(
                    self.root / ("trailing-space-" + suffix))
                result = run_python_script(
                    SCRIPT, "--repo", repository, "--expected-head", head,
                    "--mode", mode, "--artifact-dir", artifact,
                    "--output", suffix + ".diff", "--base", base,
                    "--merge-base", base, env=self.env)
                self.assertEqual(result.returncode, 0, result.stderr)

                metadata = json.loads(result.stdout)
                self.assertEqual(
                    metadata["snapshot"]["repo_root"], str(repository.resolve()))
                self.assertEqual(metadata["layers"], expected_layers)
                output = (artifact / (suffix + ".diff")).read_bytes()
                for layer in expected_layers:
                    self.assertIn(
                        ("BEGIN LAYER: " + layer).encode("utf-8"), output)
                self.assertIn(b"committed content", output)
                self.assertNotIn(b"ignored.txt", output)

                if mode == "all local content":
                    self.assertIn(b"staged content", output)
                    self.assertIn(b"unstaged content", output)
                    self.assertIn(b"untracked content", output)
                    self.assertEqual(metadata["untracked"], ["visible.txt"])
                    self.assertEqual(
                        {item["path"] for item in metadata["captured_worktree"]},
                        {"tracked.txt", "visible.txt"})
                else:
                    self.assertNotIn(b"staged content", output)
                    self.assertNotIn(b"unstaged content", output)
                    self.assertNotIn(b"untracked content", output)
                    self.assertEqual(metadata["untracked"], [])
                    self.assertEqual(metadata["captured_worktree"], [])

    def test_committed_diff_uses_attributes_from_captured_head(self):
        if not capture_local_diff.git_supports_attr_source(self.repo):
            self.skipTest("Git does not support GIT_ATTR_SOURCE")
        (self.repo / ".gitattributes").write_text("*.txt text\n")
        (self.repo / "tracked.txt").write_bytes(b"committed content\n")
        self.git("add", ".gitattributes", "tracked.txt")
        self.git("commit", "-qm", "set text attributes")
        self.base = self.git("rev-parse", "HEAD")
        (self.repo / "tracked.txt").write_bytes(b"next committed content\n")
        self.git("commit", "-qam", "committed change")
        (self.repo / ".gitattributes").write_text("*.txt -diff\n")

        result = self.capture("commits only", output="commits-attributes.diff")
        self.assertEqual(result.returncode, 0, result.stderr)
        output = (self.artifact / "commits-attributes.diff").read_bytes()
        self.assertIn(b"+next committed content", output)
        self.assertNotIn(b"Binary files", output)

    def test_staged_diff_builds_attribute_tree_for_nested_gitattributes(self):
        if not capture_local_diff.git_supports_attr_source(self.repo):
            self.skipTest("Git does not support GIT_ATTR_SOURCE")
        nested_directory = self.repo / "docs"
        nested_directory.mkdir()
        (nested_directory / ".gitattributes").write_text("nested.txt text\n")
        (nested_directory / "nested.txt").write_text("nested staged content\n")
        self.git("add", "docs/.gitattributes", "docs/nested.txt")

        result = self.capture("local changes only", include_base=False)
        self.assertEqual(result.returncode, 0, result.stderr)
        output = (self.artifact / "capture.diff").read_bytes()
        self.assertIn(b"+nested staged content", output)
        self.assertNotIn(b"Binary files", output)

    def test_commits_only_preserves_repository_info_attributes(self):
        (self.repo / "private.txt").write_bytes(b"private-content\n")
        (self.repo / "large-info.txt").write_bytes(b"x" * (1024 * 1024 + 1))
        self.git("add", "private.txt", "large-info.txt")
        self.git("commit", "-qm", "add files covered by info attributes")
        attributes_path = Path(self.git("rev-parse", "--git-path", "info/attributes"))
        if not attributes_path.is_absolute():
            attributes_path = self.repo / attributes_path
        attributes_path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        attributes_path.write_text("private.txt -diff\nlarge-info.txt -diff\n")

        result = self.capture("commits only", output="info-attributes.diff")
        self.assertEqual(result.returncode, 0, result.stderr)
        output = (self.artifact / "info-attributes.diff").read_bytes()
        metadata = json.loads(result.stdout)
        self.assertNotIn(b"private-content", output)
        self.assertNotIn(b"x" * 100, output)
        self.assertTrue(any("large-info.txt" in gap and "large binary blob" in gap
                            for gap in metadata["coverage_gaps"]))

    def test_symlinked_info_exclude_preserves_untracked_exclusion(self):
        exclude_path = self.git_info_path("exclude")
        exclude_path.unlink(missing_ok=True)
        external_exclude = self.root / "external-exclude"
        external_exclude.write_text("secret-local.txt\n")
        exclude_path.symlink_to(external_exclude)
        (self.repo / "secret-local.txt").write_text("private local content\n")

        result = self.capture()

        self.assertEqual(result.returncode, 0, result.stderr)
        metadata = json.loads(result.stdout)
        output = (self.artifact / "capture.diff").read_bytes()
        self.assertNotIn("secret-local.txt", metadata["untracked"])
        self.assertNotIn(b"secret-local.txt", output)
        self.assertNotIn(b"private local content", output)

    def test_system_excludes_file_is_preserved_in_isolated_index(self):
        exclude_file = self.root / "system-excludes"
        exclude_file.write_text("system-ignored.txt\n")
        system_config = self.root / "system-gitconfig"
        system_config.write_text(
            "[core]\n\texcludesFile = {}\n".format(exclude_file))
        self.env.pop("GIT_CONFIG_NOSYSTEM")
        self.env["GIT_CONFIG_SYSTEM"] = str(system_config)
        (self.repo / "system-ignored.txt").write_text("private system content\n")
        (self.repo / "visible.txt").write_text("visible content\n")

        result = self.capture()

        self.assertEqual(result.returncode, 0, result.stderr)
        metadata = json.loads(result.stdout)
        output = (self.artifact / "capture.diff").read_bytes()
        self.assertEqual(metadata["untracked"], ["visible.txt"])
        self.assertIn(b"visible.txt", output)
        self.assertNotIn(b"system-ignored.txt", output)
        self.assertNotIn(b"private system content", output)

    def test_local_and_global_excludes_files_override_system_configuration(self):
        system_excludes = self.root / "system-excludes"
        system_excludes.write_text("system-ignored.txt\n")
        global_excludes = self.root / "global-excludes"
        global_excludes.write_text("global-ignored.txt\n")
        local_excludes = self.root / "local-excludes"
        local_excludes.write_text("local-ignored.txt\n")
        system_config = self.root / "system-gitconfig"
        system_config.write_text(
            "[core]\n\texcludesFile = {}\n".format(system_excludes))
        global_config = self.home / "gitconfig"
        global_config.write_text(
            "[core]\n\texcludesFile = {}\n".format(global_excludes))
        self.env.pop("GIT_CONFIG_NOSYSTEM")
        self.env["GIT_CONFIG_SYSTEM"] = str(system_config)
        self.env["GIT_CONFIG_GLOBAL"] = str(global_config)
        for name in (
                "system-ignored.txt", "global-ignored.txt", "local-ignored.txt",
                "visible.txt"):
            (self.repo / name).write_text(name + "\n")

        global_artifact = make_private_directory(
            self.root / "global-excludes-artifacts")
        global_result = self.capture(
            output="global-excludes.diff", artifact=global_artifact)

        self.assertEqual(global_result.returncode, 0, global_result.stderr)
        global_metadata = json.loads(global_result.stdout)
        self.assertEqual(
            set(global_metadata["untracked"]),
            {"system-ignored.txt", "local-ignored.txt", "visible.txt"})
        self.git("config", "--local", "core.excludesFile", str(local_excludes))
        local_artifact = make_private_directory(
            self.root / "local-excludes-artifacts")

        local_result = self.capture(
            output="local-excludes.diff", artifact=local_artifact)

        self.assertEqual(local_result.returncode, 0, local_result.stderr)
        local_metadata = json.loads(local_result.stdout)
        local_output = (local_artifact / "local-excludes.diff").read_bytes()
        self.assertEqual(
            set(local_metadata["untracked"]),
            {"system-ignored.txt", "global-ignored.txt", "visible.txt"})
        self.assertIn(b"global-ignored.txt", local_output)
        self.assertIn(b"system-ignored.txt", local_output)
        self.assertNotIn(b"local-ignored.txt", local_output)

    def test_malformed_system_config_fails_closed_for_exclude_lookup(self):
        system_config = self.root / "malformed-system-gitconfig"
        system_config.write_text("[core\n")
        self.env.pop("GIT_CONFIG_NOSYSTEM")
        self.env["GIT_CONFIG_SYSTEM"] = str(system_config)

        result = self.capture(
            expected_head=self.base, base=self.base, merge=self.base)

        self.assertNotEqual(result.returncode, 0)
        self.assertIn(
            "unable to read effective Git exclude configuration", result.stderr)

    def test_symlinked_info_attributes_skip_large_binary_in_local_modes(self):
        attributes_path = self.git_info_path("attributes")
        attributes_path.unlink(missing_ok=True)
        external_attributes = self.root / "external-attributes"
        external_attributes.write_text("*.binattr binary\n")
        attributes_path.symlink_to(external_attributes)
        large_file = self.repo / "large.binattr"
        large_file.write_bytes(b"x" * (1024 * 1024 + 1))
        self.git("add", "large.binattr")
        self.git("commit", "-qm", "add large attributed text")

        for mode, output_name, artifact_name in (
                ("commits only", "symlink-attributes-commits.diff",
                 "symlink-attributes-commits-artifacts"),
                ("all local content", "symlink-attributes-all.diff",
                 "symlink-attributes-all-artifacts")):
            with self.subTest(mode=mode):
                artifact = make_private_directory(self.root / artifact_name)
                result = self.capture(mode, output=output_name, artifact=artifact)
                self.assertEqual(result.returncode, 0, result.stderr)
                metadata = json.loads(result.stdout)
                self.assertTrue(any(
                    "large.binattr" in gap
                    and "large binary blob skipped (> 1 MiB)" in gap
                    for gap in metadata["coverage_gaps"]), metadata["coverage_gaps"])

    def test_broken_info_exclude_fails_closed_for_worktree_capture(self):
        exclude_path = self.git_info_path("exclude")
        exclude_path.unlink(missing_ok=True)
        exclude_path.symlink_to(self.root / "missing-exclude")

        result = self.capture("all local content", output="broken-exclude.diff")

        self.assertNotEqual(result.returncode, 0)
        self.assertIn("unable to isolate Git exclude rules", result.stderr)

    def test_broken_info_attributes_fails_closed_for_commits_only(self):
        attributes_path = self.git_info_path("attributes")
        attributes_path.unlink(missing_ok=True)
        attributes_path.symlink_to(self.root / "missing-attributes")

        result = self.capture("commits only", output="broken-attributes.diff")

        self.assertNotEqual(result.returncode, 0)
        self.assertIn("unable to isolate Git attribute rules", result.stderr)

    def test_large_text_worktree_files_with_binary_attributes_are_skipped(self):
        tracked = self.repo / "large-tracked.txt"
        tracked.write_bytes(b"base\n")
        (self.repo / ".gitattributes").write_text(
            "large-tracked.txt -diff\nlarge-untracked.txt -diff\n")
        self.git("add", ".gitattributes", "large-tracked.txt")
        self.git("commit", "-qm", "add tracked text")
        self.base = self.git("rev-parse", "HEAD")
        tracked.write_bytes(b"x" * (1024 * 1024 + 1))
        (self.repo / "large-untracked.txt").write_bytes(b"y" * (1024 * 1024 + 1))

        result = self.capture("local changes only", include_base=False)
        self.assertEqual(result.returncode, 0, result.stderr)
        output = (self.artifact / "capture.diff").read_bytes()
        metadata = json.loads(result.stdout)
        self.assertNotIn(b"x" * 100, output)
        self.assertNotIn(b"y" * 100, output)
        self.assertEqual(metadata["captured_worktree"], [])
        for path in ("large-tracked.txt", "large-untracked.txt"):
            self.assertTrue(any(path in gap and "large binary blob" in gap
                                for gap in metadata["coverage_gaps"]), path)

    def test_large_worktree_file_uses_pinned_attributes_when_gitattributes_deleted(self):
        tracked = self.repo / "large-tracked.txt"
        tracked.write_bytes(b"base\n")
        attributes = self.repo / ".gitattributes"
        attributes.write_text("large-tracked.txt -diff\n")
        self.git("add", ".gitattributes", "large-tracked.txt")
        self.git("commit", "-qm", "add binary attribute")
        attributes.unlink()
        tracked.write_bytes(b"x" * (1024 * 1024 + 1))

        result = self.capture("local changes only", include_base=False)
        self.assertEqual(result.returncode, 0, result.stderr)
        metadata = json.loads(result.stdout)
        self.assertNotIn(
            "large-tracked.txt",
            {item["path"] for item in metadata["captured_worktree"]})
        self.assertTrue(any(
            "large-tracked.txt" in gap and "large binary blob" in gap
            for gap in metadata["coverage_gaps"]))

    def test_normalization_gap_uses_pinned_attributes_when_gitattributes_deleted(self):
        tracked = self.repo / "tracked.txt"
        tracked.write_bytes(b"base\n")
        attributes = self.repo / ".gitattributes"
        attributes.write_text("tracked.txt text eol=lf\n")
        self.git("add", ".gitattributes", "tracked.txt")
        self.git("commit", "-qm", "add normalization attributes")
        attributes.unlink()
        tracked.write_bytes(b"changed\r\n")

        result = self.capture("local changes only", include_base=False)
        self.assertEqual(result.returncode, 0, result.stderr)
        metadata = json.loads(result.stdout)
        self.assertTrue(any(
            "tracked.txt: non-default text/eol normalization is unassessed" in gap
            for gap in metadata["coverage_gaps"]), metadata["coverage_gaps"])

    def test_large_text_worktree_file_uses_local_binary_driver_flag(self):
        tracked = self.repo / "large-tracked.txt"
        tracked.write_bytes(b"base\n")
        (self.repo / ".gitattributes").write_text(
            "large-tracked.txt diff=local-binary\n")
        self.git("config", "diff.local-binary.binary", "true")
        self.git("config", "diff.local-binary.command", "printf unsafe")
        self.git("config", "diff.local-binary.textconv", "printf unsafe")
        self.git("add", ".gitattributes", "large-tracked.txt")
        self.git("commit", "-qm", "add binary driver")
        tracked.write_bytes(b"x" * (1024 * 1024 + 1))

        result = self.capture("local changes only", include_base=False)
        self.assertEqual(result.returncode, 0, result.stderr)
        metadata = json.loads(result.stdout)
        self.assertEqual(metadata["captured_worktree"], [])
        self.assertTrue(any(
            "large-tracked.txt" in gap and "large binary blob" in gap
            for gap in metadata["coverage_gaps"]))
        self.assertNotIn(b"unsafe", (self.artifact / "capture.diff").read_bytes())

    def test_binary_driver_flags_from_repository_config_include_are_copied(self):
        tracked = self.repo / "large-tracked.txt"
        tracked.write_bytes(b"base\n")
        (self.repo / ".gitattributes").write_text(
            "large-tracked.txt diff=local-binary\n")
        included_config = self.root / "included-git-config"
        included_config.write_text('[diff "local-binary"]\n\tbinary = true\n')
        self.git("config", "--local", "include.path", included_config)
        self.git("add", ".gitattributes", "large-tracked.txt")
        self.git("commit", "-qm", "add binary driver")
        tracked.write_bytes(b"x" * (1024 * 1024 + 1))

        result = self.capture("local changes only", include_base=False)
        self.assertEqual(result.returncode, 0, result.stderr)
        metadata = json.loads(result.stdout)
        self.assertEqual(metadata["captured_worktree"], [])
        self.assertTrue(any(
            "large-tracked.txt" in gap and "large binary blob" in gap
            for gap in metadata["coverage_gaps"]))

    def test_global_binary_driver_flags_skip_large_files(self):
        tracked = self.repo / "large-tracked.txt"
        tracked.write_bytes(b"base\n")
        (self.repo / ".gitattributes").write_text(
            "large-tracked.txt diff=global-binary\n")
        global_config = self.home / "gitconfig"
        global_config.write_text(
            '[diff "global-binary"]\n'
            '\tbinary = true\n'
            '\tcommand = printf unsafe\n'
            '\ttextconv = printf unsafe\n')
        self.env["GIT_CONFIG_GLOBAL"] = str(global_config)
        self.git("add", ".gitattributes", "large-tracked.txt")
        self.git("commit", "-qm", "add global binary driver")
        tracked.write_bytes(b"x" * (1024 * 1024 + 1))

        result = self.capture("local changes only", include_base=False)
        self.assertEqual(result.returncode, 0, result.stderr)
        metadata = json.loads(result.stdout)
        self.assertEqual(metadata["captured_worktree"], [])
        self.assertTrue(any(
            "large-tracked.txt" in gap and "large binary blob" in gap
            for gap in metadata["coverage_gaps"]))
        self.assertNotIn(b"unsafe", (self.artifact / "capture.diff").read_bytes())

        self.git("add", "large-tracked.txt")
        staged_artifact = make_private_directory(
            self.root / "staged-binary-artifacts")
        staged_result = self.capture(
            "local changes only", include_base=False, output="staged-binary.diff",
            artifact=staged_artifact)
        self.assertEqual(staged_result.returncode, 0, staged_result.stderr)
        staged_metadata = json.loads(staged_result.stdout)
        self.assertTrue(any(
            "large-tracked.txt" in gap and "large binary blob" in gap
            for gap in staged_metadata["coverage_gaps"]))
        self.assertNotIn(
            b"unsafe", (staged_artifact / "staged-binary.diff").read_bytes())

        self.git("commit", "-qm", "commit large global binary driver change")
        committed_artifact = make_private_directory(
            self.root / "committed-binary-artifacts")
        committed_result = self.capture(
            "commits only", output="committed-binary.diff",
            artifact=committed_artifact)
        self.assertEqual(committed_result.returncode, 0, committed_result.stderr)
        committed_metadata = json.loads(committed_result.stdout)
        self.assertTrue(any(
            "large-tracked.txt" in gap and "large binary blob" in gap
            for gap in committed_metadata["coverage_gaps"]))
        self.assertNotIn(
            b"unsafe", (committed_artifact / "committed-binary.diff").read_bytes())

    def test_system_binary_driver_is_preserved_without_copying_commands(self):
        system_config = self.root / "system-gitconfig"
        system_config.write_text(
            '[diff "system-binary"]\n'
            '\tbinary = true\n'
            '\tcommand = printf unsafe\n'
            '\ttextconv = printf unsafe\n')
        self.env.pop("GIT_CONFIG_NOSYSTEM", None)
        self.env["GIT_CONFIG_SYSTEM"] = str(system_config)
        (self.repo / ".gitattributes").write_text(
            "*.sysbin diff=system-binary\n")
        tracked = self.repo / "large.sysbin"
        tracked.write_bytes(b"base\n")
        override = self.repo / "override.sysbin"
        override.write_bytes(b"base\n")
        self.git("add", ".gitattributes", "large.sysbin", "override.sysbin")
        self.git("commit", "-qm", "add system binary driver files")
        tracked.write_bytes(b"x" * (1024 * 1024 + 1))

        worktree_artifact = make_private_directory(
            self.root / "system-binary-worktree-artifacts")
        worktree_result = self.capture(
            "local changes only", include_base=False,
            output="system-binary-worktree.diff", artifact=worktree_artifact)
        self.assertEqual(worktree_result.returncode, 0, worktree_result.stderr)
        worktree_metadata = json.loads(worktree_result.stdout)
        self.assertEqual(worktree_metadata["captured_worktree"], [])
        self.assertIn(
            "large.sysbin: large binary blob skipped (> 1 MiB)",
            worktree_metadata["coverage_gaps"])
        self.assertNotIn(
            b"unsafe", (worktree_artifact / "system-binary-worktree.diff").read_bytes())

        self.git("add", "large.sysbin")
        staged_artifact = make_private_directory(
            self.root / "system-binary-staged-artifacts")
        staged_result = self.capture(
            "local changes only", include_base=False,
            output="system-binary-staged.diff", artifact=staged_artifact)
        self.assertEqual(staged_result.returncode, 0, staged_result.stderr)
        staged_metadata = json.loads(staged_result.stdout)
        self.assertEqual(staged_metadata["captured_worktree"], [])
        self.assertIn(
            "large.sysbin: large binary blob skipped (> 1 MiB)",
            staged_metadata["coverage_gaps"])
        self.assertNotIn(
            b"unsafe", (staged_artifact / "system-binary-staged.diff").read_bytes())

        self.git("commit", "-qm", "stage system binary file")
        committed_artifact = make_private_directory(
            self.root / "system-binary-committed-artifacts")
        committed_result = self.capture(
            "commits only", output="system-binary-committed.diff",
            artifact=committed_artifact)
        self.assertEqual(committed_result.returncode, 0, committed_result.stderr)
        committed_metadata = json.loads(committed_result.stdout)
        self.assertEqual(committed_metadata["captured_worktree"], [])
        self.assertIn(
            "large.sysbin: large binary blob skipped (> 1 MiB)",
            committed_metadata["coverage_gaps"])
        self.assertNotIn(
            b"unsafe", (committed_artifact / "system-binary-committed.diff").read_bytes())

        global_config = self.home / "gitconfig"
        global_config.write_text(
            '[diff "system-binary"]\n\tbinary = false\n')
        self.env["GIT_CONFIG_GLOBAL"] = str(global_config)
        override.write_text("global override\n")
        global_artifact = make_private_directory(
            self.root / "system-binary-global-override-artifacts")
        global_result = self.capture(
            "local changes only", include_base=False,
            output="system-binary-global-override.diff", artifact=global_artifact)
        self.assertEqual(global_result.returncode, 0, global_result.stderr)
        global_output = (global_artifact / "system-binary-global-override.diff").read_bytes()
        self.assertIn(b"+global override", global_output)
        self.assertNotIn(b"Binary files", global_output)

        global_config.write_text(
            '[diff "system-binary"]\n\tbinary = true\n')
        self.git("config", "--local", "diff.system-binary.binary", "false")
        override.write_text("local override\n")
        local_artifact = make_private_directory(
            self.root / "system-binary-local-override-artifacts")
        local_result = self.capture(
            "local changes only", include_base=False,
            output="system-binary-local-override.diff", artifact=local_artifact)
        self.assertEqual(local_result.returncode, 0, local_result.stderr)
        local_output = (local_artifact / "system-binary-local-override.diff").read_bytes()
        self.assertIn(b"+local override", local_output)
        self.assertNotIn(b"Binary files", local_output)

    def test_system_attributes_file_classifies_large_files(self):
        external_attributes = self.root / "external-attributes"
        external_attributes.write_text("*.sysbin binary\n")
        system_config = self.root / "system-gitconfig"
        system_config.write_text(
            "[core]\n\tattributesFile = {}\n".format(external_attributes))
        self.env.pop("GIT_CONFIG_NOSYSTEM", None)
        self.env.pop("GIT_ATTR_NOSYSTEM", None)
        self.env["GIT_CONFIG_SYSTEM"] = str(system_config)
        tracked = self.repo / "large.sysbin"
        tracked.write_bytes(b"base\n")
        self.git("add", "large.sysbin")
        self.git("commit", "-qm", "add system-attributed file")
        tracked.write_bytes(b"x" * (1024 * 1024 + 1))

        worktree_artifact = make_private_directory(
            self.root / "system-attributes-worktree-artifacts")
        worktree_result = self.capture(
            "local changes only", include_base=False,
            output="system-attributes-worktree.diff", artifact=worktree_artifact)
        self.assertEqual(worktree_result.returncode, 0, worktree_result.stderr)
        worktree_metadata = json.loads(worktree_result.stdout)
        self.assertEqual(worktree_metadata["captured_worktree"], [])
        self.assertIn(
            "large.sysbin: large binary blob skipped (> 1 MiB)",
            worktree_metadata["coverage_gaps"])

        self.git("add", "large.sysbin")
        self.git("commit", "-qm", "commit system-attributed file")
        committed_artifact = make_private_directory(
            self.root / "system-attributes-committed-artifacts")
        committed_result = self.capture(
            "commits only", output="system-attributes-committed.diff",
            artifact=committed_artifact)
        self.assertEqual(committed_result.returncode, 0, committed_result.stderr)
        committed_metadata = json.loads(committed_result.stdout)
        self.assertEqual(committed_metadata["captured_worktree"], [])
        self.assertIn(
            "large.sysbin: large binary blob skipped (> 1 MiB)",
            committed_metadata["coverage_gaps"])

    def test_binary_only_coverage_gaps_cover_each_capture_layer(self):
        layered = self.repo / "layered.bin"
        layered.write_bytes(b"\0committed")
        self.git("add", "layered.bin")
        self.git("commit", "-qm", "commit small binary file")

        deleted = self.repo / "deleted.bin"
        deleted.write_bytes(b"\0deleted")
        modified = self.repo / "modified.bin"
        modified.write_bytes(b"base text\n")
        (self.repo / ".gitattributes").write_text("*.marked binary\n")
        marked_modified = self.repo / "modified.marked"
        marked_modified.write_text("marked base\n")
        self.git("add", ".gitattributes", "deleted.bin", "modified.bin",
                 "modified.marked")
        self.git("commit", "-qm", "add binary and text fixtures")

        layered.write_bytes(b"\0staged")
        self.git("add", "layered.bin")
        layered.write_bytes(b"\0unstaged")
        modified.write_bytes(b"\0modified")
        marked_modified.write_text("marked modified\n")
        deleted.unlink()
        untracked = self.repo / "untracked.bin"
        untracked.write_bytes(b"\0untracked")
        marked_untracked = self.repo / "untracked.marked"
        marked_untracked.write_text("marked untracked\n")

        result = self.capture()
        self.assertEqual(result.returncode, 0, result.stderr)
        output = (self.artifact / "capture.diff").read_bytes()
        metadata = json.loads(result.stdout)
        committed = output[output.index(b"BEGIN LAYER: committed"):
                           output.index(b"END LAYER: committed")]
        staged = output[output.index(b"BEGIN LAYER: staged"):
                        output.index(b"END LAYER: staged")]
        unstaged = output[output.index(b"BEGIN LAYER: unstaged"):
                          output.index(b"END LAYER: unstaged")]
        untracked_layer = output[output.index(b"BEGIN LAYER: non-ignored untracked"):
                                 output.index(b"END LAYER: non-ignored untracked")]
        self.assertIn(
            b"Binary files /dev/null and b/layered.bin differ", committed)
        self.assertIn(b"Binary files a/layered.bin and b/layered.bin differ", staged)
        self.assertIn(b"Binary files a/layered.bin and b/layered.bin differ", unstaged)
        self.assertIn(b"Binary files a/modified.bin and b/modified.bin differ", unstaged)
        self.assertIn(b"Binary files a/deleted.bin and /dev/null differ", unstaged)
        self.assertIn(b"+marked modified", unstaged)
        self.assertIn(b"Binary files /dev/null and b/untracked.bin differ", untracked_layer)
        self.assertIn(b"+marked untracked", untracked_layer)
        for path in ("layered.bin", "modified.bin", "deleted.bin", "untracked.bin"):
            self.assertIn(
                "{}: binary-only content is unassessed".format(path),
                metadata["coverage_gaps"])
        for path in ("modified.marked", "untracked.marked"):
            self.assertIn(
                "{}: binary-only content is unassessed".format(path),
                metadata["coverage_gaps"])
        self.assertEqual(
            metadata["coverage_gaps"].count(
                "layered.bin: binary-only content is unassessed"), 1)

    def test_large_binary_gitlink_transitions_classify_regular_blob_sides(self):
        gitlink_to_file_oid = "a" * 40
        file_to_gitlink_oid = "b" * 40
        gitlink_to_file = "gitlink-to-file.bin"
        file_to_gitlink = "file-to-gitlink.bin"
        large_binary = b"\x00" + b"x" * (1024 * 1024)
        self.git("update-index", "--add", "--cacheinfo",
                 "160000,{},{}".format(gitlink_to_file_oid, gitlink_to_file))
        (self.repo / file_to_gitlink).write_bytes(large_binary)
        self.git("add", file_to_gitlink)
        self.git("commit", "-qm", "add gitlink and binary file")

        (self.repo / gitlink_to_file).write_bytes(large_binary)
        self.git("add", gitlink_to_file)
        self.git("update-index", "--add", "--cacheinfo",
                 "160000,{},{}".format(file_to_gitlink_oid, file_to_gitlink))

        result = self.capture("local changes only", include_base=False)
        self.assertEqual(result.returncode, 0, result.stderr)
        output = (self.artifact / "capture.diff").read_bytes()
        metadata = json.loads(result.stdout)
        self.assertNotIn(b"Binary files", output)
        for path, object_id in (
                (gitlink_to_file, gitlink_to_file_oid),
                (file_to_gitlink, file_to_gitlink_oid)):
            with self.subTest(path=path):
                self.assertTrue(any(
                    path in gap and object_id in gap and "gitlink" in gap
                    for gap in metadata["coverage_gaps"]), metadata["coverage_gaps"])
                self.assertTrue(any(
                    path in gap and "large binary blob" in gap
                    for gap in metadata["coverage_gaps"]), metadata["coverage_gaps"])

    def test_unstaged_gitlink_to_large_file_reports_oid_and_classifies_blob(self):
        gitlink_oid = "c" * 40
        path = "module.bin"
        self.git("update-index", "--add", "--cacheinfo",
                 "160000,{},{}".format(gitlink_oid, path))
        self.git("commit", "-qm", "add gitlink")
        (self.repo / path).write_bytes(b"\x00" + b"x" * (1024 * 1024))

        result = self.capture("local changes only", include_base=False)
        self.assertEqual(result.returncode, 0, result.stderr)
        metadata = json.loads(result.stdout)
        self.assertTrue(any(
            path in gap and gitlink_oid in gap and "gitlink" in gap
            for gap in metadata["coverage_gaps"]), metadata["coverage_gaps"])
        self.assertTrue(any(
            path in gap and "large binary blob" in gap
            for gap in metadata["coverage_gaps"]), metadata["coverage_gaps"])
        self.assertNotIn(path, {item["path"] for item in metadata["captured_worktree"]})

    def test_worktree_submodule_directory_reports_head_and_deletes_indexed_file(self):
        path = "module"
        (self.repo / path).write_text("tracked file\n")
        self.git("add", path)
        self.git("commit", "-qm", "add regular file")
        (self.repo / path).unlink()
        module = self.repo / path
        module.mkdir()
        child_env = dict(self.env)
        subprocess.run(["git", "-C", str(module), "init", "-q"],
                       env=child_env, check=True)
        subprocess.run(["git", "-C", str(module), "config", "user.name", "Test User"],
                       env=child_env, check=True)
        subprocess.run(["git", "-C", str(module), "config", "user.email",
                        "test@example.com"], env=child_env, check=True)
        (module / "module.txt").write_text("submodule content\n")
        subprocess.run(["git", "-C", str(module), "add", "module.txt"],
                       env=child_env, check=True)
        subprocess.run(["git", "-C", str(module), "commit", "-qm", "module"],
                       env=child_env, check=True)
        module_head = subprocess.run(
            ["git", "-C", str(module), "rev-parse", "HEAD"], env=child_env,
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=True,
        ).stdout.decode().strip()

        result = self.capture("local changes only", include_base=False)
        self.assertEqual(result.returncode, 0, result.stderr)
        output = (self.artifact / "capture.diff").read_bytes()
        metadata = json.loads(result.stdout)
        self.assertIn(b"--- a/module", output)
        self.assertIn(b"/dev/null", output)
        self.assertTrue(any(
            path in gap and module_head in gap and "HEAD OID" in gap
            for gap in metadata["coverage_gaps"]), metadata["coverage_gaps"])

    def test_plain_worktree_directory_does_not_report_superproject_head(self):
        path = "module"
        (self.repo / path).write_text("tracked file\n")
        self.git("add", path)
        self.git("commit", "-qm", "add regular file")
        superproject_head = self.git("rev-parse", "HEAD")
        (self.repo / path).unlink()
        module = self.repo / path
        module.mkdir()
        (module / "module.txt").write_text("directory content\n")

        result = self.capture("local changes only", include_base=False)
        self.assertEqual(result.returncode, 0, result.stderr)
        output = (self.artifact / "capture.diff").read_bytes()
        metadata = json.loads(result.stdout)
        self.assertIn(b"--- a/module", output)
        self.assertTrue(any(
            "module: worktree directory content is unassessed" in gap
            for gap in metadata["coverage_gaps"]), metadata["coverage_gaps"])
        self.assertFalse(any(
            superproject_head in gap and "HEAD OID" in gap
            for gap in metadata["coverage_gaps"]), metadata["coverage_gaps"])

    def test_gitlink_pathspec_does_not_reinclude_skipped_binary_descendant(self):
        gitlink_oid = "d" * 40
        path = "module"
        self.git("update-index", "--add", "--cacheinfo",
                 "160000,{},{}".format(gitlink_oid, path))
        self.git("commit", "-qm", "add gitlink")
        module = self.repo / path
        module.mkdir()
        binary = module / "large.bin"
        binary.write_bytes(b"\x00" + b"x" * (1024 * 1024))
        self.git("update-index", "--force-remove", "--", path)
        self.git("add", path + "/large.bin")

        result = self.capture("local changes only", include_base=False)
        self.assertEqual(result.returncode, 0, result.stderr)
        output = (self.artifact / "capture.diff").read_bytes()
        metadata = json.loads(result.stdout)
        self.assertNotIn(b"Binary files", output)
        self.assertNotIn(b"large.bin", output)
        self.assertTrue(any(
            path in gap and gitlink_oid in gap and "gitlink" in gap
            for gap in metadata["coverage_gaps"]), metadata["coverage_gaps"])
        self.assertTrue(any(
            "module/large.bin" in gap and "large binary blob" in gap
            for gap in metadata["coverage_gaps"]), metadata["coverage_gaps"])

    def test_pathspec_excludes_skipped_binary_without_dropping_file_to_directory_change(self):
        parent = self.repo / "foo"
        parent.write_text("important line\n")
        self.git("add", "foo")
        self.git("commit", "-qm", "add parent file")
        parent.unlink()
        parent.mkdir()
        (parent / "large.bin").write_bytes(b"\x00" + b"x" * (1024 * 1024))
        (parent / "small.txt").write_text("visible child\n")
        self.git("add", "-A")

        result = self.capture("local changes only", include_base=False)
        self.assertEqual(result.returncode, 0, result.stderr)
        output = (self.artifact / "capture.diff").read_bytes()
        metadata = json.loads(result.stdout)
        self.assertIn(b"-important line", output)
        self.assertIn(b"+visible child", output)
        self.assertNotIn(b"large.bin", output)
        self.assertTrue(any(
            "foo/large.bin" in gap and "large binary blob" in gap
            for gap in metadata["coverage_gaps"]), metadata["coverage_gaps"])

    def test_pathspec_excludes_skipped_binary_without_dropping_directory_to_file_change(self):
        parent = self.repo / "foo"
        parent.mkdir()
        (parent / "large.bin").write_bytes(b"\x00" + b"x" * (1024 * 1024))
        (parent / "small.txt").write_text("old child\n")
        self.git("add", "foo")
        self.git("commit", "-qm", "add directory tree")
        (parent / "large.bin").unlink()
        (parent / "small.txt").unlink()
        parent.rmdir()
        parent.write_text("new parent file\n")
        self.git("add", "-A")

        result = self.capture("local changes only", include_base=False)
        self.assertEqual(result.returncode, 0, result.stderr)
        output = (self.artifact / "capture.diff").read_bytes()
        metadata = json.loads(result.stdout)
        self.assertIn(b"+new parent file", output)
        self.assertIn(b"-old child", output)
        self.assertNotIn(b"Binary files", output)
        self.assertTrue(any(
            "foo/large.bin" in gap and "large binary blob" in gap
            for gap in metadata["coverage_gaps"]), metadata["coverage_gaps"])

    def test_commits_only_large_binary_does_not_read_live_split_index(self):
        (self.repo / "committed.bin").write_bytes(b"\0" + b"x" * (1024 * 1024))
        self.git("add", "committed.bin")
        self.git("commit", "-qm", "add committed binary")
        self.git("config", "core.splitIndex", "true")
        self.git("update-index", "--split-index")
        confirmed_head = self.git("rev-parse", "HEAD")
        git_directory = Path(self.git("rev-parse", "--git-dir"))
        if not git_directory.is_absolute():
            git_directory = self.repo / git_directory
        shared_indexes = {
            path.name: (path.stat().st_size, path.stat().st_mtime_ns,
                        hashlib.sha256(path.read_bytes()).hexdigest())
            for path in git_directory.glob("sharedindex.*")
        }

        result = self.capture(
            "commits only", merge=self.base, expected_head=confirmed_head)
        self.assertEqual(result.returncode, 0, result.stderr)
        metadata = json.loads(result.stdout)
        self.assertIsNone(metadata["pinned_index"])
        self.assertTrue(any("committed.bin" in gap and "large binary blob" in gap
                            for gap in metadata["coverage_gaps"]))
        self.assertEqual(
            {
                path.name: (path.stat().st_size, path.stat().st_mtime_ns,
                            hashlib.sha256(path.read_bytes()).hexdigest())
                for path in git_directory.glob("sharedindex.*")
            },
            shared_indexes)

    def test_large_binaries_in_committed_and_staged_layers_are_skipped(self):
        large_binary = b"\0" + b"x" * (1024 * 1024)
        (self.repo / "committed.bin").write_bytes(large_binary)
        self.git("add", "committed.bin")
        self.git("commit", "-qm", "add committed binary")

        committed = self.capture("commits only", output="committed-binary.diff")
        self.assertEqual(committed.returncode, 0, committed.stderr)
        committed_output = (self.artifact / "committed-binary.diff").read_bytes()
        committed_metadata = json.loads(committed.stdout)
        self.assertTrue(any("committed.bin" in gap and "large binary blob" in gap
                            for gap in committed_metadata["coverage_gaps"]),
                        committed_metadata["coverage_gaps"])
        self.assertNotIn(b"Binary files", committed_output)

        (self.repo / "staged.bin").write_bytes(large_binary)
        (self.repo / "attribute-only.bin").write_bytes(b"x" * (1024 * 1024 + 1))
        (self.repo / ".gitattributes").write_text("attribute-only.bin -diff\n")
        self.git("add", ".gitattributes", "staged.bin", "attribute-only.bin")
        artifact = make_private_directory(self.root / "staged-binary-artifacts")
        staged = self.capture(
            "staged only", output="staged-binary.diff", artifact=artifact,
            merge=self.base)
        self.assertEqual(staged.returncode, 0, staged.stderr)
        staged_output = (artifact / "staged-binary.diff").read_bytes()
        staged_metadata = json.loads(staged.stdout)
        self.assertNotIn(b"Binary files", staged_output)
        for path in ("committed.bin", "staged.bin", "attribute-only.bin"):
            self.assertTrue(any(path in gap and "large binary blob" in gap
                                for gap in staged_metadata["coverage_gaps"]), path)

    def test_reviewed_diff_does_not_pass_all_changed_paths_to_git(self):
        changed_paths = ["file-{}".format(index) for index in range(20000)]
        completed = subprocess.CompletedProcess([], 0, b"diff", b"")
        with mock.patch.object(
                capture_local_diff, "large_binary_paths",
                return_value=([], [], changed_paths)):
            with mock.patch.object(capture_local_diff, "run_git",
                                   return_value=completed) as run_git:
                diff, gaps = capture_local_diff.reviewed_diff(
                    self.repo, ["--no-color"], None, None, None, None, None)

        self.assertEqual(diff, b"diff")
        self.assertEqual(gaps, [])
        self.assertEqual(
            run_git.call_args[0][1],
            ["diff", "--submodule=short", "--no-color"])

    def test_reviewed_diff_scopes_numstat_to_visible_batches(self):
        skipped_path = "foo/large.bin"
        skipped_gap = "{}: large binary blob skipped (> 1 MiB)".format(skipped_path)
        numstat_result = subprocess.CompletedProcess([], 0, b"", b"")
        diff_result = subprocess.CompletedProcess([], 0, b"diff", b"")
        arguments = ["--cached", self.base]
        pathspecs = capture_local_diff.diff_pathspecs(
            ["foo"], [skipped_path])
        with mock.patch.object(
                capture_local_diff, "large_binary_paths",
                return_value=(
                    [skipped_path], [skipped_gap], ["foo", skipped_path])):
            with mock.patch.object(
                    capture_local_diff, "run_git",
                    side_effect=[numstat_result, diff_result]) as run_git:
                diff, gaps = capture_local_diff.reviewed_diff(
                    self.repo, arguments, None, None, None, None, None)

        self.assertEqual(diff, b"diff")
        self.assertEqual(gaps, [skipped_gap])
        self.assertEqual(
            run_git.call_args_list[0][0][1],
            ["diff", "--numstat", "--no-renames", "-z",
             "--submodule=short", *arguments, *pathspecs])
        self.assertEqual(
            run_git.call_args_list[1][0][1],
            ["diff", "--submodule=short", *arguments, *pathspecs])

    def test_reviewed_diff_bounds_pathspec_argument_batches(self):
        changed_paths = ["path-{}-{}".format(index, "x" * 240)
                         for index in range(1000)]
        batches = capture_local_diff.diff_pathspec_batches(
            self.repo, changed_paths, ["--cached", self.base], None, None,
            None, None, None)

        self.assertGreater(len(batches), 1)
        for batch in batches:
            batch_size = sum(
                len(os.fsencode(":(top,literal)" + path)) + 1
                + struct.calcsize("P")
                for path in batch)
            self.assertLessEqual(batch_size, capture_local_diff.MAX_DIFF_PATHSPEC_BYTES)

    def test_reviewed_diff_batches_file_to_directory_transition_once(self):
        parent = self.repo / "foo"
        parent.write_text("before\n")
        self.git("add", "foo")
        self.git("commit", "-qm", "add foo")
        self.base = self.git("rev-parse", "HEAD")

        parent.unlink()
        parent.mkdir()
        (parent / "child").write_text("after\n")
        (self.repo / "skip.bin").write_bytes(
            b"\x00" + b"x" * capture_local_diff.MAX_BINARY_CAPTURE_BYTES)
        self.git("add", "-A")

        with mock.patch.object(capture_local_diff, "MAX_DIFF_PATHSPEC_BYTES", 40):
            diff, gaps = capture_local_diff.reviewed_diff(
                self.repo, ["--cached", self.base], None, None, None, None, None)

        patch_headers = [
            line for line in diff.splitlines()
            if line.startswith(b"diff --git ")
        ]
        self.assertEqual(sum(
            b"foo" in line and b"foo/child" not in line
            for line in patch_headers), 1)
        self.assertEqual(sum(b"foo/child" in line for line in patch_headers), 1)
        self.assertNotIn(b"skip.bin", diff)
        self.assertTrue(any("skip.bin" in gap for gap in gaps), gaps)

    def test_run_git_converts_subprocess_errors_to_capture_errors(self):
        with mock.patch.object(
                capture_local_diff.subprocess, "run",
                side_effect=OSError(7, "Argument list too long")):
            with self.assertRaisesRegex(
                    capture_local_diff.CaptureError, "unable to run git command"):
                capture_local_diff.run_git(self.repo, ["status"])

    def test_staged_diffs_use_attributes_from_pinned_index(self):
        if not capture_local_diff.git_supports_attr_source(self.repo):
            self.skipTest("Git does not support GIT_ATTR_SOURCE")
        attributes = self.repo / ".gitattributes"
        attributes.write_text("*.txt text\n")
        (self.repo / "tracked.txt").write_bytes(b"staged content\n")
        self.git("add", ".gitattributes", "tracked.txt")
        attributes.write_text("*.txt -diff\n")
        self.git("config", "core.splitIndex", "true")
        self.git("update-index", "--split-index")
        confirmed_head = self.git("rev-parse", "HEAD")
        source_index = Path(self.git("rev-parse", "--git-path", "index"))
        if not source_index.is_absolute():
            source_index = self.repo / source_index
        source_index_digest = hashlib.sha256(source_index.read_bytes()).hexdigest()
        object_directory = Path(self.git("rev-parse", "--git-path", "objects"))
        if not object_directory.is_absolute():
            object_directory = self.repo / object_directory
        object_metadata = {
            path.relative_to(object_directory): (
                path.stat().st_size, path.stat().st_mtime_ns,
                hashlib.sha256(path.read_bytes()).hexdigest())
            for path in object_directory.rglob("*") if path.is_file()
        }
        git_directory = Path(self.git("rev-parse", "--git-dir"))
        if not git_directory.is_absolute():
            git_directory = self.repo / git_directory
        shared_index_metadata = {
            path.name: (path.stat().st_size, path.stat().st_mtime_ns,
                        hashlib.sha256(path.read_bytes()).hexdigest())
            for path in git_directory.glob("sharedindex.*")
        }
        source_index_metadata = (
            source_index.stat().st_size, source_index.stat().st_mtime_ns,
            hashlib.sha256(source_index.read_bytes()).hexdigest())

        for index, mode in enumerate(
                ("all local content", "local changes only", "staged only")):
            with self.subTest(mode=mode):
                artifact = make_private_directory(self.root / "artifacts-{}".format(index))
                result = self.capture(
                    mode, artifact=artifact, output="staged.diff",
                    expected_head=confirmed_head)
                self.assertEqual(result.returncode, 0, result.stderr)
                output = (artifact / "staged.diff").read_bytes()
                self.assertIn(b"+staged content", output)
                self.assertNotIn(b"Binary files", output)
                metadata = json.loads(result.stdout)
                self.assertEqual(
                    metadata["pinned_index"]["source_sha256"], source_index_digest)
                self.assertEqual(
                    stat.S_IMODE(Path(metadata["pinned_index"]["path"]).stat().st_mode),
                    0o600)
                self.assertEqual(
                    hashlib.sha256(Path(metadata["pinned_index"]["path"]).read_bytes()).hexdigest(),
                    metadata["pinned_index"]["sha256"])
                self.assertEqual(
                    {
                        path.relative_to(object_directory):
                        (path.stat().st_size, path.stat().st_mtime_ns,
                         hashlib.sha256(path.read_bytes()).hexdigest())
                        for path in object_directory.rglob("*") if path.is_file()
                    },
                    object_metadata,
                )
                self.assertEqual(
                    {
                        path.name: (path.stat().st_size, path.stat().st_mtime_ns)
                        + (hashlib.sha256(path.read_bytes()).hexdigest(),)
                        for path in git_directory.glob("sharedindex.*")
                    },
                    shared_index_metadata,
                )
                self.assertEqual(
                    (source_index.stat().st_size, source_index.stat().st_mtime_ns,
                     hashlib.sha256(source_index.read_bytes()).hexdigest()),
                    source_index_metadata)
                self.assertFalse((artifact / "capture-support").exists())

        pinned_index = metadata["pinned_index"]["path"]
        pinned_env = dict(self.env, GIT_INDEX_FILE=pinned_index)
        read_result = subprocess.run(
            ["git", "-C", str(self.repo), "ls-files", "-s"],
            env=pinned_env, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
            check=False)
        self.assertEqual(read_result.returncode, 0, read_result.stderr)
        self.assertEqual(
            {
                path.name: (path.stat().st_size, path.stat().st_mtime_ns,
                            hashlib.sha256(path.read_bytes()).hexdigest())
                for path in git_directory.glob("sharedindex.*")
            },
            shared_index_metadata)

    def test_capture_pins_sha1_object_format_despite_global_sha256_default(self):
        global_config = self.home / "gitconfig"
        global_config.write_text("[init]\n\tdefaultObjectFormat = sha256\n")
        self.env["GIT_CONFIG_GLOBAL"] = str(global_config)

        result = self.capture("local changes only", include_base=False)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.git("rev-parse", "--show-object-format"), "sha1")

    def test_unsupported_git_attr_source_records_coverage_gap(self):
        attributes = self.repo / ".gitattributes"
        attributes.write_text("*.txt text\n")
        (self.repo / "tracked.txt").write_bytes(b"staged content\n")
        self.git("add", ".gitattributes", "tracked.txt")
        attributes.write_text("*.txt -diff\n")

        arguments = [
            "--repo", str(self.repo), "--expected-head", self.git("rev-parse", "HEAD"),
            "--base", self.base,
            "--merge-base", self.base, "--mode", "staged only",
            "--artifact-dir", str(self.artifact), "--output", "old-git.diff",
        ]
        stdout = StringIO()
        with mock.patch.object(capture_local_diff, "git_supports_attr_source",
                               return_value=False):
            with redirect_stdout(stdout):
                result = capture_local_diff.main(arguments)

        self.assertEqual(result, 0)
        metadata = json.loads(stdout.getvalue())
        self.assertTrue(any("does not support GIT_ATTR_SOURCE" in gap
                            for gap in metadata["coverage_gaps"]))

    def test_capture_rejects_head_changed_since_confirmation(self):
        arguments = [
            "--repo", str(self.repo), "--expected-head", "0" * 40,
            "--mode", "local changes only", "--artifact-dir", str(self.artifact),
            "--output", "stale.diff",
        ]
        result = run_python_script(SCRIPT, *arguments, env=self.env)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("HEAD changed since confirmation", result.stderr)
        self.assertFalse((self.artifact / "stale.diff").exists())

    def test_attribute_store_is_removed_when_capture_fails(self):
        if not capture_local_diff.git_supports_attr_source(self.repo):
            self.skipTest("Git does not support GIT_ATTR_SOURCE")
        real_run_git = capture_local_diff.run_git

        def fail_diff(repo, arguments, *args, **kwargs):
            if arguments and arguments[0] == "diff":
                raise capture_local_diff.CaptureError("forced diff failure")
            return real_run_git(repo, arguments, *args, **kwargs)

        arguments = [
            "--repo", str(self.repo), "--expected-head", self.git("rev-parse", "HEAD"),
            "--base", self.base, "--merge-base", self.base,
            "--mode", "staged only", "--artifact-dir", str(self.artifact),
            "--output", "failed.diff",
        ]
        with mock.patch.object(capture_local_diff, "run_git", side_effect=fail_diff):
            with self.assertRaisesRegex(capture_local_diff.CaptureError,
                                        "forced diff failure"):
                capture_local_diff.main(arguments)
        self.assertFalse((self.artifact / "capture-support").exists())

        reserved = self.capture("staged only", output="capture-support")
        self.assertNotEqual(reserved.returncode, 0)
        self.assertFalse((self.artifact / "capture-support").exists())

    def test_coverage_gaps_for_symlinks_and_autocrlf(self):
        (self.repo / "tracked.txt").write_bytes(b"pure-lf\n")
        link = self.repo / "link.txt"
        link.symlink_to("tracked.txt")
        self.git("add", "link.txt")
        self.git("commit", "-qm", "link")
        self.base = self.git("rev-parse", "HEAD")
        link.unlink()
        link.symlink_to("other.txt")
        self.git("config", "core.autocrlf", "input")
        result = self.capture()
        self.assertEqual(result.returncode, 0, result.stderr)
        metadata = json.loads(result.stdout)
        self.assertTrue(any("symlink" in gap for gap in metadata["coverage_gaps"]))
        self.assertFalse(any("autocrlf" in gap for gap in metadata["coverage_gaps"]))
        (self.repo / "tracked.txt").write_bytes(b"crlf\r\n")
        self.artifact = make_private_directory(self.root / "crlf-artifacts")
        result = self.capture()
        self.assertEqual(result.returncode, 0, result.stderr)
        metadata = json.loads(result.stdout)
        self.assertTrue(any("autocrlf" in gap for gap in metadata["coverage_gaps"]))

    def test_indexed_symlink_replaced_by_identical_regular_file_is_visible(self):
        link = self.repo / "link.txt"
        link.symlink_to("target")
        self.git("add", "link.txt")
        self.git("commit", "-qm", "add symlink")
        link.unlink()
        link.write_bytes(b"target")

        result = self.capture("local changes only", include_base=False)
        self.assertEqual(result.returncode, 0, result.stderr)
        metadata = json.loads(result.stdout)
        self.assertTrue(any(
            "link.txt: indexed symlink change is unassessed" in gap
            for gap in metadata["coverage_gaps"]))
        self.assertIn("link.txt", {
            entry["path"] for entry in metadata["captured_worktree"]})
        output = (self.artifact / "capture.diff").read_bytes()
        self.assertIn(b"diff --git a/link.txt b/link.txt\n", output)
        self.assertIn(b"+target", output)

    def test_large_binary_worktree_files_are_skipped(self):
        binary_data = b"\x00" + b"x" * (1024 * 1024)
        (self.repo / "tracked.txt").write_bytes(binary_data)
        (self.repo / "untracked.bin").write_bytes(binary_data)

        result = self.capture("local changes only", include_base=False)
        self.assertEqual(result.returncode, 0, result.stderr)
        metadata = json.loads(result.stdout)
        for path in ("tracked.txt", "untracked.bin"):
            with self.subTest(path=path):
                self.assertTrue(any(
                    gap == "{}: large binary blob skipped (> 1 MiB)".format(path)
                    for gap in metadata["coverage_gaps"]))
        self.assertEqual(metadata["captured_worktree"], [])
        self.assertEqual(list(self.artifact.glob("captured-*")), [])

    def test_large_indexed_binary_is_skipped_before_loading_index_copy(self):
        binary_data = b"\x00" + b"x" * (2 * 1024 * 1024)
        large_file = self.repo / "large.bin"
        large_file.write_bytes(binary_data)
        self.git("add", "large.bin")
        self.git("commit", "-qm", "add large binary")
        large_file.write_bytes(b"\x00" + b"y" * (2 * 1024 * 1024 + 1))

        arguments = [
            "--repo", str(self.repo), "--expected-head", self.git("rev-parse", "HEAD"),
            "--mode", "local changes only",
            "--artifact-dir", str(self.artifact), "--output", "large-binary.diff",
        ]
        stdout = StringIO()
        with mock.patch.object(capture_local_diff, "index_bytes",
                               side_effect=AssertionError("indexed blob was loaded")):
            with redirect_stdout(stdout):
                result = capture_local_diff.main(arguments)

        self.assertEqual(result, 0)
        metadata = json.loads(stdout.getvalue())
        self.assertIn("large.bin: large binary blob skipped (> 1 MiB)",
                      metadata["coverage_gaps"])
        self.assertEqual(metadata["captured_worktree"], [])

    def test_large_skipped_file_still_reports_executable_mode_change(self):
        large_text = b"x" * (1024 * 1024 + 1)
        large_file = self.repo / "large.txt"
        large_file.write_bytes(large_text)
        large_file.chmod(0o644)
        self.git("add", "large.txt")
        self.git("commit", "-qm", "add large text")
        self.base = self.git("rev-parse", "HEAD")
        self.git("config", "core.filemode", "true")
        large_file.chmod(0o755)

        result = self.capture("local changes only", include_base=False)
        self.assertEqual(result.returncode, 0, result.stderr)
        output = (self.artifact / "capture.diff").read_bytes()
        self.assertIn("large.txt: large indexed blob skipped (> 1 MiB)",
                      json.loads(result.stdout)["coverage_gaps"])
        self.assertIn(b"diff --git a/large.txt b/large.txt\n", output)
        self.assertIn(b"old mode 100644\nnew mode 100755\n", output)
        self.assertNotIn(large_text[:100], output)

    def test_large_indexed_binary_deleted_or_replaced_is_skipped(self):
        binary_data = b"\x00" + b"x" * (2 * 1024 * 1024)
        deleted = self.repo / "large-deleted.bin"
        replaced = self.repo / "large-replaced.bin"
        deleted.write_bytes(binary_data)
        replaced.write_bytes(binary_data)
        self.git("add", "large-deleted.bin", "large-replaced.bin")
        self.git("commit", "-qm", "add large binaries")
        deleted.unlink()
        replaced.write_bytes(b"small replacement\n")

        arguments = [
            "--repo", str(self.repo), "--expected-head", self.git("rev-parse", "HEAD"),
            "--mode", "local changes only",
            "--artifact-dir", str(self.artifact), "--output", "large-indexed.diff",
        ]
        stdout = StringIO()
        with mock.patch.object(capture_local_diff, "index_bytes",
                               side_effect=AssertionError("indexed blob was loaded")):
            with redirect_stdout(stdout):
                result = capture_local_diff.main(arguments)

        self.assertEqual(result, 0)
        metadata = json.loads(stdout.getvalue())
        self.assertIn("large-deleted.bin: large indexed blob skipped (> 1 MiB)",
                      metadata["coverage_gaps"])
        self.assertIn("large-replaced.bin: large indexed blob skipped (> 1 MiB)",
                      metadata["coverage_gaps"])
        self.assertEqual({item["path"] for item in metadata["captured_worktree"]},
                         {"large-replaced.bin"})

    def test_missing_submodule_is_recorded_as_a_coverage_gap(self):
        self.git("update-index", "--add", "--cacheinfo",
                 "160000,{},missing-module".format("a" * 40))

        result = self.capture("local changes only", include_base=False)
        self.assertEqual(result.returncode, 0, result.stderr)
        metadata = json.loads(result.stdout)
        self.assertTrue(any(
            "missing-module: submodule gitlink content is unassessed" in gap
            for gap in metadata["coverage_gaps"]))
        output = (self.artifact / "capture.diff").read_bytes()
        self.assertIn(b"+Subproject commit " + b"a" * 40, output)

    def test_capture_rejects_head_change_during_index_copy(self):
        expected_head = self.git("rev-parse", "HEAD")
        original_sha256 = capture_local_diff.sha256
        arguments = [
            "--repo", str(self.repo), "--expected-head", expected_head,
            "--mode", "local changes only", "--artifact-dir", str(self.artifact),
            "--output", "head-race.diff",
        ]

        def move_head_after_index_copy(path):
            if Path(path).name == "pinned-index":
                self.git("commit", "--allow-empty", "-qm", "move HEAD during capture")
            return original_sha256(path)

        with mock.patch.object(capture_local_diff, "sha256",
                               side_effect=move_head_after_index_copy):
            with self.assertRaisesRegex(
                    capture_local_diff.CaptureError,
                    "HEAD changed while pinning the index"):
                capture_local_diff.main(arguments)


    def test_invalid_inputs_and_containment_rejected(self):
        self.assertNotEqual(self.capture(merge="0" * 40).returncode, 0)
        self.assertEqual(self.capture().returncode, 0)
        self.assertNotEqual(self.capture().returncode, 0)
        inside = make_private_directory(self.repo / "artifacts")
        self.assertNotEqual(self.capture(artifact=inside, output="x").returncode, 0)
        outside = make_private_directory(self.root / "outside-artifacts")
        linked = self.root / "linked-artifacts"
        linked.symlink_to(outside, target_is_directory=True)
        self.assertNotEqual(self.capture(artifact=linked, output="x").returncode, 0)
        linked_worktree = self.root / 'linked "café" worktree'
        self.git("worktree", "add", "-q", "-b", "linked", str(linked_worktree))
        try:
            worktree_artifacts = make_private_directory(
                linked_worktree / "artifacts")
            with self.assertRaisesRegex(
                    TargetError, "outside repository and worktrees"):
                pr_common.validate_artifact_dir(worktree_artifacts, self.repo)
            with self.assertRaisesRegex(
                    capture_local_diff.CaptureError,
                    "outside repository and all worktrees"):
                capture_local_diff.validate_artifact_dir(
                    worktree_artifacts, self.repo)
            capture_result = self.capture(
                artifact=worktree_artifacts, output="linked.diff")
            self.assertNotEqual(capture_result.returncode, 0)
            self.assertIn("outside repository and all worktrees",
                          capture_result.stderr)
        finally:
            self.git("worktree", "remove", "-f", str(linked_worktree))
        (self.repo / "sub").mkdir()
        sub_result = run_python_script(
            SCRIPT, "--repo", self.repo / "sub", "--expected-head",
            self.git("rev-parse", "HEAD"), "--base", self.base,
            "--merge-base", self.base, "--mode", "staged only",
            "--artifact-dir", self.artifact, "--output", "sub.diff",
            env=self.env)
        self.assertNotEqual(sub_result.returncode, 0)
        self.assertIn("--repo must resolve to the Git worktree root", sub_result.stderr)
        inside_result = self.capture(artifact=inside, output="x")
        self.assertIn("artifact directory must be outside repository", inside_result.stderr)
        failed_git = subprocess.CompletedProcess(
            ["git", "worktree", "list"], 1, b"", b"unsupported option")
        with mock.patch.object(pr_common.subprocess, "run", return_value=failed_git):
            with self.assertRaisesRegex(TargetError, "unable to enumerate Git worktrees"):
                pr_common.validate_artifact_dir(outside, self.repo)
        with mock.patch.object(capture_local_diff.subprocess, "run",
                               return_value=failed_git):
            with self.assertRaisesRegex(
                    capture_local_diff.CaptureError, "git worktree list"):
                capture_local_diff.validate_artifact_dir(outside, self.repo)
        empty_git = subprocess.CompletedProcess(
            ["git", "worktree", "list"], 0, b"", b"")
        with mock.patch.object(pr_common.subprocess, "run", return_value=empty_git):
            with self.assertRaisesRegex(TargetError, "unable to parse Git worktrees"):
                pr_common.validate_artifact_dir(outside, self.repo)
        with mock.patch.object(capture_local_diff.subprocess, "run",
                               return_value=empty_git):
            with self.assertRaisesRegex(
                    capture_local_diff.CaptureError,
                    "unable to parse Git worktrees"):
                capture_local_diff.validate_artifact_dir(outside, self.repo)

    def test_unmerged_paths_are_reported_as_coverage_gaps(self):
        self.git("branch", "conflict-side")
        self.git("checkout", "-q", "conflict-side")
        (self.repo / "tracked.txt").write_bytes(b"side\n")
        self.git("commit", "-qam", "side change")
        self.git("checkout", "-q", "-")
        (self.repo / "tracked.txt").write_bytes(b"main\n")
        self.git("commit", "-qam", "main change")
        merge = subprocess.run(
            ["git", "-C", str(self.repo), "merge", "conflict-side"],
            env=self.env,
            stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        self.assertNotEqual(merge.returncode, 0)
        result = self.capture()
        self.assertEqual(result.returncode, 0, result.stderr)
        metadata = json.loads(result.stdout)
        self.assertTrue(any("tracked.txt" in gap and "unmerged" in gap
                            for gap in metadata["coverage_gaps"]))
        output = (self.artifact / "capture.diff").read_bytes()
        start = output.index(b"BEGIN LAYER: unstaged index-to-worktree")
        end = output.index(b"END LAYER: unstaged index-to-worktree")
        self.assertNotIn(b"tracked.txt", output[start:end])

    def test_staged_only_unmerged_index_entries_are_coverage_gaps(self):
        self.git("branch", "conflict-side")
        self.git("checkout", "-q", "conflict-side")
        (self.repo / "tracked.txt").write_bytes(b"side\n")
        self.git("commit", "-qam", "side change")
        self.git("checkout", "-q", "-")
        (self.repo / "tracked.txt").write_bytes(b"main\n")
        self.git("commit", "-qam", "main change")
        merge = subprocess.run(
            ["git", "-C", str(self.repo), "merge", "conflict-side"],
            env=self.env, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        self.assertNotEqual(merge.returncode, 0)

        result = self.capture("staged only")
        self.assertEqual(result.returncode, 0, result.stderr)
        metadata = json.loads(result.stdout)
        self.assertTrue(any(
            "tracked.txt: unmerged index entries are unassessed" in gap
            for gap in metadata["coverage_gaps"]), metadata["coverage_gaps"])


if __name__ == "__main__":
    unittest.main()
