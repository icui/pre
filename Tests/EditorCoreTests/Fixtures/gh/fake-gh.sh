#!/bin/bash
# Stands in for `gh` in Pre Dev checks (launch with -PreGHExecutable <this path>).
# State lives in /tmp/pre-fake-gh (or $FAKE_GH_DIR):
#   auth       "signed-in" (default) or "signed-out"
#   prs.json   what `gh pr list --json` prints (default [])
#   create     "ok" (default) or "fail"
# Every call is appended to args.log; `pr create` saves its stdin body to body.txt.
dir=${FAKE_GH_DIR:-/tmp/pre-fake-gh}
mkdir -p "$dir"
printf '%s\n' "$*" >> "$dir/args.log"
auth=$(cat "$dir/auth" 2>/dev/null || echo signed-in)
case "$1 $2" in
  "auth status")
    if [ "$auth" = signed-in ]; then
      printf 'github.com\n  ✓ Logged in to github.com account fixture (keyring)\n  - Active account: true\n'
      exit 0
    fi
    echo "You are not logged into any accounts on github.com" >&2; exit 1 ;;
  "pr list")
    [ "$auth" = signed-in ] || { echo "To get started with GitHub CLI, please run:  gh auth login" >&2; exit 4; }
    cat "$dir/prs.json" 2>/dev/null || echo "[]"; exit 0 ;;
  "pr create")
    cat > "$dir/body.txt"
    if [ "$(cat "$dir/create" 2>/dev/null || echo ok)" = fail ]; then
      echo "pull request create failed: GraphQL: No commits between main and feature (createPullRequest)" >&2; exit 1
    fi
    title=""; for a in "$@"; do case "$a" in --title=*) title=${a#--title=} ;; esac; done
    draft=false; for a in "$@"; do [ "$a" = --draft ] && draft=true; done
    printf '[{"number":42,"title":"%s","state":"OPEN","isDraft":%s,"url":"https://github.com/fixture/repo/pull/42","headRefName":"feature","baseRefName":"main","statusCheckRollup":[{"__typename":"CheckRun","status":"IN_PROGRESS","conclusion":""},{"__typename":"CheckRun","status":"COMPLETED","conclusion":"FAILURE"},{"__typename":"CheckRun","status":"COMPLETED","conclusion":"SUCCESS"}]}]\n' "$title" "$draft" > "$dir/prs.json"
    echo "https://github.com/fixture/repo/pull/42"; exit 0 ;;
  "--version "*) echo "gh version 0.0.0-fixture"; exit 0 ;;
esac
echo "fake-gh: unsupported: $*" >&2; exit 2
