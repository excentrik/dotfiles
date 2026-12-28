#!/usr/bin/env bash

# Sourced by helpers/validate.sh; definitions only.
# Depends on lifecycle.sh, fixtures.sh, and the production extension helpers.

check_extensions_disabled_requires_explicit_host() {
  status "Checking disabled extensions require an explicit core host"
  local tmp_home
  local explicit_home
  local output

  tmp_home="$(validation_workspace extension-home)"
  explicit_home="$(validation_workspace extension-explicit-home)"
  if output="$(
    HOME="${tmp_home}" \
    DOTFILES_EXTENSIONS=0 \
    ./install --dry-run --exit-on-failure 2>&1
  )"; then
    echo "Expected disabled extensions to require an explicit core host." >&2
    echo "${output}" >&2
    rm -rf "${tmp_home}"
    return 1
  fi
  if ! printf '%s\n' "${output}" | grep -Fq "explicit core host"; then
    echo "Expected an explicit-core-host error, got: ${output}" >&2
    rm -rf "${tmp_home}"
    return 1
  fi
  if ! HOME="${explicit_home}" DOTFILES_EXTENSIONS=0 ./install unix --dry-run --exit-on-failure >/dev/null 2>&1; then
    echo "Expected explicit core host installation to work with extensions disabled." >&2
    rm -rf "${tmp_home}" "${explicit_home}"
    return 1
  fi

  rm -rf "${tmp_home}" "${explicit_home}"
}

check_extensions_disabled_validator_dispatch() {
  status "Checking disabled extensions suppress validator and dispatch discovery"
  local root
  local detector_marker
  local validator_marker
  local dispatch_log
  local output
  local disabled_ids

  root="$(extension_disabled_fixture_new disabled-dispatch)"
  extension_fixture_add \
    "${root}" \
    synthetic \
    synthetic-host \
    unix \
    "printf '%s\n' detector-ran > '${root}/detector-marker'
printf '%s\n' synthetic-host"
  detector_marker="${root}/detector-marker"
  validator_marker="${root}/validator-marker"
  dispatch_log="${root}/dispatch.log"
  printf '%s\n' \
    '#!/usr/bin/env bash' \
    "printf '%s\n' validator-ran > '${validator_marker}'" \
    > "${root}/extensions/synthetic/validate.sh"
  chmod +x "${root}/extensions/synthetic/validate.sh"
  printf '%s\n' '- synthetic-role: ~' \
    > "${root}/extensions/synthetic/meta/hosts/synthetic-host.yaml"
  printf '%s\n' '- shell: []' \
    > "${root}/extensions/synthetic/meta/roles/synthetic-role.yaml"
  mkdir -p "${root}/extensions/synthetic/meta/host-addons"
  printf '%s\n' '- synthetic-host-addon: ~' \
    > "${root}/extensions/synthetic/meta/host-addons/unix.yaml"
  printf '%s\n' '- shell: []' \
    > "${root}/extensions/synthetic/meta/roles/synthetic-host-addon.yaml"
  extension_fixture_commit "${root}"

  cat > "${root}/dotbot/bin/dotbot" <<'SH'
#!/usr/bin/env bash
set -euo pipefail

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
printf '%s\n' "${config}" >> "${SYNTHETIC_DISPATCH_LOG:?}"
SH
  chmod +x "${root}/dotbot/bin/dotbot"

  disabled_ids="$(
    cd "${root}"
    DOTFILES_EXTENSIONS=0 \
    BASE_DIR="${root}" \
      bash -c '
        source "${BASE_DIR}/helpers/extensions.sh"
        source "${BASE_DIR}/helpers/hosts.sh"
        extensions_initialize
        printf "%s\n" "${#EXTENSION_IDS[@]}"
      '
  )"
  [ "${disabled_ids}" = "0" ] ||
    {
      echo "Disabled extension initialization discovered synthetic extensions." >&2
      rm -rf "${root}"
      return 1
    }

  if ! extension_fixture_run_validators "${root}" 0; then
    echo "Disabled extension validation dispatch failed." >&2
    rm -rf "${root}"
    return 1
  fi
  if [ -e "${validator_marker}" ]; then
    echo "Disabled extension validation executed a synthetic validator." >&2
    rm -rf "${root}"
    return 1
  fi
  if extension_fixture_detect "${root}" normal 0 >/dev/null 2>&1; then
    echo "Disabled extension detection unexpectedly claimed a synthetic host." >&2
    rm -rf "${root}"
    return 1
  fi
  if [ -e "${detector_marker}" ]; then
    echo "Disabled extension detection executed a synthetic detector." >&2
    rm -rf "${root}"
    return 1
  fi

  output="$(
    cd "${root}"
    SYNTHETIC_DISPATCH_LOG="${dispatch_log}" \
    DOTFILES_EXTENSIONS=0 \
    PATH="${root}/bin:${PATH}" \
    HOME="${root}/disabled-home" \
    OSTYPE=linux-gnu \
      ./install unix --dry-run --exit-on-failure 2>&1
  )" || {
    echo "Disabled extension core dispatch failed: ${output}" >&2
    rm -rf "${root}"
    return 1
  }
  if printf '%s\n' "${output}" | grep -Fq synthetic ||
    grep -Fq synthetic "${dispatch_log}"; then
    echo "Disabled extension dispatch referenced synthetic roles or addons." >&2
    echo "${output}" >&2
    rm -rf "${root}"
    return 1
  fi

  if ! extension_fixture_run_validators "${root}" 1; then
    echo "Enabled extension validation dispatch failed." >&2
    rm -rf "${root}"
    return 1
  fi
  [ -f "${validator_marker}" ] ||
    {
      echo "Enabled extension validation did not execute the synthetic validator." >&2
      rm -rf "${root}"
      return 1
    }
  output="$(extension_fixture_detect "${root}" normal 1)" || {
    echo "Enabled extension detection failed." >&2
    rm -rf "${root}"
    return 1
  }
  [ "${output}" = "synthetic-host" ] && [ -f "${detector_marker}" ] ||
    {
      echo "Enabled extension detection did not execute the synthetic detector." >&2
      rm -rf "${root}"
      return 1
    }

  output="$(
    cd "${root}"
    : > "${dispatch_log}"
    SYNTHETIC_DISPATCH_LOG="${dispatch_log}" \
    DOTFILES_EXTENSIONS=1 \
    PATH="${root}/bin:${PATH}" \
    HOME="${root}/enabled-home" \
    OSTYPE=linux-gnu \
      ./install --dry-run --exit-on-failure 2>&1
  )" || {
    echo "Enabled extension host dispatch failed: ${output}" >&2
    rm -rf "${root}"
    return 1
  }
  printf '%s\n' "${output}" | grep -Fq "Configured synthetic-role" || {
    echo "Enabled extension dispatch did not select the synthetic role." >&2
    echo "${output}" >&2
    rm -rf "${root}"
    return 1
  }

  output="$(
    cd "${root}"
    : > "${dispatch_log}"
    SYNTHETIC_DISPATCH_LOG="${dispatch_log}" \
    DOTFILES_EXTENSIONS=1 \
    PATH="${root}/bin:${PATH}" \
    HOME="${root}/enabled-core-home" \
    OSTYPE=linux-gnu \
      ./install unix --dry-run --exit-on-failure 2>&1
  )" || {
    echo "Enabled extension core dispatch failed: ${output}" >&2
    rm -rf "${root}"
    return 1
  }
  printf '%s\n' "${output}" | grep -Fq "Configured synthetic-host-addon" || {
    echo "Enabled extension dispatch did not select the synthetic addon." >&2
    echo "${output}" >&2
    rm -rf "${root}"
    return 1
  }
  grep -Fq "${root}/extensions/synthetic/meta/roles/synthetic-host-addon.yaml" \
    "${dispatch_log}" || {
    echo "Enabled extension dispatch did not reference the synthetic addon config." >&2
    rm -rf "${root}"
    return 1
  }

  rm -rf "${root}"
}


check_extension_validators() {
  status "Checking extension validator execution"
  local root
  local output
  local marker
  local extension_id

  root="$(extension_fixture_new validator-install-skip)"
  extension_fixture_add "${root}" validator "validator-host" unix
  marker="${root}/validator-ran"
  printf '%s\n' \
    '#!/usr/bin/env bash' \
    "printf '%s\n' ran > '${marker}'" \
    > "${root}/extensions/validator/validate.sh"
  chmod +x "${root}/extensions/validator/validate.sh"
  extension_fixture_commit "${root}"
  mkdir -p "${root}/install-home"
  if ! output="$(
    cd "${root}"
    HOME="${root}/install-home" \
    OSTYPE=linux-gnu \
      ./install validator-host --dry-run --exit-on-failure 2>&1
  )"; then
    echo "Expected ordinary install to succeed without running the validator: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  if [ -e "${marker}" ]; then
    echo "Ordinary install executed the extension validator." >&2
    rm -rf "${root}"
    return 1
  fi
  rm -rf "${root}"

  root="$(extension_fixture_new validator-stderr)"
  extension_fixture_add "${root}" validator "validator-host" unix
  printf '%s\n' \
    '#!/usr/bin/env bash' \
    "printf '%s\n' validator-diagnostic >&2" \
    > "${root}/extensions/validator/validate.sh"
  chmod +x "${root}/extensions/validator/validate.sh"
  extension_fixture_commit "${root}"
  if output="$(extension_fixture_run_validators "${root}" 2>&1)"; then
    echo "Expected validator stderr to fail repository validation." >&2
    rm -rf "${root}"
    return 1
  fi
  if ! printf '%s\n' "${output}" | grep -Fq "validator-diagnostic"; then
    echo "Expected validator stderr to remain visible, got: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  rm -rf "${root}"

  root="$(extension_fixture_new validator-order)"
  extension_fixture_add "${root}" zeta "zeta-host" unix
  extension_fixture_add "${root}" alpha "alpha-host" unix
  for extension_id in alpha zeta; do
    printf '%s\n' \
      '#!/usr/bin/env bash' \
      "printf '%s\n' '${extension_id}' >> \"\${DOTFILES_EXTENSION_ROOT}/../validator-order\"" \
      > "${root}/extensions/${extension_id}/validate.sh"
    chmod +x "${root}/extensions/${extension_id}/validate.sh"
  done
  extension_fixture_commit "${root}"
  if ! extension_fixture_run_validators "${root}" >/dev/null; then
    echo "Expected silent successful validators to pass." >&2
    rm -rf "${root}"
    return 1
  fi
  if [ "$(cat "${root}/extensions/validator-order")" != $'alpha\nzeta' ]; then
    echo "Expected validators to run in extension-ID order." >&2
    rm -rf "${root}"
    return 1
  fi
  rm -rf "${root}"
}

check_extension_role_dependency_graph() {
  status "Checking extension role dependency graph validation"
  local root
  local output

  root="$(extension_fixture_new role-dependency-graph)"
  extension_fixture_add "${root}" graph "graph-host" unix
  printf '%s\n' \
    '- depends: [missing-role]' \
    '- missing-parent: ~' \
    > "${root}/extensions/graph/meta/roles/missing-parent.yaml"
  printf '%s\n' \
    '- depends: [cycle-b]' \
    '- cycle-a: ~' \
    > "${root}/extensions/graph/meta/roles/cycle-a.yaml"
  printf '%s\n' \
    '- depends: [cycle-a]' \
    '- cycle-b: ~' \
    > "${root}/extensions/graph/meta/roles/cycle-b.yaml"
  extension_fixture_commit "${root}"

  if output="$(
    cd "${root}"
    VALIDATE_ROLE_GRAPH_ONLY=1 ./helpers/validate.sh --extensions 2>&1
  )"; then
    echo "Expected extension role dependency graph failures to reach validation; got: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  if ! printf '%s\n' "${output}" | grep -Fq "Role missing-role is not supported." ||
    ! printf '%s\n' "${output}" | grep -Fq "cyclic role dependency"; then
    echo "Expected missing and cyclic extension dependency errors, got: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  rm -rf "${root}"
}

check_extension_only_validates_repository_graph() {
  status "Checking extension-only validation covers the repository role graph"
  local root
  local output

  root="$(extension_fixture_new extension-only-repository-graph)"
  extension_fixture_add "${root}" graph "graph-host" unix
  printf '%s\n' \
    '- depends: [missing-role]' \
    '- graph-role: ~' \
    > "${root}/extensions/graph/meta/roles/graph-role.yaml"
  extension_fixture_commit "${root}"

  if output="$(
    cd "${root}"
    VALIDATE_SKIP_EXTENSION_GRAPH_REGRESSION=1 \
      ./helpers/validate.sh --extensions 2>&1
  )"; then
    echo "Expected extension-only validation to reject the repository graph." >&2
    echo "${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  if ! printf '%s\n' "${output}" | grep -Fq "Role missing-role is not supported."; then
    echo "Expected extension-only validation to report the repository graph error; got: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  rm -rf "${root}"
}

check_dormant_extension_directory() {
  status "Checking manifestless extension directories remain dormant"
  local root
  local output

  root="$(extension_fixture_new dormant-extension)"
  mkdir -p \
    "${root}/extensions/dormant/meta/hosts" \
    "${root}/extensions/dormant/helpers"
  printf '%s\n' '- dormant-role: ~' \
    > "${root}/extensions/dormant/meta/hosts/dormant-host.yaml"
  cat > "${root}/extensions/dormant/helpers/dormant-helper" <<'SH'
#!/usr/bin/env bash
printf '%s\n' dormant-helper-ran
SH
  chmod +x "${root}/extensions/dormant/helpers/dormant-helper"
  extension_fixture_commit "${root}"

  if ! output="$(extension_fixture_initialize "${root}" 2>&1)"; then
    echo "Expected a manifestless extension directory to remain dormant; got: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  if printf '%s\n' "${output}" | grep -Fq dormant-helper-ran; then
    echo "Expected dormant extension code not to execute." >&2
    rm -rf "${root}"
    return 1
  fi
  rm -rf "${root}"
}

check_repository_extension_validators() {
  status "Running repository extension validators"
  extensions_initialize || return 1
  extensions_run_validators
}

validation_snapshot_repository_paths() {
  local root="$1"
  local destination="$2"

  find -P "${root}" \
    \( -path "${root}/.git" -o -path "${root}/.git/*" \) -prune \
    -o -print | LC_ALL=C sort > "${destination}"
}

validation_assert_repository_unchanged() {
  local root="$1"
  local before="$2"
  local after="$3"
  local status_output

  validation_snapshot_repository_paths "${root}" "${after}"
  status_output="$(git -C "${root}" status --porcelain --untracked-files=all)"
  if ! cmp -s "${before}" "${after}" ||
    ! git -C "${root}" diff --quiet ||
    ! git -C "${root}" diff --cached --quiet ||
    [ -n "${status_output}" ]; then
    echo "Expected validation to leave repository paths and Git state unchanged." >&2
    printf '%s\n' "${status_output}" >&2
    return 1
  fi
}

check_extensions_foundation() {
  status "Checking extension discovery and host-selection foundation"
  local root
  local outside
  local output
  local detector_status

  root="$(extension_fixture_new malformed-id)"
  mkdir -p "${root}/extensions/bad.id"
  printf '%s\n' 'id=bad.id' 'hosts=bad-host' > "${root}/extensions/bad.id/extension.conf"
  check_extension_failure "${root}" "invalid extension directory id" || return 1

  root="$(extension_fixture_new no-primary-host)"
  mkdir -p "${root}/extensions/addons-only"
  printf '%s\n' 'id=addons-only' > "${root}/extensions/addons-only/extension.conf"
  extension_fixture_commit "${root}"
  if ! extension_fixture_initialize "${root}" >/dev/null; then
    echo "Expected an extension without primary hosts to validate." >&2
    rm -rf "${root}"
    return 1
  fi
  rm -rf "${root}"

  root="$(extension_fixture_new malformed-host)"
  extension_fixture_add "${root}" invalid-host "valid-host" unix
  printf '%s\n' 'id=invalid-host' 'hosts=bad/host' > "${root}/extensions/invalid-host/extension.conf"
  extension_fixture_commit "${root}"
  check_extension_failure "${root}" "malformed host list" || return 1

  root="$(extension_fixture_new duplicate-id)"
  extension_fixture_add "${root}" first "first-host" unix
  extension_fixture_add "${root}" second "second-host" unix
  printf '%s\n' 'id=first' 'hosts=second-host' > "${root}/extensions/second/extension.conf"
  extension_fixture_commit "${root}"
  check_extension_failure "${root}" "duplicate extension id" || return 1

  root="$(extension_fixture_new duplicate-host)"
  extension_fixture_add "${root}" first "shared-host" unix
  extension_fixture_add "${root}" second "shared-host" unix
  extension_fixture_commit "${root}"
  check_extension_failure "${root}" "duplicate primary host profile" || return 1

  root="$(extension_fixture_new duplicate-core-host)"
  extension_fixture_add "${root}" extension "unix" unix
  extension_fixture_commit "${root}"
  check_extension_failure "${root}" "duplicates core host profile" || return 1

  root="$(extension_fixture_new missing-family)"
  extension_fixture_add "${root}" missing "missing-family" unix
  rm -f "${root}/extensions/missing/meta/host-families/missing-family"
  extension_fixture_commit "${root}"
  check_extension_failure "${root}" "missing host family metadata" || return 1

  root="$(extension_fixture_new malformed-family)"
  extension_fixture_add "${root}" malformed "malformed-family" unix
  printf '%s\n' 'not a family' > "${root}/extensions/malformed/meta/host-families/malformed-family"
  extension_fixture_commit "${root}"
  check_extension_failure "${root}" "invalid host family" || return 1

  root="$(extension_fixture_new malformed-role)"
  extension_fixture_add "${root}" malformed "malformed-role" unix
  printf '%s\n' '- bad role: ~' > "${root}/extensions/malformed/meta/hosts/malformed-role.yaml"
  extension_fixture_commit "${root}"
  check_extension_failure "${root}" "invalid role" || return 1

  root="$(extension_fixture_new malformed-host-addon)"
  extension_fixture_add "${root}" malformed "malformed-host-addon" unix
  mkdir -p "${root}/extensions/malformed/meta/host-addons"
  printf '%s\n' '- bad.role: ~' > "${root}/extensions/malformed/meta/host-addons/unix.yaml"
  extension_fixture_commit "${root}"
  check_extension_failure "${root}" "invalid role" || return 1

  root="$(extension_fixture_new containment)"
  extension_fixture_add "${root}" escape "escape-host" unix $'printf "%s\\n" escape-host'
  outside="${root}/outside-detector"
  printf '%s\n' '#!/usr/bin/env bash' 'printf "%s\n" escape-host' > "${outside}"
  chmod +x "${outside}"
  rm -f "${root}/extensions/escape/detect-host"
  ln -s "${outside}" "${root}/extensions/escape/detect-host"
  extension_fixture_commit "${root}"
  check_extension_failure "${root}" "must be a regular contained file" || return 1

  root="$(extension_fixture_new validator-failure)"
  extension_fixture_add "${root}" validator "validator-failure-host" unix
  printf '%s\n' '#!/usr/bin/env bash' 'exit 7' > "${root}/extensions/validator/validate.sh"
  chmod +x "${root}/extensions/validator/validate.sh"
  extension_fixture_commit "${root}"
  check_extension_failure "${root}" "extension validator failed" \
    run-validators || return 1

  root="$(extension_fixture_new passive-containment)"
  extension_fixture_add "${root}" passive "passive-host" unix
  outside="${root}/outside-home-file"
  printf '%s\n' 'passive data' > "${outside}"
  mkdir -p "${root}/extensions/passive/home_files"
  ln -s "${outside}" "${root}/extensions/passive/home_files/escape"
  extension_fixture_commit "${root}"
  check_extension_failure "${root}" "home_files path escapes" || return 1

  root="$(extension_fixture_new untracked-active)"
  extension_fixture_add "${root}" untracked "untracked-host" unix
  extension_fixture_commit "${root}"
  mkdir -p "${root}/extensions/untracked/helpers"
  printf '%s\n' '#!/usr/bin/env bash' 'exit 0' > "${root}/extensions/untracked/helpers/untracked.sh"
  chmod +x "${root}/extensions/untracked/helpers/untracked.sh"
  check_extension_failure "${root}" "does not exactly match HEAD" || return 1

  root="$(extension_fixture_new validator-containment)"
  extension_fixture_add "${root}" validator "validator-host" unix
  outside="${root}/outside-validator"
  printf '%s\n' '#!/usr/bin/env bash' 'exit 0' > "${outside}"
  chmod +x "${outside}"
  ln -s "${outside}" "${root}/extensions/validator/validate.sh"
  extension_fixture_commit "${root}"
  check_extension_failure "${root}" "must be a regular contained file" || return 1

  root="$(extension_fixture_new detector-no-match)"
  extension_fixture_add "${root}" no-match "no-match-host" unix 'exit 0'
  extension_fixture_commit "${root}"
  if output="$(extension_fixture_detect "${root}" 2>&1)"; then
    detector_status=0
  else
    detector_status=$?
  fi
  if [ "${detector_status}" -ne 1 ] || [ -n "${output}" ]; then
    echo "Expected detector no-match to return 1 with no output; status=${detector_status}, output=${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  rm -rf "${root}"

  root="$(extension_fixture_new detector-failure)"
  extension_fixture_add "${root}" failure "failure-host" unix 'exit 7'
  extension_fixture_commit "${root}"
  check_extension_failure "${root}" "extension detector failed" detect || return 1

  root="$(extension_fixture_new detector-stderr)"
  extension_fixture_add "${root}" stderr "stderr-host" unix $'printf "%s\\n" noise >&2'
  extension_fixture_commit "${root}"
  check_extension_failure "${root}" "extension detector wrote to stderr" detect || return 1

  root="$(extension_fixture_new detector-malformed)"
  extension_fixture_add "${root}" malformed "malformed-host" unix 'printf "%s\n" bad.host'
  extension_fixture_commit "${root}"
  check_extension_failure "${root}" "invalid detector output" detect || return 1

  root="$(extension_fixture_new detector-multiple)"
  extension_fixture_add "${root}" multiple "multiple-host" unix $'printf "%s\\n" multiple-host other-host'
  extension_fixture_commit "${root}"
  check_extension_failure "${root}" "multiple claims" detect || return 1

  root="$(extension_fixture_new detector-claim)"
  extension_fixture_add "${root}" claim "claim-host" unix 'printf "%s\n" claim-host'
  extension_fixture_commit "${root}"
  output="$(extension_fixture_detect "${root}")" || {
    echo "Expected a valid detector claim, got: ${output}" >&2
    rm -rf "${root}"
    return 1
  }
  if [ "${output}" != "claim-host" ]; then
    echo "Expected detector to select claim-host, got: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  rm -rf "${root}"

  root="$(extension_fixture_new active-integrity)"
  extension_fixture_add "${root}" integrity "integrity-host" unix 'exit 0'
  extension_fixture_commit "${root}"
  mkdir -p "${root}/extensions/integrity/home_files"
  printf '%s\n' 'dirty passive data' > "${root}/extensions/integrity/home_files/local"
  if ! extension_fixture_initialize "${root}" >/dev/null; then
    echo "Expected dirty passive home_files content to remain allowed." >&2
    rm -rf "${root}"
    return 1
  fi
  printf '%s\n' '# changed' >> "${root}/extensions/integrity/detect-host"
  check_extension_failure "${root}" "does not exactly match HEAD" || return 1

  root="$(extension_fixture_new development-integrity)"
  extension_fixture_add "${root}" development "development-host" unix 'exit 0'
  extension_fixture_commit "${root}"
  printf '%s\n' '# staged change' >> "${root}/extensions/development/detect-host"
  if output="$(extension_fixture_initialize "${root}" development 2>&1)"; then
    echo "Expected unstaged active code to fail in development mode." >&2
    rm -rf "${root}"
    return 1
  fi
  if ! printf '%s\n' "${output}" | grep -Fq "not clean in the index"; then
    echo "Expected development-mode integrity failure, got: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  git -C "${root}" add extensions/development/detect-host
  if ! extension_fixture_initialize "${root}" development >/dev/null; then
    echo "Expected staged, index-matching active code in development mode to pass." >&2
    rm -rf "${root}"
    return 1
  fi
  rm -rf "${root}"
}

check_symlinked_checkout_containment() {
  status "Checking extension containment through a symlinked checkout"
  local root
  local checkout_link
  local output

  root="$(extension_fixture_new symlinked-checkout)"
  extension_fixture_add "${root}" extension "extension-host" unix
  extension_fixture_commit "${root}"
  checkout_link="$(validation_workspace symlinked-checkout-link)"
  rmdir "${checkout_link}"
  ln -s "${root}" "${checkout_link}"

  if ! output="$(
    cd "${checkout_link}"
    OSTYPE=linux-gnu ./install extension-host --dry-run --exit-on-failure 2>&1
  )"; then
    echo "Expected a symlinked checkout to accept contained extensions; got: ${output}" >&2
    rm -f "${checkout_link}"
    rm -rf "${root}"
    return 1
  fi
  rm -f "${checkout_link}"
  rm -rf "${root}"
}

check_core_only_mode() {
  status "Checking core-only validator dispatch"
  local output
  local root
  local marker
  local command_status

  command_status=0
  if output="$("${BASE_DIR}/helpers/validate.sh" --core-only --extensions 2>&1)"; then
    command_status=0
  else
    command_status=$?
  fi
  if [ "${command_status}" -ne 2 ] ||
    ! printf '%s\n' "${output}" |
      grep -Fq -- "--core-only cannot be combined with --extensions"; then
    echo "Expected --core-only with --extensions to exit 2 with the conflict message." >&2
    printf '%s\n' "${output}" >&2
    return 1
  fi

  root="$(extension_fixture_new core-only-mode)" || return 1
  extension_fixture_add "${root}" synthetic synthetic-host unix
  marker="${root}/validator-marker"
  printf '%s\n' \
    '#!/usr/bin/env bash' \
    ': "${CORE_ONLY_TEST_MARKER:?}"' \
    'printf "%s\n" validator-ran > "${CORE_ONLY_TEST_MARKER}"' \
    > "${root}/extensions/synthetic/validate.sh"
  chmod +x "${root}/extensions/synthetic/validate.sh"
  extension_fixture_commit "${root}"

  if ! output="$(
    cd "${root}" &&
      CORE_ONLY_TEST_MARKER="${marker}" \
      VALIDATE_CORE_ONLY_DISPATCH_PROBE=1 \
      ./helpers/validate.sh --core-only 2>&1
  )"; then
    echo "Core-only validator dispatch probe failed:" >&2
    printf '%s\n' "${output}" >&2
    return 1
  fi
  if [ -e "${marker}" ]; then
    echo "Core-only validation executed the synthetic extension validator." >&2
    return 1
  fi

  if ! output="$(
    cd "${root}" &&
      CORE_ONLY_TEST_MARKER="${marker}" \
      VALIDATE_CORE_ONLY_DISPATCH_PROBE=1 \
      ./helpers/validate.sh 2>&1
  )"; then
    echo "Normal validator dispatch probe failed:" >&2
    printf '%s\n' "${output}" >&2
    return 1
  fi
  if [ ! -f "${marker}" ]; then
    echo "Normal validation did not execute the synthetic extension validator." >&2
    return 1
  fi
}

check_extension_host_addon_order() {
  status "Checking deterministic core host addon ordering"
  local root
  local output

  root="$(extension_fixture_new host-addon-order)"
  extension_fixture_add "${root}" zeta "zeta-host" unix
  extension_fixture_add "${root}" alpha "alpha-host" unix
  mkdir -p \
    "${root}/extensions/zeta/meta/host-addons" \
    "${root}/extensions/alpha/meta/host-addons"
  printf '%s\n' '- zeta-role: ~' > "${root}/extensions/zeta/meta/host-addons/unix.yaml"
  printf '%s\n' '- alpha-role: ~' > "${root}/extensions/alpha/meta/host-addons/unix.yaml"
  printf '%s\n' '- zeta-role: ~' > "${root}/extensions/zeta/meta/roles/zeta-role.yaml"
  printf '%s\n' '- alpha-role: ~' > "${root}/extensions/alpha/meta/roles/alpha-role.yaml"
  extension_fixture_commit "${root}"

  if ! output="$(
    cd "${root}"
    BASE_DIR="${root}" bash -c '
      source "${BASE_DIR}/helpers/extensions.sh"
      source "${BASE_DIR}/helpers/hosts.sh"
      extensions_initialize
      extensions_resolve_host unix
      extensions_collect_host_roles unix
    '
  )"; then
    echo "Expected core host addon collection to succeed; got: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  if [ "${output}" != $'core\nalpha-role\nzeta-role' ]; then
    echo "Expected core host addons in extension-ID order; got: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  rm -rf "${root}"
}

check_extension_host_addon_install_order() {
  status "Checking host addon execution order and source roots"
  local root
  local output
  local expected

  root="$(extension_fixture_new host-addon-install)"
  extension_fixture_add "${root}" zeta "zeta-host" unix
  extension_fixture_add "${root}" alpha "alpha-host" unix
  printf '%s\n' '- core-role: ~' > "${root}/meta/hosts/unix.yaml"
  printf '%s\n' '- core-role: ~' > "${root}/meta/roles/core-role.yaml"
  mkdir -p \
    "${root}/extensions/zeta/meta/host-addons" \
    "${root}/extensions/alpha/meta/host-addons"
  printf '%s\n' '- zeta-role: ~' > "${root}/extensions/zeta/meta/host-addons/unix.yaml"
  printf '%s\n' '- alpha-role: ~' > "${root}/extensions/alpha/meta/host-addons/unix.yaml"
  printf '%s\n' '- zeta-role: ~' > "${root}/extensions/zeta/meta/roles/zeta-role.yaml"
  printf '%s\n' '- alpha-role: ~' > "${root}/extensions/alpha/meta/roles/alpha-role.yaml"
  extension_fixture_commit "${root}"

  output="$(
    cd "${root}"
    OSTYPE=linux-gnu ./install unix --dry-run --exit-on-failure |
      grep '^dotbot-base='
  )"
  expected="$(printf '%s\n' \
    "dotbot-base=${root} config=meta/base.yaml" \
    "dotbot-base=${root} config=${root}/meta/roles/core-role.yaml" \
    "dotbot-base=${root}/extensions/alpha config=${root}/extensions/alpha/meta/roles/alpha-role.yaml" \
    "dotbot-base=${root}/extensions/zeta config=${root}/extensions/zeta/meta/roles/zeta-role.yaml")"
  if [ "${output}" != "${expected}" ]; then
    echo "Expected host addons after the core profile in extension-ID order; got: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  rm -rf "${root}"
}

check_extension_cross_root_dependencies() {
  status "Checking cross-root role dependency resolution"
  local root
  local output

  root="$(extension_fixture_new cross-root-dependencies)"
  extension_fixture_add "${root}" extension "extension-host" unix
  printf '%s\n' '- depends: [core-child]' '- extension-parent: ~' \
    > "${root}/extensions/extension/meta/roles/extension-parent.yaml"
  printf '%s\n' '- core-child: ~' > "${root}/meta/roles/core-child.yaml"
  extension_fixture_commit "${root}"

  if ! output="$(
    cd "${root}"
    BASE_DIR="${root}" bash -c '
      source "${BASE_DIR}/helpers/extensions.sh"
      source "${BASE_DIR}/helpers/hosts.sh"
      source "${BASE_DIR}/helpers/role_dependencies.sh"
      extensions_initialize
      extensions_configure_role_dependencies
      role_deps_expand_roles extension-parent
      printf "%s\n" "${EXPANDED_ROLES[*]}"
    '
  )"; then
    echo "Expected cross-root dependency resolution to succeed; got: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  if [ "${output}" != "core-child extension-parent" ]; then
    echo "Expected core dependency before extension role; got: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  rm -rf "${root}"
}

check_extension_install_role_source_root() {
  status "Checking explicit install-role resolves extension roles"
  local root
  local output

  root="$(extension_fixture_new install-role-extension)"
  extension_fixture_add "${root}" extension "extension-host" unix
  printf '%s\n' '- extension-role: ~' > "${root}/extensions/extension/meta/roles/extension-host.yaml"
  printf '%s\n' '- extension-role: ~' > "${root}/extensions/extension/meta/roles/extension-role.yaml"
  extension_fixture_commit "${root}"

  if ! output="$(
    cd "${root}"
    OSTYPE=linux-gnu ./install-role extension-role --dry-run --exit-on-failure |
      grep '^dotbot-base='
  )"; then
    echo "Expected install-role to execute an extension role; got: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  if [ "${output}" != "dotbot-base=${root}/extensions/extension config=${root}/extensions/extension/meta/roles/extension-role.yaml" ]; then
    echo "Expected extension role Dotbot source root; got: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  rm -rf "${root}"
}

check_extension_argument_parsing() {
  status "Checking installer argument parsing"
  local root
  local output
  local expected

  root="$(extension_fixture_new argument-parsing)"
  printf '%s\n' '- extra-role: ~' > "${root}/meta/roles/extra-role.yaml"
  cat > "${root}/dotbot/bin/dotbot" <<'SH'
#!/usr/bin/env bash
printf 'call'
for argument in "$@"; do
  printf '|%s' "${argument}"
done
printf '\n'
SH
  chmod +x "${root}/dotbot/bin/dotbot"
  extension_fixture_commit "${root}"

  if ! output="$(
    cd "${root}"
    OSTYPE=linux-gnu ./install unix \
      --plugin custom-plugin \
      --except shell \
      --dry-run \
      extra-role \
      --exit-on-failure 2>&1 | grep '^call'
  )"; then
    echo "Expected install argument parsing to succeed; got: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  expected="$(printf '%s\n' \
    "call|-d|${root}|--plugin|dotbot-brew|--plugin|dotbot-apt|--plugin|dotbot-role-deps|-c|meta/base.yaml|--plugin|custom-plugin|--dry-run|--exit-on-failure|--except|shell|tap|brew|cask|brewfile|services" \
    "call|-d|${root}|--plugin|dotbot-brew|--plugin|dotbot-apt|--plugin|dotbot-role-deps|-c|${root}/meta/roles/core.yaml|--plugin|custom-plugin|--dry-run|--exit-on-failure|--except|shell|tap|brew|cask|brewfile|services" \
    "call|-d|${root}|--plugin|dotbot-brew|--plugin|dotbot-apt|--plugin|dotbot-role-deps|-c|${root}/meta/roles/extra-role.yaml|--plugin|custom-plugin|--dry-run|--exit-on-failure|--except|shell|tap|brew|cask|brewfile|services")"
  if [ "${output}" != "${expected}" ]; then
    echo "Expected one copy of each Dotbot argument and role; got: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi

  if ! output="$(
    cd "${root}"
    OSTYPE=linux-gnu ./install-role core \
      --plugin custom-plugin \
      --except shell \
      --dry-run \
      --exit-on-failure 2>&1 | grep '^call'
  )"; then
    echo "Expected install-role argument parsing to succeed; got: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  expected="call|--plugin|dotbot-brew|--plugin|dotbot-apt|--plugin|dotbot-role-deps|-d|${root}|-c|${root}/meta/roles/core.yaml|--verbose|--plugin|custom-plugin|--dry-run|--exit-on-failure|--except|shell|tap|brew|cask|brewfile|services"
  if [ "${output}" != "${expected}" ]; then
    echo "Expected install-role to parse arguments once; got: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  rm -rf "${root}"
}

check_extension_family_contract() {
  status "Checking extension host family vocabulary"
  local root
  local family
  local output

  if ! output="$(
    BASE_DIR="${BASE_DIR}" bash -c '
      set -u
      source "${BASE_DIR}/helpers/extensions.sh"
      source "${BASE_DIR}/helpers/hosts.sh"
      unset EXTENSION_SELECTED_FAMILY
      extensions_host_directive_exclusions
      missing_status=$?
      extensions_host_directive_exclusions invalid-family
      invalid_status=$?
      printf "statuses=%s,%s\n" "${missing_status}" "${invalid_status}"
      [ "${missing_status}" -ne 0 ] && [ "${invalid_status}" -ne 0 ]
    ' _ "${BASE_DIR}" 2>&1
  )"; then
    echo "Expected missing and invalid host family arguments to return clear failures: ${output}" >&2
    return 1
  fi
  if ! printf '%s\n' "${output}" |
    grep -Fq "extensions_host_directive_exclusions requires exactly one host family argument"; then
    echo "Expected a clear missing host family argument error, got: ${output}" >&2
    return 1
  fi
  if ! printf '%s\n' "${output}" |
    grep -Fq "unsupported host family: 'invalid-family'"; then
    echo "Expected a clear invalid host family error, got: ${output}" >&2
    return 1
  fi
  if ! printf '%s\n' "${output}" | grep -Fq "statuses=1,1"; then
    echo "Expected both host family argument failures to return nonzero: ${output}" >&2
    return 1
  fi

  for family in typo-family linux; do
    root="$(extension_fixture_new "unknown-family-${family}")"
    if [ "${family}" = "linux" ]; then
      printf '%s\n' "${family}" > "${root}/meta/host-families/${family}"
    fi
    extension_fixture_add "${root}" extension "extension-host" "${family}"
    extension_fixture_commit "${root}"
    check_extension_failure "${root}" "unsupported host family"
  done

  for family in osx unix wsl docker; do
    root="$(extension_fixture_new "family-exclusions-${family}")"
    extension_fixture_add "${root}" extension "extension-host" "${family}"
    cat > "${root}/dotbot/bin/dotbot" <<'SH'
#!/usr/bin/env bash
printf 'call'
for argument in "$@"; do
  printf '|%s' "${argument}"
done
printf '\n'
SH
    chmod +x "${root}/dotbot/bin/dotbot"
    extension_fixture_commit "${root}"
    if ! output="$(
      cd "${root}"
      OSTYPE=linux-gnu ./install extension-host --dry-run --exit-on-failure 2>&1 |
        grep '^call'
    )"; then
      echo "Expected ${family} extension host installation to succeed; got: ${output}" >&2
      rm -rf "${root}"
      return 1
    fi
    case "${family}" in
      osx)
        if ! printf '%s\n' "${output}" | grep -Fq '|--except|apt'; then
          echo "Expected osx extension host to exclude apt; got: ${output}" >&2
          rm -rf "${root}"
          return 1
        fi
        if printf '%s\n' "${output}" | grep -Fq '|--except|tap|'; then
          echo "Expected osx extension host not to exclude Homebrew directives; got: ${output}" >&2
          rm -rf "${root}"
          return 1
        fi
        ;;
      unix|wsl|docker)
        if ! printf '%s\n' "${output}" | grep -Fq '|--except|tap|brew|cask|brewfile|services'; then
          echo "Expected unix extension host to exclude Homebrew directives; got: ${output}" >&2
          rm -rf "${root}"
          return 1
        fi
        if printf '%s\n' "${output}" | grep -Fq '|--except|apt'; then
          echo "Expected unix extension host not to exclude apt; got: ${output}" >&2
          rm -rf "${root}"
          return 1
        fi
        ;;
    esac
    rm -rf "${root}"
  done
}

check_host_profile_parser_contract() {
  status "Checking constrained host profile parsing"
  local root
  local output
  local form
  local body
  local case_index

  for form in primary addon; do
    case_index=0
    for body in '- extension-addon' '- extension-addon:' '- extension-addon: value' '- extension-addon: ~#comment' '- [extension-addon]'; do
      root="$(extension_fixture_new "malformed-host-${form}-${case_index}")"
      case_index=$((case_index + 1))
      extension_fixture_add "${root}" extension "extension-host" unix
      if [ "${form}" = "primary" ]; then
        printf '%s\n' "${body}" > "${root}/extensions/extension/meta/hosts/extension-host.yaml"
        extension_fixture_commit "${root}"
        if output="$(
          cd "${root}"
          OSTYPE=linux-gnu ./install extension-host --dry-run --exit-on-failure 2>&1
        )"; then
          echo "Expected malformed primary host entry to fail; got: ${output}" >&2
          rm -rf "${root}"
          return 1
        fi
      else
        mkdir -p "${root}/extensions/extension/meta/host-addons"
        printf '%s\n' "${body}" > "${root}/extensions/extension/meta/host-addons/unix.yaml"
        extension_fixture_commit "${root}"
        if output="$(
          cd "${root}"
          OSTYPE=linux-gnu ./install unix --dry-run --exit-on-failure 2>&1
        )"; then
          echo "Expected malformed host addon entry to fail; got: ${output}" >&2
          rm -rf "${root}"
          return 1
        fi
      fi
      if ! printf '%s\n' "${output}" | grep -Fq "malformed host profile entry"; then
        echo "Expected malformed host profile entry error, got: ${output}" >&2
        rm -rf "${root}"
        return 1
      fi
      if printf '%s\n' "${output}" | grep -Fq "dotbot-base="; then
        echo "Malformed ${form} entry was accepted after Dotbot execution." >&2
        rm -rf "${root}"
        return 1
      fi
      rm -rf "${root}"
    done
  done

  root="$(extension_fixture_new valid-host-profile-comments)"
  extension_fixture_add "${root}" extension "extension-host" unix
  printf '%s\n' '' '  # ordinary comment' '- extension-addon: ~' \
    > "${root}/extensions/extension/meta/hosts/extension-host.yaml"
  mkdir -p "${root}/extensions/extension/meta/host-addons"
  printf '%s\n' '' '# another comment' '- addon-role: ~' \
    > "${root}/extensions/extension/meta/host-addons/unix.yaml"
  printf '%s\n' '- addon-role: ~' \
    > "${root}/extensions/extension/meta/roles/addon-role.yaml"
  extension_fixture_commit "${root}"
  if ! output="$(
    cd "${root}"
    OSTYPE=linux-gnu ./install extension-host --dry-run --exit-on-failure 2>&1
  )"; then
    echo "Expected comments and blank lines in host metadata to pass; got: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  rm -rf "${root}"
}

check_extension_producer_failure_propagation() {
  status "Checking extension producer failure propagation"
  local root
  local output

  root="$(extension_fixture_new host-role-producer-failure)"
  cat >> "${root}/helpers/hosts.sh" <<'SH'
extensions_collect_host_roles() {
  printf '%s\n' core
  return 7
}
SH
  if output="$(
    cd "${root}"
    OSTYPE=linux-gnu ./install unix --dry-run --exit-on-failure 2>&1
  )"; then
    echo "Expected host role collection failure to stop install; got: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  if ! printf '%s\n' "${output}" | grep -Fq "host role collection failed"; then
    echo "Expected host role collection failure to be reported; got: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  if printf '%s\n' "${output}" | grep -Fq "dotbot-base="; then
    echo "Host role producer partial output reached Dotbot." >&2
    rm -rf "${root}"
    return 1
  fi
  rm -rf "${root}"

  root="$(extension_fixture_new host-directive-producer-failure)"
  cat >> "${root}/helpers/hosts.sh" <<'SH'
extensions_host_directive_exclusions() {
  printf '%s\n' tap
  return 7
}
SH
  if output="$(
    cd "${root}"
    OSTYPE=linux-gnu ./install unix --dry-run --exit-on-failure 2>&1
  )"; then
    echo "Expected host directive exclusion failure to stop install; got: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  if ! printf '%s\n' "${output}" |
    grep -Fq "host directive exclusion collection failed"; then
    echo "Expected host directive exclusion failure to be reported; got: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  if printf '%s\n' "${output}" | grep -Fq "dotbot-base="; then
    echo "Host directive exclusion producer partial output reached Dotbot." >&2
    rm -rf "${root}"
    return 1
  fi
  rm -rf "${root}"

  root="$(extension_fixture_new install-role-host-directive-producer-failure)"
  cat >> "${root}/helpers/hosts.sh" <<'SH'
extensions_host_directive_exclusions() {
  printf '%s\n' tap
  return 7
}
SH
  if output="$(
    cd "${root}"
    OSTYPE=linux-gnu ./install-role core --dry-run --exit-on-failure 2>&1
  )"; then
    echo "Expected install-role host directive exclusion failure to stop install; got: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  if ! printf '%s\n' "${output}" |
    grep -Fq "host directive exclusion collection failed"; then
    echo "Expected install-role host directive exclusion failure to be reported; got: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  if printf '%s\n' "${output}" | grep -Fq "dotbot-base="; then
    echo "Install-role host directive exclusion producer partial output reached Dotbot." >&2
    rm -rf "${root}"
    return 1
  fi
  rm -rf "${root}"

  root="$(extension_fixture_new install-addon-producer-failure)"
  extension_fixture_add "${root}" extension "extension-host" unix
  mkdir -p "${root}/extensions/extension/meta/role-addons"
  printf '%s\n' '- shell: []' \
    > "${root}/extensions/extension/meta/role-addons/extension-addon.yaml"
  extension_fixture_commit "${root}"
  cat >> "${root}/helpers/extensions.sh" <<SH
extensions_resolve_role_addons() {
  printf '%s\n' "\${BASE_DIR}/extensions/extension/meta/role-addons/extension-addon.yaml"
  return 7
}
SH
  if output="$(
    cd "${root}"
    OSTYPE=linux-gnu ./install extension-host --dry-run --exit-on-failure 2>&1
  )"; then
    echo "Expected install addon resolution failure; got: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  if ! printf '%s\n' "${output}" | grep -Fq "role addon resolution failed"; then
    echo "Expected install addon resolution failure to be reported; got: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  if printf '%s\n' "${output}" | grep -Fq "dotbot-base="; then
    echo "Install addon producer partial output reached Dotbot." >&2
    rm -rf "${root}"
    return 1
  fi
  rm -rf "${root}"

  root="$(extension_fixture_new install-role-addon-producer-failure)"
  extension_fixture_add "${root}" extension "extension-host" unix
  mkdir -p "${root}/extensions/extension/meta/role-addons"
  printf '%s\n' '- shell: []' \
    > "${root}/extensions/extension/meta/role-addons/core.yaml"
  extension_fixture_commit "${root}"
  cat >> "${root}/helpers/extensions.sh" <<SH
extensions_resolve_role_addons() {
  printf '%s\n' "\${BASE_DIR}/extensions/extension/meta/role-addons/core.yaml"
  return 7
}
SH
  if output="$(
    cd "${root}"
    OSTYPE=linux-gnu ./install-role core --dry-run --exit-on-failure 2>&1
  )"; then
    echo "Expected install-role addon resolution failure; got: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  if ! printf '%s\n' "${output}" | grep -Fq "role addon resolution failed"; then
    echo "Expected install-role addon resolution failure to be reported; got: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  if printf '%s\n' "${output}" | grep -Fq "dotbot-base="; then
    echo "Install-role addon producer partial output reached Dotbot." >&2
    rm -rf "${root}"
    return 1
  fi
  rm -rf "${root}"

  root="$(extension_fixture_new role-config-resolution-failure)"
  extension_fixture_add "${root}" extension "extension-host" unix
  extension_fixture_commit "${root}"
  cat >> "${root}/helpers/extensions.sh" <<'SH'
extensions_resolve_role_config() {
  return 7
}
SH
  if output="$(
    cd "${root}"
    OSTYPE=linux-gnu ./install extension-host --dry-run --exit-on-failure 2>&1
  )"; then
    echo "Expected role config resolution failure; got: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  if ! printf '%s\n' "${output}" |
    grep -Fq "error: role config resolution failed for 'extension-addon'."; then
    echo "Expected stable role config resolution failure; got: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  if printf '%s\n' "${output}" | grep -Fq "dotbot-base="; then
    echo "Role config resolution failure reached Dotbot." >&2
    rm -rf "${root}"
    return 1
  fi
  rm -rf "${root}"

  root="$(extension_fixture_new role-config-root-partial-execution)"
  extension_fixture_add "${root}" extension "extension-host" unix
  extension_fixture_commit "${root}"
  cat >> "${root}/helpers/extensions.sh" <<'SH'
extensions_role_config_root() {
  return 7
}
SH
  if output="$(
    cd "${root}"
    OSTYPE=linux-gnu ./install extension-host --dry-run --exit-on-failure 2>&1
  )"; then
    echo "Expected role config root resolution failure; got: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  if ! printf '%s\n' "${output}" |
    grep -Fq "error: role config root resolution failed for 'extension-addon'."; then
    echo "Expected stable role config root resolution failure; got: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  if printf '%s\n' "${output}" | grep -Fq "dotbot-base="; then
    echo "Role config root failure reached Dotbot." >&2
    rm -rf "${root}"
    return 1
  fi
  rm -rf "${root}"

  root="$(extension_fixture_new role-addon-root-partial-execution)"
  extension_fixture_add "${root}" extension "extension-host" unix
  mkdir -p "${root}/extensions/extension/meta/role-addons"
  printf '%s\n' '- shell: []' \
    > "${root}/extensions/extension/meta/role-addons/extension-addon.yaml"
  extension_fixture_commit "${root}"
  cat >> "${root}/helpers/extensions.sh" <<'SH'
extensions_role_addon_root() {
  return 7
}
SH
  if output="$(
    cd "${root}"
    OSTYPE=linux-gnu ./install extension-host --dry-run --exit-on-failure 2>&1
  )"; then
    echo "Expected role addon root resolution failure; got: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  if ! printf '%s\n' "${output}" |
    grep -Fq "error: role addon root resolution failed for 'extension-addon'."; then
    echo "Expected stable role addon root resolution failure; got: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  if printf '%s\n' "${output}" | grep -Fq "dotbot-base="; then
    echo "Role addon root failure reached Dotbot." >&2
    rm -rf "${root}"
    return 1
  fi
  rm -rf "${root}"
}

check_extension_path_containment() {
  status "Checking extension path containment"

  if ! extensions_path_is_within "/root/extension" "/root/extension"; then
    echo "Expected an extension root to contain itself." >&2
    return 1
  fi
  if ! extensions_path_is_within "/root/extension/file" "/root/extension"; then
    echo "Expected an extension descendant to remain contained." >&2
    return 1
  fi
  if extensions_path_is_within "/root/extension-escape" "/root/extension"; then
    echo "Expected an extension sibling path to be rejected." >&2
    return 1
  fi
}

check_extension_detector_ownership() {
  status "Checking extension detector host ownership"
  local root
  local output

  root="$(extension_fixture_new detector-cross-claim)"
  extension_fixture_add "${root}" alpha "alpha-host" unix \
    'printf "%s\n" beta-host'
  extension_fixture_add "${root}" beta "beta-host" unix
  extension_fixture_commit "${root}"
  if output="$(extension_fixture_detect "${root}" 2>&1)"; then
    echo "Expected a cross-extension detector claim to fail; got: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  if ! printf '%s\n' "${output}" | grep -Fq "detector claimed a host owned by another extension"; then
    echo "Expected a detector ownership error, got: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  rm -rf "${root}"
}

check_extension_dangling_symlink_rejection() {
  status "Checking deterministic dangling symlink rejection"
  local root
  local fake_bin
  local branch
  local command
  local output

  root="$(extension_fixture_new dangling-passive-symlink)"
  extension_fixture_add "${root}" extension "extension-host" unix
  mkdir -p "${root}/extensions/extension/home_files"
  printf '%s\n' valid > "${root}/extensions/extension/home_files/target"
  ln -s target "${root}/extensions/extension/home_files/valid-link"
  ln -s missing "${root}/extensions/extension/home_files/dangling-link"
  extension_fixture_commit "${root}"

  for branch in realpath readlink python; do
    fake_bin="${root}/fake-bin-${branch}"
    mkdir -p "${fake_bin}"
    for command in dirname find git sort; do
      ln -s "$(command -v "${command}")" "${fake_bin}/${command}"
    done
    case "${branch}" in
      realpath)
        ln -s "$(command -v realpath)" "${fake_bin}/realpath"
        ;;
      readlink)
        ln -s "$(command -v readlink)" "${fake_bin}/readlink"
        ;;
      python)
        ln -s "$(command -v python3)" "${fake_bin}/python3"
        ;;
    esac
    if output="$(
      cd "${root}"
      PATH="${fake_bin}" BASE_DIR="${root}" /bin/bash -c '
        source "${BASE_DIR}/helpers/extensions.sh"
        source "${BASE_DIR}/helpers/hosts.sh"
        extensions_initialize
      ' 2>&1
    )"; then
      echo "Expected ${branch} canonicalization to reject dangling symlink: ${output}" >&2
      rm -rf "${root}"
      return 1
    fi
    if ! printf '%s\n' "${output}" | grep -Fq "unresolved path"; then
      echo "Expected ${branch} dangling symlink failure to report an unresolved path: ${output}" >&2
      rm -rf "${root}"
      return 1
    fi
    rm -rf "${fake_bin}"
  done

  rm "${root}/extensions/extension/home_files/dangling-link"
  if ! extension_fixture_initialize "${root}" >/dev/null 2>&1; then
    echo "Expected valid passive home_files symlink to remain accepted." >&2
    rm -rf "${root}"
    return 1
  fi
  rm -rf "${root}"
}

check_extension_role_addon_order() {
  status "Checking deterministic role addon ordering after base roles"
  local root
  local output
  local expected

  root="$(extension_fixture_new role-addon-order)"
  extension_fixture_add "${root}" zeta "zeta-host" unix
  extension_fixture_add "${root}" alpha "alpha-host" unix
  printf '%s\n' '- base-role: ~' > "${root}/meta/roles/base-role.yaml"
  mkdir -p \
    "${root}/extensions/zeta/meta/role-addons" \
    "${root}/extensions/alpha/meta/role-addons"
  printf '%s\n' '- shell: []' > "${root}/extensions/zeta/meta/role-addons/base-role.yaml"
  printf '%s\n' '- shell: []' > "${root}/extensions/alpha/meta/role-addons/base-role.yaml"
  extension_fixture_commit "${root}"

  if ! output="$(
    cd "${root}"
    OSTYPE=linux-gnu ./install-role base-role --dry-run --exit-on-failure |
      grep '^dotbot-base='
  )"; then
    echo "Expected role addons to execute after the base role; got: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  expected="$(printf '%s\n' \
    "dotbot-base=${root} config=${root}/meta/roles/base-role.yaml" \
    "dotbot-base=${root}/extensions/alpha config=${root}/extensions/alpha/meta/role-addons/base-role.yaml" \
    "dotbot-base=${root}/extensions/zeta config=${root}/extensions/zeta/meta/role-addons/base-role.yaml")"
  if [ "${output}" != "${expected}" ]; then
    echo "Expected base role followed by extension-ID ordered addons; got: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  rm -rf "${root}"
}

check_extension_duplicate_role_rejection() {
  status "Checking duplicate role rejection before execution"
  local root
  local output

  root="$(extension_fixture_new duplicate-role)"
  extension_fixture_add "${root}" alpha "alpha-host" unix
  extension_fixture_add "${root}" beta "beta-host" unix
  printf '%s\n' '- shared-role: ~' > "${root}/extensions/alpha/meta/roles/shared-role.yaml"
  printf '%s\n' '- shared-role: ~' > "${root}/extensions/beta/meta/roles/shared-role.yaml"
  printf '%s\n' '- shared-role: ~' > "${root}/meta/hosts/unix.yaml"
  extension_fixture_commit "${root}"

  if output="$(
    cd "${root}"
    OSTYPE=linux-gnu ./install unix --dry-run --exit-on-failure 2>&1
  )"; then
    echo "Expected duplicate roles to fail before execution; got: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  if ! printf '%s\n' "${output}" | grep -Fq "duplicate role name"; then
    echo "Expected duplicate-role error, got: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  if printf '%s\n' "${output}" | grep -Fq "dotbot-base="; then
    echo "Duplicate role rejection occurred after Dotbot execution." >&2
    rm -rf "${root}"
    return 1
  fi
  rm -rf "${root}"
}

check_extension_addon_dependency_rejection() {
  status "Checking addon dependency rejection before execution"
  local root
  local output
  local form
  local addon_body

  for form in block inline quoted; do
    root="$(extension_fixture_new "addon-dependency-${form}")"
    extension_fixture_add "${root}" extension "extension-host" unix
    printf '%s\n' '- base-role: ~' > "${root}/meta/roles/base-role.yaml"
    mkdir -p "${root}/extensions/extension/meta/role-addons"
    case "${form}" in
      block)
        addon_body="$(printf '%s\n' '- depends:' '    - prerequisite')"
        ;;
      inline)
        addon_body='- {depends: [prerequisite]}'
        ;;
      quoted)
        addon_body='- "depends": [prerequisite]'
        ;;
    esac
    printf '%s\n' "${addon_body}" \
      > "${root}/extensions/extension/meta/role-addons/base-role.yaml"
    extension_fixture_commit "${root}"

    if output="$(
      cd "${root}"
      OSTYPE=linux-gnu ./install-role base-role --dry-run --exit-on-failure 2>&1
    )"; then
      echo "Expected ${form} addon dependencies to fail before execution; got: ${output}" >&2
      rm -rf "${root}"
      return 1
    fi
    if ! printf '%s\n' "${output}" | grep -Fq "role addon may not declare dependencies"; then
      echo "Expected ${form} addon dependency error, got: ${output}" >&2
      rm -rf "${root}"
      return 1
    fi
    if printf '%s\n' "${output}" | grep -Fq "dotbot-base="; then
      echo "${form} addon dependency rejection occurred after Dotbot execution." >&2
      rm -rf "${root}"
      return 1
    fi
    rm -rf "${root}"
  done

  root="$(extension_fixture_new addon-dependency-prose)"
  extension_fixture_add "${root}" extension "extension-host" unix
  printf '%s\n' '- base-role: ~' > "${root}/meta/roles/base-role.yaml"
  mkdir -p "${root}/extensions/extension/meta/role-addons"
  printf '%s\n' '- shell: "echo depends: ordinary prose" # depends: comment' \
    > "${root}/extensions/extension/meta/role-addons/base-role.yaml"
  extension_fixture_commit "${root}"
  if output="$(
    cd "${root}"
    OSTYPE=linux-gnu ./install-role base-role --dry-run --exit-on-failure 2>&1
  )"; then
    :
  else
    echo "Expected ordinary prose and comments to remain allowed; got: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  if printf '%s\n' "${output}" | grep -Fq "role addon may not declare dependencies"; then
    echo "Ordinary prose or comments were treated as addon dependencies." >&2
    rm -rf "${root}"
    return 1
  fi
  rm -rf "${root}"
}

check_python_fallback_for_role_addons() {
  status "Checking Python 3 fallback for role addon validation"
  local root
  local fake_bin
  local real_python
  local command
  local output
  local python2

  root="$(extension_fixture_new python-fallback)"
  extension_fixture_add "${root}" extension "extension-host" unix
  printf '%s\n' '- base-role: ~' > "${root}/meta/roles/base-role.yaml"
  mkdir -p "${root}/extensions/extension/meta/role-addons"
  printf '%s\n' '- shell: []' \
    > "${root}/extensions/extension/meta/role-addons/base-role.yaml"
  extension_fixture_commit "${root}"

  fake_bin="${root}/python-only-bin"
  mkdir -p "${fake_bin}"
  real_python="$(command -v python3)"
  for command in dirname find git realpath sort; do
    ln -s "$(command -v "${command}")" "${fake_bin}/${command}"
  done
  cat > "${fake_bin}/python" <<SH
#!/bin/sh
exec "${real_python}" "\$@"
SH
  chmod +x "${fake_bin}/python"

  if ! output="$(
    cd "${root}"
    PATH="${fake_bin}" BASE_DIR="${root}" /bin/bash -c '
      source "${BASE_DIR}/helpers/extensions.sh"
      source "${BASE_DIR}/helpers/hosts.sh"
      extensions_initialize
    ' 2>&1
  )"; then
    echo "Expected role addon validation to use Python 3 from python; got: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  rm -rf "${root}"

  root="$(extension_fixture_new python2-rejected)"
  python2="${root}/python2"
  printf '%s\n' '#!/bin/sh' 'printf 2' > "${python2}"
  chmod +x "${python2}"
  if output="$(
    PYTHON2="${python2}" /bin/bash -c '
      source helpers/python_resolver.sh
      dotfiles_python_candidates() {
        printf "%s\n" "${PYTHON2}"
      }
      dotfiles_find_python3
    ' 2>&1
  )"; then
    echo "Expected Python 2 to be rejected by interpreter resolution." >&2
    echo "${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  if ! printf '%s\n' "${output}" | grep -Fq "Python 2 interpreter rejected"; then
    echo "Expected explicit Python 2 rejection, got: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  rm -rf "${root}"

  root="$(extension_fixture_new python-missing)"
  if output="$(
    /bin/bash -c '
      source helpers/python_resolver.sh
      dotfiles_python_candidates() {
        :
      }
      dotfiles_find_python3
    ' 2>&1
  )"; then
    echo "Expected missing Python 3 to fail interpreter resolution." >&2
    echo "${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  if ! printf '%s\n' "${output}" | grep -Fq "no Python 3 interpreter available"; then
    echo "Expected clear missing Python 3 error, got: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  rm -rf "${root}"
}

check_python_resolver_portability() {
  status "Checking portable Python 3 resolution"
  local root
  local fake_bin
  local real_python
  local output
  local expected

  root="$(validation_workspace python-resolver)"
  fake_bin="${root}/bin"
  mkdir -p "${fake_bin}"
  real_python="$(command -v python3)"

  cat > "${fake_bin}/python3" <<'SH'
#!/bin/sh
printf '2'
SH
  chmod +x "${fake_bin}/python3"
  if output="$(
    PATH="${fake_bin}" \
    /bin/bash -c '
      source "'"${BASE_DIR}"'/helpers/python_resolver.sh"
      dotfiles_find_python3
    ' 2>&1
  )"; then
    echo "Python 2 must not fall through to an interpreter outside PATH." >&2
    echo "${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  if ! printf '%s\n' "${output}" | grep -Fq "Python 2 interpreter rejected"; then
    echo "Expected a clear Python 2 rejection, got: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi

  cat > "${fake_bin}/python" <<SH
#!/bin/sh
exec "${real_python}" "\$@"
SH
  chmod +x "${fake_bin}/python"
  expected="${fake_bin}/python"
  output="$(
    PATH="${fake_bin}" \
    /bin/bash -c '
      source "'"${BASE_DIR}"'/helpers/python_resolver.sh"
      dotfiles_find_python3
    '
  )"
  if [ "${output}" != "${expected}" ]; then
    echo "Expected Python 3 python fallback after rejecting python3, got: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi

  cat > "${fake_bin}/python3" <<SH
#!/bin/sh
exec "${real_python}" "\$@"
SH
  chmod +x "${fake_bin}/python3"
  rm -f "${fake_bin}/python"
  ln -s python3 "${fake_bin}/python"

  expected="${fake_bin}/python3"
  output="$(
    PATH="${fake_bin}" \
    /bin/bash -c '
      source "'"${BASE_DIR}"'/helpers/python_resolver.sh"
      dotfiles_python_candidates
    '
  )"
  if [ "${output}" != "${expected}"$'\n'"${fake_bin}/python" ]; then
    echo "Expected one PATH candidate per command in priority order, got: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi

  output="$(
    PATH="${fake_bin}" \
    /bin/bash -c '
      source "'"${BASE_DIR}"'/helpers/python_resolver.sh"
      dotfiles_find_python3
    '
  )"
  if [ "${output}" != "${expected}" ]; then
    echo "Expected python3 to win over python, got: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi

  rm -rf "${root}"
}

check_extension_host_env_defaults_and_override() {
  status "Checking extension host environment defaults and overrides"
  local root
  local output
  local expected

  root="$(extension_fixture_new host-env)"
  extension_fixture_add "${root}" extension "extension-host" unix
  mkdir -p "${root}/extensions/extension/meta/host-env"
  printf '%s\n' 'DOTFILES_BOOTSTRAP=1' \
    > "${root}/extensions/extension/meta/host-env/extension-host.env"
  extension_fixture_commit "${root}"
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
printf 'bootstrap=%s config=%s\n' "${DOTFILES_BOOTSTRAP:-unset}" "${config}"
SH
  chmod +x "${root}/dotbot/bin/dotbot"

  output="$(
    cd "${root}"
    env -u DOTFILES_BOOTSTRAP ./install extension-host --dry-run --exit-on-failure |
      grep '^bootstrap='
  )"
  expected="$(printf '%s\n' \
    "bootstrap=1 config=meta/base.yaml" \
    "bootstrap=1 config=${root}/extensions/extension/meta/roles/extension-addon.yaml")"
  if [ "${output}" != "${expected}" ]; then
    echo "Expected host env default to reach Dotbot; got: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi

  output="$(
    cd "${root}"
    DOTFILES_BOOTSTRAP=0 ./install extension-host --dry-run --exit-on-failure |
      grep '^bootstrap='
  )"
  expected="$(printf '%s\n' \
    "bootstrap=0 config=meta/base.yaml" \
    "bootstrap=0 config=${root}/extensions/extension/meta/roles/extension-addon.yaml")"
  if [ "${output}" != "${expected}" ]; then
    echo "Expected caller host env override to be preserved; got: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  rm -rf "${root}"

  root="$(extension_fixture_new host-env-invalid-name)"
  extension_fixture_add "${root}" extension "extension-host" unix
  mkdir -p "${root}/extensions/extension/meta/host-env"
  printf '%s\n' 'DOTFILES_BAD-NAME=1' \
    > "${root}/extensions/extension/meta/host-env/extension-host.env"
  extension_fixture_commit "${root}"
  check_extension_failure "${root}" "invalid host environment name" || return 1

  root="$(extension_fixture_new host-env-invalid-value)"
  extension_fixture_add "${root}" extension "extension-host" unix
  mkdir -p "${root}/extensions/extension/meta/host-env"
  printf '%s\n' 'DOTFILES_BOOTSTRAP=$(command)' \
    > "${root}/extensions/extension/meta/host-env/extension-host.env"
  extension_fixture_commit "${root}"
  check_extension_failure "${root}" "invalid host environment value" || return 1

  root="$(extension_fixture_new host-env-core-order)"
  extension_fixture_add "${root}" zeta "zeta-host" unix
  extension_fixture_add "${root}" alpha "alpha-host" unix
  printf '%s\n' '- core: ~' > "${root}/meta/hosts/unix.yaml"
  printf '%s\n' '- core: ~' > "${root}/meta/roles/core.yaml"
  mkdir -p \
    "${root}/extensions/alpha/meta/host-env" \
    "${root}/extensions/zeta/meta/host-env"
  printf '%s\n' 'DOTFILES_BOOTSTRAP=alpha' \
    > "${root}/extensions/alpha/meta/host-env/unix.env"
  printf '%s\n' \
    'DOTFILES_BOOTSTRAP=zeta' \
    'DOTFILES_PYTHON=zeta' \
    > "${root}/extensions/zeta/meta/host-env/unix.env"
  extension_fixture_commit "${root}"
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
printf 'env-probe=%s,%s config=%s\n' \
  "${DOTFILES_BOOTSTRAP:-unset}" \
  "${DOTFILES_PYTHON:-unset}" \
  "${config}"
SH
  chmod +x "${root}/dotbot/bin/dotbot"

  output="$(
    cd "${root}"
    env -u DOTFILES_BOOTSTRAP -u DOTFILES_PYTHON \
      OSTYPE=linux-gnu \
      ./install unix --dry-run --exit-on-failure |
      grep '^env-probe='
  )"
  expected="$(printf '%s\n' \
    "env-probe=alpha,zeta config=meta/base.yaml" \
    "env-probe=alpha,zeta config=${root}/meta/roles/core.yaml")"
  if [ "${output}" != "${expected}" ]; then
    echo "Expected core host environment defaults in extension-ID order; got: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi

  output="$(
    cd "${root}"
    env -u DOTFILES_PYTHON \
      DOTFILES_BOOTSTRAP=caller \
      OSTYPE=linux-gnu \
      ./install unix --dry-run --exit-on-failure |
      grep '^env-probe='
  )"
  expected="$(printf '%s\n' \
    "env-probe=caller,zeta config=meta/base.yaml" \
    "env-probe=caller,zeta config=${root}/meta/roles/core.yaml")"
  if [ "${output}" != "${expected}" ]; then
    echo "Expected explicit caller environment values to win; got: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  rm -rf "${root}"

  root="$(extension_fixture_new host-env-detector)"
  extension_fixture_add "${root}" extension "extension-host" unix \
    'printf "%s\n" extension-host'
  mkdir -p "${root}/extensions/extension/meta/host-env"
  printf '%s\n' 'DOTFILES_BOOTSTRAP=detected' \
    > "${root}/extensions/extension/meta/host-env/extension-host.env"
  extension_fixture_commit "${root}"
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
printf 'detected-env=%s config=%s\n' "${DOTFILES_BOOTSTRAP:-unset}" "${config}"
SH
  chmod +x "${root}/dotbot/bin/dotbot"
  output="$(
    cd "${root}"
    env -u DOTFILES_BOOTSTRAP \
      OSTYPE=linux-gnu \
      ./install --dry-run --exit-on-failure |
      grep '^detected-env='
  )"
  expected="$(printf '%s\n' \
    "detected-env=detected config=meta/base.yaml" \
    "detected-env=detected config=${root}/extensions/extension/meta/roles/extension-addon.yaml")"
  if [ "${output}" != "${expected}" ]; then
    echo "Expected detector-selected host environment defaults to apply; got: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  rm -rf "${root}"
}

check_prompt_host_override() {
  status "Checking sanitized Bash prompt host override"
  local prompt_root
  local output
  local expected_host

  prompt_root="$(validation_workspace prompt-host)"
  expected_host="$(hostname -s 2>/dev/null || hostname)"
  expected_host="${expected_host%%.*}"

  output="$(
    cd "${prompt_root}"
    printf 'cd /\nsource %q\nexit\n' "${BASE_DIR}/home_files/.bash_prompt" |
      HOME="${prompt_root}" TERM=dumb USER=prompt-user \
      DOTFILES_PROMPT_HOST="safe-host-token" \
      bash --noprofile --norc -i 2>&1
  )"
  if ! printf '%s\n' "${output}" | grep -Fq 'safe-host-token'; then
    echo "Expected a valid prompt host override in rendered output." >&2
    rm -rf "${prompt_root}"
    return 1
  fi

  output="$(
    cd "${prompt_root}"
    printf 'cd /\nsource %q\nexit\n' "${BASE_DIR}/home_files/.bash_prompt" |
      HOME="${prompt_root}" TERM=dumb USER=prompt-user \
      DOTFILES_PROMPT_HOST='$(touch prompt-injection-marker)' \
      bash --noprofile --norc -i 2>&1
  )"
  if ! printf '%s\n' "${output}" | grep -Fq "${expected_host}" ||
    [ -e "${prompt_root}/prompt-injection-marker" ]; then
    echo "Expected an invalid prompt host override to fall back safely." >&2
    rm -rf "${prompt_root}"
    return 1
  fi

  output="$(
    cd "${prompt_root}"
    printf 'cd /\nsource %q\nexit\n' "${BASE_DIR}/home_files/.bash_prompt" |
      HOME="${prompt_root}" TERM=dumb USER=prompt-user \
      env -u DOTFILES_PROMPT_HOST bash --noprofile --norc -i 2>&1
  )"
  if ! printf '%s\n' "${output}" | grep -Fq "${expected_host}"; then
    echo "Expected an unset prompt host override to use the hostname." >&2
    rm -rf "${prompt_root}"
    return 1
  fi

  rm -rf "${prompt_root}"
}

extension_fixture_add_copilot_hook() {
  local root="$1"
  local extension_id="$2"
  local body="$3"
  local executable="${4:-1}"
  local hook="${root}/extensions/${extension_id}/helpers/copilot-prerequisite"

  mkdir -p "${root}/extensions/${extension_id}/helpers"
  printf '%s\n' '#!/usr/bin/env bash' "${body}" > "${hook}"
  if [ "${executable}" -eq 1 ]; then
    chmod +x "${hook}"
  fi
}

extension_fixture_run_copilot_role() {
  local root="$1"
  local output

  mkdir -p "${root}/home"
  output="$(
    cd "${root}"
    HOME="${root}/home" \
    OSTYPE=linux-gnu \
    DOTFILES_EXTENSIONS_MODE=development \
    DOTFILES_HOOK_LOG="${root}/hook.log" \
    ./install-role copilot --dry-run --exit-on-failure 2>&1
  )"
  local status=$?
  printf '%s\n' "${output}"
  return "${status}"
}

check_extension_copilot_skip_contract() {
  status "Checking Copilot skip contract and later-role execution"
  local root
  local output
  local expected

  root="$(extension_fixture_new copilot-skip-contract)"
  extension_fixture_add "${root}" extension "extension-host" unix
  printf '%s\n' \
    '- copilot: ~' \
    '- after-role: ~' \
    > "${root}/meta/hosts/unix.yaml"
  printf '%s\n' '- shell: []' > "${root}/meta/roles/copilot.yaml"
  printf '%s\n' '- shell: []' > "${root}/meta/roles/after-role.yaml"
  extension_fixture_add_copilot_hook "${root}" extension 'printf "%s\n" skip'
  extension_fixture_commit "${root}"

  if ! output="$(
    cd "${root}"
    HOME="${root}/home" \
    OSTYPE=linux-gnu \
    DOTFILES_EXTENSIONS_MODE=development \
    ./install unix --dry-run --exit-on-failure 2>&1
  )"; then
    echo "Expected an intentional Copilot skip to keep installation successful: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  expected="$(printf '%s\n' \
    "dotbot-base=${root} config=meta/base.yaml" \
    "dotbot-base=${root} config=${root}/meta/roles/after-role.yaml")"
  if ! printf '%s\n' "${output}" | grep -Fxq "Skipping copilot role per extension prerequisite policy"; then
    echo "Expected the documented Copilot skip message; got: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  if printf '%s\n' "${output}" | grep -Eq "^dotbot-base=.*copilot\\.yaml$"; then
    echo "Expected the Copilot role to be omitted after a skip decision; got: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  if [ "$(printf '%s\n' "${output}" | grep '^dotbot-base=')" != "${expected}" ]; then
    echo "Expected later roles to continue after the skipped Copilot role; got: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi

  if ! output="$(
    cd "${root}"
    HOME="${root}/home" \
    OSTYPE=linux-gnu \
    DOTFILES_EXTENSIONS_MODE=development \
    ./install-role copilot after-role --dry-run --exit-on-failure 2>&1
  )"; then
    echo "Expected an explicit Copilot skip to keep installation successful: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  expected="dotbot-base=${root} config=${root}/meta/roles/after-role.yaml"
  if ! printf '%s\n' "${output}" | grep -Fxq "Skipping copilot role per extension prerequisite policy"; then
    echo "Expected the documented explicit-install Copilot skip message; got: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  if printf '%s\n' "${output}" | grep -Eq "^dotbot-base=.*copilot\\.yaml$"; then
    echo "Expected the explicit Copilot role to be omitted after a skip decision; got: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  if [ "$(printf '%s\n' "${output}" | grep '^dotbot-base=')" != "${expected}" ]; then
    echo "Expected the explicit install's later role to continue after Copilot; got: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  rm -rf "${root}"
}

check_extension_runtime_cleanup() {
  status "Checking extension runtime capture cleanup"
  local root
  local output
  local installer_pid
  local detector_pid
  local probe_status
  local trap_log
  local attempt
  local fixture_home
  local runtime_parent
  local runtime_dir
  local repository_before
  local repository_after
  local artifact_log
  local runtime_paths
  local snapshot_dir
  snapshot_dir="$(validation_workspace runtime-snapshot-controller)"

  root="$(extension_fixture_new runtime-no-repository-artifact)"
  fixture_home="$(validation_workspace runtime-detector-home)"
  runtime_parent="$(validation_workspace runtime-detector-tmp)"
  repository_before="${snapshot_dir}/repository-before"
  repository_after="${snapshot_dir}/repository-after"
  artifact_log="${runtime_parent}/artifacts.log"
  mkdir -p "${fixture_home}" "${runtime_parent}"
  extension_fixture_add "${root}" extension "extension-host" unix $'
repo_root="$(cd "${DOTFILES_EXTENSION_ROOT}/../.." && pwd)"
current_snapshot="${DOTFILES_RUNTIME_PROBE_DIR}/detector-current"
find -P "${repo_root}" \
  \( -path "${repo_root}/.git" -o -path "${repo_root}/.git/*" \) -prune \
  -o -print | LC_ALL=C sort > "${current_snapshot}"
if ! cmp -s "${DOTFILES_RUNTIME_PROBE_SNAPSHOT}" "${current_snapshot}"; then
  printf "%s\n" detector >> "${DOTFILES_RUNTIME_ARTIFACT_LOG}"
fi
printf "%s\n" extension-host'
  printf '%s\n' '- copilot: ~' > "${root}/extensions/extension/meta/hosts/extension-host.yaml"
  printf '%s\n' '- shell: []' > "${root}/extensions/extension/meta/roles/copilot.yaml"
  extension_fixture_add_copilot_hook "${root}" extension $'
repo_root="$(cd "${DOTFILES_EXTENSION_ROOT}/../.." && pwd)"
current_snapshot="${DOTFILES_RUNTIME_PROBE_DIR}/hook-current"
find -P "${repo_root}" \
  \( -path "${repo_root}/.git" -o -path "${repo_root}/.git/*" \) -prune \
  -o -print | LC_ALL=C sort > "${current_snapshot}"
if ! cmp -s "${DOTFILES_RUNTIME_PROBE_SNAPSHOT}" "${current_snapshot}"; then
  printf "%s\n" hook >> "${DOTFILES_RUNTIME_ARTIFACT_LOG}"
fi'
  extension_fixture_commit "${root}"
  validation_snapshot_repository_paths "${root}" "${repository_before}"
  if ! output="$(
    cd "${root}"
    HOME="${fixture_home}" \
    OSTYPE=linux-gnu \
    TMPDIR="${runtime_parent}" \
    DOTFILES_RUNTIME_PROBE_SNAPSHOT="${repository_before}" \
    DOTFILES_RUNTIME_PROBE_DIR="${runtime_parent}" \
    DOTFILES_RUNTIME_ARTIFACT_LOG="${artifact_log}" \
    DOTFILES_EXTENSIONS_MODE=development \
    ./install --dry-run --exit-on-failure 2>&1
  )"; then
    echo "Expected detector and Copilot hook dry-run to succeed: ${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  if [ -s "${artifact_log}" ]; then
    echo "Expected dry-run runtime capture to avoid repository artifacts: $(cat "${artifact_log}")" >&2
    rm -rf "${root}"
    return 1
  fi
  if ! validation_assert_repository_unchanged \
    "${root}" "${repository_before}" "${repository_after}"; then
    rm -rf "${root}"
    return 1
  fi
  runtime_paths="$(find -P "${runtime_parent}" -mindepth 1 -maxdepth 1 -type d -print)"
  if [ -n "${runtime_paths}" ]; then
    echo "Expected successful runtime capture cleanup: ${runtime_paths}" >&2
    rm -rf "${root}"
    return 1
  fi
  rm -rf "${root}"

  root="$(extension_fixture_new runtime-failure-cleanup)"
  fixture_home="$(validation_workspace runtime-failure-home)"
  runtime_parent="$(validation_workspace runtime-failure-tmp)"
  mkdir -p "${fixture_home}" "${runtime_parent}"
  extension_fixture_add "${root}" extension "extension-host" unix
  printf '%s\n' '- shell: []' > "${root}/meta/roles/copilot.yaml"
  extension_fixture_add_copilot_hook "${root}" extension 'exit 7'
  extension_fixture_commit "${root}"
  if output="$(
    cd "${root}"
    HOME="${fixture_home}" \
    OSTYPE=linux-gnu \
    TMPDIR="${runtime_parent}" \
    DOTFILES_EXTENSIONS_MODE=development \
    ./install-role copilot --dry-run --exit-on-failure 2>&1
  )"; then
    echo "Expected failing Copilot prerequisite hook to fail." >&2
    rm -rf "${root}"
    return 1
  fi
  runtime_paths="$(find -P "${runtime_parent}" -mindepth 1 -maxdepth 1 -type d -print)"
  if [ -n "${runtime_paths}" ]; then
    echo "Expected failed hook cleanup to remove its runtime directory: ${runtime_paths}" >&2
    rm -rf "${root}"
    return 1
  fi
  rm -rf "${root}"

  root="$(extension_fixture_new runtime-exit-chaining)"
  runtime_parent="$(validation_workspace runtime-exit-tmp)"
  trap_log="${root}/caller-exit.log"
  cat > "${root}/trap-probe.sh" <<'SH'
#!/usr/bin/env bash
source "${BASE_DIR}/helpers/extensions.sh"
source "${BASE_DIR}/helpers/hosts.sh"

caller_log="$1"
trap 'printf "caller:%s\n" "$?" >> "$caller_log"' EXIT
extensions_create_runtime_dir
printf '%s\n' "${EXTENSIONS_RUNTIME_DIR}" > "$2"
exit 3
SH
  chmod +x "${root}/trap-probe.sh"
  if (
    cd "${root}"
    BASE_DIR="${root}" TMPDIR="${runtime_parent}" \
      bash "${root}/trap-probe.sh" "${trap_log}" "${root}/runtime-path"
  ); then
    probe_status=0
  else
    probe_status=$?
  fi
  if [ "${probe_status}" -ne 3 ] ||
    [ "$(cat "${trap_log}" 2>/dev/null || true)" != "caller:3" ]; then
    echo "Expected runtime EXIT cleanup and caller handler to preserve status 3; status=${probe_status}" >&2
    rm -rf "${root}"
    return 1
  fi
  runtime_dir="$(cat "${root}/runtime-path")"
  if [ -e "${runtime_dir}" ]; then
    echo "Expected runtime EXIT cleanup to remove its exact temporary directory: ${runtime_dir}" >&2
    rm -rf "${root}"
    return 1
  fi
  rm -rf "${root}"

  root="$(extension_fixture_new runtime-mktemp-failure)"
  runtime_parent="$(validation_workspace runtime-mktemp-failure-tmp)"
  trap_log="${root}/caller-exit.log"
  cat > "${root}/trap-probe.sh" <<'SH'
#!/usr/bin/env bash
source "${BASE_DIR}/helpers/extensions.sh"
source "${BASE_DIR}/helpers/hosts.sh"

caller_log="$1"
trap 'printf "%s\n" caller >> "$caller_log"' EXIT
before_exit="$(trap -p EXIT)"
mktemp() {
  return 91
}
if extensions_create_runtime_dir; then
  exit 1
fi
[ "${before_exit}" = "$(trap -p EXIT)" ] || exit 2
exit 0
SH
  chmod +x "${root}/trap-probe.sh"
  if ! output="$(
    cd "${root}"
    BASE_DIR="${root}" TMPDIR="${runtime_parent}" \
      bash "${root}/trap-probe.sh" "${trap_log}" 2>&1
  )"; then
    echo "Expected mktemp failure to restore the caller traps." >&2
    echo "${output}" >&2
    rm -rf "${root}"
    return 1
  fi
  if ! printf '%s\n' "${output}" |
    grep -Fq "unable to create extension runtime temporary directory"; then
    echo "Expected mktemp failure to report the runtime directory error." >&2
    rm -rf "${root}"
    return 1
  fi
  if [ "$(cat "${trap_log}" 2>/dev/null || true)" != "caller" ]; then
    echo "Expected caller EXIT handler after mktemp failure." >&2
    rm -rf "${root}"
    return 1
  fi
  rm -rf "${root}"

  root="$(extension_fixture_new runtime-cleanup-failure)"
  runtime_parent="$(validation_workspace runtime-cleanup-failure-tmp)"
  trap_log="${root}/caller-exit.log"
  cat > "${root}/trap-probe.sh" <<'SH'
#!/usr/bin/env bash
source "${BASE_DIR}/helpers/extensions.sh"
source "${BASE_DIR}/helpers/hosts.sh"

caller_log="$1"
trap 'printf "%s\n" caller >> "$caller_log"' EXIT
before_exit="$(trap -p EXIT)"
extensions_create_runtime_dir
runtime_dir="${EXTENSIONS_RUNTIME_DIR}"
rm() {
  if [ "${3:-}" = "${runtime_dir}" ]; then
    return 92
  fi
  command rm "$@"
}
if extensions_cleanup_runtime_dirs; then
  exit 1
fi
[ "${before_exit}" = "$(trap -p EXIT)" ] || exit 2
command rm -rf -- "${runtime_dir}"
exit 0
SH
  chmod +x "${root}/trap-probe.sh"
  if ! (
    cd "${root}"
    BASE_DIR="${root}" TMPDIR="${runtime_parent}" \
      bash "${root}/trap-probe.sh" "${trap_log}"
  ); then
    echo "Expected cleanup failure to restore the caller traps." >&2
    rm -rf "${root}"
    return 1
  fi
  if [ "$(cat "${trap_log}" 2>/dev/null || true)" != "caller" ]; then
    echo "Expected caller EXIT handler after cleanup failure." >&2
    rm -rf "${root}"
    return 1
  fi
  rm -rf "${root}"

  root="$(extension_fixture_new runtime-trap-preservation)"
  trap_log="${root}/trap-preserved"
  runtime_parent="$(validation_workspace runtime-trap-preservation-tmp)"
  cat > "${root}/trap-probe.sh" <<'SH'
#!/usr/bin/env bash
source "${BASE_DIR}/helpers/extensions.sh"
source "${BASE_DIR}/helpers/hosts.sh"
trap 'printf "%s\n" preserved > "$1"' EXIT
extensions_create_runtime_dir
extensions_cleanup_runtime_dirs
extensions_restore_runtime_traps
SH
  chmod +x "${root}/trap-probe.sh"
  if ! (
    cd "${root}"
    BASE_DIR="${root}" TMPDIR="${runtime_parent}" \
      bash "${root}/trap-probe.sh" "${trap_log}"
  ); then
    echo "Expected runtime cleanup trap preservation probe to succeed." >&2
    rm -rf "${root}"
    return 1
  fi
  if [ "$(cat "${trap_log}" 2>/dev/null || true)" != "preserved" ]; then
    echo "Expected existing EXIT traps to remain installed after runtime cleanup." >&2
    rm -rf "${root}"
    return 1
  fi
  runtime_paths="$(find -P "${runtime_parent}" -mindepth 1 -maxdepth 1 -type d -print)"
  if [ -n "${runtime_paths}" ]; then
    echo "Expected runtime trap preservation probe to clean its capture directory." >&2
    rm -rf "${root}"
    return 1
  fi
  rm -rf "${root}"

  root="$(extension_fixture_new runtime-trap-restoration)"
  runtime_parent="$(validation_workspace runtime-trap-restoration-tmp)"
  cat > "${root}/trap-probe.sh" <<'SH'
#!/usr/bin/env bash
source "${BASE_DIR}/helpers/extensions.sh"
source "${BASE_DIR}/helpers/hosts.sh"

log="$1"
signal="$2"
case "${signal}" in
  INT) handler_log="${log}.int" ;;
  TERM) handler_log="${log}.term" ;;
  *) exit 1 ;;
esac
trap 'printf "%s\n" EXIT >> "${log}.exit"' EXIT
trap 'printf "%s\n" INT >> "${log}.int"' INT
trap 'printf "%s\n" TERM >> "${log}.term"' TERM

before_exit="$(trap -p EXIT)"
before_int="$(trap -p INT)"
before_term="$(trap -p TERM)"
extensions_create_runtime_dir
extensions_cleanup_runtime_dirs
extensions_restore_runtime_traps

[ "${before_exit}" = "$(trap -p EXIT)" ] || exit 1
[ "${before_int}" = "$(trap -p INT)" ] || exit 1
[ "${before_term}" = "$(trap -p TERM)" ] || exit 1

kill "-${signal}" "$$"
[ -s "${handler_log}" ] || exit 1
exit 0
SH
  chmod +x "${root}/trap-probe.sh"
  for signal in INT TERM; do
    if ! (
      cd "${root}"
      BASE_DIR="${root}" TMPDIR="${runtime_parent}" \
        bash "${root}/trap-probe.sh" "${root}/trap-${signal}" "${signal}"
    ); then
      echo "Expected ${signal} trap restoration and handler execution to succeed." >&2
      rm -rf "${root}"
      return 1
    fi
  done
  runtime_paths="$(find -P "${runtime_parent}" -mindepth 1 -maxdepth 1 -type d -print)"
  if [ -n "${runtime_paths}" ]; then
    echo "Expected trap restoration probes to clean their capture directories." >&2
    rm -rf "${root}"
    return 1
  fi
  rm -rf "${root}"

  root="$(extension_fixture_new runtime-signal-cleanup)"
  fixture_home="$(validation_workspace runtime-signal-home)"
  runtime_parent="$(validation_workspace runtime-signal-tmp)"
  mkdir -p "${fixture_home}" "${runtime_parent}"
  extension_fixture_add "${root}" extension "extension-host" unix $'
printf "%s\n" "$$" > "${DOTFILES_EXTENSION_ROOT}/detector.pid"
trap "exit 143" INT TERM
while :; do
  sleep 1
done'
  extension_fixture_commit "${root}"
  HOME="${fixture_home}" \
  OSTYPE=linux-gnu \
  TMPDIR="${runtime_parent}" \
  DOTFILES_EXTENSIONS_MODE=development \
  bash -c 'cd "$1" && exec ./install --dry-run --exit-on-failure' \
    signal-probe "${root}" > "${root}/signal-output" 2>&1 &
  installer_pid=$!
  attempt=0
  while [ ! -s "${root}/extensions/extension/detector.pid" ] && [ "${attempt}" -lt 50 ]; do
    sleep 0.1
    attempt=$((attempt + 1))
  done
  if [ ! -s "${root}/extensions/extension/detector.pid" ]; then
    kill -TERM "${installer_pid}" 2>/dev/null || true
    wait "${installer_pid}" 2>/dev/null || true
    echo "Extension detector signal cleanup probe did not start." >&2
    rm -rf "${root}"
    return 1
  fi
  detector_pid="$(cat "${root}/extensions/extension/detector.pid")"
  kill -TERM "${installer_pid}" 2>/dev/null || true
  kill -TERM "${detector_pid}" 2>/dev/null || true
  probe_status=0
  wait "${installer_pid}" || probe_status=$?
  runtime_paths="$(find -P "${runtime_parent}" -mindepth 1 -maxdepth 1 -type d -print)"
  if [ "${probe_status}" -eq 0 ] || [ -n "${runtime_paths}" ]; then
    echo "Expected TERM to clean extension runtime state; status=${probe_status}, dirs=${runtime_paths}" >&2
    rm -rf "${root}"
    return 1
  fi
  rm -rf "${root}"
}
