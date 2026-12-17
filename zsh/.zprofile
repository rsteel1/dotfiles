# Login shells (VS Code, non-interactive tools): mise shims. Absent in devcontainers, so their toolchain wins.
[[ -x "$HOME/.local/bin/mise" ]] && eval "$("$HOME/.local/bin/mise" activate zsh --shims)"
