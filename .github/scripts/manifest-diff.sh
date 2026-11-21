#!/usr/bin/env bash
# Renders each kustomize app that changed between the merge base and HEAD,
# on both sides, and writes the unified diff as Markdown.
#
# Usage: manifest-diff.sh <base-ref> <full-out.md> <comment-out.md>
#   full-out.md     complete diff (for the job summary)
#   comment-out.md  same diff, cut to fit into a PR comment
#
# Local use: .github/scripts/manifest-diff.sh main /tmp/full.md /tmp/comment.md
set -euo pipefail

base_ref=$1
full_out=$2
comment_out=$3
marker='<!-- manifest-diff -->'
comment_limit=60000 # GitHub refuses comments over 65536 characters

base=$(git merge-base "$base_ref" HEAD)
tmp=$(mktemp -d)
git worktree add --quiet --detach "$tmp/base" "$base"
trap 'git worktree remove --force "$tmp/base"; rm -rf "$tmp"' EXIT

has_kustomization() { [ -f "$1/kustomization.yaml" ] || [ -f "$1/kustomization.yml" ]; }

# The app of a file is its nearest parent dir with a kustomization, on either
# side, so added and deleted apps are found too.
app_dir() {
  local d
  d=$(dirname "$1")
  while [ "$d" != "." ]; do
    if has_kustomization "$d" || has_kustomization "$tmp/base/$d"; then
      echo "$d"
      return
    fi
    d=$(dirname "$d")
  done
}

render() {
  has_kustomization "$1" || return 0
  # The "kustomize build" job fails the PR on errors; here only show them.
  kustomize build --enable-helm "$1" 2>&1 || echo "# kustomize build failed"
}

mapfile -t apps < <(
  git diff --name-only "$base" HEAD -- argocd/ \
    | while read -r f; do app_dir "$f"; done \
    | sort -u
)

{
  echo "$marker"
  echo "## Manifest diff"
  echo
  echo "Rendered with \`kustomize build --enable-helm\`, base \`${base:0:7}\` vs. this PR."
  echo
} >"$full_out"

changed=0
for d in "${apps[@]}"; do
  render "$tmp/base/$d" >"$tmp/a.yaml"
  render "$d" >"$tmp/b.yaml"
  if diff -u --label "base/$d" --label "pr/$d" "$tmp/a.yaml" "$tmp/b.yaml" >"$tmp/d.diff"; then
    continue
  fi
  changed=$((changed + 1))
  plus=$(grep -c '^+[^+]' "$tmp/d.diff" || true)
  minus=$(grep -c '^-[^-]' "$tmp/d.diff" || true)
  {
    echo "<details><summary><code>$d</code> (+$plus / -$minus)</summary>"
    echo
    echo '```diff'
    cat "$tmp/d.diff"
    echo '```'
    echo
    echo "</details>"
    echo
  } >>"$full_out"
done

if [ "$changed" -eq 0 ]; then
  echo "No rendered changes." >>"$full_out"
fi

if [ "$(wc -c <"$full_out")" -le "$comment_limit" ]; then
  cp "$full_out" "$comment_out"
else
  {
    head -c "$comment_limit" "$full_out"
    echo
    echo '```'
    echo
    echo "</details>"
    echo
    echo "**Diff cut to fit into a comment. The full diff is in the job summary of the \"manifest diff\" check.**"
  } >"$comment_out"
fi
