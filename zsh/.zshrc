# Homebrew (macOS: Apple Silicon or Intel; Linux: linuxbrew)
for _brew in /opt/homebrew/bin/brew /usr/local/bin/brew /home/linuxbrew/.linuxbrew/bin/brew; do
    [[ -x "$_brew" ]] && { eval "$("$_brew" shellenv)"; break; }
done
unset _brew

typeset -U path
path=("$HOME/go/bin" "$HOME/.local/bin" $path)
[[ -d /snap/bin ]] && path+=(/snap/bin)
export PATH

export ZSH="$HOME/.oh-my-zsh"
# Auto-detect dotfiles dir. Only accept a dir that actually contains the repo,
# so a stale inherited DOTFILES_DIR or a copied ~/.zshrc can't point elsewhere.
for _d in \
    "${DOTFILES_DIR:-}" \
    "${${:-$HOME/.zshrc}:A:h:h}" \
    "${${(%):-%x}:A:h:h}" \
    "$HOME/dotfiles"; do
    [[ -n "$_d" && -f "$_d/zsh/.zshrc" ]] && { export DOTFILES_DIR="$_d"; break; }
done
unset _d
ZSH_THEME=""
plugins=(
  git
  z
  sudo
  extract
  copypath
  aliases
  docker
  docker-compose
  python
  rust
  tmux
  git-auto-fetch
  zsh-autosuggestions
  zsh-syntax-highlighting
  zsh-completions
  zsh-fzf-history-search
)
(( $+commands[bazel] || $+commands[bazelisk] )) && plugins+=(bazel)

# Keep init idempotent so `source ~/.zshrc` does not re-wrap ZLE widgets.
# Imported env can contain stale "loaded" flags without OMZ/OMP functions.
if [[ -n "${DOTFILES_OMZ_LOADED:-}" ]] && [[ -z "${functions[omz]:-}" ]]; then
    unset DOTFILES_OMZ_LOADED
fi

if [[ -z "${DOTFILES_OMZ_LOADED:-}" ]]; then
    source "$ZSH/oh-my-zsh.sh"
    typeset -g DOTFILES_OMZ_LOADED=1
fi

if [[ -n "${commands[bazelisk]:-}" ]] && [[ -n "${functions[_bazel]:-}" ]]; then
    compdef _bazel bazelisk
fi

if [[ -n "${DOTFILES_OMP_LOADED:-}" ]] && [[ -z "${functions[set_poshcontext]:-}" ]]; then
    unset DOTFILES_OMP_LOADED
fi

if [[ -z "${DOTFILES_OMP_LOADED:-}" ]] && command -v oh-my-posh >/dev/null 2>&1; then
    unset POSH_CONFIG_FILE
    for _cfg in "${DOTFILES_DIR:-}/zsh/config.omp.json" "$HOME/.config/oh-my-posh/config.json"; do
        [[ -f "$_cfg" ]] && { export POSH_CONFIG_FILE="$_cfg"; break; }
    done
    unset _cfg
    if [[ -n "${POSH_CONFIG_FILE:-}" ]]; then
        eval "$(oh-my-posh init zsh --config "$POSH_CONFIG_FILE")"
    else
        eval "$(oh-my-posh init zsh)"
    fi
    typeset -g DOTFILES_OMP_LOADED=1
fi

# Terminal tab title = cwd
precmd_wt_title() {
    print -Pn "\e]0;%~\a"
}
# Only add once
[[ -z ${precmd_functions[(r)precmd_wt_title]} ]] && precmd_functions+=(precmd_wt_title)

export NVM_DIR="$HOME/.nvm"
[ -s "$NVM_DIR/nvm.sh" ] && \. "$NVM_DIR/nvm.sh"  # This loads nvm
[ -s "$NVM_DIR/bash_completion" ] && \. "$NVM_DIR/bash_completion"  # This loads nvm bash_completion

# Persistent history (devcontainers may mount /commandhistory)
if [[ -d /commandhistory ]]; then
    export HISTFILE=/commandhistory/.zsh_history
else
    export HISTFILE="$HOME/.zsh_history"
fi
export HISTSIZE=50000
export SAVEHIST=50000
setopt SHARE_HISTORY
setopt HIST_IGNORE_DUPS
setopt HIST_IGNORE_SPACE

# Functions

# If origin was renamed on GitHub, point remote at new URL and rename dir to match.
# Sets REPLY to the (possibly new) repo path. Pass "dry" as $2 to only report.
_sync-repo-rename() {
    local repo=$1 dry=$2 url host slug new_slug
    REPLY=$repo
    (( $+commands[gh] )) || return
    url=$(git -C "$repo" remote get-url origin 2>/dev/null) || return

    case $url in
        git@*:*)          host=${${url#git@}%%:*}; slug=${url#*:} ;;
        https://*|ssh://*) slug=${${url#*://}#*@}; host=${slug%%[:/]*}; slug=${slug#*/} ;;
        *) return ;;
    esac
    slug=${slug%.git}

    # GitHub API follows rename redirects, so full_name is the current name
    new_slug=$(gh api --hostname "$host" "repos/$slug" --jq .full_name 2>/dev/null) || return
    [[ -z $new_slug || ${(L)new_slug} == ${(L)slug} ]] && return

    echo "  ↪ Renamed upstream: $slug → $new_slug"
    if [[ -n $dry ]]; then
        echo "  (dry run) would update origin and rename dir"
        return
    fi
    git -C "$repo" remote set-url origin "${url/"$slug"/$new_slug}"

    # Only rename dir if it still matches the old repo name
    local new_dir=${repo:h}/${new_slug:t}
    if [[ ${repo:t} == ${slug:t} ]]; then
        if [[ -e $new_dir ]]; then
            echo "  ⚠️  $new_dir exists, dir not renamed"
        else
            mv "$repo" "$new_dir" && REPLY=$new_dir && echo "  ↪ Moved to $new_dir"
        fi
    fi
}

# Usage: update-repos [-n|--dry-run]
update-repos() {
    setopt local_options no_monitor no_notify
    local -a repos updated uptodate renamed diverged stash_conflict failed targets gone
    local repo b cur up n tmp def dry= would=

    case $1 in
        -n|--dry-run) dry=1; would="(dry run) would " ;;
        "") ;;
        *) echo "Usage: update-repos [-n|--dry-run]"; return 1 ;;
    esac

    echo "Scanning for repos (maxdepth 3)..."

    # Collect first: renaming dirs mid-find would confuse traversal
    local gitdirs=(${(f)"$(find . -maxdepth 3 -name .git -type d)"})

    for gitdir in $gitdirs; do
        repo=${gitdir:h}
        _sync-repo-rename "$repo" $dry
        [[ $REPLY != $repo ]] && renamed+=("$repo → $REPLY")
        repos+=("$REPLY")
    done

    # Fetch all in parallel; network is the slow part.
    # Dry run still fetches: only remote-tracking refs change, local branches don't.
    echo "Fetching ${#repos} repos..."
    tmp=$(mktemp)
    for repo in $repos; do
        {
            git -C "$repo" fetch --prune --quiet origin 2>/dev/null || { print -r -- "$repo" >> $tmp; return }
            # Old clones may lack origin/HEAD; needed to find default branch
            [[ -z $dry ]] && ! git -C "$repo" symbolic-ref -q refs/remotes/origin/HEAD >/dev/null &&
                git -C "$repo" remote set-head origin --auto >/dev/null 2>&1
        } &
    done
    wait
    failed=(${(f)"$(<$tmp)"})
    rm -f $tmp

    for repo in $repos; do
        if (( ${failed[(Ie)$repo]} )); then
            echo "\n$repo\n  ⚠️  Fetch failed"
            continue
        fi
        echo "\n$repo"

        # Default branch (origin/HEAD) + common long-lived branches + current branch
        cur=$(git -C "$repo" symbolic-ref --short -q HEAD)
        def=$(git -C "$repo" symbolic-ref --short -q refs/remotes/origin/HEAD)
        def=${def#origin/}
        targets=()
        for b in $def main etas-main master $cur; do
            (( ${targets[(Ie)$b]} )) && continue
            git -C "$repo" rev-parse -q --verify "$b@{u}" >/dev/null && targets+=$b
        done

        for b in $targets; do
            up="$b@{u}"
            if git -C "$repo" merge-base --is-ancestor "$up" "$b"; then
                uptodate+=("$repo ($b)")
                continue
            fi
            if ! git -C "$repo" merge-base --is-ancestor "$b" "$up"; then
                echo "  ⚠️  $b diverged from upstream"
                diverged+=("$repo ($b)")
                continue
            fi

            if [[ -n $dry ]]; then
                echo "  ${would}fast-forward $b ($(git -C "$repo" rev-list --count "$b..$up") commits)"
                updated+=("$repo ($b)")
            elif [[ $b == $cur ]]; then
                # Checked out: autostash so dirty trees still fast-forward
                n=$(git -C "$repo" stash list | wc -l)
                if git -C "$repo" merge --ff-only --autostash -q "$up"; then
                    echo "  ✓ $b updated"
                    updated+=("$repo ($b)")
                    if (( $(git -C "$repo" stash list | wc -l) > n )); then
                        echo "  ⚠️  Local changes conflicted: resolve markers, then git stash drop"
                        stash_conflict+=("$repo")
                    fi
                else
                    echo "  ⚠️  $b fast-forward failed"
                    diverged+=("$repo ($b)")
                fi
            elif git -C "$repo" worktree list --porcelain | grep -qx "branch refs/heads/$b"; then
                echo "  ⚠️  $b checked out in another worktree, skipped"
            else
                # Not checked out: move ref directly, no checkout needed
                git -C "$repo" update-ref "refs/heads/$b" \
                    "$(git -C "$repo" rev-parse "$up")" "$(git -C "$repo" rev-parse "$b")" &&
                    echo "  ✓ $b updated" && updated+=("$repo ($b)")
            fi
        done

        # Branches whose upstream was deleted (merged PRs etc.), excluding checked-out ones
        for b in ${(f)"$(git -C "$repo" for-each-ref --format='%(refname:short) %(upstream:track)' refs/heads |
                awk '$2 == "[gone]" {print $1}')"}; do
            git -C "$repo" worktree list --porcelain | grep -qx "branch refs/heads/$b" && continue
            gone+=("$repo"$'\t'"$b")
        done
    done

    echo "\n--- Summary ---"
    echo "${${dry:+Would update}:-Updated}: ${#updated[@]}"
    [ ${#updated[@]} -gt 0 ] && printf '  %s\n' "${updated[@]}"
    echo "Up to date: ${#uptodate[@]}"
    echo "Renamed: ${#renamed[@]}"
    [ ${#renamed[@]} -gt 0 ] && printf '  %s\n' "${renamed[@]}"
    echo "Diverged: ${#diverged[@]}"
    [ ${#diverged[@]} -gt 0 ] && printf '  %s\n' "${diverged[@]}"
    echo "Stash conflicts (resolve, then git stash drop): ${#stash_conflict[@]}"
    [ ${#stash_conflict[@]} -gt 0 ] && printf '  %s\n' "${stash_conflict[@]}"
    echo "Fetch failed: ${#failed[@]}"
    [ ${#failed[@]} -gt 0 ] && printf '  %s\n' "${failed[@]}"

    (( ${#gone} )) || return 0
    echo "\nLocal branches with deleted upstream: ${#gone}"
    local entry
    for entry in $gone; do
        repo=${entry%%$'\t'*} b=${entry#*$'\t'}
        printf '  %s: %s  (%s)\n' "$repo" "$b" "$(git -C "$repo" log -1 --format='%h %s, %cr' "$b")"
    done
    [[ -n $dry ]] && { echo "${would}ask to delete these"; return 0 }

    # -D not -d: squash-merged branches never look merged. Recover via printed SHA + reflog.
    local ans
    read -r "ans?Delete all ${#gone} branches? [y/N] "
    if [[ $ans == [yY]* ]]; then
        for entry in $gone; do
            repo=${entry%%$'\t'*} b=${entry#*$'\t'}
            printf '  %s: ' "$repo"
            git -C "$repo" branch -D "$b"
        done
    else
        echo "Kept."
    fi
}

alias gho='gh browse'

retrigger-ci() {
    echo "Retriggering CI..."

    # Check if we're in a git repo
    if ! git status &>/dev/null; then
        echo "Error: Not in a git repository"
        return 1
    fi

    # Get current branch
    local current_branch=$(git branch --show-current)

    # Store current HEAD
    local original_head=$(git rev-parse HEAD)

    # Create empty commit
    git commit --allow-empty -m "Retrigger CI"

    # Push to trigger CI
    echo "Pushing empty commit..."
    if ! git push; then
        echo "Error: Failed to push"
        git reset --hard "$original_head"
        return 1
    fi

    # Revert to original state
    echo "Reverting to original state..."
    git reset --hard "$original_head"

    # Force push to remove the empty commit from history
    if ! git push --force; then
        echo "Error: Failed to force push. Empty commit remains in remote history."
        return 1
    fi

    echo "✓ CI retriggered successfully, no trace left in history"
}

rename-branch() {
    if [[ $# -ne 1 ]]; then
        echo "Usage: rename-branch <new_name>"
        return 1
    fi

    local new_name="$1"
    local old_name=$(git branch --show-current)

    if [[ -z "$old_name" ]]; then
        echo "Error: Not in a git repository or on detached HEAD"
        return 1
    fi

    if [[ "$old_name" == "$new_name" ]]; then
        echo "Error: New name is same as current branch"
        return 1
    fi

    git branch -m "$new_name"
    git push -u origin "$new_name"
    git push origin --delete "$old_name"
    echo "✓ Renamed '$old_name' → '$new_name' locally and on remote"
}

# Open VS Code workspace from ~/repos (matched by dir basename, falling back to substring match).
# For score repos with no existing workspace file, auto-generate one that
# bundles module_template/score/process_description alongside the repo.
SCORE_ROOT="$HOME/repos/eclipse/score"
SCORE_EXTRA_REPOS=(module_template score process_description)
WORKSPACES_DIR="$HOME/repos"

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

# QNX SDP 8.0
export QNX_SDP_PATH="$HOME/qnx800"
export QNX_LICENSE_PATH="$HOME/.qnx/license"

# pyenv
if [[ -d "$HOME/.pyenv" ]]; then
    export PYENV_ROOT="$HOME/.pyenv"
    export PATH="$PYENV_ROOT/bin:$PATH"
    eval "$(pyenv init --path)"
    eval "$(pyenv init -)"
fi

# Machine-local overrides (untracked). Work machines: source "$DOTFILES_DIR/zsh/work.zsh" here.
[[ -f "$HOME/.zshrc.local" ]] && source "$HOME/.zshrc.local"

if command -v wt >/dev/null 2>&1; then eval "$(command wt config shell init zsh)"; fi
