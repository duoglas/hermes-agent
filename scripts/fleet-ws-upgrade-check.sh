#!/usr/bin/env bash
set -euo pipefail

BRANCH="fleet/responses-websocket"
MODE="status"
REPO="."

usage() {
  cat <<'EOF'
Usage: scripts/fleet-ws-upgrade-check.sh [--repo PATH] [--status|--dry-run]

Read-only status is the default. --dry-run clones the repository into a
temporary directory, fetches upstream there, and attempts the rebase there.
The supplied checkout is never edited, checked out, rebased, or restarted.
EOF
}

while (($#)); do
  case "$1" in
    --repo)
      [[ $# -ge 2 ]] || { echo "--repo requires a path" >&2; exit 2; }
      REPO=$2
      shift 2
      ;;
    --status)
      MODE="status"
      shift
      ;;
    --dry-run)
      MODE="dry-run"
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "unknown argument: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

REPO_ROOT=$(git -C "$REPO" rev-parse --show-toplevel 2>/dev/null) || {
  echo "not a Git checkout: $REPO" >&2
  exit 2
}

require_remote() {
  local name=$1
  git -C "$REPO_ROOT" remote get-url "$name" 2>/dev/null || {
    echo "required remote '$name' is missing in $REPO_ROOT" >&2
    exit 2
  }
}

UPSTREAM_URL=$(require_remote origin)
FORK_URL=$(require_remote fork)
CURRENT_BRANCH=$(git -C "$REPO_ROOT" branch --show-current)
CURRENT_HEAD=$(git -C "$REPO_ROOT" rev-parse HEAD)
DIRTY_COUNT=$(git -C "$REPO_ROOT" status --porcelain=v1 | wc -l | tr -d ' ')

print_status() {
  echo "mode: status (read-only)"
  echo "repo: $REPO_ROOT"
  echo "branch: ${CURRENT_BRANCH:-DETACHED}"
  echo "head: $CURRENT_HEAD"
  echo "dirty entries: $DIRTY_COUNT"
  echo "upstream remote (origin): $UPSTREAM_URL"
  echo "fork remote (fork): $FORK_URL"

  if git -C "$REPO_ROOT" show-ref --verify --quiet "refs/heads/$BRANCH"; then
    local fleet_head
    fleet_head=$(git -C "$REPO_ROOT" rev-parse "$BRANCH")
    echo "canonical branch: $BRANCH"
    echo "canonical head: $fleet_head"
    if git -C "$REPO_ROOT" show-ref --verify --quiet refs/remotes/origin/main; then
      local counts
      counts=$(git -C "$REPO_ROOT" rev-list --left-right --count "origin/main...$BRANCH")
      echo "origin/main...$BRANCH (behind ahead): $counts"
    else
      echo "origin/main: unavailable locally (status mode never fetches)"
    fi
  else
    echo "canonical branch: missing ($BRANCH)"
    return 1
  fi
}

if [[ "$MODE" == "status" ]]; then
  print_status
  exit $?
fi

echo "mode: isolated dry-run"
echo "source repo (read-only): $REPO_ROOT"
echo "source head: $CURRENT_HEAD"
echo "source dirty entries (ignored by clone): $DIRTY_COUNT"

SANDBOX=$(mktemp -d "${TMPDIR:-/tmp}/fleet-ws-upgrade-check.XXXXXX")
cleanup() {
  rm -rf "$SANDBOX"
}
trap cleanup EXIT INT TERM

ISOLATED_REPO="$SANDBOX/repo"
git clone --quiet --no-hardlinks --no-checkout "$REPO_ROOT" "$ISOLATED_REPO"
git -C "$ISOLATED_REPO" remote rename origin source
git -C "$ISOLATED_REPO" remote add origin "$UPSTREAM_URL"
git -C "$ISOLATED_REPO" remote add fork "$FORK_URL"

git -C "$ISOLATED_REPO" fetch --quiet --no-tags origin main
git -C "$ISOLATED_REPO" fetch --quiet source \
  "refs/heads/$BRANCH:refs/remotes/source/$BRANCH"
git -C "$ISOLATED_REPO" switch --quiet --detach "refs/remotes/source/$BRANCH"
git -C "$ISOLATED_REPO" switch --quiet -C "$BRANCH"
git -C "$ISOLATED_REPO" rebase origin/main
git -C "$ISOLATED_REPO" diff --check origin/main...HEAD

echo "dry-run rebase: PASS"
echo "isolated head: $(git -C "$ISOLATED_REPO" rev-parse HEAD)"
echo "source checkout unchanged by design; temporary clone removed on exit"
