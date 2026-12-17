#!/usr/bin/env bash
# The tree served last and its state, kept as files of a release of this repository (tag repository-tree).
#
# Usage: saved-tree.sh state DIR            writes DIR/state.tsv, or nothing when no tree was saved yet
#        saved-tree.sh tree DIR             unpacks in DIR the tree that DIR/state.tsv names
#        saved-tree.sh save STATE TREE ID   saves both under the new name ID; TREE may be "same"
#
# Nothing is replaced: the new files are added first, then the ones older than the last two are removed,
# so that a run that stops in the middle loses nothing. Needs gh, tar and GH_TOKEN.
set -euo pipefail

. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_settings
need gh tar sha256sum

TAG=repository-tree

# Names of the files of the release, or nothing when the release does not exist.
saved_files() {
    local answer
    if answer=$(gh api "repos/$PROJECT_REPOSITORY/releases/tags/$TAG" --jq '.assets[].name' 2>&1); then
        printf '%s\n' "$answer"
    else
        case $answer in *"HTTP 404"*) ;; *) die "cannot read the release $TAG: $answer" ;; esac
    fi
}

states() {
    saved_files | grep -E '^state-[0-9]+(-[0-9]+)?\.tsv$' | sort -V || true
}

tree_of() {
    awk -F '\t' '$1=="tree"{print $2; exit}' "$1"
}

fetch_state() {
    gh release download "$TAG" -R "$PROJECT_REPOSITORY" --pattern "$1" --output "$2" --clobber || die "cannot download $1"
}

case ${1:-} in
    state)
        dir=${2:?usage: saved-tree.sh state DIR}
        mkdir -p "$dir"
        newest=$(states | tail -n 1)
        if [ -n "$newest" ]; then
            fetch_state "$newest" "$dir/state.tsv"
            note "last state: $newest"
        elif [ "${ALLOW_NEW_TREE:-no}" != yes ] && curl -fsS -o /dev/null "$REPOSITORY_BASE_URL/programs.tsv" 2>/dev/null; then
            die "$REPOSITORY_BASE_URL serves a tree but the release $TAG holds no state: starting again would lose what is served. Put the files back, or run by hand with \"start from nothing\""
        else
            note "no saved tree: this is the first publication"
        fi
        ;;
    tree)
        dir=${2:?usage: saved-tree.sh tree DIR}
        [ -s "$dir/state.tsv" ] || { note "no previous tree"; exit 0; }
        IFS=$TAB read -r _ file sum < <(awk -F '\t' '$1=="tree"' "$dir/state.tsv")
        [ -n "${sum:-}" ] || die "the state names no tree"
        saved=$(mktemp -d)/$file
        gh release download "$TAG" -R "$PROJECT_REPOSITORY" --pattern "$file" --output "$saved" --clobber || die "cannot download $file"
        echo "$sum  $saved" | sha256sum --check --quiet || die "$file is damaged"
        if tar -tf "$saved" | grep -qvE '^(rpm|rpm-suse|rpm-el10|deb|arch)(/|$)'; then die "$file holds something else than the rpm, deb and Arch trees"; fi
        tar -xf "$saved" -C "$dir" --no-same-owner
        note "previous tree: $file"
        ;;
    save)
        state=${2:?usage: saved-tree.sh save STATE TREE ID} tree=${3:?} id=${4:?}
        [[ $id =~ ^[0-9]+(-[0-9]+)?$ ]] || die "not an identifier: $id"
        work=$(mktemp -d)
        if ! gh release view "$TAG" -R "$PROJECT_REPOSITORY" >/dev/null 2>&1; then
            gh release create "$TAG" -R "$PROJECT_REPOSITORY" --prerelease \
                --title "Repository tree (read by the workflow, not to install from)" \
                --notes "The last trees of the rpm (Fedora, openSUSE, RHEL 10 family), deb and Arch repositories and their state. The Publish workflow reads and writes them: do not remove them."
        fi
        grep -v "^tree$TAB" "$state" >"$work/state-$id.tsv" || true
        if [ "$tree" = same ]; then
            grep "^tree$TAB" "$state" >>"$work/state-$id.tsv" || die "the state names no tree to keep"
        else
            tar -C "$tree" -cf "$work/repositories-$id.tar" rpm rpm-suse rpm-el10 deb arch
            gh release upload "$TAG" "$work/repositories-$id.tar" -R "$PROJECT_REPOSITORY"
            printf 'tree\t%s\t%s\n' "repositories-$id.tar" "$(sha256sum "$work/repositories-$id.tar" | cut -d' ' -f1)" >>"$work/state-$id.tsv"
        fi
        gh release upload "$TAG" "$work/state-$id.tsv" -R "$PROJECT_REPOSITORY"
        note "saved state-$id.tsv"

        mapfile -t kept < <(states | tail -n 2)
        wanted=("${kept[@]}")
        for file in "${kept[@]}"; do
            fetch_state "$file" "$work/kept-$file"
            wanted+=("$(tree_of "$work/kept-$file")")
        done
        while IFS= read -r file; do
            [[ $file =~ ^(state|repositories)-[0-9-]+\.(tsv|tar)$ ]] || continue
            printf '%s\n' "${wanted[@]}" | grep -qxF "$file" && continue
            gh release delete-asset "$TAG" "$file" -R "$PROJECT_REPOSITORY" --yes || note "warning: $file could not be removed"
        done < <(saved_files)
        ;;
    *) die "usage: saved-tree.sh state|tree|save ..." ;;
esac
