#!/usr/bin/env bash

# Sourced by helpers/validate.sh; definitions only.
# Depends on lifecycle.sh, fixtures.sh, and the production role helpers.

check_extension_copilot_prerequisite_hooks() {
  status "Checking Copilot prerequisite hook policy"
  local root
  local output
  local expected
  local outside

  root="$(extension_fixture_new copilot-hooks-order)"
  extension_fixture_add "${root}" zeta "zeta-host" unix
  extension_fixture_add "${root}" alpha "alpha-host" unix
  printf '%s\n' '- copilot: ~' > "${root}/meta/hosts/unix.yaml"
  printf '%s\n' '- shell: []' > "${root}/meta/roles/copilot.yaml"
  extension_fixture_add_copilot_hook "${root}" zeta \
    'printf "%s\n" zeta >> "${DOTFILES_HOOK_LOG}"'
  extension_fixture_add_copilot_hook "${root}" alpha \
    'printf "%s\n" alpha >> "${DOTFILES_HOOK_LOG}"'
  extension_fixture_commit "${root}"
  mkdir -p "${root}/home"

  output="$(
    cd "${root}"
    HOME="${root}/home" \
    OSTYPE=linux-gnu \
    DOTFILES_EXTENSIONS_MODE=development \
    DOTFILES_HOOK_LOG="${root}/hook.log" \
    ./install unix --dry-run --exit-on-failure 2>&1 |
      grep '^dotbot-base='
  )"
  expected="$(printf '%s\n' \
    "dotbot-base=${root} config=meta/base.yaml" \
    "dotbot-base=${root} config=${root}/meta/roles/copilot.yaml")"
  if [ "${output}" != "${expected}" ] ||
    [ "$(cat "${root}/hook.log")" != $'alpha\nzeta' ]; then
    echo "Expected host-driven Copilot hooks in extension-ID order before execution." >&2
    rm -rf "${root}"
    return 1
  fi

  : > "${root}/hook.log"
  output="$(extension_fixture_run_copilot_role "${root}" | grep '^dotbot-base=')" || {
    echo "Expected explicit Copilot role installation to run hooks successfully." >&2
    rm -rf "${root}"
    return 1
  }
  expected="dotbot-base=${root} config=${root}/meta/roles/copilot.yaml"
  if [ "${output}" != "${expected}" ] ||
    [ "$(cat "${root}/hook.log")" != $'alpha\nzeta' ]; then
    echo "Expected explicit Copilot hooks in extension-ID order before execution." >&2
    rm -rf "${root}"
    return 1
  fi
  rm -rf "${root}"

  root="$(extension_fixture_new copilot-hooks-permit)"
  extension_fixture_add "${root}" extension "extension-host" unix
  printf '%s\n' '- shell: []' > "${root}/meta/roles/copilot.yaml"
  extension_fixture_add_copilot_hook "${root}" extension 'printf "%s\n" permit'
  extension_fixture_commit "${root}"
  output="$(extension_fixture_run_copilot_role "${root}" | grep '^dotbot-base=')" || {
    echo "Expected an explicit permit decision to allow Copilot execution." >&2
    rm -rf "${root}"
    return 1
  }
  if [ "${output}" != "dotbot-base=${root} config=${root}/meta/roles/copilot.yaml" ]; then
    echo "Expected permit decision to execute the Copilot role." >&2
    rm -rf "${root}"
    return 1
  fi
  rm -rf "${root}"

  root="$(extension_fixture_new copilot-hooks-skip)"
  extension_fixture_add "${root}" extension "extension-host" unix
  printf '%s\n' '- shell: []' > "${root}/meta/roles/copilot.yaml"
  extension_fixture_add_copilot_hook "${root}" extension 'printf "%s\n" skip'
  extension_fixture_commit "${root}"
  if output="$(extension_fixture_run_copilot_role "${root}")"; then
    if printf '%s\n' "${output}" | grep -q '^dotbot-base='; then
      echo "Expected skip decision to prevent Copilot execution." >&2
      rm -rf "${root}"
      return 1
    fi
  else
    echo "Expected intentional skip decision to succeed." >&2
    rm -rf "${root}"
    return 1
  fi
  rm -rf "${root}"

  for scenario in nonzero stderr malformed; do
    root="$(extension_fixture_new "copilot-hooks-${scenario}")"
    extension_fixture_add "${root}" extension "extension-host" unix
    printf '%s\n' '- shell: []' > "${root}/meta/roles/copilot.yaml"
    case "${scenario}" in
      nonzero)
        extension_fixture_add_copilot_hook "${root}" extension 'exit 7'
        expected="failed"
        ;;
      stderr)
        extension_fixture_add_copilot_hook "${root}" extension 'printf "%s\n" noise >&2'
        expected="stderr"
        ;;
      malformed)
        extension_fixture_add_copilot_hook "${root}" extension 'printf "%s\n" unknown'
        expected="malformed"
        ;;
    esac
    extension_fixture_commit "${root}"
    if output="$(extension_fixture_run_copilot_role "${root}")"; then
      echo "Expected ${scenario} Copilot hook output to fail closed." >&2
      rm -rf "${root}"
      return 1
    fi
    if ! printf '%s\n' "${output}" | grep -Fqi "${expected}" ||
      printf '%s\n' "${output}" | grep -q '^dotbot-base='; then
      echo "Expected ${scenario} hook failure before Dotbot execution; got: ${output}" >&2
      rm -rf "${root}"
      return 1
    fi
    rm -rf "${root}"
  done

  root="$(extension_fixture_new copilot-hooks-fail-decision)"
  extension_fixture_add "${root}" extension "extension-host" unix
  printf '%s\n' '- shell: []' > "${root}/meta/roles/copilot.yaml"
  extension_fixture_add_copilot_hook "${root}" extension 'printf "%s\n" fail'
  extension_fixture_commit "${root}"
  if output="$(extension_fixture_run_copilot_role "${root}")"; then
    echo "Expected fail decision to fail closed." >&2
    rm -rf "${root}"
    return 1
  fi
  if ! printf '%s\n' "${output}" | grep -Fq "fail decision" ||
    printf '%s\n' "${output}" | grep -q '^dotbot-base='; then
    echo "Expected fail decision before Dotbot execution; got: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  rm -rf "${root}"

  root="$(extension_fixture_new copilot-hooks-nonexec)"
  extension_fixture_add "${root}" extension "extension-host" unix
  printf '%s\n' '- shell: []' > "${root}/meta/roles/copilot.yaml"
  extension_fixture_add_copilot_hook "${root}" extension 'exit 0' 0
  extension_fixture_commit "${root}"
  if output="$(extension_fixture_run_copilot_role "${root}")"; then
    echo "Expected non-executable Copilot hook to fail closed." >&2
    rm -rf "${root}"
    return 1
  fi
  if ! printf '%s\n' "${output}" | grep -Fq "must be executable"; then
    echo "Expected non-executable hook error; got: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  rm -rf "${root}"

  root="$(extension_fixture_new copilot-hooks-symlink)"
  extension_fixture_add "${root}" extension "extension-host" unix
  printf '%s\n' '- shell: []' > "${root}/meta/roles/copilot.yaml"
  outside="${root}/outside-hook"
  printf '%s\n' '#!/usr/bin/env bash' 'exit 0' > "${outside}"
  chmod +x "${outside}"
  mkdir -p "${root}/extensions/extension/helpers"
  ln -s "${outside}" "${root}/extensions/extension/helpers/copilot-prerequisite"
  extension_fixture_commit "${root}"
  if output="$(extension_fixture_run_copilot_role "${root}")"; then
    echo "Expected symlinked Copilot hook to fail closed." >&2
    rm -rf "${root}"
    return 1
  fi
  if ! printf '%s\n' "${output}" | grep -Fq "must not be a symlink"; then
    echo "Expected symlink hook error; got: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  rm -rf "${root}"

  root="$(extension_fixture_new copilot-hooks-untracked)"
  extension_fixture_add "${root}" extension "extension-host" unix
  printf '%s\n' '- shell: []' > "${root}/meta/roles/copilot.yaml"
  extension_fixture_commit "${root}"
  extension_fixture_add_copilot_hook "${root}" extension 'exit 0'
  if output="$(extension_fixture_run_copilot_role "${root}")"; then
    echo "Expected untracked Copilot hook to fail closed." >&2
    rm -rf "${root}"
    return 1
  fi
  if ! printf '%s\n' "${output}" | grep -Fq "not clean in the index"; then
    echo "Expected untracked hook integrity error; got: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  rm -rf "${root}"

  root="$(extension_fixture_new copilot-hooks-mismatch)"
  extension_fixture_add "${root}" extension "extension-host" unix
  printf '%s\n' '- shell: []' > "${root}/meta/roles/copilot.yaml"
  extension_fixture_add_copilot_hook "${root}" extension 'exit 0'
  extension_fixture_commit "${root}"
  printf '%s\n' '# changed after staging' >> \
    "${root}/extensions/extension/helpers/copilot-prerequisite"
  if output="$(extension_fixture_run_copilot_role "${root}")"; then
    echo "Expected integrity-mismatched Copilot hook to fail closed." >&2
    rm -rf "${root}"
    return 1
  fi
  if ! printf '%s\n' "${output}" | grep -Fq "not clean in the index"; then
    echo "Expected mismatched hook integrity error; got: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  rm -rf "${root}"
}

check_claude_bun_dependency_and_addons() {
  status "Checking Claude resolves Bun before its role addons"
  local root
  local output
  local expected

  root="$(extension_fixture_new claude-bun-dependency)"
  extension_fixture_add "${root}" extension "extension-host" unix
  cp "${BASE_DIR}/meta/roles/bun.yaml" "${root}/meta/roles/bun.yaml"
  cp "${BASE_DIR}/meta/roles/claude.yaml" "${root}/meta/roles/claude.yaml"
  mkdir -p \
    "${root}/extensions/extension/meta/role-addons"
  printf '%s\n' '- shell: []' \
    > "${root}/extensions/extension/meta/role-addons/bun.yaml"
  printf '%s\n' '- shell: []' \
    > "${root}/extensions/extension/meta/role-addons/claude.yaml"
  extension_fixture_commit "${root}"

  output="$(
    cd "${root}"
    OSTYPE=linux-gnu \
    DOTFILES_EXTENSIONS_MODE=development \
    ./install-role claude --dry-run --exit-on-failure 2>&1 |
      grep '^dotbot-base='
  )"
  expected="$(printf '%s\n' \
    "dotbot-base=${root} config=${root}/meta/roles/bun.yaml" \
    "dotbot-base=${root}/extensions/extension config=${root}/extensions/extension/meta/role-addons/bun.yaml" \
    "dotbot-base=${root} config=${root}/meta/roles/claude.yaml" \
    "dotbot-base=${root}/extensions/extension config=${root}/extensions/extension/meta/role-addons/claude.yaml")"
  if [ "${output}" != "${expected}" ]; then
    echo "Expected Bun before Claude and addons immediately after each base role; got: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  rm -rf "${root}"
}

check_claude_bun_direct_dry_run() {
  status "Checking direct Claude dry-run resolves Bun first"
  local tmp_home
  local tmp_bin
  local operation_log
  local output
  local bun_line
  local claude_line
  local command

  tmp_home="$(validation_workspace claude-bun-direct-home)"
  tmp_bin="$(validation_workspace claude-bun-direct-bin)"
  operation_log="${tmp_bin}/operations.log"
  mkdir -p "${tmp_home}" "${tmp_bin}"

  for command in apt-get brew npm curl; do
    cat > "${tmp_bin}/${command}" <<SH
#!/usr/bin/env bash
case "\${1:-}" in
  install|update)
    printf '%s\n' "${command} \$*" >> "${operation_log}"
    exit 99
    ;;
esac
exit 0
SH
    chmod +x "${tmp_bin}/${command}"
  done
  cat > "${tmp_bin}/dpkg-query" <<'SH'
#!/usr/bin/env bash
exit 1
SH
  chmod +x "${tmp_bin}/dpkg-query"

  if ! output="$(
    HOME="${tmp_home}" \
    PATH="${tmp_bin}:/usr/bin:/bin" \
    OSTYPE=linux-gnu \
    DOTFILES_EXTENSIONS_MODE="${DOTFILES_EXTENSIONS_MODE:-normal}" \
    ./install-role claude --dry-run --exit-on-failure 2>&1
  )"; then
    echo "Expected direct Claude dry-run to pass: ${output}" >&2
    return 1
  fi
  bun_line="$(printf '%s\n' "${output}" | grep -n 'Would run command helpers/bun_setup.sh' | head -1 | cut -d: -f1)"
  claude_line="$(printf '%s\n' "${output}" | grep -n 'Would run command helpers/claude_setup.sh' | head -1 | cut -d: -f1)"
  if [ -z "${bun_line}" ] || [ -z "${claude_line}" ] ||
    [ "${bun_line}" -ge "${claude_line}" ]; then
    echo "Expected Bun to precede Claude in direct dry-run output: ${output}" >&2
    return 1
  fi
  if [ -s "${operation_log}" ]; then
    echo "Expected direct dry-run not to execute package or network operations: $(cat "${operation_log}")" >&2
    return 1
  fi
}

check_all_roles_include_optional_configs() {
  [ "${ALL_ROLES}" -eq 1 ] || return 0
  status "Checking all-role validation includes optional Bun and Claude configs"
  local configs=("$@")
  local role

  for role in bun claude; do
    if ! printf '%s\n' "${configs[@]+"${configs[@]}"}" |
      grep -Fxq "meta/roles/${role}.yaml"; then
      echo "Expected --all-roles validation to include meta/roles/${role}.yaml." >&2
      return 1
    fi
  done
}

check_role_dependency_dry_run() {
  status "Checking role dependency dry-run safety"
  local tmp_home
  local output
  local bun_line
  local claude_line

  tmp_home="$(validation_workspace role-dependency-dry-run)" || return 1
  if ! output="$(HOME="${tmp_home}" DOTFILES_BOOTSTRAP=1 ./install-role claude --dry-run --exit-on-failure 2>&1)"; then
    echo "${output}" >&2
    rm -rf "${tmp_home}"
    return 1
  fi

  bun_line="$(printf '%s\n' "${output}" | grep -n 'Would run command helpers/bun_setup.sh' | head -1 | cut -d: -f1 || true)"
  claude_line="$(printf '%s\n' "${output}" | grep -n 'Would run command helpers/claude_setup.sh' | head -1 | cut -d: -f1 || true)"
  if [ -z "${bun_line}" ] || [ -z "${claude_line}" ] || [ "${bun_line}" -ge "${claude_line}" ]; then
    echo "Expected dry-run to schedule bun before claude without executing either helper." >&2
    echo "${output}" >&2
    rm -rf "${tmp_home}"
    return 1
  fi

  if [ -e "${tmp_home}/.bun" ] || [ -e "${tmp_home}/.claude" ] || [ -e "${tmp_home}/.aliases" ]; then
    echo "Role dependency dry-run created files under temporary HOME." >&2
    find "${tmp_home}" -mindepth 1 -maxdepth 3 -print >&2
    rm -rf "${tmp_home}"
    return 1
  fi

  rm -rf "${tmp_home}"
}
check_copilot_setup_volta_bootstraps_node() {
  status "Checking Copilot setup uses a supported Volta Node.js"
  local tmp_home
  local tmp_bin
  local output
  local operation_log
  local npm_log
  local volta_npm_log
  local curl_log
  local expected_operations

  tmp_home="$(validation_workspace copilot-volta-home)"
  tmp_bin="$(validation_workspace copilot-volta-bin)"
  operation_log="${tmp_home}/volta-operations.log"
  npm_log="${tmp_home}/npm-operations.log"
  volta_npm_log="${tmp_home}/volta-npm-operations.log"
  curl_log="${tmp_home}/curl-operations.log"
  mkdir -p "${tmp_home}/.local/bin" "${tmp_home}/.volta/bin"

  cat > "${tmp_bin}/volta" <<'SH'
#!/usr/bin/env bash
set -euo pipefail

volta_bin="${VOLTA_HOME:-${HOME}/.volta}/bin"
operation_log="${HOME}/volta-operations.log"

case "${1:-}" in
  install)
    printf '%s\n' "${2:-}" >> "${operation_log}"
    case "${2:-}" in
      node@24)
        if [ "${FAKE_VOLTA_NODE_INSTALL_FAIL:-0}" = "1" ]; then
          exit 1
        fi
        mkdir -p "${volta_bin}"
        cat > "${volta_bin}/node" <<'NODE'
#!/usr/bin/env bash
if [ "${1:-}" = "-p" ]; then
  printf '24\n'
else
  printf 'v24.0.0\n'
fi
NODE
        chmod +x "${volta_bin}/node"
        ;;
      @github/copilot)
        volta_major="$("${volta_bin}/node" -p 'process.versions.node.split(".")[0]')"
        if [ "${volta_major}" -lt 24 ]; then
          echo "error: Volta's Node.js is not supported." >&2
          exit 1
        fi
        if [ "${FAKE_VOLTA_COPILOT_INSTALL_FAIL:-0}" = "1" ]; then
          echo "error: simulated Volta Copilot install failure." >&2
          exit 1
        fi
        cat > "${volta_bin}/copilot" <<'COPILOT'
#!/usr/bin/env bash
if [ "${1:-}" = "--version" ]; then
  printf 'GitHub Copilot CLI 1.0.80\n'
fi
COPILOT
        chmod +x "${volta_bin}/copilot"
        ;;
    esac
    ;;
esac
SH
  chmod +x "${tmp_bin}/volta"
  cat > "${tmp_home}/.volta/bin/node" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = "-p" ]; then
  printf '20\n'
else
  printf 'v20.0.0\n'
fi
SH
  chmod +x "${tmp_home}/.volta/bin/node"
  cat > "${tmp_home}/.volta/bin/npm" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${HOME}/volta-npm-operations.log"
exit 1
SH
  chmod +x "${tmp_home}/.volta/bin/npm"
  cat > "${tmp_home}/.local/bin/node" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = "-p" ]; then
  printf '24\n'
else
  printf 'v24.0.0\n'
fi
SH
  chmod +x "${tmp_home}/.local/bin/node"
  cat > "${tmp_bin}/copilot" <<'SH'
#!/usr/bin/env bash
echo "Cannot find GitHub Copilot CLI" >&2
exit 1
SH
  chmod +x "${tmp_bin}/copilot"
  cat > "${tmp_home}/.local/bin/npm" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >> "${HOME}/npm-operations.log"
if [ "${FAKE_NPM_FAIL:-0}" = "1" ]; then
  echo "error: unexpected npm fallback" >&2
  exit 1
fi
if [ "$(node -p 'process.versions.node.split(".")[0]')" -lt 24 ]; then
  echo "error: npm did not use the verified Node.js runtime." >&2
  exit 1
fi
mkdir -p "${NPM_CONFIG_PREFIX}/bin"
cat > "${NPM_CONFIG_PREFIX}/bin/copilot" <<'COPILOT'
#!/usr/bin/env bash
if [ "${1:-}" = "--version" ]; then
  printf 'GitHub Copilot CLI 1.0.80\n'
fi
COPILOT
chmod +x "${NPM_CONFIG_PREFIX}/bin/copilot"
SH
  chmod +x "${tmp_home}/.local/bin/npm"
  cat > "${tmp_bin}/curl" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${HOME}/curl-operations.log"
exit 1
SH
  chmod +x "${tmp_bin}/curl"

  if ! output="$(
    env -u COPILOT_HOME \
    HOME="${tmp_home}" \
    VOLTA_HOME="${tmp_home}/.volta" \
    PATH="${tmp_bin}:/usr/bin:/bin" \
    FAKE_NPM_FAIL=1 \
    DOTFILES_COPILOT_IMPECCABLE=0 \
    helpers/copilot_setup.sh 2>&1
  )"; then
    echo "${output}" >&2
    return 1
  fi

  expected_operations="$(printf '%s\n' 'node@24' '@github/copilot')"
  if [ "$(cat "${operation_log}")" != "${expected_operations}" ]; then
    echo "Expected Volta to upgrade Node.js before installing Copilot." >&2
    echo "${output}" >&2
    return 1
  fi

  if [ "$("${tmp_home}/.volta/bin/node" -p 'process.versions.node.split(".")[0]')" != "24" ]; then
    echo "Expected Volta's Node.js shim to report version 24." >&2
    echo "${output}" >&2
    return 1
  fi

  if [ -s "${npm_log}" ]; then
    echo "Expected Volta's supported Node.js to avoid npm fallback." >&2
    echo "${output}" >&2
    return 1
  fi

  if ! printf '%s\n' "${output}" | grep -q 'GitHub Copilot CLI is in PATH'; then
    echo "Expected Copilot setup to finish after Volta upgrades its Node.js." >&2
    echo "${output}" >&2
    return 1
  fi

  cat > "${tmp_home}/.volta/bin/node" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = "-p" ]; then
  printf '24\n'
else
  printf 'v24.0.0\n'
fi
SH
  chmod +x "${tmp_home}/.volta/bin/node"
  cat > "${tmp_home}/.local/bin/node" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = "-p" ]; then
  printf '20\n'
else
  printf 'v20.0.0\n'
fi
SH
  chmod +x "${tmp_home}/.local/bin/node"
  rm -f "${tmp_home}/.volta/bin/copilot"
  : > "${operation_log}"
  : > "${npm_log}"
  : > "${volta_npm_log}"
  : > "${curl_log}"

  if ! output="$(
    env -u COPILOT_HOME \
    HOME="${tmp_home}" \
    VOLTA_HOME="${tmp_home}/.volta" \
    PATH="${tmp_bin}:/usr/bin:/bin" \
    DOTFILES_COPILOT_IMPECCABLE=0 \
    helpers/copilot_setup.sh 2>&1
  )"; then
    echo "${output}" >&2
    return 1
  fi

  if [ "$(cat "${operation_log}")" != "@github/copilot" ]; then
    echo "Expected existing Volta Node.js 24 to install Copilot without upgrading Node.js." >&2
    echo "${output}" >&2
    return 1
  fi
  if [ -s "${npm_log}" ] || [ -s "${volta_npm_log}" ] || [ -s "${curl_log}" ]; then
    echo "Expected existing Volta Node.js 24 to avoid npm and curl." >&2
    echo "${output}" >&2
    return 1
  fi
  if ! printf '%s\n' "${output}" | grep -q 'GitHub Copilot CLI is in PATH'; then
    echo "Expected Copilot setup to finish with existing Volta Node.js 24." >&2
    echo "${output}" >&2
    return 1
  fi

  cat > "${tmp_home}/.local/bin/node" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = "-p" ]; then
  printf '24\n'
else
  printf 'v24.0.0\n'
fi
SH
  chmod +x "${tmp_home}/.local/bin/node"
  cat > "${tmp_home}/.volta/bin/node" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = "-p" ]; then
  printf '20\n'
else
  printf 'v20.0.0\n'
fi
SH
  chmod +x "${tmp_home}/.volta/bin/node"
  rm -f "${tmp_home}/.volta/bin/copilot"
  : > "${operation_log}"
  : > "${npm_log}"

  if ! output="$(
    env -u COPILOT_HOME \
    HOME="${tmp_home}" \
    VOLTA_HOME="${tmp_home}/.volta" \
    PATH="${tmp_bin}:/usr/bin:/bin" \
    FAKE_VOLTA_NODE_INSTALL_FAIL=1 \
    DOTFILES_COPILOT_IMPECCABLE=0 \
    helpers/copilot_setup.sh 2>&1
  )"; then
    echo "${output}" >&2
    return 1
  fi

  if [ "$(cat "${operation_log}")" != "node@24" ]; then
    echo "Expected Copilot installation with Volta to be skipped after its Node.js upgrade failed." >&2
    echo "${output}" >&2
    return 1
  fi

  if ! grep -Fxq 'install -g @github/copilot' "${npm_log}"; then
    echo "Expected npm fallback after Volta could not install Node.js 24." >&2
    echo "${output}" >&2
    return 1
  fi

  if [ -s "${volta_npm_log}" ]; then
    echo "Expected the unsupported Volta npm shim to be removed from PATH before fallback." >&2
    echo "${output}" >&2
    return 1
  fi

  if ! printf '%s\n' "${output}" | grep -q 'GitHub Copilot CLI is in PATH'; then
    echo "Expected the npm fallback to install Copilot with the local Node.js 24 runtime." >&2
    echo "${output}" >&2
    return 1
  fi

  copilot_setup_volta_cli_failure_fixture "${tmp_home}" "${tmp_bin}"
  copilot_setup_volta_cli_failure_fails_closed \
    "${tmp_home}" "${tmp_bin}" "${operation_log}" "${npm_log}"

  rm -rf "${tmp_home}" "${tmp_bin}"
}

copilot_setup_volta_cli_failure_fixture() {
  local tmp_home="$1"
  local tmp_bin="$2"

  rm -f "${tmp_home}/.local/bin/node" "${tmp_home}/.local/bin/npm"
  rm -rf "${tmp_home}/.local/node-v24"
  cat > "${tmp_home}/.volta/bin/node" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = "-p" ]; then
  printf '24\n'
else
  printf 'v24.0.0\n'
fi
SH
  chmod +x "${tmp_home}/.volta/bin/node"
  cat > "${tmp_bin}/node" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = "-p" ]; then
  printf '20\n'
else
  printf 'v20.0.0\n'
fi
SH
  chmod +x "${tmp_bin}/node"
  cat > "${tmp_bin}/npm" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${HOME}/npm-operations.log"
exit 1
SH
  chmod +x "${tmp_bin}/npm"
}

copilot_setup_volta_cli_failure_fails_closed() {
  local tmp_home="$1"
  local tmp_bin="$2"
  local operation_log="$3"
  local npm_log="$4"
  local output

  : > "${operation_log}"
  : > "${npm_log}"

  if [ -e "${tmp_home}/.local/bin/node" ] ||
    [ -e "${tmp_home}/.local/node-v24" ]; then
    echo "Expected no local Node.js runtime before testing a failed Volta install." >&2
    return 1
  fi

  if output="$(
    env -u COPILOT_HOME \
    HOME="${tmp_home}" \
    VOLTA_HOME="${tmp_home}/.volta" \
    PATH="${tmp_bin}:/usr/bin:/bin" \
    FAKE_VOLTA_COPILOT_INSTALL_FAIL=1 \
    DOTFILES_COPILOT_IMPECCABLE=0 \
    helpers/copilot_setup.sh 2>&1
  )"; then
    echo "Expected Copilot setup to fail closed after Volta installation failure and unsupported system Node.js." >&2
    echo "${output}" >&2
    return 1
  fi

  copilot_setup_volta_cli_failure_assertions \
    "${output}" "${operation_log}" "${npm_log}"
}

copilot_setup_volta_cli_failure_assertions() {
  local output="$1"
  local operation_log="$2"
  local npm_log="$3"

  if [ "$(cat "${operation_log}")" != "@github/copilot" ]; then
    echo "Expected Volta to attempt the Copilot CLI install." >&2
    echo "${output}" >&2
    return 1
  fi

  if [ -s "${npm_log}" ]; then
    echo "Expected npm not to run with the unsupported system Node.js." >&2
    echo "${output}" >&2
    return 1
  fi

  if ! printf '%s\n' "${output}" |
    grep -Fq "error: Node.js 24+ is required to install GitHub Copilot CLI with npm."; then
    echo "Expected the Node.js 24+ requirement error after fallback provisioning failed." >&2
    echo "${output}" >&2
    return 1
  fi
}

check_copilot_settings_enable_experimental() {
  status "Checking Copilot settings enable experimental mode"

  "${VALIDATE_PYTHON}" - "${BASE_DIR}/home_files/.copilot/settings.json" <<'PY'
import json
import sys

with open(sys.argv[1], "r", encoding="utf-8") as settings_file:
    settings = json.load(settings_file)

if settings.get("experimental") is not True:
    raise SystemExit("Expected default Copilot settings to set experimental=true")
PY
}

check_copilot_skills() {
  status "Checking repository-managed Copilot skills"
  local skills=(
    evidence-research
    grill-with-docs
    handoff
    personal-review
    tdd
    teach
  )
  local skill
  local skill_dir
  local name
  local description

  for skill in "${skills[@]+"${skills[@]}"}"; do
    skill_dir="${BASE_DIR}/home_files/.copilot/skills/${skill}"
    if [ ! -f "${skill_dir}/SKILL.md" ]; then
      echo "Missing Copilot skill file: ${skill_dir}/SKILL.md" >&2
      return 1
    fi

    name="$(sed -n 's/^name: //p' "${skill_dir}/SKILL.md" | head -1)"
    description="$(sed -n 's/^description: //p' "${skill_dir}/SKILL.md" | head -1)"
    if [ "${name}" != "${skill}" ]; then
      echo "Copilot skill name does not match its directory: ${skill_dir}" >&2
      return 1
    fi
    if [ -z "${description}" ]; then
      echo "Copilot skill has no description: ${skill_dir}/SKILL.md" >&2
      return 1
    fi
    if ! grep -q '^## Workflow$' "${skill_dir}/SKILL.md"; then
      echo "Copilot skill is missing its workflow section: ${skill_dir}/SKILL.md" >&2
      return 1
    fi
    if ! grep -Eq '^## .*guardrails$' "${skill_dir}/SKILL.md"; then
      echo "Copilot skill is missing its guardrails section: ${skill_dir}/SKILL.md" >&2
      return 1
    fi
  done
}

check_copilot_skill_linked_package_fixture() {
  local fixture_root
  local fixture_output

  fixture_root="$(validation_workspace copilot-skill-linked-package)" || return 1
  mkdir -p \
    "${fixture_root}/home_files/.copilot/skills/fixture/scripts/tests" \
    "${fixture_root}/outside-pkg" || {
    rm -rf "${fixture_root}"
    return 1
  }
  if ! {
    printf '%s\n' '# fixture' > \
      "${fixture_root}/home_files/.copilot/skills/fixture/SKILL.md" &&
      printf '%s\n' '# fixture package' > "${fixture_root}/outside-pkg/__init__.py" &&
      printf '%s\n' 'def test_outside(): pass' > "${fixture_root}/outside-pkg/test_outside.py" &&
      ln -s "${fixture_root}/outside-pkg" \
        "${fixture_root}/home_files/.copilot/skills/fixture/scripts/tests/linked_pkg"
  }; then
    echo "Unable to create the symlinked test package fixture." >&2
    rm -rf "${fixture_root}"
    return 1
  fi
  if fixture_output="$(
    COPILOT_SKILL_FIXTURE_TEST=1 BASE_DIR="${fixture_root}" \
      check_copilot_skill_scripts 2>&1
  )"; then
    echo "Copilot skill fixture accepted a symlinked test package." >&2
    rm -rf "${fixture_root}"
    return 1
  fi
  if ! printf '%s\n' "${fixture_output}" | grep -Fq "Copilot skill directory must not be a symlink"; then
    echo "Unexpected symlinked test package fixture failure: ${fixture_output}" >&2
    rm -rf "${fixture_root}"
    return 1
  fi
  rm -rf "${fixture_root}"
}

check_copilot_skill_parent_symlink_fixture() {
  local fixture_root
  local outside_root
  local fixture_output

  fixture_root="$(validation_workspace copilot-skill-parent-symlink)" || return 1
  outside_root="$(validation_workspace copilot-skill-parent-outside)" || return 1
  mkdir -p \
    "${fixture_root}/home_files/.copilot" \
    "${outside_root}/skills/fixture" || {
    rm -rf "${fixture_root}" "${outside_root}"
    return 1
  }
  printf '%s\n' '# fixture' > "${outside_root}/skills/fixture/SKILL.md"
  if ! ln -s "${outside_root}/skills" \
    "${fixture_root}/home_files/.copilot/skills"; then
    echo "Unable to create the symlinked Copilot skills parent fixture." >&2
    rm -rf "${fixture_root}" "${outside_root}"
    return 1
  fi
  if fixture_output="$(
    COPILOT_SKILL_FIXTURE_TEST=1 BASE_DIR="${fixture_root}" \
      check_copilot_skill_scripts 2>&1
  )"; then
    echo "Copilot skill fixture accepted a symlinked parent path component." >&2
    rm -rf "${fixture_root}" "${outside_root}"
    return 1
  fi
  if ! printf '%s\n' "${fixture_output}" |
    grep -Fq "Copilot skills path component must not be a symlink"; then
    echo "Unexpected symlinked Copilot skills parent fixture failure: ${fixture_output}" >&2
    rm -rf "${fixture_root}" "${outside_root}"
    return 1
  fi
  rm -rf "${fixture_root}" "${outside_root}"
}

check_copilot_skill_scripts() {
  status "Checking Copilot skill scripts and declared paths"
  local skill_dir
  local test_dir
  local skill

  if [ -z "${SKILL_VALIDATE_PYTHON:-}" ]; then
    echo "SKILL_VALIDATE_PYTHON is not configured." >&2
    return 1
  fi

  if ! PYTHONDONTWRITEBYTECODE=1 "${SKILL_VALIDATE_PYTHON}" -B - "${BASE_DIR}" <<'PY'
import ast
import os
import re
import sys
from pathlib import Path

if sys.version_info < (3, 9):
    raise SystemExit("Copilot skill validation requires Python 3.9+")

root = Path(sys.argv[1]).resolve()
skills = root / "home_files" / ".copilot" / "skills"
for current in (
    root / "home_files",
    root / "home_files" / ".copilot",
    skills,
):
    if current.is_symlink():
        raise SystemExit("Copilot skills path component must not be a symlink: {}".format(current))
    if not current.is_dir():
        raise SystemExit("Copilot skills path component must be a real directory: {}".format(current))
    try:
        Path(os.path.realpath(current)).relative_to(root)
    except ValueError:
        raise SystemExit("Copilot skills path escapes the repository checkout: {}".format(current))
skills_root = Path(os.path.realpath(skills))
operand = re.compile(
    r"(?<![\w./-])(?:references|scripts)/([A-Za-z0-9._-]+)\.(?:md|py)(?![\w./-])"
)
variable_operand = re.compile(
    r"\$SKILL_DIR/(?:references|scripts)/([A-Za-z0-9._-]+)\.(?:md|py)(?![\w./-])"
)
skill_dirs = []
for skill in sorted(skills.iterdir()):
    if skill.is_symlink():
        raise SystemExit("Copilot skill root must not be a symlink: {}".format(skill))
    if not skill.is_dir():
        continue
    resolved_skill = Path(os.path.realpath(skill))
    try:
        resolved_skill.relative_to(skills_root)
    except ValueError:
        raise SystemExit("Copilot skill root escapes the skills directory: {}".format(skill))
    skill_dirs.append(skill)

def real_directory(path, label):
    if path.is_symlink():
        raise SystemExit("{} must not be a symlink: {}".format(label, path))
    if not path.is_dir():
        raise SystemExit("{} must be a real directory: {}".format(label, path))
    resolved = Path(os.path.realpath(path))
    try:
        resolved.relative_to(skills_root)
    except ValueError:
        raise SystemExit("{} escapes the skills directory: {}".format(label, path))
    return path

def validate_python_files(root, skill):
    for current, dirs, files in os.walk(str(root), followlinks=False):
        current_path = Path(current)
        for name in dirs:
            dir_path = current_path / name
            if dir_path.is_symlink():
                raise SystemExit("Copilot skill directory must not be a symlink: {}".format(dir_path))
            resolved_dir = Path(os.path.realpath(dir_path))
            try:
                resolved_dir.relative_to(skill)
            except ValueError:
                raise SystemExit("Copilot skill directory escapes its skill directory: {}".format(dir_path))
        for name in files:
            path = current_path / name
            if not name.endswith(".py"):
                continue
            if path.is_symlink():
                raise SystemExit("Copilot skill Python file must not be a symlink: {}".format(path))
            resolved = Path(os.path.realpath(path))
            try:
                resolved.relative_to(skill)
            except ValueError:
                raise SystemExit("Copilot skill Python file escapes its skill directory: {}".format(path))
            source = path.read_text(encoding="utf-8")
            compile(source, str(path), "exec")
            ast.parse(source, filename=str(path), feature_version=(3, 9))

for skill in skill_dirs:
    skill_root = Path(os.path.realpath(skill))
    scripts = skill / "scripts"
    if scripts.exists() or scripts.is_symlink():
        real_directory(scripts, "Copilot skill scripts directory")
        validate_python_files(scripts, skill_root)
        tests = scripts / "tests"
        if tests.exists() or tests.is_symlink():
            real_directory(tests, "Copilot skill scripts/tests directory")
    docs = [skill / "SKILL.md"] + sorted((skill / "references").glob("*.md"))
    for doc in docs:
        if not doc.is_file():
            continue
        text = doc.read_text(encoding="utf-8")
        matches = [(m.group(1), m.group(0)) for m in operand.finditer(text)]
        matches += [(m.group(1), m.group(0)) for m in variable_operand.finditer(text)]
        for name, token in matches:
            suffix = ".py" if "/scripts/" in token else ".md"
            parent = skill / ("scripts" if suffix == ".py" else "references")
            target = parent / (name + suffix)
            if "/" in name or name in (".", "..") or not target.exists() or not target.is_file():
                raise SystemExit("declared Copilot skill path is missing or nested: {} ({})".format(target, doc))
            if parent.is_symlink() or not parent.is_dir():
                raise SystemExit("declared Copilot skill parent must be a real directory: {}".format(parent))
            resolved_skill = Path(os.path.realpath(skill))
            resolved_parent = Path(os.path.realpath(parent))
            resolved_target = Path(os.path.realpath(target))
            try:
                resolved_parent.relative_to(resolved_skill)
                resolved_target.relative_to(resolved_skill)
            except ValueError:
                raise SystemExit("declared Copilot skill path escapes its skill directory: {}".format(target))
            if resolved_target.parent != resolved_parent:
                raise SystemExit("declared Copilot skill path escapes its directory: {}".format(target))
            if target.is_symlink():
                raise SystemExit("declared Copilot skill path must not be a symlink: {}".format(target))
for path in skills.rglob("*"):
    if path.name == "__pycache__" or path.suffix == ".pyc":
        raise SystemExit("bytecode artifact exists under Copilot skills: {}".format(path))
PY
  then
    return 1
  fi

  if [ "${COPILOT_SKILL_FIXTURE_TEST:-0}" != 1 ]; then
    local fixture_root
    local fixture_output
    fixture_root="$(validation_workspace copilot-skill-paths)" || return 1
    mkdir -p "${fixture_root}/home_files/.copilot/skills/fixture/references"
    printf '%s\n' 'references/foo.md' > \
      "${fixture_root}/home_files/.copilot/skills/fixture/SKILL.md"
    mkdir "${fixture_root}/home_files/.copilot/skills/fixture/references/foo.md"
    if fixture_output="$(
      COPILOT_SKILL_FIXTURE_TEST=1 BASE_DIR="${fixture_root}" \
        check_copilot_skill_scripts 2>&1
    )"; then
      echo "Copilot skill fixture accepted a directory reference target." >&2
      rm -rf "${fixture_root}"
      return 1
    fi
    if ! printf '%s\n' "${fixture_output}" | grep -Fq "declared Copilot skill path is missing or nested"; then
      echo "Unexpected directory reference fixture failure: ${fixture_output}" >&2
      rm -rf "${fixture_root}"
      return 1
    fi
    rm -rf "${fixture_root}"

    check_copilot_skill_parent_symlink_fixture || return 1
    check_copilot_skill_linked_package_fixture || return 1

    fixture_root="$(validation_workspace copilot-skill-tests)" || return 1
    mkdir -p "${fixture_root}/home_files/.copilot/skills/fixture/scripts"
    mkdir "${fixture_root}/outside-tests"
    printf '%s\n' '# fixture' > \
      "${fixture_root}/home_files/.copilot/skills/fixture/SKILL.md"
    ln -s "${fixture_root}/outside-tests" \
      "${fixture_root}/home_files/.copilot/skills/fixture/scripts/tests"
    if fixture_output="$(
      COPILOT_SKILL_FIXTURE_TEST=1 BASE_DIR="${fixture_root}" \
        check_copilot_skill_scripts 2>&1
    )"; then
      echo "Copilot skill fixture accepted symlinked scripts/tests." >&2
      rm -rf "${fixture_root}"
      return 1
    fi
    if ! printf '%s\n' "${fixture_output}" | grep -Fq "Copilot skill directory must not be a symlink"; then
      echo "Unexpected symlinked scripts/tests fixture failure: ${fixture_output}" >&2
      rm -rf "${fixture_root}"
      return 1
    fi
    rm -rf "${fixture_root}"
  fi

  for skill_dir in "${BASE_DIR}"/home_files/.copilot/skills/*; do
    if [ -L "${skill_dir}" ]; then
      echo "Copilot skill root must not be a symlink: ${skill_dir}" >&2
      return 1
    fi
    [ -d "${skill_dir}" ] || continue
    test_dir="${skill_dir}/scripts/tests"
    scripts_dir="${skill_dir}/scripts"
    if [ -L "${scripts_dir}" ]; then
      echo "Copilot skill scripts directory must not be a symlink: ${scripts_dir}" >&2
      return 1
    fi
    if [ -L "${test_dir}" ]; then
      echo "Copilot skill scripts/tests directory must not be a symlink: ${test_dir}" >&2
      return 1
    fi
    if [ -d "${test_dir}" ]; then
      if ! PYTHONDONTWRITEBYTECODE=1 "${SKILL_VALIDATE_PYTHON}" -B -m unittest discover \
        -s "${test_dir}" -t "${skill_dir}/scripts" -v; then
        return 1
      fi
      if find "${skill_dir}" \( -name __pycache__ -o -name '*.pyc' \) -print -quit | grep -q .; then
        echo "bytecode artifact exists under Copilot skills: ${skill_dir}" >&2
        return 1
      fi
    fi
  done
}

check_copilot_agents() {
  status "Checking repository-managed Copilot agents"
  local agent_file
  local agent_name
  local agent_count=0
  local name
  local description

  for agent_file in "${BASE_DIR}"/home_files/.copilot/agents/*.agent.md; do
    [ -f "${agent_file}" ] || continue
    agent_name="${agent_file##*/}"
    agent_name="${agent_name%.agent.md}"
    agent_count=$((agent_count + 1))

    name="$(sed -n 's/^name: //p' "${agent_file}" | head -1)"
    description="$(sed -n 's/^description: //p' "${agent_file}" | head -1)"
    if [ "${name}" != "${agent_name}" ]; then
      echo "Copilot agent name does not match its filename: ${agent_file}" >&2
      return 1
    fi
    if [ -z "${description}" ]; then
      echo "Copilot agent has no description: ${agent_file}" >&2
      return 1
    fi
  done

  if [ "${agent_count}" -eq 0 ]; then
    echo "No repository-managed Copilot agent files were found." >&2
    return 1
  fi
}

check_copilot_setup_merges_experimental_default() {
  status "Checking Copilot setup merges experimental default"
  local tmp_home
  local tmp_bin
  local output
  local external_settings

  tmp_home="$(validation_workspace copilot-settings-home)"
  tmp_bin="$(validation_workspace copilot-settings-bin)"
  mkdir -p "${tmp_home}/.copilot"

  cat > "${tmp_bin}/copilot" <<'SH'
#!/usr/bin/env bash
case "$1" in
  --version) printf '%s\n' 'GitHub Copilot CLI 1.0.60' ;;
  *) printf '%s\n' "$*" ;;
esac
SH
  chmod +x "${tmp_bin}/copilot"

  printf '%s\n' '{"model":"gpt-5.3-codex"}' > "${tmp_home}/.copilot/settings.json"
  if ! output="$(
    env -u COPILOT_HOME \
    HOME="${tmp_home}" \
    VOLTA_HOME="${tmp_home}/.volta" \
    PATH="${tmp_bin}:${PATH}" \
    helpers/copilot_setup.sh 2>&1
  )"; then
    echo "${output}" >&2
    rm -rf "${tmp_home}" "${tmp_bin}"
    return 1
  fi

  if ! "${VALIDATE_PYTHON}" - "${tmp_home}/.copilot/settings.json" <<'PY'
import json
import sys

with open(sys.argv[1], "r", encoding="utf-8") as settings_file:
    settings = json.load(settings_file)

if settings.get("experimental") is not True:
    raise SystemExit(1)
PY
  then
    echo "Expected Copilot setup to add experimental=true when missing." >&2
    rm -rf "${tmp_home}" "${tmp_bin}"
    return 1
  fi

  printf '%s\n' '{"experimental":false}' > "${tmp_home}/.copilot/settings.json"
  if ! output="$(
    env -u COPILOT_HOME \
    HOME="${tmp_home}" \
    VOLTA_HOME="${tmp_home}/.volta" \
    PATH="${tmp_bin}:${PATH}" \
    helpers/copilot_setup.sh 2>&1
  )"; then
    echo "${output}" >&2
    rm -rf "${tmp_home}" "${tmp_bin}"
    return 1
  fi

  if ! "${VALIDATE_PYTHON}" - "${tmp_home}/.copilot/settings.json" <<'PY'
import json
import sys

with open(sys.argv[1], "r", encoding="utf-8") as settings_file:
    settings = json.load(settings_file)

if settings.get("experimental") is not False:
    raise SystemExit(1)
PY
  then
    echo "Expected Copilot setup to preserve explicit experimental=false." >&2
    rm -rf "${tmp_home}" "${tmp_bin}"
    return 1
  fi

  external_settings="${tmp_home}/user-managed-settings.json"
  printf '%s\n' '{"model":"user-managed"}' > "${external_settings}"
  rm "${tmp_home}/.copilot/settings.json"
  ln -s "${external_settings}" "${tmp_home}/.copilot/settings.json"
  if ! output="$(
    env -u COPILOT_HOME \
    HOME="${tmp_home}" \
    VOLTA_HOME="${tmp_home}/.volta" \
    PATH="${tmp_bin}:${PATH}" \
    DOTFILES_COPILOT_IMPECCABLE=0 \
    helpers/copilot_setup.sh 2>&1
  )"; then
    echo "${output}" >&2
    rm -rf "${tmp_home}" "${tmp_bin}"
    return 1
  fi
  if [ ! -L "${tmp_home}/.copilot/settings.json" ] ||
    [ "$(readlink "${tmp_home}/.copilot/settings.json")" != "${external_settings}" ]; then
    echo "Expected Copilot setup to preserve the user-managed settings symlink." >&2
    echo "${output}" >&2
    rm -rf "${tmp_home}" "${tmp_bin}"
    return 1
  fi
  if [ "$(cat "${external_settings}")" != '{"model":"user-managed"}' ]; then
    echo "Expected Copilot setup not to overwrite the user-managed settings source." >&2
    rm -rf "${tmp_home}" "${tmp_bin}"
    return 1
  fi

  rm -rf "${tmp_home}" "${tmp_bin}"
}

check_copilot_setup_links_skills() {
  status "Checking Copilot setup links discoverable skills"
  local tmp_home
  local tmp_bin
  local skill

  tmp_home="$(validation_workspace copilot-skills-home)"
  tmp_bin="$(validation_workspace copilot-skills-bin)"
  mkdir -p "${tmp_home}/.copilot/skills/local-skill"
  printf '%s\n' \
    '---' \
    'name: local-skill' \
    'description: A user-owned test skill.' \
    '---' \
    '# Local skill' \
    > "${tmp_home}/.copilot/skills/local-skill/SKILL.md"

  cat > "${tmp_bin}/copilot" <<'SH'
#!/usr/bin/env bash
case "$1" in
  --version) printf '%s\n' 'GitHub Copilot CLI 1.0.60' ;;
  *) printf '%s\n' "$*" ;;
esac
SH
  chmod +x "${tmp_bin}/copilot"

  if ! env -u COPILOT_HOME \
    HOME="${tmp_home}" \
    VOLTA_HOME="${tmp_home}/.volta" \
    PATH="${tmp_bin}:${PATH}" \
    helpers/copilot_setup.sh >/dev/null 2>&1; then
    echo "Expected Copilot setup to install repository-managed skills." >&2
    rm -rf "${tmp_home}" "${tmp_bin}"
    return 1
  fi

  for skill in evidence-research grill-with-docs handoff personal-review tdd teach; do
    if [ ! -L "${tmp_home}/.copilot/skills/${skill}" ]; then
      echo "Expected ${skill} to be installed as a skill symlink." >&2
      rm -rf "${tmp_home}" "${tmp_bin}"
      return 1
    fi
    if [ "$(readlink "${tmp_home}/.copilot/skills/${skill}")" != \
      "${BASE_DIR}/home_files/.copilot/skills/${skill}" ]; then
      echo "Copilot skill symlink points to the wrong source: ${skill}" >&2
      rm -rf "${tmp_home}" "${tmp_bin}"
      return 1
    fi
  done

  if [ ! -f "${tmp_home}/.copilot/skills/local-skill/SKILL.md" ]; then
    echo "Copilot setup removed an unrelated personal skill." >&2
    rm -rf "${tmp_home}" "${tmp_bin}"
    return 1
  fi

  rm -rf "${tmp_home}" "${tmp_bin}"
}

copilot_windows_write_fake_copilot() {
  local bin_dir="$1"

  cat > "${bin_dir}/copilot" <<'SH'
#!/usr/bin/env bash
case "$1" in
  --version) printf '%s\n' 'GitHub Copilot CLI 1.0.60' ;;
  *) printf '%s\n' "$*" ;;
esac
SH
  chmod +x "${bin_dir}/copilot"
}

copilot_windows_check_host_scoping() {
  local host
  local tmp_home
  local tmp_bin
  local windows_profile
  local expanded

  if ! grep -Eq '^[[:space:]]*-[[:space:]]*copilot_windows:' "${BASE_DIR}/meta/hosts/wsl.yaml"; then
    echo "Expected meta/hosts/wsl.yaml to include copilot_windows." >&2
    return 1
  fi
  for host in unix docker osx; do
    if grep -Eq '^[[:space:]]*-[[:space:]]*copilot_windows:' "${BASE_DIR}/meta/hosts/${host}.yaml"; then
      echo "Expected meta/hosts/${host}.yaml not to include copilot_windows." >&2
      return 1
    fi
  done

  ROLE_DEPS_ROOTS=()
  role_deps_expand_roles copilot_windows || return 1
  expanded="${EXPANDED_ROLES[*]}"
  if [ "${expanded}" != "copilot copilot_windows" ]; then
    echo "Expected copilot_windows to depend on copilot; got: ${expanded}" >&2
    return 1
  fi

  tmp_home="$(validation_workspace copilot-windows-scoping-home)"
  tmp_bin="$(validation_workspace copilot-windows-scoping-bin)"
  windows_profile="$(validation_workspace copilot-windows-scoping-profile)"
  copilot_windows_write_fake_copilot "${tmp_bin}"

  if ! env -u COPILOT_HOME \
    HOME="${tmp_home}" \
    VOLTA_HOME="${tmp_home}/.volta" \
    PATH="${tmp_bin}:${PATH}" \
    DOTFILES_COPILOT_IMPECCABLE=0 \
    DOTFILES_COPILOT_WINDOWS_PROFILE="${windows_profile}" \
    helpers/copilot_setup.sh >/dev/null 2>&1; then
    echo "Expected shared copilot_setup.sh to succeed independently of Windows skill sync." >&2
    return 1
  fi
  if [ -e "${windows_profile}/.copilot" ]; then
    echo "Expected shared copilot_setup.sh not to write to Windows profile." >&2
    return 1
  fi
}

copilot_windows_check_sync_upgrade_and_orphans() {
  local windows_profile
  local skill
  local expected_manifest
  local diff_output

  windows_profile="$(validation_workspace copilot-windows-sync-profile)"
  mkdir -p "${windows_profile}/.copilot/skills/grill-with-docs" \
    "${windows_profile}/.copilot/skills/windows-only"
  cp "${BASE_DIR}/home_files/.copilot/skills/grill-with-docs/SKILL.md" \
    "${windows_profile}/.copilot/skills/grill-with-docs/SKILL.md"
  printf '%s\n' "stale" > "${windows_profile}/.copilot/skills/grill-with-docs/stale.txt"
  printf '%s\n' "Windows-only skill" > "${windows_profile}/.copilot/skills/windows-only/SKILL.md"

  if ! env -u USERPROFILE \
    DOTFILES_COPILOT_WINDOWS_PROFILE="${windows_profile}" \
    helpers/copilot_windows_skills.sh >/dev/null 2>&1; then
    echo "Expected copilot_windows_skills.sh to mirror managed skills to Windows." >&2
    return 1
  fi

  for skill in evidence-research grill-with-docs handoff personal-review tdd teach; do
    if [ ! -d "${windows_profile}/.copilot/skills/${skill}" ] ||
      [ -L "${windows_profile}/.copilot/skills/${skill}" ]; then
      echo "Expected ${skill} to be copied as a Windows skill directory." >&2
      return 1
    fi
    if ! diff_output="$(diff -rq -x '__pycache__' -x '.pytest_cache' -x '*.pyc' \
      "${BASE_DIR}/home_files/.copilot/skills/${skill}" \
      "${windows_profile}/.copilot/skills/${skill}" 2>&1)"; then
      echo "Windows Copilot skill tree is out of sync for ${skill}:" >&2
      echo "${diff_output}" >&2
      return 1
    fi
  done

  if [ -e "${windows_profile}/.copilot/skills/grill-with-docs/stale.txt" ] ||
    [ "$(cat "${windows_profile}/.copilot/skills/windows-only/SKILL.md")" != "Windows-only skill" ]; then
    echo "Expected Windows skill sync to remove stale files while preserving unrelated skills." >&2
    return 1
  fi

  expected_manifest="$(printf '%s\n' \
    '# Managed by dotfiles; do not edit.' \
    evidence-research \
    grill-with-docs \
    handoff \
    personal-review \
    tdd \
    teach)"
  if [ "$(cat "${windows_profile}/.copilot/.dotfiles-managed-skills")" != "${expected_manifest}" ]; then
    echo "Unexpected Windows Copilot managed-skills manifest contents." >&2
    return 1
  fi
  if find "${windows_profile}/.copilot" -mindepth 1 -maxdepth 1 \
    -name '.dotfiles-skill-sync.*' -print -quit | grep -q .; then
    echo "Expected successful Windows skill sync to remove its staging workspace and lock." >&2
    return 1
  fi

  # Verify manifest-tracked upgrade replacement and orphan removal.
  printf '%s\n' "drifted-edit" >> "${windows_profile}/.copilot/skills/grill-with-docs/SKILL.md"
  printf '%s\n' "drifted-extra" > "${windows_profile}/.copilot/skills/grill-with-docs/drifted.txt"
  mkdir -p "${windows_profile}/.copilot/skills/retired-skill"
  printf '%s\n' "retired" > "${windows_profile}/.copilot/skills/retired-skill/SKILL.md"
  printf '%s\n' "retired-skill" >> "${windows_profile}/.copilot/.dotfiles-managed-skills"

  if ! env -u USERPROFILE \
    DOTFILES_COPILOT_WINDOWS_PROFILE="${windows_profile}" \
    helpers/copilot_windows_skills.sh >/dev/null 2>&1; then
    echo "Expected repeated Windows skill sync to upgrade managed skills and remove orphans." >&2
    return 1
  fi
  if [ -e "${windows_profile}/.copilot/skills/grill-with-docs/drifted.txt" ] ||
    ! cmp -s \
      "${BASE_DIR}/home_files/.copilot/skills/grill-with-docs/SKILL.md" \
      "${windows_profile}/.copilot/skills/grill-with-docs/SKILL.md"; then
    echo "Expected manifest-owned Windows skill to be replaced without drift." >&2
    return 1
  fi
  if [ -e "${windows_profile}/.copilot/skills/retired-skill" ]; then
    echo "Expected obsolete managed skill listed in previous manifest to be removed." >&2
    return 1
  fi
  if [ "$(cat "${windows_profile}/.copilot/skills/windows-only/SKILL.md")" != "Windows-only skill" ] ||
    [ "$(cat "${windows_profile}/.copilot/.dotfiles-managed-skills")" != "${expected_manifest}" ]; then
    echo "Expected orphan cleanup to preserve unrelated skills and refresh manifest." >&2
    return 1
  fi
}

copilot_windows_check_profile_resolution() {
  local tmp_bin
  local env_profile
  local cmd_profile
  local symlink_profile
  local symlink_parent_root
  local symlink_parent_target
  local output
  local bad_profile

  tmp_bin="$(validation_workspace copilot-windows-resolve-bin)"
  env_profile="$(validation_workspace copilot-windows-env-profile)"
  cmd_profile="$(validation_workspace copilot-windows-cmd-profile)"

  cat > "${tmp_bin}/wslpath" <<SH
#!/usr/bin/env bash
if [ "\$1" = "-u" ]; then
  case "\$2" in
    'C:\\Users\\StubUser') printf '%s\\n' '${env_profile}' ;;
    'C:\\Users\\R&D') printf '%s\\n' '${cmd_profile}' ;;
    *) exit 1 ;;
  esac
else
  exit 1
fi
SH
  chmod +x "${tmp_bin}/wslpath"

  cat > "${tmp_bin}/cmd.exe" <<'SH'
#!/usr/bin/env bash
if [ "$1" = "/d" ] && [ "$2" = "/v:on" ] && [ "$3" = "/c" ]; then
  printf 'C:\\Users\\R&D\r\n'
  exit 0
fi
exit 1
SH
  chmod +x "${tmp_bin}/cmd.exe"

  if ! output="$(
    env -u DOTFILES_COPILOT_WINDOWS_PROFILE \
      USERPROFILE='C:\Users\StubUser' \
      PATH="${tmp_bin}:/usr/bin:/bin" \
      helpers/copilot_windows_skills.sh 2>&1
  )"; then
    echo "Expected USERPROFILE + wslpath resolution to succeed:" >&2
    echo "${output}" >&2
    return 1
  fi
  if [ ! -f "${env_profile}/.copilot/skills/tdd/SKILL.md" ]; then
    echo "Expected USERPROFILE resolution to mirror skills into converted WSL path." >&2
    return 1
  fi

  if ! output="$(
    env -u DOTFILES_COPILOT_WINDOWS_PROFILE -u USERPROFILE \
      PATH="${tmp_bin}:/usr/bin:/bin" \
      helpers/copilot_windows_skills.sh 2>&1
  )"; then
    echo "Expected cmd.exe delayed-expansion fallback to succeed:" >&2
    echo "${output}" >&2
    return 1
  fi
  if [ ! -f "${cmd_profile}/.copilot/skills/tdd/SKILL.md" ]; then
    echo "Expected cmd.exe fallback to mirror skills into converted WSL path." >&2
    return 1
  fi

  cat > "${tmp_bin}/cmd.exe" <<'SH'
#!/usr/bin/env bash
exit 0
SH
  chmod +x "${tmp_bin}/cmd.exe"

  if ! output="$(
    env -u DOTFILES_COPILOT_WINDOWS_PROFILE -u USERPROFILE \
      PATH="${tmp_bin}:/usr/bin:/bin" \
      helpers/copilot_windows_skills.sh 2>&1
  )"; then
    echo "Expected unresolved automatic profile lookup to warn and exit 0:" >&2
    echo "${output}" >&2
    return 1
  fi
  if ! printf '%s\n' "${output}" | grep -Fq "warning: skipping Windows Copilot skill sync"; then
    echo "Expected warning message when automatic Windows profile lookup fails; got:" >&2
    echo "${output}" >&2
    return 1
  fi

  symlink_profile="${env_profile}.link"
  ln -s "${env_profile}" "${symlink_profile}"
  symlink_parent_root="$(validation_workspace copilot-windows-symlink-parent)"
  symlink_parent_target="$(validation_workspace copilot-windows-symlink-target)"
  mkdir -p "${symlink_parent_target}/nested-profile"
  ln -s "${symlink_parent_target}" "${symlink_parent_root}/parent-link"
  for bad_profile in "" "/" "//" "${env_profile}/missing" "${symlink_profile}" "${symlink_parent_root}/parent-link/nested-profile" "${env_profile}/../bad" "relative\\path"; do
    if output="$(
      env -u USERPROFILE \
        DOTFILES_COPILOT_WINDOWS_PROFILE="${bad_profile}" \
        PATH="${tmp_bin}:/usr/bin:/bin" \
        helpers/copilot_windows_skills.sh 2>&1
    )"; then
      echo "Expected invalid explicit DOTFILES_COPILOT_WINDOWS_PROFILE='${bad_profile}' to fail closed." >&2
      rm -f "${symlink_profile}"
      return 1
    fi
    if ! printf '%s\n' "${output}" | grep -Fq "error:"; then
      echo "Expected explicit profile error diagnostic for '${bad_profile}'; got: ${output}" >&2
      rm -f "${symlink_profile}"
      return 1
    fi
  done
  if [ -e "${symlink_parent_target}/nested-profile/.copilot" ]; then
    echo "Expected symlinked profile parent rejection not to create .copilot in target." >&2
    rm -f "${symlink_profile}"
    return 1
  fi
  rm -f "${symlink_profile}"
}

copilot_windows_assert_refusal() {
  local label="$1"
  local windows_profile="$2"
  local expected_error="$3"
  local output

  if output="$(
    env -u USERPROFILE \
      DOTFILES_COPILOT_WINDOWS_PROFILE="${windows_profile}" \
      helpers/copilot_windows_skills.sh 2>&1
  )"; then
    echo "Expected Windows skill sync refusal for ${label}." >&2
    return 1
  fi
  if ! printf '%s\n' "${output}" | grep -Fq "${expected_error}"; then
    echo "Expected error '${expected_error}' for ${label}; got: ${output}" >&2
    return 1
  fi
  if [ -d "${windows_profile}/.copilot" ] &&
    find "${windows_profile}/.copilot" -mindepth 1 -maxdepth 1 \
      -name '.dotfiles-skill-sync.*' -print -quit | grep -q .; then
    echo "Expected refusal for ${label} not to leave staging workspaces behind." >&2
    return 1
  fi
}

copilot_windows_check_refusals() {
  local windows_profile
  local external_dir

  windows_profile="$(validation_workspace copilot-windows-file-conflict)"
  mkdir -p "${windows_profile}/.copilot/skills"
  printf '%s\n' "conflict" > "${windows_profile}/.copilot/skills/evidence-research"
  copilot_windows_assert_refusal \
    "file conflict" \
    "${windows_profile}" \
    "refusing to replace an unrelated Windows Copilot skill target" || return 1
  if [ "$(cat "${windows_profile}/.copilot/skills/evidence-research")" != "conflict" ]; then
    echo "Expected conflicting file to remain untouched." >&2
    return 1
  fi

  windows_profile="$(validation_workspace copilot-windows-symlink-skill)"
  external_dir="$(validation_workspace copilot-windows-external)"
  mkdir -p "${windows_profile}/.copilot/skills"
  ln -s "${external_dir}" "${windows_profile}/.copilot/skills/evidence-research"
  copilot_windows_assert_refusal \
    "symlink skill target" \
    "${windows_profile}" \
    "refusing to replace an unrelated Windows Copilot skill target" || return 1
  if [ ! -L "${windows_profile}/.copilot/skills/evidence-research" ]; then
    echo "Expected conflicting skill symlink to remain untouched." >&2
    return 1
  fi

  windows_profile="$(validation_workspace copilot-windows-symlink-copilot)"
  ln -s "${external_dir}" "${windows_profile}/.copilot"
  copilot_windows_assert_refusal \
    "symlink .copilot directory" \
    "${windows_profile}" \
    "refusing to use an unrelated Windows Copilot path" || return 1

  windows_profile="$(validation_workspace copilot-windows-symlink-skills)"
  mkdir -p "${windows_profile}/.copilot"
  ln -s "${external_dir}" "${windows_profile}/.copilot/skills"
  copilot_windows_assert_refusal \
    "symlink skills directory" \
    "${windows_profile}" \
    "refusing to use an unrelated Windows Copilot skills path" || return 1

  windows_profile="$(validation_workspace copilot-windows-bad-manifest)"
  mkdir -p "${windows_profile}/.copilot/skills"
  printf '%s\n' "not-dotfiles" > "${windows_profile}/.copilot/.dotfiles-managed-skills"
  copilot_windows_assert_refusal \
    "unheadered manifest" \
    "${windows_profile}" \
    "refusing to replace an unrelated Copilot managed-skills manifest" || return 1
  if [ "$(cat "${windows_profile}/.copilot/.dotfiles-managed-skills")" != "not-dotfiles" ]; then
    echo "Expected unrelated manifest to remain untouched." >&2
    return 1
  fi

  windows_profile="$(validation_workspace copilot-windows-modified-skill)"
  mkdir -p "${windows_profile}/.copilot/skills/grill-with-docs"
  cp "${BASE_DIR}/home_files/.copilot/skills/grill-with-docs/SKILL.md" \
    "${windows_profile}/.copilot/skills/grill-with-docs/SKILL.md"
  printf '%s\n' "user-modified" >> "${windows_profile}/.copilot/skills/grill-with-docs/SKILL.md"
  copilot_windows_assert_refusal \
    "modified unmarked skill" \
    "${windows_profile}" \
    "refusing to replace an unrecognized or modified Windows Copilot skill directory" || return 1
  if ! grep -Fxq "user-modified" "${windows_profile}/.copilot/skills/grill-with-docs/SKILL.md" ||
    [ -e "${windows_profile}/.copilot/skills/evidence-research" ]; then
    echo "Expected preflight refusal to leave modified skill intact and avoid partial installs." >&2
    return 1
  fi

  windows_profile="$(validation_workspace copilot-windows-symlink-skill-md)"
  mkdir -p "${windows_profile}/.copilot/skills/grill-with-docs"
  ln -s "${BASE_DIR}/home_files/.copilot/skills/grill-with-docs/SKILL.md" \
    "${windows_profile}/.copilot/skills/grill-with-docs/SKILL.md"
  copilot_windows_assert_refusal \
    "symlinked SKILL.md in unmarked directory" \
    "${windows_profile}" \
    "refusing to replace an unrecognized or modified Windows Copilot skill directory" || return 1
  if [ ! -L "${windows_profile}/.copilot/skills/grill-with-docs/SKILL.md" ]; then
    echo "Expected unmarked directory with symlinked SKILL.md to remain untouched." >&2
    return 1
  fi

  windows_profile="$(validation_workspace copilot-windows-unlisted-manifest)"
  mkdir -p "${windows_profile}/.copilot/skills/handoff"
  cp "${BASE_DIR}/home_files/.copilot/skills/handoff/SKILL.md" \
    "${windows_profile}/.copilot/skills/handoff/SKILL.md"
  printf '%s\n' \
    '# Managed by dotfiles; do not edit.' \
    evidence-research \
    > "${windows_profile}/.copilot/.dotfiles-managed-skills"
  copilot_windows_assert_refusal \
    "manifest-unlisted skill" \
    "${windows_profile}" \
    "refusing to replace an unmanaged Windows Copilot skill directory" || return 1
  if [ ! -f "${windows_profile}/.copilot/skills/handoff/SKILL.md" ] ||
    [ -e "${windows_profile}/.copilot/skills/grill-with-docs" ] ||
    [ "$(cat "${windows_profile}/.copilot/.dotfiles-managed-skills")" != $'# Managed by dotfiles; do not edit.\nevidence-research' ]; then
    echo "Expected manifest-unlisted refusal to preserve target, manifest, and avoid partial installs." >&2
    return 1
  fi
}

copilot_windows_check_rollback_on_swap_failure() {
  local tmp_bin
  local windows_profile
  local real_mv
  local output

  tmp_bin="$(validation_workspace copilot-windows-rollback-bin)"
  windows_profile="$(validation_workspace copilot-windows-rollback-profile)"
  real_mv="$(command -v mv)"

  mkdir -p "${windows_profile}/.copilot/skills/evidence-research"
  printf '%s\n' "original-version" > "${windows_profile}/.copilot/skills/evidence-research/marker.txt"
  printf '%s\n' \
    '# Managed by dotfiles; do not edit.' \
    evidence-research \
    > "${windows_profile}/.copilot/.dotfiles-managed-skills"

  cat > "${tmp_bin}/mv" <<SH
#!/usr/bin/env bash
for arg in "\$@"; do
  case "\${arg}" in
    */handoff.staging)
      exit 1
      ;;
  esac
done
exec "${real_mv}" "\$@"
SH
  chmod +x "${tmp_bin}/mv"

  if output="$(
    env -u USERPROFILE \
      DOTFILES_COPILOT_WINDOWS_PROFILE="${windows_profile}" \
      PATH="${tmp_bin}:${PATH}" \
      helpers/copilot_windows_skills.sh 2>&1
  )"; then
    echo "Expected simulated mid-swap failure to fail." >&2
    return 1
  fi
  if [ "$(cat "${windows_profile}/.copilot/skills/evidence-research/marker.txt")" != "original-version" ] ||
    [ -e "${windows_profile}/.copilot/skills/grill-with-docs" ] ||
    [ "$(cat "${windows_profile}/.copilot/.dotfiles-managed-skills")" != $'# Managed by dotfiles; do not edit.\nevidence-research' ]; then
    echo "Expected mid-swap failure to restore replaced skills, remove new partial installs, and keep manifest." >&2
    echo "${output}" >&2
    return 1
  fi
  if find "${windows_profile}/.copilot" -mindepth 1 -maxdepth 1 \
    -name '.dotfiles-skill-sync.*' -print -quit | grep -q .; then
    echo "Expected successful rollback to remove staging workspace." >&2
    return 1
  fi

  # Simulate SIGTERM immediately after a backup rename (before any post-mv bookkeeping).
  tmp_bin="$(validation_workspace copilot-windows-sigterm-bin)"
  windows_profile="$(validation_workspace copilot-windows-sigterm-profile)"
  mkdir -p "${windows_profile}/.copilot/skills/evidence-research"
  printf '%s\n' "pre-signal-version" > "${windows_profile}/.copilot/skills/evidence-research/marker.txt"
  printf '%s\n' \
    '# Managed by dotfiles; do not edit.' \
    evidence-research \
    > "${windows_profile}/.copilot/.dotfiles-managed-skills"

  cat > "${tmp_bin}/mv" <<SH
#!/usr/bin/env bash
"${real_mv}" "\$@"
status="\$?"
for arg in "\$@"; do
  case "\${arg}" in
    */evidence-research.backup)
      kill -TERM "\${PPID}"
      ;;
  esac
done
exit "\${status}"
SH
  chmod +x "${tmp_bin}/mv"

  if output="$(
    env -u USERPROFILE \
      DOTFILES_COPILOT_WINDOWS_PROFILE="${windows_profile}" \
      PATH="${tmp_bin}:${PATH}" \
      helpers/copilot_windows_skills.sh 2>&1
  )"; then
    echo "Expected SIGTERM after backup rename to abort sync." >&2
    return 1
  fi
  if [ "$(cat "${windows_profile}/.copilot/skills/evidence-research/marker.txt")" != "pre-signal-version" ] ||
    [ "$(cat "${windows_profile}/.copilot/.dotfiles-managed-skills")" != $'# Managed by dotfiles; do not edit.\nevidence-research' ]; then
    echo "Expected SIGTERM right after backup rename to restore the backed-up skill from workspace." >&2
    echo "${output}" >&2
    return 1
  fi
  if find "${windows_profile}/.copilot" -mindepth 1 -maxdepth 1 \
    -name '.dotfiles-skill-sync.*' -print -quit | grep -q .; then
    echo "Expected SIGTERM rollback to remove staging workspace and lock." >&2
    return 1
  fi
}

copilot_windows_check_cache_cleanup_failure() {
  local tmp_bin
  local windows_profile
  local output

  tmp_bin="$(validation_workspace copilot-windows-cache-fail-bin)"
  windows_profile="$(validation_workspace copilot-windows-cache-fail-profile)"

  cat > "${tmp_bin}/find" <<'SH'
#!/usr/bin/env bash
exit 1
SH
  chmod +x "${tmp_bin}/find"

  if output="$(
    env -u USERPROFILE \
      DOTFILES_COPILOT_WINDOWS_PROFILE="${windows_profile}" \
      PATH="${tmp_bin}:${PATH}" \
      helpers/copilot_windows_skills.sh 2>&1
  )"; then
    echo "Expected cache-removal failure during staging to fail closed." >&2
    return 1
  fi
  if ! printf '%s\n' "${output}" | grep -Fq "error: unable to clean staged cache files"; then
    echo "Expected cache-cleanup failure diagnostic; got: ${output}" >&2
    return 1
  fi
  if [ -e "${windows_profile}/.copilot/skills/evidence-research" ] ||
    [ -e "${windows_profile}/.copilot/.dotfiles-managed-skills" ]; then
    echo "Expected staging cache-cleanup failure to stop before swapping targets." >&2
    return 1
  fi
  if find "${windows_profile}/.copilot" -mindepth 1 -maxdepth 1 \
    -name '.dotfiles-skill-sync.*' -print -quit | grep -q .; then
    echo "Expected failed staging run to clean up its staging workspace." >&2
    return 1
  fi
}

copilot_windows_check_exclusive_lock() {
  local windows_profile
  local external_dir
  local output

  windows_profile="$(validation_workspace copilot-windows-lock-held)"
  mkdir -p "${windows_profile}/.copilot/.dotfiles-skill-sync.lock"
  if output="$(
    env -u USERPROFILE \
      DOTFILES_COPILOT_WINDOWS_PROFILE="${windows_profile}" \
      helpers/copilot_windows_skills.sh 2>&1
  )"; then
    echo "Expected active per-profile lock to block concurrent Windows skill sync." >&2
    return 1
  fi
  if ! printf '%s\n' "${output}" | grep -Fq "another Windows Copilot skill sync is already in progress"; then
    echo "Expected active lock diagnostic; got: ${output}" >&2
    return 1
  fi
  if [ ! -d "${windows_profile}/.copilot/.dotfiles-skill-sync.lock" ] ||
    [ -e "${windows_profile}/.copilot/skills" ]; then
    echo "Expected blocked sync to preserve existing lock and avoid mutating skills." >&2
    return 1
  fi

  windows_profile="$(validation_workspace copilot-windows-lock-symlink)"
  external_dir="$(validation_workspace copilot-windows-lock-external)"
  mkdir -p "${windows_profile}/.copilot"
  ln -s "${external_dir}" "${windows_profile}/.copilot/.dotfiles-skill-sync.lock"
  if output="$(
    env -u USERPROFILE \
      DOTFILES_COPILOT_WINDOWS_PROFILE="${windows_profile}" \
      helpers/copilot_windows_skills.sh 2>&1
  )"; then
    echo "Expected symlinked per-profile lock path to be refused." >&2
    return 1
  fi
  if ! printf '%s\n' "${output}" | grep -Fq "refusing to use a symlinked Windows Copilot sync lock"; then
    echo "Expected symlinked lock diagnostic; got: ${output}" >&2
    return 1
  fi
  if [ ! -L "${windows_profile}/.copilot/.dotfiles-skill-sync.lock" ]; then
    echo "Expected symlinked lock path to remain untouched." >&2
    return 1
  fi
}

check_copilot_windows_skills_sync() {
  status "Checking WSL copilot_windows skills mirror"
  copilot_windows_check_host_scoping || return 1
  copilot_windows_check_sync_upgrade_and_orphans || return 1
  copilot_windows_check_profile_resolution || return 1
  copilot_windows_check_refusals || return 1
  copilot_windows_check_exclusive_lock || return 1
  copilot_windows_check_cache_cleanup_failure || return 1
  copilot_windows_check_rollback_on_swap_failure || return 1
}

check_copilot_setup_links_agents() {
  status "Checking Copilot setup links managed agents"
  local tmp_home
  local tmp_bin
  local source_file="${BASE_DIR}/home_files/.copilot/agents/code-implementer.agent.md"
  local target_file

  tmp_home="$(validation_workspace copilot-agents-home)"
  tmp_bin="$(validation_workspace copilot-agents-bin)"
  target_file="${tmp_home}/.copilot/agents/code-implementer.agent.md"
  mkdir -p "${tmp_home}/.copilot/agents"
  printf '%s\n' 'personal agent' > "${tmp_home}/.copilot/agents/personal.agent.md"

  cat > "${tmp_bin}/copilot" <<'SH'
#!/usr/bin/env bash
case "$1" in
  --version) printf '%s\n' 'GitHub Copilot CLI 1.0.60' ;;
  *) printf '%s\n' "$*" ;;
esac
SH
  chmod +x "${tmp_bin}/copilot"

  if ! env -u COPILOT_HOME \
    HOME="${tmp_home}" \
    VOLTA_HOME="${tmp_home}/.volta" \
    PATH="${tmp_bin}:${PATH}" \
    DOTFILES_COPILOT_IMPECCABLE=0 \
    helpers/copilot_setup.sh >/dev/null 2>&1; then
    echo "Expected Copilot setup to link repository-managed agents." >&2
    rm -rf -- "${tmp_home}" "${tmp_bin}"
    return 1
  fi

  if [ ! -L "${target_file}" ] || [ "$(readlink "${target_file}")" != "${source_file}" ]; then
    echo "Expected Copilot agent symlink to point to ${source_file}." >&2
    rm -rf -- "${tmp_home}" "${tmp_bin}"
    return 1
  fi

  if [ ! -f "${tmp_home}/.copilot/agents/personal.agent.md" ]; then
    echo "Copilot setup removed an unrelated personal agent." >&2
    rm -rf -- "${tmp_home}" "${tmp_bin}"
    return 1
  fi

  rm -rf -- "${tmp_home}" "${tmp_bin}"
}

check_copilot_setup_installs_default_plugin() {
  status "Checking Copilot setup installs default plugin"
  local tmp_home
  local tmp_bin
  local operation_log
  local output
  local install_count

  tmp_home="$(validation_workspace copilot-plugin-home)"
  tmp_bin="$(validation_workspace copilot-plugin-bin)"
  operation_log="${tmp_home}/.copilot/plugin-operations.log"
  mkdir -p "${tmp_home}/.copilot"

  cat > "${tmp_bin}/copilot" <<'SH'
#!/usr/bin/env bash
set -euo pipefail

state="${HOME}/.copilot/impeccable-installed"
operation_log="${HOME}/.copilot/plugin-operations.log"

case "${1:-}" in
  --version)
    printf '%s\n' 'GitHub Copilot CLI 1.0.60'
    ;;
  plugin)
    case "${2:-}" in
      list)
        printf '%s\n' "$*" >> "${operation_log}"
        printf '%s\n' 'Installed plugins:'
        if [ -e "${state}" ]; then
          printf '%s\n' '  impeccable (v4.1.1)'
        fi
        ;;
      install)
        printf '%s\n' "$*" >> "${operation_log}"
        touch "${state}"
        ;;
      *)
        exit 2
        ;;
    esac
    ;;
  *)
    exit 2
    ;;
esac
SH
  chmod +x "${tmp_bin}/copilot"

  if ! output="$(
    env -u COPILOT_HOME -u DOTFILES_COPILOT_IMPECCABLE \
    HOME="${tmp_home}" \
    VOLTA_HOME="${tmp_home}/.volta" \
    PATH="${tmp_bin}:${PATH}" \
    helpers/copilot_setup.sh 2>&1
  )"; then
    echo "${output}" >&2
    return 1
  fi

  if ! grep -Fxq 'plugin install pbakaus/impeccable' "${operation_log}"; then
    echo "Expected Copilot setup to install Impeccable: ${output}" >&2
    return 1
  fi

  if ! output="$(
    env -u COPILOT_HOME -u DOTFILES_COPILOT_IMPECCABLE \
    HOME="${tmp_home}" \
    VOLTA_HOME="${tmp_home}/.volta" \
    PATH="${tmp_bin}:${PATH}" \
    helpers/copilot_setup.sh 2>&1
  )"; then
    echo "${output}" >&2
    return 1
  fi

  install_count="$(grep -Fc 'plugin install pbakaus/impeccable' "${operation_log}")"
  if [ "${install_count}" -ne 1 ]; then
    echo "Expected repeated Copilot setup not to reinstall Impeccable: ${output}" >&2
    return 1
  fi

  rm -f "${tmp_home}/.copilot/impeccable-installed"
  : > "${operation_log}"
  if ! output="$(
    env -u COPILOT_HOME \
    HOME="${tmp_home}" \
    VOLTA_HOME="${tmp_home}/.volta" \
    PATH="${tmp_bin}:${PATH}" \
    DOTFILES_COPILOT_IMPECCABLE=0 \
    helpers/copilot_setup.sh 2>&1
  )"; then
    echo "${output}" >&2
    return 1
  fi
  if [ -s "${operation_log}" ]; then
    echo "Expected Impeccable opt-out not to invoke any plugin command: ${output}" >&2
    return 1
  fi
  if ! printf '%s\n' "${output}" |
    grep -Fq "Skipping Impeccable plugin setup because DOTFILES_COPILOT_IMPECCABLE=0."; then
    echo "Expected Impeccable opt-out to report a clear skip: ${output}" >&2
    return 1
  fi
}

check_copilot_wrapper_supports_experimental_opt_out() {
  status "Checking Copilot wrapper supports experimental opt-out"
  local tmp_home
  local fake_bin
  local output
  local resolved
  local volta_bin
  local shim_path

  tmp_home="$(validation_workspace copilot-wrapper)"
  fake_bin="${tmp_home}/.local/bin"
  volta_bin="${tmp_home}/.volta/bin"
  mkdir -p "${tmp_home}/bin" "${fake_bin}" "${volta_bin}"
  ln -s "${BASE_DIR}/home_files/bin/copilot" "${tmp_home}/bin/copilot"

  cat > "${fake_bin}/copilot" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*"
SH
  chmod +x "${fake_bin}/copilot"

  cat > "${volta_bin}/copilot" <<'SH'
#!/usr/bin/env bash
printf 'volta-copilot\n%s\n' "${PATH}"
SH
  chmod +x "${volta_bin}/copilot"

  resolved="$(HOME="${tmp_home}" VOLTA_HOME="${tmp_home}/.volta" PATH="/usr/bin:/bin" bash -c 'source "$1"; command -v copilot' _ "${BASE_DIR}/home_files/.path")"
  if [ "${resolved}" != "${tmp_home}/bin/copilot" ]; then
    echo "Expected ~/bin/copilot to precede ~/.local/bin/copilot; resolved: ${resolved}" >&2
    rm -rf "${tmp_home}"
    return 1
  fi

  output="$(HOME="${tmp_home}" VOLTA_HOME="${tmp_home}/.volta" PATH="${tmp_home}/bin:${fake_bin}:/usr/bin:/bin" "${tmp_home}/bin/copilot" status)"
  if [ "${output}" != "status" ]; then
    echo "Expected Copilot wrapper to rely on settings for experimental mode; got: ${output}" >&2
    rm -rf "${tmp_home}"
    return 1
  fi

  output="$(HOME="${tmp_home}" VOLTA_HOME="${tmp_home}/.volta" PATH="${tmp_home}/bin:${fake_bin}:/usr/bin:/bin" "${tmp_home}/bin/copilot" --no-experimental status)"
  if [ "${output}" != "--no-experimental status" ]; then
    echo "Expected Copilot wrapper to preserve --no-experimental opt-out; got: ${output}" >&2
    rm -rf "${tmp_home}"
    return 1
  fi

  output="$(HOME="${tmp_home}" VOLTA_HOME="${tmp_home}/.volta" PATH="${tmp_home}/bin:${fake_bin}:/usr/bin:/bin" DOTFILES_COPILOT_EXPERIMENTAL=0 "${tmp_home}/bin/copilot" status)"
  if [ "${output}" != "--no-experimental status" ]; then
    echo "Expected DOTFILES_COPILOT_EXPERIMENTAL=0 to pass --no-experimental; got: ${output}" >&2
    rm -rf "${tmp_home}"
    return 1
  fi

  output="$(HOME="${tmp_home}" VOLTA_HOME="${tmp_home}/.volta" PATH="${tmp_home}/bin:${fake_bin}:/usr/bin:/bin" DOTFILES_COPILOT_EXPERIMENTAL=0 "${tmp_home}/bin/copilot" --experimental status)"
  if [ "${output}" != "--experimental status" ]; then
    echo "Expected explicit --experimental to override DOTFILES_COPILOT_EXPERIMENTAL=0; got: ${output}" >&2
    rm -rf "${tmp_home}"
    return 1
  fi

  rm -rf "${fake_bin}"
  output="$(HOME="${tmp_home}" VOLTA_HOME="${tmp_home}/.volta" PATH="${tmp_home}/bin:/usr/bin:/bin" "${tmp_home}/bin/copilot")"
  if [ "$(printf '%s\n' "${output}" | head -1)" != "volta-copilot" ]; then
    echo "Expected the Volta-only Copilot shim to run; got: ${output}" >&2
    return 1
  fi
  shim_path="$(printf '%s\n' "${output}" | sed -n '2p')"
  case ":${shim_path}:" in
    *":${volta_bin}:"*) ;;
    *)
      echo "Expected Volta's Copilot shim to be present in PATH; got: ${output}" >&2
      return 1
      ;;
  esac
  case "${shim_path}" in
    *":${volta_bin}") ;;
    *)
      echo "Expected Volta's Copilot shim to be appended to PATH; got: ${output}" >&2
      return 1
      ;;
  esac

  rm -rf "${tmp_home}"
}

check_tmux_setup_repairs_broken_tpm_link() {
  status "Checking tmux setup repairs broken TPM links"
  local tmp_home
  local tmp_bin
  local linked_tpm

  tmp_home="$(validation_workspace tmux-setup-home)"
  tmp_bin="$(validation_workspace tmux-setup-bin)"
  mkdir -p \
    "${tmp_home}/.tmux/plugins" \
    "${tmp_home}/.tmux/plugins/tmux-resurrect" \
    "${tmp_home}/.tmux/plugins/tmux-continuum"
  ln -s "${tmp_home}/missing-tpm" "${tmp_home}/.tmux/plugins/tpm"

  cat > "${tmp_bin}/tmux" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = "-V" ]; then
  echo "tmux 3.4"
fi
SH
  chmod +x "${tmp_bin}/tmux"

  if ! HOME="${tmp_home}" PATH="${tmp_bin}:/usr/bin:/bin" helpers/tmux_setup.sh >/dev/null; then
    rm -rf "${tmp_home}" "${tmp_bin}"
    return 1
  fi

  linked_tpm=$(readlink "${tmp_home}/.tmux/plugins/tpm")
  if [ "${linked_tpm}" != "${BASE_DIR}/tpm" ] || [ ! -x "${tmp_home}/.tmux/plugins/tpm/bin/install_plugins" ]; then
    echo "Expected broken TPM link to be repaired with the managed checkout." >&2
    rm -rf "${tmp_home}" "${tmp_bin}"
    return 1
  fi

  if [ "$("${VALIDATE_PYTHON}" -c 'import os, stat, sys; print(oct(stat.S_IMODE(os.stat(sys.argv[1]).st_mode)))' "${tmp_home}/.tmux/resurrect")" != "0o700" ]; then
    echo "Expected tmux-resurrect storage to use mode 0700." >&2
    rm -rf "${tmp_home}" "${tmp_bin}"
    return 1
  fi

  rm -rf "${tmp_home}" "${tmp_bin}"
}

check_mosh_tmux_session() {
  status "Checking managed Mosh tmux chooser"
  local tmp_bin
  local tmux_log
  local output

  tmp_bin="$(validation_workspace mosh-tmux-bin)"
  tmux_log="${tmp_bin}/tmux.log"
  cat > "${tmp_bin}/tmux" <<'SH'
#!/usr/bin/env bash
set -euo pipefail

case "${1:-}" in
  list-sessions)
    printf '%s\n' alpha beta
    ;;
  new-session)
    printf '%s\n' "$*" > "${TMUX_TEST_LOG}"
    ;;
  *)
    echo "Unexpected tmux command: $*" >&2
    exit 2
    ;;
esac
SH
  cat > "${tmp_bin}/sleep" <<'SH'
#!/usr/bin/env bash
exit 0
SH
  cat > "${tmp_bin}/stty" <<'SH'
#!/usr/bin/env bash
printf '%s\n' '24 80'
SH
  chmod +x "${tmp_bin}/tmux" "${tmp_bin}/sleep" "${tmp_bin}/stty"

  : > "${tmux_log}"
  output="$(
    printf '%s\n' 2 |
    PATH="${tmp_bin}:/usr/bin:/bin" \
    TMUX_TEST_LOG="${tmux_log}" \
      home_files/bin/mosh-tmux-session 2>&1
  )"
  case "${output}" in
    *"Tmux: 1=alpha 2=beta "*)
      ;;
    *)
      echo "Expected Mosh chooser to list existing sessions; got: ${output}" >&2
      rm -rf "${tmp_bin}"
      return 1
      ;;
  esac
  if [ "$(cat "${tmux_log}")" != "new-session -A -s beta" ]; then
    echo "Expected selection 2 to attach session beta." >&2
    rm -rf "${tmp_bin}"
    return 1
  fi

  : > "${tmux_log}"
  output="$(
    printf '%s\n' ipad |
    PATH="${tmp_bin}:/usr/bin:/bin" \
    TMUX_TEST_LOG="${tmux_log}" \
      home_files/bin/mosh-tmux-session 2>&1
  )"
  if [ "$(cat "${tmux_log}")" != "new-session -A -s ipad" ]; then
    echo "Expected a valid name to create or attach that session; got: ${output}" >&2
    rm -rf "${tmp_bin}"
    return 1
  fi

  : > "${tmux_log}"
  printf '\n' |
    PATH="${tmp_bin}:/usr/bin:/bin" \
    TMUX_TEST_LOG="${tmux_log}" \
      home_files/bin/mosh-tmux-session >/dev/null 2>&1
  if [ -s "${tmux_log}" ]; then
    echo "Expected a blank chooser response to leave a plain shell." >&2
    rm -rf "${tmp_bin}"
    return 1
  fi

  if grep -q '\.local/bin/mosh-tmux-session' home_files/.bashrc; then
    echo "Bash startup must not execute an unmanaged Mosh helper." >&2
    rm -rf "${tmp_bin}"
    return 1
  fi
  if ! grep -q '"$HOME/bin/mosh-tmux-session"' home_files/.bashrc; then
    echo "Bash startup does not reference the managed Mosh helper." >&2
    rm -rf "${tmp_bin}"
    return 1
  fi

  rm -rf "${tmp_bin}"
}

check_claude_setup_merges_safe_defaults() {
  status "Checking Claude setup merges safe defaults"
  local tmp_home
  local tmp_bin
  local output
  local external_settings

  tmp_home="$(validation_workspace claude-settings-home)"
  tmp_bin="$(validation_workspace claude-settings-bin)"
  mkdir -p "${tmp_home}/.claude"

  cat > "${tmp_bin}/claude" <<'SH'
#!/usr/bin/env bash
case "$1" in
  --version) printf '%s\n' '2.1.170' ;;
  *) exit 0 ;;
esac
SH
  chmod +x "${tmp_bin}/claude"

  cat > "${tmp_home}/.claude/settings.json" <<'JSON'
{
  "enabledPlugins": {
    "existing-plugin@example-marketplace": true
  },
  "extraKnownMarketplaces": {
    "example-marketplace": {
      "source": {
        "source": "github",
        "repo": "example/plugins"
      }
    }
  },
  "model": "sonnet",
  "permissions": {
    "allow": [
      "Bash(git:*)"
    ],
    "defaultMode": "acceptEdits"
  },
  "skipAutoPermissionPrompt": false,
  "theme": "light"
}
JSON

  if ! output="$(
    HOME="${tmp_home}" \
    PATH="${tmp_bin}:${PATH}" \
    helpers/claude_setup.sh 2>&1
  )"; then
    echo "${output}" >&2
    rm -rf "${tmp_home}" "${tmp_bin}"
    return 1
  fi

  if ! "${VALIDATE_PYTHON}" \
    - \
    "${BASE_DIR}/home_files/.claude/settings.json" \
    "${tmp_home}/.claude/settings.json" \
    "${BASE_DIR}/helpers/claude_setup.sh" <<'PY'
import json
import re
import sys

source_path, target_path, helper_path = sys.argv[1:4]

with open(source_path, "r", encoding="utf-8") as source_file:
    source = json.load(source_file)
with open(target_path, "r", encoding="utf-8") as target_file:
    target = json.load(target_file)
with open(helper_path, "r", encoding="utf-8") as helper_file:
    helper_text = helper_file.read()

status_command = source.get("statusLine", {}).get("command")
if not isinstance(status_command, str) or not re.fullmatch(
    r"bunx -y ccstatusline@\d+\.\d+\.\d+", status_command
):
    raise SystemExit("expected Claude statusLine.command to pin an exact ccstatusline semver")

help_match = re.search(
    r"print_bunx_help\(\)\s*\{.*?<<'HELP'\n(.*?)\nHELP",
    helper_text,
    re.DOTALL,
)
if help_match is None:
    raise SystemExit("expected Claude setup to define its bunx guidance")
command_match = re.search(
    r"^\s*(bunx -y ccstatusline@\S+)\s*$",
    help_match.group(1),
    re.MULTILINE,
)
if command_match is None or command_match.group(1) != status_command:
    raise SystemExit("expected Claude setup bunx guidance to match the pinned status-line command")

if target.get("enabledPlugins") != {"existing-plugin@example-marketplace": True}:
    raise SystemExit("expected existing enabledPlugins to be preserved")
if target.get("extraKnownMarketplaces", {}).get("example-marketplace", {}).get("source", {}).get("repo") != "example/plugins":
    raise SystemExit("expected existing extraKnownMarketplaces to be preserved")
if target.get("model") != "sonnet":
    raise SystemExit("expected existing model to be preserved")
if target.get("theme") != "light":
    raise SystemExit("expected existing theme to be preserved")
if target.get("skipAutoPermissionPrompt") is not False:
    raise SystemExit("expected existing skipAutoPermissionPrompt to be preserved")

permissions = target.get("permissions", {})
if permissions.get("allow") != ["Bash(git:*)"]:
    raise SystemExit("expected existing permissions.allow to be preserved")
if permissions.get("defaultMode") != "acceptEdits":
    raise SystemExit("expected existing permissions.defaultMode to be preserved")
for rule in source["permissions"]["deny"]:
    if rule not in permissions.get("deny", []):
        raise SystemExit(f"expected missing deny rule to be merged: {rule}")

for key, value in source["env"].items():
    if target.get("env", {}).get(key) != value:
        raise SystemExit(f"expected missing env key to be merged: {key}")
for key in ("cleanupPeriodDays", "effortLevel", "autoCompactEnabled", "useAutoModeDuringPlan", "statusLine"):
    if target.get(key) != source.get(key):
        raise SystemExit(f"expected missing default to be merged: {key}")
PY
  then
    rm -rf "${tmp_home}" "${tmp_bin}"
    return 1
  fi

  external_settings="${tmp_home}/user-managed-settings.json"
  printf '%s\n' '{"model":"user-managed"}' > "${external_settings}"
  rm "${tmp_home}/.claude/settings.json"
  ln -s "${external_settings}" "${tmp_home}/.claude/settings.json"
  if ! output="$(
    HOME="${tmp_home}" \
    PATH="${tmp_bin}:${PATH}" \
    helpers/claude_setup.sh 2>&1
  )"; then
    echo "${output}" >&2
    rm -rf "${tmp_home}" "${tmp_bin}"
    return 1
  fi
  if [ ! -L "${tmp_home}/.claude/settings.json" ] ||
    [ "$(readlink "${tmp_home}/.claude/settings.json")" != "${external_settings}" ]; then
    echo "Expected Claude setup to preserve the user-managed settings symlink." >&2
    echo "${output}" >&2
    rm -rf "${tmp_home}" "${tmp_bin}"
    return 1
  fi
  if [ "$(cat "${external_settings}")" != '{"model":"user-managed"}' ]; then
    echo "Expected Claude setup not to overwrite the user-managed settings source." >&2
    rm -rf "${tmp_home}" "${tmp_bin}"
    return 1
  fi

  rm -rf "${tmp_home}" "${tmp_bin}"
}
