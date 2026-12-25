"""Shared safety and target helpers for personal-review PR scripts."""

from __future__ import annotations

import os
import re
import stat
import subprocess
from pathlib import Path
from typing import Any, Dict, List, Optional, Sequence, Tuple
from urllib.parse import urlparse


class TargetError(Exception):
    pass


def fail(message: str) -> "None":
    raise TargetError(message)


def parse_worktree_roots(output: bytes) -> List[Path]:
    if not output or not output.endswith(b"\0"):
        raise ValueError("truncated Git worktree list")
    roots: List[Path] = []
    stanza_start = True
    for record in output.split(b"\0"):
        if not record:
            stanza_start = True
            continue
        if stanza_start:
            if not record.startswith(b"worktree ") or not record[9:]:
                raise ValueError("malformed Git worktree list")
            roots.append(Path(record[9:].decode("utf-8", "surrogateescape"))
                         .resolve(strict=False))
            stanza_start = False
            continue
        if record.startswith(b"worktree "):
            raise ValueError("malformed Git worktree list")
    if not roots:
        raise ValueError("Git worktree list returned no worktree roots")
    return roots


def quote_git_path(path: str) -> str:
    raw = os.fsencode(path)
    if not any(byte < 0x20 or byte >= 0x7F or byte in (0x22, 0x5C)
               for byte in raw):
        return raw.decode("ascii")
    escapes = {
        0x07: r"\a",
        0x08: r"\b",
        0x09: r"\t",
        0x0A: r"\n",
        0x0B: r"\v",
        0x0C: r"\f",
        0x0D: r"\r",
        0x22: r"\"",
        0x5C: r"\\",
    }
    quoted = []
    for byte in raw:
        if byte in escapes:
            quoted.append(escapes[byte])
        elif byte < 0x20 or byte >= 0x7F:
            quoted.append("\\{:03o}".format(byte))
        else:
            quoted.append(chr(byte))
    return '"' + "".join(quoted) + '"'


def resolve_target(args: Any) -> Tuple[str, str, str, int]:
    explicit = (args.host, args.owner, args.repo, args.number)
    if args.pr_url:
        if any(value is not None for value in explicit):
            fail("--pr-url cannot be combined with explicit target operands")
        parsed = urlparse(args.pr_url)
        try:
            port = parsed.port
        except ValueError:
            fail("invalid pull request URL")
        if (parsed.username is not None or parsed.password is not None
                or "@" in parsed.netloc or ":" in parsed.netloc or port is not None):
            fail("invalid pull request URL")
        parts = parsed.path.strip("/").split("/")
        if (parsed.scheme != "https" or parsed.query or parsed.fragment
                or not parsed.hostname or len(parts) != 4 or parts[2] != "pull"
                or not re.fullmatch(r"[1-9][0-9]*", parts[3])):
            fail("invalid pull request URL")
        host, owner, repo, number = parsed.hostname, parts[0], parts[1], int(parts[3])
    else:
        if not all((args.host, args.owner, args.repo, args.number is not None)):
            fail("provide --pr-url or --host, --owner, --repo, and --number")
        host, owner, repo, number = args.host, args.owner, args.repo, args.number
    if not re.fullmatch(r"[A-Za-z0-9_.-]+", host or ""):
        fail("invalid host")
    if not re.fullmatch(r"[A-Za-z0-9_.-]+", owner or "") or not re.fullmatch(
            r"[A-Za-z0-9_.-]+", repo or ""):
        fail("invalid repository")
    if not isinstance(number, int) or number <= 0:
        fail("pull request number must be positive")
    return host, owner, repo, number


def validate_artifact_dir(path: Path, repo: Optional[Path] = None) -> Path:
    if path.is_symlink() or not path.is_dir():
        fail("artifact directory must be an existing real directory")
    try:
        resolved = path.resolve(strict=True)
        st = resolved.stat()
    except OSError as exc:
        fail("cannot validate artifact directory: {}".format(exc))
    if st.st_uid != os.getuid() or stat.S_IMODE(st.st_mode) != 0o700:
        fail("artifact directory must be user-owned and mode 0700")
    if repo is not None:
        try:
            root = repo.resolve(strict=True)
            env = {
                key: value for key, value in os.environ.items()
                if key in ("HOME", "PATH", "LANG", "LC_ALL", "LC_CTYPE",
                           "GIT_CONFIG_GLOBAL", "GIT_CONFIG_NOSYSTEM",
                           "GIT_EXCLUDES_FILE", "XDG_CONFIG_HOME")
            }
            env.update({
                "GIT_NO_LAZY_FETCH": "1",
                "GIT_OPTIONAL_LOCKS": "0",
                "GIT_NO_REPLACE_OBJECTS": "1",
                "GIT_CONFIG_NOSYSTEM": "1",
            })
            result = subprocess.run(
                ["git", "-c", "core.fsmonitor=false", "-C", str(root),
                 "worktree", "list", "--porcelain", "-z"],
                env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            if result.returncode:
                detail = result.stderr.decode("utf-8", "replace").strip()
                fail("unable to enumerate Git worktrees: {}".format(detail))
            try:
                roots = [root, *parse_worktree_roots(result.stdout)]
            except ValueError as exc:
                fail("unable to parse Git worktrees: {}".format(exc))
            if any(resolved == candidate or candidate in resolved.parents
                   for candidate in roots):
                fail("artifact directory must be outside repository and worktrees")
        except OSError as exc:
            fail("cannot validate repository: {}".format(exc))
    return resolved


def exclusive_write(directory: Path, name: str, data: bytes) -> Path:
    if Path(name).name != name or name in (".", ".."):
        fail("--output must be a direct child filename")
    path = directory / name
    flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0)
    try:
        fd = os.open(path, flags, 0o600)
    except FileExistsError:
        fail("artifact output already exists: {}".format(path))
    except OSError as exc:
        fail("cannot create artifact output: {}".format(exc))
    try:
        os.fchmod(fd, 0o600)
        view = memoryview(data)
        while view:
            count = os.write(fd, view)
            view = view[count:]
    finally:
        os.close(fd)
    return path


def clean_env() -> Dict[str, str]:
    return {key: value for key, value in os.environ.items()
            if key not in ("GH_HOST", "GH_REPO")}


def gh_call(gh: str, host: str, args: Sequence[str], *, json_output: bool = True,
            timeout: float = 60) -> Any:
    try:
        result = subprocess.run([gh, "api", "--hostname", host, *args], env=clean_env(),
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                timeout=timeout)
    except subprocess.TimeoutExpired:
        fail("gh api timed out after {} seconds".format(timeout))
    if result.returncode:
        detail = result.stderr.decode("utf-8", "replace").strip()
        fail("gh api failed (status {}): {}".format(result.returncode, detail))
    if not json_output:
        return result.stdout
    import json
    try:
        return json.loads(result.stdout.decode("utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError) as exc:
        fail("gh returned malformed JSON: {}".format(exc))
