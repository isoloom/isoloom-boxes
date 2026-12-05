#!/bin/sh
# The repository's static checks, before a push and in CI, each tool at a pinned version run
# through uv (https://docs.astral.sh/uv/): ruff (Python lint and format), shellcheck (shell
# scripts and hooks), actionlint and zizmor (GitHub Actions workflows: mistakes, then
# security); and PSScriptAnalyzer over the PowerShell scripts, through PowerShell (pwsh), which
# CI's runner has (elsewhere, without pwsh, it is skipped). ./check.sh runs the tests and
# Packer's own checks.
set -eu
cd "$(dirname "$0")"

RUFF=ruff==0.17.6
SHELLCHECK=shellcheck-py==0.11.0.1
ACTIONLINT=actionlint-py==1.7.12.25
ZIZMOR=zizmor==1.33.1
PSSCRIPTANALYZER=1.24.0

if ! command -v uvx >/dev/null 2>&1; then
  echo "lint.sh: uv isn't installed (https://docs.astral.sh/uv/getting-started/installation/)" >&2
  exit 1
fi

uvx "$RUFF" check tools tests
uvx "$RUFF" format --check tools tests
uvx --from "$SHELLCHECK" shellcheck -x check.sh lint.sh tools/*.sh .github/scripts/*.sh runners/*.sh packer/scripts/linux/*.sh packer/http/arch.sh.pkrtpl .githooks/*
uvx --from "$ACTIONLINT" actionlint
uvx "$ZIZMOR" --offline --min-severity low .github/workflows
if command -v pwsh >/dev/null 2>&1; then
  pwsh -NoProfile -NonInteractive -File .github/scripts/lint-powershell.ps1 -Version "$PSSCRIPTANALYZER"
elif [ -n "${CI:-}" ]; then
  echo "lint.sh: pwsh isn't installed: the PowerShell scripts weren't checked" >&2
  exit 1
else
  echo "lint.sh: pwsh isn't installed, the PowerShell scripts weren't checked" >&2
fi
echo "lint.sh: ok"
