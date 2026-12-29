#!/usr/bin/env bash

set -euo pipefail

base="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
for command in tmux-plugins tmux-resurrect-guard; do
  [ -x "$base/home_files/bin/$command" ] || { echo "Expected $command to be executable." >&2; exit 1; }
done
workspace="$(mktemp -d "${TMPDIR:-/tmp}/tmux-guard-test-XXXXXXXX")"
trap 'rm -rf -- "$workspace"' EXIT
workspace="$(cd "$workspace" && pwd -P)"
unset TMUX
export HOME="$workspace/home" MOCK_STATE="$workspace/state" PATH="$workspace/bin:$PATH"
mkdir -p "$HOME/.tmux/plugins/tmux-resurrect/scripts" "$HOME/bin" "$MOCK_STATE" "$workspace/bin"
guard="$base/home_files/bin/tmux-resurrect-guard"
ln -s "$guard" "$HOME/bin/tmux-resurrect-save"
ln -s "$guard" "$HOME/bin/tmux-resurrect-restore"
storage="$HOME/.tmux/resurrect"
mkdir -p "$storage"
printf '%s' "$storage" > "$MOCK_STATE/directory"
printf 'on' > "$MOCK_STATE/capture"
: > "$MOCK_STATE/delete-after"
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
  bind-key) ;;
  display-message)
    if [ "${2:-}" = -p ]; then cat "$MOCK_STATE/started"; else printf '%s\n' "${2:-}" >> "$MOCK_STATE/messages"; fi ;;
  show-option)
    case "$3" in
      @resurrect-dir) cat "$MOCK_STATE/directory" 2>/dev/null || true ;;
      @dotfiles-resurrect-auto-restored) cat "$MOCK_STATE/marker" 2>/dev/null || true ;;
      @continuum-restore) cat "$MOCK_STATE/auto-restore" 2>/dev/null || true ;;
      @resurrect-capture-pane-contents) cat "$MOCK_STATE/capture" ;;
      @resurrect-delete-backup-after) cat "$MOCK_STATE/delete-after" 2>/dev/null || true ;;
    esac ;;
  set-option)
    if [ "${2:-}" = -gu ] && [ "${3:-}" = @resurrect-dir ]; then
      rm -f "$MOCK_STATE/directory"
    else
      case "$3" in
        @resurrect-dir) printf '%s' "${4:-}" > "$MOCK_STATE/directory" ;;
        @dotfiles-resurrect-auto-restored) printf '%s' "$4" > "$MOCK_STATE/marker" ;;
        @continuum-restore) printf '%s' "$4" > "$MOCK_STATE/auto-restore" ;;
        @resurrect-save-script-path) printf '%s' "$4" > "$MOCK_STATE/save-path" ;;
        @resurrect-restore-script-path) printf '%s' "$4" > "$MOCK_STATE/restore-path" ;;
      esac
    fi ;;
  kill-server) rm "$MOCK_STATE/server" ;;
  *) echo "Unexpected mock tmux command: $*" >&2; exit 1 ;;
esac
SH
chmod +x "$workspace/bin/tmux"

printf ':\n' > "$HOME/.tmux/plugins/tmux-resurrect/scripts/variables.sh"
cat > "$HOME/.tmux/plugins/tmux-resurrect/scripts/helpers.sh" <<'SH'
resurrect_dir() { [ -s "$MOCK_STATE/directory" ] && cat "$MOCK_STATE/directory" || printf '%s' "$HOME/.tmux/resurrect"; }
SH
cat > "$HOME/.tmux/plugins/tmux-resurrect/scripts/save.sh" <<'SH'
#!/usr/bin/env bash
set -eu
printf '%s\n' "${1:-<interactive>}" >> "$MOCK_STATE/save-args"
dir="$(cat "$MOCK_STATE/directory")"
mode="${MOCK_SAVE:-valid}"
case "$mode" in
  failure) exit 1 ;;
  empty) : > "$dir/tmux_resurrect_test.txt" ;;
  malformed) printf 'pane\tbroken\n' > "$dir/tmux_resurrect_test.txt" ;;
  *)
    if [ "$mode" = empty-title ]; then
      printf 'pane\t%s\t0\t1\t:*\t0\t:/tmp\t1\tbash\t12345\t:\n' "${MOCK_SESSION:-0}" > "$dir/tmux_resurrect_test.txt"
    else
      printf 'pane\t%s\t0\t1\t:*\t0\ttitle\t:/tmp\t1\tbash\t:\n' "${MOCK_SESSION:-0}" > "$dir/tmux_resurrect_test.txt"
      [ "$mode" = mixed-malformed ] && printf 'pane\tbroken\n' >> "$dir/tmux_resurrect_test.txt"
    fi
    printf 'window\t%s\t0\t:bash\t1\t:*\t80x24\t:\n' "${MOCK_SESSION:-0}" >> "$dir/tmux_resurrect_test.txt"
    if [ "$mode" != no-archive ]; then
      mkdir -p "$dir/save/pane_contents"
      printf '%s\n' "${MOCK_CONTENTS:-contents}" > "$dir/save/pane_contents/pane-0:0.0"
      tar -czf "$dir/pane_contents.tar.gz" -C "$dir/save" ./pane_contents
      [ "$mode" = corrupt-archive ] && printf 'broken' > "$dir/pane_contents.tar.gz"
      [ "$mode" = invalid-tar ] && printf 'not a tar archive\n' | gzip > "$dir/pane_contents.tar.gz"
    fi ;;
esac
if [ "$mode" = unlinked-last ]; then mv "$dir/tmux_resurrect_test.txt" "$dir/last"; else ln -s tmux_resurrect_test.txt "$dir/last"; fi
SH
printf '#!/usr/bin/env bash\ncat "$MOCK_STATE/directory" >> "$MOCK_STATE/restores"\nprintf "\\n" >> "$MOCK_STATE/restores"\n' \
  > "$HOME/.tmux/plugins/tmux-resurrect/scripts/restore.sh"

assert_clean() {
  [ "$(cat "$MOCK_STATE/directory")" = "$storage" ]
  for directory in "$storage"/.save-*; do [ ! -e "$directory" ]; done
  [ ! -e "$HOME/.tmux/.dotfiles-resurrect.lock" ]
}
expect_fail() { if "$@"; then echo "Expected failure: $*" >&2; exit 1; fi; }

echo "Checking invalid restores keep the fresh session"
for contents in '' $'pane\tbroken\n'; do
  printf '%s' "$contents" > "$storage/invalid.txt"
  ln -sf invalid.txt "$storage/last"
  bash "$guard" restore
  [ ! -e "$MOCK_STATE/restores" ] && [ -f "$MOCK_STATE/server" ]
done

echo "Checking atomic save, archive-aware restore, symlinks, and legacy migration"
: > "$MOCK_STATE/save-args"
bash "$guard" save
[ "$(tail -n 1 "$MOCK_STATE/save-args")" = '<interactive>' ]
pointer="$(readlink "$storage/last")"
case "$pointer" in .snapshot-*/tmux_resurrect_test.txt) ;; *) exit 1 ;; esac
tar -tzf "$storage/${pointer%/*}/pane_contents.tar.gz" >/dev/null
assert_clean
rm -f "$storage/last"
printf 'pane\tlegacy\t0\t1\t:*\t0\ttitle\t:/tmp\t1\tbash\t:\n' > "$storage/last"
MOCK_SESSION=symlink-save "$HOME/bin/tmux-resurrect-save" quiet
[ "$(tail -n 1 "$MOCK_STATE/save-args")" = quiet ] && [ -L "$storage/last" ]
pointer="$(readlink "$storage/last")"
set -- "$storage"/tmux_resurrect_previous-*.txt
[ "$#" -eq 1 ] && [ -f "$1" ]
assert_clean
MOCK_SESSION=symlink-save MOCK_CONTENTS=updated bash "$guard" save
[ "$(readlink "$storage/last")" = "$pointer" ]
[ "$(tar -xzOf "$storage/${pointer%/*}/pane_contents.tar.gz" ./pane_contents/pane-0:0.0)" = updated ]
assert_clean
bash "$guard" restore
[ "$(cat "$MOCK_STATE/restores")" = "$storage/${pointer%/*}" ]
assert_clean

echo "Checking capture-off saves and custom @resurrect-dir restoration"
custom_storage="$workspace/custom-resurrect"
mkdir -p "$custom_storage"
printf '%s' "$custom_storage" > "$MOCK_STATE/directory"
printf 'off' > "$MOCK_STATE/capture"
MOCK_SAVE=no-archive MOCK_SESSION=custom bash "$guard" save
[ "$(cat "$MOCK_STATE/directory")" = "$custom_storage" ] && [ -L "$custom_storage/last" ]
expect_fail env MOCK_SAVE=failure bash "$guard" save
[ "$(cat "$MOCK_STATE/directory")" = "$custom_storage" ]
printf '%s' "$storage" > "$MOCK_STATE/directory"
printf 'on' > "$MOCK_STATE/capture"
assert_clean

echo "Checking failed, partial, and corrupt saves preserve last good snapshot"
for mode in failure empty malformed mixed-malformed corrupt-archive invalid-tar; do
  : > "$MOCK_STATE/messages"
  rm -f "$storage/.last-save-error"
  expect_fail env MOCK_SAVE="$mode" bash "$guard" save
  [ "$(readlink "$storage/last")" = "$pointer" ]
  [ -s "$MOCK_STATE/messages" ] && [ -s "$storage/.last-save-error" ]
  assert_clean
done

echo "Checking empty-title pane lines normalize cleanly and stale locks recover"
mkdir -p "$HOME/.tmux/.dotfiles-resurrect.lock"
printf '999999\n' > "$HOME/.tmux/.dotfiles-resurrect.lock/pid"
MOCK_SAVE=empty-title bash "$guard" save
new_pointer="$(readlink "$storage/last")"
[ "$new_pointer" != "$pointer" ] && pointer="$new_pointer"
grep -Fq $'pane\t0\t0\t1\t:*\t0\t-\t:/tmp\t1\tbash\t:' "$storage/$pointer"
[ ! -e "$storage/.last-save-error" ]
assert_clean

echo "Checking automatic restore deduplication and stopped-server no-op"
: > "$MOCK_STATE/restores"
"$HOME/bin/tmux-resurrect-restore"
"$HOME/bin/tmux-resurrect-restore"
[ "$(wc -l < "$MOCK_STATE/restores")" -eq 1 ]
bash "$guard" restore
[ "$(wc -l < "$MOCK_STATE/restores")" -eq 2 ]
rm "$MOCK_STATE/server"
: > "$MOCK_STATE/log"
bash "$guard" save
bash "$guard" stop
[ "$(readlink "$storage/last")" = "$pointer" ]
if grep -Eq 'kill-server|set-option' "$MOCK_STATE/log"; then
  echo "Unexpected tmux mutation for stopped server." >&2; exit 1
fi

echo "Checking service stop handles save, publication, and prepare failures"
for mode in failure unlinked-last; do
  touch "$MOCK_STATE/server"
  expect_fail env MOCK_SAVE="$mode" MOCK_SESSION="stop-$mode" bash "$guard" stop
  [ ! -f "$MOCK_STATE/server" ] && [ "$(readlink "$storage/last")" = "$pointer" ]
  assert_clean
done
touch "$MOCK_STATE/server"
mv "$HOME/.tmux/plugins/tmux-resurrect/scripts/helpers.sh" "$workspace/helpers.sh.bak"
expect_fail bash "$guard" stop
[ ! -f "$MOCK_STATE/server" ] && [ "$(readlink "$storage/last")" = "$pointer" ]
mv "$workspace/helpers.sh.bak" "$HOME/.tmux/plugins/tmux-resurrect/scripts/helpers.sh"
assert_clean

echo "Checking retention prunes aged managed and legacy backups beyond five"
export REAL_FIND="$(command -v find)"
cat > "$workspace/bin/find" <<'SH'
#!/usr/bin/env bash
for arg in "$@"; do [ "$arg" != -maxdepth ] || { echo "find: -maxdepth unsupported on macOS" >&2; exit 1; }; done
exec "$REAL_FIND" "$@"
SH
chmod +x "$workspace/bin/find"
touch "$MOCK_STATE/server"
for day in 01 02 03 04 05 06; do
  mkdir "$storage/.snapshot-202001${day}T000000-old"
  touch -t 202001010000 "$storage/.snapshot-202001${day}T000000-old"
done
printf 'pane\tlegacy\t0\t1\t:*\t0\ttitle\t:/tmp\t1\tbash\t:\n' > "$storage/tmux_resurrect_20200101T000000.txt"
touch -t 202001010000 "$storage/tmux_resurrect_20200101T000000.txt"
printf 'pane\tmidage\t0\t1\t:*\t0\ttitle\t:/tmp\t1\tbash\t:\n' > "$storage/tmux_resurrect_20200102T000000.txt"
midage_stamp="$(date -u -d '15 days ago' +%Y%m%d%H%M 2>/dev/null || date -u -v-15d +%Y%m%d%H%M)"
touch -t "$midage_stamp" "$storage/tmux_resurrect_20200102T000000.txt"
printf 'pane\trecent\t0\t1\t:*\t0\ttitle\t:/tmp\t1\tbash\t:\n' > "$storage/tmux_resurrect_20990101T000000.txt"
printf '10' > "$MOCK_STATE/delete-after"
MOCK_SESSION=fresh bash "$guard" save
[ ! -d "$storage/.snapshot-20200101T000000-old" ]
[ ! -e "$storage/tmux_resurrect_20200101T000000.txt" ] && [ ! -e "$storage/tmux_resurrect_20200102T000000.txt" ]
[ -f "$storage/tmux_resurrect_20990101T000000.txt" ] && [ -f "$storage/invalid.txt" ] && [ -f "$storage/$pointer" ]
pointer="$(readlink "$storage/last")"
set -- "$storage"/.snapshot-*
[ "$#" -eq 5 ]
: > "$MOCK_STATE/delete-after"
assert_clean
bash "$guard" stop
[ ! -f "$MOCK_STATE/server" ] && assert_clean

echo "Checking serialized TPM startup and role setup drop-in reload"
touch "$MOCK_STATE/server"
mkdir -p "$HOME/.tmux/plugins/tpm/bin" "$HOME/.tmux/plugins/tmux-continuum/scripts" "$HOME/.config/systemd/user/tmux.service.d"
cat > "$HOME/.tmux/plugins/tpm/tpm" <<'SH'
[ "$(cat "$MOCK_STATE/auto-restore")" = off ]
sleep 0.1
SH
cat > "$HOME/.tmux/plugins/tmux-continuum/scripts/continuum_restore.sh" <<'SH'
[ "$(cat "$MOCK_STATE/auto-restore")" = on ]
[ "$(cat "$MOCK_STATE/restore-path")" = "$HOME/bin/tmux-resurrect-restore" ]
SH
printf 'on' > "$MOCK_STATE/auto-restore"
date +%s > "$MOCK_STATE/started"
bash "$base/home_files/bin/tmux-plugins" & p1=$!
bash "$base/home_files/bin/tmux-plugins" & p2=$!
wait "$p1" "$p2"
[ "$(cat "$MOCK_STATE/auto-restore")" = on ]
[ "$(cat "$MOCK_STATE/save-path")" = "$HOME/bin/tmux-resurrect-save" ]
grep -q 'bind-key C-r run-shell .* restore$' "$MOCK_STATE/log"

cat > "$workspace/bin/systemctl" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$MOCK_STATE/manager-log"
test "${MOCK_MANAGER:-running}" = running
SH
chmod +x "$workspace/bin/systemctl"
cp "$base/home_files/bin/tmux-plugins" "$HOME/bin/tmux-plugins"
chmod +x "$HOME/bin/tmux-plugins"
touch "$HOME/.config/systemd/user/tmux.service.d/resurrect.conf"
: > "$MOCK_STATE/manager-log"
bash "$base/helpers/tmux_setup.sh"
grep -qx -- '--user daemon-reload' "$MOCK_STATE/manager-log" && [ -f "$MOCK_STATE/server" ]
printf '#!/usr/bin/env bash\n:\n' > "$HOME/.tmux/plugins/tpm/bin/install_plugins"
chmod +x "$HOME/.tmux/plugins/tpm/bin/install_plugins"
: > "$MOCK_STATE/manager-log"
bash "$base/helpers/tmux_setup.sh"
grep -qx -- '--user daemon-reload' "$MOCK_STATE/manager-log" && [ -f "$MOCK_STATE/server" ]

echo "tmux recovery checks passed"
