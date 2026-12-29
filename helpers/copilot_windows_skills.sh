#!/usr/bin/env bash
set -euo pipefail

BASE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "${BASE_DIR}/helpers/copilot_skills.sh"

MANAGED_MANIFEST_HEADER='# Managed by dotfiles; do not edit.'
PREVIOUS_MANAGED_SKILLS=()
ORPHAN_SKILLS=()
INSTALLED_NEW_SKILLS=()
SYNC_WORKSPACE=""
SYNC_LOCK_DIR=""
LOCK_ACQUIRED=0
WINDOWS_SKILLS_DIR=""
SYNC_COMPLETED=0

strip_trailing_slashes() {
    local path="$1"

    while [ "${#path}" -gt 1 ] && [ "${path%/}" != "${path}" ]; do
        path="${path%/}"
    done
    printf '%s\n' "${path}"
}

has_dot_path_segment() {
    local normalized="${1//\\//}"

    case "/${normalized}/" in
        */./*|*/../*) return 0 ;;
        *) return 1 ;;
    esac
}

is_rooted_windows_path() {
    case "$1" in
        [A-Za-z]:\\*|[A-Za-z]:/*|\\\\?*) return 0 ;;
        *) return 1 ;;
    esac
}

has_symlink_component() {
    local path="$1"
    local current=""
    local rest="${path#/}"
    local segment

    while [ -n "${rest}" ]; do
        case "${rest}" in
            */*)
                segment="${rest%%/*}"
                rest="${rest#*/}"
                ;;
            *)
                segment="${rest}"
                rest=""
                ;;
        esac
        [ -n "${segment}" ] || continue
        current="${current}/${segment}"
        if [ -L "${current}" ]; then
            return 0
        fi
    done
    return 1
}

validate_windows_skill_name() {
    local name="$1"

    case "${name}" in
        ''|.|..|.*|*/*|*\\*) return 1 ;;
        *) return 0 ;;
    esac
}

copilot_skill_is_managed() {
    local needle="$1"
    local skill

    for skill in "${COPILOT_SKILLS[@]+"${COPILOT_SKILLS[@]}"}"; do
        if [ "${skill}" = "${needle}" ]; then
            return 0
        fi
    done
    return 1
}

array_contains() {
    local needle="$1"
    shift
    local item

    for item in "$@"; do
        if [ "${item}" = "${needle}" ]; then
            return 0
        fi
    done
    return 1
}

windows_user_profile_dir() {
    local raw_profile=""
    local resolved_profile=""
    local newline=$'\n'

    if [ -n "${DOTFILES_COPILOT_WINDOWS_PROFILE+x}" ]; then
        raw_profile="${DOTFILES_COPILOT_WINDOWS_PROFILE}"
    elif [ -n "${USERPROFILE:-}" ]; then
        raw_profile="${USERPROFILE}"
    elif command -v cmd.exe >/dev/null 2>&1; then
        raw_profile="$(cmd.exe /d /v:on /c 'if defined USERPROFILE echo(!USERPROFILE!' </dev/null 2>/dev/null | tr -d '\r')"
    else
        echo "error: unable to resolve the Windows user profile for Copilot skill sync." >&2
        return 1
    fi

    if [ -z "${raw_profile}" ]; then
        echo "error: Windows user profile resolution returned an empty path." >&2
        return 1
    fi

    case "${raw_profile}" in
        *"${newline}"*)
            echo "error: Windows user profile resolution returned multiple lines." >&2
            return 1
            ;;
    esac

    if has_dot_path_segment "${raw_profile}"; then
        echo "error: refusing Windows user profile with relative path segments: ${raw_profile}" >&2
        return 1
    fi

    case "${raw_profile}" in
        /*)
            resolved_profile="${raw_profile}"
            ;;
        *)
            if ! is_rooted_windows_path "${raw_profile}"; then
                echo "error: Windows user profile is not a rooted Windows or WSL path: ${raw_profile}" >&2
                return 1
            fi
            if ! command -v wslpath >/dev/null 2>&1; then
                echo "error: wslpath is required to convert the Windows user profile: ${raw_profile}" >&2
                return 1
            fi
            if ! resolved_profile="$(wslpath -u "${raw_profile}")"; then
                echo "error: unable to convert the Windows user profile to a WSL path: ${raw_profile}" >&2
                return 1
            fi
            ;;
    esac

    if [ -z "${resolved_profile}" ] || has_dot_path_segment "${resolved_profile}"; then
        echo "error: resolved Windows user profile is invalid: ${resolved_profile:-empty}" >&2
        return 1
    fi

    resolved_profile="$(strip_trailing_slashes "${resolved_profile}")"

    case "${resolved_profile}" in
        /)
            echo "error: refusing to use filesystem root as Windows user profile." >&2
            return 1
            ;;
        /*)
            ;;
        *)
            echo "error: resolved Windows user profile is not an absolute WSL path: ${resolved_profile}" >&2
            return 1
            ;;
    esac

    if has_symlink_component "${resolved_profile}"; then
        echo "error: refusing to use a Windows user profile with a symlinked path component: ${resolved_profile}" >&2
        return 1
    fi

    if [ ! -d "${resolved_profile}" ]; then
        echo "error: resolved Windows user profile does not exist: ${resolved_profile}" >&2
        return 1
    fi

    printf '%s\n' "${resolved_profile}"
}

copilot_windows_skill_matches_source() {
    local source_skill_file="$1"
    local target_skill_file="$2"

    [ ! -L "${source_skill_file}" ] &&
        [ -f "${source_skill_file}" ] &&
        [ ! -L "${target_skill_file}" ] &&
        [ -f "${target_skill_file}" ] &&
        cmp -s "${source_skill_file}" "${target_skill_file}"
}

read_previous_managed_skills() {
    local manifest_path="$1"
    local line
    local found_header=0

    PREVIOUS_MANAGED_SKILLS=()
    ORPHAN_SKILLS=()

    while IFS= read -r line || [ -n "${line}" ]; do
        line="${line%$'\r'}"
        if [ "${line}" = "${MANAGED_MANIFEST_HEADER}" ]; then
            found_header=1
            continue
        fi
        [ -n "${line}" ] || continue
        if ! validate_windows_skill_name "${line}"; then
            echo "error: refusing invalid entry in Copilot managed-skills manifest: ${line}" >&2
            return 1
        fi
        if ! array_contains "${line}" "${PREVIOUS_MANAGED_SKILLS[@]+"${PREVIOUS_MANAGED_SKILLS[@]}"}"; then
            PREVIOUS_MANAGED_SKILLS+=("${line}")
            if ! copilot_skill_is_managed "${line}"; then
                ORPHAN_SKILLS+=("${line}")
            fi
        fi
    done < "${manifest_path}"

    if [ "${found_header}" -ne 1 ]; then
        echo "error: refusing to replace an unrelated Copilot managed-skills manifest: ${manifest_path}" >&2
        return 1
    fi
}

preflight_windows_skills_sync() {
    local windows_copilot_dir="$1"
    local windows_skills_dir="$2"
    local managed_manifest="$3"
    local skill
    local orphan
    local source_dir
    local target_dir

    if [ -L "${windows_copilot_dir}" ] ||
        { [ -e "${windows_copilot_dir}" ] && [ ! -d "${windows_copilot_dir}" ]; }; then
        echo "error: refusing to use an unrelated Windows Copilot path: ${windows_copilot_dir}" >&2
        return 1
    fi
    if [ -L "${windows_skills_dir}" ] ||
        { [ -e "${windows_skills_dir}" ] && [ ! -d "${windows_skills_dir}" ]; }; then
        echo "error: refusing to use an unrelated Windows Copilot skills path: ${windows_skills_dir}" >&2
        return 1
    fi
    if [ -L "${managed_manifest}" ] ||
        { [ -e "${managed_manifest}" ] && [ ! -f "${managed_manifest}" ]; }; then
        echo "error: refusing to use an unrelated Copilot managed-skills manifest: ${managed_manifest}" >&2
        return 1
    fi

    PREVIOUS_MANAGED_SKILLS=()
    ORPHAN_SKILLS=()
    if [ -f "${managed_manifest}" ]; then
        read_previous_managed_skills "${managed_manifest}" || return 1
    fi

    for skill in "${COPILOT_SKILLS[@]+"${COPILOT_SKILLS[@]}"}"; do
        source_dir="${BASE_DIR}/home_files/.copilot/skills/${skill}"
        target_dir="${windows_skills_dir}/${skill}"

        if [ -L "${source_dir}" ] || [ ! -d "${source_dir}" ] ||
            [ -L "${source_dir}/SKILL.md" ] || [ ! -f "${source_dir}/SKILL.md" ]; then
            echo "error: managed Copilot skill source is missing or invalid: ${source_dir}" >&2
            return 1
        fi

        if [ -L "${target_dir}" ] ||
            { [ -e "${target_dir}" ] && [ ! -d "${target_dir}" ]; }; then
            echo "error: refusing to replace an unrelated Windows Copilot skill target: ${target_dir}" >&2
            return 1
        fi

        if [ -d "${target_dir}" ]; then
            if [ -f "${managed_manifest}" ]; then
                if ! array_contains "${skill}" "${PREVIOUS_MANAGED_SKILLS[@]+"${PREVIOUS_MANAGED_SKILLS[@]}"}"; then
                    echo "error: refusing to replace an unmanaged Windows Copilot skill directory: ${target_dir}" >&2
                    return 1
                fi
            elif ! copilot_windows_skill_matches_source \
                "${source_dir}/SKILL.md" \
                "${target_dir}/SKILL.md"; then
                echo "error: refusing to replace an unrecognized or modified Windows Copilot skill directory: ${target_dir}" >&2
                return 1
            fi
        fi
    done

    for orphan in "${ORPHAN_SKILLS[@]+"${ORPHAN_SKILLS[@]}"}"; do
        target_dir="${windows_skills_dir}/${orphan}"
        if [ -L "${target_dir}" ] ||
            { [ -e "${target_dir}" ] && [ ! -d "${target_dir}" ]; }; then
            echo "error: refusing to remove a non-directory Windows Copilot orphan target: ${target_dir}" >&2
            return 1
        fi
    done
}

stage_copilot_skills() {
    local sync_workspace="$1"
    local skill
    local source_dir
    local staging_dir
    local manifest_staging

    for skill in "${COPILOT_SKILLS[@]+"${COPILOT_SKILLS[@]}"}"; do
        source_dir="${BASE_DIR}/home_files/.copilot/skills/${skill}"
        staging_dir="${sync_workspace}/${skill}.staging"

        mkdir -p "${staging_dir}" || {
            echo "error: unable to stage Windows Copilot skill: ${skill}" >&2
            return 1
        }
        if ! cp -RL -- "${source_dir}/." "${staging_dir}/"; then
            echo "error: unable to copy managed Copilot skill for Windows: ${skill}" >&2
            return 1
        fi
        if ! find "${staging_dir}" -depth \
            \( \( -type d \( -name '__pycache__' -o -name '.pytest_cache' \) \) -o \( -type f -name '*.pyc' \) \) \
            -exec rm -rf -- {} +; then
            echo "error: unable to clean staged cache files for Windows Copilot skill: ${skill}" >&2
            return 1
        fi
    done

    manifest_staging="${sync_workspace}/managed-skills"
    if ! {
        printf '%s\n' "${MANAGED_MANIFEST_HEADER}"
        for skill in "${COPILOT_SKILLS[@]+"${COPILOT_SKILLS[@]}"}"; do
            printf '%s\n' "${skill}"
        done
    } > "${manifest_staging}"; then
        echo "error: unable to stage Copilot managed-skills manifest." >&2
        return 1
    fi
}

acquire_sync_lock() {
    local lock_dir="$1"

    if [ -L "${lock_dir}" ]; then
        echo "error: refusing to use a symlinked Windows Copilot sync lock: ${lock_dir}" >&2
        return 1
    fi
    if [ -e "${lock_dir}" ] && [ ! -d "${lock_dir}" ]; then
        echo "error: refusing to use an unrelated Windows Copilot sync lock path: ${lock_dir}" >&2
        return 1
    fi
    if ! mkdir "${lock_dir}" 2>/dev/null; then
        if [ -L "${lock_dir}" ]; then
            echo "error: refusing to use a symlinked Windows Copilot sync lock: ${lock_dir}" >&2
        elif [ -d "${lock_dir}" ]; then
            echo "error: another Windows Copilot skill sync is already in progress (lock: ${lock_dir}); remove it only if no sync is running." >&2
        else
            echo "error: unable to acquire Windows Copilot skill sync lock: ${lock_dir}" >&2
        fi
        return 1
    fi

    SYNC_LOCK_DIR="${lock_dir}"
    LOCK_ACQUIRED=1
}

cleanup_sync_workspace() {
    local skill
    local target_dir
    local backup_dir
    local restore_failed=0

    trap '' INT TERM

    if [ -n "${SYNC_WORKSPACE}" ]; then
        if [ "${SYNC_COMPLETED}" -ne 1 ]; then
            for skill in "${INSTALLED_NEW_SKILLS[@]+"${INSTALLED_NEW_SKILLS[@]}"}"; do
                target_dir="${WINDOWS_SKILLS_DIR}/${skill}"
                if [ ! -d "${SYNC_WORKSPACE}/${skill}.backup" ] &&
                    { [ -e "${target_dir}" ] || [ -L "${target_dir}" ]; }; then
                    if ! rm -rf -- "${target_dir}"; then
                        echo "warning: unable to roll back newly installed Windows Copilot skill: ${target_dir}" >&2
                    fi
                fi
            done

            for backup_dir in "${SYNC_WORKSPACE}"/*.backup; do
                [ -d "${backup_dir}" ] || continue
                skill="${backup_dir##*/}"
                skill="${skill%.backup}"
                if ! validate_windows_skill_name "${skill}"; then
                    echo "warning: skipping unexpected backup directory during rollback: ${backup_dir}" >&2
                    restore_failed=1
                    continue
                fi
                target_dir="${WINDOWS_SKILLS_DIR}/${skill}"
                if [ -e "${target_dir}" ] || [ -L "${target_dir}" ]; then
                    if ! mv -- "${target_dir}" "${SYNC_WORKSPACE}/${skill}.aborted"; then
                        echo "warning: unable to move aside partial Windows Copilot skill ${skill}; backup retained at ${backup_dir}" >&2
                        restore_failed=1
                        continue
                    fi
                fi
                if ! mv -- "${backup_dir}" "${target_dir}"; then
                    echo "warning: unable to restore previous Windows Copilot skill: ${skill}; backup retained at ${backup_dir}" >&2
                    restore_failed=1
                fi
            done
        fi

        if [ "${restore_failed}" -ne 1 ]; then
            rm -rf -- "${SYNC_WORKSPACE}"
        fi
    fi

    if [ "${LOCK_ACQUIRED}" -eq 1 ] && [ -n "${SYNC_LOCK_DIR}" ]; then
        if ! rmdir -- "${SYNC_LOCK_DIR}" 2>/dev/null; then
            echo "warning: unable to release Windows Copilot skill sync lock: ${SYNC_LOCK_DIR}" >&2
        fi
        LOCK_ACQUIRED=0
    fi
}

apply_staged_windows_skills() {
    local windows_skills_dir="$1"
    local managed_manifest="$2"
    local sync_workspace="$3"
    local skill
    local orphan
    local target_dir
    local staging_dir
    local backup_dir

    for skill in "${COPILOT_SKILLS[@]+"${COPILOT_SKILLS[@]}"}"; do
        target_dir="${windows_skills_dir}/${skill}"
        staging_dir="${sync_workspace}/${skill}.staging"

        if [ -d "${target_dir}" ]; then
            backup_dir="${sync_workspace}/${skill}.backup"
            if ! mv -- "${target_dir}" "${backup_dir}"; then
                echo "error: unable to replace managed Windows Copilot skill: ${skill}" >&2
                return 1
            fi
            if [ -e "${target_dir}" ] || [ -L "${target_dir}" ]; then
                echo "error: Windows Copilot skill target reappeared during swap: ${target_dir}" >&2
                return 1
            fi
            if ! mv -- "${staging_dir}" "${target_dir}"; then
                echo "error: unable to install managed Windows Copilot skill: ${skill}" >&2
                return 1
            fi
        else
            if [ -e "${target_dir}" ] || [ -L "${target_dir}" ]; then
                echo "error: Windows Copilot skill target appeared before install: ${target_dir}" >&2
                return 1
            fi
            INSTALLED_NEW_SKILLS+=("${skill}")
            if ! mv -- "${staging_dir}" "${target_dir}"; then
                echo "error: unable to install managed Windows Copilot skill: ${skill}" >&2
                return 1
            fi
        fi
        echo "Synchronized Copilot skill to Windows: ${skill}"
    done

    for orphan in "${ORPHAN_SKILLS[@]+"${ORPHAN_SKILLS[@]}"}"; do
        target_dir="${windows_skills_dir}/${orphan}"
        if [ -d "${target_dir}" ]; then
            backup_dir="${sync_workspace}/${orphan}.backup"
            if ! mv -- "${target_dir}" "${backup_dir}"; then
                echo "error: unable to remove obsolete Windows Copilot skill: ${orphan}" >&2
                return 1
            fi
            echo "Removed obsolete managed Copilot skill from Windows: ${orphan}"
        fi
    done

    if ! mv -- "${sync_workspace}/managed-skills" "${managed_manifest}"; then
        echo "error: unable to update the Copilot managed-skills manifest: ${managed_manifest}" >&2
        return 1
    fi

    SYNC_COMPLETED=1
}

main() {
    local windows_profile
    local windows_copilot_dir
    local managed_manifest
    local lock_dir

    if ! windows_profile="$(windows_user_profile_dir)"; then
        if [ -n "${DOTFILES_COPILOT_WINDOWS_PROFILE+x}" ]; then
            return 1
        fi
        echo "warning: skipping Windows Copilot skill sync because the Windows user profile could not be resolved." >&2
        return 0
    fi

    windows_copilot_dir="${windows_profile}/.copilot"
    WINDOWS_SKILLS_DIR="${windows_copilot_dir}/skills"
    managed_manifest="${windows_copilot_dir}/.dotfiles-managed-skills"
    lock_dir="${windows_copilot_dir}/.dotfiles-skill-sync.lock"

    if [ -L "${windows_copilot_dir}" ] ||
        { [ -e "${windows_copilot_dir}" ] && [ ! -d "${windows_copilot_dir}" ]; }; then
        echo "error: refusing to use an unrelated Windows Copilot path: ${windows_copilot_dir}" >&2
        return 1
    fi

    mkdir -p "${windows_copilot_dir}"
    acquire_sync_lock "${lock_dir}"
    trap cleanup_sync_workspace EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM

    preflight_windows_skills_sync \
        "${windows_copilot_dir}" \
        "${WINDOWS_SKILLS_DIR}" \
        "${managed_manifest}"

    mkdir -p "${WINDOWS_SKILLS_DIR}"
    SYNC_WORKSPACE="$(mktemp -d "${windows_copilot_dir}/.dotfiles-skill-sync.XXXXXX")" || {
        echo "error: unable to prepare Windows Copilot skill synchronization." >&2
        return 1
    }

    stage_copilot_skills "${SYNC_WORKSPACE}"
    apply_staged_windows_skills \
        "${WINDOWS_SKILLS_DIR}" \
        "${managed_manifest}" \
        "${SYNC_WORKSPACE}"
}

main "$@"
