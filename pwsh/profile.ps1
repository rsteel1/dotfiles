$env:DOTFILES_DIR = Split-Path -Parent $PSScriptRoot

# Same prompt as zsh
if (Get-Command oh-my-posh -ErrorAction SilentlyContinue) {
    oh-my-posh init pwsh --config "$env:DOTFILES_DIR\zsh\config.omp.json" | Invoke-Expression
}

# PSReadLine and fzf need a real console, so skip them when input or output is redirected
if (-not [Console]::IsInputRedirected -and -not [Console]::IsOutputRedirected) {
    # zsh-autosuggestions and history options
    Set-PSReadLineOption -PredictionSource History -PredictionViewStyle InlineView
    Set-PSReadLineOption -HistoryNoDuplicates -MaximumHistoryCount 50000 -HistorySearchCursorMovesToEnd
    Set-PSReadLineKeyHandler -Key UpArrow   -Function HistorySearchBackward
    Set-PSReadLineKeyHandler -Key DownArrow -Function HistorySearchForward
    Set-PSReadLineKeyHandler -Key Tab       -Function MenuComplete

    # HIST_IGNORE_SPACE, keeping PSReadLine's default filter for secrets
    Set-PSReadLineOption -AddToHistoryHandler {
        param([string]$line)
        if ($line -match '^\s') { return $false }
        [Microsoft.PowerShell.PSConsoleReadLine]::GetDefaultAddToHistoryOption($line)
    }

    # Ctrl+R fuzzy history
    if ((Get-Command fzf -ErrorAction SilentlyContinue) -and (Get-Module -ListAvailable PSFzf)) {
        Import-Module PSFzf
        Set-PsFzfOption -PSReadlineChordReverseHistory 'Ctrl+r'
    }
}

# oh-my-zsh git aliases (gst, gco, ...)
if (Get-Module -ListAvailable git-aliases) { Import-Module git-aliases -DisableNameChecking }

function gho { gh browse @args }

# z <dir>; keep after oh-my-posh because both hook the prompt
if (Get-Command zoxide -ErrorAction SilentlyContinue) {
    zoxide init powershell | Out-String | Invoke-Expression
}
