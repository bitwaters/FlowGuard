#!/bin/bash
set -euo pipefail
# Resolve annotated tags to commits. A tag name alone does not bind the binary.
tag="$GITHUB_REF_NAME"
[[ "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+(-rc\.[0-9]+)?$ ]]
[[ "$GITHUB_SHA" =~ ^[a-f0-9]{40}$ ]]
test "$(jq -r .commit dist/BUILD.json)" = "$GITHUB_SHA"
test "v$(jq -r .version dist/BUILD.json)" = "$tag"
endpoint="repos/$GITHUB_REPOSITORY/git/ref/tags/$tag"
for depth in 1 2 3 4 5; do
    object="$(gh api "$endpoint" --jq '.object | [.type, .sha] | @tsv')"
    read -r kind sha <<< "$object"
    [[ "$sha" =~ ^[a-f0-9]{40}$ ]]
    if [[ "$kind" == commit ]]; then
        if [[ "$sha" == "$GITHUB_SHA" ]]; then exit 0; fi
        echo "Tag changed after the build. Release stopped." >&2
        exit 1
    fi
    [[ "$kind" == tag ]]
    endpoint="repos/$GITHUB_REPOSITORY/git/tags/$sha"
done
exit 1
