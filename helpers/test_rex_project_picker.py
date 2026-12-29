#!/usr/bin/env python3
"""Deterministic black-box regressions for the rex-project picker."""

from __future__ import annotations

import hashlib
import importlib.machinery
import importlib.util
import json
import os
import pty
import select
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock


ROOT = Path(__file__).resolve().parents[1]
PICKER = ROOT / "home_files" / "bin" / "rex-project"
LAUNCH_SESSION = "session:00000000-0000-0000-0000-000000000001"
WINDOWS_CLIENT = "client:00000000-0000-0000-0000-00000000000a"


# Emulates Rex CLI v1.0.1 (api_revision 31) control API schemas verified against
# `rex --autostart=false whoami --json` and `rex --autostart=false api call help.all -`.
FAKE_REX = r"""#!/usr/bin/env python3
import fcntl
import json
import os
import sys
from pathlib import Path

state_path = Path(os.environ["FAKE_REX_STATE"])
calls_path = Path(os.environ["FAKE_REX_CALLS"])
state_path.parent.mkdir(parents=True, exist_ok=True)

def locked_state():
    handle = state_path.open("a+", encoding="utf-8")
    fcntl.flock(handle.fileno(), fcntl.LOCK_EX)
    handle.seek(0)
    try:
        state = json.load(handle)
    except (json.JSONDecodeError, FileNotFoundError):
        state = {"sessions": [], "clients": [], "next_id": 1}
    return handle, state

def save(handle, state):
    handle.seek(0)
    handle.truncate()
    json.dump(state, handle)
    handle.flush()
    os.fsync(handle.fileno())

def record(args, stdin):
    with calls_path.open("a", encoding="utf-8") as handle:
        handle.write(json.dumps({"args": args, "stdin": stdin}) + "\n")

args = sys.argv[1:]
stdin = sys.stdin.read()
record(args, stdin)
if args == ["--autostart=false", "whoami", "--json"] and not stdin:
    print(json.dumps({
        "endpoint": "unix:///rex-test.sock",
        "host_id": "host-test",
        "account": "account-test",
        "api_revision": 31,
        "session_id": "session:00000000-0000-0000-0000-000000000001",
        "window_id": "window:00000000-0000-0000-0000-000000000001",
        "block_id": "block:00000000-0000-0000-0000-000000000001",
    }))
    raise SystemExit(0)

if (
    args[:5] != ["--autostart=false", "--server", "unix:///rex-test.sock", "--timeout", "10s"]
    or len(args) != 9
    or args[5:7] != ["api", "call"]
    or args[-1] != "-"
):
    raise SystemExit(f"unexpected Rex command: {args!r}")
method = args[7]
request = json.loads(stdin)
assert isinstance(request, dict)
handle, state = locked_state()
try:
    if method == "client.perform":
        if (
            set(request) != {"client_id", "action", "args", "origin", "timeout_ms"}
            or request.get("action") != "session.select"
            or request.get("origin") != "cli"
            or not any(client["client_id"] == request["client_id"] for client in state["clients"])
            or request.get("args") not in [
                {"session_id": session["session_id"]} for session in state["sessions"]
            ]
        ):
            raise SystemExit("invalid session.select request")
        if os.environ.get("FAKE_REX_FOCUS_MODE") == "refused":
            print("remote control refused", file=sys.stderr)
            raise SystemExit(13)
        state.setdefault("focus_calls", []).append(request)
        save(handle, state)
        print(json.dumps({"performed_by": request["client_id"]}))
    elif method == "session.create":
        assert set(request) == {"label", "initial_windows"}
        assert request["label"]
        window, = request["initial_windows"]
        assert set(window) == {"layout", "window_label"}
        assert set(window["layout"]) == {"block"}
        block = window["layout"]["block"]
        assert set(block) == {"flavor", "options"}
        assert block["flavor"] == "com.superlogical.terminal.shell"
        assert set(block["options"]) == {"cwd"}
        cwd = block["options"]["cwd"]
        assert Path(cwd).is_absolute()
        if os.environ.get("FAKE_REX_CREATE_MODE") == "timeout":
            save(handle, state)
            raise SystemExit(124)
        if os.environ.get("FAKE_REX_CREATE_MODE") == "block":
            import time
            save(handle, state)
            fcntl.flock(handle.fileno(), fcntl.LOCK_UN)
            marker = os.environ.get("FAKE_REX_BLOCK_READY")
            if marker:
                Path(marker).write_text("ready", encoding="utf-8")
            time.sleep(30)
            raise SystemExit(124)
        serial = state.get("next_id", 1)
        session_id = "session:00000000-0000-0000-0000-%012d" % serial
        state["next_id"] = state.get("next_id", 1) + 1
        session = {
            "session_id": session_id,
            "label": request["label"],
            "initial_windows": [{
                "window_id": "window:00000000-0000-0000-0000-%012d" % serial,
                "block_ids": ["block:00000000-0000-0000-0000-%012d" % serial],
                "revision": 1,
            }],
            "windows": [{
                "id": "window:00000000-0000-0000-0000-%012d" % serial,
                "blocks": [{
                    "id": "block:00000000-0000-0000-0000-%012d" % serial,
                    "cwd": cwd,
                }],
                "focused": True,
            }],
            "active_window_id": "window:00000000-0000-0000-0000-%012d" % serial,
        }
        state.setdefault("sessions", []).append(session)
        save(handle, state)
        print(json.dumps({
            "session_id": session_id,
            "initial_windows": session["initial_windows"],
        }))
    elif method == "session.list":
        assert request == {}
        if os.environ.get("FAKE_REX_LIST_MODE") == "malformed":
            print("{}")
            raise SystemExit(0)
        if os.environ.get("FAKE_REX_LIST_MODE") == "oversized":
            print('{"sessions":[],"pad":"' + ("x" * (1024 * 1024 + 64)) + '"}')
            raise SystemExit(0)
        print(json.dumps({
            "sessions": [
                {"session_id": item["session_id"], "label": item["label"]}
                for item in state.get("sessions", [])
            ]
        }))
    elif method == "client.list":
        assert set(request) <= {"kinds", "session_id"}
        print(json.dumps({"clients": [
            client for client in state["clients"]
            if ("kinds" not in request or client["info"]["kind"] in request["kinds"])
            and ("session_id" not in request or request["session_id"] in client["session_ids"])
        ]}))
    elif method == "client.inspect":
        assert set(request) == {"client_id"}
        client = next(item for item in state["clients"] if item["client_id"] == request["client_id"])
        print(json.dumps({
            "client": client,
            "actions": state.get("actions", [{
                "name": "session.select",
                "args": {
                    "type": "object",
                    "properties": {"session_id": {"type": "string"}, "window_id": {"type": "string"}},
                    "required": ["session_id"],
                },
            }]),
        }))
    elif method == "block_creator.list":
        assert request == {}
        print(json.dumps({
            "creators": [{
                "name": "com.superlogical.terminal",
                "flavors": [{
                    "flavor": "com.superlogical.terminal.shell",
                    "options_schema": {
                        "properties": {"cwd": {"type": "string"}}
                    },
                }],
            }]
        }))
    else:
        raise SystemExit(f"unsupported fake Rex method: {method}")
finally:
    fcntl.flock(handle.fileno(), fcntl.LOCK_UN)
    handle.close()
"""


def git(*args: str, cwd: Path) -> str:
    env = {key: value for key, value in os.environ.items() if not key.startswith("GIT_")}
    env["GIT_TERMINAL_PROMPT"] = "0"
    result = subprocess.run(
        ["git", *args],
        cwd=cwd,
        env=env,
        check=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    return result.stdout.strip()


class RexFixture:
    def __init__(self) -> None:
        self.directory = Path(tempfile.mkdtemp(prefix=".rex-picker-", dir=Path.home()))
        self.home = self.directory / "home"
        self.project_root = self.home / "projects"
        self.outside = self.directory / "outside"
        self.bin = self.directory / "bin"
        self.state = self.directory / "rex-state.json"
        self.calls = self.directory / "rex-calls.jsonl"
        self.home.mkdir()
        self.project_root.mkdir(parents=True)
        self.outside.mkdir()
        self.bin.mkdir()
        self.fake_rex = self.bin / "rex"
        self.fake_rex.write_text(FAKE_REX, encoding="utf-8")
        self.fake_rex.chmod(0o755)
        self.state.write_text(
            json.dumps({"sessions": [], "clients": [], "next_id": 1}),
            encoding="utf-8",
        )
        self._make_repo("alpha")
        self._make_repo("space name 😀;$(not-a-command) session.create")
        self._make_repo("main")
        worktree = self.project_root / "linked-worktree"
        git("worktree", "add", "--quiet", str(worktree), "HEAD", cwd=self.project_root / "main")
        (self.project_root / "main" / "nested").mkdir()
        (self.project_root / "main" / "nested" / "ignored.txt").write_text("x", encoding="utf-8")
        (self.project_root / "alias-alpha").symlink_to(self.project_root / "alpha", target_is_directory=True)
        (self.project_root / "escape").symlink_to(self.outside, target_is_directory=True)
        git("init", "--bare", "--quiet", str(self.project_root / "bare.git"), cwd=self.project_root)
        (self.project_root / "not-a-repo").mkdir()

    def _make_repo(self, name: str) -> Path:
        path = self.project_root / name
        path.mkdir()
        git("init", "--quiet", cwd=path)
        git("config", "user.email", "rex-test@example.invalid", cwd=path)
        git("config", "user.name", "Rex test", cwd=path)
        (path / "README").write_text(name, encoding="utf-8")
        git("add", "README", cwd=path)
        git("commit", "--quiet", "-m", "fixture", cwd=path)
        return path

    def env(self, **extra: str) -> dict[str, str]:
        path = os.environ.get("PATH", "")
        environment = os.environ.copy()
        environment.update({
            "HOME": str(self.home),
            "REX_PROJECT_ROOT": str(self.project_root),
            "FAKE_REX_STATE": str(self.state),
            "FAKE_REX_CALLS": str(self.calls),
            "XDG_STATE_HOME": str(self.home / ".local" / "state"),
            "PATH": str(self.bin) + os.pathsep + path,
            "TERM": "xterm-256color",
            "PYTHONDONTWRITEBYTECODE": "1",
        })
        environment.update(extra)
        return environment

    def calls_json(self) -> list[dict]:
        if not self.calls.exists():
            return []
        return [json.loads(line) for line in self.calls.read_text(encoding="utf-8").splitlines()]

    def requests(self, method: str) -> list[dict]:
        return [
            json.loads(call["stdin"]) for call in self.calls_json()
            if call["args"][5:8] == ["api", "call", method]
        ]

    @property
    def picker_state(self) -> Path:
        return self.home / ".local" / "state" / "rex-projects"

    def state_json(self) -> dict:
        return json.loads(self.state.read_text(encoding="utf-8"))

    def write_state(self, value: dict) -> None:
        self.state.write_text(json.dumps(value), encoding="utf-8")

    def close(self) -> None:
        shutil.rmtree(self.directory, ignore_errors=True)


def app_client(client_id=WINDOWS_CLIENT, *, kind="app", platform="windows",
               connection_state="connected", session_ids=(LAUNCH_SESSION,)) -> dict:
    return {
        "client_id": client_id,
        "connection_state": connection_state,
        "info": {"kind": kind, "platform": platform},
        "session_ids": list(session_ids),
    }


def run_picker(fixture: RexFixture, *args: str, **env: str) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        [str(PICKER), *args],
        cwd=ROOT,
        env=fixture.env(**env),
        text=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        timeout=8,
    )


def run_picker_pty(
    fixture: RexFixture, keys: bytes = b"\r", args: tuple[str, ...] = (), **env: str
) -> tuple[int, bytes]:
    master, slave = pty.openpty()
    process = subprocess.Popen(
        [str(PICKER), *args],
        cwd=ROOT,
        env=fixture.env(**env),
        stdin=slave,
        stdout=slave,
        stderr=slave,
        close_fds=True,
        start_new_session=True,
    )
    os.close(slave)
    output = bytearray()
    sent = False
    deadline = time.monotonic() + 8
    try:
        while process.poll() is None and time.monotonic() < deadline:
            readable, _, _ = select.select([master], [], [], 0.1)
            if readable:
                try:
                    output.extend(os.read(master, 8192))
                except OSError:
                    break
            if not sent and b"Enter select" in output:
                os.write(master, keys)
                sent = True
        try:
            process.wait(timeout=max(0.1, deadline - time.monotonic()))
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait()
            raise AssertionError("rex-project did not exit before the pty deadline")
        while True:
            readable, _, _ = select.select([master], [], [], 0)
            if not readable:
                break
            try:
                output.extend(os.read(master, 8192))
            except OSError:
                break
        return process.returncode, bytes(output)
    finally:
        os.close(master)


class RexProjectPickerTests(unittest.TestCase):
    def setUp(self) -> None:
        if not PICKER.exists():
            self.skipTest("home_files/bin/rex-project is not available yet")
        self.fixture = RexFixture()

    def tearDown(self) -> None:
        self.fixture.close()

    def test_list_filters_to_immediate_verified_checkouts(self) -> None:
        result = run_picker(self.fixture, "--list")
        self.assertEqual(result.returncode, 0, result.stderr)
        rows = [line.split("\t", 1) for line in result.stdout.splitlines()]
        self.assertTrue(all(len(row) == 2 for row in rows), rows)
        paths = [path for _, path in rows]
        expected_paths = sorted([
            str(self.fixture.project_root / "alpha"),
            str(self.fixture.project_root / "linked-worktree"),
            str(self.fixture.project_root / "main"),
            str(self.fixture.project_root / "space name 😀;$(not-a-command) session.create"),
        ])
        self.assertEqual(sorted(paths), expected_paths)

    def test_search_and_arrow_selection_are_deterministic(self) -> None:
        status, output = run_picker_pty(self.fixture, keys=b"SpAcE\r")
        self.assertEqual(status, 0, output.decode(errors="replace"))
        creates = [call for call in self.fixture.calls_json() if "session.create" in " ".join(call["args"])]
        request = json.loads(creates[0]["stdin"])
        self.assertEqual(
            request["initial_windows"][0]["layout"]["block"]["options"]["cwd"],
            str(self.fixture.project_root / "space name 😀;$(not-a-command) session.create"),
        )


        self.fixture.close()
        self.fixture = RexFixture()
        status, output = run_picker_pty(self.fixture, keys=b"\x1b[B\r")
        self.assertEqual(status, 0, output.decode(errors="replace"))
        creates = [call for call in self.fixture.calls_json() if "session.create" in " ".join(call["args"])]
        request = json.loads(creates[0]["stdin"])
        self.assertEqual(
            request["initial_windows"][0]["layout"]["block"]["options"]["cwd"],
            str(self.fixture.project_root / "linked-worktree"),
        )

    def test_empty_match_and_cancel_do_not_touch_rex(self) -> None:
        for keys in (b"no-such-project\r", b"\x1b", b"\x03"):
            status, output = run_picker_pty(self.fixture, keys=keys)
            self.assertEqual(status, 0, output.decode(errors="replace"))
            self.assertEqual(self.fixture.calls_json(), [])

    def test_first_selection_uses_exact_root_and_revisit_does_not_create(self) -> None:
        first_status, first_output = run_picker_pty(self.fixture)
        self.assertEqual(first_status, 0, first_output.decode(errors="replace"))
        first_text = first_output.decode(errors="replace")
        self.assertIn("session:", first_text)
        self.assertIn("manually", first_text)
        creates = [call for call in self.fixture.calls_json() if "session.create" in " ".join(call["args"])]
        self.assertEqual(len(creates), 1)
        request = json.loads(creates[0]["stdin"] or "{}")
        self.assertEqual(
            request["initial_windows"][0]["layout"]["block"]["options"]["cwd"],
            str(self.fixture.project_root / "alpha"),
        )

        second_status, second_output = run_picker_pty(self.fixture)
        self.assertEqual(second_status, 0, second_output.decode(errors="replace"))
        creates = [call for call in self.fixture.calls_json() if "session.create" in " ".join(call["args"])]
        self.assertEqual(len(creates), 1)

    def test_revisit_preserves_renamed_session_structure_and_active_selection(self) -> None:
        status, output = run_picker_pty(self.fixture)
        self.assertEqual(status, 0, output.decode(errors="replace"))
        state = self.fixture.state_json()
        session = state["sessions"][0]
        session["label"] = "renamed by user"
        session["name"] = "renamed by user"
        session["windows"] = [
            {"id": "w1", "blocks": [{"id": "b1"}, {"id": "b2"}], "focused": False},
            {"id": "w2", "blocks": [{"id": "b3"}], "focused": True},
        ]
        session["active_window_id"] = "w2"
        self.fixture.write_state(state)
        before = json.dumps(session, sort_keys=True)
        git("branch", "additional-work", cwd=self.fixture.project_root / "alpha")
        git("pack-refs", "--all", cwd=self.fixture.project_root / "alpha")

        status, output = run_picker_pty(self.fixture)
        self.assertEqual(status, 0, output.decode(errors="replace"))
        self.assertIn(b"renamed by user", output)
        after = self.fixture.state_json()["sessions"][0]
        self.assertEqual(json.dumps(after, sort_keys=True), before)
        creates = [call for call in self.fixture.calls_json() if "session.create" in " ".join(call["args"])]
        self.assertEqual(len(creates), 1)

    def test_replaced_checkout_identity_fails_closed(self) -> None:
        status, output = run_picker_pty(self.fixture)
        self.assertEqual(status, 0, output.decode(errors="replace"))
        original = self.fixture.project_root / "alpha"
        original.rename(self.fixture.home / "original-checkout")
        self._replace_repo(original)
        status, output = run_picker_pty(self.fixture)
        self.assertNotEqual(status, 0, output.decode(errors="replace"))
        creates = [call for call in self.fixture.calls_json() if "session.create" in " ".join(call["args"])]
        self.assertEqual(len(creates), 1)

    def test_moved_checkout_fails_closed(self) -> None:
        status, output = run_picker_pty(self.fixture)
        self.assertEqual(status, 0, output.decode(errors="replace"))
        root = self.fixture.project_root
        (root / "alias-alpha").unlink()
        (root / "alpha").rename(root / "relocated")
        status, output = run_picker_pty(self.fixture, keys=b"relocated\r")
        self.assertNotEqual(status, 0, output.decode(errors="replace"))
        self.assertIn(b"registry.json", output)
        self.assertEqual(len(self.fixture.requests("session.create")), 1)

    def test_one_recycled_inode_does_not_match_a_deleted_checkout(self) -> None:
        status, output = run_picker_pty(self.fixture)
        self.assertEqual(status, 0, output.decode(errors="replace"))
        root = self.fixture.project_root
        (root / "alpha").rename(self.fixture.outside / "old-alpha")
        registry = self.fixture.picker_state / "registry.json"
        state = json.loads(registry.read_text())
        record, = state["records"]
        # Simulate the filesystem reusing an inode without depending on the allocator.
        checkout = (root / "main").stat()
        record["identity"].update(checkout_ino=checkout.st_ino)
        encoded = json.dumps(record["identity"], sort_keys=True, separators=(",", ":")).encode()
        record["identity_key"] = hashlib.sha256(encoded).hexdigest()
        registry.write_text(json.dumps(state))

        status, output = run_picker_pty(self.fixture, keys=b"main\r")
        self.assertEqual(status, 0, output.decode(errors="replace"))
        self.assertEqual(len(self.fixture.requests("session.create")), 2)

    def test_device_number_change_reuses_recorded_session(self) -> None:
        status, output = run_picker_pty(self.fixture)
        self.assertEqual(status, 0, output.decode(errors="replace"))
        registry = self.fixture.picker_state / "registry.json"
        record, = json.loads(registry.read_text(encoding="utf-8"))["records"]
        for key in ("checkout_dev", "git_dir_dev", "git_common_dev"):
            self.assertNotIn(key, record["identity"])

        loader = importlib.machinery.SourceFileLoader("rex_project_under_test", str(PICKER))
        spec = importlib.util.spec_from_loader(loader.name, loader)
        assert spec is not None
        module = importlib.util.module_from_spec(spec)
        sys.modules[loader.name] = module
        try:
            loader.exec_module(module)
            real_stat = os.stat

            def shifted_dev_stat(*args, **kwargs):
                st = real_stat(*args, **kwargs)
                fields = list(st)
                fields[2] = st.st_dev + 100
                return os.stat_result(fields)

            with mock.patch.dict(os.environ, self.fixture.env(), clear=True):
                with mock.patch.object(module.os, "stat", side_effect=shifted_dev_stat):
                    _, projects = module.discover_projects()
                    alpha = next(p for p in projects if p.path == self.fixture.project_root / "alpha")
                    self.assertEqual(alpha.identity_key, record["identity_key"])
                    context = module.get_context(str(self.fixture.fake_rex))
                    prepared = module.prepare_session(alpha, context, str(self.fixture.fake_rex))
            self.assertEqual(prepared.session_id, record["session_id"])
            self.assertEqual(len(self.fixture.requests("session.create")), 1)
        finally:
            sys.modules.pop(loader.name, None)

    def test_unregistered_matching_label_is_not_adopted(self) -> None:
        listing = run_picker(self.fixture, "--list")
        self.assertEqual(listing.returncode, 0, listing.stderr)
        label = listing.stdout.splitlines()[0].split("\t", 1)[0]
        for conflict in (label, "alpha"):
            with self.subTest(label=conflict):
                state = self.fixture.state_json()
                state["sessions"] = [{
                    "session_id": "session:00000000-0000-0000-0000-000000000099",
                    "label": conflict,
                }]
                self.fixture.write_state(state)
                status, output = run_picker_pty(self.fixture)
                self.assertNotEqual(status, 0, output.decode(errors="replace"))
        creates = [call for call in self.fixture.calls_json() if "session.create" in " ".join(call["args"])]
        self.assertEqual(len(creates), 0)

    def test_closed_recorded_session_is_replaced_only_after_absence_is_verified(self) -> None:
        status, output = run_picker_pty(self.fixture)
        self.assertEqual(status, 0, output.decode(errors="replace"))
        state = self.fixture.state_json()
        state["sessions"] = []
        self.fixture.write_state(state)
        status, output = run_picker_pty(self.fixture, FAKE_REX_LIST_MODE="malformed")
        self.assertNotEqual(status, 0, output.decode(errors="replace"))
        self.assertEqual(self.fixture.state_json()["sessions"], [])
        status, output = run_picker_pty(self.fixture)
        self.assertEqual(status, 0, output.decode(errors="replace"))
        creates = [call for call in self.fixture.calls_json() if "session.create" in " ".join(call["args"])]
        self.assertEqual(len(creates), 2)

    def _replace_repo(self, path: Path) -> None:
        path.mkdir()
        git("init", "--quiet", cwd=path)
        git("config", "user.email", "replacement@example.invalid", cwd=path)
        git("config", "user.name", "Replacement", cwd=path)
        (path / "README").write_text("replacement", encoding="utf-8")
        git("add", "README", cwd=path)
        git("commit", "--quiet", "-m", "replacement", cwd=path)

    def test_focus_requires_opt_in_and_explicit_client_when_ambiguous(self) -> None:
        status, output = run_picker_pty(self.fixture)
        self.assertEqual(status, 0, output.decode(errors="replace"))
        state = self.fixture.state_json()
        state["clients"] = [
            app_client(),
            app_client("client:00000000-0000-0000-0000-00000000000b"),
        ]
        self.fixture.write_state(state)
        before_focus = len(self.fixture.state_json().get("focus_calls", []))

        status, output = run_picker_pty(self.fixture)
        self.assertEqual(status, 0, output.decode(errors="replace"))
        self.assertEqual(len(self.fixture.state_json().get("focus_calls", [])), before_focus)

        status, output = run_picker_pty(self.fixture, REX_PROJECT_FOCUS="1")
        self.assertNotEqual(status, 0, output.decode(errors="replace"))
        self.assertEqual(len(self.fixture.state_json().get("focus_calls", [])), before_focus)

        status, output = run_picker_pty(
            self.fixture,
            args=("--client-id", WINDOWS_CLIENT),
            REX_PROJECT_FOCUS="1",
        )
        self.assertEqual(status, 0, output.decode(errors="replace"))
        self.assertEqual(len(self.fixture.state_json().get("focus_calls", [])), before_focus + 1)
        focus_call = self.fixture.state_json()["focus_calls"][-1]
        self.assertEqual(focus_call["client_id"], WINDOWS_CLIENT)

    def test_automatic_focus_selects_only_the_attached_windows_app(self) -> None:
        state = self.fixture.state_json()
        state["clients"] = [
            app_client("client:00000000-0000-0000-0000-00000000000b", session_ids=()),
            app_client("client:00000000-0000-0000-0000-00000000000c", kind="cli"),
            app_client(),
        ]
        self.fixture.write_state(state)
        status, output = run_picker_pty(self.fixture, REX_PROJECT_FOCUS="1")
        self.assertEqual(status, 0, output.decode(errors="replace"))
        request, = self.fixture.requests("client.perform")
        self.assertEqual(request["client_id"], WINDOWS_CLIENT)

    def test_focus_refuses_ineligible_client_or_unsupported_action(self) -> None:
        bad_results = [
            (app_client(platform="macos"), None),
            (app_client(kind="cli"), None),
            (app_client(connection_state="lost"), None),
            (app_client(), []),
            (app_client(), [{"name": "session.select", "args": {"required": []}}]),
        ]
        for client, actions in bad_results:
            with self.subTest(client=client, actions=actions):
                state = self.fixture.state_json()
                state["clients"] = [client]
                if actions is not None:
                    state["actions"] = actions
                self.fixture.write_state(state)
                status, output = run_picker_pty(
                    self.fixture, args=("--client-id", WINDOWS_CLIENT), REX_PROJECT_FOCUS="1"
                )
                self.assertNotEqual(status, 0, output.decode(errors="replace"))
                self.assertEqual(self.fixture.requests("client.perform"), [])

    def test_state_is_private_and_malformed_state_fails_closed(self) -> None:
        status, output = run_picker_pty(self.fixture)
        self.assertEqual(status, 0, output.decode(errors="replace"))
        state_root = self.fixture.home / ".local" / "state" / "rex-projects"
        self.assertTrue(state_root.is_dir())
        self.assertEqual(state_root.stat().st_mode & 0o777, 0o700)
        records = [path for path in state_root.rglob("*") if path.is_file()]
        self.assertTrue(records)
        for record in records:
            self.assertEqual(record.stat().st_mode & 0o777, 0o600)
            self.assertNotIn(self.fixture.project_root, record.resolve().parents)
        for invalid in ("{not-json", "{}"):
            with self.subTest(registry=invalid):
                (state_root / "registry.json").write_text(invalid, encoding="utf-8")
                status, output = run_picker_pty(self.fixture)
                self.assertNotEqual(status, 0, output.decode(errors="replace"))
        creates = [call for call in self.fixture.calls_json() if "session.create" in " ".join(call["args"])]
        self.assertEqual(len(creates), 1)

    def test_state_is_not_created_inside_a_checkout(self) -> None:
        checkout = self.fixture.project_root / "alpha"
        for base in (checkout / "new-state", checkout / ".git" / "new-state"):
            with self.subTest(base=base.name):
                status, output = run_picker_pty(self.fixture, XDG_STATE_HOME=str(base))
                self.assertNotEqual(status, 0, output.decode(errors="replace"))
                self.assertFalse(base.exists())
        self.assertEqual(self.fixture.state_json()["sessions"], [])

    def test_writable_state_ancestor_is_rejected(self) -> None:
        shared_parent = self.fixture.home / "shared-state"
        shared_parent.mkdir(mode=0o770)
        os.chmod(shared_parent, 0o770)
        status, output = run_picker_pty(self.fixture, XDG_STATE_HOME=str(shared_parent))
        self.assertNotEqual(status, 0, output.decode(errors="replace"))
        self.assertIn(b"writable", output)
        self.assertFalse((shared_parent / "rex-projects").exists())
        self.assertEqual(self.fixture.state_json()["sessions"], [])

    def test_oversized_rex_response_is_rejected(self) -> None:
        status, output = run_picker_pty(self.fixture, FAKE_REX_LIST_MODE="oversized")
        self.assertNotEqual(status, 0, output.decode(errors="replace"))
        self.assertIn(b"oversized", output)
        self.assertEqual(self.fixture.state_json()["sessions"], [])

    def test_concurrent_first_selection_creates_one_session(self) -> None:
        from concurrent.futures import ThreadPoolExecutor

        with ThreadPoolExecutor(max_workers=2) as pool:
            results = list(pool.map(lambda _: run_picker_pty(self.fixture), range(2)))
        for status, output in results:
            self.assertEqual(status, 0, output.decode(errors="replace"))
        creates = [call for call in self.fixture.calls_json() if "session.create" in " ".join(call["args"])]
        self.assertEqual(len(creates), 1)

    def test_uncertain_creation_leaves_pending_state_and_is_not_retried(self) -> None:
        status, output = run_picker_pty(self.fixture, keys=b"main\r")
        self.assertEqual(status, 0, output.decode(errors="replace"))
        live_session, = self.fixture.state_json()["sessions"]
        status, output = run_picker_pty(self.fixture, FAKE_REX_CREATE_MODE="timeout")
        self.assertNotEqual(status, 0, output.decode(errors="replace"))
        status, output = run_picker_pty(self.fixture)
        self.assertNotEqual(status, 0, output.decode(errors="replace"))
        self.assertIn(b"pending.json", output)
        status, output = run_picker_pty(self.fixture, keys=b"linked\r")
        self.assertNotEqual(status, 0, output.decode(errors="replace"))
        status, output = run_picker_pty(self.fixture, keys=b"main\r")
        self.assertEqual(status, 0, output.decode(errors="replace"))
        self.assertIn(live_session["session_id"].encode(), output)
        self.assertEqual(len(self.fixture.requests("session.create")), 2)
        self.assertTrue((self.fixture.picker_state / "pending.json").exists())

    def test_pending_session_is_recovered_only_after_layout_verification(self) -> None:
        status, output = run_picker_pty(self.fixture)
        self.assertEqual(status, 0, output.decode(errors="replace"))
        registry = self.fixture.picker_state / "registry.json"
        pending = self.fixture.picker_state / "pending.json"
        data = json.loads(registry.read_text())
        record, = data["records"]
        registry.unlink()
        transaction = dict(record, version=data["version"])
        pending.touch(mode=0o600)
        pending.write_text(json.dumps(dict(transaction, layout_verified=False)))
        status, output = run_picker_pty(self.fixture)
        self.assertNotEqual(status, 0, output.decode(errors="replace"))
        self.assertFalse(registry.exists())

        pending.write_text(json.dumps(dict(transaction, layout_verified=True)))
        status, output = run_picker_pty(self.fixture)
        self.assertEqual(status, 0, output.decode(errors="replace"))
        self.assertEqual(json.loads(registry.read_text()), data)
        self.assertFalse(pending.exists())
        self.assertEqual(len(self.fixture.requests("session.create")), 1)

    def test_interrupt_during_session_creation_reports_pending_and_exits_130(self) -> None:
        ready_marker = self.fixture.directory / "create-ready"
        master, slave = pty.openpty()
        process = subprocess.Popen(
            [str(PICKER)],
            cwd=ROOT,
            env=self.fixture.env(
                FAKE_REX_CREATE_MODE="block",
                FAKE_REX_BLOCK_READY=str(ready_marker),
            ),
            stdin=slave,
            stdout=slave,
            stderr=slave,
            close_fds=True,
            start_new_session=True,
        )
        os.close(slave)
        output = bytearray()
        sent_enter = False
        sent_sigint = False
        deadline = time.monotonic() + 8
        try:
            while process.poll() is None and time.monotonic() < deadline:
                readable, _, _ = select.select([master], [], [], 0.05)
                if readable:
                    try:
                        output.extend(os.read(master, 8192))
                    except OSError:
                        break
                if not sent_enter and b"Enter select" in output:
                    os.write(master, b"\r")
                    sent_enter = True
                if sent_enter and not sent_sigint and ready_marker.exists():
                    os.kill(process.pid, signal.SIGINT)
                    sent_sigint = True
            try:
                process.wait(timeout=max(0.1, deadline - time.monotonic()))
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait()
                raise AssertionError("rex-project did not exit after SIGINT")
            while True:
                readable, _, _ = select.select([master], [], [], 0)
                if not readable:
                    break
                try:
                    output.extend(os.read(master, 8192))
                except OSError:
                    break
        finally:
            os.close(master)

        text = output.decode(errors="replace")
        self.assertTrue(sent_sigint, text)
        self.assertEqual(process.returncode, 130, text)
        self.assertIn("interrupted", text)
        self.assertIn("pending.json", text)
        self.assertTrue((self.fixture.picker_state / "pending.json").exists())

    def test_failed_focus_does_not_try_another_client(self) -> None:
        status, output = run_picker_pty(self.fixture)
        self.assertEqual(status, 0, output.decode(errors="replace"))
        state = self.fixture.state_json()
        state["clients"] = [app_client()]
        self.fixture.write_state(state)
        status, output = run_picker_pty(
            self.fixture, REX_PROJECT_FOCUS="1", FAKE_REX_FOCUS_MODE="refused"
        )
        self.assertNotEqual(status, 0, output.decode(errors="replace"))
        self.assertEqual(len(self.fixture.state_json().get("focus_calls", [])), 0)
        self.assertEqual(len(self.fixture.requests("client.perform")), 1)


def main() -> int:
    if not PICKER.exists():
        print("rex-project implementation is not available yet", file=sys.stderr)
        return 2
    return 0 if unittest.main(module=__name__, argv=[sys.argv[0]], exit=False).result.wasSuccessful() else 1


if __name__ == "__main__":
    raise SystemExit(main())
