#!/usr/bin/env bash

# Sourced by helpers/validate.sh; definitions only.
# Depends on cleanup.sh for the validation root and registry.

status() {
  printf '\n==> %s\n' "$1"
}

validation_workspace() {
  local label="$1"
  local workspace

  case "${label}" in
    ""|*[!A-Za-z0-9._-]*)
      echo "error: invalid validation workspace label: '${label}'." >&2
      return 1
      ;;
  esac
  if ! workspace="$(mktemp -d "${VALIDATION_ROOT}/${label}-XXXXXX")"; then
    echo "error: unable to create validation workspace for '${label}'." >&2
    return 1
  fi
  validation_register_cleanup "${workspace}" || {
    rm -rf -- "${workspace}"
    return 1
  }
  printf '%s\n' "${workspace}"
}

validation_cleanup_failure_probe() {
  local workspace

  workspace="$(validation_workspace cleanup-failure-probe)"
  printf '%s\n%s\n' "${workspace}" "${VALIDATION_CLEANUP_REGISTRY_FILE}" \
    > "${VALIDATE_CLEANUP_PROBE_LOG}"
  return 1
}

validation_cleanup_success_probe() {
  local workspace

  workspace="$(validation_workspace cleanup-success-probe)"
  printf '%s\n%s\n' "${workspace}" "${VALIDATION_CLEANUP_REGISTRY_FILE}" \
    > "${VALIDATE_CLEANUP_PROBE_LOG}"
  return 0
}

validation_cleanup_signal_probe() {
  local workspace

  workspace="$(validation_workspace cleanup-signal-probe)"
  printf '%s\n%s\n' "${workspace}" "${VALIDATION_CLEANUP_REGISTRY_FILE}" \
    > "${VALIDATE_CLEANUP_PROBE_LOG}"
  while :; do
    sleep 1
  done
}

check_validation_cleanup_registry() {
  status "Checking validation fixture cleanup on normal, failure, INT, and TERM runs"
  local controller
  local failure_log
  local signal_log
  local output
  local probe_pid
  local probe_status
  local failure_workspace
  local failure_registry
  local signal_workspace
  local signal_registry
  local normal_log
  local normal_workspace
  local normal_registry
  local int_log
  local int_workspace
  local int_registry
  local attempt
  local in_repo_parent
  local in_repo_root
  local in_repo_output

  controller="$(validation_workspace cleanup-controller)"
  in_repo_root="${BASE_DIR}/validation-state-probe"
  in_repo_parent="${in_repo_root}/deeper"
  mkdir -p "${in_repo_parent}"
  in_repo_output="${controller}/in-repository-output"
  if output="$(
    TMPDIR="${in_repo_parent}" \
    VALIDATE_VALIDATION_CLEANUP_SUCCESS_PROBE=1 \
    VALIDATE_CLEANUP_PROBE_LOG="${in_repo_output}" \
    ./helpers/validate.sh --extensions 2>&1
  )"; then
    echo "Expected validation to reject a temporary parent inside the repository: ${output}" >&2
    rm -rf "${in_repo_root}" "${controller}"
    return 1
  fi
  if ! printf '%s\n' "${output}" | grep -Fq "outside the repository"; then
    echo "Expected an explicit repository containment error for validation state: ${output}" >&2
    rm -rf "${in_repo_root}" "${controller}"
    return 1
  fi
  rm -rf "${in_repo_root}"

  normal_log="${controller}/normal.log"
  if ! output="$(
    VALIDATE_VALIDATION_CLEANUP_SUCCESS_PROBE=1 \
    VALIDATE_CLEANUP_PROBE_LOG="${normal_log}" \
    ./helpers/validate.sh --extensions 2>&1
  )"; then
    echo "Expected validation success probe to pass: ${output}" >&2
    rm -rf "${controller}"
    return 1
  fi
  normal_workspace="$(sed -n '1p' "${normal_log}")"
  normal_registry="$(sed -n '2p' "${normal_log}")"
  case "${normal_workspace}" in
    "${BASE_DIR}"|"${BASE_DIR}"/*)
      echo "Expected normal validation state outside the repository: ${normal_workspace}" >&2
      rm -rf "${controller}"
      return 1
      ;;
  esac
  case "${normal_registry}" in
    "${BASE_DIR}"|"${BASE_DIR}"/*)
      echo "Expected normal validation registry outside the repository: ${normal_registry}" >&2
      rm -rf "${controller}"
      return 1
      ;;
  esac
  if [ ! -s "${normal_log}" ] || [ -e "${normal_workspace}" ] ||
    [ -e "${normal_registry}" ]; then
    echo "Expected normal validation cleanup to remove its fixture root." >&2
    rm -rf "${normal_workspace}" "${normal_registry}" "${controller}"
    return 1
  fi

  failure_log="${controller}/failure.log"
  signal_log="${controller}/signal.log"
  if output="$(
    VALIDATE_VALIDATION_CLEANUP_FAILURE_PROBE=1 \
    VALIDATE_CLEANUP_PROBE_LOG="${failure_log}" \
    ./helpers/validate.sh --extensions 2>&1
  )"; then
    echo "Expected validation failure probe to fail." >&2
    rm -rf "${controller}"
    return 1
  fi
  failure_workspace="$(sed -n '1p' "${failure_log}")"
  failure_registry="$(sed -n '2p' "${failure_log}")"
  case "${failure_workspace}" in
    "${BASE_DIR}"|"${BASE_DIR}"/*)
      echo "Expected failing validation state outside the repository: ${failure_workspace}" >&2
      rm -rf "${controller}"
      return 1
      ;;
  esac
  case "${failure_registry}" in
    "${BASE_DIR}"|"${BASE_DIR}"/*)
      echo "Expected failing validation registry outside the repository: ${failure_registry}" >&2
      rm -rf "${controller}"
      return 1
      ;;
  esac
  if [ ! -s "${failure_log}" ] || [ -e "${failure_workspace}" ] ||
    [ -e "${failure_registry}" ]; then
    echo "Expected validation failure cleanup to remove its fixture root; got: ${output}" >&2
    rm -rf "${failure_workspace}" "${failure_registry}" "${controller}"
    return 1
  fi

  int_log="${controller}/int.log"
  env \
    VALIDATE_VALIDATION_CLEANUP_INT_PROBE=1 \
    VALIDATE_CLEANUP_PROBE_LOG="${int_log}" \
    python3 -c \
      'import os, signal
try:
    os.setsid()
except OSError:
    os.setpgid(0, 0)
signal.signal(signal.SIGINT, signal.SIG_DFL)
os.execv("./helpers/validate.sh", ["./helpers/validate.sh", "--extensions"])' \
    > "${controller}/int-output" 2>&1 &
  probe_pid=$!
  attempt=0
  while [ ! -s "${int_log}" ] && [ "${attempt}" -lt 50 ]; do
    sleep 0.1
    attempt=$((attempt + 1))
  done
  if [ ! -s "${int_log}" ]; then
    kill -TERM "${probe_pid}" 2>/dev/null || true
    wait "${probe_pid}" 2>/dev/null || true
    echo "Validation INT cleanup probe did not start." >&2
    rm -rf "${controller}"
    return 1
  fi
  int_workspace="$(sed -n '1p' "${int_log}")"
  int_registry="$(sed -n '2p' "${int_log}")"
  case "${int_workspace}" in
    "${BASE_DIR}"|"${BASE_DIR}"/*)
      echo "Expected INT validation state outside the repository: ${int_workspace}" >&2
      kill -TERM "${probe_pid}" 2>/dev/null || true
      wait "${probe_pid}" 2>/dev/null || true
      rm -rf "${controller}"
      return 1
      ;;
  esac
  case "${int_registry}" in
    "${BASE_DIR}"|"${BASE_DIR}"/*)
      echo "Expected INT validation registry outside the repository: ${int_registry}" >&2
      kill -TERM "${probe_pid}" 2>/dev/null || true
      wait "${probe_pid}" 2>/dev/null || true
      rm -rf "${controller}"
      return 1
      ;;
  esac
  kill -INT "${probe_pid}"
  probe_status=0
  wait "${probe_pid}" || probe_status=$?
  if [ "${probe_status}" -eq 0 ] || [ -e "${int_workspace}" ] ||
    [ -e "${int_registry}" ]; then
    echo "Expected INT to clean validation fixtures; status=${probe_status}, root=${int_workspace}" >&2
    rm -rf "${int_workspace}" "${int_registry}" "${controller}"
    return 1
  fi

  VALIDATE_VALIDATION_CLEANUP_SIGNAL_PROBE=1 \
  VALIDATE_CLEANUP_PROBE_LOG="${signal_log}" \
  ./helpers/validate.sh --extensions > "${controller}/signal-output" 2>&1 &
  probe_pid=$!
  attempt=0
  while [ ! -s "${signal_log}" ] && [ "${attempt}" -lt 50 ]; do
    sleep 0.1
    attempt=$((attempt + 1))
  done
  if [ ! -s "${signal_log}" ]; then
    kill -TERM "${probe_pid}" 2>/dev/null || true
    wait "${probe_pid}" 2>/dev/null || true
    echo "Validation signal cleanup probe did not start." >&2
    rm -rf "${controller}"
    return 1
  fi
  signal_workspace="$(sed -n '1p' "${signal_log}")"
  signal_registry="$(sed -n '2p' "${signal_log}")"
  case "${signal_workspace}" in
    "${BASE_DIR}"|"${BASE_DIR}"/*)
      echo "Expected TERM validation state outside the repository: ${signal_workspace}" >&2
      kill -TERM "${probe_pid}" 2>/dev/null || true
      wait "${probe_pid}" 2>/dev/null || true
      rm -rf "${controller}"
      return 1
      ;;
  esac
  case "${signal_registry}" in
    "${BASE_DIR}"|"${BASE_DIR}"/*)
      echo "Expected TERM validation registry outside the repository: ${signal_registry}" >&2
      kill -TERM "${probe_pid}" 2>/dev/null || true
      wait "${probe_pid}" 2>/dev/null || true
      rm -rf "${controller}"
      return 1
      ;;
  esac
  kill -TERM "${probe_pid}"
  probe_status=0
  wait "${probe_pid}" || probe_status=$?
  if [ "${probe_status}" -eq 0 ] || [ -e "${signal_workspace}" ] ||
    [ -e "${signal_registry}" ]; then
    echo "Expected TERM to clean validation fixtures; status=${probe_status}, root=${signal_workspace}" >&2
    rm -rf "${signal_workspace}" "${signal_registry}" "${controller}"
    return 1
  fi
  rm -rf "${controller}"
}
