#!/usr/bin/env bash
# Stands in for gh during the rehearsal: same commands, answered from the folder REHEARSAL_GITHUB.
#   <owner>/<repository>/<tag>/          the files of a release
#   <owner>/<repository>/<tag>.release   "draft prerelease date" of that release
#   <owner>/<repository>/attested        checksums of the files that carry a provenance attestation
# It knows only what the scripts ask. Needs jq.
set -euo pipefail

root=${REHEARSAL_GITHUB:?}

release_json() {
    local repository=$1 tag=$2 draft prerelease date folder=$root/$1/$2 file
    read -r draft prerelease date <"$folder.release"
    {
        for file in "$folder"/*; do
            [ -f "$file" ] || continue
            jq -n --arg name "$(basename "$file")" --arg digest "sha256:$(sha256sum "$file" | cut -d' ' -f1)" --argjson size "$(stat -c %s "$file")" \
                '{name: $name, digest: $digest, size: $size, updated_at: "-"}'
        done
    } | jq -s --arg tag "$tag" --argjson draft "$draft" --argjson prerelease "$prerelease" --arg date "$date" \
        '{tag_name: $tag, draft: $draft, prerelease: $prerelease, published_at: $date, assets: .}'
}

all_releases() {
    local file
    for file in "$root/$1"/*.release; do
        [ -f "$file" ] || continue
        release_json "$1" "$(basename "$file" .release)"
    done | jq -s 'sort_by(.published_at) | reverse'
}

not_found() {
    echo "gh: Not Found (HTTP 404)" >&2
    exit 1
}

command="${1:-} ${2:-}"
shift 2 || true
case $command in
    api\ repos/*)
        path=${command#api repos/}
        query=.
        [ "${1:-}" != --jq ] || query=$2
        repository=$(cut -d/ -f1,2 <<<"$path")
        case $path in
            */releases/latest) json=$(all_releases "$repository" | jq '[.[] | select((.draft or .prerelease) | not)] | first') ;;
            */releases/tags/*)
                tag=${path##*/}
                [ -f "$root/$repository/$tag.release" ] || not_found
                json=$(release_json "$repository" "$tag")
                ;;
            */releases\?*) json=$(all_releases "$repository") ;;
            *) echo "rehearsal-gh: $path?" >&2; exit 2 ;;
        esac
        [ "$json" != null ] || not_found
        jq -r "$query" <<<"$json"
        ;;
    "release download")
        tag=$1 dir=. output='' repository='' patterns=()
        shift
        while [ $# -gt 0 ]; do
            case $1 in
                -R) repository=$2; shift 2 ;;
                --dir) dir=$2; shift 2 ;;
                --output) output=$2; shift 2 ;;
                --pattern) patterns+=("$2"); shift 2 ;;
                *) shift ;;
            esac
        done
        for pattern in "${patterns[@]}"; do
            cp "$root/$repository/$tag/$pattern" "${output:-$dir/$pattern}"
        done
        ;;
    "release view") [ -f "$root/$3/$1.release" ] ;;
    "release create")
        mkdir -p "$root/$3/$1"
        echo "false true 2026-01-01T00:00:00Z" >"$root/$3/$1.release"
        ;;
    "release upload") cp -n "$2" "$root/$4/$1/" ;;
    "release delete-asset") mv "$root/$4/$1/$2" "$root/$4/removed-$2" ;;
    "attestation verify")
        if ! grep -q "^$(sha256sum "$1" | cut -d' ' -f1)" "$root/$3/attested"; then
            echo "Error: no attestations found for subject" >&2
            exit 1
        fi
        ;;
    *) echo "rehearsal-gh: $command?" >&2; exit 2 ;;
esac
