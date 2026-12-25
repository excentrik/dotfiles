# Pull request workflow

All commands use explicit targets and an existing private per-run artifact
directory. Drafting is read-only. Every `gh api` read or write passes
`--hostname "$HOST"`, including `github.com`; never rely on `GH_HOST`,
`GH_REPO`, or an omitted hostname. The compare diff is the only anchor source.

## Snapshot capture

Resolve `HOST` from the HTTPS PR URL and use the explicit owner, repository, and
positive decimal number. Validate `$RUN_DIR` outside the checkout and every
worktree, with `--repo-root "$repo_root"` when a local checkout exists. Create it
with `mkdir -m 700`; generated outputs use `O_EXCL|O_NOFOLLOW`, then capture:

```sh
SNAPSHOT_METADATA="$(
  PYTHONDONTWRITEBYTECODE=1 python3 -B "$SKILL_DIR/scripts/fetch_pr_snapshot.py" \
    --repo-root "$repo_root" --pr-url "$PR_URL" --artifact-dir "$RUN_DIR" \
    --output pr.diff --first-capture
)" || exit 1
printf '%s\n' "$SNAPSHOT_METADATA"
DIFF_PATH="$RUN_DIR/pr.diff"
DIFF_SHA256="$(PYTHONDONTWRITEBYTECODE=1 python3 -B -c 'import json,sys; print(json.loads(sys.argv[1])["output"]["sha256"])' "$SNAPSHOT_METADATA")" || exit 1
OWNER="$(PYTHONDONTWRITEBYTECODE=1 python3 -B -c 'import json,sys; print(json.loads(sys.argv[1])["owner"])' "$SNAPSHOT_METADATA")" || exit 1
REPO="$(PYTHONDONTWRITEBYTECODE=1 python3 -B -c 'import json,sys; print(json.loads(sys.argv[1])["repo"])' "$SNAPSHOT_METADATA")" || exit 1
NUMBER="$(PYTHONDONTWRITEBYTECODE=1 python3 -B -c 'import json,sys; print(json.loads(sys.argv[1])["number"])' "$SNAPSHOT_METADATA")" || exit 1
HOST="$(PYTHONDONTWRITEBYTECODE=1 python3 -B -c 'import json,sys; print(json.loads(sys.argv[1])["host"])' "$SNAPSHOT_METADATA")" || exit 1
SNAPSHOT_BASE="$(PYTHONDONTWRITEBYTECODE=1 python3 -B -c 'import json,sys; print(json.loads(sys.argv[1])["base_oid"])' "$SNAPSHOT_METADATA")" || exit 1
SNAPSHOT_HEAD="$(PYTHONDONTWRITEBYTECODE=1 python3 -B -c 'import json,sys; print(json.loads(sys.argv[1])["head_oid"])' "$SNAPSHOT_METADATA")" || exit 1
HEAD="$SNAPSHOT_HEAD"
SNAPSHOT_ACCOUNT="$(PYTHONDONTWRITEBYTECODE=1 python3 -B -c 'import json,sys; print(json.loads(sys.argv[1])["acting_account"])' "$SNAPSHOT_METADATA")" || exit 1
```

The script also records `pr_author`, alongside the acting account, base/head
pair, `changedFiles`, `merge_base_commit.sha`, compare inventory, digest, and
coverage gaps. A compare response with more than 300 files, a missing patch,
binary-only content, incomplete headers, or unreconciled rename/mode
information is a coverage gap; never invent an anchor. Use
`merge_base_commit.sha` for deleted
or prior content only after confirming `merge_base_verified: true`; when it is
false, confirm old-side agreement before reading prior content, otherwise
record a coverage gap.

Read current content at the pinned head SHA. When the object exists locally:

```sh
GIT_NO_LAZY_FETCH=1 GIT_OPTIONAL_LOCKS=0 GIT_NO_REPLACE_OBJECTS=1 \
git -c core.fsmonitor=false -C "$repo_root" show "$HEAD:path"
GIT_NO_LAZY_FETCH=1 GIT_OPTIONAL_LOCKS=0 GIT_NO_REPLACE_OBJECTS=1 \
git -c core.fsmonitor=false -C "$repo_root" grep -n -e "$pattern" "$HEAD" -- "$path"
```

If it does not, use pinned tree/blob/contents API fallbacks. Pass
`--hostname "$HOST"` to every `gh api` call, percent-encode each path
component while preserving `/`, append `?ref=<head-sha>`, and never use search
endpoints. Inspect recursive tree `truncated`; enumerate subtrees or record a
coverage gap. Read worktree files only when the checkout is clean at the head
SHA. Large binary blobs over 1 MiB are skipped and recorded as coverage gaps;
do not fetch them through pinned blob or contents APIs.

## Threads

Capture all review threads before the thread focus. `$RUN_DIR` must still pass
the outside-checkout/worktree validation, and each attempt uses a fresh output
name because outputs use `O_EXCL`:

```sh
PYTHONDONTWRITEBYTECODE=1 python3 -B "$SKILL_DIR/scripts/fetch_pr_threads.py" \
  --repo-root "$repo_root" --pr-url "$PR_URL" --artifact-dir "$RUN_DIR" \
  --output threads-refetch-1.json --expected-head "$SNAPSHOT_HEAD"
```

The capture paginates both `reviewThreads` and each thread's comments. An outer
cursor stall or malformed outer page fails closed. A comment-page stall or
truncation marks only that thread incomplete, adds its ID to
`incomplete_thread_ids` and `coverage_gaps`, and blocks decisions for that
thread; complete other threads may proceed. Verify root authorship before
proposing a reply, `➕`, `💯 + `, or resolution. `➕` is allowed only for an
equivalent new finding; `💯 + ` is allowed only when the acting account has not
already posted an equivalent reply. Do not propose anything when it has.

Replies on the acting account's own thread are limited to materially new
evidence. They have no emoji prefix, identify moved code by symbol or file
rather than line number, and if resolved, say the reply stays in its resolved,
collapsed thread. Re-raise a resolved thread only with current persistence
evidence anchored to a valid reviewed-diff line. Resolution, continued
presence, or author silence alone does not establish acceptance or fix evidence.

For an open current thread, use `➕` only when the complete thread covers the
finding's trigger, consequence, and fix. Otherwise use the exact `💯 + ` prefix
and include only materially missing details. For an open outdated thread whose
issue persists, use `💯 + ` with current evidence. For a resolved thread, use
the verifier's current anchor and persistence result. An unchanged line is not
evidence that a finding still applies.

## Posting

Compare `pr_author` and `acting_account` case-insensitively. A GitHub-hosted
review, whether draft/pending or submitted as `COMMENT`, is eligible only when
`pr_author` is verified (non-empty), differs case-insensitively from
`acting_account`, and there is at least one new anchored inline finding. If the
acting account is the PR author, or `pr_author` is null or otherwise
unverified, do not create a GitHub-hosted review. Keep new findings as chat
drafts or in a requested export; eligible thread replies and resolutions may
still follow their own rules.

Show one preview with verified `pr_author`, the recorded `acting_account`,
repository, PR, snapshot revision, target or anchor, exact text, and
resolution evidence. When a GitHub-hosted review is eligible, use one
`ask_user` prompt with two named fields:

1. **Delivery mode:** `Draft (pending) review` or `Submit directly` (`COMMENT`).
2. **Scope:** `Post all`, `Choose items`, or `Cancel`.

`Cancel` on scope cancels the action regardless of delivery mode. An
unrecognized or missing answer on either axis cancels. When `Choose items` is
selected, the selected delivery mode applies to the chosen inline findings.
Never silently default either choice, and ask for confirmation even when all
inputs were supplied. Before every write, reread the account and recompute
authorship eligibility and wording. If the acting account, verified PR author,
or any item's text, target, revision, or evidence changed, stop and require a
fresh preview and confirmation. If a needed thread is incomplete or changed,
refresh the preview; unaffected independently confirmed items may proceed. Post
only if the reread is identical to the preview. Never retry a failed or
unverified mutation blindly; reread GitHub state after an uncertain write.

Each inline comment uses exact `path`, `body`, `line`, and `side` fields, plus
`start_line` and `start_side` for multiline. Create exactly one
GitHub-hosted review per confirmed posting action.

For **Submit directly (`COMMENT`)**, the body must be non-empty and the payload
includes `"event": "COMMENT"`:

```json
{"commit_id":"<head-sha>","body":"<non-empty review body>","event":"COMMENT",
 "comments":[{"path":"file","body":"<comment text>","line":12,"side":"RIGHT"},
             {"path":"file","body":"<comment text>","start_line":10,
              "start_side":"RIGHT","line":12,"side":"RIGHT"}]}
```

For **Draft (pending) review**, include `commit_id` and `comments`; include
`body` when drafted (it is optional in GitHub's REST API), and omit `event`
entirely. Never send `"event": "PENDING"`; leaving `event` absent sets the
GitHub review state to `PENDING`:

```json
{"commit_id":"<head-sha>","body":"<optional review body>",
 "comments":[{"path":"file","body":"<comment text>","line":12,"side":"RIGHT"}]}
```

Immediately before either draft creation or direct submission, refetch the diff
and threads with fresh output names, reconcile them to the snapshot, validate
every anchor, reread all matching threads and comments, and verify that
`pr_author` is still verified and differs case-insensitively from the current
acting account. The pre-write checks apply identically to both modes. Also
ensure no pending review belongs to the acting account; any existing pending
review by that account blocks both draft creation and direct submission:

```sh
PYTHONDONTWRITEBYTECODE=1 python3 -B "$SKILL_DIR/scripts/fetch_pr_snapshot.py" \
  --repo-root "$repo_root" --pr-url "$PR_URL" --artifact-dir "$RUN_DIR" \
  --output pr-refetch-1.diff --expected-base "$SNAPSHOT_BASE" \
  --expected-head "$SNAPSHOT_HEAD" --require-non-author || exit 1
PYTHONDONTWRITEBYTECODE=1 python3 -B "$SKILL_DIR/scripts/fetch_pr_threads.py" \
  --repo-root "$repo_root" --pr-url "$PR_URL" --artifact-dir "$RUN_DIR" \
  --output threads-refetch-2.json --expected-head "$SNAPSHOT_HEAD" || exit 1
PYTHONDONTWRITEBYTECODE=1 python3 -B "$SKILL_DIR/scripts/check_pending_review.py" \
  --repo-root "$repo_root" --pr-url "$PR_URL" --expected-account "$SNAPSHOT_ACCOUNT" || exit 1
```

Only after all pre-write checks succeed, set `REVIEW_INPUT` to a fresh filename
in `$RUN_DIR` and create the exact confirmed payload as JSON there using a text
editor. Do not put payload text in a shell command, variable assignment, or
here-document. Set `REVIEW_MODE` to `draft` for the confirmed Draft (pending)
choice or `direct` for the confirmed Submit directly choice; never infer or
default the mode. Write `$REVIEW_PAYLOAD` in the already-validated `$RUN_DIR`
outside the checkout and every worktree, using the standard library only,
`O_EXCL|O_NOFOLLOW`, and mode `0600`. Use fresh filenames for every attempt and
never overwrite an existing payload. The writer validates the payload against
`REVIEW_MODE` before opening the output file:

```sh
REVIEW_INPUT="$RUN_DIR/review-payload-input-1.json"
REVIEW_PAYLOAD="$RUN_DIR/review-payload-1.json"
REVIEW_MODE='draft'
PYTHONDONTWRITEBYTECODE=1 python3 -B -c '
import json, os, sys
source, destination, mode = sys.argv[1:]
input_fd = os.open(source, os.O_RDONLY | os.O_NOFOLLOW)
with os.fdopen(input_fd, "rb") as stream:
    data = stream.read()
payload = json.loads(data)
if not isinstance(payload, dict):
    raise SystemExit("review payload must be a JSON object")
if mode == "draft":
    if "event" in payload:
        raise SystemExit("draft review payload must omit event")
elif mode == "direct":
    body = payload.get("body")
    if (payload.get("event") != "COMMENT"
            or not isinstance(body, str) or not body.strip()):
        raise SystemExit("direct review payload requires COMMENT and a non-empty body")
else:
    raise SystemExit("REVIEW_MODE must be draft or direct")
flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW
output = json.dumps(payload, separators=(",", ":"), ensure_ascii=False).encode("utf-8")
fd = os.open(destination, flags, 0o600)
try:
    os.fchmod(fd, 0o600)
    offset = 0
    while offset < len(output):
        offset += os.write(fd, output[offset:])
finally:
    os.close(fd)
' "$REVIEW_INPUT" "$REVIEW_PAYLOAD" "$REVIEW_MODE" || exit 1
```

After the payload is written, submit the single confirmed review using the
explicit host:

```sh
gh api --hostname "$HOST" --method POST \
  "/repos/$OWNER/$REPO/pulls/$NUMBER/reviews" --input "$REVIEW_PAYLOAD"
```

Use `--require-non-author` only when the refetch is a precondition for creating
a GitHub-hosted review, whether draft/pending or direct `COMMENT`. Omit it when
refetching solely to verify otherwise-eligible thread replies or resolutions
on a self-authored PR; self-authorship blocks hosted-review creation, not those
separately eligible thread actions.

Skip the whole GitHub-hosted review on any API error, incomplete pagination,
changed revision, changed decision state, invalid anchor, unverified or
ineligible author, or pending review. After the write, verify the returned
review state: a draft must be `"state": "PENDING"` and a direct submission must
be `"state": "COMMENTED"`. Report the returned review `id`; also report
`html_url` when it is non-empty, since pending reviews may omit `html_url`. A
created `PENDING` review blocks further hosted-review writes on that PR via
`check_pending_review.py` until it is submitted or discarded on GitHub. Never
retry a failed or unverified mutation blindly. Replies and resolutions may
proceed only after their own revision, thread, authorship, duplicate, and
confirmation checks. Use `--hostname "$HOST"` on every `gh` read and write.

For replies in threads started by other reviewers, `➕` contains only `➕`, and
`💯 + ` contains only the missing details after the prefix. For resolutions,
recheck SHAs, reread the complete thread, confirm it remains open, verify its
root author is the acting account, and confirm the fix evidence is unchanged.
A thread may be proposed for resolution and resolved only when it is open, its
root author is verified as the acting account, and the reviewed revision shows
the concern fixed; re-check authorship immediately before resolving, not only
open state and fix evidence. Never approve, request changes, post a
top-level comment, or resolve as a side effect of a reply.
