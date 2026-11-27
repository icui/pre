#!/bin/sh
# Replays a recorded `agy acp` session (antigravity-live-*.acp): `>> ` lines are what the CLI
# printed, `<< ` lines are where Pre wrote a line, so the script reads one from stdin there.
# The session request picks the fixture: session/resume replays the follow-up.
set -eu
case "${1:-}" in
  --version) echo '1.5.16 fixture'; exit ;;
  acp) ;;
  *) exit 2 ;;
esac
dir=$(dirname "$0")
log=${FAKE_AGY_STDIN_LOG:-/dev/null}
IFS= read -r init; printf '%s\n' "$init" >> "$log"
sed -n 's/^>> //p' "$dir/antigravity-live-start.acp" | head -1
IFS= read -r session; printf '%s\n' "$session" >> "$log"
if [ "${FAKE_AGY_SIGNED_OUT:-}" = 1 ]; then
  # Synthetic: the signed-out reply hasn't been recorded live.
  printf '%s\n' '{"jsonrpc":"2.0","id":2,"error":{"code":-32000,"message":"Authentication required"}}'
  exit 0
fi
case "$session" in
  *session/resume*) fixture="$dir/antigravity-live-resume.acp" ;;
  *) fixture="$dir/antigravity-live-start.acp" ;;
esac
exec 3<&0
sent=0
while IFS= read -r line; do
  case "$line" in
    '<< '*)
      sent=$((sent + 1))
      if [ "$sent" -gt 2 ]; then IFS= read -r reply <&3 || exit 0; printf '%s\n' "$reply" >> "$log"; fi ;;
    '>> '*)
      if [ "$sent" -ge 2 ]; then printf '%s\n' "${line#>> }"; fi ;;
  esac
done < "$fixture"
