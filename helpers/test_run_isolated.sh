#!/usr/bin/env bash

set -euo pipefail

base="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
script="$base/home_files/bin/run-isolated"

if [ ! -x "$script" ]; then
  echo "Expected run-isolated to be directly executable." >&2
  exit 1
fi

workspace="$(mktemp -d "${TMPDIR:-/tmp}/run-isolated-test-XXXXXXXX")"
trap 'rm -rf -- "$workspace"' EXIT
export MOCK_STATE="$workspace/state"
mkdir -p "$MOCK_STATE" "$workspace/bin"
export PATH="$workspace/bin:$PATH"

cat > "$workspace/bin/systemctl" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$MOCK_STATE/manager-log"
test "${MOCK_MANAGER:-running}" = running
SH
cat > "$workspace/bin/systemd-run" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$MOCK_STATE/isolated-args"
exit 23
SH
chmod +x "$workspace/bin/systemctl" "$workspace/bin/systemd-run"

echo "Checking missing arguments print usage and exit 2"
status=0
stderr="$("$script" 2>&1 >/dev/null)" || status="$?"
[ "$status" -eq 2 ]
grep -Fq 'Usage: run-isolated COMMAND [ARG...]' <<< "$stderr"
[ ! -f "$MOCK_STATE/isolated-args" ]

echo "Checking application isolation preserves arguments and exit status"
status=0
"$script" example 'argument with spaces' || status="$?"
[ "$status" -eq 23 ]
grep -qx -- '--user' "$MOCK_STATE/isolated-args"
grep -qx -- '--scope' "$MOCK_STATE/isolated-args"
grep -qx -- '--quiet' "$MOCK_STATE/isolated-args"
grep -qx -- '--collect' "$MOCK_STATE/isolated-args"
grep -qx -- '--property=OOMPolicy=stop' "$MOCK_STATE/isolated-args"
grep -qx -- '--' "$MOCK_STATE/isolated-args"
[ "$(tail -n 2 "$MOCK_STATE/isolated-args" | head -n 1)" = 'example' ]
[ "$(tail -n 1 "$MOCK_STATE/isolated-args")" = 'argument with spaces' ]
grep -qx -- '--user show-environment' "$MOCK_STATE/manager-log"
rm "$MOCK_STATE/isolated-args"

echo "Checking absent systemd user manager fails without invoking systemd-run"
status=0
stderr="$(MOCK_MANAGER=absent "$script" example 2>&1 >/dev/null)" || status="$?"
[ "$status" -eq 1 ]
grep -Fq 'run-isolated requires a running systemd user manager.' <<< "$stderr"
[ ! -f "$MOCK_STATE/isolated-args" ]

echo "Application isolation checks passed"
