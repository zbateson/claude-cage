# Guard: if we're being sourced just for function definitions, stop here
# This is used by run_with_network_namespace to get functions in subprocess
if [ "${CLAUDE_CAGE_SOURCING:-}" = "1" ]; then
    return 0 2>/dev/null || exit 0
fi

# Handle --help and --version early (before config loading)
if [ "$show_help" = true ]; then
    show_help
    exit 0
fi

if [ "$show_version" = true ]; then
    echo "claude-cage $CLAUDE_CAGE_VERSION"
    exit 0
fi

# Handle completion subcommand early (doesn't need config)
if [ "${1:-}" = "completion" ]; then
    case "${2:-}" in
        bash) output_bash_completion; exit 0 ;;
        zsh) output_zsh_completion; exit 0 ;;
        *)
            echo "Usage: claude-cage completion [bash|zsh]"
            echo "Output shell completion script for the specified shell."
            exit 1
            ;;
    esac
fi

# Handle install-completions subcommand early (doesn't need config)
if [ "${1:-}" = "install-completions" ]; then
    config_builder_install_completions
    exit $?
fi

if [ "${1:-}" = "add-launcher" ]; then
    add_launcher "${2:-}" "${3:-}"
    exit $?
fi

if [ "${1:-}" = "remove-launcher" ]; then
    remove_launcher "${2:-}"
    exit $?
fi

# Parse additional flags and subcommands
# Arguments we don't recognize get passed through to the launch command
test_mode=false
git_merge_mode=false
clean_mode=false
clean_all=false
cli_direct_mount=false
cli_scoped=false
cli_bring_dirty=false
cli_attach_session=""
cli_attach_session_mode=false
cli_launch=""
launch_given=false
passthrough_args=()
skip_next=false
expect_launch=false
after_separator=false
for i in "$@"; do
    if [ "$after_separator" = true ]; then
        passthrough_args+=("$i")
        continue
    fi
    if [ "$skip_next" = true ]; then
        skip_next=false
        continue
    fi
    if [ "$expect_launch" = true ]; then
        cli_launch="$i"
        expect_launch=false
        continue
    fi
    case "$i" in
        --) after_separator=true ;;
        --launch) expect_launch=true; launch_given=true ;;
        --launch=*) cli_launch="${i#--launch=}"; launch_given=true ;;
        --test) test_mode=true ;;
        --direct-mount) cli_direct_mount=true ;;
        --scoped) cli_scoped=true ;;
        --with-dirty) cli_bring_dirty=true ;;
        --dry-run) ;; # handled by helpers.sh
        --verbose|-v) ;; # handled by helpers.sh
        --debug) ;; # handled by helpers.sh
        git-merge) git_merge_mode=true ;;
        --force) cli_force=true ;;
        clean) clean_mode=true ;;
        --all) clean_all=true ;;
        --attach-session)
            cli_attach_session_mode=true
            # Check if next arg looks like a timestamp (not a flag)
            skip_next=false
            found_next=false
            for j in "$@"; do
                if [ "$found_next" = true ]; then
                    if [[ "$j" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}_[0-9]{2}-[0-9]{2}-[0-9]{2}$ ]]; then
                        cli_attach_session="$j"
                        skip_next=true
                    fi
                    break
                fi
                [ "$j" = "--attach-session" ] && found_next=true
            done
            ;;
        --attach-session=*) cli_attach_session_mode=true; cli_attach_session="${i#--attach-session=}" ;;
        *) passthrough_args+=("$i") ;;
    esac
done

if [ "$launch_given" = true ] && [ -z "$cli_launch" ]; then
    echo "Hold on now. --launch needs a command to run, like --launch copilot."
    exit 1
fi

# If in clean mode, treat passthrough args as session IDs
clean_sessions=()
if [ "$clean_mode" = true ] && [ ${#passthrough_args[@]} -gt 0 ]; then
    clean_sessions=("${passthrough_args[@]}")
    passthrough_args=()
fi

# If in git-merge mode, treat passthrough args as branch name
git_merge_branch=""
git_merge_all=false
git_merge_force=false
if [ "$git_merge_mode" = true ]; then
    if [ "$clean_all" = true ]; then
        git_merge_all=true
        clean_all=false  # don't let it bleed into clean mode
    fi
    if [ "${cli_force:-}" = true ]; then
        git_merge_force=true
    fi
    if [ ${#passthrough_args[@]} -gt 0 ]; then
        git_merge_branch="${passthrough_args[0]}"
        passthrough_args=()
    fi
fi

# Initialize and parse config
init_config "$@"

if [ -n "$cli_launch" ]; then
    cfg_launch="$cli_launch"
fi

# Check for direct mount mode (CLI flag, config, or non-git directory)
direct_mount_mode=false

# Direct mount explicitly requested via CLI or config
if [ "$cli_direct_mount" = true ] || [ "$cfg_directMount" = "true" ]; then
    direct_mount_mode=true
# Not a git repo - check allowNonGit setting
elif ! is_git_repo "$cfg_source"; then
    case "$cfg_allowNonGit" in
        "true")
            direct_mount_mode=true
            ;;
        "false")
            echo "Hold on there. This ain't a git repository."
            echo "And your config says allowNonGit = false."
            echo "Either initialize a git repo here, or change your config."
            exit 1
            ;;
        "unset"|*)
            echo "Hold on there. This ain't a git repository."
            echo "I can still sandbox it for you, but there won't be any git sync magic."
            echo ""
            if [ -t 0 ]; then
                if config_builder_prompt_yesno "Mount it directly and continue?" "y"; then
                    direct_mount_mode=true
                    echo ""
                    echo "To skip this prompt next time, add 'allowNonGit = true' to your config:"
                    echo "  /etc/claude-cage.conf           (system-wide)"
                    echo "  ~/.config/claude-cage/config    (user)"
                    echo ""
                else
                    echo "Alright, catch you later."
                    exit 0
                fi
            else
                echo "Run interactively to configure, or add allowNonGit = true to your config."
                exit 1
            fi
            ;;
    esac
fi

# Subdir auto-routing: if running from inside an existing git repo's subdir
# without --scoped, route cfg_source to the git root and stash the subpath so
# we can cd there inside the cage. Caged repos route silently; fresh repos
# prompt. Skips for direct-mount, explicit scoping, or non-git invocations.
cage_start_subdir=""
if [ "$direct_mount_mode" = false ] \
   && [ "$cli_scoped" != true ] \
   && [ "$cfg_git_scoped" != "true" ] \
   && is_git_repo "$cfg_source"; then
    _detected_git_root=$(get_git_root "$cfg_source")
    if [ -n "$_detected_git_root" ] && [ "$_detected_git_root" != "$cfg_source" ]; then
        _detected_subdir=$(get_scope_path "$cfg_source")
        _covering_scope=""
        if [ ! -d "$CLAUDE_CAGE_CACHE/intermediary$_detected_git_root" ]; then
            _covering_scope=$(find_covering_scope "$_detected_git_root" "$_detected_subdir") || true
        fi
        if [ -n "$_covering_scope" ]; then
            echo "Scoped cage detected for $_covering_scope/ — startin' it up."
            cfg_source="$_detected_git_root/$_covering_scope"
            cli_scoped=true
            if [ "$_detected_subdir" != "$_covering_scope" ]; then
                cage_start_subdir="${_detected_subdir#"$_covering_scope/"}"
            fi
        elif is_caged_repo "$_detected_git_root"; then
            echo "Caged repo detected at $_detected_git_root — startin' the cage there, droppin' you into $_detected_subdir/ inside."
            cfg_source="$_detected_git_root"
            cage_start_subdir="$_detected_subdir"
        elif [ -t 0 ]; then
            echo ""
            echo "You're in $cfg_source, inside a git repo at $_detected_git_root."
            echo "claude-cage ain't been run on this repo before."
            echo ""
            echo "What would you like?"
            echo "  1) Set up the whole repo (recommended, starts in $_detected_subdir/ inside the cage)"
            echo "  2) Scope this run to just $_detected_subdir (--scoped)"
            echo "  q) Quit"
            echo ""
            while true; do
                printf "Choice: "
                read -r _subdir_choice
                case "$_subdir_choice" in
                    1)
                        cfg_source="$_detected_git_root"
                        cage_start_subdir="$_detected_subdir"
                        break
                        ;;
                    2)
                        cli_scoped=true
                        break
                        ;;
                    q|Q) echo "Catch you later."; exit 0 ;;
                    *) echo "Pick 1, 2, or q." ;;
                esac
            done
        else
            echo "Hold on. You're in $cfg_source, inside an un-caged git repo at $_detected_git_root."
            echo "Run interactively to choose how to handle it, or pass --scoped to scope this run."
            exit 1
        fi
    fi
fi

# Compute scope_path early for commands that need it before main orchestration
scope_path=""
if [ "$cli_scoped" = true ] || [ "$cfg_git_scoped" = "true" ]; then
    scope_path=$(get_scope_path "$cfg_source")
fi

# Block --scoped when a broader intermediary already covers this scope
if [ -n "$scope_path" ] && check_broader_intermediary_exists "$cfg_source" "$scope_path"; then
    echo "Hold on. There's already a cage set up that covers this directory."
    echo "No need for --scoped — just run claude-cage from here without it."
    echo "Claude'll start focused in this directory automatically."
    exit 1
fi

# Handle git-merge early (doesn't need sandbox)
if [ "$git_merge_mode" = true ]; then
    if [ "$direct_mount_mode" = true ]; then
        echo "Can't do git-merge in direct mount mode. Nothin' to merge."
        exit 1
    fi
    manual_git_merge "$cfg_source" "$scope_path" "$git_merge_branch" "$git_merge_all" "$git_merge_force"
    exit 0
fi

# Handle clean mode
if [ "$clean_mode" = true ]; then
    cached_sessions=$(list_cached_sessions "$cfg_source")
    if [ -z "$cached_sessions" ]; then
        echo "No cached sessions found. Nothin' to clean."
        exit 0
    fi

    # Build session arrays from cached_sessions for lookups
    session_array=()
    session_sources=()
    while IFS=' ' read -r sid sbranch ssource sscope; do
        session_array+=("$sid")
        session_sources+=("$ssource")
    done <<< "$cached_sessions"

    if [ "$clean_all" = true ]; then
        # --all: remove all sessions
        echo "This will remove ALL cached sessions for: $cfg_source"
        echo ""
        echo "Sessions to be removed:"
        while IFS=' ' read -r sid sbranch ssource sscope; do
            work_dir=$(session_work_dir_by_scope "$CLAUDE_CAGE_CACHE/sessions/$sid" "$ssource" "$sscope")
            scope_label=""
            [ -n "$sscope" ] && scope_label=" ${_cyan}(scoped: $sscope)${_reset}"
            display=$(display_session_name "$sid")
            if is_work_dirty "$work_dir"; then
                echo -e "  $display  branch: $sbranch${scope_label} ${_yellow}(has uncommitted changes!)${_reset}"
            else
                echo -e "  $display  branch: $sbranch${scope_label}"
            fi
        done <<< "$cached_sessions"
        echo ""

        if ! config_builder_prompt_yesno "Are you sure you want to delete all these?" "n"; then
            echo "Alright, nothin' deleted."
            exit 0
        fi

        while IFS=' ' read -r sid sbranch ssource sscope; do
            echo ""
            echo "Cleaning session: $(display_session_name "$sid")"
            clean_session_cache "$ssource" "$sid"
        done <<< "$cached_sessions"

        echo ""
        echo "All clean."
        exit 0

    elif [ ${#clean_sessions[@]} -gt 0 ]; then
        # Session IDs specified as positional args.
        # Accept user-facing display names (default, session.N) by resolving
        # to cache ids; fall through to literal match for legacy timestamps.
        resolved_clean_sessions=()
        for csid in "${clean_sessions[@]}"; do
            resolved=""
            if resolved=$(resolve_session_name "$csid" "$cfg_source" 2>/dev/null); then
                :
            else
                resolved="$csid"
            fi
            if ! echo "$cached_sessions" | grep -q "^$resolved "; then
                echo "Session '$csid' not found in cache."
                echo ""
                echo "Available sessions:"
                while IFS=' ' read -r sid sbranch ssource sscope; do
                    scope_label=""
                    [ -n "$sscope" ] && scope_label=" ${_cyan}(scoped: $sscope)${_reset}"
                    echo -e "  $(display_session_name "$sid")  branch: $sbranch${scope_label}"
                done <<< "$cached_sessions"
                exit 1
            fi
            resolved_clean_sessions+=("$resolved")
        done
        clean_sessions=("${resolved_clean_sessions[@]}")

        if [ ${#clean_sessions[@]} -eq 1 ]; then
            # Single session: show details and confirm
            csid="${clean_sessions[0]}"
            # Look up source for this session
            clean_source="$cfg_source"
            for _ci in "${!session_array[@]}"; do
                if [ "${session_array[$_ci]}" = "$csid" ]; then
                    clean_source="${session_sources[$_ci]}"
                    break
                fi
            done

            clean_scope=$(echo "$cached_sessions" | awk -v sid="$csid" '$1 == sid { print $4; exit }')
            work_dir=$(session_work_dir_by_scope "$CLAUDE_CAGE_CACHE/sessions/$csid" "$clean_source" "$clean_scope")
            echo ""
            echo "This will remove the cache for session: $(display_session_name "$csid")"
            if is_work_dirty "$work_dir"; then
                echo ""
                echo -e "${_yellow}⚠️  WARNING: This session has uncommitted changes that will be lost!${_reset}"
            fi
            echo ""

            if ! config_builder_prompt_yesno "Are you sure?" "n"; then
                echo "Alright, nothin' deleted."
                exit 0
            fi

            clean_session_cache "$clean_source" "$csid"
            echo ""
            echo "Done. Session '$(display_session_name "$csid")' cleaned up."
        else
            # Multiple sessions: show list and single confirm
            echo ""
            echo "Sessions to be removed:"
            for csid in "${clean_sessions[@]}"; do
                clean_source="$cfg_source"
                for _ci in "${!session_array[@]}"; do
                    if [ "${session_array[$_ci]}" = "$csid" ]; then
                        clean_source="${session_sources[$_ci]}"
                        break
                    fi
                done
                _sbranch=$(echo "$cached_sessions" | awk -v sid="$csid" '$1 == sid { print $2; exit }')
                _sscope=$(echo "$cached_sessions" | awk -v sid="$csid" '$1 == sid { print $4; exit }')
                work_dir=$(session_work_dir_by_scope "$CLAUDE_CAGE_CACHE/sessions/$csid" "$clean_source" "$_sscope")
                scope_label=""
                [ -n "$_sscope" ] && scope_label=" ${_cyan}(scoped: $_sscope)${_reset}"
                display=$(display_session_name "$csid")
                if is_work_dirty "$work_dir"; then
                    echo -e "  $display  branch: $_sbranch${scope_label} ${_yellow}(has uncommitted changes!)${_reset}"
                else
                    echo -e "  $display  branch: $_sbranch${scope_label}"
                fi
            done
            echo ""

            if ! config_builder_prompt_yesno "Are you sure you want to delete these?" "n"; then
                echo "Alright, nothin' deleted."
                exit 0
            fi

            for csid in "${clean_sessions[@]}"; do
                clean_source="$cfg_source"
                for _ci in "${!session_array[@]}"; do
                    if [ "${session_array[$_ci]}" = "$csid" ]; then
                        clean_source="${session_sources[$_ci]}"
                        break
                    fi
                done
                echo ""
                echo "Cleaning session: $(display_session_name "$csid")"
                clean_session_cache "$clean_source" "$csid"
            done

            echo ""
            echo "All clean."
        fi
        exit 0

    else
        # Interactive selection
        echo "Which session cache do you want to remove?"
        echo ""
        idx=1
        while IFS=' ' read -r sid sbranch ssource sscope; do
            work_dir=$(session_work_dir_by_scope "$CLAUDE_CAGE_CACHE/sessions/$sid" "$ssource" "$sscope")
            scope_label=""
            [ -n "$sscope" ] && scope_label=" ${_cyan}(scoped: $sscope)${_reset}"
            display=$(display_session_name "$sid")
            if is_work_dirty "$work_dir"; then
                echo -e "  $idx) $display  branch: $sbranch${scope_label} ${_yellow}(has uncommitted changes!)${_reset}"
            else
                echo -e "  $idx) $display  branch: $sbranch${scope_label}"
            fi
            idx=$((idx + 1))
        done <<< "$cached_sessions"
        echo "  a) Remove all sessions"
        echo "  q) Cancel"
        echo ""

        while true; do
            printf "Choice: "
            read -r choice
            if [ "$choice" = "q" ] || [ "$choice" = "Q" ]; then
                echo "Alright, nothin' deleted."
                exit 0
            fi
            if [ "$choice" = "a" ] || [ "$choice" = "A" ] || [ "$choice" = "all" ]; then
                # Confirm and delete all
                echo ""
                if ! config_builder_prompt_yesno "Are you sure you want to delete all sessions?" "n"; then
                    echo "Alright, nothin' deleted."
                    exit 0
                fi
                while IFS=' ' read -r sid sbranch ssource sscope; do
                    echo ""
                    echo "Cleaning session: $(display_session_name "$sid")"
                    clean_session_cache "$ssource" "$sid"
                done <<< "$cached_sessions"
                echo ""
                echo "All clean."
                exit 0
            fi
            if [[ "$choice" =~ ^[0-9]+$ ]] && [ "$choice" -ge 1 ] && [ "$choice" -le ${#session_array[@]} ]; then
                selected_session="${session_array[$((choice-1))]}"
                selected_source="${session_sources[$((choice-1))]}"
                selected_scope=$(echo "$cached_sessions" | awk -v sid="$selected_session" '$1 == sid { print $4; exit }')
                work_dir=$(session_work_dir_by_scope "$CLAUDE_CAGE_CACHE/sessions/$selected_session" "$selected_source" "$selected_scope")

                echo ""
                echo "This will remove the cache for session: $(display_session_name "$selected_session")"
                if is_work_dirty "$work_dir"; then
                    echo ""
                    echo -e "${_yellow}⚠️  WARNING: This session has uncommitted changes that will be lost!${_reset}"
                fi
                echo ""

                if ! config_builder_prompt_yesno "Are you sure?" "n"; then
                    echo "Alright, nothin' deleted."
                    exit 0
                fi

                clean_session_cache "$selected_source" "$selected_session"
                echo ""
                echo "Done. Session '$(display_session_name "$selected_session")' cleaned up."
                exit 0
            fi
            echo "Pick a number, 'a' to remove all, or 'q' to quit."
        done
    fi
fi

# Check isolation tool is available
if [ "$cfg_mode" = "docker" ]; then
    check_docker
else
    check_bwrap
    # Check slirp4netns and user namespaces if network filtering is enabled
    if [ "$cfg_networkMode" != "disabled" ] && [ -n "$cfg_networkMode" ]; then
        check_userns
        check_slirp4netns
        check_iptables
    fi
fi

# Clean up any orphaned hooks from crashed sessions (git mode only)
if [ "$direct_mount_mode" = false ] && is_git_repo "$cfg_source"; then
    cleanup_orphaned_hooks "$cfg_source"
    cleanup_stale_caged_links "$cfg_source"
    repos_list_clean_orphans "$cfg_source" 2>/dev/null || true
fi

# Show banner if enabled
if [ "$cfg_showBanner" = "true" ]; then
    print_banner
fi

# Start session logging (captures config display, setup, and sync activity)
start_session_log "$CLAUDE_CAGE_CACHE/logs"

# Display parsed config - show config sources
echo "Configuration loaded from:"
for cfg in "${config_files[@]}"; do
    if [ -f "$cfg" ]; then
        echo "  $cfg"
    fi
done
echo ""
echo "  Version:       $CLAUDE_CAGE_VERSION"
echo "  Project:       $cfg_project"
echo "  Source:        $cfg_source"
echo "  Mode:          $cfg_mode"
echo "  Launch:        $cfg_launch"
if [ "$direct_mount_mode" = false ]; then
    echo "  Auto-sync:     $cfg_autoSync"
    echo "  Sync active:   $cfg_syncActiveBranch"
    if [ "$cli_bring_dirty" = true ]; then
        echo "  Bring dirty:   true (--with-dirty)"
    else
        echo "  Bring dirty:   $cfg_bringDirty"
    fi
    echo "  Isolated:      $cfg_isolated"
    if [ -n "$scope_path" ]; then
        echo "  Scoped to:     $scope_path"
    fi
fi
echo "  Network mode:  $cfg_networkMode"
resolve_clipboard_modes
echo "  Clipboard:     $(describe_clipboard_modes)"

if [ "$direct_mount_mode" = false ] && [ ${#cfg_display_lines[@]} -gt 0 ]; then
    echo ""
    echo "Excludes by source:"
    for line in "${cfg_display_lines[@]}"; do
        IFS='|' read -r source patterns <<< "$line"
        echo "  [$source] $patterns"
    done
fi

if [ ${#cfg_mounts[@]} -gt 0 ]; then
    echo ""
    echo "Additional mounts:"
    for mount_entry in "${cfg_mounts[@]}"; do
        IFS='|' read -r mount_source mount_dest <<< "$mount_entry"
        if [ "$mount_source" = "$mount_dest" ]; then
            echo "  $mount_source"
        else
            echo "  $mount_source -> $mount_dest"
        fi
    done
fi

if [ "$direct_mount_mode" = false ] && [ ${#cfg_carry_entries[@]} -gt 0 ]; then
    echo ""
    echo "Carry files (copied at startup/exit):"
    for _entry in "${cfg_carry_entries[@]}"; do
        IFS='|' read -r _src _dest <<< "$_entry"
        if [ "$_src" = "$_dest" ]; then
            echo "  $_src"
        else
            echo "  $_src -> $_dest"
        fi
    done
fi

echo ""

# Set up paths and git-related state (or skip for non-git mode)
source_branch=""
PIPE_LISTENER_PID=""
intermediary_dir=""
work_dir=""
session_work_root=""
intermediary_root=""
pipe_path=""
project_path="$cfg_source"

if [ "$direct_mount_mode" = true ]; then
    # Direct mount mode: mount source directory directly (no git sync)
    echo -e "${_cyan}Direct mount mode. Changes go straight to source.${_reset}"
    echo ""

    # Use source path directly - no intermediary or work dir needed
    work_dir="$cfg_source"
    session_work_root=$(dirname "$cfg_source")

    # Finalize session log with a session ID
    [ -z "$CLAUDE_CAGE_SESSION" ] && CLAUDE_CAGE_SESSION=$(date +%Y-%m-%d_%H-%M-%S)
    finalize_session_log "$CLAUDE_CAGE_SESSION"

else
    # Git mode: full cage setup with intermediary and work directories

    # Capture source branch before creating intermediary (for sync targeting)
    source_branch=$(get_source_branch "$cfg_source")
    if [ -z "$source_branch" ]; then
        echo "Hold on. Can't figure out what branch you're on."
        echo "You need to be on a branch (not detached HEAD) for auto-sync to work."
        if [ "$cfg_autoSync" = "true" ]; then
            echo "Either switch to a branch or disable autoSync in your config."
            exit 1
        fi
    fi

    # Check for pending patches from previous runs (interactive)
    pending_branches=$(list_pending_patch_branches "$cfg_source")
    if [ -n "$pending_branches" ]; then
        handle_pending_patches "$cfg_source"
        if [ "$PENDING_PATCHES_RESULT" = "quit" ]; then
            echo "Catch you later."
            exit 0
        fi
    fi

    intermediary_dir=$(get_scoped_intermediary_path "$cfg_source" "$scope_path")
    intermediary_root=$(get_intermediary_root)

    # Checked on every start, not just when a rebuild is already planned: a
    # reused cage would otherwise keep files that were since excluded.
    excludes_changed=false
    if [ "$dry_run" != true ] && intermediary_excludes_changed "$intermediary_dir" "$cfg_exclude"; then
        excludes_changed=true
        _other_active=false
        if has_other_sessions "$cfg_source"; then
            _other_active=true
        fi
        guard_exclude_rebuild "$cfg_source" "$intermediary_dir" "$_other_active"
    fi

    # Session selection: routes between default and per-project alternates.
    # When cfg_isolated=true (or a <project-key>-isolated cache already exists
    # for this project), select_session sticks the project in a dedicated
    # 'isolated' session and forces cfg_isolated=true so the mount code skips
    # default's cross-project tree entirely.
    select_session "$cfg_source"

    export CLAUDE_CAGE_SESSION

    # Finalize session log with the selected session ID
    finalize_session_log "$CLAUDE_CAGE_SESSION"

    # Now compute paths using the selected session
    work_dir=$(get_scoped_work_path "$cfg_source" "$scope_path")
    # Cross-project visibility always goes through default's work tree. When
    # we're in an alternate, the project's own path is overlaid below (via the
    # first CAGE_WORK_PROJECTS entry) so the project sees its isolated copy
    # while other projects come from default.
    session_work_root=$(get_default_work_root)
    pipe_path=$(get_pipe_path "$cfg_source")

    # Check for other active sessions before doing anything destructive
    other_session_active=false
    if has_other_sessions "$cfg_source"; then
        other_session_active=true
    fi

    # Register our session early (before any destructive operations)
    register_session "$cfg_source"

    if [ "$dry_run" != true ]; then
        compact_commit_map "$(get_commit_map_path "$intermediary_dir")"
    fi

    # Check if existing cage is in sync with source
    cage_state=$(check_cage_state "$cfg_source" "$intermediary_dir" "$work_dir")
    if [ "$excludes_changed" = true ]; then
        cage_state="excludes_changed"
    fi

    case "$cage_state" in
        "in_sync")
            echo "Pickin' up where we left off."
            # Current branch is in sync, but other branches may have new commits
            if catchup_intermediary_branches "$cfg_source" "$intermediary_dir"; then
                # Branches were updated - refresh work dir's remote-tracking refs
                git -C "$work_dir" fetch "$intermediary_dir" '+refs/heads/*:refs/remotes/origin/*' --quiet 2>/dev/null || true
            fi
            # Reused work dirs keep whatever branch they last had checked out.
            # When the user has switched source to a different branch since
            # last time, realign the cage so it opens where they expect.
            # Skip when sharing a live cage with another session/attach — we'd
            # be yanking HEAD out from under them.
            if [ "$other_session_active" = false ] && [ "$cli_attach_session_mode" != true ]; then
                src_branch=$(get_source_branch "$cfg_source")
                work_branch=$(git -C "$work_dir" branch --show-current 2>/dev/null)
                if [ -n "$src_branch" ] && [ -n "$work_branch" ] && [ "$src_branch" != "$work_branch" ]; then
                    if is_work_dirty "$work_dir"; then
                        echo "Source is on '$src_branch' but the cage is on '$work_branch' with uncommitted changes — leavin' it be."
                    elif git -C "$work_dir" rev-parse --verify "$src_branch" >/dev/null 2>&1 \
                        || git -C "$work_dir" rev-parse --verify "origin/$src_branch" >/dev/null 2>&1; then
                        echo "Source is on '$src_branch' — switchin' the cage over from '$work_branch'."
                        run_quiet git -C "$work_dir" checkout --quiet "$src_branch"
                    fi
                fi
            fi
            ;;
        "needs_work_dir")
            if [ "$other_session_active" = true ] && [ "$cli_attach_session_mode" = true ]; then
                echo "Attachin' to active session's workspace."
            else
                echo "Intermediary exists but work dir is gone. Rebuildin' workspace..."
                create_intermediary_clone "$cfg_source" "$scope_path"
            fi
            ;;
        "stale_work")
            if [ "$other_session_active" = true ]; then
                echo "This cage was cloned from an older build of the intermediary, but another session's runnin'. Joinin' it as-is."
            else
                echo "This cage was cloned from an older build of the intermediary. Settin' it up fresh..."
                create_intermediary_clone "$cfg_source" "$scope_path"
            fi
            ;;
        "needs_update")
            if [ "$other_session_active" = true ]; then
                echo "Source moved ahead, but another session's runnin'. Joinin' the existing cage."
            else
                echo "Source moved ahead. Catchin' up..."
                create_intermediary_clone "$cfg_source" "$scope_path"
            fi
            ;;
        "no_cage"|"excludes_changed"|*)
            # No usable cage: create fresh (rebuilds a stale intermediary)
            create_intermediary_clone "$cfg_source" "$scope_path"
            ;;
    esac

    # Copy dirty source files into the cage if explicitly opted in.
    # Off by default so the cage starts from a predictable, committed state.
    bring_dirty=false
    if [ "$cli_bring_dirty" = true ] || [ "$cfg_bringDirty" = "true" ]; then
        bring_dirty=true
    fi
    if [ "$cli_attach_session_mode" != true ] && \
       ! is_work_dirty "$work_dir" && \
       source_has_carryable_dirty "$cfg_source" "${scope_path:-}" "$cfg_exclude"; then
        if [ "$bring_dirty" = true ]; then
            copy_dirty_files_to_work "$cfg_source" "$work_dir" "${scope_path:-}" "$cfg_exclude"
        else
            echo ""
            echo "Source has uncommitted changes — leavin' 'em out of the cage."
            echo "Run with --with-dirty (or set bringDirty = true) to bring 'em in."
        fi
    fi

    # Copy carry files (gitignored files that should persist across sessions)
    if [ ${#cfg_carry_entries[@]} -gt 0 ] && \
       [ "$cli_attach_session_mode" != true ] && \
       ! is_work_dirty "$work_dir"; then
        copy_carry_files "to_work" "$cfg_source" "$work_dir" "${scope_path:-}" "$cfg_carry"
        # Without .caged/, a carry edit that can't go back to source (source
        # changed too) has nowhere to land and is lost on teardown.
        if [ "$cfg_createCagedDir" != "true" ]; then
            echo ""
            echo "Heads up: createCagedDir is off. If source changes a carry file while the cage edits it too, the cage's edits get lost."
            echo "  Set createCagedDir = true to park 'em in .caged/carry/<session>/ instead."
        fi
    fi

    # Set up .caged/ symlinks if enabled
    if [ "$cfg_createCagedDir" = "true" ]; then
        setup_caged_symlinks "$cfg_source" "$scope_path"
    fi

    # Source → intermediary hooks: always installed
    setup_source_post_commit "$cfg_source" "$cfg_exclude" "$intermediary_dir"
    setup_source_post_merge "$cfg_source" "$cfg_exclude" "$intermediary_dir"

    # Cage → source via pipe: only when autoSync enabled
    if [ "$cfg_autoSync" = "true" ]; then
        setup_git_hooks "$cfg_source" "$intermediary_dir" "$pipe_path"
    fi

    # Set up work repo pre-commit hook:
    # - Block merges in scoped intermediaries (unreliable without full tree)
    # - Block force-added ignored files if configured (default: true)
    if [ "$cfg_git_blockForceAdd" = "true" ] || [ -n "$scope_path" ]; then
        setup_work_pre_commit "$work_dir" "$scope_path"
    fi
fi

# Pre-resolve domains for network filtering (so warnings appear before sandbox info)
pre_resolved_allow_ips=""
pre_resolved_block_ips=""
domains_pre_resolved=false
if [ "$cfg_networkMode" != "disabled" ] && [ -n "$cfg_networkMode" ]; then
    [ -n "$cfg_allow_domains" ] && pre_resolved_allow_ips=$(resolve_domains_for_docker "$cfg_allow_domains")
    [ -n "$cfg_block_domains" ] && pre_resolved_block_ips=$(resolve_domains_for_docker "$cfg_block_domains")
    domains_pre_resolved=true
fi

echo ""
echo "============================================"
echo ""
echo "Inside sandbox:"
echo "  $project_path              (working dir)"
if [ "$direct_mount_mode" = false ]; then
    echo "  /run$intermediary_dir      (git origin)"
    echo "  $(display_session_name "$CLAUDE_CAGE_SESSION")              (session)"
fi
echo ""

# Start pipe listener if autoSync enabled (git mode only)
if [ "$direct_mount_mode" = false ] && [ "$cfg_autoSync" = "true" ]; then
    start_pipe_listener "$cfg_source" "$intermediary_dir" "$pipe_path" "$verbose"
fi

# Set up cleanup handler for signals
cleanup_on_exit() {
    local exit_code=$?
    # A shell in the cage's PID namespace can't see our process group to hand
    # the terminal back, so stty here would stop us from the background.
    trap '' TTOU
    # Ensure terminal is usable if interrupted during confirmation prompt
    [ -c /dev/tty ] && stty echo icanon </dev/tty 2>/dev/null || true
    # Skip cleanup if sandbox never launched (user quit at confirmation)
    [ "${sandbox_launched:-false}" = false ] && exit $exit_code
    stop_clipboard_listener
    cleanup_clipboard_dir
    # Only run cleanup for git mode
    if [ "$direct_mount_mode" = false ]; then
        # Carry edits back to source, or to .caged/carry/<session>/ when
        # source changed during the session.
        if [ ${#cfg_carry_entries[@]} -gt 0 ] && [ -d "$work_dir" ]; then
            copy_carry_files "from_cage" "$cfg_source" "$work_dir" "${scope_path:-}" "$cfg_carry"
        fi
        # Always unregister our session
        unregister_session "$cfg_source"
        # Decide if the cage is safe to drop. Clean tree without unpushed
        # commits is always safe. A dirty tree is also safe if every dirty
        # file matches the source on disk — source already has it all.
        local can_clean=false dirty_matched=false
        if [ -d "$work_dir/.git" ] && ! work_has_unpushed "$work_dir"; then
            if ! is_work_dirty "$work_dir"; then
                can_clean=true
            elif work_matches_source_dirty "$cfg_source" "$work_dir" "${scope_path:-}" "$cfg_exclude"; then
                can_clean=true
                dirty_matched=true
            fi
        fi

        # Canonical sessions (default + <project-key>-isolated) are preserved
        # on clean exit so reuse and project-state continuity work. Alternates
        # (<project-key>-N) are torn down on clean exit so the slot recycles.
        _is_canonical=false
        case "$CLAUDE_CAGE_SESSION" in
            default|*-isolated) _is_canonical=true ;;
        esac

        if [ "$_is_canonical" = false ]; then
            # Alternate exit: clean → tear the whole alternate down; dirty →
            # leave it so the next startup finds it and prompts. Slot recycles
            # once every alternate for this project has gone.
            if [ "$can_clean" = true ] && [ -d "$work_dir/.git" ]; then
                local _display_name
                _display_name=$(display_session_name "$CLAUDE_CAGE_SESSION")
                rm -rf "$CLAUDE_CAGE_CACHE/sessions/$CLAUDE_CAGE_SESSION"
                rm -rf "$CLAUDE_CAGE_RUNTIME/sessions/$CLAUDE_CAGE_SESSION"
                local _log_file="$CLAUDE_CAGE_CACHE/logs/$CLAUDE_CAGE_SESSION.log"
                [ -f "$_log_file" ] && rm -f "$_log_file"
                local _alt_git_root
                _alt_git_root=$(get_git_root "$cfg_source") || true
                if [ -n "$_alt_git_root" ]; then
                    [ -d "$_alt_git_root/.caged/sessions/$_display_name" ] && \
                        rm -rf "$_alt_git_root/.caged/sessions/$_display_name"
                    [ -d "$_alt_git_root/.caged/sessions/$CLAUDE_CAGE_SESSION" ] && \
                        rm -rf "$_alt_git_root/.caged/sessions/$CLAUDE_CAGE_SESSION"
                fi
                [ "$dirty_matched" = true ] && \
                    echo "Alternate $_display_name was just trackin' source — clearin' it out."
            elif [ -d "$work_dir/.git" ]; then
                local _reasons
                _reasons=$(describe_unsaved_work "$work_dir")
                echo ""
                echo "Alternate $(display_session_name "$CLAUDE_CAGE_SESSION") has $_reasons — leavin' it around for pickup."
                echo "Run 'claude-cage clean' to wipe it later."
            fi
        elif has_other_sessions "$cfg_source" && [ -d "$work_dir/.git" ]; then
            if [ "$can_clean" = true ]; then
                cleanup_current_session_workdir "$cfg_source"
                [ "$dirty_matched" = true ] && \
                    echo "Cage's dirty files all match your source — clearin' it out."
            else
                local _reasons
                _reasons=$(describe_unsaved_work "$work_dir")
                echo ""
                echo "This cage's got $_reasons — leavin' it around so nothin' gets lost."
                echo "Run 'claude-cage clean' to sort it out later."
            fi
        elif [ -d "$work_dir/.git" ] && [ "$dirty_matched" = true ]; then
            cleanup_current_session_workdir "$cfg_source"
            echo "Cage's dirty files all match your source — clearin' it out."
        fi
        # Deferred cleanup: if this scoped intermediary is now superseded
        if [ -n "${scope_path:-}" ]; then
            maybe_cleanup_superseded_intermediary "$cfg_source" "$scope_path"
        fi
        if [ -n "$PIPE_LISTENER_PID" ]; then
            stop_pipe_listener "$PIPE_LISTENER_PID"
            cleanup_pipe "$pipe_path"
        fi
        cleanup_source_hooks "$cfg_source"
    fi
    append_session_log ""
    append_session_log "=== Session ended at $(date '+%Y-%m-%d %H:%M:%S') (exit code: $exit_code) ==="
    exit $exit_code
}
trap cleanup_on_exit EXIT INT TERM

# Determine what to run
launch_args=()
if [ "$test_mode" = true ]; then
    # Test mode: drop into interactive shell
    launch_msg="Droppin' you into a shell for testing..."
else
    # The sandbox runs this as one string through bash -c, so passthrough
    # args are shell-quoted to reach the launch command intact.
    launch_cmd="$cfg_launch"
    if [ ${#passthrough_args[@]} -gt 0 ]; then
        printf -v quoted_args ' %q' "${passthrough_args[@]}"
        launch_cmd+="$quoted_args"
    fi
    launch_args=("$launch_cmd")
    launch_msg="Launchin': $launch_cmd"
fi

echo "$launch_msg"

if [ "$cfg_networkMode" != "disabled" ] && [ -n "$cfg_networkMode" ]; then
    echo "Network filtering enabled (mode: $cfg_networkMode)"
fi

# Show info messages last, right before entering sandbox
# Docker mode prints these from inside the container (after package installs)
if [ "$cfg_mode" != "docker" ]; then
    if [ "$direct_mount_mode" = true ]; then
        echo ""
        echo -e "${_cyan}⚠️  Direct mount: Changes are made directly to source files.${_reset}"
    elif [ "$cfg_autoSync" != "true" ]; then
        echo ""
        echo -e "${_cyan}⚠️  Auto-sync is OFF. All branches need manual sync.${_reset}"
        echo -e "${_cyan}   To bring changes back to source, run: ${_white}claude-cage git-merge${_reset}"
    elif [ "$cfg_syncActiveBranch" != "true" ]; then
        echo ""
        echo -e "${_cyan}⚠️  Auto-sync is ON for other branches. For $source_branch, use: ${_white}claude-cage git-merge${_reset}"
    fi

    echo ""
    echo -e "${_cyan}⚠️  Inside the sandbox, 10.0.2.2 maps to host 127.0.0.1${_reset}"
fi

# Show confirmation prompt (unless hidden)
if [ "$cfg_hideConfirmationPrompt" != "true" ]; then
    echo ""
    echo "To skip this prompt, set hideConfirmationPrompt = true in your config."
    printf "Press any key to continue (q/Esc to quit)..." >/dev/tty
    key=$(bash -c 'read -n 1 -s -r k </dev/tty; printf "%s" "$k"') || true
    echo "" >/dev/tty
    if [ "$key" = "q" ] || [ "$key" = "Q" ] || [ "$key" = $'\x1b' ]; then
        echo "Alright, puttin' the bird back in the hangar."
        exit 0
    fi
fi

# Restore original fds so sandbox TUI doesn't go through tee
restore_original_fds
append_session_log ""
append_session_log "=== Sandbox launched at $(date '+%Y-%m-%d %H:%M:%S') ==="

sandbox_launched=true
if clipboard_enabled; then
    setup_clipboard_dir
    if [ "$dry_run" != true ]; then
        start_clipboard_listener
    fi
fi
if [ "$cfg_mode" = "docker" ]; then
    run_in_docker "$intermediary_root" "$session_work_root" "$intermediary_dir" "$work_dir" "$pipe_path" "$project_path" "${launch_args[@]}"
else
    # Use network-isolated bwrap if network filtering is enabled
    if [ "$cfg_networkMode" != "disabled" ] && [ -n "$cfg_networkMode" ]; then
        run_in_bwrap_with_network "$intermediary_root" "$session_work_root" "$intermediary_dir" "$work_dir" "$pipe_path" "$project_path" "${launch_args[@]}"
    else
        run_in_bwrap "$intermediary_root" "$session_work_root" "$intermediary_dir" "$work_dir" "$pipe_path" "$project_path" "${launch_args[@]}"
    fi
fi

# Cleanup is handled by the trap (cleanup_on_exit)
