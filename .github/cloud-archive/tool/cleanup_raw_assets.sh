#!/usr/bin/env bash
set -euo pipefail

region="${1:?region required}"
consumed_file="${2:?consumed asset list required}"
older_than_hours="${3:-48}"
processed_tag="${4:?processed release tag required}"
repository="${GITHUB_REPOSITORY:?GITHUB_REPOSITORY required}"
cutoff="$(date -u -d "$older_than_hours hours ago" +%Y-%m-%dT%H:%M:%SZ)"

gh release view "$processed_tag" >/dev/null
while IFS= read -r path; do
  [[ -n "$path" ]] || continue
  name="$(basename "$path")"
  while IFS=$'\t' read -r asset_id created_at; do
    [[ -n "$asset_id" ]] || continue
    if [[ "$created_at" < "$cutoff" ]]; then
      echo "Deleting verified raw asset $name ($created_at)"
      if ! gh api --method DELETE \
        "/repos/$repository/releases/assets/$asset_id"; then
        if gh api \
          "/repos/$repository/releases/assets/$asset_id" \
          >/dev/null 2>&1; then
          echo "Failed to delete existing raw asset $name" >&2
          exit 1
        fi
        echo "Raw asset $name was already deleted by a parallel recovery job"
      fi
    else
      echo "Keeping $name until two reset windows have passed"
    fi
  done < <(
    gh api --paginate "/repos/$repository/releases?per_page=100" \
      --jq --arg name "$name" \
      '.[] | .assets[]? | select(.name == $name) | [.id, .created_at] | @tsv'
  )
done < "$consumed_file"
