#!/usr/bin/env bash

set -euo pipefail

base="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
for command in tmux-plugins tmux-resurrect-guard; do
  if [ ! -x "$base/home_files/bin/$command" ]; then
    echo "Expected $command to be directly executable." >&2
    exit 1
  fi
done
workspace="$(mktemp -d "${TMPDIR:-/tmp}/tmux-guard-test-XXXXXXXX")"
trap 'rm -rf -- "$workspace"' EXIT
workspace="$(cd "$workspace" && pwd -P)"
export HOME="$workspace/home"
export MOCK_STATE="$workspace/state"
mkdir -p "$HOME/.tmux/plugins/tmux-resurrect/scripts" "$HOME/bin" "$MOCK_STATE" "$workspace/bin"
export PATH="$workspace/bin:$PATH"
guard="$base/home_files/bin/tmux-resurrect-guard"
storage="$HOME/.tmux/resurrect"
mkdir -p "$storage"
printf '%s' "$storage" > "$MOCK_STATE/directory"
touch "$MOCK_STATE/server"
date +%s > "$MOCK_STATE/started"
: > "$MOCK_STATE/log"

cat > "$workspace/bin/tmux" <<'SH'
#!/usr/bin/env bash
set -eu
printf '%s\n' "$*" >> "$MOCK_STATE/log"
case "$1" in
  -V) printf 'tmux 3.4\n' ;;
  has-session) test -f "$MOCK_STATE/server" ;;
  wait-for|bind-key) ;;
  display-message)
    if [ "${2:-}" = -p ]; then
      cat "$MOCK_STATE/started"
    else
      printf '%s\n' "${2:-}" >> "$MOCK_STATE/messages"
    fi
    ;;
  show-option)
    case "$3" in
      @resurrect-dir) cat "$MOCK_STATE/directory" ;;
      @dotfiles-resurrect-auto-restored) cat "$MOCK_STATE/marker" 2>/dev/null || true ;;
      @continuum-restore) cat "$MOCK_STATE/auto-restore" 2>/dev/null || true ;;
      @resurrect-capture-pane-contents) printf 'on' ;;
    esac
    ;;
  set-option)
    case "$3" in
      @resurrect-dir) printf '%s' "${4:-}" > "$MOCK_STATE/directory" ;;
      @dotfiles-resurrect-auto-restored) printf '%s' "$4" > "$MOCK_STATE/marker" ;;
      @continuum-restore) printf '%s' "$4" > "$MOCK_STATE/auto-restore" ;;
      @resurrect-save-script-path) printf '%s' "$4" > "$MOCK_STATE/save-path" ;;
      @resurrect-restore-script-path) printf '%s' "$4" > "$MOCK_STATE/restore-path" ;;
    esac
    ;;
  kill-server) rm "$MOCK_STATE/server" ;;
  *) echo "Unexpected mock tmux command: $*" >&2; exit 1 ;;
esac
SH
chmod +x "$workspace/bin/tmux"

cat > "$HOME/.tmux/plugins/tmux-resurrect/scripts/variables.sh" <<'SH'
:
SH
cat > "$HOME/.tmux/plugins/tmux-resurrect/scripts/helpers.sh" <<'SH'
resurrect_dir() { cat "$MOCK_STATE/directory"; }
SH
cat > "$HOME/.tmux/plugins/tmux-resurrect/scripts/save.sh" <<'SH'
#!/usr/bin/env bash
set -eu
directory="$(cat "$MOCK_STATE/directory")"
case "${MOCK_SAVE:-valid}" in
  failure) exit 1 ;;
  empty) : > "$directory/tmux_resurrect_test.txt" ;;
  malformed) printf 'pane\tbroken\n' > "$directory/tmux_resurrect_test.txt" ;;
  valid|empty-title|mixed-malformed|corrupt-archive|invalid-tar)
    if [ "${MOCK_SAVE:-valid}" = empty-title ]; then
      printf 'pane\t%s\t0\t1\t:*\t0\t:/tmp\t1\tbash\t12345\t:\n' "${MOCK_SESSION:-0}" > "$directory/tmux_resurrect_test.txt"
    else
      printf 'pane\t%s\t0\t1\t:*\t0\ttitle\t:/tmp\t1\tbash\t:\n' "${MOCK_SESSION:-0}" > "$directory/tmux_resurrect_test.txt"
      if [ "${MOCK_SAVE:-valid}" = mixed-malformed ]; then
        printf 'pane\tbroken\n' >> "$directory/tmux_resurrect_test.txt"
      fi
    fi
    printf 'window\t%s\t0\t:bash\t1\t:*\t80x24\t:\n' "${MOCK_SESSION:-0}" >> "$directory/tmux_resurrect_test.txt"
    mkdir -p "$directory/save/pane_contents"
    printf '%s\n' "${MOCK_CONTENTS:-contents}" > "$directory/save/pane_contents/pane-0:0.0"
    tar -czf "$directory/pane_contents.tar.gz" -C "$directory/save" ./pane_contents
    if [ "${MOCK_SAVE:-valid}" = corrupt-archive ]; then
      printf 'broken' > "$directory/pane_contents.tar.gz"
    elif [ "${MOCK_SAVE:-valid}" = invalid-tar ]; then
      printf 'not a tar archive\n' | gzip > "$directory/pane_contents.tar.gz"
    fi
    ;;
esac
ln -s tmux_resurrect_test.txt "$directory/last"
SH
cat > "$HOME/.tmux/plugins/tmux-resurrect/scripts/restore.sh" <<'SH'
#!/usr/bin/env bash
cat "$MOCK_STATE/directory" >> "$MOCK_STATE/restores"
printf '\n' >> "$MOCK_STATE/restores"
SH

assert_clean() {
  [ "$(cat "$MOCK_STATE/directory")" = "$storage" ]
  for directory in "$storage"/.save-*; do
    [ ! -e "$directory" ]
  done
}

echo "Checking invalid restores keep the fresh session"
for contents in empty malformed; do
  case "$contents" in
    empty) : > "$storage/invalid.txt" ;;
    malformed) printf 'pane\tbroken\n' > "$storage/invalid.txt" ;;
  esac
  rm -f "$storage/last"
  ln -s invalid.txt "$storage/last"
  bash "$guard" restore
  [ ! -e "$MOCK_STATE/restores" ]
  [ -f "$MOCK_STATE/server" ]
done

echo "Checking atomic save and archive-aware restore"
bash "$guard" save
pointer="$(readlink "$storage/last")"
case "$pointer" in .snapshot-*/tmux_resurrect_test.txt) ;; *) exit 1 ;; esac
tar -tzf "$storage/${pointer%/*}/pane_contents.tar.gz" >/dev/null
assert_clean
echo "Checking unchanged layouts refresh contents without accumulating snapshots"
MOCK_CONTENTS=updated bash "$guard" save
[ "$(readlink "$storage/last")" = "$pointer" ]
[ "$(tar -xzOf "$storage/${pointer%/*}/pane_contents.tar.gz" ./pane_contents/pane-0:0.0)" = updated ]
assert_clean
bash "$guard" restore
[ "$(cat "$MOCK_STATE/restores")" = "$storage/${pointer%/*}" ]
assert_clean

echo "Checking failed and empty saves preserve the last good snapshot"
for mode in failure empty malformed corrupt-archive invalid-tar; do
  : > "$MOCK_STATE/messages"
  rm -f "$storage/.last-save-error"
  if MOCK_SAVE="$mode" bash "$guard" save; then
    echo "Expected $mode save to fail." >&2
    exit 1
  fi
  [ "$(readlink "$storage/last")" = "$pointer" ]
  [ -s "$MOCK_STATE/messages" ]
  [ -s "$storage/.last-save-error" ]
  assert_clean
done

echo "Checking empty-title and partially malformed pane lines still save"
for mode in empty-title mixed-malformed; do
  MOCK_SAVE="$mode" bash "$guard" save
  new_pointer="$(readlink "$storage/last")"
  [ "$new_pointer" != "$pointer" ]
  pointer="$new_pointer"
  [ ! -e "$storage/.last-save-error" ]
  assert_clean
done

echo "Checking automatic restore is deduplicated but manual restore is not"
: > "$MOCK_STATE/restores"
bash "$guard" restore-auto
bash "$guard" restore-auto
[ "$(wc -l < "$MOCK_STATE/restores")" -eq 1 ]
bash "$guard" restore
[ "$(wc -l < "$MOCK_STATE/restores")" -eq 2 ]

echo "Checking a stopped server does not save or fail"
rm "$MOCK_STATE/server"
: > "$MOCK_STATE/log"
bash "$guard" save
bash "$guard" stop
[ "$(readlink "$storage/last")" = "$pointer" ]
! grep -q 'wait-for\|kill-server' "$MOCK_STATE/log"

echo "Checking service stop still stops the server after a save failure"
touch "$MOCK_STATE/server"
if MOCK_SAVE=failure bash "$guard" stop; then
  echo "Expected a genuine save failure to remain visible." >&2
  exit 1
fi
[ ! -f "$MOCK_STATE/server" ]
[ "$(readlink "$storage/last")" = "$pointer" ]
assert_clean

echo "Checking retention removes only aged managed generations beyond five backups"
real_find="$(command -v find)"
export REAL_FIND="$real_find"
cat > "$workspace/bin/find" <<'SH'
#!/usr/bin/env bash
for argument in "$@"; do
  if [ "$argument" = -maxdepth ]; then
    echo "find: -maxdepth is not supported on macOS" >&2
    exit 1
  fi
done
exec "$REAL_FIND" "$@"
SH
chmod +x "$workspace/bin/find"
touch "$MOCK_STATE/server"
for day in 01 02 03 04 05 06; do
  directory="$storage/.snapshot-202001${day}T000000-old"
  mkdir "$directory"
  touch -t 202001010000 "$directory"
done
MOCK_SESSION=fresh bash "$guard" save
[ ! -d "$storage/.snapshot-20200101T000000-old" ]
[ -f "$storage/invalid.txt" ]
[ -f "$storage/$pointer" ]
pointer="$(readlink "$storage/last")"
count=0
for directory in "$storage"/.snapshot-*; do count=$((count + 1)); done
[ "$count" -eq 5 ]
assert_clean

echo "Checking a healthy service stop saves and exits successfully"
bash "$guard" stop
[ ! -f "$MOCK_STATE/server" ]
assert_clean

echo "Checking TPM startup disables restore until guards are installed"
touch "$MOCK_STATE/server"
mkdir -p "$HOME/.tmux/plugins/tpm" "$HOME/.tmux/plugins/tmux-continuum/scripts"
cat > "$HOME/.tmux/plugins/tpm/tpm" <<'SH'
[ "$(cat "$MOCK_STATE/auto-restore")" = off ]
SH
cat > "$HOME/.tmux/plugins/tmux-continuum/scripts/continuum_restore.sh" <<'SH'
[ "$(cat "$MOCK_STATE/auto-restore")" = on ]
[ "$(cat "$MOCK_STATE/restore-path")" = "$HOME/bin/tmux-resurrect-restore" ]
SH
printf 'on' > "$MOCK_STATE/auto-restore"
date +%s > "$MOCK_STATE/started"
bash "$base/home_files/bin/tmux-plugins"
[ "$(cat "$MOCK_STATE/save-path")" = "$HOME/bin/tmux-resurrect-save" ]
grep -q 'bind-key C-r run-shell .* restore$' "$MOCK_STATE/log"

echo "Checking role setup reloads the drop-in without restarting tmux"
cat > "$workspace/bin/systemctl" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$MOCK_STATE/manager-log"
test "${MOCK_MANAGER:-running}" = running
SH
chmod +x "$workspace/bin/systemctl"
mkdir -p "$HOME/.tmux/plugins/tpm/bin" "$HOME/.config/systemd/user/tmux.service.d"
printf '#!/usr/bin/env bash\n:\n' > "$HOME/.tmux/plugins/tpm/bin/install_plugins"
chmod +x "$HOME/.tmux/plugins/tpm/bin/install_plugins"
cp "$base/home_files/bin/tmux-plugins" "$HOME/bin/tmux-plugins"
chmod +x "$HOME/bin/tmux-plugins"
touch "$HOME/.config/systemd/user/tmux.service.d/resurrect.conf"
bash "$base/helpers/tmux_setup.sh"
grep -qx -- '--user daemon-reload' "$MOCK_STATE/manager-log"
[ -f "$MOCK_STATE/server" ]

echo "tmux recovery checks passed"
