#!/usr/bin/env bash
# Disposable Git repositories for the Git contract (plan step 26). Every run builds the same
# objects: identity, dates and configuration are fixed, so commit IDs are reproducible.
#   scripts/git-fixtures.sh <destination> [scenario ...]
# With no scenario, builds all of them. Each scenario is a repository at <destination>/<name>;
# `remote`, `remote-dirty` and `submodule` also create sibling helpers (<name>-origin.git, <name>-lib).
# Open one in Pre Dev to try the Git UI, or run scripts/git-contract.sh to compare backends.
# The contract and the cases are in .agents/skills/source-control/references/git-contract.md.
set -euo pipefail

ALL=(unborn ignored partial renames paths merge-conflict rebase-conflict detached remote remote-dirty branches branch-diff
     lfs lfs-clone submodule hooks locked reftable sha256)

[ $# -ge 1 ] || { echo "usage: $0 <destination> [scenario ...]" >&2; echo "scenarios: ${ALL[*]}" >&2; exit 2; }
DEST="$1"; shift
[ $# -gt 0 ] || set -- "${ALL[@]}"
mkdir -p "$DEST"
DEST="$(cd "$DEST" && pwd -P)"

# No user or system configuration, no hooks templates, no prompts.
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 LC_ALL=C GIT_TERMINAL_PROMPT=0 GIT_EDITOR=true
export GIT_AUTHOR_NAME="Pre Fixture" GIT_AUTHOR_EMAIL=fixture@pre.invalid
export GIT_COMMITTER_NAME="Pre Fixture" GIT_COMMITTER_EMAIL=fixture@pre.invalid
T=1767225600   # 2026-01-01T00:00:00Z; every commit is one minute later than the previous.
tick() { T=$((T + 60)); export GIT_AUTHOR_DATE="@$T +0000" GIT_COMMITTER_DATE="@$T +0000"; }
commit() { tick; git commit -q --no-verify -m "$1"; }
# Only directories this script made are replaced: each carries a pre-fixture marker in its Git
# directory. Anything else already at a scenario's path stops the script instead of being deleted.
clear() {
    [ -e "$1" ] || return 0
    [ -e "$1/.git/pre-fixture" ] || [ -e "$1/pre-fixture" ] \
        || { echo "error: $1 exists and wasn't made by $0; choose another destination" >&2; exit 1; }
    rm -rf "$1"
}
mark() { if [ -d "$1/.git" ]; then : >"$1/.git/pre-fixture"; else : >"$1/pre-fixture"; fi; }
init_repo() { clear "$1"; git init -q -b main --template= "${@:2}" "$1"; mark "$1"; }
new_repo() { init_repo "$DEST/$1" "${@:2}"; cd "$DEST/$1"; }
lines() { for i in $(seq 1 "$1"); do echo "line $i"; done; }

scenario_unborn() {
    new_repo unborn
    echo "staged" >a.txt
    git add a.txt
    echo "untracked" >untracked.txt
    mkdir dir && echo "nested" >dir/nested.txt
}

# A tracked file that a rule covers, and untracked ones covered by .gitignore and .git/info/exclude.
scenario_ignored() {
    new_repo ignored
    echo "tracked" >tracked.log && git add . && commit "Initial"
    echo "*.log" >.gitignore && git add . && commit "Ignore logs"
    mkdir -p .git/info && printf 'local.txt\ndir/\n' >.git/info/exclude
    mkdir dir
    for file in new.log local.txt dir/deep.txt 'dir/[a].txt' visible.txt; do echo "x" >"$file"; done
}

# file.txt has two hunks: the first is staged, the second only in the worktree (MM).
scenario_partial() {
    new_repo partial
    # Commented filter examples must leave staging and committing available.
    mkdir -p .git/info
    printf '  # *.psd filter=lfs diff=lfs merge=lfs -text\r\n' >.git/info/attributes
    lines 20 >file.txt; echo "other" >other.txt; echo "staged" >staged.txt
    git add . && commit "Initial"
    lines 20 | sed 's/^line 2$/line 2 staged/' >file.txt
    echo "staged change" >staged.txt
    git add file.txt staged.txt
    lines 20 | sed -e 's/^line 2$/line 2 staged/' -e 's/^line 18$/line 18 unstaged/' >file.txt
    echo "other change" >other.txt
}

scenario_renames() {
    new_repo renames
    lines 10 >old-name.txt; lines 12 >moved.txt; echo "gone" >gone.txt; echo "deleted" >kept-deleted.txt
    printf '#!/bin/sh\necho mode\n' >mode.sh
    git add . && commit "Initial"
    git mv old-name.txt new-name.txt
    mkdir moved && git mv moved.txt moved/renamed.txt && echo "line 13" >>moved/renamed.txt
    git rm -q gone.txt
    rm kept-deleted.txt
    chmod +x mode.sh
    echo "added" >added.txt && git add added.txt
    echo "untracked" >untracked.txt
}

# Names that break naive parsing: a leading dash, whitespace, a tab and a newline, quotes and a
# backslash, glob characters, decomposed Unicode, non-Latin directories, a symlink and binary data.
scenario_paths() {
    new_repo paths
    local names=("-dash.txt" "with space.txt" $'tab\there.txt' $'new\nline.txt' 'quote"and\back.txt'
                 "glob*[x]?.txt" $'cafe\xcc\x81.txt' "deep/a/b/c/d.txt" "日本語/ファイル.txt")
    for name in "${names[@]}"; do mkdir -p -- "$(dirname -- "$name")"; lines 8 >"$name"; done
    printf '\000\001\002binary\377' >binary.bin
    ln -s "with space.txt" link
    git add . && commit "Unusual paths"
    for name in "${names[@]}"; do lines 8 | sed 's/^line 2$/line 2 changed/' >"$name"; echo "line 9" >>"$name"; done
    printf '\000\001\002binary changed\377' >binary.bin
    rm link && ln -s -- "-dash.txt" link
}

# A merge stopped with every conflict kind: both modified (UU), deleted by them (UD), deleted by
# us (DU), both added (AA), plus a cleanly merged addition.
scenario_merge-conflict() {
    new_repo merge-conflict
    lines 6 >both.txt; echo "base" >modify-delete.txt; echo "base" >delete-modify.txt; echo "base" >clean.txt
    git add . && commit "Base"
    git switch -q -c feature
    lines 6 | sed 's/^line 3$/line 3 feature/' >both.txt
    git rm -q modify-delete.txt; echo "feature" >delete-modify.txt
    echo "feature" >added-both.txt; echo "feature only" >feature-only.txt
    git add . && commit "Feature"
    git switch -q main
    lines 6 | sed 's/^line 3$/line 3 main/' >both.txt
    echo "main" >modify-delete.txt; git rm -q delete-modify.txt
    echo "main" >added-both.txt; echo "main edit" >clean.txt
    git add . && commit "Main"
    tick; git merge -q --no-edit feature >/dev/null 2>&1 || true
}

scenario_rebase-conflict() {
    new_repo rebase-conflict
    lines 6 >shared.txt && git add . && commit "Base"
    git switch -q -c topic
    lines 6 | sed 's/^line 4$/line 4 topic/' >shared.txt && git add . && commit "Topic edit"
    echo "topic" >topic.txt && git add . && commit "Topic file"
    git switch -q main
    lines 6 | sed 's/^line 4$/line 4 main/' >shared.txt && git add . && commit "Main edit"
    git switch -q topic
    tick; git rebase -q main >/dev/null 2>&1 || true
}

scenario_detached() {
    new_repo detached
    for i in 1 2 3; do echo "$i" >"file$i.txt"; git add . && commit "Commit $i"; done
    git switch -q --detach HEAD~1
    echo "dirty" >>file1.txt
}

# A clone two commits ahead of and one behind its upstream, plus a local branch never pushed.
scenario_remote() { remote_clone remote; }

# The same with an uncommitted edit to file.txt, which the upstream's new commit also changes.
scenario_remote-dirty() { remote_clone remote-dirty; echo "dirty" >>"$DEST/remote-dirty/file.txt"; }

remote_clone() {
    local name="$1" origin="$DEST/$1-origin.git" seed="$DEST/$1-seed"
    init_repo "$origin" --bare
    init_repo "$seed" && cd "$seed"
    echo "one" >file.txt && git add . && commit "Upstream 1"
    echo "two" >>file.txt && git add . && commit "Upstream 2"
    git remote add origin "$origin" && git push -q origin main
    clear "$DEST/$name"
    git clone -q "$origin" "$DEST/$name" && mark "$DEST/$name"
    cd "$seed" && echo "three" >>file.txt && git add . && commit "Upstream 3" && git push -q origin main
    cd "$DEST/$name" && git fetch -q
    echo "local 1" >local.txt && git add . && commit "Unpushed 1"
    echo "local 2" >>local.txt && git add . && commit "Unpushed 2"
    git switch -q -c feature && echo "feature" >feature.txt && git add . && commit "Unpushed branch"
    git switch -q main
    rm -rf "$seed"
}

# Branch `two` shares its name with a tag on another commit; shared.txt differs between branches,
# and the worktree edits it, so switching to `two` must refuse.
scenario_branches() {
    new_repo branches
    echo "base" >shared.txt && git add . && commit "Base"
    git tag two
    git branch feature/one
    git switch -q -c two
    echo "two" >shared.txt && git add . && commit "Two"
    git switch -q main
    echo "main" >main.txt && git add . && commit "Main"
    echo "local edit" >shared.txt
}

# Branch `feature` renames, edits, deletes and adds files in two commits after `main` moved on,
# so Branch Changes must compare from the merge base. HEAD is `feature`.
scenario_branch-diff() {
    new_repo branch-diff
    lines 10 >old-name.txt; echo "gone" >gone.txt; lines 6 >shared.txt
    git add . && commit "Base"
    git switch -q -c feature
    git mv old-name.txt new-name.txt && echo "line 11" >>new-name.txt && git rm -q gone.txt
    git add . && commit "Rename and delete"
    echo "added" >"added file.txt" && lines 6 | sed 's/^line 5$/line 5 feature/' >shared.txt
    git add . && commit "Add and edit"
    git switch -q main
    lines 6 | sed 's/^line 1$/line 1 main/' >shared.txt && echo "main only" >main.txt
    git add . && commit "Main moves on"
    git switch -q feature
}

# An LFS pointer committed as plain bytes; the filter is configured but git-lfs need not exist.
scenario_lfs() {
    new_repo lfs
    echo "*.bin filter=lfs diff=lfs merge=lfs -text" >.gitattributes
    printf 'version https://git-lfs.github.com/spec/v1\noid sha256:%064d\nsize 4\n' 0 >asset.bin
    echo "text" >readme.txt
    git add . && commit "LFS pointer"
    git config filter.lfs.clean "git-lfs clean -- %f"
    git config filter.lfs.smudge "git-lfs smudge -- %f"
    git config filter.lfs.process "git-lfs filter-process"
    git config filter.lfs.required true
    printf 'version https://git-lfs.github.com/spec/v1\noid sha256:%064d\nsize 5\n' 1 >asset.bin
    echo "text change" >readme.txt
}

# What a clone of an LFS repository looks like without LFS installed: the attribute, no filter
# configuration, and a binary edited in place of the pointer.
scenario_lfs-clone() {
    new_repo lfs-clone
    echo "*.bin filter=lfs diff=lfs merge=lfs -text" >.gitattributes
    printf 'version https://git-lfs.github.com/spec/v1\noid sha256:%064d\nsize 4\n' 0 >asset.bin
    git add . && commit "LFS pointer"
    printf '\000\001binary\377' >asset.bin
}

# A submodule whose checkout moved to a new commit, plus an ordinary edit.
scenario_submodule() {
    local lib="$DEST/submodule-lib"
    init_repo "$lib" && cd "$lib"
    echo "lib" >lib.txt && git add . && commit "Lib 1"
    new_repo submodule
    echo "app" >app.txt && git add . && commit "App"
    git -c protocol.file.allow=always submodule add -q "$lib" lib
    commit "Add lib"
    cd lib && echo "lib 2" >>lib.txt && git add . && commit "Lib 2" && cd ..
    echo "app change" >app.txt
}

# A pre-commit hook that rejects every commit, with one staged change.
scenario_hooks() {
    new_repo hooks
    echo "base" >file.txt && git add . && commit "Base"
    mkdir -p .git/hooks
    printf '#!/bin/sh\necho "pre-commit hook rejected the commit" >&2\nexit 1\n' >.git/hooks/pre-commit
    chmod +x .git/hooks/pre-commit
    echo "change" >file.txt && git add file.txt
}

# A stale index.lock left by another process, with an unstaged edit.
scenario_locked() {
    new_repo locked
    echo "base" >file.txt && git add . && commit "Base"
    echo "change" >file.txt
    : >.git/index.lock
}

scenario_reftable() {
    new_repo reftable --ref-format=reftable
    echo "base" >file.txt && git add . && commit "Base"
    echo "change" >file.txt
}

scenario_sha256() {
    new_repo sha256 --object-format=sha256
    echo "base" >file.txt && git add . && commit "Base"
    echo "change" >file.txt
}

for name in "$@"; do
    declare -F "scenario_$name" >/dev/null || { echo "unknown scenario: $name (have: ${ALL[*]})" >&2; exit 2; }
    ( "scenario_$name" )
done
