#!/bin/bash
# Stands in for `gh` in Pre Dev checks (launch with -PreGHExecutable <this path>).
# State lives in /tmp/pre-fake-gh (or $FAKE_GH_DIR):
#   auth       "signed-in" (default) or "signed-out"
#   prs.json   what `gh pr list --json` prints (default [])
#   review-threads.json  what `gh api graphql` prints for PR review threads (default empty nodes)
#   reviews    "ok" (default) or "fail"
#   create     "ok" (default) or "fail"
#   delay      seconds every call waits first (default 0), to mimic a slow connection
# Every call is appended to args.log; `pr create` saves its stdin body to body.txt.
dir=${FAKE_GH_DIR:-/tmp/pre-fake-gh}
mkdir -p "$dir"
printf '%s\n' "$*" >> "$dir/args.log"
auth=$(cat "$dir/auth" 2>/dev/null || echo signed-in)
sleep "$(cat "$dir/delay" 2>/dev/null || echo 0)"
case "$1 $2" in
  "auth status")
    if [ "$auth" = signed-in ]; then
      printf 'github.com\n  ✓ Logged in to github.com account fixture (keyring)\n  - Active account: true\n'
      exit 0
    fi
    echo "You are not logged into any accounts on github.com" >&2; exit 1 ;;
  "pr list")
    [ "$auth" = signed-in ] || { echo "To get started with GitHub CLI, please run:  gh auth login" >&2; exit 4; }
    head=""; prev=""; for a in "$@"; do [ "$prev" = --head ] && head=$a; prev=$a; done
    [ -f "$dir/prs.json" ] || { echo "[]"; exit 0; }
    /usr/bin/python3 -I -c 'import json,sys; print(json.dumps([p for p in json.load(open(sys.argv[1])) if p.get("headRefName")==sys.argv[2]]))' "$dir/prs.json" "$head"; exit 0 ;;
  "pr create")
    cat > "$dir/body.txt"
    if [ "$(cat "$dir/create" 2>/dev/null || echo ok)" = fail ]; then
      echo "pull request create failed: GraphQL: No commits between main and feature (createPullRequest)" >&2; exit 1
    fi
    title=""; for a in "$@"; do case "$a" in --title=*) title=${a#--title=} ;; esac; done
    draft=false; for a in "$@"; do [ "$a" = --draft ] && draft=true; done
    printf '[{"number":42,"title":"%s","state":"OPEN","isDraft":%s,"url":"https://github.com/fixture/repo/pull/42","headRefName":"feature","headRepositoryOwner":{"login":"fixture"},"baseRefName":"main","statusCheckRollup":[{"__typename":"CheckRun","status":"IN_PROGRESS","conclusion":""},{"__typename":"CheckRun","status":"COMPLETED","conclusion":"FAILURE"},{"__typename":"CheckRun","status":"COMPLETED","conclusion":"SUCCESS"}]}]\n' "$title" "$draft" > "$dir/prs.json"
    echo "https://github.com/fixture/repo/pull/42"; exit 0 ;;
  "api graphql")
    [ "$auth" = signed-in ] || { echo "To get started with GitHub CLI, please run:  gh auth login" >&2; exit 4; }
    if [ "$(cat "$dir/reviews" 2>/dev/null || echo ok)" = fail ]; then
      echo "gh: GraphQL error fetching review threads" >&2; exit 1
    fi
    if [ -f "$dir/review-threads.json" ]; then
      cat "$dir/review-threads.json"; exit 0
    fi
    echo '{"data":{"repository":{"pullRequest":{"reviewThreads":{"nodes":[]}}}}}'; exit 0 ;;
  "--version "*) echo "gh version 0.0.0-fixture"; exit 0 ;;
esac
echo "fake-gh: unsupported: $*" >&2; exit 2
