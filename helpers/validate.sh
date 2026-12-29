#!/usr/bin/env bash
set -euo pipefail

BASE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${BASE_DIR}"

# These production helpers are co-required and must be loaded in this order.
source "${BASE_DIR}/helpers/extensions.sh"
source "${BASE_DIR}/helpers/hosts.sh"
source "${BASE_DIR}/helpers/role_dependencies.sh"

# Validation modules contain definitions only; this entry point owns execution.
source "${BASE_DIR}/helpers/validation/cleanup.sh"
source "${BASE_DIR}/helpers/validation/lifecycle.sh"
source "${BASE_DIR}/helpers/validation/core.sh"
source "${BASE_DIR}/helpers/validation/roles.sh"
source "${BASE_DIR}/helpers/validation/fixtures.sh"
source "${BASE_DIR}/helpers/validation/extensions.sh"
source "${BASE_DIR}/helpers/validation/integrations.sh"
source "${BASE_DIR}/helpers/validation/links.sh"
source "${BASE_DIR}/helpers/validation/dispatch.sh"

usage() {
  cat <<'USAGE'
Usage: helpers/validate.sh [--all-roles|--extensions|--core-only]

Runs non-mutating validation checks:
  - Bash syntax checks
  - Python syntax checks
  - Apt directive message checks
  - Optional zsh syntax checks when zsh is installed
  - Host role reference checks
  - Role dependency graph checks
  - Role dependency dry-run safety checks
  - Host-family package and setup checks
  - Extension discovery, host selection, and active-code integrity checks
  - Dotbot link target checks
  - Rex project picker syntax, regression, and safe role dry-run checks
  - Direct Bun and Claude dependency dry-run checks
  - Copilot agent/skill format and setup link checks, plus plugin setup checks
  - README generated command documentation drift checks
  - Dotbot dry-runs using a temporary HOME

By default, role checks are limited to Linux/WSL-oriented hosts: unix, wsl, docker.
Use --all-roles to include every role config, including optional Bun/Claude,
macOS, and zsh roles.
Use --core-only to skip repository-specific extension validators while retaining
portable synthetic extension checks. It cannot be combined with --extensions.
USAGE
}

ALL_ROLES=0
EXTENSIONS_ONLY=0
CORE_ONLY=0
for arg in "$@"; do
  case "${arg}" in
    --all-roles)
      ALL_ROLES=1
      ;;
    --extensions)
      EXTENSIONS_ONLY=1
      ;;
    --core-only)
      CORE_ONLY=1
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown option: ${arg}" >&2
      usage >&2
      exit 2
      ;;
  esac
done

if [ "${CORE_ONLY}" -eq 1 ] && [ "${EXTENSIONS_ONLY}" -eq 1 ]; then
  echo "--core-only cannot be combined with --extensions." >&2
  usage >&2
  exit 2
fi

if ! VALIDATION_TMP_PARENT="$(extensions_resolve_temp_parent)"; then
  exit 1
fi
VALIDATION_ROOT="$(mktemp -d "${VALIDATION_TMP_PARENT%/}/dotfiles-validation-XXXXXX")" || {
  echo "error: unable to create validation temporary directory." >&2
  exit 1
}
if [ ! -d "${VALIDATION_ROOT}" ]; then
  echo "error: validation temporary directory was not created." >&2
  exit 1
fi
VALIDATION_CLEANUP_REGISTRY_FILE="${VALIDATION_ROOT}/cleanup-registry"
: > "${VALIDATION_CLEANUP_REGISTRY_FILE}"
printf '%s\n' "${VALIDATION_ROOT}" >> "${VALIDATION_CLEANUP_REGISTRY_FILE}"
VALIDATION_CLEANUP_PREVIOUS_EXIT_TRAP="$(trap -p EXIT || true)"
VALIDATION_CLEANUP_PREVIOUS_INT_TRAP="$(trap -p INT || true)"
VALIDATION_CLEANUP_PREVIOUS_TERM_TRAP="$(trap -p TERM || true)"
trap 'validation_cleanup_exit_trap "$?"' EXIT
trap 'validation_cleanup_signal_trap INT "$?"' INT
trap 'validation_cleanup_signal_trap TERM "$?"' TERM

main() {
  check_bash_3_2_compatibility
  check_bash_3_2_empty_array_compatibility
  check_host_helper_layout

  VALIDATION_MODE_HANDLED=0
  validation_dispatch_focused_mode
  if [ "${VALIDATION_MODE_HANDLED}" -eq 1 ]; then
    return 0
  fi

  if [ "${EXTENSIONS_ONLY}" -eq 1 ]; then
    validation_run_extension_suite
    status "Extension foundation validation passed"
    return 0
  fi

  validation_run_full_suite
  status "Validation passed"
}

main "$@"
