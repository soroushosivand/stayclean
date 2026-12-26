#!/usr/bin/env bash
# install-checkout-guard.sh [--uninstall | --status] [--no-scan] <repo-dir>...
#
# Installs stayclean's optional post-checkout guard (repo/hooks/post-checkout) into each
# repo. Use it on repos whose old history still holds a known payload (scan-repo.sh prints
# HISTORY lines for them). After any checkout, switch, `git worktree add` or bisect step that
# lands on such a commit, the hook prints a loud warning and blocks npm scripts in that
# worktree until a clean commit is checked out. It flags the old commits; it deletes nothing.
#
#   (default)    install the hook, then run scan-repo.sh --history-only and record the
#                repo's own dormant payload blobs in <git dir>/stayclean/payload-blobs,
#                so the hook knows them on top of its built-in list
#   --no-scan    install without the history scan (built-in blob list only)
#   --status     show whether the guard is installed and which worktrees it has armed
#   --uninstall  disarm every worktree, then remove the hook and the blob list
#
# It refuses to replace a post-checkout hook it did not write, and it does not install into
# a core.hooksPath folder (those are often tracked, e.g. .husky): it prints what to do.
# Uses only bash, git, grep and sed. Part of stayclean. MIT License.

set -u
HERE=$(cd "$(dirname "$0")" && pwd)
HOOK_SRC="$HERE/hooks/post-checkout"
MODE=install SCAN=1 REPOS=()
usage() { echo "usage: $(basename "$0") [--uninstall | --status] [--no-scan] <repo-dir>..."; }
while [ $# -gt 0 ]; do
  case "$1" in
    --uninstall) MODE=uninstall ;;
    --status) MODE=status ;;
    --no-scan) SCAN=0 ;;
    -h|--help) usage; exit 0 ;;
    -*) usage >&2; exit 64 ;;
    *) REPOS+=("$1") ;;
  esac
  shift
done
[ ${#REPOS[@]} -gt 0 ] || { usage >&2; exit 64; }
[ -f "$HOOK_SRC" ] || { echo "missing $HOOK_SRC" >&2; exit 64; }

# Run the hook in every worktree of the repo (with an env var that makes it only disarm).
each_worktree() { git -C "$1" worktree list --porcelain | sed -n 's/^worktree //p'; }

rc=0
for r in "${REPOS[@]}"; do
  if ! top=$(git -C "$r" rev-parse --show-toplevel 2>/dev/null); then
    echo "skip $r: not a git worktree"; rc=1; continue
  fi
  common=$(cd "$top" && cd "$(git rev-parse --git-common-dir)" && pwd)
  hp=$(git -C "$top" config --get core.hooksPath)
  hook="$common/hooks/post-checkout"
  ours=no; [ -f "$hook" ] && grep -q 'stayclean-guard' "$hook" && ours=yes

  case $MODE in
  status)
    echo "$top: guard installed: $ours$([ -n "$hp" ] && echo " (core.hooksPath=$hp, so git runs hooks from there)")"
    [ -f "$common/stayclean/payload-blobs" ] && echo "  repo blob list: $(grep -cE '^[0-9a-f]{40,64}' "$common/stayclean/payload-blobs") id(s)"
    while read -r w; do
      g=$(git -C "$w" rev-parse --absolute-git-dir 2>/dev/null) || continue
      [ -d "$g/stayclean-guard" ] && echo "  ARMED: $w (this checkout holds a known payload)"
    done < <(each_worktree "$top")
    ;;
  uninstall)
    if [ $ours = yes ]; then
      while read -r w; do [ -d "$w" ] && (cd "$w" && STAYCLEAN_GUARD_DISARM=1 sh "$hook"); done < <(each_worktree "$top")
      rm -f "$hook"
    fi
    rm -f "$common/stayclean/payload-blobs"; rmdir "$common/stayclean" 2>/dev/null
    echo "$top: guard removed"
    ;;
  install)
    if [ -n "$hp" ]; then
      echo "skip $top: core.hooksPath is set ($hp). Git runs hooks from there, so copy"
      echo "     $HOOK_SRC to $hp/post-checkout yourself, or chain it from your own hook."
      rc=1; continue
    fi
    if [ -e "$hook" ] && [ $ours = no ]; then
      echo "skip $top: it already has a post-checkout hook that stayclean did not write."
      echo "     Add this line to that hook to chain the guard:  sh \"$common/hooks/stayclean-post-checkout\" \"\$@\""
      mkdir -p "$common/hooks" && cp "$HOOK_SRC" "$common/hooks/stayclean-post-checkout"
      rc=1; continue
    fi
    mkdir -p "$common/hooks" && cp "$HOOK_SRC" "$hook" && chmod +x "$hook" || { echo "failed: $top"; rc=1; continue; }
    if [ $SCAN = 1 ]; then
      ids=$(bash "$HERE/scan-repo.sh" --history-only "$top" | grep -E '^(HISTORY|PAYLOAD)' | grep -oE 'blob [0-9a-f]{40,64}' | cut -d' ' -f2 | sort -u)
      mkdir -p "$common/stayclean"
      { echo "# Dormant payload blobs found in this repo's history by stayclean scan-repo.sh ($(date +%F))."
        echo "# The checkout guard warns and blocks npm scripts when HEAD or the index holds one."
        [ -n "$ids" ] && printf '%s\n' "$ids"; } > "$common/stayclean/payload-blobs"
      echo "$top: guard installed; $(printf '%s\n' "$ids" | grep -c .) blob id(s) from this repo's history added to its list"
    else
      echo "$top: guard installed (built-in blob list only)"
    fi
    # Check the current checkout right away.
    (cd "$top" && sh "$hook" 0000000000000000000000000000000000000000 HEAD 1)
    ;;
  esac
done
exit $rc
