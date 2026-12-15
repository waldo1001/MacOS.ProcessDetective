#!/usr/bin/env bash
# Deploy Process Detective.app to several remote Macs in one run and end with a
# per-host summary. Hosts come from the arguments, or from scripts/remotes.txt
# when none are given. The bundle is fetched (or built) once and pushed to every
# host; a host that fails or is unreachable never stops the others, and any
# failure makes the whole run exit non-zero.
#
#   bash scripts/deploy-remotes.sh                      # every host in remotes.txt, latest release
#   bash scripts/deploy-remotes.sh waldomacmini2        # just these hosts
#   bash scripts/deploy-remotes.sh --tag=v0.1.1         # also: --local-build | --no-build
#
# Test seams: PD_DEPLOY_REMOTE replaces scripts/deploy-remote.sh, PD_REMOTES_FILE
# replaces scripts/remotes.txt. install-app.sh passes PD_LOCAL_RESULT so the local
# install shows up as the first summary line.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
DEPLOY_ONE="${PD_DEPLOY_REMOTE:-$ROOT/scripts/deploy-remote.sh}"
REMOTES_FILE="${PD_REMOTES_FILE:-$ROOT/scripts/remotes.txt}"

SOURCE=release
TAG=""
HOSTS=()
for a in "$@"; do
  case "$a" in
    --no-build)    SOURCE=existing ;;
    --local-build) SOURCE=local ;;
    --tag=*)       TAG="${a#--tag=}" ;;
    -*) echo "unknown arg: $a" >&2; exit 2 ;;
    *)  HOSTS+=("$a") ;;
  esac
done

if [ "${#HOSTS[@]}" -eq 0 ]; then
  [ -f "$REMOTES_FILE" ] || { echo "error: no hosts given and $REMOTES_FILE not found." >&2; exit 2; }
  while IFS= read -r line || [ -n "$line" ]; do
    line="${line%%#*}"
    line="$(echo "$line" | tr -d '[:space:]')"
    [ -n "$line" ] && HOSTS+=("$line")
  done < "$REMOTES_FILE"
fi
[ "${#HOSTS[@]}" -gt 0 ] || { echo "error: no remote hosts to deploy to (list is empty: $REMOTES_FILE)." >&2; exit 2; }

# Fetch or build the bundle once for all hosts, under the shared lock (unless the
# caller, install-app.sh, already holds it and has the bundle in place).
if [ "$SOURCE" != existing ]; then
  if [ -z "${PD_LOCK_HELD:-}" ]; then
    . "$ROOT/scripts/_lock.sh"
    acquire_lock "$ROOT"
    export PD_LOCK_HELD=1
  fi
  if [ "$SOURCE" = local ]; then bash scripts/build-app.sh; else bash scripts/fetch-release.sh ${TAG:+"$TAG"}; fi
fi

RESULTS=()
FAILED=""
for H in "${HOSTS[@]}"; do
  echo; echo "── Remote deploy → ${H} ──"
  rc=0
  bash "$DEPLOY_ONE" "$H" --no-build || rc=$?
  case "$rc" in
    0) RESULTS+=("✓ ${H}  deployed") ;;
    3) RESULTS+=("✗ ${H}  unreachable (no passwordless SSH)"); FAILED="$FAILED $H" ;;
    *) RESULTS+=("✗ ${H}  FAILED during deploy (exit $rc)"); FAILED="$FAILED $H" ;;
  esac
done

echo
echo "── Deploy summary ──"
[ -n "${PD_LOCAL_RESULT:-}" ] && echo "✓ this Mac  ${PD_LOCAL_RESULT}"
for line in "${RESULTS[@]}"; do echo "$line"; done

if [ -n "$FAILED" ]; then
  echo >&2
  echo "✗ Remote deploy FAILED for:$FAILED  (those Macs still run the OLD build)" >&2
  echo "  Retry just those with:  npm run deploy:remote --$FAILED --no-build" >&2
  exit 1
fi
echo "✓ All ${#HOSTS[@]} remote(s) up to date."
