#!/usr/bin/env bash
# Takes the packages of the releases that changed and checks them. A program that fails a check is refused:
# what it served stays, and the other programs are not affected.
#
# Usage: fetch.sh --plan DIR --state DIR --out DIR
#   --plan   what look.sh wrote
#   --state  folder with the state.tsv of the last publication, or without it
#   --out    empty folder: packages/<name>/{rpm,suse,el10,deb,arch,archive}/, packages/accepted.tsv, state.tsv
#
# The checks: every file is in SHA256SUMS with that sum, carries a build provenance attestation of the
# GitHub repository of the program, names the program inside, and every processor of programs.conf is there.
# Outputs: build=true when the trees must be rebuilt, remember=true when only the state changed, refused=
# with the programs refused today.
# Needs gh and GH_TOKEN, rpm, dpkg-deb, tar and zstd.
set -euo pipefail

. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_settings
load_programs
TEMPORARY=3

# ---------------------------------------------------------------------------------------------
# One program, in a process of its own (fetch.sh take NAME TAG FILES WORK OUT), so that its failure is contained.

# Moves a checked file to its place, under the name its metadata give, and notes its processor.
place() {
    local file=$1 system=$2 name=$3 arch=$4 target=$5
    [[ $target =~ ^[A-Za-z0-9._+~-]+$ ]] || die "$(basename "$file") would be named $target, which a repository cannot serve"
    mkdir -p "$OUT/$system"
    [ ! -e "$OUT/$system/$target" ] || die "two files of the release are $target"
    mv "$file" "$OUT/$system/$target"
    printf '%s\t%s\t%s\n' "${system/archive/arch}" "$name" "$arch" >>"$OUT/accepted.tsv"
}

attested() {
    local file=$1 attempt log
    for attempt in 1 2 3; do
        if log=$(gh attestation verify "$file" --repo "${PROGRAM[$NAME.repository]}" 2>&1); then return 0; fi
        sleep "$((attempt * ${RETRY_PAUSE:-5}))"
    done
    die "$(basename "$file") has no valid build provenance from ${PROGRAM[$NAME.repository]}: $(printf '%s' "$log" | grep -v '^$' | tail -n 1)"
}

take() {
    NAME=$1
    local tag=$2 files=$3 work=$4 file base name version arch release system wanted found
    OUT=$5
    mkdir -p "$work" "$OUT"
    local -a names=() patterns=()
    mapfile -t names < <(cut -f1 "$files")
    printf '%s\n' "${names[@]}" | grep -qx SHA256SUMS || die "the release $tag has no SHA256SUMS"
    for base in "${names[@]}"; do
        case $base in
            *.src.rpm | *.mga[0-9]*.rpm | *.oma[0-9]*.rpm) ;;
            *[.-]suse[.-]*) if is_listed suse "$NAME"; then patterns+=("$base"); fi ;;
            *.el10[._]*.rpm) if is_listed el10 "$NAME"; then patterns+=("$base"); fi ;;
            *.el[0-9]*.rpm) ;;
            *.rpm) if is_listed rpm "$NAME"; then patterns+=("$base"); fi ;;
        esac
    done
    if is_listed deb "$NAME"; then
        for base in "${names[@]}"; do case $base in *.deb) patterns+=("$base") ;; esac; done
    fi
    if is_listed arch "$NAME"; then
        found=no
        for base in "${names[@]}"; do case $base in *.pkg.tar.zst) patterns+=("$base"); found=yes ;; esac; done
        if [ "$found" = no ]; then
            for base in "${names[@]}"; do case $base in "$NAME"-*-linux-x86_64.tar.gz | "$NAME"-*-linux-aarch64.tar.gz) patterns+=("$base") ;; esac; done
        fi
    fi
    [ ${#patterns[@]} -gt 0 ] || die "the release $tag has no package for the systems of programs.conf"
    local -a options=(--pattern SHA256SUMS)
    for base in "${patterns[@]}"; do options+=(--pattern "$base"); done
    if ! gh release download "$tag" -R "${PROGRAM[$NAME.repository]}" --dir "$work" "${options[@]}" --skip-existing; then
        note "error: the files of $tag could not be downloaded"
        exit "$TEMPORARY"
    fi

    for base in "${patterns[@]}"; do
        file=$work/$base
        [ -s "$file" ] || die "$base was not downloaded"
        wanted=$(awk -v file="$base" '{ name = $2; sub(/^\*/, "", name); if (name == file) { print tolower($1); exit } }' "$work/SHA256SUMS")
        [ -n "$wanted" ] || die "$base is not in SHA256SUMS"
        found=$(sha256sum "$file" | cut -d' ' -f1)
        [ "$found" = "$wanted" ] || die "$base does not have the checksum of SHA256SUMS"
    done
    for base in "${patterns[@]}"; do attested "$work/$base"; done

    for base in "${patterns[@]}"; do
        file=$work/$base
        case $base in
            *.rpm)
                IFS=$TAB read -r name version release arch < <(rpm -qp --nosignature --qf '%{NAME}\t%{VERSION}\t%{RELEASE}\t%{ARCH}\n' "$file" 2>/dev/null) || die "$base is not an rpm package"
                case $base in *[.-]suse[.-]*) system=suse ;; *.el10[._]*) system=el10 ;; *) system=rpm ;; esac
                if [ "$name" = "$NAME" ]; then place "$file" "$system" "$name" "$arch" "$name-$version-$release.$arch.rpm"; fi
                ;;
            *.deb)
                IFS=$TAB read -r name version arch < <(dpkg-deb -W --showformat='${Package}\t${Version}\t${Architecture}\n' "$file") || die "$base is not a deb package"
                if [ "$name" = "$NAME" ]; then place "$file" deb "$name" "$arch" "${name}_${version#*:}_$arch.deb"; fi
                ;;
            *.pkg.tar.zst)
                tar --zstd -xOf "$file" .PKGINFO >"$work/pkginfo" 2>/dev/null || die "$base is not an Arch package"
                name=$(sed -n 's/^pkgname = //p' "$work/pkginfo")
                version=$(sed -n 's/^pkgver = //p' "$work/pkginfo")
                arch=$(sed -n 's/^arch = //p' "$work/pkginfo")
                if [ "$name" = "$NAME" ]; then place "$file" arch "$name" "$arch" "$name-$version-$arch.pkg.tar.zst"; fi
                ;;
            *.tar.gz)
                tar -tzf "$file" | sed 's|^\./||' | grep -q '^usr/' || die "$base holds no usr/ folder"
                arch=${base%.tar.gz}
                place "$file" archive "$NAME" "${arch##*-linux-}" "$base"
                ;;
        esac
        case ${name:-$NAME} in "$NAME") ;; *) note "$base is $name, not $NAME: left out" ;; esac
        name=
    done

    for system in "${SYSTEMS[@]}"; do
        for arch in ${PROGRAM[$NAME.$system]:-}; do
            awk -F '\t' -v s="$system" -v a="$arch" '$1==s&&($3==a||$3=="noarch"||$3=="all"||$3=="any"){ok=1} END{exit !ok}' "$OUT/accepted.tsv" 2>/dev/null \
                || die "the release $tag has no $system package for $arch"
        done
    done
}

need gh rpm dpkg-deb tar zstd sha256sum
if [ "${1:-}" = take ]; then
    shift
    take "$@"
    exit 0
fi

# ---------------------------------------------------------------------------------------------

PLAN='' STATE='' OUT=''
while [ $# -gt 0 ]; do
    case $1 in
        --plan) PLAN=${2:?}; shift 2 ;;
        --state) STATE=${2:?}/state.tsv; shift 2 ;;
        --out) OUT=${2:?}; shift 2 ;;
        *) die "usage: fetch.sh --plan DIR --state DIR --out DIR" ;;
    esac
done
[ -s "$PLAN/plan.tsv" ] && [ -n "$STATE" ] && [ -n "$OUT" ] || die "usage: fetch.sh --plan DIR --state DIR --out DIR"
[ -f "$STATE" ] || STATE=/dev/null
mkdir -p "$OUT/packages" "$OUT/work"
[ -z "$(ls -A "$OUT/packages")" ] || die "$OUT/packages must be empty"
: >"$OUT/packages/accepted.tsv"

today=$(date -u +%F)
summary=${GITHUB_STEP_SUMMARY:-/dev/stderr}
accepted=0
refused=()
{
    printf 'inputs\t%s\n' "$(cat "$PLAN/inputs")"
    awk -F '\t' '$1=="tree"' "$STATE"
} >"$OUT/state.tsv"

while IFS=$TAB read -r -u 9 name action tag digest entry published; do
    line=$(awk -F '\t' -v name="$name" '$1=="program"&&$2==name' "$STATE")
    if [ "$action" = fetch ]; then
        log=$OUT/work/$name.log
        code=0
        "$0" take "$name" "$tag" "$PLAN/files-$name.tsv" "$OUT/work/$name" "$OUT/work/$name-checked" 2>"$log" || code=$?
        sed 's/^/    /' "$log" >&2
        if [ "$code" = 0 ]; then
            mv "$OUT/work/$name-checked" "$OUT/packages/$name"
            cat "$OUT/packages/$name/accepted.tsv" >>"$OUT/packages/accepted.tsv"
            accepted=$((accepted + 1))
            line=$(printf 'program\t%s\t%s\t%s\t%s\t%s\t-\t-\t-\t-' "$name" "$tag" "$digest" "$entry" "$published")
            echo "- $name $tag: checked and taken" >>"$summary"
        elif [ "$code" = "$TEMPORARY" ]; then
            echo "- $name $tag: could not be downloaded, the next run tries again" >>"$summary"
        else
            reason=$(sed -n 's/^error: //p' "$log" | tail -n 1 | tr '\t' ' ')
            refused+=("$name")
            served='-' served_digest='-' served_date='-'
            if [ -n "$line" ]; then IFS=$TAB read -r _ _ served served_digest _ served_date _ <<<"$line"; fi
            line=$(printf 'program\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s' "$name" "$served" "$served_digest" "$entry" "$served_date" "$tag" "$digest" "$today" "${reason:-the check stopped, see the log}")
            echo "- **$name $tag: refused.** ${reason:-The check stopped, see the log}. What was served stays (${served/#-/nothing yet})." >>"$summary"
        fi
    fi
    if [ -n "$line" ]; then printf '%s\n' "$line" >>"$OUT/state.tsv"; fi
done 9<"$PLAN/plan.tsv"

[ ${#refused[@]} = 0 ] || note "refused: ${refused[*]}"
if [ "$accepted" -gt 0 ] || [ "$(cat "$PLAN/rebuild")" = yes ]; then
    output build=true
    output remember=false
else
    output build=false
    if cmp -s "$STATE" "$OUT/state.tsv"; then output remember=false; else output remember=true; fi
fi
output "refused=${refused[*]}"
