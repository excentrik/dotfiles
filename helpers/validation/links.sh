#!/usr/bin/env bash

# Sourced by helpers/validate.sh; definitions only.
# Depends on lifecycle.sh, roles.sh, and the production role helpers.

check_dotbot_dry_runs() {
  status "Running Dotbot dry-runs"
  local configs=("$@")
  local tmp_home
  local cfg
  local output

  if [ ! -x "./dotbot/bin/dotbot" ]; then
    echo "Dotbot is missing. Run: git submodule update --init --recursive" >&2
    return 1
  fi

  tmp_home="$(validation_workspace dotbot-home)"

  for cfg in "${configs[@]+"${configs[@]}"}"; do
    printf 'Dry-run %s\n' "${cfg}"
    if ! output="$(HOME="${tmp_home}" ./dotbot/bin/dotbot -d "${BASE_DIR}" --plugin dotbot-brew --plugin dotbot-apt --plugin dotbot-role-deps -c "${cfg}" --dry-run --exit-on-failure 2>&1)"; then
      echo "${output}" >&2
      rm -rf "${tmp_home}"
      return 1
    fi
  done

  rm -rf "${tmp_home}"
}

check_direct_dotbot_link_dependencies() {
  local dotbot="${BASE_DIR}/dotbot/bin/dotbot"
  local yaml_init="${BASE_DIR}/dotbot/lib/pyyaml/lib/yaml/__init__.py"
  local plugin

  if [ "${VALIDATE_LINK_RUNTIME_GUARD_PROBE:-0}" -eq 1 ]; then
    git --version || return 1
  fi
  if [ ! -x "${dotbot}" ]; then
    echo "Core empty-home link validation requires initialized repository-local Dotbot at ${dotbot}; refusing to invoke an installer or initialize submodules." >&2
    return 1
  fi
  if [ ! -f "${yaml_init}" ]; then
    echo "Core empty-home link validation requires repository-local vendored PyYAML at ${yaml_init}; refusing to invoke an installer or initialize submodules." >&2
    return 1
  fi
  for plugin in \
    "${BASE_DIR}/dotbot-apt/apt.py" \
    "${BASE_DIR}/dotbot-role-deps/role_deps.py"; do
    if [ ! -f "${plugin}" ]; then
      echo "Core empty-home link validation requires repository-local Dotbot plugin ${plugin}; refusing to invoke an installer or initialize submodules." >&2
      return 1
    fi
  done
  if [ ! -d "${BASE_DIR}/dotbot-brew" ] ||
    [ -z "$(find -P "${BASE_DIR}/dotbot-brew" -type f -print -quit 2>/dev/null)" ]; then
    echo "Core empty-home link validation requires the repository-local dotbot-brew plugin; refusing to invoke an installer or initialize submodules." >&2
    return 1
  fi
  if ! PYTHONPATH="${BASE_DIR}/dotbot/lib/pyyaml/lib${PYTHONPATH:+:${PYTHONPATH}}" \
    "${dotbot}" --version >/dev/null 2>&1; then
    echo "Core empty-home link validation could not execute the initialized repository-local Dotbot dependency." >&2
    return 1
  fi
}

direct_dotbot_link_config() {
  local config="$1"
  local tmp_home="$2"

  HOME="${tmp_home}" \
  DOTFILES_BOOTSTRAP=0 \
  DOTFILES_NO_INTERACTIVE=1 \
  PYTHONPATH="${BASE_DIR}/dotbot/lib/pyyaml/lib${PYTHONPATH:+:${PYTHONPATH}}" \
    "${BASE_DIR}/dotbot/bin/dotbot" \
    -d "${BASE_DIR}" \
    --plugin "${BASE_DIR}/dotbot-brew" \
    --plugin "${BASE_DIR}/dotbot-apt" \
    --plugin "${BASE_DIR}/dotbot-role-deps" \
    -c "${config}" \
    --only link \
    --exit-on-failure
}

core_link_configs_for_host() {
  local host="$1"
  local host_file="meta/hosts/${host}.yaml"
  local role
  local roles=()

  [ -f "${host_file}" ] || {
    echo "Missing host file: ${host_file}" >&2
    return 1
  }
  while IFS= read -r role; do
    [ -n "${role}" ] && roles+=("${role}")
  done < <(sed -n 's/^[[:space:]]*-[[:space:]]*\([^:[:space:]]*\):.*/\1/p' "${host_file}")

  ROLE_DEPS_ROOTS=()
  role_deps_expand_roles "${roles[@]+"${roles[@]}"}" || return 1
  printf '%s\n' meta/base.yaml
  for role in "${EXPANDED_ROLES[@]+"${EXPANDED_ROLES[@]}"}"; do
    printf 'meta/roles/%s.yaml\n' "${role}"
  done
}

check_core_empty_home_runtime_guard_setup() {
  local guard_root="$1"
  local guard_bin="$2"
  local guard_log="$3"
  local command

  [ -n "${guard_root}" ] || return 1
  [ -n "${guard_bin}" ] || return 1
  [ -n "${guard_log}" ] || return 1
  mkdir -p "${guard_bin}"
  : > "${guard_log}"
  for command in git install install-role curl wget fetch ssh scp rsync; do
    cat > "${guard_bin}/${command}" <<'SH'
#!/usr/bin/env bash
: "${VALIDATE_LINK_INVOCATION_LOG:?}"
printf '%s:%s\n' "${0##*/}" "$*" >> "${VALIDATE_LINK_INVOCATION_LOG}"
exit 97
SH
    chmod +x "${guard_bin}/${command}"
  done
}

core_link_configs_for_role() {
  local role="$1"
  local expanded_role

  ROLE_DEPS_ROOTS=()
  role_deps_expand_roles "${role}" || return 1
  for expanded_role in "${EXPANDED_ROLES[@]+"${EXPANDED_ROLES[@]}"}"; do
    printf 'meta/roles/%s.yaml\n' "${expanded_role}"
  done
}

check_no_dangling_symlinks() {
  local root="$1"
  local link

  while IFS= read -r link; do
    if [ ! -e "${link}" ]; then
      echo "Expected no dangling symlinks under ${root}; found ${link}." >&2
      return 1
    fi
  done < <(find -P "${root}" -type l -print)
}

check_core_empty_home_link_guard_mutations() {
  status "Checking empty-home link guard call-chain mutations"
  local fixture_root
  local fixture
  local output
  local mutation

  fixture_root="$(validation_workspace direct-link-guard-mutations)"
  for mutation in dependency config helper; do
    fixture="${fixture_root}/${mutation}.sh"
    {
      printf '%s\n' '#!/usr/bin/env bash' 'set -euo pipefail'
      declare -f check_core_empty_home_link_invocation_guard
      case "${mutation}" in
        dependency)
          cat <<'SH'
check_empty_home_link_installs() {
  check_direct_dotbot_link_dependencies
  direct_dotbot_link_config config home
}
check_direct_dotbot_link_dependencies() {
  git submodule update --init
}
direct_dotbot_link_config() {
  :
}
SH
          ;;
        config)
          cat <<'SH'
check_empty_home_link_installs() {
  check_direct_dotbot_link_dependencies
  direct_dotbot_link_config config home
}
check_direct_dotbot_link_dependencies() {
  :
}
direct_dotbot_link_config() {
  /usr/bin/git submodule update --init
}
SH
          ;;
        helper)
          cat <<'SH'
check_empty_home_link_installs() {
  check_direct_dotbot_link_dependencies
  direct_dotbot_link_config config home
}
check_direct_dotbot_link_dependencies() {
  check_direct_link_network_helper
}
direct_dotbot_link_config() {
  :
}
check_direct_link_network_helper() {
  curl https://example.invalid/
}
SH
          ;;
      esac
      printf '%s\n' 'check_core_empty_home_link_invocation_guard'
    } > "${fixture}"
    chmod +x "${fixture}"
    if output="$("${fixture}" 2>&1)"; then
      echo "Static empty-home link guard accepted the ${mutation} mutation." >&2
      return 1
    fi
    printf '%s\n' "${output}" | grep -Fq "forbidden" || {
      echo "Static empty-home link guard rejected the ${mutation} mutation unclearly." >&2
      return 1
    }
  done
}

check_core_empty_home_link_runtime_preflight() {
  status "Checking empty-home link runtime preflight guard"
  local probe_root
  local probe_bin
  local outside_marker
  local output

  probe_root="$(validation_workspace direct-link-runtime-preflight)"
  probe_bin="${probe_root}/bin"
  outside_marker="${probe_root}/outside-marker"
  mkdir -p "${probe_bin}"
  cat > "${probe_bin}/git" <<'SH'
#!/usr/bin/env bash
: "${VALIDATE_RUNTIME_GUARD_OUTSIDE:?}"
touch -- "${VALIDATE_RUNTIME_GUARD_OUTSIDE}"
exit 98
SH
  chmod +x "${probe_bin}/git"
  if output="$(
    PATH="${probe_bin}:${PATH}" \
    VALIDATE_LINK_RUNTIME_GUARD_PROBE=1 \
    VALIDATE_RUNTIME_GUARD_OUTSIDE="${outside_marker}" \
      check_empty_home_link_installs 2>&1
  )"; then
    echo "Runtime empty-home link guard probe unexpectedly passed." >&2
    return 1
  fi
  [ ! -e "${outside_marker}" ] || {
    echo "Runtime empty-home link guard allowed a forbidden command to execute." >&2
    return 1
  }
  printf '%s\n' "${output}" | grep -Fq "forbidden command" || {
    echo "Runtime empty-home link guard did not report the blocked command." >&2
    return 1
  }
}

check_core_empty_home_link_invocation_guard() {
  local current
  local candidate
  local definition
  local current_definition
  local seen_function
  local already_visited
  local -a pending=(check_empty_home_link_installs)
  local -a visited=()
  local -a candidates=()
  local -a forbidden_patterns=(
    '(^|[[:space:];|&(])((command|env)[[:space:]]+)?(git|install|install-role|curl|wget|fetch|ssh|scp|rsync)([[:space:]]|$)'
    '\./install(-role)?'
    '\$\{BASE_DIR\}/install(-role)?'
    '/(git|install|install-role)([[:space:]]|$)'
    'git[[:space:]]+submodule'
    'submodule[[:space:]]+update'
    'DOTFILES_UPDATE_SUBMODULES'
  )

  while [ "${#pending[@]}" -gt 0 ]; do
    current="${pending[0]}"
    pending=("${pending[@]:1}")
    already_visited=0
    for candidate in "${visited[@]+"${visited[@]}"}"; do
      if [ "${candidate}" = "${current}" ]; then
        already_visited=1
        break
      fi
    done
    [ "${already_visited}" -eq 0 ] || continue
    if ! declare -F "${current}" >/dev/null 2>&1; then
      echo "Static empty-home link guard could not resolve helper '${current}'." >&2
      return 1
    fi
    visited+=("${current}")
    current_definition=""
    if [ "${current}" != check_core_empty_home_link_invocation_guard ]; then
      current_definition="$(declare -f "${current}")"
      current_definition="$(
        printf '%s\n' "${current_definition}" |
          awk '
            skip {
              if ($0 ~ /^[[:space:]]*do[[:space:]]*$/) skip = 0
              next
            }
            $0 ~ /^[[:space:]]*for command in git install install-role curl wget fetch ssh scp rsync;$/ {
              skip = 1
              next
            }
            $0 ~ /^[[:space:]]*git --version \|\| return 1;$/ { next }
            { print }
          '
      )"
      for candidate in "${forbidden_patterns[@]+"${forbidden_patterns[@]}"}"; do
        if printf '%s\n' "${current_definition}" | grep -Eq "${candidate}"; then
          echo "Static empty-home link guard found forbidden operation in '${current}'." >&2
          return 1
        fi
      done
    fi
    candidates=()
    while IFS= read -r candidate; do
      [ -n "${candidate}" ] && candidates+=("${candidate}")
    done < <(declare -F | awk '{print $3}')
    for candidate in "${candidates[@]+"${candidates[@]}"}"; do
      [ "${candidate}" = "${current}" ] && continue
      already_visited=0
      for seen_function in "${visited[@]+"${visited[@]}"}"; do
        if [ "${seen_function}" = "${candidate}" ]; then
          already_visited=1
          break
        fi
      done
      [ "${already_visited}" -eq 0 ] || continue
      if printf '%s\n' "${current_definition}" |
        grep -Eq "(^|[^[:alnum:]_])${candidate}([[:space:];]|\\(|$)"; then
        pending+=("${candidate}")
      fi
    done
  done

  for candidate in check_empty_home_link_installs check_direct_dotbot_link_dependencies direct_dotbot_link_config; do
    already_visited=0
    for seen_function in "${visited[@]+"${visited[@]}"}"; do
      if [ "${seen_function}" = "${candidate}" ]; then
        already_visited=1
        break
      fi
    done
    [ "${already_visited}" -eq 1 ] || {
      echo "Static empty-home link guard did not inspect '${candidate}'." >&2
      return 1
    }
  done
}

check_empty_home_link_installs() {
  status "Checking link-only installs into empty homes"
  local host
  local role
  local role_file
  local config
  local tmp_home
  local output
  local host_configs
  local role_configs
  local guard_root
  local guard_bin
  local guard_log

  check_core_empty_home_link_invocation_guard
  guard_root="$(validation_workspace direct-link-guard)"
  guard_bin="${guard_root}/bin"
  guard_log="${guard_root}/invocations"
  check_core_empty_home_runtime_guard_setup \
    "${guard_root}" "${guard_bin}" "${guard_log}" || return 1
  local PATH="${guard_bin}:${PATH}"
  local VALIDATE_LINK_INVOCATION_LOG="${guard_log}"
  export PATH VALIDATE_LINK_INVOCATION_LOG
  if ! check_direct_dotbot_link_dependencies; then
    if [ -s "${guard_log}" ]; then
      echo "Core empty-home link validation invoked a forbidden command:" >&2
      cat "${guard_log}" >&2
    fi
    return 1
  fi
  check_core_empty_home_inventory_scope

  for host in unix wsl docker osx; do
    tmp_home="$(validation_workspace "empty-home-${host}")"
    host_configs="$(core_link_configs_for_host "${host}")" || return 1
    while IFS= read -r config; do
      [ -n "${config}" ] || continue
      if ! output="$(
        direct_dotbot_link_config "${config}" "${tmp_home}" 2>&1
      )"; then
        echo "Expected ${host} direct link validation for ${config} to pass:" >&2
        echo "${output}" >&2
        return 1
      fi
    done <<EOF
${host_configs}
EOF
    [ -L "${tmp_home}/.bashrc" ] ||
      {
        echo "Expected ${host} direct link validation to create ~/.bashrc." >&2
        return 1
      }
    check_no_dangling_symlinks "${tmp_home}" || return 1
  done

  for role_file in meta/roles/*.yaml; do
    [ -f "${role_file}" ] || continue
    role="${role_file##*/}"
    role="${role%.yaml}"
    tmp_home="$(validation_workspace "empty-home-role-${role}")"
    role_configs="$(core_link_configs_for_role "${role}")" || return 1
    while IFS= read -r config; do
      [ -n "${config}" ] || continue
      if ! output="$(
        direct_dotbot_link_config "${config}" "${tmp_home}" 2>&1
      )"; then
        echo "Expected ${role} direct link validation for ${config} to pass:" >&2
        echo "${output}" >&2
        return 1
      fi
    done <<EOF
${role_configs}
EOF
    if grep -Eq '^[[:space:]]*-[[:space:]]+link:' "${role_file}" &&
      ! find -P "${tmp_home}" -type l -print -quit | grep -q .; then
      echo "Expected ${role} direct link validation to create at least one link." >&2
      return 1
    fi
    check_no_dangling_symlinks "${tmp_home}" || return 1
  done

  if [ -s "${guard_log}" ]; then
    echo "Core empty-home link validation invoked a forbidden command:" >&2
    cat "${guard_log}" >&2
    return 1
  fi
}

check_core_empty_home_inventory_scope() {
  status "Checking empty-home link validation uses only core inventory"
  local definition
  local host_loop_count

  definition="$(declare -f check_empty_home_link_installs)"
  printf '%s\n' "${definition}" |
    grep -Fq 'for host in unix wsl docker osx;' || {
      echo "Empty-home link validation host inventory drifted from core hosts." >&2
      return 1
    }
  printf '%s\n' "${definition}" |
    grep -Fq 'for role_file in meta/roles/*.yaml;' || {
      echo "Empty-home link validation role inventory drifted from core roles." >&2
      return 1
    }
  if printf '%s\n' "${definition}" | grep -Eq 'extensions/'; then
    echo "Empty-home link validation references private or extension inventory." >&2
    return 1
  fi
  host_loop_count="$(
    printf '%s\n' "${definition}" | grep -Fc 'for host in' || true
  )"
  if [ "${host_loop_count}" -ne 1 ]; then
    echo "Empty-home link validation must contain exactly one host loop." >&2
    return 1
  fi
}
