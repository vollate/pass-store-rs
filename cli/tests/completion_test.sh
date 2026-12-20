#!/usr/bin/env bash
# Run with bash cli/tests/completion_test.sh (requires bash, zsh, fish and pwsh).
set -euo pipefail
cd "$(dirname "$0")/.."
export LC_ALL=C
store=$(mktemp -d)
trap 'rm -rf "$store"' EXIT
export PASSWORD_STORE_DIR="$store/"
mkdir -p "$store"/{.git/refs,work/.git/objects,empty,dir.gpg}
touch "$store"/{.git/refs/leak.gpg,work/.git/objects/leak.gpg,.gpg-id,README.md}
touch "$store"/{work/config,work/old.gpg.bak,work/login.gpg,'my pass.gpg'}

# Bash and Fish append a slash to directory candidates; Zsh and PowerShell don't.
check() {
    local slash=${1:-}
    sort | diff -u <(printf '%s\n' "dir.gpg$slash" "empty$slash" 'my pass' "work$slash" work/login) -
}

bash --noprofile --norc -c '
    source completion/bash/pars.bash
    words=(pars show ""); cword=2; cur=""
    _pars_store_entries
    printf "%s\n" "${COMPREPLY[@]}"
' | check /

zsh -f -c '
    _arguments() { :; }
    compadd() { print -rl -- "${(@P)2}"; }
    source completion/zsh/_pars
    words=(pars show "")
    _pars_store_entries
' | check

fish -N -c 'source completion/fish/pars.fish; complete -C "pars show "' | check /

pwsh -NoProfile -Command '
    Import-Module ./completion/pwsh/ParsCompletion.psm1
    Set-Location -LiteralPath $env:PASSWORD_STORE_DIR
    Get-PasswordStoreFiles -repoPath .

    # A miss must not fall back to completing files in the current directory.
    foreach ($prefix in @(".git/", "READ")) {
        $line = "pars -R . show $prefix"
        $matches = (TabExpansion2 $line $line.Length).CompletionMatches
        if ($matches | Where-Object { $_.CompletionText -ne $prefix }) {
            throw "Unexpected filesystem completion for $prefix"
        }
    }
' | check
