#!/usr/bin/env bash

# Focused mode selection and ordered validation suites.
# Depends on every check module sourced by the entry point.

validation_dispatch_focused_mode() {
  if [ "${VALIDATE_CORE_ONLY_DISPATCH_PROBE:-0}" -eq 1 ]; then
    validation_run_repository_extension_validators
    VALIDATION_MODE_HANDLED=1
    return 0
  fi

  if [ "${VALIDATE_CORE_ONLY_MODE_ONLY:-0}" -eq 1 ]; then
    check_core_only_mode
    VALIDATION_MODE_HANDLED=1
    return 0
  fi

  if [ "${VALIDATE_WINDOW_LAYOUT_ONLY:-0}" -eq 1 ]; then
    check_bash_syntax
      check_window_layout_storage_permissions
    check_window_layout_runtime_log_rotation
    check_window_layout_partial_display_restore
    check_window_layout_scheduler_contract
    check_window_layout_scheduler_claim_race
    check_window_layout_scheduler_restore_lock_wait
    check_window_layout_scheduler_concurrent_publishers
    check_window_layout_publication_lock_recovery
    check_window_layout_reclaim_marker_signal_cleanup
    check_window_layout_ownerless_lock
    check_window_layout_uuid_layout_discovery
    check_window_layout_restore_backup_recovery
    check_window_layout_external_command_timeouts
    VALIDATION_MODE_HANDLED=1
    return 0
  fi

  if [ "${VALIDATE_ZSH_NONINTERACTIVE_PATH_ONLY:-0}" -eq 1 ]; then
    check_zsh_noninteractive_path
    VALIDATION_MODE_HANDLED=1
    return 0
  fi

  if [ "${VALIDATE_EXTENSION_ARGUMENT_PARSING_ONLY:-0}" -eq 1 ]; then
    check_extension_argument_parsing
    VALIDATION_MODE_HANDLED=1
    return 0
  fi

  if [ "${VALIDATE_EXTENSION_FAMILY_ONLY:-0}" -eq 1 ]; then
    check_extension_family_contract
    VALIDATION_MODE_HANDLED=1
    return 0
  fi

  if [ "${VALIDATE_HOST_PROFILE_PARSER_ONLY:-0}" -eq 1 ]; then
    check_host_profile_parser_contract
    VALIDATION_MODE_HANDLED=1
    return 0
  fi

  if [ "${VALIDATE_EXTENSION_PRODUCER_FAILURE_ONLY:-0}" -eq 1 ]; then
    check_extension_producer_failure_propagation
    VALIDATION_MODE_HANDLED=1
    return 0
  fi

  if [ "${VALIDATE_EXTENSION_CONTAINMENT_ONLY:-0}" -eq 1 ]; then
    check_extension_path_containment
    VALIDATION_MODE_HANDLED=1
    return 0
  fi

  if [ "${VALIDATE_EXTENSION_DETECTOR_OWNERSHIP_ONLY:-0}" -eq 1 ]; then
    check_extension_detector_ownership
    VALIDATION_MODE_HANDLED=1
    return 0
  fi

  if [ "${VALIDATE_DORMANT_EXTENSION_ONLY:-0}" -eq 1 ]; then
    check_dormant_extension_directory
    VALIDATION_MODE_HANDLED=1
    return 0
  fi

  if [ "${VALIDATE_EXTENSION_DISABLED_DISPATCH_ONLY:-0}" -eq 1 ]; then
    check_extensions_disabled_validator_dispatch
    VALIDATION_MODE_HANDLED=1
    return 0
  fi

  if [ "${VALIDATE_CORE_EMPTY_HOME_INVENTORY_ONLY:-0}" -eq 1 ]; then
    check_core_empty_home_inventory_scope
    VALIDATION_MODE_HANDLED=1
    return 0
  fi

  if [ "${VALIDATE_CORE_EMPTY_HOME_GUARD_MUTATION_ONLY:-0}" -eq 1 ]; then
    check_core_empty_home_link_guard_mutations
    VALIDATION_MODE_HANDLED=1
    return 0
  fi

  if [ "${VALIDATE_CORE_EMPTY_HOME_RUNTIME_PREFLIGHT_ONLY:-0}" -eq 1 ]; then
    check_core_empty_home_link_runtime_preflight
    VALIDATION_MODE_HANDLED=1
    return 0
  fi

  if [ "${VALIDATE_CORE_EMPTY_HOME_LINK_ONLY:-0}" -eq 1 ]; then
    check_core_empty_home_link_invocation_guard
    check_empty_home_link_installs
    VALIDATION_MODE_HANDLED=1
    return 0
  fi

  if [ "${VALIDATE_EXTENSION_COPILOT_SKIP_ONLY:-0}" -eq 1 ]; then
    check_extension_copilot_skip_contract
    VALIDATION_MODE_HANDLED=1
    return 0
  fi

  if [ "${VALIDATE_CLAUDE_BUN_DIRECT_ONLY:-0}" -eq 1 ]; then
    check_claude_bun_direct_dry_run
    VALIDATION_MODE_HANDLED=1
    return 0
  fi

  if [ "${VALIDATE_COPILOT_PLUGIN_ONLY:-0}" -eq 1 ]; then
    check_copilot_setup_installs_default_plugin
    VALIDATION_MODE_HANDLED=1
    return 0
  fi

  if [ "${VALIDATE_VALIDATION_CLEANUP_FAILURE_PROBE:-0}" -eq 1 ]; then
    validation_cleanup_failure_probe
    VALIDATION_MODE_HANDLED=1
    return 0
  fi

  if [ "${VALIDATE_VALIDATION_CLEANUP_SIGNAL_PROBE:-0}" -eq 1 ]; then
    validation_cleanup_signal_probe
    VALIDATION_MODE_HANDLED=1
    return 0
  fi

  if [ "${VALIDATE_VALIDATION_CLEANUP_SUCCESS_PROBE:-0}" -eq 1 ]; then
    validation_cleanup_success_probe
    VALIDATION_MODE_HANDLED=1
    return 0
  fi

  if [ "${VALIDATE_VALIDATION_CLEANUP_INT_PROBE:-0}" -eq 1 ]; then
    validation_cleanup_signal_probe
    VALIDATION_MODE_HANDLED=1
    return 0
  fi

  if [ "${VALIDATE_VALIDATION_CLEANUP_ONLY:-0}" -eq 1 ]; then
    check_validation_cleanup_registry
    VALIDATION_MODE_HANDLED=1
    return 0
  fi

  if [ "${VALIDATE_EXTENSION_RUNTIME_CLEANUP_ONLY:-0}" -eq 1 ]; then
    check_extension_runtime_cleanup
    VALIDATION_MODE_HANDLED=1
    return 0
  fi

  if [ "${VALIDATE_EXTENSION_DANGLING_SYMLINK_ONLY:-0}" -eq 1 ]; then
    check_extension_dangling_symlink_rejection
    VALIDATION_MODE_HANDLED=1
    return 0
  fi

  if [ "${VALIDATE_SUBMODULE_BOOTSTRAP_ONLY:-0}" -eq 1 ]; then
    check_submodule_bootstrap_precedes_yaml_parsing
    VALIDATION_MODE_HANDLED=1
    return 0
  fi

  if [ "${VALIDATE_ROLE_GRAPH_ONLY:-0}" -eq 1 ]; then
    check_role_dependencies
    VALIDATION_MODE_HANDLED=1
    return 0
  fi

  if [ "${VALIDATE_COPILOT_SKILLS_ONLY:-0}" -eq 1 ]; then
    if ! SKILL_VALIDATE_PYTHON="$(find_validate_python_39_plus)"; then
      echo "Copilot skill scripts: missing Python 3.9+ interpreter" >&2
      VALIDATION_MODE_HANDLED=1
      return 1
    fi
    check_copilot_skill_scripts
    VALIDATION_MODE_HANDLED=1
    return 0
  fi

  VALIDATION_MODE_HANDLED=0
}

validation_run_repository_extension_validators() {
  if [ "${CORE_ONLY:-0}" -eq 1 ]; then
    return 0
  fi
  check_repository_extension_validators
}

validation_run_extension_suite() {
  check_extensions_disabled_requires_explicit_host
  check_extensions_disabled_validator_dispatch
  check_extensions_foundation
  check_dormant_extension_directory
  check_extension_validators
  check_core_only_mode
  check_extension_role_dependency_graph
  check_role_dependency_failures
  if [ "${VALIDATE_SKIP_EXTENSION_GRAPH_REGRESSION:-0}" -eq 0 ]; then
    check_extension_only_validates_repository_graph
  fi
  validation_run_repository_extension_validators
  check_role_dependencies
  check_submodule_bootstrap_precedes_yaml_parsing
  check_symlinked_checkout_containment
  check_extension_host_addon_order
  check_extension_host_addon_install_order
  check_extension_cross_root_dependencies
  check_extension_install_role_source_root
  check_extension_argument_parsing
  check_extension_family_contract
  check_host_profile_parser_contract
  check_extension_producer_failure_propagation
  check_extension_path_containment
  check_extension_detector_ownership
  check_extension_dangling_symlink_rejection
  check_validation_cleanup_registry
  check_extension_runtime_cleanup
  check_extension_role_addon_order
  check_extension_duplicate_role_rejection
  check_extension_addon_dependency_rejection
  check_python_fallback_for_role_addons
  check_python_resolver_portability
  check_extension_host_env_defaults_and_override
  check_prompt_host_override
  check_extension_copilot_skip_contract
  check_extension_copilot_prerequisite_hooks
  check_claude_bun_dependency_and_addons
  check_claude_bun_direct_dry_run
}

validation_run_full_extension_checks() {
  check_extensions_disabled_requires_explicit_host
  check_extensions_disabled_validator_dispatch
  check_extensions_foundation
  check_dormant_extension_directory
  check_extension_validators
  check_core_only_mode
  validation_run_repository_extension_validators
  check_validation_cleanup_registry
  check_extension_runtime_cleanup
  check_prompt_host_override
  check_extension_copilot_skip_contract
  check_extension_copilot_prerequisite_hooks
  check_claude_bun_dependency_and_addons
  check_claude_bun_direct_dry_run
  check_submodule_bootstrap_precedes_yaml_parsing
}

validation_run_window_layout_suite() {
  check_window_layout_storage_permissions
  check_window_layout_runtime_log_rotation
  check_window_layout_partial_display_restore
  check_window_layout_scheduler_contract
  check_window_layout_scheduler_claim_race
  check_window_layout_scheduler_restore_lock_wait
  check_window_layout_scheduler_concurrent_publishers
  check_window_layout_publication_lock_recovery
  check_window_layout_reclaim_marker_signal_cleanup
  check_window_layout_ownerless_lock
  check_window_layout_uuid_layout_discovery
  check_window_layout_restore_backup_recovery
  check_window_layout_external_command_timeouts
}

validation_run_full_suite() {
  local configs=()
  local config

  validation_run_full_extension_checks
  VALIDATE_PYTHON="$(find_validate_python)"
  readonly VALIDATE_PYTHON
  if ! SKILL_VALIDATE_PYTHON="$(find_validate_python_39_plus)"; then
    echo "Copilot skill scripts: missing Python 3.9+ interpreter" >&2
    return 1
  fi
  readonly SKILL_VALIDATE_PYTHON

  check_bash_syntax
  validation_run_window_layout_suite
  check_python_syntax
  check_apt_messages
  check_zsh_syntax
  check_bash_startup
  check_zsh_noninteractive_path
  check_role_dependencies
  check_role_dependency_failures
  check_role_dependency_dry_run
  check_copilot_setup_volta_bootstraps_node
  check_copilot_settings_enable_experimental
  check_copilot_skills
  check_copilot_skill_scripts
  check_copilot_agents
  check_copilot_setup_merges_experimental_default
  check_copilot_setup_links_skills
  check_copilot_setup_links_agents
  check_copilot_setup_installs_default_plugin
  check_copilot_wrapper_supports_experimental_opt_out
  check_tmux_setup_repairs_broken_tpm_link
  check_mosh_tmux_session
  check_claude_setup_merges_safe_defaults
  while IFS= read -r config; do
    configs+=("${config}")
  done < <(collect_role_configs)
  check_all_roles_include_optional_configs "${configs[@]+"${configs[@]}"}"
  check_link_targets "${configs[@]+"${configs[@]}"}"
  check_readme_command_docs
  check_dotbot_dry_runs "${configs[@]+"${configs[@]}"}"
  check_core_empty_home_link_guard_mutations
  check_core_empty_home_link_runtime_preflight
  check_empty_home_link_installs
}
