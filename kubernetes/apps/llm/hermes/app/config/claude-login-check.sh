#!/bin/bash
# Claude login watchdog for hermes, run by a no-agent cron job: stdout goes to
# the Matrix home room verbatim and an empty stdout is a silent run. The init
# container copies it into /opt/data/scripts, the only place cron scripts load
# from. The job lives in /opt/data/cron and is created once, by hand:
#
#   kubectl -n llm exec deploy/hermes -c app -- hermes cron create "0 9 * * *" \
#     --no-agent --script claude-login-check.sh --deliver matrix \
#     --name claude-login-check
#
# A real one-turn request rather than `claude auth status`, which only reads
# the local credential and still says "logged in" after the login has been
# revoked or has expired server-side. It runs on CLAUDE_CODE_OAUTH_TOKEN, the
# same credential as the gateway: hermes keeps that variable in cron script
# environments on purpose (it is not one of the provider keys it scrubs).
set -u
# Hermes runs cron scripts with HOME=/opt/data/home (its per-profile home for
# subprocesses in a container); keep the CLI's config where the gateway's is.
export HOME=/opt/data
cd /tmp || exit 1

renew='Mint a new token on any machine with a browser, signed in to the Max account:
  claude setup-token
and paste it into the CLAUDE_CODE_OAUTH_TOKEN field of the "hermes" 1Password
item. external-secrets syncs it within the hour and reloader restarts hermes.'

if ! out=$(timeout 120 /opt/data/.local/bin/claude -p --model haiku --max-turns 1 \
  --tools '' --no-session-persistence 'Reply with the single word OK.' 2>&1 </dev/null); then
  printf 'Claude login check failed, so hermes cannot reach its models:\n\n%s\n\n%s\n' \
    "$(printf '%s\n' "$out" | tail -n 5)" "$renew"
  exit 0
fi

# The CLI warns days before a login's hard end date, but on stderr of a call
# that still succeeds, so a pass/fail check alone only alerts once it is down.
warn=$(printf '%s\n' "$out" | grep -iE 'sign-in|login|token|expir' || true)

# No documented warning precedes the setup-token's own one-year end, so count
# days since this pod first saw the token (a hash, never the token) and nag
# for its last 30 days. A new token resets the count.
state=/opt/data/scripts/.claude-token-first-seen
if [ -n "${CLAUDE_CODE_OAUTH_TOKEN:-}" ]; then
  id=$(printf '%s' "$CLAUDE_CODE_OAUTH_TOKEN" | sha256sum | cut -c1-16)
  seen_id='' seen_on=''
  [ -f "$state" ] && read -r seen_id seen_on <"$state"
  if [ "$seen_id" != "$id" ] || [ -z "$seen_on" ]; then
    seen_on=$(date +%F)
    printf '%s %s\n' "$id" "$seen_on" >"$state"
  fi
  age=$((($(date +%s) - $(date -d "$seen_on" +%s)) / 86400))
  if [ "$age" -ge 335 ]; then
    warn="${warn:+$warn
}The setup-token was first seen here on $seen_on ($age days ago); it ends a year after it was minted."
  fi
fi

if [ -n "$warn" ]; then
  printf 'The Claude sign-in hermes runs on is about to end:\n\n%s\n\n%s\n' "$warn" "$renew"
fi
exit 0
