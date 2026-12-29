#!/usr/bin/env python3
"""Register the public Superlogical endpoint without managing credentials."""

import json
import os
from pathlib import Path
import shutil
import stat
import subprocess
import sys
import tempfile


NAME = "superlogical"
URL = "https://www.superlogical.com/rex/community-mcp"


def _validate_config_home(config_home: Path) -> None:
    uid = os.getuid()
    if config_home.is_symlink():
        raise ValueError("refusing a symlink Copilot MCP config directory")
    current = Path(config_home.anchor)
    for component in (None, *config_home.parent.parts[1:]):
        if component is not None:
            current /= component
        if not os.path.lexists(current):
            break
        info = os.lstat(current)
        if stat.S_ISLNK(info.st_mode) or not stat.S_ISDIR(info.st_mode):
            raise ValueError("Copilot's MCP config parent directory is unsafe")
        if info.st_uid not in (0, uid):
            raise ValueError("Copilot's MCP config parent directory has unsafe ownership")
        if (info.st_mode & 0o022) and not (info.st_uid == 0 and bool(info.st_mode & stat.S_ISVTX)):
            raise ValueError("Copilot's MCP config parent directory is writable by others")
    if os.path.lexists(config_home):
        flags = os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | getattr(os, "O_NOFOLLOW", 0)
        try:
            fd = os.open(config_home, flags)
        except OSError as error:
            raise ValueError("Copilot's MCP config path is not a private directory") from error
        try:
            info = os.fstat(fd)
        finally:
            os.close(fd)
        if not stat.S_ISDIR(info.st_mode) or info.st_uid != uid or (info.st_mode & 0o022):
            raise ValueError("Copilot's MCP config directory has unsafe ownership or mode")


def _probe_copilot(copilot_path: str) -> bool:
    probe = subprocess.run(
        [copilot_path, "--version"],
        cwd="/tmp",
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        timeout=20,
    )
    if probe.returncode == 127:
        return False
    if probe.returncode != 0:
        raise ValueError("Copilot CLI failed its availability check; check its installation")
    return True


def configure():
    copilot = shutil.which("copilot")
    if copilot is None or not _probe_copilot(os.path.abspath(copilot)):
        print("Skipping Superlogical MCP: install Copilot CLI and rerun the rex role.", file=sys.stderr)
        return 0

    raw_home = Path(os.environ.get("COPILOT_HOME") or Path.home() / ".copilot").expanduser()
    config_home = Path(os.path.abspath(raw_home))
    _validate_config_home(config_home)
    resolved_home = config_home.resolve()
    config = config_home / "mcp-config.json"
    if any(
        directory.name == ".git" or (directory / ".git").exists()
        for directory in (resolved_home, *resolved_home.parents)
    ):
        raise ValueError("Copilot's MCP config directory must be outside Git")
    if os.path.lexists(config):
        info = os.lstat(config)
        if (
            stat.S_ISLNK(info.st_mode)
            or not stat.S_ISREG(info.st_mode)
            or info.st_nlink != 1
            or info.st_uid != os.getuid()
            or (info.st_mode & 0o022)
        ):
            raise ValueError("refusing a symlink, hardlink, or unsafe Copilot MCP config")

    # Use a scratch cwd so a workspace MCP server cannot shadow the user entry.
    with tempfile.TemporaryDirectory(prefix="rex-mcp-", dir="/tmp") as directory:
        def run(*args):
            return subprocess.run(
                [os.path.abspath(copilot), "mcp", *args],
                cwd=directory,
                env={**os.environ, "COPILOT_HOME": str(config_home)},
                stdin=subprocess.DEVNULL,
                stdout=subprocess.PIPE,
                stderr=subprocess.DEVNULL,
                text=True,
                timeout=20,
            )

        current = run("get", NAME, "--json")
        if current.returncode == 0:
            entry = json.loads(current.stdout)[NAME]
            if entry.get("source") != "user":
                raise ValueError("Superlogical MCP is defined outside user configuration; leaving it unchanged")
            if entry.get("type", "http") != "http" or entry.get("url") != URL:
                raise ValueError("the existing Superlogical MCP entry differs; leaving it unchanged")
            print("Superlogical MCP is already configured; leaving it unchanged.")
            return 0

        # Copilot itself rejects duplicate names and unreadable configuration.
        added = run("add", "--transport", "http", NAME, URL)
        if added.returncode != 0:
            raise ValueError("Copilot could not add Superlogical MCP; check its user configuration")
        print("Added Superlogical MCP to Copilot CLI; Discord sign-in is separate.")
        return 0


if __name__ == "__main__":
    try:
        sys.exit(configure())
    except (OSError, subprocess.TimeoutExpired, KeyError, TypeError, AttributeError, RuntimeError, json.JSONDecodeError):
        sys.exit("Unable to configure Superlogical MCP; check Copilot's user configuration before retrying.")
    except ValueError as error:
        sys.exit(str(error))
