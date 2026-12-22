#!/usr/bin/env bash

# Sourced by helpers/validate.sh; definitions only.
# Depends on lifecycle.sh and the repository root set by the entry point.

extension_fixture_init() {
  local root="$1"

  mkdir -p \
    "${root}/helpers" \
    "${root}/dotbot/bin" \
    "${root}/meta/hosts" \
    "${root}/meta/host-families" \
    "${root}/meta/host-addons" \
    "${root}/meta/host-env" \
    "${root}/meta/role-addons" \
    "${root}/meta/roles"
  mkdir -p "${root}/home_files/bin"
  mkdir -p "${root}/helpers/validation"
  mkdir -p "${root}/dotbot/lib/pyyaml"
  if [ -d "${BASE_DIR}/dotbot/lib/pyyaml/lib" ]; then
    cp -R "${BASE_DIR}/dotbot/lib/pyyaml/lib" "${root}/dotbot/lib/pyyaml/"
  fi
  cp "${BASE_DIR}/generate_shortcuts_documentation.sh" "${root}/generate_shortcuts_documentation.sh"
  cp "${BASE_DIR}/meta/roles/bun.yaml" "${root}/meta/roles/bun.yaml"
  cp "${BASE_DIR}/meta/roles/claude.yaml" "${root}/meta/roles/claude.yaml"
  cp "${BASE_DIR}/helpers/extensions.sh" "${root}/helpers/extensions.sh"
  cp "${BASE_DIR}/helpers/hosts.sh" "${root}/helpers/hosts.sh"
  cp "${BASE_DIR}/helpers/python_resolver.sh" "${root}/helpers/python_resolver.sh"
  cp "${BASE_DIR}/helpers/role_dependencies.sh" "${root}/helpers/role_dependencies.sh"
  cp "${BASE_DIR}/helpers/submodules.sh" "${root}/helpers/submodules.sh"
  cp "${BASE_DIR}/helpers/validate.sh" "${root}/helpers/validate.sh"
  cp "${BASE_DIR}/helpers/validation/"*.sh "${root}/helpers/validation/"
  cp "${BASE_DIR}/install" "${root}/install"
  cp "${BASE_DIR}/install-role" "${root}/install-role"
  cp "${BASE_DIR}/home_files/.bash_prompt" "${root}/home_files/.bash_prompt"
  cp "${BASE_DIR}/home_files/bin/window-layout" \
    "${root}/home_files/bin/window-layout"
  chmod +x "${root}/install" "${root}/install-role"
  printf '%s\n' '- shell: []' > "${root}/meta/base.yaml"
  printf '%s\n' '- shell: []' > "${root}/meta/roles/core.yaml"
  cat > "${root}/dotbot/bin/dotbot" <<'SH'
#!/usr/bin/env bash
base=""
config=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    -d)
      base="$2"
      shift 2
      ;;
    -c)
      config="$2"
      shift 2
      ;;
    *)
      shift
      ;;
  esac
done
printf 'dotbot-base=%s config=%s\n' "${base}" "${config}"
SH
  chmod +x "${root}/dotbot/bin/dotbot"
  for host in osx unix wsl docker; do
    printf '%s\n' '- core: ~' > "${root}/meta/hosts/${host}.yaml"
  done
  for family in osx unix wsl docker; do
    printf '%s\n' "${family}" > "${root}/meta/host-families/${family}"
  done
}

extension_disabled_fixture_new() {
  local name="$1"
  local root

  root="$(validation_workspace "extension-${name}")" || return 1
  mkdir -p \
    "${root}/bin" \
    "${root}/helpers" \
    "${root}/dotbot/bin" \
    "${root}/dotbot/lib/pyyaml/lib/yaml" \
    "${root}/meta/hosts" \
    "${root}/meta/host-families" \
    "${root}/meta/roles" \
    "${root}/home_files"
  cp "${BASE_DIR}/helpers/extensions.sh" "${root}/helpers/extensions.sh"
  cp "${BASE_DIR}/helpers/hosts.sh" "${root}/helpers/hosts.sh"
  cp "${BASE_DIR}/helpers/python_resolver.sh" "${root}/helpers/python_resolver.sh"
  cp "${BASE_DIR}/helpers/role_dependencies.sh" "${root}/helpers/role_dependencies.sh"
  cp "${BASE_DIR}/helpers/submodules.sh" "${root}/helpers/submodules.sh"
  cp "${BASE_DIR}/install" "${root}/install"
  chmod +x "${root}/install"
  : > "${root}/dotbot/lib/pyyaml/lib/yaml/__init__.py"
  cat > "${root}/bin/python3" <<'SH'
#!/usr/bin/env bash
case "${1:-}" in
  -c)
    printf '%s\n' 3
    ;;
  *)
    case "${2:-}" in
      */tmux.yaml)
        printf '%s\n' submodules
        ;;
    esac
    ;;
esac
exit 0
SH
  chmod +x "${root}/bin/python3"
  cat > "${root}/dotbot/bin/dotbot" <<'SH'
#!/usr/bin/env bash
config=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    -c)
      config="$2"
      shift 2
      ;;
    *)
      shift
      ;;
  esac
done
printf 'dotbot-base=%s config=%s\n' "${PWD}" "${config}"
SH
  chmod +x "${root}/dotbot/bin/dotbot"
  printf '%s\n' '- core: ~' > "${root}/meta/base.yaml"
  for host in osx unix wsl docker; do
    printf '%s\n' '- core: ~' > "${root}/meta/hosts/${host}.yaml"
    printf '%s\n' "${host}" > "${root}/meta/host-families/${host}"
  done
  printf '%s\n' '- shell: []' > "${root}/meta/roles/core.yaml"
  printf '%s\n' "${root}"
}

extension_fixture_add() {
  local root="$1"
  local extension_id="$2"
  local host="$3"
  local family="$4"
  local detector_body="${5:-}"
  local extension_root="${root}/extensions/${extension_id}"

  mkdir -p \
    "${extension_root}/meta/hosts" \
    "${extension_root}/meta/host-families" \
    "${extension_root}/meta/roles"
  printf '%s\n' \
    "id=${extension_id}" \
    "hosts=${host}" \
    > "${extension_root}/extension.conf"
  printf '%s\n' "- ${extension_id}-addon: ~" > "${extension_root}/meta/hosts/${host}.yaml"
  printf '%s\n' "${family}" > "${extension_root}/meta/host-families/${host}"
  printf '%s\n' '- shell: []' > "${extension_root}/meta/roles/${extension_id}-addon.yaml"
  if [ -n "${detector_body}" ]; then
    printf '%s\n' '#!/usr/bin/env bash' "${detector_body}" > "${extension_root}/detect-host"
    chmod +x "${extension_root}/detect-host"
  fi
}

extension_fixture_commit() {
  local root="$1"

  git -C "${root}" init -q
  git -C "${root}" config user.email validation@example.invalid
  git -C "${root}" config user.name validation
  git -C "${root}" add .
  git -C "${root}" commit -qm baseline
}

extension_fixture_new() {
  local name="$1"
  local root

  root="$(validation_workspace "extension-${name}")" || return 1
  extension_fixture_init "${root}" || return 1
  printf '%s\n' "${root}"
}

extension_fixture_initialize() {
  local root="$1"
  local mode="${2:-normal}"

  (
    cd "${root}"
    BASE_DIR="${root}" \
    PATH="${root}/bin:${PATH}" \
    DOTFILES_EXTENSIONS_MODE="${mode}" \
    bash -c 'source "${BASE_DIR}/helpers/extensions.sh"; source "${BASE_DIR}/helpers/hosts.sh"; extensions_initialize'
  )
}

extension_fixture_detect() {
  local root="$1"
  local mode="${2:-normal}"
  local extensions_enabled="${3:-1}"

  (
    cd "${root}"
    BASE_DIR="${root}" \
    PATH="${root}/bin:${PATH}" \
    DOTFILES_EXTENSIONS_MODE="${mode}" \
    DOTFILES_EXTENSIONS="${extensions_enabled}" \
    bash -c '
      source "${BASE_DIR}/helpers/extensions.sh"
      source "${BASE_DIR}/helpers/hosts.sh"
      extensions_initialize || exit $?
      if extensions_detect_host; then
        printf "%s\n" "${EXTENSION_DETECTED_HOST}"
        exit 0
      else
        status=$?
        exit "${status}"
      fi
    '
  )
}

extension_fixture_run_validators() {
  local root="$1"
  local extensions_enabled="${2:-1}"

  (
    cd "${root}"
    BASE_DIR="${root}" \
    PATH="${root}/bin:${PATH}" \
    DOTFILES_EXTENSIONS="${extensions_enabled}" \
    bash -c '
      source "${BASE_DIR}/helpers/extensions.sh"
      source "${BASE_DIR}/helpers/hosts.sh"
      extensions_initialize || exit $?
      extensions_run_validators
    '
  )
}

check_extension_failure() {
  local root="$1"
  local expected="$2"
  local operation="${3:-initialize}"
  local mode="${4:-normal}"
  local output

  if [ "${operation}" = "detect" ]; then
    if output="$(extension_fixture_detect "${root}" "${mode}" 2>&1)"; then
      echo "Expected extension detector validation to fail." >&2
      rm -rf "${root}"
      return 1
    fi
  elif [ "${operation}" = "run-validators" ]; then
    if output="$(extension_fixture_run_validators "${root}" 2>&1)"; then
      echo "Expected extension validator validation to fail." >&2
      rm -rf "${root}"
      return 1
    fi
  elif output="$(extension_fixture_initialize "${root}" "${mode}" 2>&1)"; then
      echo "Expected extension fixture validation to fail." >&2
      rm -rf "${root}"
      return 1
  fi
  if [ -n "${expected}" ] && ! printf '%s\n' "${output}" | grep -Fq "${expected}"; then
    echo "Expected '${expected}' in extension failure, got: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  rm -rf "${root}"
}
