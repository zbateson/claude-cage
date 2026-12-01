# CLAUDE.md

Lightweight sandboxed git workflow for Claude Code. Creates an isolated copy of your project (excluding sensitive files) via git fast-export/fast-import, syncs changes back via format-patch/git-am. No sudo required. Supports bwrap (Linux/WSL2) and Docker (all platforms) sandbox modes. Network filtering via iptables (optional).

## Architecture

```
Source Project                    ~/.cache/.../intermediary        ~/.cache/.../work
(your actual repo)                (bare repo, shared)              (Claude's workspace)
       │                                   │                              │
       │  fast-export + pathspec excludes   │     git clone                │
       │  (excludes stripped, N commits)   │                              │
       └──────────────────────────────────>│──────────────────────────────>
                                           │                              │
                                           │<────── git push ─────────────┤
                                           │     (Claude commits)         │
                                           │                              │
       │<──── format-patch/git-am ─────────┤                              │
       │     (via named pipe)              │                              │
```

### Three-Repository Model

1. **Source** — Your actual project with full git history
2. **Intermediary** (`~/.cache/claude-cage/intermediary/<project-path>/`) — Persistent bare repo with real commit history (configurable depth). Excluded file content is filtered via `:(exclude,glob)` pathspec during fast-export. Acts as a buffer: Claude's git remote points here, not your source. Post-receive hook triggers sync to source via named pipe. Persistent across sessions, only rebuilt when exclude patterns change.
3. **Work** (`~/.cache/claude-cage/sessions/<timestamp>/work/<project-path>/`) — Clone of intermediary where Claude works. Per-session (timestamp-identified), allowing concurrent sessions.

The intermediary is created by `create_intermediary_clone()` using `git fast-export` with `:(exclude,glob)` pathspec piped into `git fast-import`. Key properties:
- **1:1 commit mapping**: Every source commit maps to exactly one intermediary commit (or `0` for excluded-only commits)
- **Incremental updates**: Existing intermediaries updated via `--import-marks`/`--export-marks`
- **Exclude hash tracking**: Intermediary rebuilt automatically if exclude patterns change (see Rebuild Guards)

Inside the sandbox, work directories are mounted at their original paths, intermediaries at `/run<intermediary-path>`.

bwrap unshares the user, PID, IPC and UTS namespaces. The user namespace maps to the real UID, so without the PID namespace the cage could read and signal every host process the user owns. bwrap stays PID 1 (no `--as-pid-1`). An interactive shell inside can't see claude-cage's process group, so it can't hand the terminal back on exit; `cleanup_on_exit` ignores SIGTTOU so its `stty` isn't stopped from the background. The network namespace is only unshared in `allowlist`/`blocklist` mode: `disabled` shares the host's, including localhost services and abstract Unix sockets, which no mount can hide.

## Source Files

| File | Purpose |
|------|---------|
| `src/header.sh` | Shebang and script header |
| `src/helpers.sh` | `run`, `run_quiet`, color codes, dry-run support |
| `src/banner.sh` | ASCII art banner (print_banner) |
| `src/config-builder.sh` | Interactive config generator when no config exists |
| `src/config.sh` | Lua-based config parsing (system, user, includeIf, local) |
| `src/git-clone.sh` | `create_intermediary_clone()`, `build_exclude_pathspecs()` — bare repo via fast-export/fast-import with pathspec excludes |
| `src/git-hooks.sh` | Git hooks for communication pipe and commit sync |
| `src/git-patches.sh` | Failed patch recovery: save, list, interactive apply |
| `src/git-sync.sh` | `sync_to_source()`, `copy_carry_files()`, pipe listener, manual merge |
| `src/network.sh` | Network isolation via slirp4netns/iptables |
| `src/clipboard.sh` | Clipboard go-between: mode resolution, cage-side stand-ins, host listener |
| `src/mounts.sh` | Shared mount logic for bwrap and docker |
| `src/bwrap.sh` | `run_in_bwrap()` — bubblewrap sandbox |
| `src/docker.sh` | `run_in_docker()` — Docker container sandbox |
| `src/main.sh` | Entry point — wires everything together |

## Build

```bash
make        # Concatenates src/*.sh → dist/claude-cage (dependency order)
make clean  # Remove built file
make VERSION=v1.2.3  # Override the detected version
```

The version lives only in git tags. `make` substitutes `git describe --tags --always --dirty` (or `unknown` without git) for `@VERSION@` in `src/header.sh`. `dist/.version` is a stamp rewritten only when that string changes, so a new tag or commit rebuilds even when no source changed. Release builds run from a `v*` tag push with a full checkout (`fetch-depth: 0`) so the tag is present. Inside the cage there are no tags, so builds there show a bare commit hash.

## Sync Mechanism

### Outbound (Claude → Source)

When `autoSync = true` (default): Claude commits + pushes → intermediary's `post-receive` hook writes to named pipe → pipe listener calls `sync_to_source()` → walks `oldrev..newrev`, skips commits already in mapping (loop prevention), applies each via `git format-patch` + `git am --3way` (same branch) or temp-index + `git update-ref` (user switched branches). New branches created on source from mapped parent. If user is on the target branch and `syncActiveBranch` is not `true`: skip (suggest `claude-cage git-merge`). With `syncActiveBranch`: stash/apply/pop cycle around the sync.

**Divergence guard.** Before applying, `sync_to_source` compares source's branch HEAD to `commit_map[oldrev]` (the source commit the cage believes its parent is at). Mismatch means source has moved independently — usually a hook on the source side failed to sync earlier commits. The guard bails with a clear "source ahead by N / behind / unrelated" message instead of silently splicing the cage's commits onto an unexpected base via `--3way`. Two exceptions let the sync proceed:

- **Excluded-only gap.** If the gap between expected and actual source HEAD is composed entirely of commits already mapped to `0` in `commit_map` (excluded-only), the cage was told to ignore them — no real divergence.
- **Strictly-behind auto-recovery.** When source is a strict ancestor of `commit_map[oldrev]` (source missed N commits the cage already synced once), the guard looks up source's actual HEAD via `_find_intermediary_for_source_head` — walks the intermediary branch's first-parent chain for a commit whose `commit_map` entry equals source HEAD. If found, that's the real base: `oldrev` is rewritten to it, the commits range is recomputed, and the sync proceeds with a "Source was behind by N commit(s) — catchin' up." note. If source HEAD has no `commit_map` entry, recovery can't safely guess a base and the guard still bails (`behind the cage (no map for source HEAD ...)`).

**Unsynced oldrev.** A push made with no listener running (for example from another open session) leaves its commits unmapped, so the next push's `oldrev` has no `commit_map` entry to compare against. `_find_last_synced_ancestor` walks `oldrev`'s first-parent chain to the nearest commit with a real source equivalent. That commit becomes `oldrev` before the checks above run, so the skipped commits join the range ("Source missed N earlier commit(s)") and a source that moved independently still trips the guard. With no synced ancestor, nothing changes.

Recovery paths when the guard fires: `claude-cage git-merge --force` (opts in to the `--3way` apply on top of source's actual HEAD) or `claude-cage clean --all` (start over). `--force` sets `cfg_forceMerge=true` which makes `sync_to_source` skip the guard. Independently, `_sync_branch_to_source` (the path `claude-cage git-merge` uses, force or not) prefers `_find_intermediary_for_source_head` over `_find_last_mapped_on_branch` when computing its base — without that, a drifted source would silently lose every commit between source's mapped HEAD and the latest-mapped commit on the branch.

### Inbound (Source → Intermediary)

Source `post-commit` / `post-merge` hooks fire → check commit mapping (skip if already mapped) → call `claude-cage-sync-commit` helper → non-merge commit with no in-scope changes (`git diff-tree --quiet` with the pathspecs) is excluded-only, mapped to `0` → otherwise `git fast-export --full-history --sparse --show-original-ids -1 <hash>` with pathspec excludes to temp file → refuse if the exported `original-oid` isn't `<hash>` → `git fast-import` into a scratch ref → fast-forward the branch to it (side commits a later merge brings in leave the branch alone) → update marks + commit mapping. Claude runs `git pull` when ready.

**Why the fast-export flags matter.** `fast-export -1` picks its commit via a revision walk that skips already-marked commits and, with a pathspec, simplifies away merges whose filtered tree matches a parent and commits with no in-scope changes. Without `--full-history --sparse`, those land the walk on the newest *unmarked* ancestor, and the marks-gap path then grafts that old commit's full tree onto the branch. The helper also imports from a marks copy without the commit's own mark, so a commit left marked by an earlier failed import is re-exported rather than skipped.

### Sessions

One canonical shared session named `default` lives at `$CACHE/sessions/default/`. Every project joins it by, well, default. The rare case where this project is already running in `default` falls back to a **per-project alternate** at `$CACHE/sessions/<project-key>-<N>/` (`<project-key>` is `<basename>-<6-hex-md5-of-source>`). `N` is picked at allocation time by scanning existing `<project-key>-*` dirs and taking `max(N) + 1` (or `2` if none) — no persistent counter, so slots recycle once every alternate has exited. The atomic claim is via `mkdir`; concurrent racers retry on the next available `N`.

`select_session` (`src/git-clone.sh`) collapses the whole flow to a single decision: `--attach-session` resolves a user-facing name (`default`, `session.N`, or a legacy timestamp) to its cache id; otherwise check whether `default` has a live PID for this `source_dir`; if not, land in `default`; if so, prompt over inactive dirty alternates for the project (or allocate a fresh one).

PID-based session tracking still lives at `$XDG_RUNTIME_DIR/claude-cage/sessions/<session-id>/<pid>` (file content = `source_dir`). `session_is_active_for_source` is the source-scoped liveness check.

Display layer: every user-facing surface (`Joinin'…`, dirty prompt, `claude-cage clean` listings, `.caged/sessions/<name>/`, completions) renders via `display_session_name`, which maps `default` → `default`, `<project-key>-<N>` → `session.<N>`, and passes anything else (legacy timestamps, unknown formats) through unchanged.

**Cleanup contract.** Default's work dir is preserved on clean exit for reuse next time (existing match-clean tear-down still applies for dirty-matching-source). Alternates are ephemeral: clean exit (or dirty-matching-source) tears the whole alternate session dir down — runtime PID dir, log file, and `.caged` sidecar — so the slot is immediately recyclable. A dirty alternate is left for the next startup's prompt.

**Mount layering.** `enumerate_projects` scans `$CACHE/sessions/default/work` and `$CACHE/sessions/default/scoped` for cross-project visibility (scoped work dirs mount at their git root, one mount per root, with every scope's intermediary mounted) regardless of which session we're actually in (see `get_default_work_root`). When in an alternate, the alternate's own `work_dir` is the first `CAGE_WORK_PROJECTS` entry and wins for its own `project_path`; other projects come from `default`'s tree. When in `default`, the scan trivially produces the same set.

**`isolated = true`** opts a project into its own dedicated session at `$CACHE/sessions/<project-key>-isolated/`. The user-facing label is `isolated`. Key properties:

- The isolated session never mounts default's work tree (mount layering's cross-project visibility is skipped via the existing `cfg_isolated` branches in `enumerate_projects` / `build_mount_specs`).
- The isolated project never enters default's tree, so other projects running in default never see it either.
- Stickiness: `select_session` treats the project as isolated when *either* `cfg_isolated=true` *or* `$CACHE/sessions/<project-key>-isolated/` already exists. Removing `isolated = true` from config doesn't accidentally re-expose the project's work — the isolated cache wins and `cfg_isolated` is force-set true at runtime. To genuinely un-isolate, run `claude-cage clean isolated` and start over.
- Canonical-vs-alternate semantics still apply: the isolated session is the canonical session for that project (preserved on clean exit, like default), and alternates allocated when it's busy follow the normal `<project-key>-N` numbering (torn down on clean exit).
- Symmetry: the isolation works in both leak directions. Users with mostly-public projects use it to keep work files out of OSS cages. Users with a single private-secrets project use it to keep secrets out of their other cages. Same mechanism either way: don't participate in default.

`resolve_session_name "isolated" "$source_dir"` → `<project-key>-isolated`. `display_session_name` maps the cache id back to `isolated`. Both `--attach-session isolated` and `claude-cage clean isolated` work via the same name pair. The on-disk name embeds the project key so `claude-cage clean` listings across multiple isolated projects stay unambiguous.

**Migration.** Pre-existing timestamp-named sessions (`2026-05-16_09-22-31/`) are ignored by discovery (`select_session` never auto-joins them) but remain visible to `claude-cage clean`. `display_session_name` passes them through unchanged so listings stay readable. Users do a `claude-cage clean --all` post-upgrade if they want a clean slate.

`--attach-session` keeps working in both forms: with no arg, it lists every attachable session (`default` + each on-disk alternate for this project) and prompts; with a name, it accepts `default` / `session.N` / legacy timestamp.

### Launch Command and Launchers

`cfg_launch` (config `launch`, or `--launch` which overrides it after `init_config`) is a shell command string. `main.sh` appends passthrough args with `printf %q` and hands the result to the sandbox as a single argument; bwrap and Docker both run it through `bash -c`, so args with spaces or shell metacharacters arrive intact. Docker re-quotes the whole command with `%q` for its `su -c` hop. Arguments after `--` always pass through; `helpers.sh`'s early flag scan also stops at `--`.

`add-launcher <cmd> [<name>]` (`src/config-builder.sh`) writes `~/.local/bin/<name>` (default `<cmd>-cage`, from the first word of `<cmd>` since it may be a whole shell line; the installed-command heads-up checks that word too): a `#!/bin/sh` script with the marker `# claude-cage launcher` on line 2 and `exec '<realpath of claude-cage>' --launch '<cmd>' "$@"`. The absolute path avoids depending on PATH order (and can't recurse into itself). `add-launcher` only overwrites, and `remove-launcher` only deletes, files carrying the marker (`is_cage_launcher`). Completions for `remove-launcher` use the same marker check. Launcher names are restricted to `[A-Za-z0-9][A-Za-z0-9._+-]*` (`valid_launcher_name`) since they're written unquoted into completion files.

**Launcher completions.** bash-completion and zsh's compinit both look up completions by command name, so `copilot-cage` never loads `claude-cage`'s. `install_launcher_completion` writes a per-launcher file for each shell whose claude-cage completions are installed: bash gets `~/.local/share/bash-completion/completions/<name>` (eval the completion script, then `complete -F _claude_cage <name>`), zsh gets `~/.zsh/completions/_<name>` (`#compdef <name>` plus the same eval). Both carry `# claude-cage launcher completion`; only marked files are overwritten or removed. `remove-launcher` removes them (even when the launcher itself is already gone), and `install-completions` calls `hook_existing_launchers` so launchers created before completions were installed get hooked up. `install-completions` picks the shell from `$SHELL` only, since the script itself always runs under bash.

### Rebuild Guards

`main.sh` compares the intermediary's stored exclude hash against the current `cfg_exclude` on every start (`intermediary_excludes_changed`), before session selection. Comparing only inside `create_intermediary_clone` isn't enough: a reused cage (`in_sync`) never calls it, so a changed exclude would go unnoticed until some later start happened to need a work dir, and that start would then rebuild under whichever sessions were running.

When the hash differs, `guard_exclude_rebuild` runs first:

- **Another live session for this source** (`has_other_sessions`): refuse and exit. Rebuilding deletes the directory that session's `origin` points at, and the new intermediary's hashes wouldn't match its history anyway. Continuing on the stale intermediary isn't an option either, since a new exclude usually exists to keep something out of the cage.
- **Cached work dirs on this intermediary with unsaved work** (`list_unsaved_work_for_intermediary`, via `describe_unsaved_work`: uncommitted changes and/or unpushed commits): list them and confirm; non-interactive runs refuse. A yes sets `work_discard_confirmed`.

The guard runs before `select_session`, so a refused start leaves no claimed alternate slot or registered PID behind. Independently, `create_intermediary_clone` won't delete an existing work dir holding unsaved work without confirmation (unless `work_discard_confirmed` is set). That covers the other recreate paths, such as a missing intermediary or `needs_update`.

**Stale work dirs.** A cage left over from before a rebuild (in practice, a dirty alternate the user agreed to orphan) would otherwise come back `in_sync`: the hash matches by then, and source HEAD is in the new commit map. `check_cage_state` returns `stale_work` when the work dir's `origin/<branch>` commit doesn't exist in the intermediary. `main.sh` then recreates the work dir through `create_intermediary_clone`, where the wipe guard prompts if the cage still holds unsaved work. If another session for the source is live, it joins as-is instead.

### Clipboard Sharing

Claude Code on Linux copies via `wl-copy` when `WAYLAND_DISPLAY` is set (else `xclip`/`xsel`), and skips OSC 52 when a native tool ran on a VTE terminal. Image paste runs `wl-paste -l` (types only) then `wl-paste --type image/png`, with no timeout. A plain-text read happens only when pasted text looks like a relative image filename. Normal text paste goes through the terminal.

No display socket ever enters the cage (a Wayland socket allows clipboard reads and window creation; X11 also allows keylogging and screen capture). Instead, `src/clipboard.sh` runs a go-between:

- **Config.** `clipboard = { write = allow|notify|confirm|deny, read = allow|confirm|deny }`, defaults `notify`/`confirm`, merged per key in `merge_config`, validated per file by `check_clipboard`. Config emits `cfg_clipboard_{write,read}` plus `_set` (`explicit`/`default`).
- **Resolution.** `resolve_clipboard_modes` picks the host backend (`wayland` → `wl-copy`/`wl-paste`, `x11` → `xclip`, `macos` → `pbcopy`/`pbpaste`, text only), dialog (`zenity`/`kdialog`/`osascript`) and notifier (`notify-send`/`osascript`). Missing dialog → `confirm` becomes `deny`; missing notifier → `notify` becomes `allow`; no backend → both `deny`. Warnings only for `explicit` settings, so headless/SSH starts stay quiet. Both `deny` → nothing is set up.
- **Layout.** `$CLAUDE_CAGE_RUNTIME/clipboard/<session>/<pid>/` holds `cage/` (ro at `/run/claude-cage/clipboard`: `bin/` stand-ins, `replies/`, `busy`), `inbox/` (rw at `/run/claude-cage/clipboard-inbox`: `tmp/`, `queue/`), and `private/` (never mounted). Mounts are appended last in `build_mount_specs` (after the `/run` tmpfs). Replies sit in the ro mount so the cage can't plant symlinks where the listener writes.
- **Cage env.** PATH gets `/run/claude-cage/clipboard/bin` first, `WAYLAND_DISPLAY=claude-cage` (dummy, so Claude Code picks `wl-copy`), `DISPLAY` unset. Docker passes `CAGE_PATH_PREFIX` since `su` resets PATH. In network mode `clipboard_base` crosses as `BWRAP_CLIPBOARD_BASE`.
- **Stand-ins** (POSIX sh). A request is a dir built in `inbox/tmp/` and renamed into `inbox/queue/`. `wl-copy` is fire-and-forget and drops `--primary` (Claude Code copies to both; handling both would double every notification). `wl-paste` waits for pickup (gives up after ~3s unless `busy` exists) then for `replies/<id>/status`.
- **Listener.** A polling loop (0.1s; a FIFO would hang stand-ins when the listener dies, and polling also works over Docker Desktop file sharing), exiting when the claude-cage PID is gone. `_clipboard_take_request` copies each request with `cp -RP` into `private/` and rejects anything non-regular, so symlinks/FIFOs can't point it at host files. IDs and MIME types are regex-checked; writes over 10 MB are dropped. `list` never prompts; empty reads reply `empty` without prompting. `_clipboard_pass` shows at most one prompt; requests needing another, including ones that arrived while it was open, are denied (second pass with prompting off). Decisions go to the session log. Started after the confirmation prompt (skipped in dry-run), stopped and removed first thing in `cleanup_on_exit`.

### Failed Patches

When `git am` fails, patches are saved to `<source>/claude-cage-failed-patches/from-intermediary/<branch>/`. At next startup, an interactive prompt offers to apply, delete, or skip them.

### Startup Dirty Carry

Independent of `syncActiveBranch`. When `bringDirty = true` (or `--with-dirty` is passed), `copy_dirty_files_to_work` walks `git status --porcelain -z` on the source and replays modifications, deletions, renames, and untracked files into the cage work dir. Skipped if the work is already dirty (reused session) or if we're attaching. Default is off — when source is dirty but the flag isn't set, startup prints a one-line hint pointing at `--with-dirty` / `bringDirty`. Exclude patterns are applied via `build_exclude_pathspecs`.

`enumerate_source_dirty_pairs` is the shared porcelain-walk helper: it emits NUL-separated `(src_path, dest_path)` records (scope-translated, renames expanded to delete+create). `copy_dirty_files_to_work` consumes the stream and acts; `work_matches_source_dirty` consumes the same stream to verify content equivalence via `cmp -s` plus a separate work-side porcelain walk to confirm the cage has no dirty paths outside source's set.

### Match-Clean Exit

`cleanup_on_exit` calls `work_matches_source_dirty` for any cage that's exiting dirty (with no unpushed commits). If every dirty path in the cage matches the source byte-for-byte, the cage is torn down via `cleanup_current_session_workdir` — nothing's lost because source already holds every change. Triggers in both the `has_other_sessions=true` branch and the solo-session branch; the solo path only cleans on a match (clean solo work dirs are still preserved for reuse).

### Subdir Auto-Routing

When `claude-cage` is invoked from a subdir of a git repo without `--scoped`, `main.sh` detects the situation (via `git rev-parse --show-toplevel`) and either routes silently or prompts. With no unscoped intermediary, `find_covering_scope` (`src/git-clone.sh`) looks for the longest `repos.list` scope with a live scoped intermediary that contains the subdir; if one exists, `cfg_source` becomes `<git_root>/<scope>`, `cli_scoped` is set and the rest of the path goes into `cage_start_subdir`, so a scoped choice from the first-run prompt sticks. Otherwise `is_caged_repo` decides whether to route to the git root: `.claude-cage` config at the root, an existing `$CACHE/intermediary$git_root/`, or a root (empty) `repos.list` entry. Scoped entries don't count, since they say nothing about the rest of the repo. The relative subpath is stashed in `cage_start_subdir`, which `run_in_bwrap` / `run_in_docker` append to `project_path` for `--chdir` / `-w`, so the shell starts at the original invocation cwd inside the cage. Non-interactive invocations from a fresh subdir exit with a hint rather than guessing intent.

### Dirty-Session Context Block

When the dirty-session prompt fires (`src/main.sh` in the `"dirty"` branch), `print_session_context` (`src/git-clone.sh`) renders up to three subsections before the choice menu so the user can decide informed: the latest synced commit from source (`git log --oneline -1`), unpushed commits in the cage (`git log --oneline origin/<branch>..HEAD`, truncated to 20), and workspace state (`git status --short`, truncated to 20). Each subsection is suppressed when empty; failures in any of the three queries are silently skipped so a damaged work dir still gets a prompt. In the multi-dirty branch, only the latest entry's context is surfaced (labelled `Latest session (<id>):`) to keep the prompt scannable.

### Index-Refresh in Dirty Classifiers

`is_work_dirty` (`src/git-clone.sh`) and `source_is_dirty` (`src/git-sync.sh`) call `git update-index --refresh -q --unmerged` before reading `git status --porcelain`. The refresh is silent on the happy path and idempotent; it kills false-positive "dirty" classifications when the index's stat cache is stale relative to the working tree (suspend/resume, file-mode flips, backup restores, content-preserving `touch`).

### Scoped Work-Dir Tree

Work dirs are routed by scope the same way intermediaries are. Unscoped runs land at `$CACHE/sessions/<id>/work$source_dir/`; scoped runs land in a sibling tree at `$CACHE/sessions/<id>/scoped$git_root/$scope_path/`. This parallels the intermediary side's `intermediary/` vs `scoped/.bare/` split and prevents scoped work dirs from nesting inside their unscoped siblings under the same git root. Three helpers in `src/git-clone.sh` compute the path:

- `get_scoped_work_path(source_dir, scope_path)` — current session.
- `session_work_dir(session_dir, source_dir, git_root)` — arbitrary session, scope inferred from `source_dir` vs `git_root`.
- `session_work_dir_by_scope(session_dir, source_dir, scope_path)` — arbitrary session when scope is already known (e.g. iterating `REUSE_*_SESSIONS` entries or cached_sessions output).

Cleanup helpers (`cleanup_current_session_workdir`, `cleanup_stale_sessions`, `clean_session_cache`) walk both `work/` and `scoped/` trees so empty parents in either get pruned. Session discovery (`find_reusable_session`, `list_cached_sessions`, completion scanners in `src/helpers.sh`) checks both trees too.

## Configuration

Config files loaded and merged in order (later values override, arrays merge): system (`/etc/claude-cage.conf`) → user (`~/.config/claude-cage/config`) → includeIf (directory-scoped, declared in system/user config) → local (`.claude-cage` at git root). No config triggers an interactive builder.

Example `.claude-cage`:

```lua
claude_cage {
    exclude = { ".env", "secrets/**", "application-*.properties" },
    carry = {
        "CLAUDE.md",                                          -- same path in source and work
        { source = "config/instructions.md", as = "CLAUDE.md" },  -- different dest in work
    },
    mode = "bwrap",  -- or "docker"
    autoSync = true,
    -- syncActiveBranch = false,  -- EXPERIMENTAL: also sync active branch (stash/apply/pop)
    -- bringDirty = false,  -- copy uncommitted source files into the cage at startup
    showBanner = true,

    networkMode = "allowlist",  -- "disabled", "allowlist", or "blocklist"
    allow = {
        domains = { "github.com:443", "api.anthropic.com:443" },
        ips = { "8.8.8.8:53" },
        networks = { "10.0.0.0/8" }
    },
    block = {
        domains = { "internal.company.com" },
        ips = { "169.254.169.254" }
    },

    git = {
        historyDepth = 50,
        defaultBranch = "auto",
        blockForceAdd = true,
    },

    bwrap = {
        systemMounts = { "/etc", "/usr", "/bin", "/lib", "/lib64", "/sbin" },
        maskPaths = {
            "/etc/shadow", "/etc/gshadow", "/etc/sudoers", "/etc/sudoers.d",
            "/etc/ssl/private", "/etc/pki/tls/private", "/etc/pki/nssdb",
            "/etc/letsencrypt", "/etc/security",
            "/etc/openvpn", "/etc/wireguard", "/etc/ipsec.d", "/etc/ipsec.secrets",
            "/etc/NetworkManager/system-connections", "/etc/wpa_supplicant", "/etc/ppp",
            "/etc/docker", "/etc/samba", "/etc/krb5.keytab", "/etc/machine-id",
        },
    },

    additionalMounts = {
        "~/.gitconfig",
        { source = "~/.claude", mode = "rw" },
    },
}
```

### Key Options

| Option | Default | Description |
|--------|---------|-------------|
| `launch` | `"claude"` | Command to run inside sandbox. `--launch <cmd>` overrides it for one run. |
| `exclude` | `{}` | Patterns to exclude from intermediary. `"!pattern"` drops an exact pattern added by an earlier config file (`merge_excludes`); refused with a warning in a git-tracked `.claude-cage` (`tracked_local_config`), since a cloned repo shouldn't undo the user's excludes. Removals that match nothing also warn. Warnings travel as the last section of the Lua output, since its stderr is merged into stdout. |
| `carry` | `{}` | Gitignored files (or dirs) copied source→work at startup. On exit, the cage hashes each entry against a startup snapshot — files compare against a single hash; directories compare per-file across the tree (also detects added/removed files). Unchanged entries are announced as skipped. Changed ones are written back to source when source's copy still matches the snapshot (the snapshot is then re-recorded from source); otherwise, or with no snapshot (attach mode), they're deposited into `.caged/carry/<display-session>/<src_path>`. Concurrent sessions can't clobber each other: the first to carry back changes source, so the rest deposit. If `createCagedDir` is off, deposits are lost and a heads-up fires at startup. String or `{ source, as/dest }` table. |
| `mode` | `"bwrap"` | Sandbox mode: `"bwrap"` or `"docker"` |
| `autoSync` | `true` | Real-time sync of non-active branches via named pipe |
| `syncActiveBranch` | `false` | **EXPERIMENTAL** Also sync active branch (stash/apply/pop) |
| `bringDirty` | `false` | Copy uncommitted source files into the cage at startup (CLI: `--with-dirty`) |
| `allowNonGit` | unset | Allow non-git directories (triggers direct mount) |
| `directMount` | `false` | Mount source directly, skip git sync entirely |
| `isolated` | `false` | Route this project to its own sealed `<project-key>-isolated` session instead of the shared `default`. The isolated session never mounts default's work tree, and other projects in default never see the isolated one — works in both leak directions (sensitive content in *this* project shouldn't reach others, or sensitive content in *other* projects shouldn't reach this one). Sticky: once an isolated cache exists, the project keeps using it even if the flag is removed, until the cache is cleaned. |
| `showBanner` | `true` | Show ASCII banner |
| `hideConfirmationPrompt` | `false` | Skip confirmation prompt before entering sandbox |
| `createCagedDir` | `false` | Create `.caged/` symlinks to session caches. Also enables carry-back deposits under `.caged/carry/<display-session>/`; without it, carry edits that can't go back to source (source changed too) have nowhere to land on exit. |
| `clipboard` | `{ write = "notify", read = "confirm" }` | Clipboard policy for the go-between. `write`: `allow`/`notify`/`confirm`/`deny`; `read`: `allow`/`confirm`/`deny`. Missing keys take the default; keys merge across levels; anything else fails config load. See Clipboard Sharing. |
| `additionalMounts` | `{}` | Extra mounts (`source`, `as`/`dest`, `mode: "ro"/"rw"`) |
| `networkMode` | `"disabled"` | `"disabled"`, `"allowlist"`, or `"blocklist"` |
| `allow` / `block` | `{}` | Network destinations (domains, ips, networks with optional ports) |
| `bwrap.systemMounts` | `{"/etc", "/usr", "/bin", "/lib", "/lib64", "/sbin"}` | Host dirs mounted read-only in bwrap mode |
| `bwrap.maskPaths` | *(see below)* | Sensitive host paths masked (dirs→tmpfs, files→/dev/null) |
| `docker.image` | `"node:lts-slim"` | Docker image (docker mode only) |
| `docker.packages` | `{"curl", "iputils-ping"}` | Packages to install in Docker container |
| `git.historyDepth` | `50` | First-parent depth on default branch. Scoped runs count only commits touching the scope, so a quiet subdir still exports. |
| `git.defaultBranch` | `"auto"` | Branch for history anchoring |
| `git.blockForceAdd` | `true` | Block commits with force-added gitignored files |

Array options (`exclude`, `carry`, `allow`, `block`, `additionalMounts`, `docker.packages`, `bwrap.systemMounts`, `bwrap.maskPaths`) merge across config levels. Scalar options are overridden by later configs.

## CLI Usage

```bash
./claude-cage                                      # Basic usage
./claude-cage --resume                             # Pass args to launch command
./claude-cage -- --verbose                         # Pass even recognized flags to launch command
./claude-cage --launch <cmd>                       # Override the configured launch command
./claude-cage add-launcher <cmd> [<name>]          # Write ~/.local/bin/<name> (default <cmd>-cage)
./claude-cage remove-launcher <name>               # Remove a launcher written by add-launcher
./claude-cage --test                               # Shell inside sandbox
./claude-cage --direct-mount                       # Skip git sync
./claude-cage --with-dirty                         # Carry uncommitted source files into the cage
./claude-cage git-merge [<branch>|--all] [--force]  # Sync intermediary commits to source (--force bypasses divergence guard)
./claude-cage --attach-session [default|session.N] # Attach to a session (no arg = pick)
./claude-cage clean [default|session.N|--all]      # Clean cached sessions
./claude-cage completion bash|zsh                  # Output completion script
./claude-cage install-completions                  # Auto-install completions
./claude-cage --dry-run                            # Show commands without executing
./claude-cage --verbose|-v                         # Verbose output
./claude-cage --debug                              # Verbose + show command output
```

## File Locations

```
~/.cache/claude-cage/
├── intermediary/<project-path>/          # Shared bare repo (unscoped)
├── scoped/<git-root>/<scope-path>/.bare/ # Scoped bare repo
│   ├── hooks/{post-receive,pre-receive}
│   ├── claude-cage-commit-map            # <intermediary-hash> <source-hash>
│   ├── claude-cage-{source,import}-marks # Fast-export/import marks
│   ├── claude-cage-source-branches       # Source branch names (pre-receive guard)
│   ├── claude-cage-exclude-hash          # Rebuild detection
│   └── sync.log
├── logs/<session-id>.log                 # Per-session operational log
└── sessions/
    ├── default/                          # Canonical shared session (every project joins by default)
    │   ├── work/<project>/               # Unscoped work dir
    │   └── scoped/<git-root>/<scope>/    # Scoped work dir (sibling tree)
    ├── <basename>-<6hex>-isolated/       # Per-project sealed session when isolated = true (no default mount)
    │   ├── work/<project>/
    │   └── scoped/<git-root>/<scope>/
    └── <basename>-<6hex>-<N>/            # Per-project alternate (e.g. claude-cage-a3f7b2-2)
        ├── work/<project>/
        └── scoped/<git-root>/<scope>/

$XDG_RUNTIME_DIR/claude-cage/
├── pipes/<session-id>/<project-key>      # Named pipe (<basename>-<6hex>)
└── sessions/<session-id>/<pid>            # Session tracking (content = source_dir)

project/.git/hooks/
├── post-commit.d/claude-cage-<hash>      # Source→intermediary sync
└── post-merge.d/claude-cage-<hash>       # Merge sync
```

### Environment Variables

**User-configurable:** `CLAUDE_CAGE_CACHE` (cache dir), `CLAUDE_CAGE_RUNTIME` (runtime dir), `CLAUDE_CAGE_SESSION` (session ID), `CLAUDE_CAGE_MOUNTED_PIPE` (pipe path in hooks), `CLAUDE_CAGE_ALLOW_IGNORED` (override blockForceAdd).

**Internal:** `CLAUDE_CAGE_VERSION`, `CLAUDE_CAGE_SOURCING` (sourcing for function defs), `CLAUDE_CAGE_SYNCING` (suppress hook re-sync during git-am), `SLIRP_NETWORK` (inside slirp namespace), `BWRAP_REAL_{UID,GID,USER,HOME}` (real user info in network namespace).

## Testing

```bash
bash tests/run-all.sh
```

| Test File | Component | Tests |
|-----------|-----------|-------|
| test-helpers.sh | helpers.sh | 7 |
| test-config.sh | config.sh | 34 |
| test-banner.sh | banner.sh | 6 |
| test-git-clone.sh | git-clone.sh | 34 |
| test-git-filter-stream.sh | pathspec exclude filtering | 23 |
| test-git-hooks.sh | git-hooks.sh | 35 |
| test-git-patches.sh | git-patches.sh | 13 |
| test-git-sync.sh | git-sync.sh | 93 |
| test-network.sh | network.sh | 1 |
| test-bwrap.sh | bwrap.sh, clipboard mounts | 18 |
| test-docker.sh | docker.sh, clipboard mounts | 19 |
| test-clean.sh | clean commands | 16 |
| test-direct-mount.sh | direct mount mode | 8 |
| test-scoped.sh | scoped intermediary | 71 |
| test-session-log.sh | per-session logging | 17 |
| test-cross-session.sh | cross-project session sharing | 12 |
| test-subdir-routing.sh | subdir auto-routing | 13 |
| test-session-naming.sh | session naming + allocation | 19 |
| test-launch.sh | --launch, passthrough quoting, add/remove-launcher, launcher completions | 27 |
| test-rebuild-guard.sh | exclude-change detection, rebuild and work-dir wipe guards, stale work dirs | 9 |
| test-clipboard.sh | clipboard config, mode resolution, go-between with stub tools | 22 |

**~497 assertions across 21 files.** bwrap tests skipped if user namespaces unavailable.

## Documentation surfaces

When the user says "update the docs" (or any phrase about documentation), it refers to **all** of these — keep them in sync:

| File | Audience | What it covers |
|------|----------|----------------|
| `README.md` | End users | Prose intro, getting started, feature explanations, CLI reference, troubleshooting. Con Air voice. |
| `CLAUDE.md` | This file | Architecture, internals, design rationale, build/test commands, file map. Technical voice. |
| `.claude-cage.example` | End users | Annotated project-level config template. Every option commented inline. |
| `examples/example-user-config` | End users | User-level config template (`~/.config/claude-cage/config`) with includeIf usage. |
| `examples/example-system-config` | End users | System-level config template (`/etc/claude-cage.conf`) for shared defaults. |

Any new config option, CLI flag, or behavior change touches several of these:

- **New config option** → README option table + `.claude-cage.example` (inline comment) + `examples/example-user-config` and/or `examples/example-system-config` if it makes sense at those levels + CLAUDE.md options table.
- **New CLI flag** → README CLI section + `src/helpers.sh` `--help` text + bash/zsh completions + CLAUDE.md CLI section.
- **Architecture change** → CLAUDE.md (primary) + README if user-visible behavior changes.

Before claiming a docs update is complete, scan this table.

## TODO

- More graceful conflict resolution when git-am fails (currently saves to failed-patches)

## Voice/Style

All user-facing text uses Nic Cage's voice from Con Air. This applies to:

- **Commit messages** — The subject line only, not the body/details below. Keep subjects under 50 characters.
- **README.md** — Prose text only (not example code, config, or comments within code blocks)
- **Tool output in source code** — Echo statements, error messages, banners

Example commit: `Cleanin' house - this is the main show now`

Example output: `Hold on now. I need bubblewrap (bwrap) installed for sandboxing.`

This does NOT apply to:
- Code comments
- Other documentation files (just README.md)
- Config examples
- Technical error messages from git/system commands
