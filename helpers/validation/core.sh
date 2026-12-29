#!/usr/bin/env bash

# Sourced by helpers/validate.sh; definitions only.
# Depends on lifecycle.sh and the production extension/host helpers.

check_bash_3_2_compatibility() {
  status "Checking Bash 3.2 compatibility for changed shell code"
  local files=(
    helpers/extensions.sh
    helpers/hosts.sh
    helpers/role_dependencies.sh
    helpers/python_resolver.sh
    helpers/submodules.sh
    helpers/validate.sh
    helpers/validation/*.sh
    generate_shortcuts_documentation.sh
    install
    install-role
    home_files/.bash_prompt
  )
  local unsupported

  if command -v bash3.2 >/dev/null 2>&1; then
    bash3.2 -n "${files[@]+"${files[@]}"}"
    return
  fi

  unsupported="$(
    grep -nE \
      '(^|[[:space:]])declare[[:space:]]+-A|(^|[[:space:]])(mapfile|readarray)([[:space:]]|$)|\[\[[[:space:]]+-v([[:space:]]|$)|(^|[[:space:]])(local|declare)[[:space:]]+-n([[:space:]]|$)|\$\{[A-Za-z_][A-Za-z0-9_]*,,\}|\$\{[A-Za-z_][A-Za-z0-9_]*\^\^\}' \
      "${files[@]+"${files[@]}"}" || true
  )"
  if [ -n "${unsupported}" ]; then
    echo "Bash 3.2 compatibility check found unsupported syntax:" >&2
    echo "${unsupported}" >&2
    return 1
  fi
  echo "bash3.2 not installed; static compatibility check passed"
}

check_bash_3_2_empty_array_compatibility() {
  status "Checking Bash 3.2 empty-array compatibility"
  local unsafe

  unsafe="$(
    awk '
      {
        line = $0
        while (match(line, /"\$\{[A-Za-z_][A-Za-z0-9_]*\[@\]\}"/)) {
          prefix = substr(line, 1, RSTART - 1)
          if (prefix !~ /\+$/) {
            print FILENAME ":" FNR ":" $0
          }
          line = substr(line, RSTART + RLENGTH)
        }
      }
    ' \
      helpers/extensions.sh \
      helpers/hosts.sh \
      helpers/role_dependencies.sh \
      helpers/submodules.sh \
      helpers/validate.sh \
      helpers/validation/*.sh \
      install \
      install-role \
      generate_shortcuts_documentation.sh \
    )"
  if [ -n "${unsafe}" ]; then
    echo "Found unguarded empty-array expansion under Bash 3.2 nounset:" >&2
    echo "${unsafe}" >&2
    return 1
  fi

  if ! (
    set -u
    source "${BASE_DIR}/helpers/extensions.sh"
    source "${BASE_DIR}/helpers/hosts.sh"
    EXTENSION_IDS=()
    EXTENSION_ROOTS=()
    EXTENSION_HOST_NAMES=()
    MANIFEST_HOSTS=()
    EXPANDED_ROLES=()
    extensions_find_extension_index missing >/dev/null || [ "$?" -eq 1 ]
    extensions_find_host_index missing >/dev/null || [ "$?" -eq 1 ]
    extensions_validate_role_roots
    extensions_validate_role_addons
    extensions_apply_host_env unix
    extensions_detect_host >/dev/null || [ "$?" -eq 1 ]
    extensions_run_validators
    extensions_run_copilot_prerequisite_hooks
    extensions_role_directories >/dev/null
    extensions_role_addon_directories >/dev/null
    extensions_configure_role_dependencies
  ); then
    echo "Extension role-root helpers must tolerate empty arrays under nounset." >&2
    return 1
  fi
}


check_bash_syntax() {
  status "Checking Bash syntax"
  local files=(
    install
    install-role
    generate_shortcuts_documentation.sh
    helpers/*.sh
    helpers/validation/*.sh
    home_files/bin/copilot
    home_files/bin/run-isolated
    home_files/bin/tmux-plugins
    home_files/bin/tmux-resurrect-guard
    home_files/bin/mosh-tmux-session
    home_files/.bash_profile
    home_files/.bashrc
    home_files/.bash_aliases
    home_files/.path
    home_files/.exports
    home_files/.profile
    home_files/.startup
    home_files/.bash_prompt
    home_files/.aliases/*.sh
  )
  bash -n "${files[@]+"${files[@]}"}"
}

check_host_helper_layout() {
  status "Checking host helper layout"
  local function
  local entrypoint
  local extensions_source_line
  local hosts_source_line
  local host_drift
  local host_functions=(
    extensions_validate_family
    extensions_read_family
    extensions_find_family_file
    extensions_parse_manifest
    extensions_parse_host_roles
    extensions_validate_host_addons
    extensions_validate_host_env_file
    extensions_validate_host_env_directory
    extensions_validate_extension_profiles
    extensions_validate_core_metadata
    extensions_find_host_index
    extensions_detect_host
    extensions_detect_core_host
    extensions_detect_effective_host
    extensions_host_directive_exclusions
    extensions_resolve_host
    extensions_apply_host_env
    extensions_apply_host_env_file
    extensions_variable_is_set
    extensions_host_family
    extensions_parse_host_addons
    extensions_collect_host_roles
  )

  [ -f helpers/hosts.sh ] || {
    echo "Host helper is missing: helpers/hosts.sh" >&2
    return 1
  }
  for function in "${host_functions[@]+"${host_functions[@]}"}"; do
    if ! grep -Eq "^[[:space:]]*(function[[:space:]]+)?${function}[[:space:]]*(\\(\\))?[[:space:]]*\\{" \
      helpers/hosts.sh; then
      echo "Host function is missing from helpers/hosts.sh: ${function}" >&2
      return 1
    fi
    if grep -Eq "^[[:space:]]*(function[[:space:]]+)?${function}[[:space:]]*(\\(\\))?[[:space:]]*\\{" \
      helpers/extensions.sh; then
      echo "Host function remains in helpers/extensions.sh: ${function}" >&2
      return 1
    fi
  done

  host_drift="$(
    grep -nE \
      '^[[:space:]]*(function[[:space:]]+)?extensions_[[:alnum:]_]*(host|family|detect|detector|manifest)[[:alnum:]_]*[[:space:]]*(\(\))?[[:space:]]*\{' \
      helpers/extensions.sh || true
  )"
  if [ -n "${host_drift}" ]; then
    echo "Host/family/detector/manifest function drifted into helpers/extensions.sh:" >&2
    echo "${host_drift}" >&2
    return 1
  fi

  for entrypoint in install install-role helpers/validate.sh; do
    extensions_source_line="$(
      grep -nE \
        '^[[:space:]]*source[[:space:]]+"\$\{BASE_DIR\}/helpers/extensions\.sh"' \
        "${entrypoint}" | head -1 | cut -d: -f1 || true
    )"
    hosts_source_line="$(
      grep -nE \
        '^[[:space:]]*source[[:space:]]+"\$\{BASE_DIR\}/helpers/hosts\.sh"' \
        "${entrypoint}" | head -1 | cut -d: -f1 || true
    )"
    if [ -z "${extensions_source_line}" ] || [ -z "${hosts_source_line}" ] ||
      [ "${extensions_source_line}" -ge "${hosts_source_line}" ]; then
      echo "Entrypoint must source helpers/extensions.sh before helpers/hosts.sh: ${entrypoint}" >&2
      return 1
    fi
  done
}

check_python_syntax() {
  status "Checking Python syntax"
  "${VALIDATE_PYTHON}" -m py_compile dotbot-apt/apt.py dotbot-role-deps/role_deps.py
}

check_apt_messages() {
  status "Checking apt directive messages"
  "${VALIDATE_PYTHON}" <<'PY'
import importlib.util
import os
import sys
from argparse import Namespace
from contextlib import redirect_stdout
from io import StringIO

sys.path.insert(0, "dotbot/lib/pyyaml/lib")
sys.path.insert(0, "dotbot/src")

from dotbot.context import Context  # noqa: E402

spec = importlib.util.spec_from_file_location("dotbot_apt", "dotbot-apt/apt.py")
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)

context = Context(
    os.getcwd(),
    Namespace(dry_run=False, config_file=["meta/roles/vim.yaml"]),
)
plugin = module.Apt(context)

original_platform = sys.platform
original_path = os.environ.get("PATH", "")
sys.platform = "linux"
os.environ["PATH"] = ""
try:
    output = StringIO()
    with redirect_stdout(output):
        plugin.handle("apt", ["vim"])
finally:
    sys.platform = original_platform
    os.environ["PATH"] = original_path

message = output.getvalue()
expected = "apt directive for role 'vim' requires apt-get/dpkg-query or yum/rpm to check packages (vim), skipping"
if expected not in message:
    raise SystemExit(f"Expected apt warning to include role and packages; got: {message!r}")

dry_run_context = Context(
    os.getcwd(),
    Namespace(dry_run=True, config_file=["meta/roles/tmux.yaml"]),
)
dry_run_plugin = module.Apt(dry_run_context)
original_which = module.shutil.which
original_run = module.subprocess.run
original_platform = sys.platform

def fake_which(command):
    if command in {"rpm", "yum"}:
        return f"/usr/bin/{command}"
    return None

class Result:
    returncode = 1

def fake_run(*args, **kwargs):
    return Result()

module.shutil.which = fake_which
module.subprocess.run = fake_run
sys.platform = "linux"
try:
    output = StringIO()
    with redirect_stdout(output):
        dry_run_plugin.handle("apt", ["tmux"])
    tmux_message = output.getvalue()

    output = StringIO()
    with redirect_stdout(output):
        dry_run_plugin.handle("apt", ["curl", "nodejs", "npm"])
    node_message = output.getvalue()

    output = StringIO()
    with redirect_stdout(output):
        dry_run_plugin.handle("apt", ["openssh-client", "netcat-openbsd", "iproute2"])
    mariner_message = output.getvalue()
finally:
    module.shutil.which = original_which
    module.subprocess.run = original_run
    sys.platform = original_platform

if "Would run: " not in tmux_message or "yum install -y tmux" not in tmux_message:
    raise SystemExit(f"Expected yum dry-run install command; got: {tmux_message!r}")
if "yum install -y curl nodejs18" not in node_message or "nodejs npm" in node_message:
    raise SystemExit(f"Expected yum dry-run to map nodejs/npm to nodejs18; got: {node_message!r}")
if "yum install -y openssh-clients nmap-ncat iproute" not in mariner_message:
    raise SystemExit(f"Expected yum dry-run to map Mariner package names; got: {mariner_message!r}")
PY
}

check_zsh_syntax() {
  status "Checking zsh syntax"
  if ! command -v zsh >/dev/null 2>&1; then
    echo "zsh not found; skipping zsh syntax checks"
    return 0
  fi

  zsh -n \
    home_files/.zshrc \
    home_files/.ohmyzshrc \
    home_files/.zshenv \
    home_files/.zsh_aliases \
    home_files/.zsh_prompt
}

check_bash_startup() {
  status "Checking Bash login PATH and interactive history hooks"
  local tmp_home file output mode expected
  tmp_home="$(validation_workspace bash-startup)"
  mkdir -p "${tmp_home}/bin" "${tmp_home}/tools with spaces" "${tmp_home}/.atuin/bin"
  for file in .bash_profile .bashrc .exports .profile .path; do
    ln -s "${BASE_DIR}/home_files/${file}" "${tmp_home}/${file}"
  done
  printf '#!/bin/sh\n' > "${tmp_home}/bin/path-probe"
  chmod +x "${tmp_home}/bin/path-probe"

  if ! output="$(
    env -i HOME="${tmp_home}" PATH=".:./:/usr/bin::/bin:${tmp_home}/tools with spaces:" \
      "${BASH}" --noprofile --norc -c '
        . "$HOME/.bash_profile"
        case ":$PATH:" in *:.:*|*:./:*|*::*) exit 1 ;; esac
        case ":$PATH:" in *":$HOME/tools with spaces:"*) ;; *) exit 1 ;; esac
        command -v path-probe
      ' 2>&1
  )" || [ "${output}" != "${tmp_home}/bin/path-probe" ]; then
    echo "Expected a quiet Bash login setup with ~/bin and no current-directory PATH entries; got: ${output}" >&2
    return 1
  fi

  printf 'export PATH="$HOME/.atuin/bin:$PATH"\n' > "${tmp_home}/.atuin/bin/env"
  printf '#!/bin/sh\nprintf "atuin_probe=loaded\\n"\n' > "${tmp_home}/.atuin/bin/atuin"
  chmod +x "${tmp_home}/.atuin/bin/atuin"
  printf 'preexec_probe=loaded\n' > "${tmp_home}/.bash-preexec.sh"

  for mode in DOTFILES_STARTUP_PROBE=1 __copilot_bashrc_sourced= __copilot_bash_integration=1; do
    expected=loaded:loaded
    case "${mode}" in __copilot_*) expected=: ;; esac
    if ! env -i HOME="${tmp_home}" HUSH=1 TERM=dumb PATH=/usr/bin:/bin "${mode}" \
      STARTUP_EXPECTED="${expected}" "${BASH}" --noprofile --rcfile "${tmp_home}/.bashrc" -ic '
        [[ $PATH == .:* ]] || exit 1
        [[ $(command -v atuin) == "$HOME/.atuin/bin/atuin" ]] || exit 1
        [[ ${preexec_probe:-}:${atuin_probe:-} == "$STARTUP_EXPECTED" ]]
      ' >"${tmp_home}/interactive-output" 2>&1; then
      echo "Unexpected interactive Bash startup with ${mode}" >&2
      cat "${tmp_home}/interactive-output" >&2
      return 1
    fi
  done
}

check_zsh_noninteractive_path() {
  status "Checking non-interactive zsh PATH"
  if ! command -v zsh >/dev/null 2>&1; then
    echo "zsh not found; skipping non-interactive PATH check"
    return 0
  fi

  local tmp_home
  local resolved
  tmp_home="$(validation_workspace zsh-path)"
  mkdir -p "${tmp_home}/bin"
  ln -s "${BASE_DIR}/home_files/.zshenv" "${tmp_home}/.zshenv"
  ln -s "${BASE_DIR}/home_files/.path" "${tmp_home}/.path"
  printf '#!/usr/bin/env sh\n' > "${tmp_home}/bin/path-probe"
  chmod +x "${tmp_home}/bin/path-probe"

  if ! resolved="$(HOME="${tmp_home}" ZDOTDIR="${tmp_home}" PATH=".:./:/usr/bin::/bin:" zsh -c '
    case ":$PATH:" in *:.:*|*:./:*|*::*) exit 1 ;; esac
    command -v path-probe
  ')" || [ "${resolved}" != "${tmp_home}/bin/path-probe" ]; then
    echo "Expected non-interactive zsh to resolve ~/bin tools without current-directory PATH entries; resolved: ${resolved}" >&2
    rm -rf "${tmp_home}"
    return 1
  fi

  rm -rf "${tmp_home}"
}

check_link_targets() {
  status "Checking Dotbot link targets"
  local configs=("$@")
  local failures=0
  local yaml
  local target

  while IFS=: read -r yaml target; do
    [ -n "${target}" ] || continue
    if [ ! -e "${target}" ]; then
      echo "${yaml} references missing target: ${target}" >&2
      failures=$((failures + 1))
    fi
  done < <(
    awk '{
      for (i = 1; i <= NF; i++) {
        if ($i ~ /^home_files\//) {
          gsub(/[,"'\''"]/, "", $i)
          print FILENAME ":" $i
        }
      }
    }' "${configs[@]+"${configs[@]}"}"
  )

  if [ "${failures}" -ne 0 ]; then
    return 1
  fi
}

check_readme_command_docs() {
  status "Checking README command documentation"
  ./generate_shortcuts_documentation.sh --check
}
