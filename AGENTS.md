# Repository instructions for AI assistants

## Commands

- `./install` - auto-detect the host and run `meta/base.yaml` plus all roles listed for that host.
- `./install <host> [<extra-roles...>]` - install a specific host profile (`osx`, `unix`, `wsl`, or `docker`) and optionally append extra roles.
- `./install --dry-run` and `./install <host> --dry-run` - pass Dotbot dry-run through without mutating the home directory or updating submodules.
- `./install-role <roles...> [dotbot-options...]` - run only the named role configs with Dotbot `--verbose`; Dotbot options may appear before or after role names.
- `DOTFILES_UPDATE_SUBMODULES=1 ./install` - intentionally update submodules from upstream remotes before installing; default installs use recorded commits.
- `DOTFILES_NO_INTERACTIVE=1 ./install` - run the installer without interactive prompts where helpers support it.
- `DOTFILES_BOOTSTRAP=1 ./install` or `./install --bootstrap` - explicitly install missing Linux-family packages declared by selected roles' `apt` sections.
- `helpers/validate.sh` - run non-mutating Linux/WSL-oriented validation.
- `helpers/validate.sh --all-roles` - include non-Linux roles such as macOS and zsh.
- `source ~/.bash_profile` - reload the installed Bash configuration.
- `./generate_shortcuts_documentation.sh --check` - check README "Commands available" drift.
- `./generate_shortcuts_documentation.sh` - regenerate the README "Commands available" section; run it only from a shell that has already sourced these dotfiles because it calls `list_dotfiles_functions`.

Install commands are mutating unless `--dry-run` is used. They create symlinks under `~` and may back up or overwrite real files. Before installing a role, check affected targets such as `ls -la ~/.bashrc` to avoid losing local customizations.

## Collaboration and safety

- Do not add `Co-authored-by` or other AI-attribution trailers to commits. Before pushing Copilot-created commits, verify that commit messages contain no AI-attribution trailers.
- Never commit credentials or secret-bearing local files. Treat manifests, logs, absolute paths, and configuration provenance as privacy-sensitive.

## Architecture

This is a Dotbot-based dotfiles repository with a host/role model. `dotbot`, `dotbot-brew`, `oh-my-zsh`, `tpm`, and zsh completions are git submodules. The root `./install` script detects the host from `$OSTYPE` plus Docker/WSL checks, updates submodules to recorded commits by default, runs `meta/base.yaml`, then reads `meta/hosts/<host>.yaml`, expands role-local `depends` directives, and applies each selected `meta/roles/<role>.yaml`. Extra role names passed after the host are dependency-expanded and applied after the host roles.

`meta/base.yaml` links core shell files and common alias scripts, then roles layer on package-specific links and setup scripts. Role YAMLs usually link files from `home_files/` into `~`, may invoke setup scripts from `helpers/`, and can declare Homebrew packages with `tap`/`brew`/`cask` or Linux-family packages with `apt`.

Host profiles are intentionally small role lists. `unix` and `wsl` install Bash, prompt, editor, inputrc, Vim, tmux, Python, Git, direnv, and Copilot setup; `wsl` also adds `copilot_windows` to mirror managed Copilot skills into `%USERPROFILE%\.copilot\skills`. `docker` omits Git and Copilot setup but includes Docker/container aliases. `osx` adds Homebrew, zsh, Atuin, OS X defaults, and submodule setup. Claude is optional and installed only when the `claude` role is selected explicitly.

Shell startup flows through `home_files/.bash_profile` to `home_files/.bashrc`. `.bashrc` sources `~/.path`, `~/.exports`, and `~/.profile`, then calls `load_aliases()` from `~/.bash_aliases`, which sources every readable `~/.aliases/*.sh`. It then sources `~/.bash_prompt`, `~/.startup`, and `~/.extra` when present.

`.bashrc` and `.zshrc` share most behaviour. When changing common functionality (PATH manipulation, alias loading, completion bootstrap), apply the change to both files — divergence between them tends to surface as "works in one shell, not the other" later. Never edit installed dotfiles directly in `~/`; they are symlinks pointing back into `home_files/` and any edit you make there is effectively an edit to this repo.

There are two zsh variants. The `zsh` role links a plain `home_files/.zshrc`; the `ohmyzsh` role runs `helpers/ohmyzsh_setup.sh`, links the shared zsh support files, and links `home_files/.ohmyzshrc`. Do not add both to the same host profile.

## Conventions

- Add a new role by creating `meta/roles/<name>.yaml`, placing linked dotfiles under `home_files/`, adding helper logic in `helpers/` when needed, and listing the role in the relevant `meta/hosts/<host>.yaml`. Use a role-local `depends` directive when another role must run first.
- Add host-specific package dependencies directly in role YAMLs: `brew`/`cask`/`tap` for macOS/Homebrew and `apt` for Linux-family hosts. Normal installs report missing Linux packages, and only bootstrap mode installs them.
- Put shared shell functions and aliases in `home_files/.aliases/*.sh`; base and role configs link those files into `~/.aliases/`, where they are auto-sourced in shell glob order.
- `functions.sh`, `common.sh`, and `other.sh` are always linked by `meta/base.yaml`; Claude, Copilot, Docker, container, OS X, and Python alias files are role-specific.
- Add a short comment immediately before aliases/functions that should appear in README command docs; `list_dotfiles_functions` discovers descriptions by grepping those comments from linked alias files.
- Keep personal or machine-local settings out of the repo. `~/.extra` is sourced by Bash for local shell customizations, and `~/.gitconfig_local` is included by `home_files/git/gitconfig`.
- Keep shared Git defaults in `home_files/git/gitconfig`; machine-local identity and credential helpers belong in `~/.gitconfig_local`, which `helpers/git_setup.sh` preserves before the forced `~/.gitconfig` link is applied.
- `helpers/git_setup.sh` may create `~/.gitconfig_local` from an existing `~/.gitconfig` and appends `GIT_SSH` setup to `~/.extra`; preserve that local-customization behavior.
- `install.conf.yaml`, `system/brew.sh`, and `system/osxdefaults.sh` are legacy references and are not used by the current `./install` flow.
- The `hush` role creates `~/.hushlogin`; setting `HUSH=1` also suppresses shell startup alias/source messages.
- Only files linked from `meta/base.yaml` or `meta/roles/*.yaml` are installed.

## Validating changes

- `helpers/validate.sh` runs the project's full Linux/WSL validation; pass `--all-roles` to include macOS/zsh roles.
- For a quick syntax-only sanity check on a single file, `bash -n <file>` and `zsh -n <file>` parse without executing.
- After running `./install`, sanity-check the link layout with `find ~ -maxdepth 1 -type l -xtype l` — any output is a broken symlink that should be investigated before logging out.

## Role and helper details

- Dotbot defaults usually use `backup: true` and `force: false`, but some roles intentionally force targets: `git` forces `~/.gitconfig`, and `zsh` forces `~/.zshrc`. Keep forced targets rare and document the reason in `STRUCTURE.md`.
- `helpers/editor_setup.sh`, `helpers/git_setup.sh`, `helpers/python_setup.sh`, and `helpers/node_setup.sh` append idempotent blocks to `~/.extra`; preserve their grep-before-append pattern when adding local setup.
- `dotbot-apt` handles role-local `apt` directives through apt/dpkg or yum/rpm. It reports missing Linux-family packages by default and installs them only with `--bootstrap` or `DOTFILES_BOOTSTRAP=1`.
- `helpers/brew_setup.sh` is interactive and can run `brew update`, `brew upgrade`, and `brew cleanup`; `helpers/osx_setup.sh` asks for sudo and changes macOS defaults. Do not run these as validation.
- `helpers/claude_setup.sh` installs `@anthropic-ai/claude-code` globally with npm when `claude` is missing.
- `helpers/copilot_setup.sh` installs `@github/copilot` globally with npm when `copilot` is missing.
- `helpers/ohmyzsh_setup.sh` copies `~/.oh-my-zsh` from the checked-out `oh-my-zsh` submodule when safe; it exits if `zsh` is unavailable or a conflicting target exists.
- `home_files/.path` prepends system paths, `~/bin`, `~/.local/bin`, and `.`; Bash and zsh later de-duplicate `PATH` while keeping the first occurrence.
- The Bash prompt in `home_files/.bash_prompt` computes Git branch details on prompt render. The zsh prompt in `home_files/.zsh_prompt` updates Git worktree state on `chpwd`/`precmd` and can skip Git checks when `skip_zsh_git` is set.
