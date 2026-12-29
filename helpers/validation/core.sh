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
  "${VALIDATE_PYTHON}" - <<'PY'
from pathlib import Path

for name in (
    "dotbot-apt/apt.py",
    "dotbot-role-deps/role_deps.py",
    "home_files/bin/rex-project",
    "helpers/rex_mcp_setup.py",
    "helpers/test_rex_project_picker.py",
):
    source = Path(name).read_text(encoding="utf-8")
    compile(source, name, "exec")
PY
}

check_rex_project_picker() {
  status "Checking Rex project picker"
  local tmp_home
  local output

  tmp_home="$(validation_workspace rex-project-home)"
  if ! output="$(
    HOME="${tmp_home}" \
    PYTHONDONTWRITEBYTECODE=1 \
    "${VALIDATE_PYTHON}" helpers/test_rex_project_picker.py 2>&1
  )"; then
    echo "Rex project picker tests failed: ${output}" >&2
    return 1
  fi

  if ! output="$(
    HOME="${tmp_home}" \
    COPILOT_HOME="${tmp_home}/copilot" \
    DOTFILES_EXTENSIONS_MODE=normal \
    PYTHONDONTWRITEBYTECODE=1 \
    ./install-role rex --dry-run --exit-on-failure 2>&1
  )"; then
    echo "Expected direct Rex role dry-run to pass: ${output}" >&2
    return 1
  fi
  if ! grep -Fq "home_files/bin/rex-project" <<< "${output}" ||
    ! grep -Fq "python3 helpers/rex_mcp_setup.py" <<< "${output}" ||
    [ -e "${tmp_home}/bin" ] || [ -L "${tmp_home}/bin" ] ||
    [ -e "${tmp_home}/copilot" ]; then
    echo "Expected Rex role to preview the link and MCP setup without applying them: ${output}" >&2
    return 1
  fi

  "${VALIDATE_PYTHON}" - "${tmp_home}" <<'PY'
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys

home = Path(sys.argv[1])
stub = home / "copilot"
stub.write_text(f"#!{sys.executable}\n" + '''
import json, os, sys
from pathlib import Path
path = Path(os.environ["COPILOT_HOME"]) / "mcp-config.json"
config = json.loads(path.read_text())
entries = config["mcpServers"]
if sys.argv[1:] == ["--version"]:
    print("GitHub Copilot CLI stub")
elif sys.argv[1:] == ["mcp", "get", "superlogical", "--json"]:
    if "superlogical" not in entries:
        sys.exit(1)
    source = os.environ.get("STUB_MCP_SOURCE", "user")
    print(json.dumps({"superlogical": dict(entries["superlogical"], source=source)}))
elif sys.argv[1:6] == ["mcp", "add", "--transport", "http", "superlogical"] and len(sys.argv) == 7:
    assert "superlogical" not in entries
    entries["superlogical"] = {"type": "http", "url": sys.argv[6]}
    path.write_text(json.dumps(config))
else:
    sys.exit("unexpected Copilot command")
''')
stub.chmod(0o700)
config_home = home / "config"
config_home.mkdir(mode=0o700)
config = config_home / "mcp-config.json"
unrelated = {"type": "http", "url": "https://example.invalid/mcp", "tools": ["sample"]}
data = {"mcpServers": {"unrelated": unrelated}, "extra": True}
config.write_text(json.dumps(data))
config.chmod(0o600)
env = dict(os.environ, HOME=str(home), COPILOT_HOME=str(config_home), PATH=str(home))
command = [sys.executable, "helpers/rex_mcp_setup.py"]
wrapper_bin = home / "bin"
wrapper_bin.mkdir(mode=0o700)
wrapper_link = wrapper_bin / "copilot"
wrapper_link.symlink_to(Path("home_files/bin/copilot").resolve())
safe_bin = home / "safe-bin"
safe_bin.mkdir(mode=0o700)
bash_path = shutil.which("bash")
assert bash_path is not None
(safe_bin / "bash").symlink_to(bash_path)
wrapper_env = dict(
    env,
    PATH=f"{wrapper_bin}:{safe_bin}",
    VOLTA_HOME=str(home / "no-volta"),
)
before = config.read_bytes()
wrapper_result = subprocess.run(
    command, env=wrapper_env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, check=True
)
assert "Skipping Superlogical MCP" in wrapper_result.stderr, wrapper_result.stderr
assert config.read_bytes() == before
subprocess.run(command, env=env, check=True)
data["mcpServers"]["superlogical"] = {
    "type": "http", "url": "https://www.superlogical.com/rex/community-mcp",
}
assert json.loads(config.read_text()) == data
before = config.read_bytes()
subprocess.run(command, env=env, check=True)
assert config.read_bytes() == before
non_user_env = dict(env, STUB_MCP_SOURCE="project")
assert subprocess.run(command, env=non_user_env).returncode != 0
assert config.read_bytes() == before
config_home.chmod(0o777)
try:
    assert subprocess.run(command, env=env).returncode != 0
    assert config.read_bytes() == before
finally:
    config_home.chmod(0o700)
data["mcpServers"]["superlogical"]["url"] = "https://example.invalid/other"
config.write_text(json.dumps(data))
before = config.read_bytes()
assert subprocess.run(command, env=env).returncode != 0
assert config.read_bytes() == before
PY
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
