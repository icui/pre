#!/bin/sh
set -eu
case "${1:-}" in
  --version) echo 'codex-cli fixture'; exit ;;
  exec) ;;
  *) exit 2 ;;
esac
dir=$(dirname "$0")
if [ "${FAKE_CODEX_SIGNED_OUT:-}" = 1 ]; then
  cat "$dir/codex-missing-login.stderr" >&2
  cat "$dir/codex-missing-login.jsonl"
  exit 1
fi
for arg in "$@"; do
  case "$arg" in
    resume) cat "$dir/codex-resume.jsonl"; exit ;;
    --) break ;;
  esac
done
cat "$dir/codex-start-edit.jsonl"
