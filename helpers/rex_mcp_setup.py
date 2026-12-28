#!/usr/bin/env python3
"""Register the public Superlogical endpoint without managing credentials."""

import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile


NAME = "superlogical"
URL = "https://www.superlogical.com/rex/community-mcp"


def configure():
    copilot = shutil.which("copilot")
    if copilot is None:
        print("Skipping Superlogical MCP: install Copilot CLI and rerun the rex role.", file=sys.stderr)
        return 0

    config_home = Path(os.environ.get("COPILOT_HOME") or Path.home() / ".copilot").resolve()
    config = config_home / "mcp-config.json"
    if any(
        directory.name == ".git" or (directory / ".git").exists()
        for directory in (config_home, *config_home.parents)
    ):
        raise ValueError("Copilot's MCP config directory must be outside Git")
    if config.is_symlink() or (config.exists() and (not config.is_file() or config.stat().st_nlink != 1)):
        raise ValueError("refusing a symlink, hardlink, or non-regular Copilot MCP config")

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
