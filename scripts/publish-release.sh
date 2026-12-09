#!/usr/bin/env bash
# Inputs are the already-tested artifacts from this workflow run.
set -euo pipefail
channel=${1:?stable or preview}
case "$channel" in
  stable)
    tag=$GITHUB_REF_NAME
    [[ "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]
    files=(release/Markowski-Update.pkg release/Markowski.dmg)
    metadata=(--verify-tag --title "Markowski ${tag#v}" --notes-file RELEASE_NOTES.md)
    latest=true
    prerelease=false
    ;;
  preview)
    tag="markowski-preview-$GITHUB_RUN_NUMBER"
    files=(package/Markowski-Update.pkg)
    metadata=(--target "$GITHUB_SHA" --prerelease --title "Markowski Preview · Build $GITHUB_RUN_NUMBER"
              --notes "Open Markowski-Update.pkg to update Markowski in Applications.")
    latest=false
    prerelease=true
    ;;
  *) exit 64 ;;
esac

release_url() {
  gh release view "$tag" --repo "$GITHUB_REPOSITORY" --json apiUrl --jq .apiUrl
}

snapshot() {
  gh api "$endpoint"
}

expected='{}'
for file in "${files[@]}"; do
  sum=$(sha256sum "$file")
  expected=$(jq -c --arg name "${file##*/}" --arg digest "sha256:${sum%% *}" '.[$name] = $digest' <<< "$expected")
done

if ! endpoint=$(release_url); then
  gh release create "$tag" --repo "$GITHUB_REPOSITORY" --draft "${metadata[@]}"
  endpoint=$(release_url)
fi
release=$(snapshot)

# A retry may find a partial draft, or a fully published release. Only
# drafts can receive uploads. Never modify an existing public release.
jq -e --argjson preview "$prerelease" '.prerelease == $preview' <<< "$release" >/dev/null
draft=$(jq -r .draft <<< "$release")
if [[ "$draft" == true ]]; then
  for file in "${files[@]}"; do
    name=${file##*/}
    if ! jq -e --arg name "$name" --argjson expected "$expected" \
        'any(.assets[]; .name == $name and .state == "uploaded" and .digest == $expected[$name])' \
        <<< "$release" >/dev/null; then
      gh release upload "$tag" "$file" --repo "$GITHUB_REPOSITORY" --clobber
    fi
  done
fi

for attempt in {1..10}; do
  release=$(snapshot)
  if jq -e --argjson expected "$expected" \
      'all(.assets[]; .state == "uploaded") and
       ([.assets[] | {key: .name, value: .digest}] | from_entries) == $expected' \
      <<< "$release" >/dev/null; then
    if [[ "$draft" == true && "$(jq -r .draft <<< "$release")" == true ]]; then
      gh release edit "$tag" --repo "$GITHUB_REPOSITORY" --draft=false --latest="$latest"
    fi
    exit 0
  fi
  if (( attempt < 10 )); then sleep 3; fi
done
echo "Release verification failed for $tag. Check the complete asset set and its SHA-256 digests." >&2
exit 1
