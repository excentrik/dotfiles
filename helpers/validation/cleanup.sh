#!/usr/bin/env bash

# Sourced by helpers/validate.sh; definitions only.

validation_restore_cleanup_traps() {
  extensions_restore_saved_trap EXIT "${VALIDATION_CLEANUP_PREVIOUS_EXIT_TRAP}"
  extensions_restore_saved_trap INT "${VALIDATION_CLEANUP_PREVIOUS_INT_TRAP}"
  extensions_restore_saved_trap TERM "${VALIDATION_CLEANUP_PREVIOUS_TERM_TRAP}"
}

validation_cleanup_registered() {
  local workspace
  local cleanup_status=0

  if [ -f "${VALIDATION_CLEANUP_REGISTRY_FILE}" ]; then
    while IFS= read -r workspace || [ -n "${workspace}" ]; do
      [ -n "${workspace}" ] || continue
      case "${workspace}" in
        "${VALIDATION_ROOT}"|"${VALIDATION_ROOT}"/*)
          if { [ -e "${workspace}" ] || [ -L "${workspace}" ]; } && {
            ! rm -rf -- "${workspace}" ||
              [ -e "${workspace}" ] || [ -L "${workspace}" ];
          }; then
            cleanup_status=1
          fi
          ;;
        *)
          cleanup_status=1
          ;;
      esac
    done < "${VALIDATION_CLEANUP_REGISTRY_FILE}"
  fi
  if ! rm -f -- "${VALIDATION_CLEANUP_REGISTRY_FILE}" || [ -e "${VALIDATION_CLEANUP_REGISTRY_FILE}" ]; then
    cleanup_status=1
  fi
  return "${cleanup_status}"
}

validation_cleanup_exit_trap() {
  local status="$1"

  validation_cleanup_registered || true
  validation_restore_cleanup_traps
  exit "${status}"
}

validation_cleanup_signal_trap() {
  local signal="$1"
  local status="$2"

  validation_cleanup_registered || true
  validation_restore_cleanup_traps
  kill "-${signal}" "$$" 2>/dev/null || true
  case "${signal}" in
    INT)
      exit 130
      ;;
    TERM)
      exit 143
      ;;
  esac
  exit "${status}"
}

validation_register_cleanup() {
  case "$1" in
    "${VALIDATION_ROOT}"|"${VALIDATION_ROOT}"/*)
      printf '%s\n' "$1" >> "${VALIDATION_CLEANUP_REGISTRY_FILE}"
      ;;
    *)
      echo "error: refusing to register validation path outside its temporary root: '$1'." >&2
      return 1
      ;;
  esac
}
