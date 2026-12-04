# shellcheck shell=sh
# What this repository checks (lib.sh has what every hook shares): the staged Packer files'
# formatting before a commit, ./check.sh before a push. Sourced by pre-commit and pre-push;
# refuse (lib.sh) stops git with the reason.

# format_staged <files>: packer fmt over the staged Packer files, when Packer is installed.
format_staged() {
  hcl=$(printf '%s\n' "$1" | grep -E '\.pkr\.hcl$')
  if [ -n "$hcl" ] && command -v packer >/dev/null 2>&1; then
    for f in $hcl; do
      packer fmt -check "$f" >/dev/null || refuse "packer fmt would change $f: packer fmt packer/, then stage it again"
    done
  fi
}

# gate <files>: the repository's own check (./check.sh: unit tests, manifest, packer validate).
gate() {
  ./check.sh || refuse "./check.sh fails: fix it, commit that, push again"
}
