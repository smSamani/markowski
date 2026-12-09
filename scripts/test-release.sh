#!/usr/bin/env bash
# Exercise publication order and retries offline. No credentials or remote repository are used.
set -euo pipefail
publisher="$(cd "$(dirname "$0")" && pwd)/publish-release.sh"
sandbox=$(mktemp -d)
trap 'rm -rf "$sandbox"' EXIT
cd "$sandbox"
mkdir bin release
export PATH="$sandbox/bin:$PATH" GITHUB_REF_NAME=v1.2.3 GITHUB_REPOSITORY=fixture/local
unset GH_TOKEN GITHUB_TOKEN
echo pkg > release/Markowski-Update.pkg
echo dmg > release/Markowski.dmg
cat > bin/gh <<'MOCK'
#!/usr/bin/env bash
set -eu
echo "$1 ${2:-}" >> calls
case "$1 ${2:-}" in
  'release view') test -f snapshot && echo fixture ;;
  'release create')
    [[ " $* " == *" --draft "* ]]
    echo '{"draft":true,"prerelease":false,"assets":[]}' > snapshot ;;
  'release upload')
    jq -e '.draft' snapshot >/dev/null
    name=${4##*/}
    digest=$(sha256sum "$4")
    jq --arg n "$name" --arg d "sha256:${digest%% *}" \
      '.assets |= (map(select(.name != $n)) + [{name:$n,state:"uploaded",digest:$d}])' snapshot > changed
    mv changed snapshot ;;
  'api fixture')
    if [[ -f corrupt ]]; then jq '.assets[].digest = null' snapshot; else cat snapshot; fi ;;
  'release edit')
    [[ " $* " == *" --draft=false "* && " $* " == *" --latest=true "* ]]
    jq '.draft = false' snapshot > changed
    mv changed snapshot ;;
  *) exit 64 ;;
esac
MOCK
printf '#!/bin/sh\nexit 0\n' > bin/sleep
chmod +x bin/gh bin/sleep

touch corrupt
if bash "$publisher" stable; then exit 1; fi
jq -e '.draft and (.assets|length == 2)' snapshot >/dev/null
! grep -q 'release edit' calls || exit 1

# Retry the partial draft, then repeat against a published matching release.
rm corrupt
jq '.assets |= .[:1]' snapshot > changed && mv changed snapshot
bash "$publisher" stable
jq -e '.draft == false and (.assets|length == 2)' snapshot >/dev/null
: > calls
bash "$publisher" stable
! grep -Eq 'release (create|upload|edit)' calls || exit 1

# A different rebuilt asset must never overwrite a published file.
echo other > release/Markowski.dmg
if bash "$publisher" stable; then exit 1; fi
! grep -Eq 'release (upload|edit)' calls || exit 1
echo 'Release checks passed (missing digest, partial draft, published retry, digest mismatch).'
