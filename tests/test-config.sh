#!/bin/bash
# Test config.sh functionality
# Tests Lua config parsing, config discovery, option handling

set -e

# Unset sandbox env vars to allow testing from inside a sandbox
unset CLAUDE_CAGE_SOURCING

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
CAGE_DIR="$(dirname "$SCRIPT_DIR")"
TEST_TMP=$(mktemp -d)

# Use test-specific cache and runtime dirs to avoid polluting user's dirs
export CLAUDE_CAGE_CACHE="$TEST_TMP/.cache/claude-cage"
export CLAUDE_CAGE_RUNTIME="$TEST_TMP/.runtime/claude-cage"
export CLAUDE_CAGE_MOUNTED_PIPE="$TEST_TMP/.runtime/claude-cage/test-pipe"
export HOME="$TEST_TMP"

cleanup() {
    rm -rf "$TEST_TMP"
}
trap cleanup EXIT

echo "=== Testing config.sh ==="
echo ""

# Create a test git repo
setup_git_repo() {
    local dir="$1"
    mkdir -p "$dir"
    cd "$dir"
    git init -q
    git config user.email "test@example.com"
    git config user.name "Test User"
    echo "content" > file.txt
    git add .
    git commit -q -m "Initial"
}

echo "=== Testing config file discovery ==="

echo "Test 1: Should find config in current directory"
setup_git_repo "$TEST_TMP/project1"
cat > "$TEST_TMP/project1/.claude-cage" << 'EOF'
claude_cage {
    showBanner = false,
    hideConfirmationPrompt = true
}
EOF

output=$(env -i PATH="/usr/bin:/bin" HOME="$TEST_TMP" \
    CLAUDE_CAGE_CACHE="$CLAUDE_CAGE_CACHE" CLAUDE_CAGE_RUNTIME="$CLAUDE_CAGE_RUNTIME" CLAUDE_CAGE_MOUNTED_PIPE="$CLAUDE_CAGE_MOUNTED_PIPE" \
    bash -c 'cd "$1" && "$2" --dry-run 2>&1' _ "$TEST_TMP/project1" "$CAGE_DIR/dist/claude-cage")
if ! echo "$output" | grep -q "project1/.claude-cage"; then
    echo "FAIL: Should find config in current directory"
    echo "Output was:"
    echo "$output"
    exit 1
fi
echo "  PASS: Found config in current directory"

echo "Test 2: Should error when no config found (non-interactive)"
mkdir -p "$TEST_TMP/no-config"
setup_git_repo "$TEST_TMP/no-config"

output=$(env -i PATH="/usr/bin:/bin" HOME="$TEST_TMP" \
    CLAUDE_CAGE_CACHE="$CLAUDE_CAGE_CACHE" CLAUDE_CAGE_RUNTIME="$CLAUDE_CAGE_RUNTIME" CLAUDE_CAGE_MOUNTED_PIPE="$CLAUDE_CAGE_MOUNTED_PIPE" \
    bash -c 'cd "$1" && "$2" --dry-run 2>&1 </dev/null' _ "$TEST_TMP/no-config" "$CAGE_DIR/dist/claude-cage") || true
if ! echo "$output" | grep -q "No config found"; then
    echo "FAIL: Should mention missing config"
    echo "Output was:"
    echo "$output"
    exit 1
fi
echo "  PASS: Errors on missing config"

echo ""
echo "=== Testing config options ==="

echo "Test 3: Should parse exclude array"
setup_git_repo "$TEST_TMP/project4"
cat > "$TEST_TMP/project4/.claude-cage" << 'EOF'
claude_cage {
    exclude = { ".env", "secrets/**", "config/prod.yml" },
    showBanner = false,
    hideConfirmationPrompt = true
}
EOF

output=$(env -i PATH="/usr/bin:/bin" HOME="$TEST_TMP" \
    CLAUDE_CAGE_CACHE="$CLAUDE_CAGE_CACHE" CLAUDE_CAGE_RUNTIME="$CLAUDE_CAGE_RUNTIME" CLAUDE_CAGE_MOUNTED_PIPE="$CLAUDE_CAGE_MOUNTED_PIPE" \
    bash -c 'cd "$1" && "$2" --dry-run 2>&1' _ "$TEST_TMP/project4" "$CAGE_DIR/dist/claude-cage")
if ! echo "$output" | grep -q "\.env"; then
    echo "FAIL: Should show .env exclude"
    echo "Output was:"
    echo "$output"
    exit 1
fi
if ! echo "$output" | grep -q "secrets"; then
    echo "FAIL: Should show secrets exclude"
    echo "Output was:"
    echo "$output"
    exit 1
fi
echo "  PASS: Parsed exclude array"

echo "Test 4: Should default autoSync to true"
cat > "$TEST_TMP/project4/.claude-cage" << 'EOF'
claude_cage {
    showBanner = false,
    hideConfirmationPrompt = true
}
EOF

output=$(env -i PATH="/usr/bin:/bin" HOME="$TEST_TMP" \
    CLAUDE_CAGE_CACHE="$CLAUDE_CAGE_CACHE" CLAUDE_CAGE_RUNTIME="$CLAUDE_CAGE_RUNTIME" CLAUDE_CAGE_MOUNTED_PIPE="$CLAUDE_CAGE_MOUNTED_PIPE" \
    bash -c 'cd "$1" && "$2" --dry-run 2>&1' _ "$TEST_TMP/project4" "$CAGE_DIR/dist/claude-cage")
if ! echo "$output" | grep -q "Auto-sync:.*true"; then
    echo "FAIL: Default autoSync should be true"
    echo "Output was:"
    echo "$output"
    exit 1
fi
echo "  PASS: Default autoSync is true"

echo "Test 5: Should parse mode option (bwrap vs docker)"
if command -v docker >/dev/null 2>&1; then
    cat > "$TEST_TMP/project4/.claude-cage" << 'EOF'
claude_cage {
    mode = "docker",
    showBanner = false,
    hideConfirmationPrompt = true
}
EOF

    output=$(env -i PATH="/usr/bin:/bin" HOME="$TEST_TMP" \
        CLAUDE_CAGE_CACHE="$CLAUDE_CAGE_CACHE" CLAUDE_CAGE_RUNTIME="$CLAUDE_CAGE_RUNTIME" CLAUDE_CAGE_MOUNTED_PIPE="$CLAUDE_CAGE_MOUNTED_PIPE" \
        bash -c 'cd "$1" && "$2" --dry-run 2>&1' _ "$TEST_TMP/project4" "$CAGE_DIR/dist/claude-cage")
    if ! echo "$output" | grep -q "Mode:.*docker"; then
        echo "FAIL: Should show mode = docker"
        echo "Output was:"
        echo "$output"
        exit 1
    fi
    echo "  PASS: Parsed mode option"
else
    echo "  SKIP: docker not available"
fi

echo "Test 6: Should default mode to bwrap"
cat > "$TEST_TMP/project4/.claude-cage" << 'EOF'
claude_cage {
    showBanner = false,
    hideConfirmationPrompt = true
}
EOF

output=$(env -i PATH="/usr/bin:/bin" HOME="$TEST_TMP" \
    CLAUDE_CAGE_CACHE="$CLAUDE_CAGE_CACHE" CLAUDE_CAGE_RUNTIME="$CLAUDE_CAGE_RUNTIME" CLAUDE_CAGE_MOUNTED_PIPE="$CLAUDE_CAGE_MOUNTED_PIPE" \
    bash -c 'cd "$1" && "$2" --dry-run 2>&1' _ "$TEST_TMP/project4" "$CAGE_DIR/dist/claude-cage")
if ! echo "$output" | grep -q "Mode:.*bwrap"; then
    echo "FAIL: Default mode should be bwrap"
    echo "Output was:"
    echo "$output"
    exit 1
fi
echo "  PASS: Default mode is bwrap"

echo ""
echo "=== Testing project name derivation ==="

echo "Test 7: Should derive project name from current directory"
setup_git_repo "$TEST_TMP/myproject"
cat > "$TEST_TMP/myproject/.claude-cage" << 'EOF'
claude_cage {
    showBanner = false,
    hideConfirmationPrompt = true
}
EOF

output=$(env -i PATH="/usr/bin:/bin" HOME="$TEST_TMP" \
    CLAUDE_CAGE_CACHE="$CLAUDE_CAGE_CACHE" CLAUDE_CAGE_RUNTIME="$CLAUDE_CAGE_RUNTIME" CLAUDE_CAGE_MOUNTED_PIPE="$CLAUDE_CAGE_MOUNTED_PIPE" \
    bash -c 'cd "$1" && "$2" --dry-run 2>&1' _ "$TEST_TMP/myproject" "$CAGE_DIR/dist/claude-cage")
if ! echo "$output" | grep -q "Project:.*myproject"; then
    echo "FAIL: Should derive project name from directory"
    echo "Output was:"
    echo "$output"
    exit 1
fi
echo "  PASS: Derived project name"

echo ""
echo "=== Testing config discovery ==="

echo "Test 8: Should find config at git root from subdirectory"
setup_git_repo "$TEST_TMP/gitroot-test"
mkdir -p "$TEST_TMP/gitroot-test/subdir/deep"
cat > "$TEST_TMP/gitroot-test/.claude-cage" << 'EOF'
claude_cage {
    showBanner = false,
    hideConfirmationPrompt = true,
    exclude = { "root-exclude" }
}
EOF

output=$(env -i PATH="/usr/bin:/bin" HOME="$TEST_TMP" \
    CLAUDE_CAGE_CACHE="$CLAUDE_CAGE_CACHE" CLAUDE_CAGE_RUNTIME="$CLAUDE_CAGE_RUNTIME" CLAUDE_CAGE_MOUNTED_PIPE="$CLAUDE_CAGE_MOUNTED_PIPE" \
    bash -c 'cd "$1" && "$2" --dry-run 2>&1' _ "$TEST_TMP/gitroot-test/subdir/deep" "$CAGE_DIR/dist/claude-cage")
if ! echo "$output" | grep -q "gitroot-test/.claude-cage"; then
    echo "FAIL: Should find config at git root from subdirectory"
    echo "Output was:"
    echo "$output"
    exit 1
fi
if ! echo "$output" | grep -q "root-exclude"; then
    echo "FAIL: Should apply excludes from git root config"
    echo "Output was:"
    echo "$output"
    exit 1
fi
echo "  PASS: Found config at git root from subdirectory"

echo ""
echo "=== Testing includeIf config ==="

echo "Test 9: Should merge includeIf and local configs (local overrides scalars)"
mkdir -p "$TEST_TMP/projects/grouped"
setup_git_repo "$TEST_TMP/projects/grouped/myapp"
cat > "$TEST_TMP/projects/grouped/myapp/.claude-cage" << 'EOF'
claude_cage {
    showBanner = false,
    hideConfirmationPrompt = true,
    exclude = { "local-exclude" },
    autoSync = true
}
EOF
# Create includeIf target config
cat > "$TEST_TMP/projects/grouped/claude-cage.config" << 'EOF'
claude_cage {
    exclude = { "grouped-exclude" },
    autoSync = false
}
EOF
# Create user config with includeIf
mkdir -p "$TEST_TMP/.config/claude-cage"
cat > "$TEST_TMP/.config/claude-cage/config" << EOF
claude_cage {
    includeIf = {
        { dir = "$TEST_TMP/projects/grouped", config = "$TEST_TMP/projects/grouped/claude-cage.config" },
    }
}
EOF

output=$(env -i PATH="/usr/bin:/bin" HOME="$TEST_TMP" \
    CLAUDE_CAGE_CACHE="$CLAUDE_CAGE_CACHE" CLAUDE_CAGE_RUNTIME="$CLAUDE_CAGE_RUNTIME" CLAUDE_CAGE_MOUNTED_PIPE="$CLAUDE_CAGE_MOUNTED_PIPE" \
    bash -c 'cd "$1" && "$2" --dry-run 2>&1' _ "$TEST_TMP/projects/grouped/myapp" "$CAGE_DIR/dist/claude-cage")
# Should have both excludes (arrays merge)
if ! echo "$output" | grep -q "grouped-exclude"; then
    echo "FAIL: Should include includeIf excludes"
    echo "Output was:"
    echo "$output"
    exit 1
fi
if ! echo "$output" | grep -q "local-exclude"; then
    echo "FAIL: Should include local excludes"
    echo "Output was:"
    echo "$output"
    exit 1
fi
# autoSync from local should override includeIf (scalar)
if ! echo "$output" | grep -q "Auto-sync:.*true"; then
    echo "FAIL: Local config should override includeIf scalar values"
    echo "Output was:"
    echo "$output"
    exit 1
fi
echo "  PASS: Merged includeIf and local configs correctly"

echo "Test 10: Should show includeIf config in loaded sources"
if ! echo "$output" | grep -q "claude-cage.config"; then
    echo "FAIL: Should list includeIf config in sources"
    echo "Output was:"
    echo "$output"
    exit 1
fi
if ! echo "$output" | grep -q "myapp/.claude-cage"; then
    echo "FAIL: Should list local config in sources"
    echo "Output was:"
    echo "$output"
    exit 1
fi
echo "  PASS: Shows includeIf and local config sources"

echo "Test 10b: Should NOT load includeIf for non-matching directory"
setup_git_repo "$TEST_TMP/other-project"
cat > "$TEST_TMP/other-project/.claude-cage" << 'EOF'
claude_cage {
    showBanner = false,
    hideConfirmationPrompt = true
}
EOF

output=$(env -i PATH="/usr/bin:/bin" HOME="$TEST_TMP" \
    CLAUDE_CAGE_CACHE="$CLAUDE_CAGE_CACHE" CLAUDE_CAGE_RUNTIME="$CLAUDE_CAGE_RUNTIME" CLAUDE_CAGE_MOUNTED_PIPE="$CLAUDE_CAGE_MOUNTED_PIPE" \
    bash -c 'cd "$1" && "$2" --dry-run 2>&1' _ "$TEST_TMP/other-project" "$CAGE_DIR/dist/claude-cage")
if echo "$output" | grep -q "grouped-exclude"; then
    echo "FAIL: Should NOT include excludes from non-matching includeIf"
    echo "Output was:"
    echo "$output"
    exit 1
fi
echo "  PASS: Non-matching includeIf not loaded"

# Clean up user config so it doesn't affect remaining tests
rm -f "$TEST_TMP/.config/claude-cage/config"

echo ""
echo "=== Testing exclude removal ==="

# Source the built script to test parse_config directly
export CLAUDE_CAGE_SOURCING=1
source "$CAGE_DIR/dist/claude-cage"
unset CLAUDE_CAGE_SOURCING

mkdir -p "$TEST_TMP/removal"
cat > "$TEST_TMP/removal/user.config" << 'EOF'
claude_cage {
    exclude = { ".env", "application-*.properties", "*.log" },
}
EOF
cat > "$TEST_TMP/removal/include.config" << 'EOF'
claude_cage {
    exclude = { "!application-*.properties", "!no-such-pattern", "extra" },
}
EOF

echo "Test 10c: '!pattern' removes an exclude added by an earlier config"
parse_config "removal" "$TEST_TMP/removal" \
    "$TEST_TMP/removal/user.config" "$TEST_TMP/removal/include.config" \
    2>"$TEST_TMP/removal/warnings"
warnings=$(cat "$TEST_TMP/removal/warnings")
if [ "$cfg_exclude" != ".env|*.log|extra" ]; then
    echo "FAIL: expected '.env|*.log|extra', got '$cfg_exclude'"
    exit 1
fi
echo "  PASS: Removed the inherited pattern, kept the rest"

echo "Test 10d: A removal that matches nothing warns"
if ! echo "$warnings" | grep -q '"!no-such-pattern".*don.t match'; then
    echo "FAIL: expected a no-match warning"
    echo "Warnings were:"
    echo "$warnings"
    exit 1
fi
if echo "$warnings" | grep -q 'application'; then
    echo "FAIL: the matching removal should not warn"
    echo "$warnings"
    exit 1
fi
echo "  PASS: Warned about the unmatched removal only"

echo "Test 10e: A git-tracked .claude-cage can't remove excludes"
setup_git_repo "$TEST_TMP/removal/repo"
cat > "$TEST_TMP/removal/repo/.claude-cage" << 'EOF'
claude_cage {
    exclude = { "!.env", "repo-exclude" },
}
EOF
git -C "$TEST_TMP/removal/repo" add .claude-cage
tracked_local_config="$TEST_TMP/removal/repo/.claude-cage"
parse_config "repo" "$TEST_TMP/removal/repo" \
    "$TEST_TMP/removal/user.config" "$TEST_TMP/removal/repo/.claude-cage" \
    2>"$TEST_TMP/removal/warnings"
tracked_local_config=""
warnings=$(cat "$TEST_TMP/removal/warnings")
if [ "$cfg_exclude" != ".env|application-*.properties|*.log|repo-exclude" ]; then
    echo "FAIL: tracked config should only add, got '$cfg_exclude'"
    exit 1
fi
if ! echo "$warnings" | grep -q 'tracked in git.*"!.env"'; then
    echo "FAIL: expected a tracked-config warning"
    echo "Warnings were:"
    echo "$warnings"
    exit 1
fi
echo "  PASS: Ignored the removal and warned"

echo "Test 10f: init_config flags a tracked .claude-cage, not an untracked one"
mkdir -p "$TEST_TMP/.config/claude-cage"
cp "$TEST_TMP/removal/user.config" "$TEST_TMP/.config/claude-cage/config"
output=$(env -i PATH="/usr/bin:/bin" HOME="$TEST_TMP" \
    CLAUDE_CAGE_CACHE="$CLAUDE_CAGE_CACHE" CLAUDE_CAGE_RUNTIME="$CLAUDE_CAGE_RUNTIME" CLAUDE_CAGE_MOUNTED_PIPE="$CLAUDE_CAGE_MOUNTED_PIPE" \
    bash -c 'cd "$1" && "$2" --dry-run 2>&1' _ "$TEST_TMP/removal/repo" "$CAGE_DIR/dist/claude-cage") || true
if ! echo "$output" | grep -q 'tracked in git'; then
    echo "FAIL: tracked .claude-cage should be refused"
    echo "Output was:"
    echo "$output"
    exit 1
fi
git -C "$TEST_TMP/removal/repo" rm -q --cached .claude-cage
output=$(env -i PATH="/usr/bin:/bin" HOME="$TEST_TMP" \
    CLAUDE_CAGE_CACHE="$CLAUDE_CAGE_CACHE" CLAUDE_CAGE_RUNTIME="$CLAUDE_CAGE_RUNTIME" CLAUDE_CAGE_MOUNTED_PIPE="$CLAUDE_CAGE_MOUNTED_PIPE" \
    bash -c 'cd "$1" && "$2" --dry-run 2>&1' _ "$TEST_TMP/removal/repo" "$CAGE_DIR/dist/claude-cage") || true
if echo "$output" | grep -q 'tracked in git' \
    || ! echo "$output" | grep -q '\[repo\] !\.env'; then
    echo "FAIL: untracked .claude-cage should be allowed to remove"
    echo "Output was:"
    echo "$output"
    exit 1
fi
echo "  PASS: Only the tracked .claude-cage is refused"
rm -f "$TEST_TMP/.config/claude-cage/config"
cd "$TEST_TMP"

echo ""
echo "=== Testing Lua syntax errors ==="

echo "Test 11: Should report Lua syntax errors"
setup_git_repo "$TEST_TMP/syntax-error"
cat > "$TEST_TMP/syntax-error/.claude-cage" << 'EOF'
claude_cage {
    this is not valid lua syntax
}
EOF

output=$(env -i PATH="/usr/bin:/bin" HOME="$TEST_TMP" \
    CLAUDE_CAGE_CACHE="$CLAUDE_CAGE_CACHE" CLAUDE_CAGE_RUNTIME="$CLAUDE_CAGE_RUNTIME" CLAUDE_CAGE_MOUNTED_PIPE="$CLAUDE_CAGE_MOUNTED_PIPE" \
    bash -c 'cd "$1" && "$2" --dry-run 2>&1' _ "$TEST_TMP/syntax-error" "$CAGE_DIR/dist/claude-cage") || true
if ! echo "$output" | grep -qi "error\|wrong\|fix"; then
    echo "FAIL: Should report Lua syntax error"
    echo "Output was:"
    echo "$output"
    exit 1
fi
echo "  PASS: Reports Lua syntax errors"

echo "Test 11b: Settings outside claude_cage { } are an error"
setup_git_repo "$TEST_TMP/no-wrapper"
cat > "$TEST_TMP/no-wrapper/.claude-cage" << 'EOF'
-- forgot the wrapper
exclude = { "forgotten" }
EOF
output=$(env -i PATH="/usr/bin:/bin" HOME="$TEST_TMP" \
    CLAUDE_CAGE_CACHE="$CLAUDE_CAGE_CACHE" CLAUDE_CAGE_RUNTIME="$CLAUDE_CAGE_RUNTIME" CLAUDE_CAGE_MOUNTED_PIPE="$CLAUDE_CAGE_MOUNTED_PIPE" \
    bash -c 'cd "$1" && "$2" --dry-run 2>&1' _ "$TEST_TMP/no-wrapper" "$CAGE_DIR/dist/claude-cage") || true
if ! echo "$output" | grep -q "sets exclude but never calls claude_cage"; then
    echo "FAIL: Should report the missing wrapper"
    echo "Output was:"
    echo "$output"
    exit 1
fi
echo "  PASS: Reports settings outside the wrapper"

echo "Test 11c: A comment-only config still loads"
cat > "$TEST_TMP/no-wrapper/.claude-cage" << 'EOF'
-- nothing here yet
EOF
mkdir -p "$TEST_TMP/.config/claude-cage"
printf 'claude_cage { showBanner = false, hideConfirmationPrompt = true }\n' \
    > "$TEST_TMP/.config/claude-cage/config"
output=$(env -i PATH="/usr/bin:/bin" HOME="$TEST_TMP" \
    CLAUDE_CAGE_CACHE="$CLAUDE_CAGE_CACHE" CLAUDE_CAGE_RUNTIME="$CLAUDE_CAGE_RUNTIME" CLAUDE_CAGE_MOUNTED_PIPE="$CLAUDE_CAGE_MOUNTED_PIPE" \
    bash -c 'cd "$1" && "$2" --dry-run 2>&1' _ "$TEST_TMP/no-wrapper" "$CAGE_DIR/dist/claude-cage") || true
rm -f "$TEST_TMP/.config/claude-cage/config"
if echo "$output" | grep -q "never calls claude_cage\|went wrong"; then
    echo "FAIL: Comment-only config should load"
    echo "Output was:"
    echo "$output"
    exit 1
fi
if ! echo "$output" | grep -q "Project:"; then
    echo "FAIL: Expected startup info"
    echo "Output was:"
    echo "$output"
    exit 1
fi
echo "  PASS: Comment-only config loads"

echo ""
echo "=== Testing additionalMounts ==="

echo "Test 12: Should parse additionalMounts"
setup_git_repo "$TEST_TMP/mounts-test"
cat > "$TEST_TMP/mounts-test/.claude-cage" << 'EOF'
claude_cage {
    additionalMounts = {
        "~/.npmrc",
        { source = "/opt/tools", as = "/tools" }
    },
    showBanner = false,
    hideConfirmationPrompt = true
}
EOF

output=$(env -i PATH="/usr/bin:/bin" HOME="$TEST_TMP" \
    CLAUDE_CAGE_CACHE="$CLAUDE_CAGE_CACHE" CLAUDE_CAGE_RUNTIME="$CLAUDE_CAGE_RUNTIME" CLAUDE_CAGE_MOUNTED_PIPE="$CLAUDE_CAGE_MOUNTED_PIPE" \
    bash -c 'cd "$1" && "$2" --dry-run 2>&1' _ "$TEST_TMP/mounts-test" "$CAGE_DIR/dist/claude-cage")
if ! echo "$output" | grep -q "Additional mounts:\|\.npmrc"; then
    echo "FAIL: Should show additionalMounts"
    echo "Output was:"
    echo "$output"
    exit 1
fi
echo "  PASS: Parsed additionalMounts"

echo ""
echo "=== Testing docker config table ==="

echo "Test 13: Should parse docker.image"
setup_git_repo "$TEST_TMP/docker-config-test"
cat > "$TEST_TMP/docker-config-test/.claude-cage" << 'EOF'
claude_cage {
    mode = "docker",
    docker = {
        image = "ubuntu:22.04",
        packages = { "wget", "dnsutils" }
    },
    showBanner = false,
    hideConfirmationPrompt = true
}
EOF

# Source the built script to test parse_config directly
export CLAUDE_CAGE_SOURCING=1
source "$CAGE_DIR/dist/claude-cage"
unset CLAUDE_CAGE_SOURCING

cd "$TEST_TMP/docker-config-test"
parse_config "docker-config-test" "$TEST_TMP/docker-config-test" "$TEST_TMP/docker-config-test/.claude-cage"

if [ "$cfg_docker_image" != "ubuntu:22.04" ]; then
    echo "FAIL: docker.image should be 'ubuntu:22.04', got '$cfg_docker_image'"
    exit 1
fi
echo "  PASS: Parsed docker.image"

echo "Test 14: Should parse docker.packages"
if [ "$cfg_docker_packages" != "wget|dnsutils" ]; then
    echo "FAIL: docker.packages should be 'wget|dnsutils', got '$cfg_docker_packages'"
    exit 1
fi
echo "  PASS: Parsed docker.packages"

echo "Test 15: Should use default packages when docker.packages not set"
setup_git_repo "$TEST_TMP/docker-defaults-test"
cat > "$TEST_TMP/docker-defaults-test/.claude-cage" << 'EOF'
claude_cage {
    mode = "docker",
    showBanner = false,
    hideConfirmationPrompt = true
}
EOF

cd "$TEST_TMP/docker-defaults-test"
parse_config "docker-defaults-test" "$TEST_TMP/docker-defaults-test" "$TEST_TMP/docker-defaults-test/.claude-cage"

if [ "$cfg_docker_packages" != "curl|iputils-ping" ]; then
    echo "FAIL: docker.packages should default to 'curl|iputils-ping', got '$cfg_docker_packages'"
    exit 1
fi
echo "  PASS: Default docker.packages"

echo ""
echo "=== Testing git.scoped config ==="

echo "Test 16: Should parse git.scoped = true"
setup_git_repo "$TEST_TMP/scoped-test"
cat > "$TEST_TMP/scoped-test/.claude-cage" << 'EOF'
claude_cage {
    showBanner = false,
    hideConfirmationPrompt = true,
    git = {
        scoped = true
    }
}
EOF

cd "$TEST_TMP/scoped-test"
parse_config "scoped-test" "$TEST_TMP/scoped-test" "$TEST_TMP/scoped-test/.claude-cage"

if [ "$cfg_git_scoped" != "true" ]; then
    echo "FAIL: git.scoped should be 'true', got '$cfg_git_scoped'"
    exit 1
fi
echo "  PASS: Parsed git.scoped = true"

echo "Test 17: Should default git.scoped to false"
setup_git_repo "$TEST_TMP/scoped-default-test"
cat > "$TEST_TMP/scoped-default-test/.claude-cage" << 'EOF'
claude_cage {
    showBanner = false,
    hideConfirmationPrompt = true
}
EOF

cd "$TEST_TMP/scoped-default-test"
parse_config "scoped-default-test" "$TEST_TMP/scoped-default-test" "$TEST_TMP/scoped-default-test/.claude-cage"

if [ "$cfg_git_scoped" != "false" ]; then
    echo "FAIL: git.scoped should default to 'false', got '$cfg_git_scoped'"
    exit 1
fi
echo "  PASS: Default git.scoped is false"

echo ""
echo "=== Testing bwrap config table ==="

echo "Test 19: Should use default bwrap.systemMounts when not set"
setup_git_repo "$TEST_TMP/bwrap-defaults-test"
cat > "$TEST_TMP/bwrap-defaults-test/.claude-cage" << 'EOF'
claude_cage {
    showBanner = false,
    hideConfirmationPrompt = true
}
EOF

cd "$TEST_TMP/bwrap-defaults-test"
parse_config "bwrap-defaults-test" "$TEST_TMP/bwrap-defaults-test" "$TEST_TMP/bwrap-defaults-test/.claude-cage"

if [ ${#cfg_bwrap_system_mounts[@]} -ne 6 ]; then
    echo "FAIL: bwrap.systemMounts should default to 6 entries, got ${#cfg_bwrap_system_mounts[@]}"
    exit 1
fi
if [ "${cfg_bwrap_system_mounts[0]}" != "/etc" ]; then
    echo "FAIL: First systemMount should be '/etc', got '${cfg_bwrap_system_mounts[0]}'"
    exit 1
fi
echo "  PASS: Default bwrap.systemMounts"

echo "Test 20: Should use default bwrap.maskPaths when not set"
if [ ${#cfg_bwrap_mask_paths[@]} -ne 20 ]; then
    echo "FAIL: bwrap.maskPaths should default to 20 entries, got ${#cfg_bwrap_mask_paths[@]}"
    exit 1
fi
if [ "${cfg_bwrap_mask_paths[0]}" != "/etc/shadow" ]; then
    echo "FAIL: First maskPath should be '/etc/shadow', got '${cfg_bwrap_mask_paths[0]}'"
    exit 1
fi
echo "  PASS: Default bwrap.maskPaths"

echo "Test 21: Should parse custom bwrap.systemMounts"
setup_git_repo "$TEST_TMP/bwrap-custom-test"
cat > "$TEST_TMP/bwrap-custom-test/.claude-cage" << 'EOF'
claude_cage {
    showBanner = false,
    hideConfirmationPrompt = true,
    bwrap = {
        systemMounts = { "/etc", "/usr" },
        maskPaths = { "/etc/shadow", "/etc/gshadow" },
    }
}
EOF

cd "$TEST_TMP/bwrap-custom-test"
parse_config "bwrap-custom-test" "$TEST_TMP/bwrap-custom-test" "$TEST_TMP/bwrap-custom-test/.claude-cage"

if [ ${#cfg_bwrap_system_mounts[@]} -ne 2 ]; then
    echo "FAIL: bwrap.systemMounts should have 2 entries, got ${#cfg_bwrap_system_mounts[@]}"
    exit 1
fi
if [ "${cfg_bwrap_system_mounts[1]}" != "/usr" ]; then
    echo "FAIL: Second systemMount should be '/usr', got '${cfg_bwrap_system_mounts[1]}'"
    exit 1
fi
echo "  PASS: Parsed custom bwrap.systemMounts"

echo "Test 22: Should parse custom bwrap.maskPaths"
if [ ${#cfg_bwrap_mask_paths[@]} -ne 2 ]; then
    echo "FAIL: bwrap.maskPaths should have 2 entries, got ${#cfg_bwrap_mask_paths[@]}"
    exit 1
fi
if [ "${cfg_bwrap_mask_paths[1]}" != "/etc/gshadow" ]; then
    echo "FAIL: Second maskPath should be '/etc/gshadow', got '${cfg_bwrap_mask_paths[1]}'"
    exit 1
fi
echo "  PASS: Parsed custom bwrap.maskPaths"

echo "Test 23: Should merge bwrap arrays across config levels"
setup_git_repo "$TEST_TMP/bwrap-merge-test"
mkdir -p "$TEST_TMP/.config/claude-cage"
cat > "$TEST_TMP/.config/claude-cage/config" << 'EOF'
claude_cage {
    bwrap = {
        maskPaths = { "/etc/shadow" }
    }
}
EOF
cat > "$TEST_TMP/bwrap-merge-test/.claude-cage" << 'EOF'
claude_cage {
    showBanner = false,
    hideConfirmationPrompt = true,
    bwrap = {
        maskPaths = { "/etc/gshadow" }
    }
}
EOF

cd "$TEST_TMP/bwrap-merge-test"
parse_config "bwrap-merge-test" "$TEST_TMP/bwrap-merge-test" "$TEST_TMP/.config/claude-cage/config" "$TEST_TMP/bwrap-merge-test/.claude-cage"

if [ ${#cfg_bwrap_mask_paths[@]} -ne 2 ]; then
    echo "FAIL: Merged bwrap.maskPaths should have 2 entries, got ${#cfg_bwrap_mask_paths[@]}"
    printf "  Entries: %s\n" "${cfg_bwrap_mask_paths[*]}"
    exit 1
fi
if [ "${cfg_bwrap_mask_paths[0]}" != "/etc/shadow" ] || [ "${cfg_bwrap_mask_paths[1]}" != "/etc/gshadow" ]; then
    echo "FAIL: Merged maskPaths should be '/etc/shadow' then '/etc/gshadow', got '${cfg_bwrap_mask_paths[*]}'"
    exit 1
fi
echo "  PASS: Merged bwrap arrays across config levels"

# Clean up user config so it doesn't affect remaining tests
rm -f "$TEST_TMP/.config/claude-cage/config"

echo ""
echo "=== Testing syncActiveBranch config ==="

echo "Test 24: Should parse syncActiveBranch = true"
setup_git_repo "$TEST_TMP/syncactive-test"
cat > "$TEST_TMP/syncactive-test/.claude-cage" << 'EOF'
claude_cage {
    showBanner = false,
    hideConfirmationPrompt = true,
    syncActiveBranch = true
}
EOF

cd "$TEST_TMP/syncactive-test"
parse_config "syncactive-test" "$TEST_TMP/syncactive-test" "$TEST_TMP/syncactive-test/.claude-cage"

if [ "$cfg_syncActiveBranch" != "true" ]; then
    echo "FAIL: syncActiveBranch should be 'true', got '$cfg_syncActiveBranch'"
    exit 1
fi
echo "  PASS: Parsed syncActiveBranch = true"

echo "Test 24b: Should default syncActiveBranch to false"
setup_git_repo "$TEST_TMP/syncactive-default-test"
cat > "$TEST_TMP/syncactive-default-test/.claude-cage" << 'EOF'
claude_cage {
    showBanner = false,
    hideConfirmationPrompt = true
}
EOF

cd "$TEST_TMP/syncactive-default-test"
parse_config "syncactive-default-test" "$TEST_TMP/syncactive-default-test" "$TEST_TMP/syncactive-default-test/.claude-cage"

if [ "$cfg_syncActiveBranch" != "false" ]; then
    echo "FAIL: syncActiveBranch should default to 'false', got '$cfg_syncActiveBranch'"
    exit 1
fi
echo "  PASS: Default syncActiveBranch is false"

echo ""
echo "=== Testing bringDirty config ==="

echo "Test 25: Should parse bringDirty = true"
setup_git_repo "$TEST_TMP/bringdirty-test"
cat > "$TEST_TMP/bringdirty-test/.claude-cage" << 'EOF'
claude_cage {
    showBanner = false,
    hideConfirmationPrompt = true,
    bringDirty = true
}
EOF

cd "$TEST_TMP/bringdirty-test"
parse_config "bringdirty-test" "$TEST_TMP/bringdirty-test" "$TEST_TMP/bringdirty-test/.claude-cage"

if [ "$cfg_bringDirty" != "true" ]; then
    echo "FAIL: bringDirty should be 'true', got '$cfg_bringDirty'"
    exit 1
fi
echo "  PASS: Parsed bringDirty = true"

echo "Test 25b: Should default bringDirty to false"
setup_git_repo "$TEST_TMP/bringdirty-default-test"
cat > "$TEST_TMP/bringdirty-default-test/.claude-cage" << 'EOF'
claude_cage {
    showBanner = false,
    hideConfirmationPrompt = true
}
EOF

cd "$TEST_TMP/bringdirty-default-test"
parse_config "bringdirty-default-test" "$TEST_TMP/bringdirty-default-test" "$TEST_TMP/bringdirty-default-test/.claude-cage"

if [ "$cfg_bringDirty" != "false" ]; then
    echo "FAIL: bringDirty should default to 'false', got '$cfg_bringDirty'"
    exit 1
fi
echo "  PASS: Default bringDirty is false"

echo "Test 25c: bringDirty is independent of syncActiveBranch"
setup_git_repo "$TEST_TMP/bringdirty-decoupled-test"
cat > "$TEST_TMP/bringdirty-decoupled-test/.claude-cage" << 'EOF'
claude_cage {
    showBanner = false,
    hideConfirmationPrompt = true,
    syncActiveBranch = true,
    bringDirty = false
}
EOF

cd "$TEST_TMP/bringdirty-decoupled-test"
parse_config "bringdirty-decoupled-test" "$TEST_TMP/bringdirty-decoupled-test" "$TEST_TMP/bringdirty-decoupled-test/.claude-cage"

if [ "$cfg_syncActiveBranch" != "true" ] || [ "$cfg_bringDirty" != "false" ]; then
    echo "FAIL: expected syncActiveBranch=true bringDirty=false, got '$cfg_syncActiveBranch' '$cfg_bringDirty'"
    exit 1
fi
echo "  PASS: syncActiveBranch and bringDirty parse independently"

echo ""
echo "=== All config tests passed! ==="
