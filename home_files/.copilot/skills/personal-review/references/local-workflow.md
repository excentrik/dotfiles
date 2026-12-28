# Local workflow

## Capture

Resolve `repo_root` with `git --no-optional-locks rev-parse --show-toplevel`.
The parent creates an existing private per-run artifact directory with
`mkdir -m 700`, validates ownership, mode, containment outside the repository
and worktrees, and passes explicit `--repo`, `--mode`, `--artifact-dir`, and
`--output` operands. Also pass `--expected-head` with the exact OID shown to
the user and confirmed for this capture as `CONFIRMED_HEAD`. The script rejects
capture if `HEAD` has moved since confirmation. Supply both `--base` and
`--merge-base` for modes that require them or when the optional pair is selected
for `local changes only`.
Capture with:

```sh
repo_root="$(git --no-optional-locks rev-parse --show-toplevel)" || exit 1
RUN_DIR="${SESSION_DIR}/local-capture-$$"
mkdir -m 700 "$RUN_DIR" || exit 1
set --
if [ -n "${BASE:-}" ] || [ -n "${MERGE_BASE:-}" ]; then
  [ -n "${BASE:-}" ] && [ -n "${MERGE_BASE:-}" ] || exit 1
  set -- --base "$BASE" --merge-base "$MERGE_BASE"
elif [ "$MODE" != "local changes only" ]; then
  exit 1
fi
set -- --expected-head "$CONFIRMED_HEAD" "$@"
CAPTURE_METADATA="$(
  PYTHONDONTWRITEBYTECODE=1 python3 -B "$SKILL_DIR/scripts/capture_local_diff.py" \
    --repo "$repo_root" "$@" \
    --mode "$MODE" --artifact-dir "$RUN_DIR" --output capture.diff
)" || exit 1
DIFF_PATH="$RUN_DIR/capture.diff"
DIFF_SHA256="$(PYTHONDONTWRITEBYTECODE=1 python3 -B -c 'import json,sys; print(json.loads(sys.argv[1])["output"]["sha256"])' "$CAPTURE_METADATA")" || exit 1
CAPTURED_HEAD="$(PYTHONDONTWRITEBYTECODE=1 python3 -B -c 'import json,sys; print(json.loads(sys.argv[1])["pinned_head"]["oid"])' "$CAPTURE_METADATA")" || exit 1
PINNED_INDEX="$(PYTHONDONTWRITEBYTECODE=1 python3 -B -c 'import json,sys; value=json.loads(sys.argv[1])["pinned_index"]; print(value["path"] if value else "")' "$CAPTURE_METADATA")" || exit 1
PINNED_INDEX_SHA256="$(PYTHONDONTWRITEBYTECODE=1 python3 -B -c 'import json,sys; value=json.loads(sys.argv[1])["pinned_index"]; print(value["source_sha256"] if value else "")' "$CAPTURE_METADATA")" || exit 1
```

For `local changes only`, omit both `--base` and `--merge-base` when no
comparison base is selected. If either is supplied, supply both; the script
validates the pair normally. `all local content`, `commits only`, and
`staged only` require both operands.

The capture is sequential state diffs, not one applyable patch. Its metadata
records digest, line count, pinned-index information when used, captured
worktree manifest, inventory, and gaps. `captured_worktree[].captured_path` is
the mode-0600 captured file that reviewers read for worktree evidence.
`commits only` and `staged only` have empty `captured_worktree` and `untracked`
inventories. Generated files are direct
`O_EXCL|O_NOFOLLOW` children of the validated directory, mode 0600; never
overwrite an existing artifact.
The pinned index is normalized to a full index with the same staged entries.
Its `sha256` covers that review copy; `source_sha256` records the exact live
index bytes before normalization for later mutation checks.
Large binary blobs over 1 MiB are skipped and recorded as coverage gaps in
committed, staged, unstaged, and untracked layers; no captured worktree file
is written for a skipped blob. Large worktree files are skipped when their
prefix contains a NUL byte or Git marks them `diff`-unset. Committed and staged
blobs are size-checked from their object IDs, and only a bounded prefix is read
to classify large blobs. Submodule pointer changes remain in the diff; a
coverage gap notes that nested submodule content was not assessed.
For an indexed side of an unstaged diff, read blob contents only when the exact
object size from the pinned index is known and at most 1 MiB. Oversized or
unknown-size index entries are omitted with a coverage gap, including large
text blobs, so the capture does not materialize a large packed object just to
classify it.
Persistent capture artifacts are direct `O_EXCL|O_NOFOLLOW` children of the
validated directory. Temporary Git metadata and object data are confined to a
private `capture-support` child and removed on both success and failure.

## Exact modes and layers

`all local content` captures, in order, four layers: committed merge-base to
captured `HEAD`; staged `HEAD` to pinned index; unstaged pinned index to
captured worktree; and non-ignored untracked `/dev/null` to captured worktree.
Reviewers use begin/end layer markers and identify the layer with every finding.
The standalone root filename `-` is passed as `./-` only for the synthetic
untracked patch header, then normalized back to inventory path `-`; all other
dash-prefixed names remain literal after `--`. Ignored files are out of scope.

`local changes only` captures exactly the last three `all local content`
layers: staged `HEAD` to pinned index, unstaged pinned index to captured
worktree, and non-ignored untracked `/dev/null` to captured worktree. It omits
the committed merge-base-to-`HEAD` layer. A base pair is optional as described
above; when absent, metadata records null base and merge-base values.

`commits only` captures exactly committed merge-base to captured `HEAD`. It
does not read the live worktree or index and does not create a pinned-index
artifact. For supporting reads, use the captured `HEAD` object ID; never use
the current symbolic `HEAD`, live index, or worktree content.

`staged only` captures exactly one aggregate layer: staged-only merge-base to
pinned index. It does not capture unstaged or untracked content and reviewers
never read the live worktree. Do not reject `merge_base` as the pre-image for
this aggregate. In `all local content` and `local changes only`, reject
`merge_base` as the pre-image for the individual staged, unstaged, and
untracked layers: their pre-images are captured `HEAD`, the pinned index, and
`/dev/null` respectively.

On Git 2.41 or newer, committed-layer diffs use the captured `HEAD` as
`GIT_ATTR_SOURCE`; staged diffs use a minimal attribute tree derived from the
pinned index and written with `git mktree --missing` in an artifact-local
object store. Tree creation does not write to the repository object store or
refresh the live index or shared-index files. Index reads use a private Git
directory with copies of split-index metadata, so Git cannot refresh the
source shared index. `commits only` uses an isolated Git directory without
reading or copying index metadata. Repository `info/attributes` rules are
preserved in the isolated Git directory for every mode. Temporary support files
are removed on success and failure. If the pinned index attributes cannot be
represented, record a coverage gap and use captured `HEAD` attributes as the
fallback. On older Git, record that attribute pinning is unavailable and treat
committed and staged diff rendering as unassessed. Never present those diffs as
fully assessed when live worktree `.gitattributes` may have affected them.

## Read sources

`SESSION_DIR` is the session storage directory outside the checkout. The
capture script enforces ownership, `0700` mode, containment, and symlink safety
on `$RUN_DIR`.

For `staged only`, read staged supporting files from the pinned index:

```sh
GIT_NO_LAZY_FETCH=1 GIT_OPTIONAL_LOCKS=0 GIT_NO_REPLACE_OBJECTS=1 \
GIT_INDEX_FILE="$PINNED_INDEX" git -c core.fsmonitor=false -C "$repo_root" show :<path>
GIT_NO_LAZY_FETCH=1 GIT_OPTIONAL_LOCKS=0 GIT_NO_REPLACE_OBJECTS=1 \
GIT_INDEX_FILE="$PINNED_INDEX" git -c core.fsmonitor=false -C "$repo_root" grep --cached -n <pattern>
```

For `all local content` and `local changes only`, only changed and untracked files are present in
`captured_worktree[].captured_path`. For unchanged tracked callers and callees,
read from the pinned index:
`GIT_INDEX_FILE="$PINNED_INDEX" ... git show :<path>`. Record a coverage gap if
the snapshot cannot establish their state. Use captured bytes for changed-line
evidence. The pinned index copy is the source for staged supporting files. Do not use a live
`git show :<path>` without `GIT_INDEX_FILE`, and do not read worktree content
for `staged only`.

For `commits only`, supporting files must come from the captured `HEAD` object:

```sh
GIT_NO_LAZY_FETCH=1 GIT_OPTIONAL_LOCKS=0 GIT_NO_REPLACE_OBJECTS=1 \
git -c core.fsmonitor=false -C "$repo_root" show "$CAPTURED_HEAD:<path>"
GIT_NO_LAZY_FETCH=1 GIT_OPTIONAL_LOCKS=0 GIT_NO_REPLACE_OBJECTS=1 \
git -c core.fsmonitor=false -C "$repo_root" grep -n -e "$pattern" "$CAPTURED_HEAD" -- "<path>"
```

Never read live worktree content or refresh/read the index in `commits only`.

## Mutation warnings

Before and after reviewer execution, compare `git rev-parse HEAD`. For `all
local content` and `local changes only`, also compare
`git --no-optional-locks status --porcelain`. These checks only report warnings;
they do not attribute or investigate changes. For `commits only`, compare
`HEAD` only; do not read status or the index, or refresh the index. For `staged
only`, compare `HEAD` and compare the live-index digest with the pinned-index
`source_sha256` recorded in `CAPTURE_METADATA` after reviewer execution. Never run
`git status --porcelain`, refresh
the index, or otherwise mutate it in `staged only`. PR mode has no local
mutation forensics.
