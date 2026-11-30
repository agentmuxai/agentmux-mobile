#!/usr/bin/env bash
# sync-deeplinks.sh — keep this app's copy of the deep-link registry current.
#
# The registry of `agentmux://` link destinations and the conformance file that
# every link parser runs live in the agentmux repository
# (crates/common/deeplinks/). This app keeps a copy of both in assets/deeplinks/
# at one pinned agentmux commit, written in assets/deeplinks/PIN.
#
# Usage:
#   scripts/sync-deeplinks.sh <agentmux-commit-sha>   fetch both files at that commit and pin it
#   scripts/sync-deeplinks.sh --check                 fail if the copies differ from the pinned commit
#
# A PR that moves the pin also moves the copies, and test/core/deeplinks runs
# the pinned conformance file against this app's parser.
set -euo pipefail

cd "$(dirname "$0")/.."

DIR=assets/deeplinks
BASE=https://raw.githubusercontent.com/agentmuxai/agentmux
FILES=(destinations.json conformance.json)

fetch() { # <sha> <name> <out>
  curl -fsSL "$BASE/$1/crates/common/deeplinks/$2" -o "$3"
}

case "${1:-}" in
  "" | -h | --help)
    sed -n '2,13p' "$0"
    exit 2
    ;;
  --check)
    [[ -f $DIR/PIN ]] || { echo "sync-deeplinks: $DIR/PIN is missing" >&2; exit 1; }
    sha=$(tr -d '[:space:]' <"$DIR/PIN")
    tmp=$(mktemp -d)
    trap 'rm -rf "$tmp"' EXIT
    bad=0
    for f in "${FILES[@]}"; do
      fetch "$sha" "$f" "$tmp/$f"
      if ! cmp -s "$tmp/$f" "$DIR/$f"; then
        echo "sync-deeplinks: $DIR/$f differs from agentmux $sha" >&2
        bad=1
      fi
    done
    if ((bad)); then
      echo "run: scripts/sync-deeplinks.sh $sha" >&2
      exit 1
    fi
    echo "sync-deeplinks: the copies match agentmux $sha"
    ;;
  *)
    sha=$1
    [[ $sha =~ ^[0-9a-f]{40}$ ]] || { echo "sync-deeplinks: give the full 40-character commit" >&2; exit 2; }
    mkdir -p "$DIR"
    for f in "${FILES[@]}"; do
      fetch "$sha" "$f" "$DIR/$f"
    done
    echo "$sha" >"$DIR/PIN"
    echo "sync-deeplinks: pinned agentmux $sha"
    ;;
esac
