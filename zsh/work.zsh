# Work-specific config (Eclipse S-CORE / ETAS). Opt in per machine via ~/.zshrc.local:
#   source "$DOTFILES_DIR/zsh/work.zsh"

REPOS="$HOME/repos"
SCORE_ROOT="$REPOS/score"
VSPS_ROOT="$REPOS/vsps"
DATABROKER_ROOT="$REPOS/databroker"
WORKSPACES_DIR="$HOME/workspaces"
SCORE_EXTRA_REPOS=(module_template score process_description)
hash -d repos="$REPOS" score="$SCORE_ROOT" vsps="$VSPS_ROOT" databroker="$DATABROKER_ROOT" wt="$HOME/wt"

_in_container() {
    [[ -f /.dockerenv || -f /run/.containerenv || -n "${REMOTE_CONTAINERS:-}${CODESPACES:-}" ]]
}

# One-time host setup for native Ubuntu 24.04+ (no-op on WSL, where AppArmor is off).
# Privileged devcontainers run AppArmor-unconfined, so host path-based profiles
# (tcpdump) attach to container binaries; the fix must be applied on the host.
apparmor-fix() {
    if _in_container; then
        echo "AppArmor profiles live in the host kernel. Privileged devcontainers run"
        echo "unconfined, so host profiles (tcpdump) attach inside them. Run apparmor-fix on the host."
        return 0
    fi
    if ! command -v aa-enabled &>/dev/null || ! aa-enabled -q 2>/dev/null; then
        echo "AppArmor disabled, nothing to do"
        return 0
    fi

    local prof
    for prof in /etc/apparmor.d/usr.bin.tcpdump /etc/apparmor.d/usr.sbin.tcpdump; do
        [[ -f $prof ]] || continue
        if ! command -v aa-complain &>/dev/null; then
            read -q "?aa-complain missing; install apparmor-utils? [y/N] " || { echo; return 1; }
            echo
            sudo apt-get install -y apparmor-utils || return 1
        fi
        sudo aa-complain "$prof"
    done

    # Bazel linux-sandbox needs unprivileged user namespaces (score's official fix)
    local script="$SCORE_ROOT/cicd-actions/unblock-user-namespace-for-linux-sandbox/action_callable.sh"
    if [[ ! -f $script ]]; then
        echo "cicd-actions not cloned at $SCORE_ROOT/cicd-actions; skipping linux-sandbox fix"
    elif [[ ! -f MODULE.bazel && ! -f WORKSPACE && ! -f WORKSPACE.bazel ]]; then
        echo "Run from inside a Bazel repo for the linux-sandbox fix (needs bazel info)"
    else
        bash "$script" && bazel shutdown
    fi
    echo "Note: this covers host Bazel only. If linux-sandbox fails inside a container, the host needs:"
    echo "  sudo sysctl kernel.apparmor_restrict_unprivileged_userns=0"
}

ghe() {
    local repo="${1:-.}"

    if [[ "$repo" == "." ]]; then
        # Use upstream if exists, else extract repo name from origin
        if git remote get-url upstream &>/dev/null; then
            gh browse --remote upstream
        else
            repo=$(basename "$(pwd)")
            gh browse --repo eclipse-score/"$repo"
        fi
    else
        gh browse --repo eclipse-score/"$repo"
    fi
}

ghea() {
    local repo="${1:-.}"

    if [[ "$repo" == "." ]]; then
        # Use origin, auto-detects etas-contrib or etas-eng
        gh browse --remote origin
    else
        # Manual name: check if it has underscore (full name) or needs score_ prefix
        [[ "$repo" != *"_"* ]] && repo="score_$repo"
        gh browse --repo etas-contrib/"$repo"
    fi
}

docs() {
    local repo="${1:-.}"
    [[ "$repo" == "." ]] && repo=$(basename "$(pwd)")
    wslview "https://eclipse-score.github.io/$repo/main/"
}

# Open VS Code workspace from $WORKSPACES_DIR (matched by dir basename, falling back to substring match).
# For score repos with no existing workspace file, auto-generate one that
# bundles module_template/score/process_description alongside the repo.
ws() {
    local dir="${1:-.}"
    local abs base ws
    abs=$(realpath "$dir" 2>/dev/null) || abs="$dir"
    base=$(basename "$abs")

    if [[ -d "$WORKSPACES_DIR" ]]; then
        ws="$WORKSPACES_DIR/$base.code-workspace"
        [[ -f "$ws" ]] || ws=$(find "$WORKSPACES_DIR" -maxdepth 1 -iname "*$base*.code-workspace" -print -quit 2>/dev/null)
    fi

    if [[ -z "$ws" && "$abs" == "$SCORE_ROOT"/* ]]; then
        mkdir -p "$WORKSPACES_DIR"
        ws="$WORKSPACES_DIR/$base.code-workspace"
        # Paths relative to workspace file location
        local relpath=$(realpath --relative-to="$WORKSPACES_DIR" "$abs")
        local folders="{\"path\":\"$relpath\"}"
        for extra in "${SCORE_EXTRA_REPOS[@]}"; do
            [[ "$extra" == "$base" ]] && continue
            if [[ -d "$SCORE_ROOT/$extra" ]]; then
                local extra_rel=$(realpath --relative-to="$WORKSPACES_DIR" "$SCORE_ROOT/$extra")
                folders+=",{\"path\":\"$extra_rel\"}"
            fi
        done
        printf '{"folders":[%s],"settings":{}}\n' "$folders" > "$ws"
    fi

    if [[ -n "$ws" && -f "$ws" ]]; then
        command code "$ws" "${@:2}"
    else
        command code "$@"
    fi
}

# Build ETAS SDK and deploy to the experience package (formerly prod_mvp)
build-sdk-prod() {
    local arch="${1:-linux-x86_64}"
    local ref_int="$VSPS_ROOT/score_reference_integration"
    local exp_pkg="$VSPS_ROOT/vsps_experience_package"
    local tarball="$ref_int/artifacts/vsps_gp_sdk.tar.gz"

    echo "Building SDK for $arch..."
    (cd "$ref_int" && ./etas/sdk/build_sdk_local.sh "$arch") || return 1

    echo "Deploying to experience package..."
    mkdir -p "$exp_pkg/sdk/etas_vsps_gp" "$HOME/artifacts"
    cp "$tarball" "$exp_pkg/sdk/etas_vsps_gp/" && cp "$tarball" "$HOME/artifacts/" || return 1
    "$exp_pkg/sdk/extract_sdk.sh" --force "$tarball"
}

# QNX SDP 8.0
export QNX_SDP_PATH="$HOME/qnx800"
export QNX_LICENSE_PATH="$HOME/.qnx/license"

alias refresh-cc='bazel-compile-commands --targets //... && ~/bin/fix-compile-commands.sh'
