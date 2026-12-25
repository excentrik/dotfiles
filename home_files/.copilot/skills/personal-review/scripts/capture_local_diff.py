#!/usr/bin/env python3
"""Capture a deterministic, layered local review snapshot."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import shutil
import stat
import struct
import subprocess
import sys
from pathlib import Path
from typing import Dict, Iterable, List, Optional, Sequence, Tuple

from pr_common import parse_worktree_roots, quote_git_path


MAX_BINARY_CAPTURE_BYTES = 1024 * 1024
BINARY_PROBE_BYTES = 8192
MAX_DIFF_PATHSPEC_BYTES = 64 * 1024


MODES = ("all local content", "local changes only", "commits only", "staged only")
ENV_ALLOW = {
    "HOME", "PATH", "LANG", "LC_ALL", "LC_CTYPE", "GIT_CONFIG_GLOBAL",
    "GIT_CONFIG_NOSYSTEM", "GIT_ATTR_NOSYSTEM", "GIT_EXCLUDES_FILE",
    "XDG_CONFIG_HOME",
}


class CaptureError(Exception):
    pass


def _git_path_stdout(stdout: bytes) -> str:
    text = stdout.decode("utf-8", "surrogateescape")
    if text.endswith("\r\n"):
        return text[:-2]
    if text.endswith("\n"):
        return text[:-1]
    return text


def fail(message: str) -> "None":
    raise CaptureError(message)


def git_env(repo: Path, index: Optional[Path] = None,
            git_directory: Optional[Path] = None) -> Dict[str, str]:
    env = {k: v for k, v in os.environ.items() if k in ENV_ALLOW}
    env.update({
        "GIT_NO_LAZY_FETCH": "1",
        "GIT_OPTIONAL_LOCKS": "0",
        "GIT_NO_REPLACE_OBJECTS": "1",
        "GIT_CONFIG_NOSYSTEM": "1",
    })
    for key in (
        "GIT_WORK_TREE", "GIT_COMMON_DIR", "GIT_OBJECT_DIRECTORY",
        "GIT_ALTERNATE_OBJECT_DIRECTORIES", "GIT_INDEX_FILE",
        "GIT_CEILING_DIRECTORIES", "GIT_CONFIG_COUNT", "GIT_CONFIG_SYSTEM",
        "GIT_CONFIG_KEY_0", "GIT_CONFIG_VALUE_0",
    ):
        env.pop(key, None)
    if index is not None:
        env["GIT_INDEX_FILE"] = str(index)
    if git_directory is not None:
        env["GIT_DIR"] = str(git_directory)
        env["GIT_WORK_TREE"] = str(repo)
    return env


def run_git(repo: Path, args: Sequence[str], index: Optional[Path] = None,
            check: bool = True,
            attr_source: Optional[str] = None,
            object_directory: Optional[Path] = None,
            alternate_object_directory: Optional[Path] = None,
            input_data: Optional[bytes] = None,
            git_directory: Optional[Path] = None) -> subprocess.CompletedProcess:
    env = git_env(repo, index, git_directory)
    if attr_source is not None:
        env["GIT_ATTR_SOURCE"] = attr_source
    if object_directory is not None:
        env["GIT_OBJECT_DIRECTORY"] = str(object_directory)
    if alternate_object_directory is not None:
        env["GIT_ALTERNATE_OBJECT_DIRECTORIES"] = str(alternate_object_directory)
    command = ["git", "-c", "core.fsmonitor=false", "-C", str(repo), *args]
    try:
        result = subprocess.run(command, input=input_data, env=env,
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    except OSError as exc:
        fail("unable to run git command: {}".format(exc))
    if check and result.returncode:
        detail = result.stderr.decode("utf-8", "replace").strip()
        fail("git {} failed (status {}): {}".format(" ".join(args), result.returncode, detail))
    return result


def git_filemode_enabled(repo: Path) -> bool:
    result = run_git(repo, ["config", "--bool", "core.filemode"], check=False)
    if result.returncode == 1:
        return True
    if result.returncode != 0:
        fail("unable to read core.filemode configuration")
    value = result.stdout.strip().lower()
    if value == b"true":
        return True
    if value == b"false":
        return False
    fail("git config returned an invalid core.filemode value")


def _effective_git_config(repo: Path, args: Sequence[str],
                          label: str) -> subprocess.CompletedProcess:
    env = {
        key: value for key, value in os.environ.items()
        if key in ENV_ALLOW or key == "GIT_CONFIG_SYSTEM"
    }
    env.update({
        "GIT_NO_LAZY_FETCH": "1",
        "GIT_OPTIONAL_LOCKS": "0",
        "GIT_NO_REPLACE_OBJECTS": "1",
    })
    for key in (
        "GIT_WORK_TREE", "GIT_COMMON_DIR", "GIT_OBJECT_DIRECTORY",
        "GIT_ALTERNATE_OBJECT_DIRECTORIES", "GIT_INDEX_FILE",
        "GIT_CEILING_DIRECTORIES", "GIT_CONFIG_COUNT", "GIT_CONFIG_KEY_0",
        "GIT_CONFIG_VALUE_0",
    ):
        env.pop(key, None)
    try:
        result = subprocess.run(
            ["git", "-c", "core.fsmonitor=false", "-C", str(repo),
             "config", *args],
            env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    except OSError:
        fail("unable to read effective Git {} configuration".format(label))
    if result.returncode not in (0, 1):
        fail("unable to read effective Git {} configuration".format(label))
    return result


def git_supports_attr_source(repo: Path) -> bool:
    version = run_git(repo, ["--version"]).stdout.decode("utf-8", "replace")
    match = re.search(r"\bgit version (\d+)\.(\d+)(?:\.(\d+))?", version)
    if not match:
        return False
    return tuple(int(part or 0) for part in match.groups()) >= (2, 41, 0)


def oid(repo: Path, name: str) -> str:
    value = run_git(repo, ["rev-parse", "--verify", "--end-of-options",
                           "{}^{{commit}}".format(name)]).stdout.decode().strip()
    if not re.fullmatch(r"[0-9a-f]{40,64}", value):
        fail("invalid object id for {}".format(name))
    return value


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def validate_artifact_dir(path: Path, repo: Path) -> Path:
    if not path.is_dir() or path.is_symlink():
        fail("artifact directory must be an existing real directory")
    st = path.stat()
    if st.st_uid != os.getuid():
        fail("artifact directory is not owned by the current user")
    if stat.S_IMODE(st.st_mode) & 0o077:
        fail("artifact directory must not be group/world accessible")
    if not (st.st_mode & stat.S_IRWXU) == stat.S_IRWXU:
        fail("artifact directory must have owner rwx permissions")
    artifact = path.resolve(strict=True)
    roots = [repo.resolve(strict=True)]
    worktrees = run_git(repo, ["worktree", "list", "--porcelain", "-z"]).stdout
    try:
        roots.extend(parse_worktree_roots(worktrees))
    except ValueError as exc:
        fail("unable to parse Git worktrees: {}".format(exc))
    for root in roots:
        try:
            artifact.relative_to(root)
        except ValueError:
            continue
        fail("artifact directory must be outside repository and all worktrees")
    return artifact


def exclusive_child(directory: Path, name: str, data: bytes = b"", mode: int = 0o600) -> Path:
    if Path(name).name != name or name in (".", "..") or "/" in name:
        fail("artifact children must be direct files")
    path = directory / name
    flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL
    flags |= getattr(os, "O_NOFOLLOW", 0)
    try:
        fd = os.open(path, flags, mode)
    except FileExistsError:
        fail("artifact output already exists: {}".format(path))
    except FileNotFoundError:
        fail("cannot create artifact file {}: parent directory is unavailable".format(path))
    except OSError as exc:
        fail("cannot create artifact file {}: {}".format(path, exc))
    try:
        os.fchmod(fd, mode)
        view = memoryview(data)
        while view:
            written = os.write(fd, view)
            view = view[written:]
    finally:
        os.close(fd)
    return path


def write_exclusive(directory: Path, name: str, data: bytes, mode: int = 0o600) -> Path:
    return exclusive_child(directory, name, data, mode)


def cleanup_capture_support(items: List[Tuple[Path, Path]]) -> None:
    for artifact, path in reversed(items):
        artifact_root = artifact.resolve(strict=True)
        if (path.parent.resolve(strict=True) != artifact_root
                or path.name != "capture-support"
                or path.is_symlink()):
            fail("refusing to remove an unexpected capture support directory")
        try:
            shutil.rmtree(path)
        except FileNotFoundError:
            continue
        except OSError as exc:
            fail("unable to remove capture support directory: {}".format(exc))


def _write_isolated_git_info_file(git_directory: Path, name: str, data: bytes) -> None:
    info_directory = git_directory / "info"
    info_directory.mkdir(mode=0o700, exist_ok=True)
    os.chmod(info_directory, 0o700)
    destination_fd = os.open(
        info_directory / name,
        os.O_WRONLY | os.O_CREAT | os.O_TRUNC | getattr(os, "O_NOFOLLOW", 0),
        0o600)
    try:
        os.fchmod(destination_fd, 0o600)
        remaining = memoryview(data)
        while remaining:
            written = os.write(destination_fd, remaining)
            remaining = remaining[written:]
    finally:
        os.close(destination_fd)


def _isolate_git_info_file(repo: Path, git_directory: Path,
                           name: str, label: str) -> None:
    source_path = Path(_git_path_stdout(run_git(
        repo, ["rev-parse", "--git-path", "info/" + name]).stdout))
    if not source_path.is_absolute():
        source_path = repo / source_path
    if not os.path.lexists(source_path):
        return

    try:
        source_fd = os.open(
            source_path,
            os.O_RDONLY | getattr(os, "O_CLOEXEC", 0) | getattr(os, "O_NONBLOCK", 0))
        try:
            st = os.fstat(source_fd)
            if not stat.S_ISREG(st.st_mode):
                fail("unable to isolate Git {} rules: not a regular file".format(label))
            chunks = []
            while True:
                chunk = os.read(source_fd, 1024 * 1024)
                if not chunk:
                    break
                chunks.append(chunk)
            _write_isolated_git_info_file(git_directory, name, b"".join(chunks))
        finally:
            os.close(source_fd)
    except OSError as exc:
        fail("unable to isolate Git {} rules: {}".format(label, exc))


def _validate_rules_file(repo: Path, path_value: str, label: str) -> None:
    if not path_value:
        return
    rules_path = Path(path_value)
    if not rules_path.is_absolute():
        rules_path = repo / rules_path
    if not os.path.lexists(rules_path):
        return
    try:
        fd = os.open(
            rules_path,
            os.O_RDONLY | getattr(os, "O_CLOEXEC", 0) | getattr(os, "O_NONBLOCK", 0))
        try:
            if not stat.S_ISREG(os.fstat(fd).st_mode):
                fail("unable to isolate Git {} rules: not a regular file".format(label))
        finally:
            os.close(fd)
    except OSError as exc:
        fail("unable to isolate Git {} rules: {}".format(label, exc))


def _effective_rules_file(repo: Path, key: str, label: str) -> Optional[str]:
    result = _effective_git_config(
        repo, ["--includes", "--path", "--get", key], label)
    if result.returncode == 1:
        return None
    path_value = _git_path_stdout(result.stdout)
    _validate_rules_file(repo, path_value, label)
    return path_value


def _set_isolated_git_config(repo: Path, git_directory: Path,
                             key: str, value: str) -> None:
    configured = subprocess.run(
        ["git", "--git-dir", str(git_directory), "config", "--local", key, value],
        env=git_env(repo), stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    if configured.returncode:
        fail("unable to configure isolated index metadata")


def _copy_effective_binary_drivers(repo: Path, git_directory: Path) -> None:
    binary_drivers = _effective_git_config(
        repo, ["--includes", "--name-only", "--get-regexp",
               r"^diff\..*\.binary$"], "binary driver")
    if binary_drivers.returncode == 1:
        return
    keys = binary_drivers.stdout.decode(
        "utf-8", "surrogateescape").splitlines()
    for key in sorted(set(keys)):
        if not key.startswith("diff.") or not key.endswith(".binary"):
            continue
        value = _effective_git_config(
            repo, ["--includes", "--bool", "--get", key], "binary driver")
        normalized = value.stdout.decode("ascii", "ignore").strip().lower()
        if value.returncode == 0 and normalized in ("true", "false"):
            _set_isolated_git_config(repo, git_directory, key, normalized)


def create_isolated_index_git_directory(repo: Path,
                                        support_directory: Path,
                                        include_index_metadata: bool = True) -> Path:
    object_format = run_git(repo, ["rev-parse", "--show-object-format"]).stdout.decode().strip()
    git_directory = support_directory / "gitdir"
    command = ["git", "init", "--bare", "--quiet", "--template="]
    command.append("--object-format={}".format(object_format))
    command.append(str(git_directory))
    initialized = subprocess.run(
        command, env=git_env(repo), stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    if initialized.returncode:
        fail("unable to initialize isolated index metadata")

    _set_isolated_git_config(repo, git_directory, "core.bare", "false")
    _set_isolated_git_config(repo, git_directory, "core.worktree", str(repo))
    for key in (
        "core.autocrlf", "core.eol", "core.quotePath", "core.filemode",
        "core.ignorecase", "core.precomposeUnicode",
    ):
        value = run_git(repo, ["config", "--get", key], check=False)
        if value.returncode == 0:
            _set_isolated_git_config(
                repo, git_directory, key,
                value.stdout.decode("utf-8", "surrogateescape").rstrip("\n"))

    for key, label in (
            ("core.excludesFile", "exclude"),
            ("core.attributesFile", "attribute")):
        rules_file = _effective_rules_file(repo, key, label)
        if rules_file is not None:
            _set_isolated_git_config(repo, git_directory, key, rules_file)

    _copy_effective_binary_drivers(repo, git_directory)

    if include_index_metadata:
        git_directory_text = _git_path_stdout(run_git(
            repo, ["rev-parse", "--absolute-git-dir"]).stdout)
        source_directories = {Path(git_directory_text).resolve(strict=True)}
        common_text = _git_path_stdout(
            run_git(repo, ["rev-parse", "--git-common-dir"]).stdout)
        common_directory = Path(common_text)
        if not common_directory.is_absolute():
            common_directory = repo / common_directory
        source_directories.add(common_directory.resolve(strict=True))
        for source_directory in source_directories:
            for shared_index in source_directory.glob("sharedindex.*"):
                if not shared_index.is_file() or shared_index.is_symlink():
                    continue
                destination = git_directory / shared_index.name
                if destination.exists():
                    if destination.read_bytes() != shared_index.read_bytes():
                        fail("conflicting split-index metadata")
                    continue
                try:
                    shutil.copyfile(shared_index, destination)
                    os.chmod(destination, 0o600)
                except OSError as exc:
                    fail("unable to isolate split-index metadata: {}".format(exc))

        _isolate_git_info_file(repo, git_directory, "exclude", "exclude")

    _isolate_git_info_file(repo, git_directory, "attributes", "attribute")
    return git_directory


def parse_paths(data: bytes) -> List[str]:
    return [item.decode("utf-8", "surrogateescape") for item in data.split(b"\0") if item]


def safe_rel(repo: Path, relative: str) -> Path:
    if relative == "":
        fail("empty repository path")
    path = Path(relative)
    if path.is_absolute() or ".." in path.parts:
        fail("unsafe repository path: {}".format(relative))
    return path


def read_worktree(repo: Path, relative: str,
                  git_directory: Optional[Path] = None,
                  index: Optional[Path] = None,
                  object_directory: Optional[Path] = None,
                  alternate_object_directory: Optional[Path] = None
                  ) -> Tuple[Optional[bytes], str, Optional[int]]:
    rel = safe_rel(repo, relative)
    fds: List[int] = []
    directory_flags = os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | getattr(os, "O_NOFOLLOW", 0)
    try:
        parent_fd = os.open(repo, directory_flags)
        fds.append(parent_fd)
        for component in rel.parts[:-1]:
            parent_fd = os.open(component, directory_flags, dir_fd=parent_fd)
            fds.append(parent_fd)
        link_stat = os.stat(rel.parts[-1], dir_fd=parent_fd, follow_symlinks=False)
        if stat.S_ISDIR(link_stat.st_mode):
            return None, "worktree directory", None
        if not stat.S_ISREG(link_stat.st_mode):
            return None, "symlink or special file", None
        fd = os.open(rel.parts[-1], os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0),
                     dir_fd=parent_fd)
        try:
            st = os.fstat(fd)
            if not stat.S_ISREG(st.st_mode):
                return None, "symlink or special file", None
            if st.st_size > MAX_BINARY_CAPTURE_BYTES:
                data = os.read(fd, BINARY_PROBE_BYTES)
                if b"\x00" in data or has_binary_attribute(
                        repo, relative, index, None, object_directory,
                        alternate_object_directory, git_directory):
                    return None, "large binary blob skipped (> 1 MiB)", None
                chunks = [data]
            else:
                chunks = []
            while True:
                chunk = os.read(fd, 1024 * 1024)
                if not chunk:
                    break
                chunks.append(chunk)
            return b"".join(chunks), "", stat.S_IMODE(st.st_mode)
        finally:
            os.close(fd)
    except FileNotFoundError:
        return None, "missing worktree file", None
    except OSError as exc:
        if exc.errno in (getattr(os, "ELOOP", 0),):
            return None, "symlink or special file", None
        return None, "unavailable worktree file: {}".format(exc), None
    finally:
        for fd in reversed(fds):
            try:
                os.close(fd)
            except OSError:
                pass


def worktree_commit_oid(repo: Path, relative: str) -> Optional[str]:
    path = repo / safe_rel(repo, relative)
    if path.is_symlink():
        return None
    try:
        top_level = run_git(
            repo, ["-C", str(path), "rev-parse", "--show-toplevel"],
            check=False)
        if top_level.returncode:
            return None
        top_level_path = Path(_git_path_stdout(top_level.stdout))
        if top_level_path.resolve(strict=True) != path.resolve(strict=True):
            return None
        result = run_git(
            repo, ["-C", str(path), "rev-parse", "--verify",
                   "--end-of-options", "HEAD^{commit}"], check=False)
    except (CaptureError, OSError):
        return None
    value = result.stdout.decode("ascii", "ignore").strip()
    return value if re.fullmatch(r"[0-9a-f]{40,64}", value) else None


def normalized_file_mode(mode: Optional[int]) -> Optional[int]:
    if mode is None:
        return None
    if stat.S_IFMT(mode) not in (0, stat.S_IFREG):
        return None
    return 0o100755 if mode & 0o111 else 0o100644


def mode_only_diff_header(path: str, old_mode: Optional[int],
                          new_mode: Optional[int]) -> bytes:
    old_mode = normalized_file_mode(old_mode)
    new_mode = normalized_file_mode(new_mode)
    if old_mode is None or new_mode is None or old_mode == new_mode:
        return b""
    return ("diff --git {} {}\nold mode {:06o}\nnew mode {:06o}\n".format(
        quote_git_path("a/" + path), quote_git_path("b/" + path),
        old_mode, new_mode)).encode("ascii")


def _format_mode_headers(old_mode: Optional[int],
                         new_mode: Optional[int]) -> bytes:
    if old_mode is None or new_mode is None or old_mode == new_mode:
        return b""
    return ("old mode {:06o}\nnew mode {:06o}\n".format(
        old_mode, new_mode)).encode("ascii")


def _rewrite_diff_header_line(
    line: bytes, path: str, has_old_path: bool, has_new_path: bool,
    old_mode: Optional[int], new_mode: Optional[int], inserted_modes: bool,
    old_rewritten: bool, new_rewritten: bool,
) -> Tuple[bytes, bool, bool, bool]:
    mode_headers = _format_mode_headers(old_mode, new_mode)
    if line.startswith(b"diff --git "):
        ending = b"\n" if line.endswith(b"\n") else b""
        header = "diff --git {} {}\n".format(
            quote_git_path("a/" + path), quote_git_path("b/" + path))
        return header.encode("ascii")[:-1] + ending + mode_headers, bool(
            mode_headers) or inserted_modes, old_rewritten, new_rewritten
    if has_old_path and line.startswith(b"--- ") and not old_rewritten:
        ending = b"\n" if line.endswith(b"\n") else b""
        header = "--- {}\n".format(quote_git_path("a/" + path))
        return header.encode("ascii")[:-1] + ending, inserted_modes, True, new_rewritten
    if has_new_path and line.startswith(b"+++ ") and not new_rewritten:
        ending = b"\n" if line.endswith(b"\n") else b""
        header = "+++ {}\n".format(quote_git_path("b/" + path))
        return header.encode("ascii")[:-1] + ending, inserted_modes, old_rewritten, True
    if (line.startswith(b"index ") and mode_headers and not inserted_modes):
        return mode_headers + line, True, old_rewritten, new_rewritten
    if line.startswith(b"new file mode ") and old_mode is None and new_mode is not None:
        ending = b"\n" if line.endswith(b"\n") else b""
        return ("new file mode {:06o}".format(new_mode).encode("ascii") + ending,
                inserted_modes, old_rewritten, new_rewritten)
    if (line.startswith(b"deleted file mode ") and old_mode is not None
            and new_mode is None):
        ending = b"\n" if line.endswith(b"\n") else b""
        return ("deleted file mode {:06o}".format(old_mode).encode("ascii")
                + ending, inserted_modes, old_rewritten, new_rewritten)
    return line, inserted_modes, old_rewritten, new_rewritten


def _rewrite_diff_headers(diff: bytes, path: str, has_old_path: bool,
                          has_new_path: bool, old_mode: Optional[int],
                          new_mode: Optional[int]) -> bytes:
    lines = diff.splitlines(keepends=True)
    rewritten: List[bytes] = []
    inserted_modes = old_rewritten = new_rewritten = False
    for index, line in enumerate(lines):
        if line.startswith(b"Binary files "):
            left = quote_git_path("a/" + path) if has_old_path else "/dev/null"
            right = quote_git_path("b/" + path) if has_new_path else "/dev/null"
            ending = line[len(line.rstrip(b"\r\n")):]
            rewritten.append(
                "Binary files {} and {} differ".format(left, right).encode("ascii")
                + ending)
            return b"".join(rewritten)
        if line.startswith((b"@@ ", b"GIT binary patch")):
            return b"".join(rewritten) + b"".join(lines[index:])
        rewritten_line, inserted_modes, old_rewritten, new_rewritten = (
            _rewrite_diff_header_line(
                line, path, has_old_path, has_new_path, old_mode, new_mode,
                inserted_modes, old_rewritten, new_rewritten))
        rewritten.append(rewritten_line)
    return b"".join(rewritten)


def _is_binary_only_diff(diff: bytes) -> bool:
    for line in diff.splitlines():
        if line.startswith(b"@@ "):
            return False
        if line.startswith((b"Binary files ", b"GIT binary patch")):
            return True
    return False


def diff_no_index(repo: Path, artifact: Path, path: str, old: Optional[bytes],
                  new: Optional[bytes], tag: str, counter: int,
                  old_mode: Optional[int], new_mode: Optional[int],
                  new_path: Optional[Path] = None) -> bytes:
    old_path = write_exclusive(artifact, "{}-{}-old".format(tag, counter), old,
                               0o600) if old is not None else None
    if new is not None and new_path is None:
        new_path = write_exclusive(artifact, "{}-{}-new".format(tag, counter), new,
                                   0o600)
    left = str(old_path) if old_path else "/dev/null"
    right = str(new_path) if new_path else "/dev/null"
    result = subprocess.run(
        ["git", "-c", "core.fsmonitor=false", "-C", str(repo), "diff", "--no-index",
         "--no-color", "--no-ext-diff", "--no-textconv", "--src-prefix=a/",
         "--dst-prefix=b/", "--", left, right],
        env=git_env(repo), stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    if result.returncode not in (0, 1):
        fail("git diff --no-index failed for {} (status {})".format(path, result.returncode))
    normalized_old_mode = normalized_file_mode(old_mode)
    normalized_new_mode = normalized_file_mode(new_mode)
    mode_changed = (normalized_old_mode is not None and normalized_new_mode is not None
                    and normalized_old_mode != normalized_new_mode)
    if result.returncode == 0 and mode_changed and old is not None and new is not None and old == new:
        return mode_only_diff_header(path, normalized_old_mode, normalized_new_mode)
    return _rewrite_diff_headers(
        result.stdout, path, old_path is not None, new_path is not None,
        normalized_old_mode, normalized_new_mode)


def index_paths(repo: Path, index: Path,
                git_directory: Optional[Path] = None) -> List[str]:
    return parse_paths(run_git(
        repo, ["ls-files", "-z"], index, git_directory=git_directory).stdout)


def index_bytes(repo: Path, object_id: str,
                object_directory: Optional[Path] = None,
                alternate_object_directory: Optional[Path] = None,
                git_directory: Optional[Path] = None) -> Optional[bytes]:
    if not re.fullmatch(r"[0-9a-f]{40,64}", object_id):
        return None
    try:
        result = run_git(
            repo, ["cat-file", "blob", object_id], check=False,
            object_directory=object_directory,
            alternate_object_directory=alternate_object_directory,
            git_directory=git_directory)
    except CaptureError:
        return None
    return result.stdout if result.returncode == 0 else None


def index_entry(repo: Path, index: Path, path: str,
                git_directory: Optional[Path] = None) -> Optional[Tuple[int, str]]:
    pathspec = ":(literal)" + path
    result = run_git(
        repo, ["ls-files", "-s", "-z", "--", pathspec], index,
        check=False, git_directory=git_directory)
    for entry in result.stdout.split(b"\0"):
        metadata, separator, indexed_path = entry.partition(b"\t")
        if not separator or indexed_path.decode("utf-8", "surrogateescape") != path:
            continue
        fields = metadata.split()
        if len(fields) == 3 and fields[2] == b"0":
            try:
                mode = int(fields[0], 8)
            except ValueError:
                return None
            object_id = fields[1].decode("ascii", "strict")
            if re.fullmatch(r"[0-9a-f]{40,64}", object_id):
                return mode, object_id
    return None


def object_size(repo: Path, object_id: str) -> Optional[int]:
    if not re.fullmatch(r"[0-9a-f]{40,64}", object_id):
        return None
    result = run_git(repo, ["cat-file", "-s", object_id], check=False)
    if result.returncode:
        return None
    try:
        size = int(result.stdout.strip())
    except ValueError:
        return None
    return size if size >= 0 else None


def object_prefix(repo: Path, object_id: str,
                  limit: int = BINARY_PROBE_BYTES) -> Optional[bytes]:
    if not re.fullmatch(r"[0-9a-f]{40,64}", object_id):
        return None
    try:
        process = subprocess.Popen(
            ["git", "-c", "core.fsmonitor=false", "-C", str(repo),
             "cat-file", "blob", object_id],
            env=git_env(repo), stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    except OSError:
        return None
    assert process.stdout is not None
    assert process.stderr is not None
    prefix = bytearray()
    try:
        while len(prefix) < limit:
            chunk = os.read(process.stdout.fileno(), limit - len(prefix))
            if not chunk:
                break
            prefix.extend(chunk)
        if len(prefix) == limit:
            process.kill()
            process.stdout.close()
            process.wait()
            process.stderr.read()
            return bytes(prefix)
        process.stdout.close()
        process.stderr.read()
        return bytes(prefix) if process.wait() == 0 else None
    finally:
        if process.poll() is None:
            process.kill()
            process.wait()
        process.stdout.close()
        process.stderr.close()


def has_binary_attribute(repo: Path, path: str, index: Optional[Path],
                         attr_source: Optional[str],
                         object_directory: Optional[Path],
                         alternate_object_directory: Optional[Path],
                         git_directory: Optional[Path]) -> bool:
    result = run_git(
        repo, ["check-attr", "-z", "diff", "--", path], index, check=False,
        attr_source=attr_source, object_directory=object_directory,
        alternate_object_directory=alternate_object_directory,
        git_directory=git_directory)
    fields = result.stdout.split(b"\0")
    if len(fields) < 3:
        return False
    attribute = fields[2]
    if attribute == b"unset":
        return True
    if attribute in (b"set", b"unspecified", b""):
        return False
    driver = attribute.decode("utf-8", "surrogateescape")
    binary = run_git(
        repo, ["config", "--includes", "--bool", "--get",
               "diff.{}.binary".format(driver)],
        index, check=False, object_directory=object_directory,
        alternate_object_directory=alternate_object_directory,
        git_directory=git_directory)
    return binary.returncode == 0 and binary.stdout.strip().lower() == b"true"


def _record_binary_only_gap(repo: Path, path: str, diff: bytes,
                            index: Optional[Path],
                            object_directory: Optional[Path],
                            alternate_object_directory: Optional[Path],
                            git_directory: Optional[Path],
                            gaps: List[str]) -> None:
    has_hunks = any(line.startswith(b"@@ ") for line in diff.splitlines())
    attributed_binary = has_hunks and has_binary_attribute(
        repo, path, index, None, object_directory, alternate_object_directory,
        git_directory)
    if _is_binary_only_diff(diff) or attributed_binary:
        gaps.append("{}: binary-only content is unassessed".format(path))


def large_binary_paths(repo: Path, diff_arguments: Sequence[str],
                       index: Optional[Path], attr_source: Optional[str],
                       object_directory: Optional[Path],
                       alternate_object_directory: Optional[Path],
                       git_directory: Optional[Path]
                       ) -> Tuple[List[str], List[str], List[str]]:
    raw = run_git(
        repo, ["diff", "--raw", "--full-index", "--abbrev=64", "--no-renames", "-z",
               *diff_arguments],
        index, attr_source=attr_source, object_directory=object_directory,
        alternate_object_directory=alternate_object_directory,
        git_directory=git_directory).stdout
    fields = raw.split(b"\0")
    skipped: Dict[str, str] = {}
    unassessed: Dict[str, str] = {}
    changed_paths: List[str] = []
    offset = 0
    while offset + 1 < len(fields):
        header, raw_path = fields[offset], fields[offset + 1]
        offset += 2
        if not header:
            continue
        path = raw_path.decode("utf-8", "surrogateescape")
        changed_paths.append(path)
        metadata = header[1:].split() if header.startswith(b":") else []
        if len(metadata) != 5:
            skipped[path] = "changed blob metadata unavailable; diff omitted"
            continue
        status = metadata[4]
        if status.startswith(b"U"):
            unassessed[path] = "unmerged index entries are unassessed"
            continue
        try:
            old_mode = int(metadata[0], 8)
            new_mode = int(metadata[1], 8)
            old_id = metadata[2].decode("ascii")
            new_id = metadata[3].decode("ascii")
        except (ValueError, UnicodeDecodeError):
            skipped[path] = "changed blob metadata unavailable; diff omitted"
            continue
        sides = ((old_mode, old_id), (new_mode, new_id))
        gitlink_ids = sorted({
            object_id for mode, object_id in sides
            if mode == 0o160000 and re.fullmatch(r"[0-9a-f]{40,64}", object_id)
        })
        if gitlink_ids:
            unassessed[path] = (
                "submodule gitlink content is unassessed (OID: {})".format(
                    ", ".join(gitlink_ids)))
        blob_ids = [
            object_id for mode, object_id in sides
            if mode != 0o160000
            and re.fullmatch(r"[0-9a-f]{40,64}", object_id)
            and set(object_id) != {"0"}
        ]
        large_ids = []
        unavailable = False
        for object_id in blob_ids:
            size = object_size(repo, object_id)
            if size is None:
                unavailable = True
                break
            if size > MAX_BINARY_CAPTURE_BYTES:
                large_ids.append(object_id)
        if unavailable:
            skipped[path] = "changed blob size unavailable; diff omitted"
            continue
        if not large_ids:
            continue
        binary_attribute = has_binary_attribute(
            repo, path, index, attr_source, object_directory,
            alternate_object_directory, git_directory)
        probe_unavailable = False
        is_binary = binary_attribute
        for object_id in large_ids:
            prefix = object_prefix(repo, object_id)
            if prefix is None:
                probe_unavailable = True
                break
            if b"\x00" in prefix:
                is_binary = True
        if probe_unavailable:
            skipped[path] = "large changed blob classification unavailable; diff omitted"
        elif is_binary:
            skipped[path] = "large binary blob skipped (> 1 MiB)"
    coverage_gaps = [
        "{}: {}".format(path, reason)
        for gaps in (unassessed, skipped)
        for path, reason in sorted(gaps.items())
    ]
    return (
        sorted(skipped),
        coverage_gaps,
        sorted(set(changed_paths)),
    )


def _binary_only_paths(repo: Path, diff_arguments: Sequence[str],
                       index: Optional[Path], attr_source: Optional[str],
                       object_directory: Optional[Path],
                       alternate_object_directory: Optional[Path],
                       git_directory: Optional[Path]) -> List[str]:
    output = run_git(
        repo, ["diff", "--numstat", "--no-renames", "-z", *diff_arguments],
        index, attr_source=attr_source, object_directory=object_directory,
        alternate_object_directory=alternate_object_directory,
        git_directory=git_directory).stdout
    return sorted({
        record[4:].decode("utf-8", "surrogateescape")
        for record in output.split(b"\0")
        if record.startswith(b"-\t-\t")
    })


def _binary_only_coverage_gaps(
        repo: Path, diff_arguments: Sequence[str], skipped: Sequence[str],
        index: Optional[Path], attr_source: Optional[str],
        object_directory: Optional[Path],
        alternate_object_directory: Optional[Path],
        git_directory: Optional[Path],
        pathspecs: Sequence[str] = ()) -> List[str]:
    return [
        "{}: binary-only content is unassessed".format(path)
        for path in _binary_only_paths(
            repo, [*diff_arguments, *pathspecs], index, attr_source,
            object_directory, alternate_object_directory, git_directory)
        if path not in skipped
    ]


def diff_pathspec_batches(repo: Path, paths: Sequence[str],
                          arguments: Sequence[str], index: Optional[Path],
                          attr_source: Optional[str],
                          object_directory: Optional[Path],
                          alternate_object_directory: Optional[Path],
                          git_directory: Optional[Path],
                          excluded_paths: Sequence[str] = ()) -> List[List[str]]:
    env = git_env(repo, index, git_directory)
    if attr_source is not None:
        env["GIT_ATTR_SOURCE"] = attr_source
    if object_directory is not None:
        env["GIT_OBJECT_DIRECTORY"] = str(object_directory)
    if alternate_object_directory is not None:
        env["GIT_ALTERNATE_OBJECT_DIRECTORIES"] = str(alternate_object_directory)
    try:
        argument_limit = int(os.sysconf("SC_ARG_MAX"))
    except (AttributeError, OSError, ValueError):
        argument_limit = 128 * 1024
    pointer_size = struct.calcsize("P")
    environment_bytes = sum(
        len(os.fsencode(key)) + len(os.fsencode(value)) + 2 + pointer_size
        for key, value in env.items())
    fixed_arguments = [
        "git", "-c", "core.fsmonitor=false", "-C", str(repo),
        "diff", "--submodule=short", *arguments, "--",
    ]
    fixed_bytes = sum(
        len(os.fsencode(argument)) + 1 + pointer_size
        for argument in fixed_arguments)
    byte_limit = min(
        MAX_DIFF_PATHSPEC_BYTES,
        argument_limit - environment_bytes - fixed_bytes - 4096,
    )
    if byte_limit <= 0:
        fail("Git diff arguments exceed the system argument limit")

    path_set = set(paths)
    filtered_paths = []
    for path in paths:
        ancestor = path.rpartition("/")[0]
        while ancestor:
            if ancestor in path_set:
                break
            ancestor = ancestor.rpartition("/")[0]
        else:
            filtered_paths.append(path)
    paths = filtered_paths

    batches: List[List[str]] = []
    batch: List[str] = []
    batch_bytes = 0
    for path in paths:
        pathspec = ":(top,literal)" + path
        pathspec_bytes = len(os.fsencode(pathspec)) + 1 + pointer_size
        descendant_exclusions = [
            ":(exclude,top,literal)" + excluded
            for excluded in excluded_paths if excluded.startswith(path + "/")
        ]
        exclusion_bytes = sum(
            len(os.fsencode(item)) + 1 + pointer_size
            for item in descendant_exclusions)
        path_bytes = pathspec_bytes + exclusion_bytes
        if path_bytes > byte_limit:
            fail("repository path exceeds the Git argument limit")
        if batch and batch_bytes + path_bytes > byte_limit:
            batches.append(batch)
            batch = []
            batch_bytes = 0
        batch.append(path)
        batch_bytes += path_bytes
    if batch:
        batches.append(batch)
    return batches


def diff_pathspecs(paths: Sequence[str],
                   excluded_paths: Sequence[str] = ()) -> List[str]:
    return (
        ["--"]
        + [":(top,literal)" + path for path in paths]
        + [":(exclude,top,literal)" + path for path in excluded_paths]
    )


def reviewed_diff(repo: Path, arguments: Sequence[str], index: Optional[Path],
                  attr_source: Optional[str],
                  object_directory: Optional[Path],
                  alternate_object_directory: Optional[Path],
                  git_directory: Optional[Path]
                  ) -> Tuple[bytes, List[str]]:
    skipped, gaps, changed_paths = large_binary_paths(
        repo, arguments, index, attr_source, object_directory,
        alternate_object_directory, git_directory)
    visible_paths = [path for path in changed_paths if path not in skipped]
    if not visible_paths:
        return b"", gaps
    diff_arguments = ["--submodule=short", *arguments]
    if not skipped:
        gaps.extend(_binary_only_coverage_gaps(
            repo, diff_arguments, skipped, index, attr_source, object_directory,
            alternate_object_directory, git_directory))
        result = run_git(
            repo, ["diff", *diff_arguments], index,
            attr_source=attr_source, object_directory=object_directory,
            alternate_object_directory=alternate_object_directory,
            git_directory=git_directory)
        return result.stdout, gaps
    output: List[bytes] = []
    for batch in diff_pathspec_batches(
            repo, visible_paths, arguments, index, attr_source,
            object_directory, alternate_object_directory, git_directory, skipped):
        exclusions = sorted({
            skipped_path for skipped_path in skipped
            if any(skipped_path.startswith(path + "/") for path in batch)
        })
        pathspecs = diff_pathspecs(batch, exclusions)
        gaps.extend(_binary_only_coverage_gaps(
            repo, diff_arguments, skipped, index, attr_source, object_directory,
            alternate_object_directory, git_directory, pathspecs))
        result = run_git(
            repo, ["diff", *diff_arguments, *pathspecs], index,
            attr_source=attr_source, object_directory=object_directory,
            alternate_object_directory=alternate_object_directory,
            git_directory=git_directory)
        output.append(result.stdout)
    return b"".join(output), gaps


def attribute_tree_from_index(repo: Path, index: Path,
                              object_directory: Path,
                              git_directory: Path) -> Optional[str]:
    result = run_git(
        repo, ["ls-files", "-s", "-z"], index, check=False,
        object_directory=object_directory, git_directory=git_directory)
    if result.returncode:
        return None

    attributes: Dict[str, Tuple[int, str]] = {}
    for record in result.stdout.split(b"\0"):
        metadata, separator, raw_path = record.partition(b"\t")
        if not separator:
            continue
        path = raw_path.decode("utf-8", "surrogateescape")
        if Path(path).name != ".gitattributes":
            continue
        fields = metadata.split()
        if len(fields) != 3:
            return None
        if fields[2] != b"0":
            return None
        try:
            mode = int(fields[0], 8)
            object_id = fields[1].decode("ascii")
        except (ValueError, UnicodeDecodeError):
            return None
        if mode not in (0o100644, 0o100755) or not re.fullmatch(
                r"[0-9a-f]{40,64}", object_id):
            return None
        attributes[path.rpartition("/")[0]] = (mode, object_id)

    directories = {""}
    for directory in attributes:
        while directory:
            directories.add(directory)
            directory = directory.rpartition("/")[0]

    children: Dict[str, List[str]] = {}
    for directory in directories:
        if directory:
            parent, _, name = directory.rpartition("/")
            children.setdefault(parent, []).append(name)

    tree_ids: Dict[str, str] = {}
    for directory in sorted(
            directories,
            key=lambda item: item.count("/") + (1 if item else 0),
            reverse=True):
        entries: List[Tuple[bytes, bytes]] = []
        if directory in attributes:
            mode, object_id = attributes[directory]
            entries.append((
                b".gitattributes",
                "{} blob {}\t.gitattributes\0".format(
                    format(mode, "o"), object_id).encode("ascii"),
            ))
        for name in children.get(directory, []):
            child_path = "{}/{}".format(directory, name) if directory else name
            entries.append((
                os.fsencode(name) + b"/",
                "040000 tree {}\t{}\0".format(
                    tree_ids[child_path], name).encode("utf-8", "surrogateescape"),
            ))
        entries.sort(key=lambda item: item[0])
        tree = run_git(
            repo, ["mktree", "-z", "--missing"], object_directory=object_directory,
            input_data=b"".join(entry for _, entry in entries), check=False)
        if tree.returncode:
            return None
        tree_id = tree.stdout.decode("ascii", "replace").strip()
        if not re.fullmatch(r"[0-9a-f]{40,64}", tree_id):
            return None
        tree_ids[directory] = tree_id
    return tree_ids.get("")


def normalization_gap(repo: Path, path: str, autocrlf: bytes, eol: bytes,
                      captured: bytes, index: Optional[Path],
                      object_directory: Optional[Path],
                      alternate_object_directory: Optional[Path],
                      git_directory: Optional[Path]) -> Optional[str]:
    attrs = run_git(
        repo, ["check-attr", "text", "eol", "--", path], index, check=False,
        object_directory=object_directory,
        alternate_object_directory=alternate_object_directory,
        git_directory=git_directory)
    if attrs.returncode:
        return "{}: attributes unavailable".format(path)
    text = attrs.stdout.decode("utf-8", "replace")
    values = text.splitlines()
    if any(not (line.endswith(": unspecified") or line.endswith(": unset"))
           for line in values):
        return "{}: non-default text/eol normalization is unassessed".format(path)
    if autocrlf in (b"true", b"input") and (autocrlf == b"true" or b"\r\n" in captured):
        return "{}: core.autocrlf normalization is unassessed".format(path)
    if eol not in (b"", b"native"):
        return "{}: core.eol normalization is unassessed".format(path)
    return None


def main(argv: Optional[Sequence[str]] = None) -> int:
    support_artifacts: List[Tuple[Path, Path]] = []
    try:
        return _capture_local_diff(argv, support_artifacts)
    finally:
        cleanup_capture_support(support_artifacts)


def _capture_local_diff(argv: Optional[Sequence[str]],
                        support_artifacts: List[Tuple[Path, Path]]) -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--repo", required=True)
    parser.add_argument("--expected-head", required=True)
    parser.add_argument("--base")
    parser.add_argument("--merge-base")
    parser.add_argument("--mode", required=True, choices=MODES)
    parser.add_argument("--artifact-dir", required=True)
    parser.add_argument("--output", required=True)
    args = parser.parse_args(argv)
    repo = Path(args.repo).resolve(strict=True)
    artifact = Path(args.artifact_dir)
    if not repo.is_dir():
        fail("--repo must be a directory")
    top = _git_path_stdout(
        run_git(repo, ["rev-parse", "--show-toplevel"]).stdout)
    if repo != Path(top).resolve(strict=True):
        fail("--repo must resolve to the Git worktree root")
    artifact = validate_artifact_dir(artifact, repo)
    output_name = Path(args.output).name
    if Path(args.output).parent not in (Path("."), Path("")):
        fail("--output must be a direct child name")
    if output_name == "capture-support":
        fail("--output conflicts with capture support artifact")
    head = oid(repo, "HEAD")
    expected_head = args.expected_head.lower()
    if not re.fullmatch(r"[0-9a-f]{40,64}", expected_head) or expected_head != head:
        fail("HEAD changed since confirmation; reconfirm the local capture")
    attr_source_supported = git_supports_attr_source(repo)
    has_base = args.base is not None
    has_merge_base = args.merge_base is not None
    if has_base != has_merge_base:
        fail("--base and --merge-base must be supplied together")
    requires_base = args.mode in ("all local content", "commits only", "staged only")
    if requires_base and not has_base:
        fail("--base and --merge-base are required for {}".format(args.mode))
    base: Optional[str] = None
    supplied_merge: Optional[str] = None
    if has_base:
        base = oid(repo, args.base)
        supplied_merge = args.merge_base.lower()
        if not re.fullmatch(r"[0-9a-f]{40,64}", supplied_merge):
            fail("--merge-base must be an object id")
        actual_merge = run_git(repo, ["merge-base", base, head]).stdout.decode().strip()
        if actual_merge != supplied_merge:
            fail("--merge-base does not match git merge-base")
        if run_git(repo, ["merge-base", "--is-ancestor", supplied_merge, head],
                   check=False).returncode != 0:
            fail("--merge-base is not an ancestor of HEAD")
    pinned_head = write_exclusive(artifact, "pinned-head", (head + "\n").encode())
    pinned_index: Optional[Path] = None
    source_index_sha256: Optional[str] = None
    pinned_index_tree: Optional[str] = None
    capture_support_directory: Optional[Path] = None
    capture_object_directory: Optional[Path] = None
    index_git_directory: Optional[Path] = None
    repository_object_directory: Optional[Path] = None
    if args.mode != "commits only":
        pinned_index = write_exclusive(artifact, "pinned-index", b"")
        source_index_text = _git_path_stdout(
            run_git(repo, ["rev-parse", "--git-path", "index"]).stdout)
        source_index = Path(source_index_text)
        if not source_index.is_absolute():
            source_index = repo / source_index
        try:
            with source_index.open("rb") as source, pinned_index.open("ab") as target:
                while True:
                    chunk = source.read(1024 * 1024)
                    if not chunk:
                        break
                    target.write(chunk)
        except OSError as exc:
            fail("unable to pin the Git index: {}".format(exc))
        source_index_sha256 = sha256(pinned_index)
        if oid(repo, "HEAD") != head:
            fail("HEAD changed while pinning the index")
    capture_support_directory = artifact / "capture-support"
    try:
        capture_support_directory.mkdir(mode=0o700)
    except OSError as exc:
        fail("unable to create capture support directory: {}".format(exc))
    capture_support_directory = capture_support_directory.resolve(strict=True)
    support_artifacts.append((artifact, capture_support_directory))
    capture_object_directory = capture_support_directory / "objects"
    capture_object_directory.mkdir(mode=0o700)
    capture_object_directory = capture_object_directory.resolve(strict=True)
    object_path_text = _git_path_stdout(run_git(
        repo, ["rev-parse", "--git-path", "objects"]).stdout)
    repository_object_directory = Path(object_path_text)
    if not repository_object_directory.is_absolute():
        repository_object_directory = repo / repository_object_directory
    repository_object_directory = repository_object_directory.resolve(strict=True)
    index_git_directory = create_isolated_index_git_directory(
        repo, capture_support_directory, include_index_metadata=pinned_index is not None)
    if pinned_index is not None:
        flattened_index = run_git(
            repo, ["update-index", "--no-split-index"], pinned_index, check=False,
            object_directory=capture_object_directory,
            alternate_object_directory=repository_object_directory,
            git_directory=index_git_directory)
        if flattened_index.returncode:
            fail("unable to normalize the pinned index")
        try:
            os.chmod(pinned_index, 0o600)
        except OSError as exc:
            fail("unable to protect normalized pinned index: {}".format(exc))
    if attr_source_supported and pinned_index is not None:
        pinned_index_tree = attribute_tree_from_index(
            repo, pinned_index, capture_object_directory, index_git_directory)
    output_path = artifact / output_name
    if output_path in (pinned_head, pinned_index, capture_support_directory):
        fail("output conflicts with capture support artifact")

    gaps: List[str] = []
    if not attr_source_supported:
        gaps.append(
            "Git does not support GIT_ATTR_SOURCE; committed and staged diff attributes are unassessed")
    elif pinned_index is not None and pinned_index_tree is None:
        gaps.append("pinned index attributes are unassessed; staged diffs use captured HEAD attributes")
    manifest: List[Dict[str, object]] = []
    untracked: List[str] = []
    sections: List[bytes] = []
    sections.append(b"PERSONAL-REVIEW LOCAL CAPTURE: layered state diffs; do not apply as one patch\n")
    if args.mode == "all local content":
        committed_diff, committed_gaps = reviewed_diff(
            repo, ["--no-color", "--no-ext-diff", "--no-textconv",
                   "--src-prefix=a/", "--dst-prefix=b/", supplied_merge, head],
            None, head if attr_source_supported else None, capture_object_directory,
            repository_object_directory, index_git_directory)
        staged_diff, staged_gaps = reviewed_diff(
            repo, ["--cached", "--no-color", "--no-ext-diff", "--no-textconv",
                   "--src-prefix=a/", "--dst-prefix=b/", head],
            pinned_index,
            (pinned_index_tree or head) if attr_source_supported else None,
            capture_object_directory, repository_object_directory,
            index_git_directory)
        gaps.extend(committed_gaps)
        gaps.extend(staged_gaps)
        sections.extend([
            b"BEGIN LAYER: committed merge-base-to-HEAD\n",
            committed_diff,
            b"END LAYER: committed merge-base-to-HEAD\n",
            b"BEGIN LAYER: staged HEAD-to-index\n",
            staged_diff,
            b"END LAYER: staged HEAD-to-index\n",
        ])
    elif args.mode == "local changes only":
        staged_diff, staged_gaps = reviewed_diff(
            repo, ["--cached", "--no-color", "--no-ext-diff", "--no-textconv",
                   "--src-prefix=a/", "--dst-prefix=b/", head],
            pinned_index,
            (pinned_index_tree or head) if attr_source_supported else None,
            capture_object_directory, repository_object_directory,
            index_git_directory)
        gaps.extend(staged_gaps)
        sections.extend([
            b"BEGIN LAYER: staged HEAD-to-index\n",
            staged_diff,
            b"END LAYER: staged HEAD-to-index\n",
        ])
    elif args.mode == "commits only":
        committed_diff, committed_gaps = reviewed_diff(
            repo, ["--no-color", "--no-ext-diff", "--no-textconv",
                   "--src-prefix=a/", "--dst-prefix=b/", supplied_merge, head],
            None, head if attr_source_supported else None, capture_object_directory,
            repository_object_directory, index_git_directory)
        gaps.extend(committed_gaps)
        sections.extend([
            b"BEGIN LAYER: committed merge-base-to-HEAD\n",
            committed_diff,
            b"END LAYER: committed merge-base-to-HEAD\n",
        ])
    else:
        staged_diff, staged_gaps = reviewed_diff(
            repo, ["--cached", "--no-color", "--no-ext-diff", "--no-textconv",
                   "--src-prefix=a/", "--dst-prefix=b/", supplied_merge],
            pinned_index,
            (pinned_index_tree or head) if attr_source_supported else None,
            capture_object_directory, repository_object_directory,
            index_git_directory)
        gaps.extend(staged_gaps)
        sections.extend([
            b"BEGIN LAYER: committed merge-base-to-index\n",
            staged_diff,
            b"END LAYER: committed merge-base-to-index\n",
        ])

    if args.mode in ("all local content", "local changes only"):
        assert pinned_index is not None
        sections.append(b"BEGIN LAYER: unstaged index-to-worktree\n")
        filemode_enabled = git_filemode_enabled(repo)
        autocrlf = run_git(
            repo, ["config", "--get", "core.autocrlf"], check=False,
            git_directory=index_git_directory).stdout.strip().lower()
        eol = run_git(
            repo, ["config", "--get", "core.eol"], check=False,
            git_directory=index_git_directory).stdout.strip().lower()
        changed = parse_paths(run_git(repo, ["diff-files", "--name-only", "-z"],
                                      pinned_index,
                                      git_directory=index_git_directory).stdout)
        unmerged = {
            entry.split("\t", 1)[1]
            for entry in parse_paths(run_git(repo, ["ls-files", "-u", "-z"],
                                             pinned_index,
                                             git_directory=index_git_directory).stdout)
            if "\t" in entry
        }
        diff_counter = 0
        for path in sorted(set(changed)):
            if path in unmerged:
                gaps.append("{}: unmerged index entries are unassessed".format(path))
                continue
            indexed_entry = index_entry(
                repo, pinned_index, path, index_git_directory)
            indexed_mode = indexed_entry[0] if indexed_entry else None
            indexed_size = (
                object_size(repo, indexed_entry[1])
                if indexed_entry and indexed_mode != 0o160000 else None
            )
            if indexed_mode == 0o160000:
                captured, gap, captured_mode = read_worktree(
                    repo, path, index_git_directory, index=pinned_index,
                    object_directory=capture_object_directory,
                    alternate_object_directory=repository_object_directory)
                gitlink_oids = [indexed_entry[1]]
                if gap == "worktree directory":
                    worktree_oid = worktree_commit_oid(repo, path)
                    if worktree_oid and worktree_oid not in gitlink_oids:
                        gitlink_oids.append(worktree_oid)
                oid_detail = ", ".join(gitlink_oids)
                gaps.append(
                    "{}: submodule gitlink content is unassessed (OID: {})".format(
                        path, oid_detail))
                if captured is None:
                    if gap not in ("missing worktree file", "worktree directory"):
                        gaps.append("{}: {}".format(path, gap))
                    continue
                manifest.append({"path": path, "sha256": hashlib.sha256(captured).hexdigest(),
                                 "bytes": len(captured)})
                captured_path = write_exclusive(
                    artifact, "captured-{}".format(len(manifest)), captured, 0o600)
                manifest[-1]["captured_path"] = str(captured_path.resolve())
                gap_detail = normalization_gap(
                    repo, path, autocrlf, eol, captured, pinned_index,
                    capture_object_directory, repository_object_directory,
                    index_git_directory)
                if gap_detail:
                    gaps.append(gap_detail)
                diff_counter += 1
                section = diff_no_index(
                    repo, artifact, path, None, captured, "unstaged",
                    diff_counter, None, captured_mode, captured_path)
                sections.append(section)
                _record_binary_only_gap(
                    repo, path, section, pinned_index, capture_object_directory,
                    repository_object_directory, index_git_directory, gaps)
                continue
            if indexed_mode == 0o120000:
                captured, gap, captured_mode = read_worktree(
                    repo, path, index_git_directory, index=pinned_index,
                    object_directory=capture_object_directory,
                    alternate_object_directory=repository_object_directory)
                gaps.append("{}: indexed symlink change is unassessed".format(path))
                if captured is None:
                    if gap not in ("missing worktree file", "symlink or special file"):
                        gaps.append("{}: {}".format(path, gap))
                    continue
                manifest.append({"path": path, "sha256": hashlib.sha256(captured).hexdigest(),
                                 "bytes": len(captured)})
                captured_path = write_exclusive(
                    artifact, "captured-{}".format(len(manifest)), captured, 0o600)
                manifest[-1]["captured_path"] = str(captured_path.resolve())
                gap_detail = normalization_gap(
                    repo, path, autocrlf, eol, captured, pinned_index,
                    capture_object_directory, repository_object_directory,
                    index_git_directory)
                if gap_detail:
                    gaps.append(gap_detail)
                diff_counter += 1
                section = diff_no_index(
                    repo, artifact, path, None, captured, "unstaged",
                    diff_counter, None, captured_mode, captured_path)
                sections.append(section)
                _record_binary_only_gap(
                    repo, path, section, pinned_index, capture_object_directory,
                    repository_object_directory, index_git_directory, gaps)
                continue
            captured, gap, captured_mode = read_worktree(
                repo, path, index_git_directory, index=pinned_index,
                object_directory=capture_object_directory,
                alternate_object_directory=repository_object_directory)
            if captured is None:
                if gap == "worktree directory":
                    worktree_oid = worktree_commit_oid(repo, path)
                    detail = "worktree directory content is unassessed"
                    if worktree_oid:
                        detail += " (HEAD OID: {})".format(worktree_oid)
                    gaps.append("{}: {}".format(path, detail))
                if gap in ("missing worktree file", "worktree directory"):
                    if indexed_size is None:
                        gaps.append("{}: indexed blob size unavailable; deletion diff omitted".format(path))
                        continue
                    if indexed_size > MAX_BINARY_CAPTURE_BYTES:
                        gaps.append("{}: large indexed blob skipped (> 1 MiB)".format(path))
                        continue
                    indexed = index_bytes(
                        repo, indexed_entry[1], capture_object_directory,
                        repository_object_directory, index_git_directory)
                    if indexed is None:
                        gaps.append(
                            "{}: indexed blob could not be read; deletion diff omitted".format(
                                path))
                else:
                    indexed = None
                if indexed is not None:
                    diff_counter += 1
                    section = diff_no_index(
                        repo, artifact, path, indexed, None, "unstaged",
                        diff_counter, indexed_mode, None)
                    sections.append(section)
                    _record_binary_only_gap(
                        repo, path, section, pinned_index, capture_object_directory,
                        repository_object_directory, index_git_directory, gaps)
                    manifest.append({"path": path, "deleted": True})
                    continue
                if gap != "worktree directory":
                    gaps.append("{}: {}".format(path, gap))
                continue
            skip_indexed = indexed_size is None or indexed_size > MAX_BINARY_CAPTURE_BYTES
            if skip_indexed:
                reason = (
                    "indexed blob size unavailable; index-to-worktree diff omitted"
                    if indexed_size is None else
                    "large indexed blob skipped (> 1 MiB)"
                )
                gaps.append("{}: {}".format(path, reason))
                indexed = None
            else:
                indexed = index_bytes(
                    repo, indexed_entry[1], capture_object_directory,
                    repository_object_directory, index_git_directory)
                if indexed is None:
                    gaps.append(
                        "{}: indexed blob could not be read; index-to-worktree diff omitted".format(
                            path))
                    skip_indexed = True
            manifest.append({"path": path, "sha256": hashlib.sha256(captured).hexdigest(),
                             "bytes": len(captured)})
            captured_path = write_exclusive(
                artifact, "captured-{}".format(len(manifest)), captured, 0o600)
            manifest[-1]["captured_path"] = str(captured_path.resolve())
            gap_detail = normalization_gap(
                repo, path, autocrlf, eol, captured, pinned_index,
                capture_object_directory, repository_object_directory,
                index_git_directory)
            if gap_detail:
                gaps.append(gap_detail)
            effective_captured_mode = captured_mode
            if not filemode_enabled and indexed_mode is not None:
                effective_captured_mode = indexed_mode
            norm_indexed = normalized_file_mode(indexed_mode)
            norm_captured = normalized_file_mode(effective_captured_mode)
            mode_changed = (norm_indexed is not None and norm_captured is not None
                            and norm_indexed != norm_captured)
            if skip_indexed and mode_changed:
                sections.append(mode_only_diff_header(
                    path, indexed_mode, effective_captured_mode))
            elif not skip_indexed and (indexed != captured or mode_changed):
                diff_counter += 1
                section = diff_no_index(
                    repo, artifact, path, indexed, captured, "unstaged",
                    diff_counter, indexed_mode, effective_captured_mode,
                    captured_path)
                sections.append(section)
                _record_binary_only_gap(
                    repo, path, section, pinned_index, capture_object_directory,
                    repository_object_directory, index_git_directory, gaps)
        sections.append(b"END LAYER: unstaged index-to-worktree\n")
        sections.append(b"BEGIN LAYER: non-ignored untracked files\n")
        for path in parse_paths(run_git(
                repo, ["ls-files", "--others", "--exclude-standard", "-z"],
                pinned_index, git_directory=index_git_directory).stdout):
            untracked.append(path)
            captured, gap, captured_mode = read_worktree(
                repo, path, index_git_directory, index=pinned_index,
                object_directory=capture_object_directory,
                alternate_object_directory=repository_object_directory)
            if captured is None:
                gaps.append("{}: {}".format(path, gap))
                continue
            manifest.append({"path": path, "sha256": hashlib.sha256(captured).hexdigest(),
                             "bytes": len(captured), "untracked": True})
            captured_path = write_exclusive(
                artifact, "captured-{}".format(len(manifest)), captured, 0o600)
            manifest[-1]["captured_path"] = str(captured_path.resolve())
            diff_counter += 1
            section = diff_no_index(
                repo, artifact, path, None, captured, "untracked",
                diff_counter, None, captured_mode, captured_path)
            sections.append(section)
            _record_binary_only_gap(
                repo, path, section, pinned_index, capture_object_directory,
                repository_object_directory, index_git_directory, gaps)
        sections.append(b"END LAYER: non-ignored untracked files\n")

    output_data = b"".join(sections)
    output_file = write_exclusive(artifact, output_name, output_data)
    deduplicated_gaps = list(dict.fromkeys(gaps))
    metadata = {
        "snapshot": {"repo_root": str(repo), "base": base, "head": head,
                     "merge_base": supplied_merge, "mode": args.mode},
        "output": {"path": str(output_file), "sha256": hashlib.sha256(output_data).hexdigest(),
                   "newline_count": output_data.count(b"\n")},
        "pinned_index": ({"path": str(pinned_index), "sha256": sha256(pinned_index),
                          "source_sha256": source_index_sha256}
                         if pinned_index is not None else None),
        "pinned_head": {"path": str(pinned_head), "oid": head},
        "layers": {
            "all local content": [
                "committed merge-base-to-HEAD", "staged HEAD-to-index",
                "unstaged index-to-worktree", "non-ignored untracked files"],
            "local changes only": [
                "staged HEAD-to-index", "unstaged index-to-worktree",
                "non-ignored untracked files"],
            "commits only": ["committed merge-base-to-HEAD"],
            "staged only": ["committed merge-base-to-index"],
        }[args.mode],
        "captured_worktree": manifest,
        "untracked": untracked,
        "coverage_gaps": deduplicated_gaps,
    }
    print(json.dumps(metadata, sort_keys=True))
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except CaptureError as exc:
        print("capture_local_diff.py: {}".format(exc), file=sys.stderr)
        raise SystemExit(1)
