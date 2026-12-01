# ![claude-cage](https://zbateson.github.io/claude-cage/claude-cage-lo.png)

You're lettin' an AI agent loose on your codebase. That's a lot of trust. Maybe more than you should be givin' out.

**claude-cage** puts Claude to work inside a sandbox. It uses git to clone your project — strippin' out your secrets along the way — and hands Claude that sanitized copy to work on. When Claude makes commits and pushes, those changes sync right back to your real repo. The whole thing runs on your machine, no third-party cloud involved. Your secrets stay home while your code does the travelin'.

But a git clone ain't the whole story. The sandbox also locks down your filesystem and network.

**[Quick Start](#quick-start)** · [Three Layers](#three-layers-of-protection) · [What You Get](#what-you-get) · [How It Works](#how-it-works) · [Prerequisites](#prerequisites) · [Configuration](#configuration) · [Usage](#usage) · [Sessions](#sessions) · [Sync Architecture](#sync-architecture) · [Network Filtering](#network-filtering) · [Docker Mode](#docker-mode) · [Direct Mount](#direct-mount-mode) · [Large Repos](#working-with-large-repos) · [File Locations](#file-locations) · [Recovering Session Work](#recovering-session-work) · [Troubleshooting](#troubleshooting)

## Three Layers of Protection

1. **File Exclusion** — Your sensitive files don't get copied into the sandbox. They're not blocked from readin' — they were *never there in the first place*. No `.env`, no credentials, no git history of secrets.

2. **Filesystem Isolation** — The sandbox can't see your home directory, SSH keys, or AWS credentials. Claude's workin' in a clean room with no windows.

3. **Network Filtering** — You decide what Claude can reach. Lock it down with allowlist mode, or block your internal infrastructure with blocklist mode.

## What You Get

- **Real commit history** — Claude sees your actual git log (configurable depth), not some blank slate with no memory
- **Auto-sync on push** — Claude's commits land on your source repo automatically. Non-active branches by default, active branch if you're feelin' brave.
- **Session management** — Run multiple sessions at once, each in its own workspace. No steppin' on each other's toes.
- **Runs locally** — Everythin' stays on your machine. No third-party cloud touchin' your filesystem.
- **Flexible** — Bubblewrap or Docker on Linux/WSL 2, Docker on macOS

## How It Works

**Three repositories. One purpose. Keep your stuff safe:**

```
┌─────────────────┐      ┌─────────────────┐      ┌─────────────────┐
│     SOURCE      │ ───> │  INTERMEDIARY   │ ───> │  WORK (Sandbox) │
│  (your repo)    │      │  (sanitized)    │      │  (Claude's copy)│
└─────────────────┘      └─────────────────┘      └─────────────────┘
        │                        │                        │
        │   Secrets excluded     │    git clone           │
        │   via fast-export      │    (same branch name)  │
        │   (real commit history)│                        │
        │<─────────────────────────────────────────────────
                    Claude pushes → patches applied to source
```

1. **Source** — Your actual project. The real deal, full git history and all.
2. **Intermediary** — A persistent bare repo with real commit history (configurable depth, default 50). Your excluded files get stripped out durin' `git fast-export` — no secrets touchin' the object store.
3. **Work** — This is Claude's playground inside the sandbox. When Claude pushes, changes sync right back to source.

The intermediary sticks around in `~/.cache/`, shared across all your sessions. It only gets rebuilt when your exclude patterns change — otherwise it's ready to go. And it won't rebuild out from under you: if another session's still usin' it, or a cage has work that hasn't made it back to source, you'll hear about it first.

**Git hooks do the heavy liftin':**

| Hook | Location | What It Does |
|------|----------|--------------|
| `post-receive` | Intermediary | When Claude pushes, generates patches and applies them to source |
| `pre-receive` | Intermediary | Guards against branch name collisions with source branches |
| `post-commit` | Source | When you commit, syncs changes to intermediary for Claude to pull |
| `post-merge` | Source | Syncs merge commits (fast-forward and non-fast-forward) |
| `pre-commit` | Work | Blocks commits containing force-added gitignored files (configurable) |
| `pre-merge-commit` | Work | Blocks merges in scoped cages (merges need the full tree) |

**And network isolation if you want it** — Allowlist or blocklist mode usin' iptables. No sudo required.

## Quick Start

```bash
# Install dependencies (Ubuntu/Debian/WSL 2, bwrap mode)
sudo apt install git lua5.4 bubblewrap iptables slirp4netns

# Or use Docker mode instead (macOS/Linux/WSL 2)
# Just need: git, lua, docker, and claude-cage itself

# Install claude-cage
curl -L https://github.com/zbateson/claude-cage/releases/latest/download/claude-cage -o ~/.local/bin/claude-cage && chmod +x ~/.local/bin/claude-cage

# Or clone and build
git clone https://github.com/zbateson/claude-cage.git && cd claude-cage && make
```

Run it:

```bash
cd ~/myproject
claude-cage
```

First time you run it, it'll walk you through settin' up a config. No sweat.

## Now Listen to Me Very Carefully

**This tool syncs changes back to your source repo.** When Claude commits and pushes, those changes come back to the branch you started on. You understand what I'm tellin' you?

**Before you run this:**
- **Commit and push everything to git** — That's your backup right there
- **Check out a new branch** — Keep Claude's work separate from yours
- **Set up your exclude patterns right** — Protect what needs protectin'
- **Test on somethin' expendable first** — Learn how it works before you bet the farm

### Use At Your Own Risk

Look, I'm gonna level with you. This tool does what it's designed to do — strips out your secrets, locks down the sandbox, syncs changes back. But you're still lettin' an AI work on your code.

**The reality:**
- This script is provided as-is. No warranties. No guarantees.
- You're responsible for your data. Back it up. Use version control.
- If somethin' goes wrong, that's on you. I gave you the tools.

Consider yourself warned.

![Talk to the hand](https://zbateson.github.io/claude-cage/facepalm-lo.png)

## Prerequisites

**Platform:** Linux or Windows (WSL 2). macOS? You're gonna need Docker mode.

**Dependencies (bwrap mode):**
```bash
# Ubuntu/Debian/WSL 2
sudo apt install git lua5.4 bubblewrap iptables

# For network filtering (optional)
sudo apt install slirp4netns

# Fedora/RHEL
sudo dnf install git lua bubblewrap iptables slirp4netns
```

**Dependencies (Docker mode):**
```bash
# git, lua, and Docker
sudo apt install git lua5.4
# Install Docker: https://docs.docker.com/get-docker/
```

**Kernel Requirements** (for network filtering):
```bash
# Check if unprivileged user namespaces are enabled
cat /proc/sys/kernel/unprivileged_userns_clone  # Should be 1

# If blocked by AppArmor (Ubuntu 23.10+):
sudo sysctl -w kernel.apparmor_restrict_unprivileged_userns=0
```

## Configuration

First time you run `claude-cage`, it'll walk you through creatin' a config file. Or create `.claude-cage` in your project root yourself:

```lua
claude_cage {
    -- Command to run inside the sandbox (can include arguments)
    launch = "claude",  -- or "claude --dangerously-skip-permissions", "aider", etc.

    -- Files to exclude (never enter the cage)
    exclude = {
        ".env",
        ".env.*",
        "secrets/**",
        "*.pem",
        "*.key",
    },

    -- Gitignored files to carry into the cage at startup. On exit, anything
    -- the cage actually edited goes back onto source, as long as source's
    -- copy hasn't changed since startup. If it has (you edited it, or
    -- another session carried its edits back first), the cage's version is
    -- deposited into .caged/carry/<session>/ instead. That needs
    -- createCagedDir = true; without it those edits are lost.
    carry = { "CLAUDE.md", ".cursorrules" },

    -- Sandbox mode: "bwrap" or "docker"
    mode = "bwrap",

    -- Clipboard access from inside the cage (these are the defaults)
    -- clipboard = { write = "notify", read = "confirm" },

    -- Auto-sync non-active branches back to source in real-time
    autoSync = true,
    -- EXPERIMENTAL: Also sync to active branch (stash/apply/pop)
    -- syncActiveBranch = false,
    -- Copy uncommitted source files into the cage at startup (or use --with-dirty)
    -- bringDirty = false,

    -- Allow sandboxing non-git directories (mounts directly, no sync)
    allowNonGit = true,

    -- Required mounts for Claude Code to work inside the sandbox
    additionalMounts = {
        "~/.local/bin/claude",   -- Claude Code binary
        { source = "~/.claude", mode = "rw" },      -- Claude config (needs write access)
        { source = "~/.claude.json", mode = "rw" },  -- Claude auth/settings
        "~/.gitconfig",          -- Git config (for commits)
    },

    -- Network filtering (optional)
    networkMode = "allowlist",  -- "disabled", "allowlist", or "blocklist"
    allow = {
        domains = { "github.com:443", "api.anthropic.com:443" },
        ips = { "8.8.8.8:53" }
    },

    -- Git options
    git = {
        historyDepth = 50,       -- First-parent commits on default branch (default: 50)
                                 -- (scoped: counts commits touching the scope)
        blockForceAdd = true,    -- Block force-added gitignored files (default: true)
    },
}
```

**Note:** Those `additionalMounts` for Claude Code files? Required if you want Claude to actually run inside the sandbox. Stick 'em in your user config (`~/.config/claude-cage/config`) so they apply to all your projects.

**Tip:** The `launch` command can include arguments (e.g., `launch = "claude --dangerously-skip-permissions"`), or just pass 'em on the command line. CLI arguments get tacked onto whatever launch command you've set.

**Config layering:** Configs stack up and merge in order:

1. `/etc/claude-cage.conf` (system)
2. `~/.config/claude-cage/config` (user)
3. `includeIf` matches (directory-scoped configs declared in system/user config)
4. `.claude-cage` at git root (project)

Arrays like `exclude`, `carry`, and `additionalMounts` combine across all levels. Scalars like `mode` get overridden — closer configs win.

**Takin' back an exclude:** Your user config locks up `application-*.properties` everywhere, but this one project ain't got secrets in 'em? Put a `!` in front of the exact pattern in a later config and it's dropped:

```lua
exclude = { "!src/main/resources/application-*.properties" },
```

It has to match the earlier pattern character for character — `!*.properties` won't knock out `application-*.properties`. A typo gets you a warnin', not silence. One rule: a `.claude-cage` that's tracked in git can add excludes but can't drop 'em. That file shows up with whatever repo you cloned, and no stranger's repo gets to unlock your `.env`. Do it from your user config, an `includeIf` file, or a `.claude-cage` you keep out of git.

**Directory-scoped config (`includeIf`):** Got a directory full of projects that share config? Use `includeIf` in your user config instead of scatterin' hidden files around:

```lua
-- ~/.config/claude-cage/config
claude_cage {
    includeIf = {
        { dir = "~/Projects/public", config = "~/Projects/public/claude-cage.config" },
        { dir = "~/Projects/private", config = "~/Projects/private/claude-cage.config" },
    }
}
```

When your CWD is under `~/Projects/public/`, that config gets pulled in. Use a visible filename like `claude-cage.config` so it's easy to spot. Same merge rules — arrays combine, scalars override.

**Want the full picture?** Check [`.claude-cage.example`](.claude-cage.example) for project-level settings and [`examples/`](examples/) for system and user config examples includin' `includeIf`.


## Usage

```bash
# Basic usage - launches claude inside the sandbox
claude-cage

# Pass arguments through to claude (--continue, --resume, etc.)
claude-cage --continue
claude-cage --resume

# Run somethin' other than the configured launch command
claude-cage --launch copilot

# Create ~/.local/bin/copilot-cage so you can just type copilot-cage
claude-cage add-launcher copilot
claude-cage remove-launcher copilot-cage

# Drop into a shell inside the sandbox (instead of launching claude)
claude-cage --test

# Direct mount - skip git sync, mount source directly
claude-cage --direct-mount

# Scoped mode - only export the subdirectory you're in
claude-cage --scoped

# Preview what would happen (no changes)
claude-cage --dry-run

# Verbose output
claude-cage --verbose

# Sync Claude's changes manually (current branch, specific branch, or all)
claude-cage git-merge
claude-cage git-merge feature-branch
claude-cage git-merge --all
claude-cage git-merge --force                    # Bypass the divergence guard

# Attach to a session
claude-cage --attach-session                     # No arg — pick from a list
claude-cage --attach-session default             # The shared default session
claude-cage --attach-session isolated            # This project's sealed session (if isolated = true)
claude-cage --attach-session session.2           # Alternate 2 for this project

# Clean up cached sessions for this project
claude-cage clean                                # Interactive selection
claude-cage clean session.2                      # Remove an alternate (or 'default'/'isolated')
claude-cage clean --all                          # Remove all sessions
```

**Note:** Anythin' claude-cage doesn't recognize gets passed straight through to the launch command. So `claude-cage --resume` runs `claude --resume` inside the sandbox. Need to hand over a flag claude-cage would grab for itself, like `--verbose`? Put it after `--`: `claude-cage -- --verbose` runs `claude --verbose`.

**Cleanup:** The `clean` command wipes out cached work/intermediary directories and `.caged/` symlinks. If a session's got uncommitted changes, you'll hear about it before anythin' gets deleted.

## Other Launchers

Claude ain't the only bird that can fly in this cage. Set `launch` in your config to change what runs by default, or pick it per run with `--launch`:

```bash
claude-cage --launch copilot
claude-cage --launch aider --no-auto-commits   # extra args pass through like always
```

Got a tool you reach for all the time? Give it a launcher of its own:

```bash
claude-cage add-launcher copilot
```

That writes `~/.local/bin/copilot-cage`, a tiny script that runs claude-cage with `--launch copilot`. From then on it works anywhere claude-cage does, subcommands and all:

```bash
copilot-cage                             # copilot in the cage
copilot-cage --resume                    # copilot --resume
copilot-cage --attach-session session.2  # join an alternate
copilot-cage git-merge                   # same sync as claude-cage
```

Want a different name? Pass it second:

```bash
claude-cage add-launcher aider pair      # creates ~/.local/bin/pair
```

Run `add-launcher` again with the same name to point it somewhere else, and `remove-launcher` to get rid of it:

```bash
claude-cage remove-launcher pair
```

A few things to know:

- **The tool's gotta be reachable inside the sandbox.** Mount it in with `additionalMounts` (bwrap mode) or install it in your image (Docker mode), same as Claude. `add-launcher` gives you a heads-up if it can't find the command on your machine.
- **The launch command can be a whole shell line.** Handy when a tool needs a step before it starts, like kiro-cli wantin' you logged in first. This one logs in only when you're logged out:

  ```bash
  claude-cage add-launcher 'kiro-cli whoami >/dev/null 2>&1 || kiro-cli login; kiro-cli'
  ```

  The launcher's named after the first word (`kiro-cli-cage`), and extra args land on the last command, so `kiro-cli-cage chat --resume` runs `kiro-cli chat --resume`.
- **`~/.local/bin` needs to be on your `PATH`.** You'll hear about it if it ain't.
- **The launcher remembers where claude-cage lives.** Move claude-cage and the launcher's lost; run `add-launcher` again to fix it up.
- **Launchers only touch their own kind.** `add-launcher` won't overwrite a file it didn't write, and `remove-launcher` won't delete one.
- **Tab-completion comes along for the ride.** If you've run `claude-cage install-completions`, each launcher gets its own completion hook, so `copilot-cage --att<TAB>` works like it does for claude-cage. `remove-launcher` cleans the hook up too. Made launchers before installin' completions? `install-completions` hooks those up as well.

## Sessions

claude-cage has **one canonical shared session called `default`**. Every project lands there by default — fire up claude-cage on your frontend, then on your backend, and both get their own work directory inside `default`. Both are mounted in each other's sandbox, so Claude sees the whole picture without you havin' to cram everythin' into one repo.

### Session Lifecycle

When you run `claude-cage`, the decision tree is short:

1. **`--attach-session <name>` was passed** — resolve the user-facin' name (`default`, `session.N`, or a legacy timestamp) to a cache id and attach.
2. **No live PID for this project in `default`** — land in `default`. This is the common case.
3. **This project's already runnin' in `default`** — you need an alternate.
   - If there's an inactive dirty alternate for this project, you get a prompt: pick it up, or start fresh.
   - Otherwise, a brand-new alternate gets allocated as `session.N` (where `N` is the next available number).

That's the whole tree. No active/dirty/clean priority ladder — just default-first with alternates for the rare collision case.

### Alternates

An alternate is a per-project, isolated workspace named `session.2`, `session.3`, etc. It only exists when this project's already runnin' in `default`. Two key properties:

- **Slot recyclin'.** `N` is picked by scannin' the cache and takin' the next available number — once every alternate for this project's been torn down, the next allocation starts back at `.2`. No persistent counter, no growin'-forever slot numbers.
- **Ephemeral by design.** Exit cleanly and the alternate gets torn down entirely — work dir, session log, `.caged` sidecar, the lot. Exit dirty and it stays around for next time. Run `claude-cage` again from a third terminal, and you'll see your dirty alternate waitin' in the prompt.

### Cross-Project Visibility (Alternates Edition)

Even in an alternate, you still see every other project. Mount layerin' makes it work:

- Default's work tree is mounted first — every project that lives in `default` is visible.
- Your alternate's work_dir is mounted on top at your project's path — your project sees its own isolated copy while other projects come from `default`.

Default never sees alternate work dirs. Alternates see default + their own override.

### Sealin' a Project Off: `isolated = true`

When you want a project to *not* participate in the shared `default` tree at all, drop `isolated = true` into its `.claude-cage`:

```lua
claude_cage {
    isolated = true,
}
```

That project now lives in its own dedicated session, `isolated`, with no default-tree mount. Other projects in `default` never see this one (because it never enters `default`), and this project never sees other projects (because default ain't mounted).

It works in both directions, depending on where you think the leak risk lives:

- **You're mostly on public/OSS projects, with one or two private work projects with secrets.** Mark the public ones as `isolated = true`. Your work projects stay in `default`, but the OSS cage never mounts them — no risk of pastin' a stray API key into an open-source commit.
- **You're mostly on public projects, with one private project full of secrets.** Mark the private one as `isolated = true`. The other public projects stay in `default` and never see the sealed project — no risk of one of those public cages accidentally readin' from the private tree.

Same mechanism either way: the `isolated` flag means "this project doesn't participate in `default`, in or out."

Once you've opted in, the isolated cache is sticky. Removin' `isolated = true` from config doesn't quietly re-expose the project — claude-cage notices the existin' isolated cache and keeps usin' it. To genuinely undo it: `claude-cage clean isolated`, then start fresh.

You can attach to it like any other session:

```bash
claude-cage --attach-session isolated
```

And clean it the same way:

```bash
claude-cage clean isolated
```

For *really* paranoid setups (say, sensitive client work where even sharing a cache root with public work feels too close), override `CLAUDE_CAGE_CACHE` per-project to put it in a completely separate cache tree.

### Attach & Multi-Terminal

`--attach-session` lets two terminals share the exact same workspace. With no argument, it lists every session you can attach to (`default` plus each alternate for this project) and prompts:

```bash
# Terminal 1: Start a session (lands in default)
claude-cage

# Terminal 2: Attach to default — same work dir as Terminal 1
claude-cage --attach-session default

# Terminal 3: Attach to a specific alternate
claude-cage --attach-session session.2

# Terminal 4: No arg — gives you a menu
claude-cage --attach-session
```

### Session Logs

Every session keeps a log — a little black box of what went down on the way into the cage and what happened behind the scenes while you were in there. You'll find it at `~/.cache/claude-cage/logs/<session-id>.log`.

What's in the log:
- Config and setup output (what got loaded, which session was picked)
- Sync activity — every commit that came or went gets a `[sync]` line
- Sandbox launch and exit markers (with exit code)

What ain't in there: the interactive session itself. Once the sandbox door opens, the log steps aside. It don't record what Claude does inside the cage.

Logs get cleaned up automatically when you run `claude-cage clean`. If you've got `createCagedDir = true`, there's a handy symlink at `.caged/sessions/<session-id>/log` pointin' right at it.

## Sync Architecture

Quick refresher on the three repos (see [How It Works](#how-it-works)):
- **Source** — your actual project
- **Intermediary** — sanitized bare repo in `~/.cache/`, secrets stripped out
- **Work** (the cage) — Claude's copy inside the sandbox

Here's how the sync works. Three tiers. Source → intermediary is always runnin'. The other two? Your call.

| Tier | Direction | Config | Default | Mechanism |
|------|-----------|--------|---------|-----------|
| 1 | Source → intermediary | Always on | — | post-commit/post-merge hooks |
| 2 | Cage → source (non-active branches) | `autoSync` | `true` | Pipe listener + temp-index |
| 3 | Cage → source (active branch) | `syncActiveBranch` | `false` | Pipe listener + stash/apply/pop |

With the defaults, Claude's commits on branches you're *not* sittin' on land automatically via temp-index — no checkout, no conflict risk. Your active branch stays clean until you say otherwise with `claude-cage git-merge`.

### Manual Sync

When `autoSync` is off — or when you just want to control exactly when Claude's work comes home — `git-merge` is your friend. It uses the same format-patch/git-am pipeline as auto-sync, so commits get properly mapped and hooks stay out of the way.

```bash
# Sync current branch (refuses if your tree is dirty)
claude-cage git-merge

# Sync a specific branch
claude-cage git-merge feature-branch

# Sync everything at once
claude-cage git-merge --all

# Source has wandered off the cage's map? Force the merge anyway.
claude-cage git-merge --force
```

**How it works:** `git-merge` walks the intermediary branch, finds what hasn't been synced yet, and applies those commits to your source repo one at a time via `git am --3way`. Same mechanism as auto-sync — just triggered when *you* say so.

**Dirty tree?** If you're mergin' to your current branch and there are uncommitted changes, claude-cage won't touch it. Stash or commit first, then run it again.

**Source fell behind?** If the cage already synced commits source somehow lost — a missed hook, a reset, whatever the reason — claude-cage figures out where source actually is and catches it up automatically. You'll see "Source was behind by N commit(s) — catchin' up." in the output. No `--force` needed.

**Pushed from another open session?** Commits pushed while nobody was listenin' don't get left behind. The next sync walks back to the last commit source actually has and brings the whole lot home. You'll see "Source missed N earlier commit(s) - catchin' up."

**Source wandered off?** When source has commits the cage never saw, or its HEAD is on a hash the cage doesn't recognize, claude-cage can't safely auto-recover and refuses to silently splice the cage's work on top via 3-way merge. It tells you where the gap is. Three ways out:
- `claude-cage git-merge --force` — apply the cage's commits via 3-way merge anyway. Same lucky merge the old behavior gave you, but now you opted in.
- `claude-cage clean --all` — nuke the cages and start fresh from source as it stands. The hammer for when the divergence is too tangled to reconcile.
- Manually reconcile (pull source commits into the cage by hand, or rebase the cage's work onto source) — the surgical option.

**When to use it:**
- `autoSync = false` — You want full control over all branches
- Active branch with `syncActiveBranch = false` (the default) — Auto-sync handles other branches, but your active branch waits for you
- After reviewin' Claude's work — Check the diff first, merge when you're satisfied
- Source has diverged in a way the cage can't auto-recover — `--force` is the explicit version of what the old behavior did silently

### Bringin' Dirty Files Into the Cage

By default, the cage starts from your last committed state — uncommitted edits in your source tree stay put on your side. If you want Claude to see your work-in-progress, opt in:

```bash
# One-off: bring this session's WIP into the cage
claude-cage --with-dirty

# Always-on: set in your .claude-cage config
claude_cage {
    bringDirty = true,
}
```

With `--with-dirty` (or `bringDirty = true`), claude-cage replays your modified, new, and deleted files into the cage's work dir at startup. Excluded patterns and gitignored files stay out, same as always. If the cage already has uncommitted work of its own (a reused dirty session), the carry's skipped so nothin' clobbers it.

**On exit:** if the cage's dirty files all match your source byte-for-byte (Claude didn't touch the WIP you carried in), claude-cage clears the cage out — your source already has every change, so there's nothin' left to preserve. The "leavin' it around" warning only shows when there's genuinely new work in the cage.

When your source is dirty and you didn't pass the flag, you'll see a one-line hint at startup pointin' at the option — no surprises either way.

### Co-Create Workflow (EXPERIMENTAL)

When `syncActiveBranch = true`, you and Claude are workin' the same branch at the same time. Claude's commits get synced back to your source repo automatically — and if you've got uncommitted work sittin' in your tree, claude-cage handles it without blowin' anythin' away.

Pair it with `bringDirty = true` (or `--with-dirty`) if you also want Claude startin' from your WIP. They're independent: sync's about commits flowin' back, carry's about your edits goin' in.

**Here's what happens when Claude pushes:**
1. Claude pushes commits, and claude-cage checks if your workin' tree is dirty
2. If it is: your changes (includin' untracked files) get stashed automatically
3. Claude's commits are applied via `git am --3way`
4. Your stash gets popped right back on top

**When there's a conflict:**
- Claude's commits still land clean on the branch (applied before the stash pop)
- Your workin' tree gets conflict markers — standard git conflict state
- The stash stays put (git don't drop it on a failed pop)
- Sort it out with your usual tools: edit the markers, `git checkout --ours/--theirs`, `git mergetool`, whatever you like
- Once you've cleaned up, run `git stash drop` to toss the stash

**Recommendations:**
- Work on a fresh branch when co-creatin' — keeps things clean if you need to rewind
- Commit your work often so there's less sittin' in the stash

**Known limitations:**
- Stagin' state (what you had `git add`'d vs unstaged) ain't preserved durin' sync — everythin' comes back as unstaged modifications
- This is experimental — back up important uncommitted work before you go trustin' it with your life

## Network Filtering

Network filterin' uses iptables to control what Claude can reach. Works in both modes:

- **bwrap mode** — Uses slirp4netns to create an isolated network namespace. No sudo required.
- **Docker mode** — Configures iptables inside the container, then drops privileges before runnin' your command.

**Disabled mode (the default)** — No filterin'. Claude gets the same network you've got. In bwrap mode that means the cage shares your host's network namespace, and that's more than just the internet: services listenin' on your localhost, and abstract Unix sockets (the ones named `@something`, like your X server's or some IDE helpers'), are all within reach. Files can be masked; those can't. Anything behind them that trusts your user ID instead of askin' for a password or cookie will take the cage's call. Want your own namespace without givin' up any internet? Use blocklist mode with nothin' on the list:
```lua
networkMode = "blocklist",
```

**Allowlist mode** — Lock it all down. Only what you say gets through:
```lua
networkMode = "allowlist",
allow = {
    domains = { "github.com:443", "registry.npmjs.org:443" },
    networks = { "10.0.0.0/8" }
}
```

**Blocklist mode** — Everythin's open except what you nail shut:
```lua
networkMode = "blocklist",
block = {
    domains = { "internal.company.com" },
    ips = { "169.254.169.254" }  -- AWS metadata endpoint
}
```


## Sandbox Security

Under the hood, the sandbox locks down what the AI can see on your host. The two modes handle it differently — because they're built on different foundations.

### Bwrap Mode

Your host system directories (`/etc`, `/usr`, `/bin`, `/lib`, `/lib64`, `/sbin`) are mounted read-only into the sandbox so tools and libraries work. On top of that, sensitive paths get masked — directories become empty tmpfs overlays, files become `/dev/null`. None of the good stuff leaks through.

**Default masked paths:**

| Path | What It Protects |
|------|-----------------|
| `/etc/shadow`, `/etc/gshadow` | Hashed user and group passwords |
| `/etc/sudoers`, `/etc/sudoers.d` | Sudo rules and configuration |
| `/etc/ssl/private` | SSL/TLS private keys (Debian/Ubuntu/Arch) |
| `/etc/pki/tls/private`, `/etc/pki/nssdb` | SSL/TLS private keys and NSS database (RHEL/Fedora) |
| `/etc/letsencrypt` | Let's Encrypt certificates and private keys |
| `/etc/security` | PAM security configuration |
| `/etc/openvpn`, `/etc/wireguard`, `/etc/ipsec.d`, `/etc/ipsec.secrets` | VPN configs, keys, and pre-shared secrets |
| `/etc/NetworkManager/system-connections`, `/etc/wpa_supplicant`, `/etc/ppp` | WiFi passwords and network credentials |
| `/etc/docker` | Docker daemon config and registry auth |
| `/etc/samba` | Samba configuration and credentials |
| `/etc/krb5.keytab` | Kerberos keytab |
| `/etc/machine-id` | Unique machine fingerprint |

The cage also gets its own process list. Inside, `ps` shows the cage and nothin' else, so Claude can't read your other programs' command lines or send 'em signals. When the session ends, anything still runnin' in there goes down with it.

Both lists are fully configurable via `bwrap.systemMounts` and `bwrap.maskPaths` in your config. Defaults are written out on first run by the config builder, and arrays merge across config levels — so a system admin can set a base list and you can add more.

```lua
bwrap = {
    systemMounts = { "/etc", "/usr", "/bin", "/lib", "/lib64", "/sbin" },
    maskPaths = {
        "/etc/shadow", "/etc/gshadow",
        -- add your own paths here
    },
},
```

### Docker Mode

Docker containers use the image's own `/etc`, `/usr`, and friends — your host's sensitive files ain't exposed in the first place. Host paths only enter the container through explicit `additionalMounts`. So there's no equivalent `bwrap` config needed for Docker mode.

### The Clipboard: Passin' Notes Through the Bars

The cage never gets your display. No Wayland socket, no X11 socket — an X11 socket alone would let it log your keystrokes and read your screen. (One catch: in bwrap's default `disabled` network mode, the X server's abstract socket is still reachable. Your X auth cookie never enters the cage, so it's a locked door, unless `xhost` lets in anybody runnin' as you. See [Network Filtering](#network-filtering).) But Claude Code still wants a clipboard: fullscreen Ctrl+C copies out, and Ctrl+V pastes screenshots in. Some terminals (kitty, WezTerm, Alacritty, foot, Ghostty, Windows Terminal) carry copies themselves (OSC 52), but GNOME Terminal and its VTE cousins don't, so the copy has to go through a clipboard tool.

So claude-cage runs a go-between. Inside the cage, `wl-copy` and `wl-paste` are stand-ins that pass notes to a listener on your side of the wall. The listener checks every note against your rules and only then touches the real clipboard, with `wl-copy`/`wl-paste` on Wayland, `xclip` on X11, or `pbcopy`/`pbpaste` on macOS.

```lua
clipboard = {
    write = "notify",   -- "allow" | "notify" | "confirm" | "deny"
    read  = "confirm",  -- "allow" | "confirm" | "deny"
},
```

Those are the defaults, and you don't need to write 'em out:

- **Copyin' out (`write`)**: goes through, and you get a desktop notification sayin' what was copied. Why bother? Somethin' in the cage could quietly swap what's on your clipboard, and you'd paste it into a real terminal without lookin'. The notification means it never happens silent.
- **Readin' in (`read`)**: every read pops a dialog sayin' what's bein' asked for (type and size), and it defaults to Deny. Checkin' *whether* there's an image to paste doesn't ask — that only reveals type names — so in practice you'll see one popup per screenshot you paste. Plain text paste goes through your terminal and never touches any of this.

Only one dialog shows at a time; anything else askin' while it's open gets denied, so nothin' can bury you in popups. Set a side to `"allow"` if you ain't worried about it, or `"deny"` to shut it. Settings merge key by key, so a project can tighten one side without touchin' the other. Deny both and the go-between doesn't start at all.

Needs a little help from your desktop: `zenity` or `kdialog` for the dialogs and `notify-send` for notifications (macOS uses `osascript` for both). If they're missin', the defaults step down quietly — reads get denied, copies go through without the heads-up. If you *wrote* a setting that can't be honoured, you'll get told at startup. No clipboard tool at all, or no display (SSH, headless)? The go-between stays home.

Two things it can't do. On a terminal that handles OSC 52 itself, Claude Code also copies straight through the terminal, so `write = "deny"` and notifications can't stop those. And on Windows, Claude Code in WSL talks to `powershell.exe` instead of `wl-copy`, so the go-between isn't involved — Windows Terminal handles copyin' fine on its own.

## Docker Mode

If you prefer Docker — or you're on macOS where bwrap ain't an option:

```lua
claude_cage {
    mode = "docker",
    exclude = { ".env" }
}
```

Network filterin' works in Docker mode too — iptables with a privilege drop after setup. Same deal.

## Direct Mount Mode

Not every project needs the full git sync treatment. Maybe you're workin' on open source with nothin' to hide. Maybe you just want a sandbox around a directory and some network protection.

**Direct mount** skips the intermediary clone and mounts your source straight up:

```bash
# One-off direct mount
claude-cage --direct-mount

# Or set it in config
claude_cage {
    directMount = true
}
```

**What you still get:**
- Filesystem isolation — Claude still can't see your home directory, SSH keys, none of that
- Network filterin' (allowlist/blocklist mode)
- Whatever additional mounts you configure

**What you're skippin':**
- The intermediary/work directory clone
- Git sync and hooks
- File exclusion (everythin's mounted directly)

### Use Case: Open Source Projects

Got a directory full of open source projects? No secrets, no problem:

```lua
-- ~/.config/claude-cage/config (user-level)
claude_cage {
    directMount = true,
    networkMode = "allowlist",
    allow = {
        domains = { "github.com:443", "api.anthropic.com:443" }
    }
}
```

Claude gets the files, the network is locked down, and your private stuff stays private.

### Use Case: Multi-Project

If both projects use claude-cage, you don't need to do anythin' special. Sessions are shared by default — run claude-cage on your frontend, then run it on your backend, and Claude sees both in the same sandbox with full git sync on each.

### Use Case: Hybrid Mode

Want the full git workflow for your main project but also let Claude peek at repos that *don't* use claude-cage? Use `additionalMounts` to bring 'em along read-only:

```lua
claude_cage {
    additionalMounts = {
        { source = "~/projects/open-source", mode = "ro" }
    }
}
```

Or if you want the main project completely fenced off from other claude-cage sessions, set `isolated = true` (see [Sealin' a Project Off](#sealin-a-project-off-isolated--true)):

```lua
claude_cage {
    isolated = true,
    additionalMounts = {
        { source = "~/projects/open-source", mode = "ro" }
    }
}
```

The project lives in its own sealed `isolated` session — `default` is never mounted, so other claude-cage projects stay invisible to this one and vice-versa.

For an even harder seal (separate cache tree entirely), override `CLAUDE_CAGE_CACHE` per-project:

```bash
CLAUDE_CAGE_CACHE=~/.cache/claude-cage-fenced claude-cage
```

Now you've got:
- Full git workflow on your main project
- Read-only access to reference code from other projects
- Claude can look but can't lay a finger on the other repos

## Working with Large Repos

**By default, claude-cage exports your committed history** (minus excluded files) into the sandbox. Small project? No sweat. Massive monorepo? That's a whole lotta files and a whole lotta waitin'.

Two ways to slim things down:

### Run from a Subdirectory

By default, runnin' `claude-cage` from anywhere inside a git repo sets the cage up at the **git root** and drops you into your invocation subdir once you're inside. Same view as if you'd cd'd up to the root, started the cage, and cd'd back. No data leakage, no nested-repo collisions — just the whole repo with Claude landin' where you were.

```bash
cd ~/myrepo/services/auth
claude-cage     # cage is rooted at ~/myrepo, shell starts in services/auth
```

First time you run claude-cage from a subdir of a fresh repo, you'll get a quick prompt askin' whether you want the whole repo or a scoped run. After that I remember your answer: pick scoped, and every later run from that subdir (or anywhere under it) goes back into the same scoped cage. Pick the whole repo, or put a `.claude-cage` at the root, and the whole-repo default kicks in silently. A scoped cage somewhere else in the repo doesn't count, so a fresh subdir still gets the prompt.

### Slimmin' Down with --scoped

If your repo's huge and you only care about a subdir, you can scope the export instead. `--scoped` builds an intermediary containin' only that subdirectory — faster to build, less noise for Claude:

```bash
cd ~/massive-monorepo/services/auth
claude-cage --scoped
```

Your commits still sync back to the main repo on the branch you started on.

You can also set it in config:
```lua
git = { scoped = true }
```

**What scoped mode does:**
- Only exports files under the current subdirectory
- Creates its own scoped intermediary (doesn't mess with full-repo cages)
- Blocks merge commits inside the cage (merges need the full tree)
- Gets cleaned up automatically when a broader-scope cage covers the same path

### Exclude What Claude Doesn't Need

Directories like `node_modules`, `vendor`, or `build` are usually `.gitignore`'d, so they won't end up in the cage anyway — claude-cage only exports committed content. But if your repo has large committed directories Claude doesn't need to touch, excludin' them speeds things up:

```lua
exclude = {
    "docs/generated/**",
    "test/fixtures/large-dataset/**",
    "third-party/**",
    "assets/videos/**",
}
```

**Why bother?**
- Faster cage setup — less to haul across
- Smaller context for Claude to chew on
- Keeps Claude's hands off parts of the codebase you don't want touched

## File Locations

**Here's what lives on your machine:**
```
~/.cache/claude-cage/
├── intermediary/<project-path>/          # Shared bare repo (git origin)
├── scoped/<git-root>/<scope>/.bare/      # Scoped bare repo (subdirectory only)
├── logs/<session-id>.log                 # Per-session operational log
└── sessions/
    ├── default/                          # Canonical shared session (every project joins here)
    │   └── work/<project-path>/          # Claude's working copy for each project
    └── <basename>-<6hex>-<N>/            # Per-project alternate (e.g. claude-cage-a3f7b2-2)
        └── work/<project-path>/

your-project/
├── .claude-cage                          # Your config
├── .caged/                              # Optional symlinks (createCagedDir=true)
│   ├── intermediary → ~/.cache/.../intermediary/<project-path>/
│   ├── sync.log     → ~/.cache/.../intermediary/<project-path>/sync.log
│   ├── sessions/
│   │   └── default/                      # or session.2, session.3, …
│   │       ├── work → ~/.cache/.../sessions/default/work/<project-path>/
│   │       └── log  → ~/.cache/.../logs/<session-id>.log
│   └── carry/                            # Carry-file edits that couldn't go back to source, per session.
│       └── default/                      # Created on exit when source changed under a carry file the cage edited.
│           └── CLAUDE.md                  # Real file (not symlink), so it survives session teardown.
└── .git/hooks/                          # Source hooks always added
    ├── post-commit.d/claude-cage-*      # Syncs your commits to intermediary
    └── post-merge.d/claude-cage-*       # Syncs merge commits to intermediary
```

**Inside the sandbox:**
```
/home/you/your-project/           # Working directory (same path as yours)
/run/home/you/.cache/.../         # Git origin (intermediary bare repo)
/tmp/claude-cage/pipe             # Hook communication pipe
```

## Failed Patch Recovery

Sometimes patches fail to apply — merge conflicts happen, ain't nobody's fault. Failed patches get saved to `claude-cage-failed-patches/from-intermediary/<branch>/` in your project.

Next time you fire up `claude-cage`, you'll get an interactive prompt:

```
Hold up. You've got failed patches waitin' to be applied:

  main: 2 patch(es)
  feature/login: 1 patch(es)

What do you wanna do?
  1) Apply patches one-by-one
  2) Delete all pending patches
  3) Continue without applyin'
  q) Quit
```

If there's a conflict durin' the apply, you get dropped into a shell to sort it out yourself.

## Recovering Session Work

So Claude did the work, made the commits, but the session ended before anythin' got synced back to your source repo. Maybe the pipe wasn't runnin'. Maybe auto-sync was off. Maybe life happened. Point is — the work's still sittin' there in the session cache. You just gotta go get it.

### Option 1: Attach to the Session

Easiest way. If the session still exists, fire up a new cage attached to it:

```bash
claude-cage --attach-session
```

This drops you right into the same work directory Claude was usin'. From there, Claude (or you) can push the commits, and the sync pipeline picks 'em up like nothin' happened. If there's more than one session lyin' around, you'll get a list to pick from. You can also pass the name directly:

```bash
claude-cage --attach-session default
claude-cage --attach-session session.2
```

### Option 2: Shell Into It Yourself

If you'd rather handle things personally, `--test` drops you into a shell inside the sandbox instead of launchin' Claude:

```bash
claude-cage --attach-session session.2 --test
```

Now you're standin' in Claude's workspace with full git access. Push what needs pushin', inspect what needs inspectin'.

### Option 3: Manual Recovery

Don't want to fire up the cage at all? Fine. The work directory's still on disk — you just need to find it and push to the intermediary yourself.

**Finding the work directory:**

If you've got `createCagedDir = true` in your config, the symlinks are right there in your project:

```
your-project/.caged/sessions/default/work       → ~/.cache/.../sessions/default/work/<project-path>/
your-project/.caged/sessions/session.2/work    → ~/.cache/.../sessions/<project-key>-2/work/<project-path>/
```

If not, go straight to the cache:

```
~/.cache/claude-cage/sessions/default/work/<your-project-path>/
~/.cache/claude-cage/sessions/<project-key>-2/work/<your-project-path>/
```

**Pushing the commits:**

The work directory is a regular git repo. Its remote points at the intermediary. So:

```bash
cd ~/.cache/claude-cage/sessions/default/work/home/you/your-project/
git log --oneline  # See what's there
git push origin <branch>
```

That gets the commits into the intermediary. Now bring 'em home:

```bash
cd ~/your-project
claude-cage git-merge            # Sync current branch
claude-cage git-merge --all      # Or sync everything
```

`git-merge` walks the intermediary, finds what hasn't been synced, and applies it to your source repo via `git am --3way`. Same mechanism as auto-sync — just on your schedule.

## Troubleshooting

**"Unprivileged user namespaces are not available"**
```bash
# Ubuntu 23.10+ blocks this by default
sudo sysctl -w kernel.apparmor_restrict_unprivileged_userns=0
```

**DNS not working inside sandbox**

The sandbox uses slirp4netns DNS at 10.0.2.3. If you're filterin' network access, make sure DNS is allowed — it's handled automatically in allowlist mode, so if it ain't workin' you probably touched somethin' you shouldn't have.

**Copyin' inside the cage doesn't reach my clipboard**

Check the `Clipboard:` line in the startup summary. If it says `copy=deny`, either you set it that way, or claude-cage couldn't find a clipboard tool on your side (`wl-copy`/`wl-paste`, `xclip`, or `pbcopy`) or a display to use it with. See [The Clipboard](#the-clipboard-passin-notes-through-the-bars).


## Contributing

Contributions welcome. Just remember — commit messages gotta have that Con Air energy.

## License

BSD 2-Clause. See [LICENSE](LICENSE) for details.

---

*"Put... the bunny... back... in the box."* — Oh wait, wrong README. But you get the idea. Keep your files safe. Use the cage.
