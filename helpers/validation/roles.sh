#!/usr/bin/env bash

# Sourced by helpers/validate.sh; definitions only.
# Depends on the production role-dependency and extension helpers.

add_unique() {
  local item="$1"
  shift
  local existing
  for existing in "$@"; do
    if [ "${existing}" = "${item}" ]; then
      return 1
    fi
  done
  return 0
}

add_python_candidate() {
  local candidate="$1"

  [ -n "${candidate}" ] || return 0
  [ -x "${candidate}" ] || return 0

  if printf '%s\n' "${PYTHON_CANDIDATES}" | grep -Fxq -- "${candidate}"; then
    return 0
  fi

  PYTHON_CANDIDATES="${PYTHON_CANDIDATES}${PYTHON_CANDIDATES:+
}${candidate}"
}

collect_python_candidates() {
  local command
  local candidate

  PYTHON_CANDIDATES=""

  for command in python3 python; do
    add_python_candidate "$(command -v "${command}" 2>/dev/null || true)"

    while IFS= read -r candidate; do
      add_python_candidate "${candidate}"
    done < <(type -a -P "${command}" 2>/dev/null || true)
  done

  for candidate in \
    /opt/homebrew/bin/python3 \
    /usr/local/bin/python3 \
    /opt/local/bin/python3 \
    /usr/bin/python3 \
    /opt/homebrew/bin/python \
    /usr/local/bin/python \
    /opt/local/bin/python \
    /usr/bin/python
  do
    add_python_candidate "${candidate}"
  done
}

python_has_yaml() {
  "$1" - <<'PY' >/dev/null 2>&1
import yaml
PY
}

python_has_vendored_yaml() {
  PYTHONPATH="${BASE_DIR}/dotbot/lib/pyyaml/lib${PYTHONPATH:+:${PYTHONPATH}}" "$1" - <<'PY' >/dev/null 2>&1
import yaml
PY
}

find_validate_python() {
  local candidate

  collect_python_candidates

  while IFS= read -r candidate; do
    [ -n "${candidate}" ] || continue
    if dotfiles_python_is_v3 "${candidate}" && python_has_yaml "${candidate}"; then
      printf '%s\n' "${candidate}"
      return 0
    fi
  done <<EOF
${PYTHON_CANDIDATES}
EOF

  while IFS= read -r candidate; do
    [ -n "${candidate}" ] || continue
    if dotfiles_python_is_v3 "${candidate}" && python_has_vendored_yaml "${candidate}"; then
      printf '%s\n' "${candidate}"
      return 0
    fi
  done <<EOF
${PYTHON_CANDIDATES}
EOF

  echo "Unable to find a Python 3 runtime that can import yaml." >&2
  echo "Checked PATH python3/python plus common Python 3 and Python locations." >&2
  return 1
}

find_validate_python_39_plus() {
  local candidate

  collect_python_candidates
  while IFS= read -r candidate; do
    [ -n "${candidate}" ] || continue
    if "${candidate}" -B -c 'import sys; raise SystemExit(0 if sys.version_info >= (3, 9) else 1)' \
      >/dev/null 2>&1; then
      printf '%s\n' "${candidate}"
      return 0
    fi
  done <<EOF
${PYTHON_CANDIDATES}
EOF

  echo "Missing Python 3.9+ interpreter for Copilot skill validation (SKILL_VALIDATE_PYTHON)." >&2
  return 1
}

collect_role_configs() {
  local configs=()
  local role
  local host
  local host_file
  local role_file
  local roles=()

  configs+=("meta/base.yaml")

  if [ "${ALL_ROLES}" -eq 1 ]; then
    for role_file in meta/roles/*.yaml; do
      configs+=("${role_file}")
    done
  else
    for host in unix wsl docker; do
      host_file="meta/hosts/${host}.yaml"
      if [ ! -f "${host_file}" ]; then
        echo "Missing host file: ${host_file}" >&2
        return 1
      fi

      while IFS= read -r role; do
        [ -n "${role}" ] && roles+=("${role}")
      done < <(sed -n 's/^[[:space:]]*-[[:space:]]*\([^:[:space:]]*\):.*/\1/p' "${host_file}")
    done

    role_deps_expand_roles "${roles[@]+"${roles[@]}"}"
    for role in "${EXPANDED_ROLES[@]+"${EXPANDED_ROLES[@]}"}"; do
      role_file="meta/roles/${role}.yaml"
      if add_unique "${role_file}" "${configs[@]+"${configs[@]}"}"; then
        configs+=("${role_file}")
      fi
    done
  fi

  printf '%s\n' "${configs[@]+"${configs[@]}"}"
}


check_role_dependencies() {
  status "Checking role dependencies"
  extensions_initialize || return 1
  extensions_configure_role_dependencies
  role_deps_validate_graph
}

check_role_dependency_failures() {
  status "Checking role dependency failure handling"
  local tmp_meta
  local output
  local expanded

  tmp_meta="$(validation_workspace role-deps)"
  mkdir -p "${tmp_meta}/roles"
  ROLE_DEPS_ROOTS=()
  printf -- '- depends:\n    - missing-role\n' > "${tmp_meta}/roles/parent.yaml"

  if output="$(
    ROLE_DEPS_META_DIR="${tmp_meta}" \
    role_deps_expand_roles parent 2>&1
  )"; then
    echo "Expected missing dependency to fail role expansion." >&2
    echo "${output}" >&2
    rm -rf "${tmp_meta}"
    return 1
  fi

  printf -- '- depends: [child, sibling] # inline dependencies with comment\n' > "${tmp_meta}/roles/parent.yaml"
  printf -- '- shell: []\n' > "${tmp_meta}/roles/child.yaml"
  printf -- '- shell: []\n' > "${tmp_meta}/roles/sibling.yaml"
  if ! output="$(
    ROLE_DEPS_META_DIR="${tmp_meta}"
    role_deps_expand_roles parent 2>&1
    printf '%s\n' "${EXPANDED_ROLES[*]}"
  )"; then
    echo "Expected inline dependencies to expand successfully." >&2
    echo "${output}" >&2
    rm -rf "${tmp_meta}"
    return 1
  fi
  expanded="$(printf '%s\n' "${output}" | tail -1)"
  if [ "${expanded}" != "child sibling parent" ]; then
    echo "Expected inline dependencies to expand before parent; got: ${expanded}" >&2
    rm -rf "${tmp_meta}"
    return 1
  fi

  for form in indented quoted; do
    case "${form}" in
      indented)
        printf '%s\n' '  - depends: [child, sibling]' > "${tmp_meta}/roles/parent.yaml"
        ;;
      quoted)
        printf '%s\n' '  - "depends": [child, sibling]' > "${tmp_meta}/roles/parent.yaml"
        ;;
    esac
    if ! output="$(
      ROLE_DEPS_META_DIR="${tmp_meta}"
      role_deps_expand_roles parent 2>&1
      printf '%s\n' "${EXPANDED_ROLES[*]}"
    )"; then
      echo "Expected ${form} dependencies to expand successfully." >&2
      echo "${output}" >&2
      rm -rf "${tmp_meta}"
      return 1
    fi
    expanded="$(printf '%s\n' "${output}" | tail -1)"
    if [ "${expanded}" != "child sibling parent" ]; then
      echo "Expected ${form} dependencies to expand before parent; got: ${expanded}" >&2
      rm -rf "${tmp_meta}"
      return 1
    fi
  done

  printf '%s\n' \
    '- shell: "echo depends: ordinary prose"' \
    '# depends: [missing-role]' \
    > "${tmp_meta}/roles/parent.yaml"
  if ! output="$(
    ROLE_DEPS_META_DIR="${tmp_meta}" \
    role_deps_expand_roles parent 2>&1
    printf '%s\n' "${EXPANDED_ROLES[*]}"
  )"; then
    echo "Expected comments and prose to remain outside dependency parsing." >&2
    echo "${output}" >&2
    rm -rf "${tmp_meta}"
    return 1
  fi
  expanded="$(printf '%s\n' "${output}" | tail -1)"
  if [ "${expanded}" != "parent" ]; then
    echo "Expected comments and prose not to create dependencies; got: ${expanded}" >&2
    rm -rf "${tmp_meta}"
    return 1
  fi

  printf '%s\n' '- depends: child' > "${tmp_meta}/roles/parent.yaml"
  if output="$(
    ROLE_DEPS_META_DIR="${tmp_meta}" \
    role_deps_expand_roles parent 2>&1
  )"; then
    echo "Expected scalar dependency shape to fail role expansion." >&2
    echo "${output}" >&2
    rm -rf "${tmp_meta}"
    return 1
  fi
  if ! printf '%s\n' "${output}" | grep -Fq "depends directive must be a list"; then
    echo "Expected malformed dependency shape error, got: ${output}" >&2
    rm -rf "${tmp_meta}"
    return 1
  fi

  printf -- '- depends: [bad.role]\n' > "${tmp_meta}/roles/parent.yaml"
  if output="$(
    ROLE_DEPS_META_DIR="${tmp_meta}" \
    role_deps_expand_roles parent 2>&1
  )"; then
    echo "Expected malformed dependency names to fail role expansion." >&2
    echo "${output}" >&2
    rm -rf "${tmp_meta}"
    return 1
  fi

  if output="$(
    ROLE_DEPS_META_DIR="${tmp_meta}" \
    role_deps_expand_roles ../parent 2>&1
  )"; then
    echo "Expected option-like/path-like role names to fail role expansion." >&2
    echo "${output}" >&2
    rm -rf "${tmp_meta}"
    return 1
  fi
  if output="$(
    ROLE_DEPS_META_DIR="${tmp_meta}" \
    role_deps_expand_roles --parent 2>&1
  )"; then
    echo "Expected option-like role names to fail role expansion." >&2
    echo "${output}" >&2
    rm -rf "${tmp_meta}"
    return 1
  fi

  rm -rf "${tmp_meta}"
}

check_submodule_bootstrap_precedes_yaml_parsing() {
  status "Checking submodule bootstrap precedes YAML parsing"
  local root
  local fake_bin
  local real_git
  local real_python
  local source_yaml
  local output
  local entrypoint
  local event_log

  real_git="$(command -v git)"
  real_python="$(command -v python3)"
  source_yaml="${BASE_DIR}/dotbot/lib/pyyaml/lib"

  for entrypoint in install install-role; do
    root="$(extension_fixture_new "submodule-bootstrap-${entrypoint}")"
    rm -rf "${root}/dotbot"
    printf '%s\n' \
      '[submodule "dotbot"]' \
      $'\tpath = dotbot' \
      $'\turl = https://example.invalid/dotbot' \
      > "${root}/.gitmodules"
    extension_fixture_commit "${root}"

    fake_bin="${root}/fake-bin"
    event_log="${root}/events.log"
    mkdir -p "${fake_bin}" "${root}/home"
    cat > "${fake_bin}/python3" <<PYTHON
#!/usr/bin/env bash
if [ "\${1:-}" = "-" ]; then
  printf '%s\n' yaml-parse >> "${event_log}"
fi
exec "${real_python}" -S "\$@"
PYTHON
    chmod +x "${fake_bin}/python3"
    cat > "${fake_bin}/git" <<GIT
#!/usr/bin/env bash
if [ "\${1:-}" = "submodule" ] && [ "\${2:-}" = "update" ]; then
  printf '%s\n' submodule-update >> "${event_log}"
  mkdir -p "${root}/dotbot/bin" "${root}/dotbot/lib/pyyaml"
  cp -R "${source_yaml}" "${root}/dotbot/lib/pyyaml/"
  cat > "${root}/dotbot/bin/dotbot" <<'DOTBOT'
#!/usr/bin/env bash
exit 0
DOTBOT
  chmod +x "${root}/dotbot/bin/dotbot"
  exit 0
fi
exec "${real_git}" "\$@"
GIT
    chmod +x "${fake_bin}/git"

    if [ "${entrypoint}" = "install" ]; then
      if ! output="$(
        cd "${root}"
        HOME="${root}/home" \
        PATH="${fake_bin}:${PATH}" \
        OSTYPE=linux-gnu \
          ./install unix --exit-on-failure 2>&1
      )"; then
        echo "${entrypoint} failed before submodule bootstrap: ${output}" >&2
        cat "${event_log}" >&2 2>/dev/null || true
        rm -rf "${root}"
        return 1
      fi
    else
      if ! output="$(
        cd "${root}"
        HOME="${root}/home" \
        PATH="${fake_bin}:${PATH}" \
        OSTYPE=linux-gnu \
          ./install-role core --exit-on-failure 2>&1
      )"; then
        echo "${entrypoint} failed before submodule bootstrap: ${output}" >&2
        cat "${event_log}" >&2 2>/dev/null || true
        rm -rf "${root}"
        return 1
      fi
    fi
    if [ ! -f "${event_log}" ] || [ "$(head -1 "${event_log}")" != "submodule-update" ]; then
      echo "Expected ${entrypoint} to bootstrap submodules before YAML parsing." >&2
      cat "${event_log}" >&2 2>/dev/null || true
      rm -rf "${root}"
      return 1
    fi
    if ! tail -n +2 "${event_log}" | grep -Fqx "yaml-parse"; then
      echo "Expected ${entrypoint} to parse YAML after the submodule update boundary." >&2
      cat "${event_log}" >&2
      rm -rf "${root}"
      return 1
    fi
    rm -rf "${root}"
  done

  for entrypoint in install install-role; do
    root="$(extension_fixture_new "dry-run-missing-${entrypoint}")"
    rm -rf "${root}/dotbot"
    extension_fixture_commit "${root}"
    fake_bin="${root}/fake-bin"
    event_log="${root}/events.log"
    mkdir -p "${fake_bin}" "${root}/home"
    cat > "${fake_bin}/git" <<GIT
#!/usr/bin/env bash
printf '%s\n' git-invoked >> "${event_log}"
exit 99
GIT
    chmod +x "${fake_bin}/git"

    if [ "${entrypoint}" = "install" ]; then
      if output="$(
        cd "${root}"
        HOME="${root}/home" \
        PATH="${fake_bin}:${PATH}" \
          ./install unix --dry-run --exit-on-failure 2>&1
      )"; then
        echo "Expected ${entrypoint} dry-run to reject missing submodules." >&2
        rm -rf "${root}"
        return 1
      fi
    else
      if output="$(
        cd "${root}"
        HOME="${root}/home" \
        PATH="${fake_bin}:${PATH}" \
          ./install-role core --dry-run --exit-on-failure 2>&1
      )"; then
        echo "Expected ${entrypoint} dry-run to reject missing submodules." >&2
        rm -rf "${root}"
        return 1
      fi
    fi
    if ! printf '%s\n' "${output}" | grep -Fq "dry-run requires initialized submodules"; then
      echo "Expected ${entrypoint} dry-run to fail clearly when submodules are absent; got: ${output}" >&2
      rm -rf "${root}"
      return 1
    fi
    if [ -e "${event_log}" ]; then
      echo "Expected ${entrypoint} dry-run not to invoke git." >&2
      cat "${event_log}" >&2
      rm -rf "${root}"
      return 1
    fi
    rm -rf "${root}"
  done
}
