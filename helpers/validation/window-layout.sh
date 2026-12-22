#!/usr/bin/env bash

# Sourced by helpers/validate.sh; definitions only.
# Depends on lifecycle.sh and the repository root set by the entry point.

check_window_layout_storage_permissions() {
  status "Checking window-layout storage permissions"
  local tmp_home
  local tmp_bin
  local symlink_home
  local symlink_target
  local symlink_output
  local hardlink_home
  local hardlink_target
  local hardlink_file
  local hardlink_content
  local hardlink_mode
  local hardlink_output
  local runtime_home
  local runtime_root
  local runtime_target
  local runtime_target_mode
  local runtime_target_entries
  local runtime_output
  local backup_target
  local backup_target_mode
  local backup_target_entries
  local backup_output

  tmp_home="$(validation_workspace window-layout-permissions-home)"
  tmp_bin="$(validation_workspace window-layout-permissions-bin)"
  mkdir -p "${tmp_home}/.window-layouts"
  printf '%s\n' '[]' \
    > "${tmp_home}/.window-layouts/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  chmod 755 "${tmp_home}/.window-layouts"
  chmod 644 "${tmp_home}/.window-layouts/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  symlink_target="${tmp_home}/symlink-target"
  printf '%s\n' '[]' > "${symlink_target}"
  ln -s "${symlink_target}" \
    "${tmp_home}/.window-layouts/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"

  for command in yabai osascript; do
    cat > "${tmp_bin}/${command}" <<'SH'
#!/usr/bin/env bash
exit 0
SH
  done
  cat > "${tmp_bin}/find" <<'SH'
#!/usr/bin/env bash
echo "find: -maxdepth: unknown primary or operator" >&2
exit 1
SH
  cat > "${tmp_bin}/swift" <<'SH'
#!/usr/bin/env bash
printf '%s\n' 'Built-in Display:1728x1117'
SH
  cat > "${tmp_bin}/md5" <<'SH'
#!/usr/bin/env bash
cat >/dev/null
printf '%s\n' 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb'
SH
  cat > "${tmp_bin}/xcode-select" <<'SH'
#!/usr/bin/env bash
[ "${1:-}" = "-p" ] || exit 1
printf '%s\n' '/Library/Developer/CommandLineTools'
SH
  chmod +x "${tmp_bin}/"*

  if ! HOME="${tmp_home}" PATH="${tmp_bin}:/usr/bin:/bin" \
    home_files/bin/window-layout list >/dev/null 2>&1; then
    echo "Expected window-layout list to run with fake macOS dependencies." >&2
    return 1
  fi

  python3 - "${tmp_home}/.window-layouts" <<'PY'
import os
import pathlib
import stat
import sys

layout_dir = pathlib.Path(sys.argv[1])
if stat.S_IMODE(layout_dir.stat().st_mode) != 0o700:
    raise SystemExit("window-layout state directory is not mode 0700")
for path in layout_dir.iterdir():
    if path.is_file() and not path.is_symlink() and stat.S_IMODE(path.stat().st_mode) != 0o600:
        raise SystemExit(f"window-layout state file is not mode 0600: {path.name}")
PY

  if ! symlink_output="$(
    HOME="${tmp_home}" PATH="${tmp_bin}:/usr/bin:/bin" \
      home_files/bin/window-layout list 2>&1
  )"; then
    echo "Expected list to ignore a symlinked layout entry safely." >&2
    echo "${symlink_output}" >&2
    return 1
  fi
  if printf '%s\n' "${symlink_output}" | grep -Fq "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"; then
    echo "Expected symlinked layout entries to be excluded from discovery." >&2
    return 1
  fi

  symlink_home="$(validation_workspace window-layout-symlink-home)"
  symlink_target="${symlink_home}-target"
  mkdir -p "${symlink_home}" "${symlink_target}"
  ln -s "${symlink_target}" "${symlink_home}/.window-layouts"
  if HOME="${symlink_home}" PATH="${tmp_bin}:/usr/bin:/bin" \
    home_files/bin/window-layout list >/dev/null 2>&1; then
    echo "Expected a symlinked window-layout storage directory to be rejected." >&2
    return 1
  fi

  hardlink_home="$(validation_workspace window-layout-hardlink-home)"
  hardlink_target="${hardlink_home}-outside"
  hardlink_file="${hardlink_home}/.window-layouts/cccccccccccccccccccccccccccccccc"
  mkdir -p "${hardlink_home}/.window-layouts"
  printf '%s\n' 'outside-hardlink-content' > "${hardlink_target}"
  chmod 644 "${hardlink_target}"
  ln "${hardlink_target}" "${hardlink_file}"
  hardlink_content="$(cat "${hardlink_target}")"
  hardlink_mode="$(python3 - "${hardlink_target}" <<'PY'
import pathlib
import stat
import sys

print(stat.S_IMODE(pathlib.Path(sys.argv[1]).stat().st_mode))
PY
)"
  if hardlink_output="$(
    HOME="${hardlink_home}" PATH="${tmp_bin}:/usr/bin:/bin" \
      home_files/bin/window-layout list 2>&1
  )"; then
    echo "Expected a hard-linked layout file to be rejected before chmod." >&2
    return 1
  fi
  if ! printf '%s\n' "${hardlink_output}" | grep -Fqi "hard-linked"; then
    echo "Expected hard-link rejection to identify the shared inode; got:" >&2
    echo "${hardlink_output}" >&2
    return 1
  fi
  if [ "$(cat "${hardlink_target}")" != "${hardlink_content}" ]; then
    echo "Expected the outside hard-link target content to remain unchanged." >&2
    return 1
  fi
  if [ "$(python3 - "${hardlink_target}" <<'PY'
import pathlib
import stat
import sys

print(stat.S_IMODE(pathlib.Path(sys.argv[1]).stat().st_mode))
PY
)" != "${hardlink_mode}" ]; then
    echo "Expected the outside hard-link target mode to remain unchanged." >&2
    return 1
  fi

  runtime_home="$(validation_workspace window-layout-runtime-symlink-home)"
  runtime_root="${runtime_home}/runtime"
  runtime_target="${runtime_home}/external-runtime"
  mkdir -p "${runtime_root}" "${runtime_target}"
  printf '%s\n' 'runtime-target-unchanged' > "${runtime_target}/marker"
  chmod 755 "${runtime_target}"
  runtime_target_mode="$(python3 - "${runtime_target}" <<'PY'
import pathlib
import stat
import sys

print(stat.S_IMODE(pathlib.Path(sys.argv[1]).stat().st_mode))
PY
)"
  runtime_target_entries="$(python3 - "${runtime_target}" <<'PY'
import pathlib
import sys

print("\n".join(sorted(path.name for path in pathlib.Path(sys.argv[1]).iterdir())))
PY
)"
  ln -s "${runtime_target}" "${runtime_root}/window-layout"
  if runtime_output="$(
    HOME="${runtime_home}" \
      PATH="${tmp_bin}:/usr/bin:/bin" \
      XDG_RUNTIME_DIR="${runtime_root}" \
      home_files/bin/window-layout schedule-restore 2>&1
  )"; then
    echo "Expected a symlinked RUNTIME_DIR to be rejected before scheduler writes." >&2
    return 1
  fi
  if ! printf '%s\n' "${runtime_output}" | grep -Fqi "symlinked window-layout runtime storage"; then
    echo "Expected runtime symlink rejection to identify RUNTIME_DIR; got:" >&2
    echo "${runtime_output}" >&2
    return 1
  fi
  if [ ! -L "${runtime_root}/window-layout" ] ||
    [ "$(cat "${runtime_target}/marker")" != "runtime-target-unchanged" ] ||
    [ "$(python3 - "${runtime_target}" <<'PY'
import pathlib
import sys

print("\n".join(sorted(path.name for path in pathlib.Path(sys.argv[1]).iterdir())))
PY
)" != "${runtime_target_entries}" ] ||
    [ "$(python3 - "${runtime_target}" <<'PY'
import pathlib
import stat
import sys

print(stat.S_IMODE(pathlib.Path(sys.argv[1]).stat().st_mode))
PY
)" != "${runtime_target_mode}" ]; then
    echo "Expected the external runtime target to remain untouched." >&2
    return 1
  fi

  backup_target="${tmp_home}/external-log-backup"
  printf '%s\n' 'backup-target-unchanged' > "${backup_target}"
  chmod 644 "${backup_target}"
  backup_target_mode="$(python3 - "${backup_target}" <<'PY'
import pathlib
import stat
import sys

print(stat.S_IMODE(pathlib.Path(sys.argv[1]).stat().st_mode))
PY
)"
  python3 - "${tmp_home}/.window-layouts/debug.log" <<'PY'
import pathlib
import sys

pathlib.Path(sys.argv[1]).write_bytes(b'x' * (1024 * 1024))
PY
  ln -s "${backup_target}" "${tmp_home}/.window-layouts/debug.log.1"
  if backup_output="$(
    HOME="${tmp_home}" PATH="${tmp_bin}:/usr/bin:/bin" \
      home_files/bin/window-layout list 2>&1
  )"; then
    echo "Expected a symlinked log backup to be rejected before rotation." >&2
    return 1
  fi
  if ! printf '%s\n' "${backup_output}" | grep -Fqi "symlinked backup"; then
    echo "Expected log-backup symlink rejection to identify the backup path; got:" >&2
    echo "${backup_output}" >&2
    return 1
  fi
  if [ ! -L "${tmp_home}/.window-layouts/debug.log.1" ] ||
    [ "$(cat "${backup_target}")" != "backup-target-unchanged" ] ||
    [ "$(python3 - "${backup_target}" <<'PY'
import pathlib
import stat
import sys

print(stat.S_IMODE(pathlib.Path(sys.argv[1]).stat().st_mode))
PY
)" != "${backup_target_mode}" ]; then
    echo "Expected the external file log-backup target to remain untouched." >&2
    return 1
  fi

  rm -f "${tmp_home}/.window-layouts/debug.log.1"
  backup_target="${tmp_home}/external-log-backup-directory"
  mkdir -p "${backup_target}"
  printf '%s\n' 'directory-marker-unchanged' > "${backup_target}/marker"
  chmod 755 "${backup_target}"
  backup_target_mode="$(python3 - "${backup_target}" <<'PY'
import pathlib
import stat
import sys

print(stat.S_IMODE(pathlib.Path(sys.argv[1]).stat().st_mode))
PY
)"
  backup_target_entries="$(python3 - "${backup_target}" <<'PY'
import pathlib
import sys

print("\n".join(sorted(path.name for path in pathlib.Path(sys.argv[1]).iterdir())))
PY
)"
  ln -s "${backup_target}" "${tmp_home}/.window-layouts/debug.log.1"
  if backup_output="$(
    HOME="${tmp_home}" PATH="${tmp_bin}:/usr/bin:/bin" \
      home_files/bin/window-layout list 2>&1
  )"; then
    echo "Expected a symlinked directory log backup to be rejected before rotation." >&2
    return 1
  fi
  if ! printf '%s\n' "${backup_output}" | grep -Fqi "symlinked backup"; then
    echo "Expected directory log-backup symlink rejection to identify the backup path; got:" >&2
    echo "${backup_output}" >&2
    return 1
  fi
  if [ ! -L "${tmp_home}/.window-layouts/debug.log.1" ] ||
    [ "$(cat "${backup_target}/marker")" != "directory-marker-unchanged" ] ||
    [ "$(python3 - "${backup_target}" <<'PY'
import pathlib
import sys

print("\n".join(sorted(path.name for path in pathlib.Path(sys.argv[1]).iterdir())))
PY
)" != "${backup_target_entries}" ] ||
    [ "$(python3 - "${backup_target}" <<'PY'
import pathlib
import stat
import sys

print(stat.S_IMODE(pathlib.Path(sys.argv[1]).stat().st_mode))
PY
)" != "${backup_target_mode}" ]; then
    echo "Expected the external directory log-backup target to remain untouched." >&2
    return 1
  fi
}

check_window_layout_runtime_log_rotation() {
  status "Checking window-layout runtime log rotation"
  local tmp_home
  local tmp_bin
  local runtime_root
  local runtime_dir
  local pid_file
  local worker_pid
  local external_target
  local hardlink_target
  local hardlink_content
  local hardlink_mode
  local nonregular_backup
  local nonregular_backup_content
  local output

  tmp_home="$(validation_workspace window-layout-runtime-log-home)"
  tmp_bin="$(validation_workspace window-layout-runtime-log-bin)"
  runtime_root="${tmp_home}/runtime"
  runtime_dir="${runtime_root}/window-layout"
  pid_file="${runtime_dir}/restore.pid"
  mkdir -p "${runtime_dir}" "${tmp_bin}" "${tmp_home}/.window-layouts"
  for command in yabai swift osascript md5; do
    cat > "${tmp_bin}/${command}" <<'SH'
#!/usr/bin/env bash
exit 0
SH
  done
  cat > "${tmp_bin}/xcode-select" <<'SH'
#!/usr/bin/env bash
[ "${1:-}" = "-p" ] || exit 1
printf '%s\n' '/Library/Developer/CommandLineTools'
SH
  chmod +x "${tmp_bin}/"*

  python3 - "${runtime_dir}/yabai.out.log" <<'PY'
import pathlib
import sys

pathlib.Path(sys.argv[1]).write_bytes(b"old-runtime-log\n" + b"x" * (1024 * 1024))
PY
  if ! output="$(
    HOME="${tmp_home}" PATH="${tmp_bin}:/usr/bin:/bin" \
      XDG_RUNTIME_DIR="${runtime_root}" \
      WINDOW_LAYOUT_RESTORE_DELAY=60 \
      home_files/bin/window-layout schedule-restore 2>&1
  )"; then
    echo "Expected schedule-restore to rotate an oversized runtime log." >&2
    echo "${output}" >&2
    return 1
  fi
  if [ ! -f "${runtime_dir}/yabai.out.log.1" ] ||
    [ -L "${runtime_dir}/yabai.out.log.1" ] ||
    [ "$(head -c 16 "${runtime_dir}/yabai.out.log.1")" != "old-runtime-log" ]; then
    echo "Expected the oversized runtime log to move to a regular .1 backup." >&2
    return 1
  fi
  if [ ! -f "${runtime_dir}/yabai.out.log" ] ||
    [ "$(wc -c < "${runtime_dir}/yabai.out.log.1" | tr -d ' ')" -lt 1048576 ]; then
    echo "Expected a new active runtime log and a complete rotated backup." >&2
    return 1
  fi
  read -r worker_pid _ < "${pid_file}"
  kill "${worker_pid}" 2>/dev/null || true

  external_target="${tmp_home}/external-runtime-log-backup"
  printf '%s\n' 'runtime-backup-target-unchanged' > "${external_target}"
  rm -f "${runtime_dir}/yabai.out.log" "${runtime_dir}/yabai.out.log.1"
  python3 - "${runtime_dir}/yabai.out.log" <<'PY'
import pathlib
import sys

pathlib.Path(sys.argv[1]).write_bytes(b"x" * (1024 * 1024))
PY
  ln -s "${external_target}" "${runtime_dir}/yabai.out.log.1"
  if output="$(
    HOME="${tmp_home}" PATH="${tmp_bin}:/usr/bin:/bin" \
      XDG_RUNTIME_DIR="${runtime_root}" \
      WINDOW_LAYOUT_RESTORE_DELAY=60 \
      home_files/bin/window-layout schedule-restore 2>&1
  )"; then
    echo "Expected runtime log rotation to reject a symlinked backup." >&2
    return 1
  fi
  if ! printf '%s\n' "${output}" | grep -Fqi "symlinked"; then
    echo "Expected symlinked runtime backup rejection to be explicit; got:" >&2
    echo "${output}" >&2
    return 1
  fi
  if [ ! -L "${runtime_dir}/yabai.out.log.1" ] ||
    [ "$(cat "${external_target}")" != "runtime-backup-target-unchanged" ]; then
    echo "Expected the external runtime backup target to remain untouched." >&2
    return 1
  fi

  rm -f "${runtime_dir}/yabai.out.log.1"
  hardlink_target="${tmp_home}/external-runtime-log"
  printf '%s\n' 'runtime-hardlink-target-unchanged' > "${hardlink_target}"
  chmod 644 "${hardlink_target}"
  hardlink_content="$(cat "${hardlink_target}")"
  hardlink_mode="$(python3 - "${hardlink_target}" <<'PY'
import pathlib
import stat
import sys

print(stat.S_IMODE(pathlib.Path(sys.argv[1]).stat().st_mode))
PY
)"
  rm -f "${runtime_dir}/yabai.out.log"
  ln "${hardlink_target}" "${runtime_dir}/yabai.out.log"
  if output="$(
    HOME="${tmp_home}" PATH="${tmp_bin}:/usr/bin:/bin" \
      XDG_RUNTIME_DIR="${runtime_root}" \
      WINDOW_LAYOUT_RESTORE_DELAY=60 \
      home_files/bin/window-layout schedule-restore 2>&1
  )"; then
    echo "Expected runtime log rotation to reject a hard-linked active log." >&2
    return 1
  fi
  if ! printf '%s\n' "${output}" | grep -Fqi "hard-linked"; then
    echo "Expected hard-linked active runtime-log rejection to be explicit; got:" >&2
    echo "${output}" >&2
    return 1
  fi
  if [ "$(cat "${hardlink_target}")" != "${hardlink_content}" ] ||
    [ "$(python3 - "${hardlink_target}" <<'PY'
import pathlib
import stat
import sys

print(stat.S_IMODE(pathlib.Path(sys.argv[1]).stat().st_mode))
PY
)" != "${hardlink_mode}" ] ||
    [ ! -f "${runtime_dir}/yabai.out.log" ] ||
    [ "$(cat "${runtime_dir}/yabai.out.log")" != "${hardlink_content}" ]; then
    echo "Expected a hard-linked active runtime log and its target to remain unchanged." >&2
    return 1
  fi

  rm -f "${runtime_dir}/yabai.out.log"
  nonregular_backup="${runtime_dir}/yabai.out.log.1"
  mkdir -p "${runtime_dir}/yabai.out.log"
  printf '%s\n' 'non-regular-active-marker' > "${runtime_dir}/yabai.out.log/marker"
  printf '%s\n' 'non-regular-backup-unchanged' > "${nonregular_backup}"
  nonregular_backup_content="$(cat "${nonregular_backup}")"
  if output="$(
    HOME="${tmp_home}" PATH="${tmp_bin}:/usr/bin:/bin" \
      XDG_RUNTIME_DIR="${runtime_root}" \
      WINDOW_LAYOUT_RESTORE_DELAY=60 \
      home_files/bin/window-layout schedule-restore 2>&1
  )"; then
    echo "Expected runtime log rotation to reject a non-regular active log." >&2
    return 1
  fi
  if ! printf '%s\n' "${output}" | grep -Fqi "non-regular"; then
    echo "Expected non-regular active runtime-log rejection to be explicit; got:" >&2
    echo "${output}" >&2
    return 1
  fi
  if [ ! -d "${runtime_dir}/yabai.out.log" ] ||
    [ "$(cat "${runtime_dir}/yabai.out.log/marker")" != "non-regular-active-marker" ] ||
    [ "$(cat "${nonregular_backup}")" != "${nonregular_backup_content}" ]; then
    echo "Expected non-regular active log validation to leave all log state unchanged." >&2
    return 1
  fi
}

check_window_layout_partial_display_restore() {
  status "Checking window-layout partial-display restore"
  local tmp_home
  local tmp_bin
  local layout_id="cccccccccccccccccccccccccccccccc"
  local state_file
  local output

  tmp_home="$(validation_workspace window-layout-partial-home)"
  tmp_bin="$(validation_workspace window-layout-partial-bin)"
  state_file="${tmp_home}/osascript-ran"
  mkdir -p "${tmp_home}/.window-layouts"
  cat > "${tmp_home}/.window-layouts/${layout_id}" <<'JSON'
[
  {
    "app": "DisconnectedApp",
    "title": "Missing display window",
    "yabai_window_id": 41,
    "window_frame": {"x": 0, "y": 0, "w": 800, "h": 600},
    "display": "Disconnected",
    "display_uuid": "missing-uuid",
    "display_slot": 0,
    "display_key": "uuid:missing-uuid",
    "fullscreen": false
  },
  {
    "app": "TestApp",
    "title": "Movable window",
    "yabai_window_id": 42,
    "window_frame": {"x": 2040, "y": 100, "w": 900, "h": 700},
    "display": "Connected",
    "display_uuid": "connected-uuid",
    "display_slot": 1,
    "display_key": "uuid:connected-uuid",
    "fullscreen": false
  }
]
JSON

  cat > "${tmp_bin}/swift" <<'SH'
#!/usr/bin/env bash
printf '%s\n' '[{"name":"Connected","uuid":"connected-uuid","display_id":1,"x":0,"y":0,"w":1920,"h":1080,"slot":0},{"name":"Source","uuid":"source-uuid","display_id":2,"x":1920,"y":0,"w":1920,"h":1080,"slot":1}]'
SH
  cat > "${tmp_bin}/yabai" <<'SH'
#!/usr/bin/env bash
case "$*" in
  "-m query --displays")
    printf '%s\n' '[{"index":1,"uuid":"connected-uuid","frame":{"x":0,"y":0,"w":1920,"h":1080}},{"index":2,"uuid":"source-uuid","frame":{"x":1920,"y":0,"w":1920,"h":1080}}]'
    ;;
  "-m query --windows")
    printf '%s\n' '[{"id":42,"app":"TestApp","title":"Movable window","display":2,"frame":{"x":2040,"y":100,"w":900,"h":700},"is-native-fullscreen":false}]'
    ;;
  "-m query --windows --window 42")
    if [ -f "${WINDOW_LAYOUT_TEST_STATE}" ]; then
      printf '%s\n' '{"id":42,"display":1,"is-native-fullscreen":false}'
    else
      printf '%s\n' '{"id":42,"display":2,"is-native-fullscreen":false}'
    fi
    ;;
  *)
    exit 1
    ;;
esac
SH
  cat > "${tmp_bin}/osascript" <<'SH'
#!/usr/bin/env bash
case "${2:-}" in
  *"set bounds of w to {260, 90, 1660, 990}"*)
    printf '%s\n' 'expected-bounds-move' > "${WINDOW_LAYOUT_TEST_STATE}"
    ;;
esac
printf '%s\n' 'ok'
SH
  cat > "${tmp_bin}/md5" <<'SH'
#!/usr/bin/env bash
cat >/dev/null
printf '%s\n' 'dddddddddddddddddddddddddddddddd'
SH
  cat > "${tmp_bin}/xcode-select" <<'SH'
#!/usr/bin/env bash
[ "${1:-}" = "-p" ] || exit 1
printf '%s\n' '/Library/Developer/CommandLineTools'
SH
  chmod +x "${tmp_bin}/"*

  if ! output="$(
    HOME="${tmp_home}" \
      PATH="${tmp_bin}:/usr/bin:/bin" \
      WINDOW_LAYOUT_TEST_STATE="${state_file}" \
      home_files/bin/window-layout restore "${layout_id}" 2>&1
  )"; then
    echo "Expected resolvable windows to restore when another saved display is disconnected:" >&2
    echo "${output}" >&2
    return 1
  fi
  if [ ! -f "${state_file}" ]; then
    echo "Expected the resolvable TestApp window to be moved." >&2
    return 1
  fi
  if [ "$(cat "${state_file}")" != "expected-bounds-move" ]; then
    echo "Expected the fixture to observe the concrete target-bounds move." >&2
    return 1
  fi
  if ! printf '%s\n' "${output}" | grep -Fq "Moving 1 window(s)..."; then
    echo "Expected exactly one resolvable window move; got:" >&2
    echo "${output}" >&2
    return 1
  fi
  if ! grep -Fq "unresolved_saved_display" "${tmp_home}/.window-layouts/debug.log"; then
    echo "Expected the disconnected saved display to be logged." >&2
    return 1
  fi
}

check_window_layout_scheduler_contract() {
  status "Checking window-layout scheduler contract"
  local tmp_home
  local tmp_bin
  local runtime_root
  local sentinel
  local sentinel_mode
  local pid_file
  local scheduled_pid=""
  local scheduled_schedule_key=""
  local first_scheduled_pid=""
  local first_scheduled_schedule_key=""
  local second_scheduled_pid=""
  local debounce_home
  local debounce_bin
  local debounce_runtime

  if ! grep -Fqx \
    'yabai -m signal --add event=display_added action="$HOME/bin/window-layout schedule-restore"' \
    home_files/.yabairc; then
    echo "Expected .yabairc to delegate display-event debouncing to window-layout." >&2
    return 1
  fi
  if grep -Eq 'restore\.pid|PIDFILE=|TIMER_PID=' home_files/.yabairc; then
    echo "Expected .yabairc to contain no inline scheduler state handling." >&2
    return 1
  fi
  if ! grep -Eq '^[[:space:]]*schedule-restore\)[[:space:]]+schedule_restore' \
    home_files/bin/window-layout; then
    echo "Expected window-layout to retain the public schedule-restore command." >&2
    return 1
  fi
  if ! grep -Eq '^[[:space:]]*_delayed-restore\)[[:space:]]+shift;' \
    home_files/bin/window-layout; then
    echo "Expected window-layout to retain its guarded delayed-restore command." >&2
    return 1
  fi
  if sed -n '/^schedule_restore() {/,/^}/p' home_files/bin/window-layout \
    | grep -Fq 'kill "$pending_pid"'; then
    echo "Expected schedule-restore never to terminate an active restore process." >&2
    return 1
  fi

  tmp_home="$(validation_workspace window-layout-scheduler-home)"
  tmp_bin="$(validation_workspace window-layout-scheduler-bin)"
  runtime_root="${tmp_home}/runtime"
  sentinel="${tmp_home}/sentinel"
  pid_file="${runtime_root}/window-layout/restore.pid"
  mkdir -p "${runtime_root}/window-layout"
  printf '%s\n' 'unchanged' > "${sentinel}"
  sentinel_mode="$(python3 - "${sentinel}" <<'PY'
import pathlib
import stat
import sys

print(stat.S_IMODE(pathlib.Path(sys.argv[1]).stat().st_mode))
PY
)"
  ln -s "${sentinel}" "${pid_file}"

  for command in yabai swift osascript md5; do
    cat > "${tmp_bin}/${command}" <<'SH'
#!/usr/bin/env bash
exit 0
SH
  done
  cat > "${tmp_bin}/xcode-select" <<'SH'
#!/usr/bin/env bash
[ "${1:-}" = "-p" ] || exit 1
printf '%s\n' '/Library/Developer/CommandLineTools'
SH
  chmod +x "${tmp_bin}/"*

  if ! HOME="${tmp_home}" \
    PATH="${tmp_bin}:/usr/bin:/bin" \
    XDG_RUNTIME_DIR="${runtime_root}" \
    WINDOW_LAYOUT_RESTORE_DELAY=1.5 \
    home_files/bin/window-layout schedule-restore; then
    echo "Expected schedule-restore to accept a pre-existing PID-file symlink safely." >&2
    return 1
  fi
  if ! read -r scheduled_pid scheduled_schedule_key < "${pid_file}"; then
    echo "Expected schedule-restore to write guarded process state." >&2
    return 1
  fi
  first_scheduled_pid="${scheduled_pid}"
  first_scheduled_schedule_key="${scheduled_schedule_key}"
  if [ "$(cat "${sentinel}")" != "unchanged" ]; then
    kill "${first_scheduled_pid}" 2>/dev/null || true
    echo "Expected schedule-restore not to overwrite a PID-file symlink target." >&2
    return 1
  fi
  if [ -L "${pid_file}" ] || [ ! -f "${pid_file}" ]; then
    kill "${first_scheduled_pid}" 2>/dev/null || true
    echo "Expected schedule-restore to replace the symlink with a regular PID file." >&2
    return 1
  fi
  if [[ ! "${scheduled_pid}" =~ ^[0-9]+$ || ! "${scheduled_schedule_key}" =~ ^[A-Za-z0-9._-]+$ ]]; then
    kill "${first_scheduled_pid}" 2>/dev/null || true
    echo "Expected schedule-restore to write validated PID and token state." >&2
    return 1
  fi
  if ! HOME="${tmp_home}" \
    PATH="${tmp_bin}:/usr/bin:/bin" \
    XDG_RUNTIME_DIR="${runtime_root}" \
    WINDOW_LAYOUT_RESTORE_DELAY=1.5 \
    home_files/bin/window-layout schedule-restore; then
    kill "${first_scheduled_pid}" 2>/dev/null || true
    echo "Expected a second schedule-restore event to pass." >&2
    return 1
  fi
  if ! read -r second_scheduled_pid scheduled_schedule_key < "${pid_file}"; then
    kill "${first_scheduled_pid}" 2>/dev/null || true
    echo "Expected the second schedule-restore event to update process state." >&2
    return 1
  fi
  if [ "${second_scheduled_pid}" = "${first_scheduled_pid}" ] ||
    [ "${scheduled_schedule_key}" = "${first_scheduled_schedule_key}" ] ||
    ! kill -0 "${first_scheduled_pid}" 2>/dev/null; then
    kill "${first_scheduled_pid}" 2>/dev/null || true
    if [[ "${second_scheduled_pid}" =~ ^[0-9]+$ ]]; then
      kill "${second_scheduled_pid}" 2>/dev/null || true
    fi
    echo "Expected a newer schedule-restore event not to terminate its predecessor." >&2
    return 1
  fi
  if [[ ! "${second_scheduled_pid}" =~ ^[0-9]+$ || ! "${scheduled_schedule_key}" =~ ^[A-Za-z0-9._-]+$ ]]; then
    kill "${first_scheduled_pid}" 2>/dev/null || true
    kill "${second_scheduled_pid}" 2>/dev/null || true
    echo "Expected the second schedule-restore event to write validated state." >&2
    return 1
  fi
  if ! python3 - "${runtime_root}/window-layout" "${pid_file}" "${sentinel}" "${sentinel_mode}" <<'PY'
import pathlib
import stat
import sys

runtime_dir = pathlib.Path(sys.argv[1])
pid_file = pathlib.Path(sys.argv[2])
sentinel = pathlib.Path(sys.argv[3])
sentinel_mode = int(sys.argv[4])
if stat.S_IMODE(runtime_dir.stat().st_mode) != 0o700:
    raise SystemExit("window-layout runtime directory is not mode 0700")
if stat.S_IMODE(pid_file.stat().st_mode) != 0o600:
    raise SystemExit("window-layout PID file is not mode 0600")
if stat.S_IMODE(sentinel.stat().st_mode) != sentinel_mode:
    raise SystemExit("window-layout PID-file hardening changed its symlink target")
PY
  then
    kill "${first_scheduled_pid}" 2>/dev/null || true
    kill "${second_scheduled_pid}" 2>/dev/null || true
    return 1
  fi
  if ! python3 - "${first_scheduled_pid}" "${second_scheduled_pid}" <<'PY'
import subprocess
import sys
import time

pids = [int(value) for value in sys.argv[1:]]

def running(pid):
    result = subprocess.run(
        ["ps", "-p", str(pid), "-o", "stat="],
        capture_output=True,
        text=True,
    )
    states = result.stdout.split()
    return result.returncode == 0 and bool(states) and all(
        not state.startswith("Z") for state in states
    )

deadline = time.time() + 8
while time.time() < deadline and any(running(pid) for pid in pids):
    time.sleep(0.05)
if any(running(pid) for pid in pids):
    raise SystemExit("scheduled restore workers did not exit naturally")
PY
  then
    return 1
  fi

  debounce_home="$(validation_workspace window-layout-debounce-home)"
  debounce_bin="$(validation_workspace window-layout-debounce-bin)"
  debounce_runtime="${debounce_home}/runtime"
  mkdir -p "${debounce_home}/.window-layouts" "${debounce_bin}"
  cat > "${debounce_home}/.window-layouts/abababababababababababababababab" <<'JSON'
[
  {
    "app": "TestApp",
    "title": "Stable window",
    "window_frame": {"x": 100, "y": 100, "w": 900, "h": 700},
    "display": "Display",
    "display_uuid": "display-uuid",
    "display_slot": 0,
    "display_key": "uuid:display-uuid",
    "fullscreen": false
  }
]
JSON
  cat > "${debounce_bin}/swift" <<'SH'
#!/usr/bin/env bash
printf '%s\n' '[{"name":"Display","uuid":"display-uuid","display_id":1,"x":0,"y":0,"w":1920,"h":1080,"slot":0}]'
SH
  cat > "${debounce_bin}/yabai" <<'SH'
#!/usr/bin/env bash
if [ -f "${WINDOW_LAYOUT_LOCK_RECORD}" ]; then
  printf '%s\n' "$(cat "${WINDOW_LAYOUT_LOCK_RECORD}")" >> "${WINDOW_LAYOUT_RESTORE_OWNERS}"
fi
case "$*" in
  "-m query --displays")
    printf '%s\n' '[{"index":1,"uuid":"display-uuid","frame":{"x":0,"y":0,"w":1920,"h":1080}}]'
    ;;
  "-m query --windows")
    printf '%s\n' '[{"id":71,"app":"TestApp","title":"Stable window","display":1,"frame":{"x":100,"y":100,"w":900,"h":700},"is-native-fullscreen":false}]'
    ;;
  *)
    exit 1
    ;;
esac
SH
  cat > "${debounce_bin}/osascript" <<'SH'
#!/usr/bin/env bash
printf '%s\n' 'ok'
SH
  cat > "${debounce_bin}/md5" <<'SH'
#!/usr/bin/env bash
cat >/dev/null
printf '%s\n' 'abababababababababababababababab'
SH
  cat > "${debounce_bin}/xcode-select" <<'SH'
#!/usr/bin/env bash
[ "${1:-}" = "-p" ] || exit 1
printf '%s\n' '/Library/Developer/CommandLineTools'
SH
  cat > "${debounce_bin}/mv" <<'SH'
#!/usr/bin/env bash
destination="${3:-}"
if [ "${destination}" = "${WINDOW_LAYOUT_TEST_PID_FILE}" ]; then
  if [ ! -e "${WINDOW_LAYOUT_FIRST_PUBLICATION_STARTED}" ]; then
    : > "${WINDOW_LAYOUT_FIRST_PUBLICATION_STARTED}"
    while [ ! -e "${WINDOW_LAYOUT_RELEASE_FIRST_PUBLICATION}" ]; do
      sleep 0.01
    done
  fi
  cat "${2}" >> "${WINDOW_LAYOUT_PUBLICATIONS}"
fi
exec /bin/mv "$@"
SH
  chmod +x "${debounce_bin}/"*

  if ! python3 - \
    "${PWD}/home_files/bin/window-layout" \
    "${debounce_home}" \
    "${debounce_bin}" \
    "${debounce_runtime}" <<'PY'
import os
import pathlib
import signal
import subprocess
import sys
import time

script, home, fake_bin, runtime = sys.argv[1:]
env = os.environ.copy()
pid_file = pathlib.Path(runtime) / "window-layout" / "restore.pid"
first_publication_started = pathlib.Path(runtime) / "first-publication-started"
release_first_publication = pathlib.Path(runtime) / "release-first-publication"
publications_file = pathlib.Path(runtime) / "publications.log"
restore_owners_file = pathlib.Path(runtime) / "restore-owners.log"
env.update({
    "HOME": home,
    "PATH": f"{fake_bin}:/usr/bin:/bin",
    "XDG_RUNTIME_DIR": runtime,
    "WINDOW_LAYOUT_RESTORE_DELAY": "0.5",
    "WINDOW_LAYOUT_COMMAND_TIMEOUT": "0.2",
    "WINDOW_LAYOUT_DELAY_SCALE": "0",
    "WINDOW_LAYOUT_TEST_PID_FILE": str(pid_file),
    "WINDOW_LAYOUT_FIRST_PUBLICATION_STARTED": str(first_publication_started),
    "WINDOW_LAYOUT_RELEASE_FIRST_PUBLICATION": str(release_first_publication),
    "WINDOW_LAYOUT_PUBLICATIONS": str(publications_file),
    "WINDOW_LAYOUT_LOCK_RECORD": str(pathlib.Path(home) / ".window-layouts" / ".restore.lock" / "pid"),
    "WINDOW_LAYOUT_RESTORE_OWNERS": str(restore_owners_file),
})
debug_file = pathlib.Path(home) / ".window-layouts" / "debug.log"

def process_is_running(pid):
    result = subprocess.run(
        ["ps", "-p", str(pid), "-o", "stat="],
        capture_output=True,
        text=True,
    )
    if result.returncode != 0:
        return False
    states = result.stdout.split()
    return bool(states) and all(not state.startswith("Z") for state in states)

first = subprocess.Popen(
    [script, "schedule-restore"],
    env=env,
    stdout=subprocess.PIPE,
    stderr=subprocess.PIPE,
    text=True,
)
recorded_pids = []
second = None
success = False
try:
    deadline = time.time() + 2
    while not first_publication_started.exists() and time.time() < deadline:
        time.sleep(0.01)
    if not first_publication_started.exists():
        raise SystemExit("first schedule did not reach the publication gate")

    second = subprocess.Popen(
        [script, "schedule-restore"],
        env=env,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    deadline = time.time() + 2
    while time.time() < deadline:
        candidates = [
            path for path in pathlib.Path(runtime, "window-layout").glob(".restore-publication.*")
            if path.is_dir()
        ]
        if len(candidates) >= 2:
            break
        time.sleep(0.01)
    if len(candidates) < 2:
        raise SystemExit(
            "second publication-lock candidate never appeared under "
            + str(pathlib.Path(runtime, "window-layout"))
        )
    release_first_publication.touch()

    first_stdout, first_stderr = first.communicate(timeout=5)
    second_stdout, second_stderr = second.communicate(timeout=5)
    if first.returncode != 0 or second.returncode != 0:
        raise SystemExit(
            first_stdout + first_stderr + second_stdout + second_stderr
        )

    publications = publications_file.read_text().splitlines()
    if len(publications) != 2:
        raise SystemExit(f"expected two serialized publications, got {publications!r}")
    publication_parents = []
    for publication in publications:
        fields = publication.split()
        if len(fields) != 2 or not fields[0].isdigit() or not fields[1]:
            raise SystemExit(f"invalid scheduled publication: {publication!r}")
        recorded_pids.append(int(fields[0]))
        schedule_key_parts = fields[1].split("-")
        if len(schedule_key_parts) < 3 or not schedule_key_parts[1].isdigit():
            raise SystemExit(f"invalid scheduled publication key: {publication!r}")
        publication_parents.append(int(schedule_key_parts[1]))
    if recorded_pids[0] == recorded_pids[1]:
        raise SystemExit("scheduled publications reused one worker PID")
    if publication_parents != [first.pid, second.pid]:
        raise SystemExit(
            f"expected publication order to follow event order, got {publication_parents!r}"
        )
    newest_pid = recorded_pids[publication_parents.index(second.pid)]

    deadline = time.time() + 8
    while time.time() < deadline:
        if not pid_file.exists() and not process_is_running(recorded_pids[0]) and not process_is_running(recorded_pids[1]):
            break
        time.sleep(0.05)
    if pid_file.exists():
        raise SystemExit("newest scheduled restore did not clear its state")
    if process_is_running(recorded_pids[0]) or process_is_running(recorded_pids[1]):
        raise SystemExit("a scheduled restore worker did not exit naturally")

    restores = [
        line for line in debug_file.read_text().splitlines()
        if "RESTORE: triggered" in line
    ] if debug_file.exists() else []
    if len(restores) != 1:
        raise SystemExit(f"expected one newest-token restore, got {len(restores)}")
    owners = restore_owners_file.read_text().splitlines() if restore_owners_file.exists() else []
    if not owners or any(line.split()[0] != str(newest_pid) for line in owners):
        raise SystemExit(f"expected only newest worker {newest_pid} to restore, got {owners!r}")
    success = True
finally:
    if not success:
        for process in (first, second):
            if process is None:
                continue
            if process.poll() is None:
                process.terminate()
                try:
                    process.wait(timeout=1)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait()
        cleanup_pids = set(recorded_pids)
        if publications_file.exists():
            for publication in publications_file.read_text().splitlines():
                fields = publication.split()
                if fields and fields[0].isdigit():
                    cleanup_pids.add(int(fields[0]))
        for pid in cleanup_pids:
            if not process_is_running(pid):
                continue
            try:
                os.kill(pid, signal.SIGTERM)
            except OSError:
                continue
            deadline = time.time() + 1
            while process_is_running(pid) and time.time() < deadline:
                time.sleep(0.05)
            if process_is_running(pid):
                try:
                    os.kill(pid, signal.SIGKILL)
                except OSError:
                    pass
PY
  then
    echo "Expected only the newest short-delay schedule to initiate one restore." >&2
    return 1
  fi
}

check_window_layout_scheduler_claim_race() {
  status "Checking window-layout scheduler claim race"
  local tmp_home
  local tmp_bin
  local runtime
  local first_gate
  local release_first
  local latest_gate
  local release_latest
  local owners

  tmp_home="$(validation_workspace window-layout-claim-race-home)"
  tmp_bin="$(validation_workspace window-layout-claim-race-bin)"
  runtime="${tmp_home}/runtime"
  first_gate="${runtime}/first-preflight-started"
  release_first="${runtime}/release-first-preflight"
  latest_gate="${runtime}/latest-preflight-started"
  release_latest="${runtime}/release-latest-preflight"
  owners="${runtime}/restore-owners.log"
  mkdir -p "${tmp_home}/.window-layouts" "${tmp_bin}"
  cat > "${tmp_home}/.window-layouts/abababababababababababababababab" <<'JSON'
[
  {
    "app": "TestApp",
    "title": "Stable window",
    "window_frame": {"x": 100, "y": 100, "w": 900, "h": 700},
    "display": "Display",
    "display_uuid": "display-uuid",
    "display_slot": 0,
    "display_key": "uuid:display-uuid",
    "fullscreen": false
  }
]
JSON
  cat > "${tmp_bin}/swift" <<'SH'
#!/usr/bin/env bash
printf '%s\n' '[{"name":"Display","uuid":"display-uuid","display_id":1,"x":0,"y":0,"w":1920,"h":1080,"slot":0}]'
SH
  cat > "${tmp_bin}/yabai" <<'SH'
#!/usr/bin/env bash
if [ -f "${WINDOW_LAYOUT_LOCK_RECORD}" ]; then
  printf '%s\n' "$(cat "${WINDOW_LAYOUT_LOCK_RECORD}")" >> "${WINDOW_LAYOUT_RESTORE_OWNERS}"
fi
case "$*" in
  "-m query --displays")
    printf '%s\n' '[{"index":1,"uuid":"display-uuid","frame":{"x":0,"y":0,"w":1920,"h":1080}}]'
    ;;
  "-m query --windows")
    printf '%s\n' '[{"id":71,"app":"TestApp","title":"Stable window","display":1,"frame":{"x":100,"y":100,"w":900,"h":700},"is-native-fullscreen":false}]'
    ;;
  "-m query --windows --window 71")
    printf '%s\n' '{"id":71,"display":1,"is-native-fullscreen":false}'
    ;;
  *)
    exit 1
    ;;
esac
SH
  cat > "${tmp_bin}/osascript" <<'SH'
#!/usr/bin/env bash
printf '%s\n' 'ok'
SH
  cat > "${tmp_bin}/md5" <<'SH'
#!/usr/bin/env bash
cat >/dev/null
printf '%s\n' 'abababababababababababababababab'
SH
  cat > "${tmp_bin}/xcode-select" <<'SH'
#!/usr/bin/env bash
[ "${1:-}" = "-p" ] || exit 1
if [ ! -e "${WINDOW_LAYOUT_FIRST_PREFLIGHT_STARTED}" ]; then
  : > "${WINDOW_LAYOUT_FIRST_PREFLIGHT_STARTED}"
  while [ ! -e "${WINDOW_LAYOUT_RELEASE_FIRST_PREFLIGHT}" ]; do
    sleep 0.01
  done
elif [ ! -e "${WINDOW_LAYOUT_LATEST_PREFLIGHT_STARTED}" ]; then
  : > "${WINDOW_LAYOUT_LATEST_PREFLIGHT_STARTED}"
  while [ ! -e "${WINDOW_LAYOUT_RELEASE_LATEST_PREFLIGHT}" ]; do
    sleep 0.01
  done
fi
printf '%s\n' '/Library/Developer/CommandLineTools'
SH
  chmod +x "${tmp_bin}/"*

  if ! python3 - \
    "${PWD}/home_files/bin/window-layout" \
    "${tmp_home}" \
    "${tmp_bin}" \
    "${runtime}" \
    "${first_gate}" \
    "${release_first}" \
    "${latest_gate}" \
    "${release_latest}" \
    "${owners}" <<'PY'
import os
import pathlib
import signal
import subprocess
import sys
import time

script, home, fake_bin, runtime, first_gate, release_first, latest_gate, release_latest, owners = sys.argv[1:]
env = os.environ.copy()
lock_record = pathlib.Path(home) / ".window-layouts" / ".restore.lock" / "pid"
pid_file = pathlib.Path(runtime) / "window-layout" / "restore.pid"
env.update({
    "HOME": home,
    "PATH": f"{fake_bin}:/usr/bin:/bin",
    "XDG_RUNTIME_DIR": runtime,
    "WINDOW_LAYOUT_RESTORE_DELAY": "0.2",
    "WINDOW_LAYOUT_COMMAND_TIMEOUT": "0.2",
    "WINDOW_LAYOUT_DELAY_SCALE": "0",
    "WINDOW_LAYOUT_LOCK_RECORD": str(lock_record),
    "WINDOW_LAYOUT_RESTORE_OWNERS": owners,
    "WINDOW_LAYOUT_FIRST_PREFLIGHT_STARTED": first_gate,
    "WINDOW_LAYOUT_RELEASE_FIRST_PREFLIGHT": release_first,
    "WINDOW_LAYOUT_LATEST_PREFLIGHT_STARTED": latest_gate,
    "WINDOW_LAYOUT_RELEASE_LATEST_PREFLIGHT": release_latest,
})

def wait_for(path, timeout=3):
    deadline = time.time() + timeout
    while time.time() < deadline:
        if pathlib.Path(path).exists():
            return
        time.sleep(0.01)
    raise SystemExit(f"timed out waiting for {path}")

def running(pid):
    result = subprocess.run(
        ["ps", "-p", str(pid), "-o", "stat="],
        capture_output=True,
        text=True,
    )
    states = result.stdout.split()
    return result.returncode == 0 and bool(states) and all(
        not state.startswith("Z") for state in states
    )

first = None
second = None
success = False
worker_pids = []
try:
    first = subprocess.Popen(
        [script, "schedule-restore"],
        env=env,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    wait_for(first_gate)
    first_stdout, first_stderr = first.communicate(timeout=3)
    if first.returncode != 0:
        raise SystemExit(first_stdout + first_stderr)
    first_pid, first_schedule_key = pid_file.read_text().split()
    if not first_pid.isdigit() or not first_schedule_key:
        raise SystemExit("first scheduled worker state was invalid")
    worker_pids.append(int(first_pid))

    second = subprocess.Popen(
        [script, "schedule-restore"],
        env=env,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    wait_for(latest_gate)
    second_stdout, second_stderr = second.communicate(timeout=3)
    if second.returncode != 0:
        raise SystemExit(second_stdout + second_stderr)
    second_pid, second_schedule_key = pid_file.read_text().split()
    if not second_pid.isdigit() or not second_schedule_key or second_pid == first_pid:
        raise SystemExit("newer schedule did not publish distinct worker state")
    worker_pids.append(int(second_pid))

    pathlib.Path(release_first).touch()
    deadline = time.time() + 3
    while time.time() < deadline and running(int(first_pid)):
        time.sleep(0.02)
    if running(int(first_pid)):
        raise SystemExit("superseded worker did not exit after losing authority")
    owners_path = pathlib.Path(owners)
    if owners_path.exists():
        old_owners = [
            line for line in owners_path.read_text().splitlines()
            if line.split() and line.split()[0] == first_pid
        ]
        if old_owners:
            raise SystemExit(
                "superseded worker acquired the restore claim: "
                + repr(old_owners)
            )
    current_pid, current_schedule_key = pid_file.read_text().split()
    if current_pid != second_pid or current_schedule_key != second_schedule_key:
        raise SystemExit(
            "superseded worker cleanup changed the authoritative schedule: "
            + repr((current_pid, current_schedule_key))
        )

    pathlib.Path(release_latest).touch()
    deadline = time.time() + 5
    while time.time() < deadline and (running(int(second_pid)) or pid_file.exists()):
        time.sleep(0.02)
    if running(int(second_pid)):
        raise SystemExit("authoritative worker did not exit")
    if pid_file.exists():
        raise SystemExit("authoritative worker did not clear scheduled state")
    owner_lines = pathlib.Path(owners).read_text().splitlines() if pathlib.Path(owners).exists() else []
    if not owner_lines or any(line.split()[0] != second_pid for line in owner_lines):
        raise SystemExit(
            "expected only the authoritative worker to restore: "
            + repr(owner_lines)
        )
    success = True
finally:
    if pid_file.exists():
        for field in pid_file.read_text().split():
            if field.isdigit():
                worker_pids.append(int(field))
    for process in (first, second):
        if process is None or process.poll() is not None:
            continue
        process.terminate()
        try:
            process.wait(timeout=1)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait()
    for pid in worker_pids:
        if not running(pid):
            continue
        try:
            os.kill(pid, signal.SIGTERM)
        except OSError:
            continue
        deadline = time.time() + 1
        while running(pid) and time.time() < deadline:
            time.sleep(0.02)
        if running(pid):
            try:
                os.kill(pid, signal.SIGKILL)
            except OSError:
                pass
if not success:
    raise SystemExit("scheduler claim race fixture failed")
PY
  then
    echo "Expected a superseded worker to lose the restore claim atomically." >&2
    return 1
  fi
}

check_window_layout_scheduler_restore_lock_wait() {
  status "Checking scheduled restore lock retry and recovery"
  local tmp_root
  local tmp_bin

  tmp_root="$(validation_workspace window-layout-restore-lock-wait-root)"
  tmp_bin="$(validation_workspace window-layout-restore-lock-wait-bin)"
  mkdir -p "${tmp_bin}"
  cat > "${tmp_bin}/swift" <<'SH'
#!/usr/bin/env bash
printf '%s\n' '[{"name":"Display","uuid":"display-uuid","display_id":1,"x":0,"y":0,"w":1920,"h":1080,"slot":0}]'
SH
  cat > "${tmp_bin}/yabai" <<'SH'
#!/usr/bin/env bash
if [ -f "${WINDOW_LAYOUT_LOCK_RECORD:-}" ] &&
  [ -n "${WINDOW_LAYOUT_RESTORE_OWNERS:-}" ]; then
  printf '%s\n' "$(cat "${WINDOW_LAYOUT_LOCK_RECORD}")" >> "${WINDOW_LAYOUT_RESTORE_OWNERS}"
fi
case "$*" in
  "-m query --displays")
    printf '%s\n' '[{"index":1,"uuid":"display-uuid","frame":{"x":0,"y":0,"w":1920,"h":1080}}]'
    ;;
  "-m query --windows")
    printf '%s\n' '[{"id":71,"app":"TestApp","title":"Stable window","display":1,"frame":{"x":100,"y":100,"w":900,"h":700},"is-native-fullscreen":false}]'
    ;;
  *)
    exit 1
    ;;
esac
SH
  cat > "${tmp_bin}/osascript" <<'SH'
#!/usr/bin/env bash
printf '%s\n' 'ok'
SH
  cat > "${tmp_bin}/md5" <<'SH'
#!/usr/bin/env bash
cat >/dev/null
printf '%s\n' 'abababababababababababababababab'
SH
  cat > "${tmp_bin}/xcode-select" <<'SH'
#!/usr/bin/env bash
[ "${1:-}" = "-p" ] || exit 1
printf '%s\n' '/Library/Developer/CommandLineTools'
SH
  chmod +x "${tmp_bin}/"*

  if ! python3 - \
    "${PWD}/home_files/bin/window-layout" \
    "${tmp_root}" \
    "${tmp_bin}" <<'PY'
import os
import pathlib
import signal
import subprocess
import sys
import time

script, root, fake_bin = sys.argv[1:]
root = pathlib.Path(root)
layout = """[
  {
    "app": "TestApp",
    "title": "Stable window",
    "window_frame": {"x": 100, "y": 100, "w": 900, "h": 700},
    "display": "Display",
    "display_uuid": "display-uuid",
    "display_slot": 0,
    "display_key": "uuid:display-uuid",
    "fullscreen": false
  }
]
"""

blockers = []
worker_pids = []

def running(pid):
    result = subprocess.run(
        ["ps", "-p", str(pid), "-o", "stat="],
        capture_output=True,
        text=True,
    )
    states = result.stdout.split()
    return result.returncode == 0 and bool(states) and all(
        not state.startswith("Z") for state in states
    )

def wait_for(path, timeout=3):
    path = pathlib.Path(path)
    deadline = time.time() + timeout
    while time.time() < deadline:
        if path.exists():
            return
        time.sleep(0.01)
    raise SystemExit(f"timed out waiting for {path}")

def wait_for_exit(pid, timeout=5):
    deadline = time.time() + timeout
    while time.time() < deadline and running(pid):
        time.sleep(0.02)
    if running(pid):
        raise SystemExit(f"worker {pid} did not exit")

def owner_record(process):
    result = subprocess.run(
        ["ps", "-p", str(process.pid), "-o", "lstart="],
        capture_output=True,
        text=True,
        check=True,
    )
    return f"{process.pid} {'_'.join(result.stdout.split())}\n"

def make_case(name):
    home = root / name
    runtime = home / "runtime"
    layouts = home / ".window-layouts"
    layouts.mkdir(parents=True)
    runtime.mkdir()
    (layouts / "abababababababababababababababab").write_text(layout)
    blocker = subprocess.Popen(["sleep", "30"])
    blockers.append(blocker)
    lock = layouts / ".restore.lock"
    lock.mkdir()
    (lock / "pid").write_text(owner_record(blocker))
    env = os.environ.copy()
    owners = runtime / "restore-owners.log"
    env.update({
        "HOME": str(home),
        "PATH": f"{fake_bin}:/usr/bin:/bin",
        "XDG_RUNTIME_DIR": str(runtime),
        "WINDOW_LAYOUT_RESTORE_DELAY": "0.1",
        "WINDOW_LAYOUT_COMMAND_TIMEOUT": "0.2",
        "WINDOW_LAYOUT_LOCK_RETRY_INTERVAL": "0.05",
        "WINDOW_LAYOUT_RESTORE_LOCK_RETRY_DEADLINE": "2",
        "WINDOW_LAYOUT_PUBLICATION_LOCK_DEADLINE": "2",
        "WINDOW_LAYOUT_LOCK_RECORD": str(lock / "pid"),
        "WINDOW_LAYOUT_RESTORE_OWNERS": str(owners),
    })
    return home, runtime, lock, blocker, env, owners

def launch(env):
    publisher = subprocess.run(
        [script, "schedule-restore"],
        env=env,
        capture_output=True,
        text=True,
        timeout=3,
    )
    if publisher.returncode != 0:
        raise SystemExit(publisher.stdout + publisher.stderr)
    pid_file = pathlib.Path(env["XDG_RUNTIME_DIR"]) / "window-layout" / "restore.pid"
    wait_for(pid_file)
    fields = pid_file.read_text().split()
    if len(fields) != 2 or not fields[0].isdigit():
        raise SystemExit(f"invalid worker state: {fields!r}")
    worker = int(fields[0])
    if not running(worker):
        raise SystemExit(f"scheduled worker {worker} was not running")
    worker_pids.append(worker)
    time.sleep(0.35)
    return worker, pid_file

def assert_no_candidates(home, runtime):
    if list((home / ".window-layouts").glob(".restore-lock.*")):
        raise SystemExit("restore-lock candidate leaked")
    if list((runtime / "window-layout").glob(".restore-publication.*")):
        raise SystemExit("publication-lock candidate leaked")
    if (runtime / "window-layout" / ".restore-publication.lock").exists():
        raise SystemExit("publication lock leaked")

def finish_case(home, runtime, lock, worker, owners, expect_restore, expect_deadline=False):
    wait_for_exit(worker)
    pid_file = runtime / "window-layout" / "restore.pid"
    deadline = time.time() + 3
    while time.time() < deadline and pid_file.exists():
        time.sleep(0.02)
    if pid_file.exists():
        raise SystemExit("scheduled worker state leaked")
    debug = (home / ".window-layouts" / "debug.log").read_text() if (home / ".window-layouts" / "debug.log").exists() else ""
    restores = [line for line in debug.splitlines() if "RESTORE: triggered" in line]
    if expect_restore and len(restores) != 1:
        raise SystemExit(f"expected one restore, got {restores!r}")
    if not expect_restore and restores:
        raise SystemExit(f"deadline worker restored unexpectedly: {restores!r}")
    if expect_deadline and "RESTORE: gave up waiting for restore lock before deadline" not in debug:
        raise SystemExit("deadline give-up reason was not logged clearly")
    owner_lines = owners.read_text().splitlines() if owners.exists() else []
    if expect_restore and not owner_lines:
        raise SystemExit("restore lock owner was not observed")
    if not expect_restore and owner_lines:
        raise SystemExit(f"deadline worker acquired restore lock: {owner_lines!r}")
    if lock.exists():
        if expect_restore:
            raise SystemExit("restore lock leaked after successful restore")
        if not lock.is_dir():
            raise SystemExit("active restore lock changed type")
        for child in lock.iterdir():
            if child.name != "pid":
                raise SystemExit(f"deadline worker changed active lock: {child}")
        import shutil
        shutil.rmtree(lock)
    assert_no_candidates(home, runtime)

def active_lock_release_case():
    home, runtime, lock, blocker, env, owners = make_case("active-lock-release")
    worker, _ = launch(env)
    blocker.terminate()
    blocker.wait(timeout=2)
    wait_for_exit(worker)
    finish_case(home, runtime, lock, worker, owners, True)

def superseded_case():
    home, runtime, lock, blocker, env, owners = make_case("superseded-while-waiting")
    first_worker, _ = launch(env)
    second_publisher = subprocess.run(
        [script, "schedule-restore"],
        env=env,
        capture_output=True,
        text=True,
        timeout=3,
    )
    if second_publisher.returncode != 0:
        raise SystemExit(second_publisher.stdout + second_publisher.stderr)
    pid_file = runtime / "window-layout" / "restore.pid"
    wait_for(pid_file)
    second_worker = int(pid_file.read_text().split()[0])
    if second_worker == first_worker:
        raise SystemExit("superseding schedule reused the old worker")
    wait_for_exit(first_worker)
    if owners.exists() and owners.read_text().strip():
        raise SystemExit("superseded worker acquired the restore lock")
    blocker.terminate()
    blocker.wait(timeout=2)
    wait_for_exit(second_worker)
    finish_case(home, runtime, lock, second_worker, owners, True)

def deadline_case():
    home, runtime, lock, blocker, env, owners = make_case("restore-lock-deadline")
    env["WINDOW_LAYOUT_RESTORE_LOCK_RETRY_DEADLINE"] = "0.4"
    env["WINDOW_LAYOUT_PUBLICATION_LOCK_DEADLINE"] = "0.4"
    worker, _ = launch(env)
    wait_for_exit(worker, timeout=3)
    blocker.terminate()
    blocker.wait(timeout=2)
    finish_case(home, runtime, lock, worker, owners, False, True)

try:
    active_lock_release_case()
    superseded_case()
    deadline_case()
finally:
    cleanup_pids = set(worker_pids + [blocker.pid for blocker in blockers])
    for blocker in blockers:
        if blocker.poll() is None:
            blocker.terminate()
    for blocker in blockers:
        try:
            blocker.wait(timeout=1)
        except subprocess.TimeoutExpired:
            blocker.kill()
            blocker.wait()
    for pid in cleanup_pids:
        if not running(pid):
            continue
        try:
            os.kill(pid, signal.SIGTERM)
        except OSError:
            continue
        deadline = time.time() + 1
        while running(pid) and time.time() < deadline:
            time.sleep(0.02)
        if running(pid):
            try:
                os.kill(pid, signal.SIGKILL)
            except OSError:
                pass
PY
  then
    echo "Expected scheduled restores to retry active restore locks, honor supersession, and clean up on deadline." >&2
    return 1
  fi
}

check_window_layout_scheduler_concurrent_publishers() {
  status "Checking concurrent window-layout scheduler publishers"
  local tmp_home
  local tmp_bin
  local runtime
  local publications
  local owners

  tmp_home="$(validation_workspace window-layout-concurrent-home)"
  tmp_bin="$(validation_workspace window-layout-concurrent-bin)"
  runtime="${tmp_home}/runtime"
  publications="${runtime}/publications.log"
  owners="${runtime}/restore-owners.log"
  mkdir -p "${tmp_home}/.window-layouts" "${tmp_bin}"
  cat > "${tmp_home}/.window-layouts/abababababababababababababababab" <<'JSON'
[
  {
    "app": "TestApp",
    "title": "Stable window",
    "window_frame": {"x": 100, "y": 100, "w": 900, "h": 700},
    "display": "Display",
    "display_uuid": "display-uuid",
    "display_slot": 0,
    "display_key": "uuid:display-uuid",
    "fullscreen": false
  }
]
JSON
  cat > "${tmp_bin}/swift" <<'SH'
#!/usr/bin/env bash
case "${2:-}" in
  *JSONSerialization*)
    printf '%s\n' '[{"name":"Display","uuid":"display-uuid","display_id":1,"x":0,"y":0,"w":1920,"h":1080,"slot":0}]'
    ;;
  *)
    printf '%s\n' 'Display:1920x1080'
    ;;
esac
SH
  cat > "${tmp_bin}/yabai" <<'SH'
#!/usr/bin/env bash
if [ -f "${WINDOW_LAYOUT_LOCK_RECORD}" ]; then
  printf '%s\n' "$(cat "${WINDOW_LAYOUT_LOCK_RECORD}")" >> "${WINDOW_LAYOUT_RESTORE_OWNERS}"
fi
case "$*" in
  "-m query --displays")
    printf '%s\n' '[{"index":1,"uuid":"display-uuid","frame":{"x":0,"y":0,"w":1920,"h":1080}}]'
    ;;
  "-m query --windows")
    printf '%s\n' '[{"id":71,"app":"TestApp","title":"Stable window","display":1,"frame":{"x":100,"y":100,"w":900,"h":700},"is-native-fullscreen":false}]'
    ;;
  *)
    exit 1
    ;;
esac
SH
  cat > "${tmp_bin}/osascript" <<'SH'
#!/usr/bin/env bash
printf '%s\n' 'ok'
SH
  cat > "${tmp_bin}/md5" <<'SH'
#!/usr/bin/env bash
cat >/dev/null
printf '%s\n' 'abababababababababababababababab'
SH
  cat > "${tmp_bin}/xcode-select" <<'SH'
#!/usr/bin/env bash
[ "${1:-}" = "-p" ] || exit 1
printf '%s\n' '/Library/Developer/CommandLineTools'
SH
  cat > "${tmp_bin}/mv" <<'SH'
#!/usr/bin/env bash
destination="${3:-}"
if [ "${destination}" = "${WINDOW_LAYOUT_TEST_PID_FILE}" ]; then
  cat "${2}" >> "${WINDOW_LAYOUT_PUBLICATIONS}"
fi
exec /bin/mv "$@"
SH
  chmod +x "${tmp_bin}/"*

  if ! python3 - \
    "${PWD}/home_files/bin/window-layout" \
    "${tmp_home}" \
    "${tmp_bin}" \
    "${runtime}" \
    "${publications}" \
    "${owners}" <<'PY'
import os
import pathlib
import signal
import subprocess
import sys
import time

script, home, fake_bin, runtime, publications, owners = sys.argv[1:]
env = os.environ.copy()
pid_file = pathlib.Path(runtime) / "window-layout" / "restore.pid"
env.update({
    "HOME": home,
    "PATH": f"{fake_bin}:/usr/bin:/bin",
    "XDG_RUNTIME_DIR": runtime,
    "WINDOW_LAYOUT_RESTORE_DELAY": "1",
    "WINDOW_LAYOUT_COMMAND_TIMEOUT": "0.2",
    "WINDOW_LAYOUT_DELAY_SCALE": "0",
    "WINDOW_LAYOUT_TEST_PID_FILE": str(pid_file),
    "WINDOW_LAYOUT_PUBLICATIONS": publications,
    "WINDOW_LAYOUT_LOCK_RECORD": str(pathlib.Path(home) / ".window-layouts" / ".restore.lock" / "pid"),
    "WINDOW_LAYOUT_RESTORE_OWNERS": owners,
})

def running(pid):
    result = subprocess.run(
        ["ps", "-p", str(pid), "-o", "stat="],
        capture_output=True,
        text=True,
    )
    states = result.stdout.split()
    return result.returncode == 0 and bool(states) and all(
        not state.startswith("Z") for state in states
    )

processes = []
worker_pids = []
success = False
try:
    processes = [
        subprocess.Popen(
            [script, "schedule-restore"],
            env=env,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            start_new_session=True,
        )
        for _ in range(4)
    ]
    results = []
    for process in processes:
        stdout, stderr = process.communicate(timeout=5)
        results.append((process.returncode, stdout, stderr))
    if any(rc != 0 for rc, _, _ in results):
        raise SystemExit("concurrent schedule publisher failed: " + repr(results))

    publication_path = pathlib.Path(publications)
    deadline = time.time() + 3
    while time.time() < deadline:
        if publication_path.exists() and len(publication_path.read_text().splitlines()) == 4:
            break
        time.sleep(0.01)
    publication_lines = publication_path.read_text().splitlines() if publication_path.exists() else []
    if len(publication_lines) != 4:
        raise SystemExit(f"expected four serialized publications, got {publication_lines!r}")

    event_pids = {process.pid for process in processes}
    for publication in publication_lines:
        fields = publication.split()
        if len(fields) != 2 or not fields[0].isdigit():
            raise SystemExit(f"invalid scheduled publication: {publication!r}")
        worker_pids.append(int(fields[0]))
        schedule_key_parts = fields[1].split("-")
        if len(schedule_key_parts) < 3 or not schedule_key_parts[1].isdigit():
            raise SystemExit(f"invalid scheduled publication key: {publication!r}")
        if int(schedule_key_parts[1]) not in event_pids:
            raise SystemExit(f"publication was not produced by a launched event: {publication!r}")
    if len(set(worker_pids)) != 4:
        raise SystemExit(f"concurrent publications reused worker PIDs: {worker_pids!r}")
    newest_worker = worker_pids[-1]

    deadline = time.time() + 8
    while time.time() < deadline:
        if not pathlib.Path(runtime, "window-layout", "restore.pid").exists() and not any(
            running(pid) for pid in worker_pids
        ):
            break
        time.sleep(0.02)
    if pathlib.Path(runtime, "window-layout", "restore.pid").exists():
        raise SystemExit("newest scheduled restore did not clear its state")
    if any(running(pid) for pid in worker_pids):
        raise SystemExit("a concurrent scheduled restore worker did not exit")

    debug_file = pathlib.Path(home) / ".window-layouts" / "debug.log"
    restores = [
        line for line in debug_file.read_text().splitlines()
        if "RESTORE: triggered" in line
    ] if debug_file.exists() else []
    if len(restores) != 1:
        raise SystemExit(f"expected exactly one authoritative restore, got {len(restores)}")
    owner_lines = pathlib.Path(owners).read_text().splitlines() if pathlib.Path(owners).exists() else []
    if not owner_lines or any(line.split()[0] != str(newest_worker) for line in owner_lines):
        raise SystemExit(
            f"expected only newest worker {newest_worker} to acquire restore lock: {owner_lines!r}"
        )
    success = True
finally:
    cleanup_pids = set(worker_pids)
    if pathlib.Path(publications).exists():
        for publication in pathlib.Path(publications).read_text().splitlines():
            fields = publication.split()
            if fields and fields[0].isdigit():
                cleanup_pids.add(int(fields[0]))
    for process in processes:
        if process.poll() is None:
            process.terminate()
            try:
                process.wait(timeout=1)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait()
    for pid in cleanup_pids:
        if not running(pid):
            continue
        try:
            os.kill(pid, signal.SIGTERM)
        except OSError:
            continue
        deadline = time.time() + 1
        while running(pid) and time.time() < deadline:
            time.sleep(0.02)
        if running(pid):
            try:
                os.kill(pid, signal.SIGKILL)
            except OSError:
                pass
if not success:
    raise SystemExit("concurrent scheduler publisher fixture failed")
PY
  then
    echo "Expected four simultaneous schedule publishers to succeed with one newest restore." >&2
    return 1
  fi
}

check_window_layout_publication_lock_recovery() {
  status "Checking window-layout publication-lock crash safety"
  local fresh_home
  local fresh_bin
  local stale_home
  local stale_bin
  local grace_home
  local grace_bin
  local fresh_runtime
  local stale_runtime
  local grace_runtime
  local publication_lock
  local grace_marker
  local output
  local scheduled_pid

  fresh_home="$(validation_workspace window-layout-publication-fresh-home)"
  fresh_bin="$(validation_workspace window-layout-publication-fresh-bin)"
  stale_home="$(validation_workspace window-layout-publication-stale-home)"
  stale_bin="$(validation_workspace window-layout-publication-stale-bin)"
  grace_home="$(validation_workspace window-layout-publication-grace-home)"
  grace_bin="$(validation_workspace window-layout-publication-grace-bin)"
  fresh_runtime="${fresh_home}/runtime"
  stale_runtime="${stale_home}/runtime"
  grace_runtime="${grace_home}/runtime"
  mkdir -p \
    "${fresh_runtime}/window-layout/.restore-publication.lock" \
    "${stale_runtime}/window-layout/.restore-publication.lock" \
    "${grace_runtime}/window-layout/.restore-publication.lock"
  publication_lock="${fresh_runtime}/window-layout/.restore-publication.lock"
  for bin in "${fresh_bin}" "${stale_bin}" "${grace_bin}"; do
    mkdir -p "${bin}"
    for command in yabai swift osascript md5; do
      cat > "${bin}/${command}" <<'SH'
#!/usr/bin/env bash
exit 0
SH
    done
    cat > "${bin}/xcode-select" <<'SH'
#!/usr/bin/env bash
[ "${1:-}" = "-p" ] || exit 1
printf '%s\n' '/Library/Developer/CommandLineTools'
SH
    chmod +x "${bin}/"*
  done

  if output="$(
    HOME="${fresh_home}" \
      PATH="${fresh_bin}:/usr/bin:/bin" \
      XDG_RUNTIME_DIR="${fresh_runtime}" \
      WINDOW_LAYOUT_LOCK_INITIALIZATION_GRACE=30 \
      home_files/bin/window-layout schedule-restore 2>&1
  )"; then
    echo "Expected fresh ownerless publication state to fail closed." >&2
    return 1
  fi
  if ! printf '%s\n' "${output}" | grep -Eqi "publication lock|owner metadata|initializing"; then
    echo "Expected fresh ownerless publication failure to identify incomplete state; got:" >&2
    echo "${output}" >&2
    return 1
  fi
  if [ ! -d "${publication_lock}" ] || [ -e "${publication_lock}/pid" ]; then
    echo "Expected fresh ownerless publication state to remain untouched." >&2
    return 1
  fi

  publication_lock="${grace_runtime}/window-layout/.restore-publication.lock"
  grace_marker="${publication_lock}/.reclaim"
  printf '%s\n' '999999 dead-owner' > "${publication_lock}/pid"
  mkdir -p "${grace_marker}"
  printf '%s\n' '999999 dead-owner' > "${grace_marker}/.owner"
  if ! output="$(
    HOME="${grace_home}" \
      PATH="${grace_bin}:/usr/bin:/bin" \
      XDG_RUNTIME_DIR="${grace_runtime}" \
      WINDOW_LAYOUT_RESTORE_DELAY=60 \
      WINDOW_LAYOUT_LOCK_INITIALIZATION_GRACE=1 \
      WINDOW_LAYOUT_PUBLICATION_LOCK_DEADLINE=3 \
      WINDOW_LAYOUT_LOCK_RETRY_INTERVAL=0.05 \
      home_files/bin/window-layout schedule-restore 2>&1
  )"; then
    echo "Expected one schedule-restore invocation to recover a fresh dead-owner publication marker after its grace." >&2
    echo "${output}" >&2
    return 1
  fi
  if [ -d "${grace_marker}" ] || [ -d "${publication_lock}" ]; then
    echo "Expected fresh dead-owner publication reclamation state to self-heal." >&2
    return 1
  fi
  if ! read -r scheduled_pid _ < "${grace_runtime}/window-layout/restore.pid" ||
    [[ ! "${scheduled_pid}" =~ ^[0-9]+$ ]]; then
    echo "Expected publication-marker recovery to leave a valid scheduled worker." >&2
    return 1
  fi
  kill "${scheduled_pid}" 2>/dev/null || true

  publication_lock="${stale_runtime}/window-layout/.restore-publication.lock"
  touch -t 200001010000 "${publication_lock}"
  if ! output="$(
    HOME="${stale_home}" \
      PATH="${stale_bin}:/usr/bin:/bin" \
      XDG_RUNTIME_DIR="${stale_runtime}" \
      WINDOW_LAYOUT_RESTORE_DELAY=60 \
      WINDOW_LAYOUT_LOCK_INITIALIZATION_GRACE=30 \
      home_files/bin/window-layout schedule-restore 2>&1
  )"; then
    echo "Expected stale abandoned publication state to be reclaimed automatically." >&2
    echo "${output}" >&2
    return 1
  fi
  if [ -d "${publication_lock}" ]; then
    echo "Expected reclaimed publication state not to remain installed after release." >&2
    return 1
  fi
  if ! read -r scheduled_pid _ < "${stale_runtime}/window-layout/restore.pid" ||
    [[ ! "${scheduled_pid}" =~ ^[0-9]+$ ]]; then
    echo "Expected stale-lock recovery to publish a valid scheduled worker." >&2
    return 1
  fi
  kill "${scheduled_pid}" 2>/dev/null || true

  publication_lock="${stale_runtime}/window-layout/.restore-publication.lock"
  mkdir -p "${publication_lock}/.reclaim"
  touch -t 200001010000 "${publication_lock}" "${publication_lock}/.reclaim"
  if ! output="$(
    HOME="${stale_home}" \
      PATH="${stale_bin}:/usr/bin:/bin" \
      XDG_RUNTIME_DIR="${stale_runtime}" \
      WINDOW_LAYOUT_RESTORE_DELAY=60 \
      WINDOW_LAYOUT_LOCK_INITIALIZATION_GRACE=30 \
      home_files/bin/window-layout schedule-restore 2>&1
  )"; then
    echo "Expected stale abandoned publication reclamation markers to self-heal." >&2
    echo "${output}" >&2
    return 1
  fi
  if [ -d "${publication_lock}/.reclaim" ]; then
    echo "Expected stale publication reclamation marker to be removed before takeover." >&2
    return 1
  fi
  if ! read -r scheduled_pid _ < "${stale_runtime}/window-layout/restore.pid" ||
    [[ ! "${scheduled_pid}" =~ ^[0-9]+$ ]]; then
    echo "Expected stale publication-marker recovery to publish a valid worker." >&2
    return 1
  fi
  kill "${scheduled_pid}" 2>/dev/null || true
}

check_window_layout_reclaim_marker_signal_cleanup() {
  status "Checking window-layout reclamation-marker signal cleanup"
  local tmp_home
  local tmp_bin
  local runtime
  local gate
  local lock_path
  local marker_path

  tmp_home="$(validation_workspace window-layout-reclaim-signal-home)"
  tmp_bin="$(validation_workspace window-layout-reclaim-signal-bin)"
  runtime="${tmp_home}/runtime"
  gate="${runtime}/reclaim-rm-started"
  mkdir -p "${tmp_home}/.window-layouts" "${runtime}/window-layout" "${tmp_bin}"
  for command in yabai swift osascript md5; do
    cat > "${tmp_bin}/${command}" <<'SH'
#!/usr/bin/env bash
exit 0
SH
  done
  cat > "${tmp_bin}/xcode-select" <<'SH'
#!/usr/bin/env bash
[ "${1:-}" = "-p" ] || exit 1
printf '%s\n' '/Library/Developer/CommandLineTools'
SH
  cat > "${tmp_bin}/rm" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = "-rf" ] &&
  [ "${2:-}" = "${WINDOW_LAYOUT_TEST_RECLAIM_LOCK}" ]; then
  : > "${WINDOW_LAYOUT_TEST_RECLAIM_RM_STARTED}"
  while [ ! -e "${WINDOW_LAYOUT_TEST_RECLAIM_RELEASE}" ]; do
    sleep 0.01
  done
fi
exec /bin/rm "$@"
SH
  chmod +x "${tmp_bin}/"*

  for lock_kind in restore publication; do
    if [ "${lock_kind}" = "restore" ]; then
      lock_path="${tmp_home}/.window-layouts/.restore.lock"
      marker_path="${lock_path}/.reclaim"
      mkdir -p "${lock_path}"
      printf '%s\n' '999999 abandoned-owner' > "${lock_path}/pid"
      touch -t 200001010000 "${lock_path}"
      command_args="restore aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    else
      lock_path="${runtime}/window-layout/.restore-publication.lock"
      marker_path="${lock_path}/.reclaim"
      mkdir -p "${lock_path}"
      touch -t 200001010000 "${lock_path}"
      command_args="schedule-restore"
    fi
    rm -f "${gate}" "${runtime}/release-reclaim"
    release="${runtime}/release-reclaim"
    WINDOW_LAYOUT_TEST_RECLAIM_LOCK="${lock_path}" \
      WINDOW_LAYOUT_TEST_RECLAIM_RM_STARTED="${gate}" \
      WINDOW_LAYOUT_TEST_RECLAIM_RELEASE="${release}" \
      HOME="${tmp_home}" PATH="${tmp_bin}:/usr/bin:/bin" \
      XDG_RUNTIME_DIR="${runtime}" \
      WINDOW_LAYOUT_LOCK_INITIALIZATION_GRACE=30 \
      python3 - "${PWD}/home_files/bin/window-layout" "${command_args}" \
        "${lock_path}" "${marker_path}" "${gate}" "${release}" <<'PY'
import os
import pathlib
import signal
import subprocess
import sys
import time

script, command_args, lock_path, marker_path, gate, release = sys.argv[1:]
env = os.environ.copy()
env["WINDOW_LAYOUT_TEST_RECLAIM_LOCK"] = lock_path
env["WINDOW_LAYOUT_TEST_RECLAIM_RM_STARTED"] = gate
env["WINDOW_LAYOUT_TEST_RECLAIM_RELEASE"] = release
process = subprocess.Popen(
    [script] + command_args.split(),
    env=env,
    stdout=subprocess.PIPE,
    stderr=subprocess.PIPE,
    text=True,
    start_new_session=True,
)
try:
    deadline = time.time() + 3
    while time.time() < deadline:
        if pathlib.Path(marker_path).is_dir() and pathlib.Path(gate).exists():
            break
        time.sleep(0.01)
    if not pathlib.Path(marker_path).is_dir() or not pathlib.Path(gate).exists():
        raise SystemExit("reclaim did not reach the signal gate")
    os.killpg(os.getpgid(process.pid), signal.SIGTERM)
    stdout, stderr = process.communicate(timeout=3)
    if process.returncode == 0:
        raise SystemExit("interrupted reclaim unexpectedly succeeded")
    if pathlib.Path(marker_path).exists():
        raise SystemExit(f"interrupted reclaim leaked its marker: {marker_path}")
finally:
    pathlib.Path(release).touch()
    if process.poll() is None:
        process.kill()
        process.wait()
PY
    if [ -d "${marker_path}" ]; then
      echo "Expected interrupted ${lock_kind} reclamation to remove only its marker." >&2
      return 1
    fi
    rm -rf "${lock_path}"
  done
}

check_window_layout_ownerless_lock() {
  status "Checking window-layout ownerless restore lock"
  local tmp_home
  local tmp_bin
  local output
  local live_pid
  local ps_mode
  local lock_record

  tmp_home="$(validation_workspace window-layout-lock-home)"
  tmp_bin="$(validation_workspace window-layout-lock-bin)"
  mkdir -p "${tmp_home}/.window-layouts/.restore.lock"

  for command in yabai swift osascript md5; do
    cat > "${tmp_bin}/${command}" <<'SH'
#!/usr/bin/env bash
exit 0
SH
  done
  cat > "${tmp_bin}/xcode-select" <<'SH'
#!/usr/bin/env bash
[ "${1:-}" = "-p" ] || exit 1
printf '%s\n' '/Library/Developer/CommandLineTools'
SH
  chmod +x "${tmp_bin}/"*

  if output="$(
    HOME="${tmp_home}" PATH="${tmp_bin}:/usr/bin:/bin" \
      home_files/bin/window-layout restore \
      aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa 2>&1
  )"; then
    echo "Expected an ownerless restore lock to block a second restore." >&2
    return 1
  fi
  if ! printf '%s\n' "${output}" | grep -Fqi "restore lock"; then
    echo "Expected ownerless-lock failure to identify the restore lock; got:" >&2
    echo "${output}" >&2
    return 1
  fi
  if [ ! -d "${tmp_home}/.window-layouts/.restore.lock" ]; then
    echo "Expected an ownerless restore lock to remain in place." >&2
    return 1
  fi

  : > "${tmp_home}/.window-layouts/.restore.lock/pid"
  if output="$(
    HOME="${tmp_home}" PATH="${tmp_bin}:/usr/bin:/bin" \
      home_files/bin/window-layout restore \
      aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa 2>&1
  )"; then
    echo "Expected incomplete restore-lock metadata to block a second restore." >&2
    return 1
  fi
  if ! printf '%s\n' "${output}" | grep -Fqi "incomplete owner metadata"; then
    echo "Expected incomplete restore-lock metadata to fail closed; got:" >&2
    echo "${output}" >&2
    return 1
  fi

  rm -f "${tmp_home}/.window-layouts/.restore.lock/pid"
  touch -t 200001010000 "${tmp_home}/.window-layouts/.restore.lock"
  output="$(
    HOME="${tmp_home}" PATH="${tmp_bin}:/usr/bin:/bin" \
      home_files/bin/window-layout restore \
      aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa 2>&1
  )" || true
  if printf '%s\n' "${output}" | grep -Fqi "restore lock"; then
    echo "Expected a genuinely stale ownerless restore lock to be reclaimed; got:" >&2
    echo "${output}" >&2
    return 1
  fi
  if [ -d "${tmp_home}/.window-layouts/.restore.lock" ]; then
    echo "Expected a reclaimed ownerless restore lock not to remain after restore." >&2
    return 1
  fi

  mkdir -p "${tmp_home}/.window-layouts/.restore.lock/.reclaim"
  touch -t 200001010000 \
    "${tmp_home}/.window-layouts/.restore.lock" \
    "${tmp_home}/.window-layouts/.restore.lock/.reclaim"
  output="$(
    HOME="${tmp_home}" PATH="${tmp_bin}:/usr/bin:/bin" \
      home_files/bin/window-layout restore \
      aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa 2>&1
  )" || true
  if [ -d "${tmp_home}/.window-layouts/.restore.lock/.reclaim" ]; then
    echo "Expected a stale restore reclamation marker to self-heal." >&2
    echo "${output}" >&2
    return 1
  fi

  mkdir -p "${tmp_home}/.window-layouts/.restore.lock"
  printf '%s\n' '999999 stale-owner' \
    > "${tmp_home}/.window-layouts/.restore.lock/pid"
  mkdir "${tmp_home}/.window-layouts/.restore.lock/.reclaim"
  if output="$(
    HOME="${tmp_home}" PATH="${tmp_bin}:/usr/bin:/bin" \
      home_files/bin/window-layout restore \
      aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa 2>&1
  )"; then
    echo "Expected a preclaimed stale restore lock to block another takeover." >&2
    return 1
  fi
  if ! printf '%s\n' "${output}" | grep -Fqi "being reclaimed"; then
    echo "Expected stale-lock reclamation to be serialized; got:" >&2
    echo "${output}" >&2
    return 1
  fi
  if [ ! -d "${tmp_home}/.window-layouts/.restore.lock/.reclaim" ]; then
    echo "Expected a competing stale-lock claim to remain untouched." >&2
    return 1
  fi

  cat > "${tmp_bin}/ps" <<'SH'
#!/usr/bin/env bash
case "$*" in
  *"lstart="*)
    if [ "${2:-}" = "${WINDOW_LAYOUT_LIVE_PID:-}" ]; then
      case "${WINDOW_LAYOUT_PS_MODE:-}" in
        empty-start)
          exit 0
          ;;
        command-failure)
          printf '%s\n' 'live-start'
          ;;
      esac
    else
      printf '%s\n' 'owner-start'
    fi
    ;;
  *"command="*)
    if [ "${WINDOW_LAYOUT_PS_MODE:-}" = "command-failure" ]; then
      exit 1
    fi
    printf '%s\n' 'window-layout restore'
    ;;
  *)
    exit 1
    ;;
esac
SH
  chmod +x "${tmp_bin}/ps"
  live_pid="$$"
  for ps_mode in empty-start command-failure; do
    rm -rf "${tmp_home}/.window-layouts/.restore.lock"
    mkdir -p "${tmp_home}/.window-layouts/.restore.lock"
    lock_record="${live_pid} live-start"
    printf '%s\n' "${lock_record}" \
      > "${tmp_home}/.window-layouts/.restore.lock/pid"
    if output="$(
      HOME="${tmp_home}" \
        PATH="${tmp_bin}:/usr/bin:/bin" \
        WINDOW_LAYOUT_LIVE_PID="${live_pid}" \
        WINDOW_LAYOUT_PS_MODE="${ps_mode}" \
        home_files/bin/window-layout restore \
        aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa 2>&1
    )"; then
      echo "Expected ${ps_mode} inspection of a live restore lock to fail closed." >&2
      return 1
    fi
    if ! printf '%s\n' "${output}" | grep -Fqi "restore lock"; then
      echo "Expected ${ps_mode} inspection failure to identify the live restore lock; got:" >&2
      echo "${output}" >&2
      return 1
    fi
    if [ ! -d "${tmp_home}/.window-layouts/.restore.lock" ] ||
      [ "$(cat "${tmp_home}/.window-layouts/.restore.lock/pid")" != "${lock_record}" ]; then
      echo "Expected ${ps_mode} inspection failure to preserve the live restore lock." >&2
      return 1
    fi
  done
}

check_window_layout_uuid_layout_discovery() {
  status "Checking window-layout UUID-based layout discovery"
  local tmp_home
  local legacy_uuid_home
  local legacy_name_home
  local count_only_home
  local unavailable_uuid_home
  local unavailable_uuid_bin
  local conflict_home
  local exact_conflict_home
  local backup_home
  local backup_id="34343434343434343434343434343434"
  local expected_active
  local expected_backup
  local tmp_bin
  local output

  tmp_home="$(validation_workspace window-layout-uuid-home)"
  tmp_bin="$(validation_workspace window-layout-uuid-bin)"
  mkdir -p "${tmp_home}/.window-layouts"
  cat > "${tmp_home}/.window-layouts/eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee" <<'JSON'
[
  {
    "app": "TestApp",
    "title": "Stable window",
    "yabai_window_id": 51,
    "window_frame": {"x": 100, "y": 100, "w": 900, "h": 700},
    "display": "Old display name",
    "display_uuid": "stable-display-uuid",
    "display_slot": 0,
    "display_key": "uuid:stable-display-uuid",
    "fullscreen": false
  }
]
JSON

  cat > "${tmp_bin}/swift" <<'SH'
#!/usr/bin/env bash
case "${2:-}" in
  *JSONSerialization*)
    printf '%s\n' '[{"name":"Renamed display","uuid":"stable-display-uuid","display_id":1,"x":0,"y":0,"w":1920,"h":1080,"slot":0}]'
    ;;
  *"var names"*)
    printf '%s\n' 'Renamed display'
    ;;
  *)
    printf '%s\n' 'Renamed display:1920x1080'
    ;;
esac
SH
  cat > "${tmp_bin}/yabai" <<'SH'
#!/usr/bin/env bash
case "$*" in
  "-m query --displays")
    printf '%s\n' '[{"index":1,"uuid":"stable-display-uuid","frame":{"x":0,"y":0,"w":1920,"h":1080}}]'
    ;;
  "-m query --windows")
    printf '%s\n' '[{"id":51,"app":"TestApp","title":"Stable window","display":1,"frame":{"x":100,"y":100,"w":900,"h":700},"is-native-fullscreen":false}]'
    ;;
  *)
    exit 1
    ;;
esac
SH
  cat > "${tmp_bin}/osascript" <<'SH'
#!/usr/bin/env bash
printf '%s\n' 'ok'
SH
  cat > "${tmp_bin}/md5" <<'SH'
#!/usr/bin/env bash
cat >/dev/null
printf '%s\n' 'ffffffffffffffffffffffffffffffff'
SH
  cat > "${tmp_bin}/xcode-select" <<'SH'
#!/usr/bin/env bash
[ "${1:-}" = "-p" ] || exit 1
printf '%s\n' '/Library/Developer/CommandLineTools'
SH
  chmod +x "${tmp_bin}/"*

  if ! output="$(
    HOME="${tmp_home}" PATH="${tmp_bin}:/usr/bin:/bin" \
      home_files/bin/window-layout restore 2>&1
  )"; then
    echo "Expected a renamed display to find its saved layout by UUID:" >&2
    echo "${output}" >&2
    return 1
  fi
  if ! printf '%s\n' "${output}" | grep -Fq "All windows are already on the correct displays."; then
    echo "Expected the UUID-matched layout to restore without moves; got:" >&2
    echo "${output}" >&2
    return 1
  fi

  legacy_uuid_home="$(validation_workspace window-layout-legacy-uuid-home)"
  mkdir -p "${legacy_uuid_home}/.window-layouts"
  cat > "${legacy_uuid_home}/.window-layouts/99999999999999999999999999999999" <<'JSON'
[
  {
    "app": "TestApp",
    "title": "Stable window",
    "yabai_window_id": 51,
    "window_frame": {"x": 100, "y": 100, "w": 900, "h": 700},
    "display": "Old display name",
    "display_slot": 0,
    "display_key": "uuid:STABLE-DISPLAY-UUID",
    "fullscreen": false
  }
]
JSON
  if output="$(
    HOME="${legacy_uuid_home}" PATH="${tmp_bin}:/usr/bin:/bin" \
      home_files/bin/window-layout restore 2>&1
  )"; then
    :
  else
    echo "Expected a legacy UUID-only layout to resolve by display identity:" >&2
    echo "${output}" >&2
    return 1
  fi
  if ! printf '%s\n' "${output}" | grep -Fq "All windows are already on the correct displays."; then
    echo "Expected the legacy UUID-only layout to restore without moves; got:" >&2
    echo "${output}" >&2
    return 1
  fi

  count_only_home="$(validation_workspace window-layout-count-only-home)"
  mkdir -p "${count_only_home}/.window-layouts"
  cat > "${count_only_home}/.window-layouts/abababababababababababababababab" <<'JSON'
[
  {
    "app": "TestApp",
    "title": "Unrelated layout",
    "yabai_window_id": 51,
    "window_frame": {"x": 100, "y": 100, "w": 900, "h": 700},
    "display": "Unrelated display",
    "display_slot": 0,
    "fullscreen": false
  }
]
JSON
  if output="$(
    HOME="${count_only_home}" PATH="${tmp_bin}:/usr/bin:/bin" \
      home_files/bin/window-layout restore 2>&1
  )"; then
    echo "Expected a UUID-less layout with no matching display names not to be selected." >&2
    echo "${output}" >&2
    return 1
  fi
  if ! printf '%s\n' "${output}" | grep -Fq "No saved layout for current display config"; then
    echo "Expected a UUID-less layout with only a display-count match to be rejected; got:" >&2
    echo "${output}" >&2
    return 1
  fi

  legacy_name_home="$(validation_workspace window-layout-legacy-name-home)"
  mkdir -p "${legacy_name_home}/.window-layouts"
  cat > "${legacy_name_home}/.window-layouts/cdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcd" <<'JSON'
[
  {
    "app": "TestApp",
    "title": "Stable window",
    "yabai_window_id": 51,
    "window_frame": {"x": 100, "y": 100, "w": 900, "h": 700},
    "display": "Renamed display",
    "display_slot": 0,
    "fullscreen": false
  }
]
JSON
  if output="$(
    HOME="${legacy_name_home}" PATH="${tmp_bin}:/usr/bin:/bin" \
      home_files/bin/window-layout restore 2>&1
  )"; then
    :
  else
    echo "Expected a legacy UUID-less layout with a matching display name to resolve:" >&2
    echo "${output}" >&2
    return 1
  fi
  if ! printf '%s\n' "${output}" | grep -Fq "All windows are already on the correct displays."; then
    echo "Expected the legacy UUID-less layout to restore without moves; got:" >&2
    echo "${output}" >&2
    return 1
  fi

  unavailable_uuid_home="$(validation_workspace window-layout-unavailable-uuid-home)"
  unavailable_uuid_bin="$(validation_workspace window-layout-unavailable-uuid-bin)"
  mkdir -p "${unavailable_uuid_home}/.window-layouts"
  cp \
    "${tmp_home}/.window-layouts/eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee" \
    "${unavailable_uuid_home}/.window-layouts/ffffffffffffffffffffffffffffffff"
  cp "${tmp_bin}/"* "${unavailable_uuid_bin}/"
  cat > "${unavailable_uuid_bin}/swift" <<'SH'
#!/usr/bin/env bash
case "${2:-}" in
  *JSONSerialization*)
    printf '%s\n' '[{"name":"Renamed display","uuid":"","display_id":1,"x":0,"y":0,"w":1920,"h":1080,"slot":0}]'
    ;;
  *"var names"*)
    printf '%s\n' 'Renamed display'
    ;;
  *)
    printf '%s\n' 'Renamed display:1920x1080'
    ;;
esac
SH
  chmod +x "${unavailable_uuid_bin}/swift"
  if output="$(
    HOME="${unavailable_uuid_home}" PATH="${unavailable_uuid_bin}:/usr/bin:/bin" \
      home_files/bin/window-layout restore ffffffffffffffffffffffffffffffff 2>&1
  )"; then
    echo "Expected UUID-bearing layouts to fail closed when current UUIDs are unavailable." >&2
    return 1
  fi
  if ! printf '%s\n' "${output}" | grep -Fq "current display UUIDs are unavailable"; then
    echo "Expected missing current UUIDs to reject the saved layout; got:" >&2
    echo "${output}" >&2
    return 1
  fi

  conflict_home="$(validation_workspace window-layout-uuid-conflict-home)"
  mkdir -p "${conflict_home}/.window-layouts"
  cat > "${conflict_home}/.window-layouts/12121212121212121212121212121212" <<'JSON'
[
  {
    "app": "TestApp",
    "title": "Wrong physical display",
    "yabai_window_id": 52,
    "window_frame": {"x": 100, "y": 100, "w": 900, "h": 700},
    "display": "Renamed display",
    "display_uuid": "different-display-uuid",
    "display_slot": 0,
    "display_key": "uuid:different-display-uuid",
    "fullscreen": false
  }
]
JSON
  if output="$(
    HOME="${conflict_home}" PATH="${tmp_bin}:/usr/bin:/bin" \
      home_files/bin/window-layout restore 2>&1
  )"; then
    echo "Expected conflicting UUID metadata not to match by display name." >&2
    return 1
  fi
  if ! printf '%s\n' "${output}" | grep -Fq "No saved layout for current display config"; then
    echo "Expected conflicting UUID metadata to produce no matching layout; got:" >&2
    echo "${output}" >&2
    return 1
  fi

  exact_conflict_home="$(validation_workspace window-layout-exact-uuid-conflict-home)"
  mkdir -p "${exact_conflict_home}/.window-layouts"
  cp \
    "${conflict_home}/.window-layouts/12121212121212121212121212121212" \
    "${exact_conflict_home}/.window-layouts/ffffffffffffffffffffffffffffffff"
  if output="$(
    HOME="${exact_conflict_home}" PATH="${tmp_bin}:/usr/bin:/bin" \
      home_files/bin/window-layout restore 2>&1
  )"; then
    echo "Expected an exact hash hit with conflicting UUID metadata to be rejected." >&2
    return 1
  fi
  if ! printf '%s\n' "${output}" | grep -Fq "does not match the current display UUIDs"; then
    echo "Expected exact hash conflicts to report the UUID mismatch; got:" >&2
    echo "${output}" >&2
    return 1
  fi

  backup_home="$(validation_workspace window-layout-backup-uuid-home)"
  expected_active="${backup_home}/expected-active"
  expected_backup="${backup_home}/expected-backup"
  mkdir -p "${backup_home}/.window-layouts"
  cp \
    "${tmp_home}/.window-layouts/eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee" \
    "${backup_home}/.window-layouts/${backup_id}"
  cp \
    "${conflict_home}/.window-layouts/12121212121212121212121212121212" \
    "${backup_home}/.window-layouts/${backup_id}.bak"
  cp "${backup_home}/.window-layouts/${backup_id}" "${expected_active}"
  cp "${backup_home}/.window-layouts/${backup_id}.bak" "${expected_backup}"

  if output="$(
    HOME="${backup_home}" PATH="${tmp_bin}:/usr/bin:/bin" \
      home_files/bin/window-layout restore-backup "${backup_id}" 2>&1
  )"; then
    echo "Expected restore-backup to reject conflicting display UUIDs." >&2
    return 1
  fi
  if ! printf '%s\n' "${output}" | grep -Fq "does not match the current display UUIDs"; then
    echo "Expected restore-backup to report its UUID mismatch; got:" >&2
    echo "${output}" >&2
    return 1
  fi
  if ! cmp -s "${expected_active}" "${backup_home}/.window-layouts/${backup_id}"; then
    echo "Expected an incompatible backup not to replace the active layout." >&2
    return 1
  fi
  if ! cmp -s "${expected_backup}" "${backup_home}/.window-layouts/${backup_id}.bak"; then
    echo "Expected an incompatible backup to remain unchanged." >&2
    return 1
  fi
}

check_window_layout_restore_backup_recovery() {
  status "Checking window-layout restore-backup recovery"
  local tmp_home
  local tmp_bin
  local backup_id="56565656565656565656565656565656"
  local recovery_dir
  local expected_backup
  local output
  local real_mv

  tmp_home="$(validation_workspace window-layout-restore-backup-home)"
  tmp_bin="$(validation_workspace window-layout-restore-backup-bin)"
  recovery_dir="${tmp_home}/.window-layouts/.restore-backup-recovery/${backup_id}"
  expected_backup="${tmp_home}/expected-backup"
  mkdir -p "${tmp_home}/.window-layouts"
  cat > "${tmp_home}/.window-layouts/${backup_id}" <<'JSON'
[
  {
    "app": "ActiveApp",
    "title": "Active layout",
    "display": "Display",
    "display_uuid": "display-uuid",
    "display_slot": 0,
    "display_key": "uuid:display-uuid",
    "fullscreen": false
  }
]
JSON
  cat > "${tmp_home}/.window-layouts/${backup_id}.bak" <<'JSON'
[
  {
    "app": "BackupApp",
    "title": "Backup layout",
    "display": "Display",
    "display_uuid": "display-uuid",
    "display_slot": 0,
    "display_key": "uuid:display-uuid",
    "fullscreen": false
  }
]
JSON
  cp "${tmp_home}/.window-layouts/${backup_id}.bak" "${expected_backup}"

  cat > "${tmp_bin}/swift" <<'SH'
#!/usr/bin/env bash
printf '%s\n' '[{"name":"Display","uuid":"display-uuid","display_id":1,"x":0,"y":0,"w":1920,"h":1080,"slot":0}]'
SH
  cat > "${tmp_bin}/yabai" <<'SH'
#!/usr/bin/env bash
exit 0
SH
  cat > "${tmp_bin}/osascript" <<'SH'
#!/usr/bin/env bash
printf '%s\n' 'ok'
SH
  cat > "${tmp_bin}/md5" <<'SH'
#!/usr/bin/env bash
cat >/dev/null
printf '%s\n' '56565656565656565656565656565656'
SH
  cat > "${tmp_bin}/xcode-select" <<'SH'
#!/usr/bin/env bash
[ "${1:-}" = "-p" ] || exit 1
printf '%s\n' '/Library/Developer/CommandLineTools'
SH
  real_mv="$(command -v mv)"
  cat > "${tmp_bin}/mv" <<SH
#!/usr/bin/env bash
source_path="\${2:-}"
destination_path="\${3:-}"
case "\${source_path}" in
  */.restore-backup-recovery/*/backup)
    case "\${destination_path}" in
      */${backup_id}.bak)
        if [ "\${WINDOW_LAYOUT_TEST_FAIL_STAGED_ROLLBACK:-1}" -eq 1 ]; then
          exit 74
        fi
        ;;
      */${backup_id})
        exit 74
        ;;
    esac
    ;;
  */${backup_id}.bak)
    case "\${destination_path}" in
      */${backup_id})
        if [ "\${WINDOW_LAYOUT_TEST_FAIL_ACTIVE_ROLLBACK:-0}" -eq 1 ]; then
          exit 74
        fi
        ;;
    esac
    ;;
esac
exec "${real_mv}" "\$@"
SH
  chmod +x "${tmp_bin}/"*

  if output="$(
    HOME="${tmp_home}" PATH="${tmp_bin}:/usr/bin:/bin" \
      home_files/bin/window-layout restore-backup "${backup_id}" 2>&1
  )"; then
    echo "Expected restore-backup to fail when rollback cannot restore its backup copy." >&2
    return 1
  fi
  if ! printf '%s\n' "${output}" | grep -Fq "rollback is incomplete"; then
    echo "Expected restore-backup to report incomplete rollback; got:" >&2
    echo "${output}" >&2
    return 1
  fi
  if ! printf '%s\n' "${output}" | grep -Fq "${recovery_dir}"; then
    echo "Expected restore-backup to report its deterministic recovery path; got:" >&2
    echo "${output}" >&2
    return 1
  fi
  if [ ! -f "${recovery_dir}/backup" ]; then
    echo "Expected staged backup data to remain at the recovery path." >&2
    return 1
  fi
  if ! cmp -s "${expected_backup}" "${recovery_dir}/backup"; then
    echo "Expected the staged recovery copy to preserve the only backup." >&2
    return 1
  fi
  if ! grep -Fq "Active layout" "${tmp_home}/.window-layouts/${backup_id}"; then
    echo "Expected rollback to restore the active layout in place." >&2
    return 1
  fi

  rm -rf "${recovery_dir}"
  cp "${expected_backup}" "${tmp_home}/.window-layouts/${backup_id}.bak"
  if output="$(
    HOME="${tmp_home}" PATH="${tmp_bin}:/usr/bin:/bin" \
      WINDOW_LAYOUT_TEST_FAIL_STAGED_ROLLBACK=0 \
      WINDOW_LAYOUT_TEST_FAIL_ACTIVE_ROLLBACK=1 \
      home_files/bin/window-layout restore-backup "${backup_id}" 2>&1
  )"; then
    echo "Expected restore-backup to fail when active-layout rollback cannot complete." >&2
    return 1
  fi
  if ! printf '%s\n' "${output}" | grep -Fq "rollback is incomplete"; then
    echo "Expected active-layout rollback failure to be reported; got:" >&2
    echo "${output}" >&2
    return 1
  fi
  if [ ! -f "${recovery_dir}/backup" ] ||
    ! cmp -s "${expected_backup}" "${recovery_dir}/backup"; then
    echo "Expected staged backup data to remain after active-layout rollback failure." >&2
    return 1
  fi
  if ! grep -Fq "Active layout" "${tmp_home}/.window-layouts/${backup_id}.bak"; then
    echo "Expected the active layout to remain recoverable after rollback failure." >&2
    return 1
  fi
}

check_window_layout_external_command_timeouts() {
  status "Checking window-layout external command timeouts"
  local tmp_home
  local tmp_bin
  local restore_osa_home
  local restore_yabai_home

  tmp_home="$(validation_workspace window-layout-timeout-home)"
  tmp_bin="$(validation_workspace window-layout-timeout-bin)"
  restore_osa_home="$(validation_workspace window-layout-timeout-restore-osa-home)"
  restore_yabai_home="$(validation_workspace window-layout-timeout-restore-yabai-home)"
  for restore_home in "${restore_osa_home}" "${restore_yabai_home}"; do
    mkdir -p "${restore_home}/.window-layouts"
    cat > "${restore_home}/.window-layouts/abababababababababababababababab" <<'JSON'
[
  {
    "app": "TestApp",
    "title": "Window to move",
    "yabai_window_id": 61,
    "window_frame": {"x": 2000, "y": 100, "w": 900, "h": 700},
    "display": "Target",
    "display_uuid": "target-uuid",
    "display_slot": 1,
    "display_key": "uuid:target-uuid",
    "fullscreen": false
  }
]
JSON
  done

  cat > "${tmp_bin}/swift" <<'SH'
#!/usr/bin/env bash
if [ "${WINDOW_LAYOUT_TEST_SWIFT_SLEEP:-0}" -eq 1 ]; then
  sleep 5
fi
case "${2:-}" in
  *JSONSerialization*)
    printf '%s\n' '[{"name":"Source","uuid":"source-uuid","display_id":1,"x":0,"y":0,"w":1920,"h":1080,"slot":0},{"name":"Target","uuid":"target-uuid","display_id":2,"x":1920,"y":0,"w":1920,"h":1080,"slot":1}]'
    ;;
  *)
    printf '%s\n' 'Source:1920x1080|Target:1920x1080'
    ;;
esac
SH
  cat > "${tmp_bin}/yabai" <<'SH'
#!/usr/bin/env bash
if [ "${WINDOW_LAYOUT_TEST_YABAI_VERIFY_SLEEP:-0}" -eq 1 ] &&
  [ "${1:-}" = "-m" ] && [ "${2:-}" = "query" ] &&
  [ "${3:-}" = "--windows" ] && [ "${4:-}" = "--window" ]; then
  sleep 5
fi
  if [ "${WINDOW_LAYOUT_TEST_YABAI_FALLBACK_SLEEP:-0}" -eq 1 ] &&
    [ "${1:-}" = "-m" ] && [ "${2:-}" = "window" ]; then
    sleep 5
  fi
  case "$*" in
  "-m query --displays")
    printf '%s\n' '[{"index":1,"uuid":"source-uuid","frame":{"x":0,"y":0,"w":1920,"h":1080}},{"index":2,"uuid":"target-uuid","frame":{"x":1920,"y":0,"w":1920,"h":1080}}]'
    ;;
  "-m query --windows")
    if [ "${WINDOW_LAYOUT_TEST_RESTORE:-0}" -eq 1 ]; then
      printf '%s\n' '[{"id":61,"app":"TestApp","title":"Window to move","display":1,"frame":{"x":100,"y":100,"w":900,"h":700},"is-native-fullscreen":false}]'
    else
      printf '%s\n' '[{"id":61,"app":"Google Chrome","title":"Example - Google Chrome","display":1,"frame":{"x":100,"y":100,"w":900,"h":700},"is-native-fullscreen":false}]'
    fi
    ;;
  "-m query --windows --window 61")
    if [ -f "${WINDOW_LAYOUT_TEST_STATE:-}" ]; then
      printf '%s\n' '{"id":61,"display":2,"is-native-fullscreen":false}'
    else
      printf '%s\n' '{"id":61,"display":1,"is-native-fullscreen":false}'
    fi
    ;;
  "-m query --spaces")
    printf '%s\n' '[{"index":201,"display":2,"is-native-fullscreen":false}]'
    ;;
  *)
    exit 1
    ;;
esac
SH
  cat > "${tmp_bin}/osascript" <<'SH'
#!/usr/bin/env bash
if [ "${WINDOW_LAYOUT_TEST_OSASCRIPT_SLEEP:-0}" -eq 1 ]; then
  sleep 5
fi
case "$*" in
  *"set bounds"*)
    if [ -n "${WINDOW_LAYOUT_TEST_STATE:-}" ]; then
      printf '%s\n' 'moved' > "${WINDOW_LAYOUT_TEST_STATE}"
    fi
    ;;
esac
printf '%s\n' 'ok'
SH
  cat > "${tmp_bin}/md5" <<'SH'
#!/usr/bin/env bash
cat >/dev/null
printf '%s\n' 'abababababababababababababababab'
SH
  cat > "${tmp_bin}/xcode-select" <<'SH'
#!/usr/bin/env bash
[ "${1:-}" = "-p" ] || exit 1
printf '%s\n' '/Library/Developer/CommandLineTools'
SH
  chmod +x "${tmp_bin}/"*

  if ! python3 - \
    "${PWD}/home_files/bin/window-layout" \
    "${tmp_home}" \
    "${tmp_bin}" \
    "${restore_osa_home}" \
    "${restore_yabai_home}" <<'PY'
import os
import pathlib
import subprocess
import sys

script, home, fake_bin, restore_osa_home, restore_yabai_home = sys.argv[1:]
base_env = os.environ.copy()
base_env.update({
    "HOME": home,
    "PATH": f"{fake_bin}:/usr/bin:/bin",
    "WINDOW_LAYOUT_COMMAND_TIMEOUT": "0.1",
})

swift_env = base_env.copy()
swift_env["WINDOW_LAYOUT_TEST_SWIFT_SLEEP"] = "1"
try:
    swift_result = subprocess.run(
        [script, "list"],
        env=swift_env,
        capture_output=True,
        text=True,
        timeout=2,
    )
except subprocess.TimeoutExpired:
    raise SystemExit("window-layout did not bound a stuck Swift invocation")
if swift_result.returncode == 0 or "timed out" not in (swift_result.stdout + swift_result.stderr):
    raise SystemExit(
        "window-layout did not report the Swift timeout: "
        + swift_result.stdout
        + swift_result.stderr
    )

try:
    save_env = base_env.copy()
    save_env["WINDOW_LAYOUT_TEST_OSASCRIPT_SLEEP"] = "1"
    save_result = subprocess.run(
        [script, "save"],
        env=save_env,
        capture_output=True,
        text=True,
        timeout=2,
    )
except subprocess.TimeoutExpired:
    raise SystemExit("window-layout did not bound a stuck osascript invocation")
if save_result.returncode != 0:
    raise SystemExit(
        "window-layout did not continue safely after AppleScript metadata timed out: "
        + save_result.stdout
        + save_result.stderr
    )

def restore(home, extra, label):
    restore_env = base_env.copy()
    restore_env["HOME"] = home
    restore_env["WINDOW_LAYOUT_TEST_RESTORE"] = "1"
    restore_env.update(extra)
    try:
        result = subprocess.run(
            [
                script,
                "restore",
                "abababababababababababababababab",
            ],
            env=restore_env,
            capture_output=True,
            text=True,
            timeout=2,
        )
    except subprocess.TimeoutExpired:
        raise SystemExit(f"window-layout did not bound {label} restore command timeout")
    return result

osa_result = restore(
    restore_osa_home,
    {
        "WINDOW_LAYOUT_TEST_OSASCRIPT_SLEEP": "1",
        "WINDOW_LAYOUT_DELAY_SCALE": "0",
    },
    "osascript",
)
osa_debug = pathlib.Path(restore_osa_home, ".window-layouts", "debug.log")
osa_output = osa_result.stdout + osa_result.stderr
if osa_debug.exists():
    osa_output += osa_debug.read_text()
if osa_result.returncode == 0 or "osascript_timeout" not in osa_output:
    raise SystemExit(
        "window-layout did not fail explicitly when restore osascript timed out "
        f"(rc={osa_result.returncode}): "
        + osa_output
    )

yabai_result = restore(
    restore_yabai_home,
    {
        "WINDOW_LAYOUT_TEST_STATE": os.path.join(restore_yabai_home, "moved"),
        "WINDOW_LAYOUT_TEST_YABAI_VERIFY_SLEEP": "1",
        "WINDOW_LAYOUT_DELAY_SCALE": "0",
    },
    "yabai verification",
)
yabai_debug = pathlib.Path(restore_yabai_home, ".window-layouts", "debug.log")
yabai_output = yabai_result.stdout + yabai_result.stderr
if yabai_debug.exists():
    yabai_output += yabai_debug.read_text()
if yabai_result.returncode == 0 or "verify_yabai_timeout" not in yabai_output:
    raise SystemExit(
        "window-layout did not fail explicitly when restore yabai verification timed out: "
        + yabai_output
    )

pathlib.Path(
    restore_yabai_home,
    ".window-layouts",
    "abababababababababababababababab",
).write_text(
    """[
  {
    "app": "TestApp",
    "title": "Window to move",
    "yabai_window_id": 61,
    "window_frame": {"x": 2000, "y": 100, "w": 900, "h": 700},
    "display": "Target",
    "display_uuid": "target-uuid",
    "display_slot": 1,
    "display_key": "uuid:target-uuid",
    "fullscreen": true
  }
]
"""
)
fallback_result = restore(
    restore_yabai_home,
    {
        "WINDOW_LAYOUT_TEST_STATE": "",
        "WINDOW_LAYOUT_TEST_YABAI_FALLBACK_SLEEP": "1",
        "WINDOW_LAYOUT_DELAY_SCALE": "0",
    },
    "yabai fallback",
)
fallback_debug = pathlib.Path(restore_yabai_home, ".window-layouts", "debug.log")
fallback_output = fallback_result.stdout + fallback_result.stderr
if fallback_debug.exists():
    fallback_output += fallback_debug.read_text()
if fallback_result.returncode == 0 or "yabai_move_cmd rc=-1" not in fallback_output:
    raise SystemExit(
        "window-layout did not fail explicitly when restore yabai fallback timed out: "
        + fallback_output
    )

PY
  then
    return 1
  fi
}
