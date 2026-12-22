import json
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from personal_review_test_support import (
    SCRIPTS,
    TemporaryDirectoryTestCase,
    fake_gh_environment,
    run_python_script,
    write_executable,
)


SCRIPT = SCRIPTS / "check_pending_review.py"


class PendingReviewTests(TemporaryDirectoryTestCase):
    def setUp(self):
        super().setUp()
        self.gh = self.root / "gh"
        self.calls = self.root / "calls"
        write_executable(
            self.gh,
            "#!/usr/bin/env python3\n"
            "import json, os, sys\n"
            "open(os.environ['FAKE_CALLS'], 'a').write(' '.join(sys.argv) + '\\n')\n"
            "args=sys.argv\n"
            "if args[-1] == 'user': print(json.dumps({'login': os.environ.get('FAKE_LOGIN','me')}))\n"
            "else:\n"
            " page=int(args[-1].rsplit('page=',1)[1])\n"
            " print(json.dumps(json.loads(os.environ.get('FAKE_REVIEWS','[]')) if page == 1 else []))\n"
        )

    def run_check(self, reviews="[]", expected="me", host="github.com", extra=None):
        env = fake_gh_environment(
            self.calls,
            FAKE_REVIEWS=reviews,
            GH_REPO="evil/repo",
            HOME=str(self.root),
            GIT_CONFIG_GLOBAL="/dev/null",
            GIT_CONFIG_NOSYSTEM="1",
        )
        if extra:
            env.update(extra)
        return run_python_script(
            SCRIPT, "--host", host, "--owner", "o", "--repo", "r",
            "--number", "1", "--expected-account", expected, "--gh", self.gh,
            env=env)

    def test_pending_and_malformed_reviews(self):
        self.assertEqual(self.run_check().returncode, 0)
        pending = json.dumps([{"state": "PENDING", "user": {"login": "me"}}])
        self.assertNotEqual(self.run_check(pending).returncode, 0)
        other = json.dumps([{"state": "PENDING", "user": {"login": "other"}}])
        self.assertEqual(self.run_check(other).returncode, 0)
        for user in ({}, {"login": 123}):
            pending = json.dumps([{"state": "PENDING", "user": user}])
            result = self.run_check(pending)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("malformed user", result.stderr)

    def test_target_host_and_account_validation(self):
        self.assertNotEqual(self.run_check(expected="someone").returncode, 0)
        result = self.run_check(host="ghe.example")
        self.assertEqual(result.returncode, 0, result.stderr)
        result = run_python_script(
            SCRIPT, "--pr-url", "https://ghe.example/o/r/pull/12",
            "--expected-account", "ME", "--gh", self.gh,
            env=fake_gh_environment(
                self.calls, FAKE_REVIEWS="[]", FAKE_LOGIN="me"))
        self.assertEqual(result.returncode, 0, result.stderr)
        uppercase_host = run_python_script(
            SCRIPT, "--pr-url", "https://GitHub.com/o/r/pull/1",
            "--expected-account", "me", "--gh", self.gh,
            env=fake_gh_environment(
                self.calls, FAKE_REVIEWS="[]", FAKE_LOGIN="me"))
        self.assertEqual(uppercase_host.returncode, 0, uppercase_host.stderr)
        calls = self.calls.read_text()
        self.assertIn("--hostname ghe.example", calls)
        self.assertIn("/repos/o/r/pulls/12/reviews", calls)
        invalid_urls = (
            "https://github.com/o/r/pull/0",
            "http://github.com/o/r/pull/1",
            "https://github.com:8443/o/r/pull/1",
            "https://github.com:443/o/r/pull/1",
            "https://github.com:/o/r/pull/1",
            "https://github.com:abc/o/r/pull/1",
            "https://" + "user@github.com/o/r/pull/1",
            "https://" + "user:pass@github.com/o/r/pull/1",
        )
        for url in invalid_urls:
            result = run_python_script(
                SCRIPT, "--pr-url", url, "--expected-account", "me",
                "--gh", self.gh, env=fake_gh_environment(self.calls))
            self.assertNotEqual(result.returncode, 0)
        result = run_python_script(
            SCRIPT, "--pr-url", "https://github.com/o/r/pull/1",
            "--owner", "other", "--expected-account", "me", "--gh", self.gh,
            env=fake_gh_environment(self.calls))
        self.assertNotEqual(result.returncode, 0)


if __name__ == "__main__":
    unittest.main()
