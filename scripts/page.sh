#!/usr/bin/env bash
# Writes the page of the repository in a tree: index.html, fr/index.html, page.css, icon.svg, the public key
# and programs.tsv, the list of everything served.
#
# Usage: page.sh TREE     (the assembled tree, with rpm/, deb/ and arch/)
# The texts are in site/words.en and site/words.fr, the programs in programs.conf, the versions in the tree.
set -euo pipefail

. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_settings
load_programs

TREE=${1:?usage: page.sh TREE}
[ -d "$TREE/rpm" ] && [ -d "$TREE/deb" ] && [ -d "$TREE/arch" ] || die "$TREE is not an assembled tree"
CONTENTS=$(tree_contents "$TREE")
declare -A WORDS=()

load_words() {
    local line
    WORDS=()
    while IFS= read -r line || [ -n "$line" ]; do
        [ -n "$line" ] || continue
        WORDS[${line%%=*}]=${line#*=}
    done <"$ROOT_DIR/site/words.$1"
}

escape() {
    local text=$1
    text=${text//&/\&amp;}
    text=${text//</\&lt;}
    text=${text//>/\&gt;}
    text=${text//\"/\&quot;}
    printf '%s' "$text"
}

command_block() {
    printf '<div class="command"><pre><code>%s</code></pre></div>\n' "$(escape "$1")"
}

# Versions of a program on a system, the newest first, without the number of the packaging.
versions_of() {
    printf '%s\n' "$CONTENTS" | awk -F '\t' -v s="$2" -v n="$1" '$1==s&&$2==n{print $4}' \
        | { if [ "$2" = deb ]; then cat; else sed 's/-[^-]*$//'; fi; } | sort -uVr
}

processors_of() {
    local name=$1 system=$2 version=$3
    printf '%s\n' "$CONTENTS" | awk -F '\t' -v s="$system" -v n="$name" -v v="$version" '
        $1==s&&$2==n{ w=$4; if (s != "deb") sub(/-[^-]*$/, "", w); if (w == v) print $3 }' | sort -u | sed -E "s/^(noarch|all|any)\$/${WORDS[program.all]}/" | paste -sd'|' | sed 's/|/, /g'
}

served_on() {
    local name
    for name in "${PROGRAMS[@]}"; do
        if [ -n "$(versions_of "$name" "$1")" ]; then printf '%s\n' "$name"; fi
    done
}

program_block() {
    local name=$1 system rows='' newest earlier kept=no
    for system in "${SYSTEMS[@]}"; do
        if [ "$(versions_of "$name" "$system" | wc -l)" -gt 1 ]; then kept=yes; fi
    done
    for system in "${SYSTEMS[@]}"; do
        newest=$(versions_of "$name" "$system" | head -n 1)
        [ -n "$newest" ] || continue
        earlier=$(versions_of "$name" "$system" | sed 1d | paste -sd' ' | sed 's/ /, /g')
        rows+="<tr><th scope=\"row\">${WORDS[system.$system]}</th>"
        rows+="<td class=\"version\" data-label=\"${WORDS[program.version]}\">$(escape "$newest")</td>"
        rows+="<td data-label=\"${WORDS[program.processors]}\">$(processors_of "$name" "$system" "$newest")</td>"
        if [ -n "$earlier" ]; then
            rows+="<td data-label=\"${WORDS[program.earlier]}\">$(escape "$earlier")</td>"
        elif [ "$kept" = yes ]; then
            rows+="<td></td>"
        fi
        rows+="</tr>"$'\n'
    done
    [ -n "$rows" ] || return 0
    cat <<END
<article class="program" id="$name">
<div>
<h3>$(escape "${PROGRAM[$name.title]}")</h3>
<p>$(escape "${PROGRAM[$name.$SUMMARY]}")</p>
<p class="links"><a href="$(escape "${PROGRAM[$name.homepage]}")">${WORDS[program.site]}</a> <span>${WORDS[program.licence]} $(escape "${PROGRAM[$name.licence]}")</span></p>
</div>
<table>
<thead><tr><th scope="col">${WORDS[program.system]}</th><th scope="col">${WORDS[program.version]}</th><th scope="col">${WORDS[program.processors]}</th>$([ "$kept" = no ] || echo "<th scope=\"col\">${WORDS[program.earlier]}</th>")</tr></thead>
<tbody>
$rows</tbody>
</table>
</article>
END
}

# The commands of one system. They are the ones of README.md.
system_block() {
    local system=$1 base=$REPOSITORY_BASE_URL id=$REPOSITORY_ID release=$RELEASE_PACKAGE_NAME fpr=$REPOSITORY_KEY_FINGERPRINT first others
    first=$(served_on "$system" | head -n 1)
    others=$(served_on "$system" | sed 1d | paste -sd' ' | sed 's/ /, /g')
    [ -n "$first" ] || return 0
    echo "<article class=\"system\">"
    echo "<h3>${WORDS[system.$system]}</h3>"
    echo "<div>"
    case $system in
        rpm)
            command_block "sudo dnf config-manager addrepo --from-repofile=$base/rpm/$id.repo"
            command_block "sudo dnf install $release $first"
            ;;
        deb)
            command_block "sudo curl -fsSL --create-dirs -o /etc/apt/keyrings/$id.gpg $base/deb/$id.gpg -o /etc/apt/sources.list.d/$id.sources $base/deb/$id.sources"
            command_block "sudo apt update && sudo apt install $release $first"
            ;;
        arch)
            command_block "curl -fsSL $base/arch/$id.asc | sudo pacman-key --add - && sudo pacman-key --lsign-key $fpr && sudo pacman -U $base/arch/$release.pkg.tar.zst"
            command_block "printf '\\n[$id]\\nInclude = /etc/pacman.d/$id-mirrorlist\\n' | sudo tee -a /etc/pacman.conf >/dev/null && sudo pacman -Syu $first"
            ;;
    esac
    [ -z "$others" ] || echo "<p>${WORDS[add.others]} $others</p>"
    case $system in
        rpm)
            echo "<p>${WORDS[rpm.ask]}</p>"
            echo "<details><summary>Silverblue, Kinoite, Bazzite, dnf 4</summary>"
            echo "<p>${WORDS[rpm.atomic]}</p>"
            command_block "sudo curl -fsSLo /etc/yum.repos.d/$id.repo $base/rpm/$id.repo && rpm-ostree install $release $first"
            echo "<p>${WORDS[rpm.old]}</p>"
            command_block "sudo dnf config-manager --add-repo $base/rpm/$id.repo"
            echo "</details>"
            echo "<details><summary>${WORDS[remove]}</summary>"
            command_block "sudo dnf remove $first $release"
            ;;
        deb)
            echo "<p>${WORDS[note.deb]}</p>"
            echo "<details><summary>${WORDS[remove]}</summary>"
            command_block "sudo apt purge $first $release"
            ;;
        arch)
            echo "<p>${WORDS[note.arch]}</p>"
            echo "<details><summary>${WORDS[remove]}</summary>"
            echo "<p>${WORDS[remove.from.arch]}</p>"
            command_block "sudo pacman -Rns $first $release && sudo pacman-key --delete $fpr"
            ;;
    esac
    echo "</details>"
    echo "</div>"
    echo "</article>"
}

# One bar per digit of the fingerprint.
bars() {
    local i digit height
    for ((i = 0; i < 40; i++)); do
        digit=$((16#${REPOSITORY_KEY_FINGERPRINT:i:1}))
        height=$((4 + digit * 4))
        printf '<rect x="%s" y="%s" width="8" height="%s"/>' "$((i * 10 + 1))" "$((64 - height))" "$height"
    done
}

fingerprint_groups() {
    local i
    for ((i = 0; i < 40; i += 4)); do printf '<span>%s</span> ' "${REPOSITORY_KEY_FINGERPRINT:i:4}"; done
}

write_page() {
    local lang=$1 target=$2 root=$3 other=$4 href=$5 page key name programs='' systems=''
    SUMMARY=summary
    [ "$lang" = en ] || SUMMARY=summary.$lang
    load_words "$lang"
    for name in "${PROGRAMS[@]}"; do programs+=$(program_block "$name")$'\n'; done
    [[ $programs = *article* ]] || programs="<p>${WORDS[programs.none]}</p>"
    for name in "${SYSTEMS[@]}"; do systems+=$(system_block "$name")$'\n'; done
    page=$(<"$ROOT_DIR/site/page.html")
    page=${page//"{{PROGRAMS}}"/"$programs"}
    page=${page//"{{SYSTEMS}}"/"$systems"}
    page=${page//"{{BARS}}"/"$(bars)"}
    page=${page//"{{FINGERPRINT}}"/"$(fingerprint_groups)"}
    WORDS[lang]=$lang WORDS[root]=$root WORDS[other.lang]=$other WORDS[other.href]=$href
    for key in "${!WORDS[@]}"; do page=${page//"{{$key}}"/"${WORDS[$key]}"}; done
    page=${page//"{{BASE}}"/"$REPOSITORY_BASE_URL"}
    page=${page//"{{ID}}"/"$REPOSITORY_ID"}
    page=${page//"{{PROJECT}}"/"$PROJECT_REPOSITORY"}
    page=${page//"{{DATE}}"/"$(date -u +%F)"}
    [[ $page != *"{{"* ]] || die "the page $lang has a word without a text: $(grep -o '{{[^}]*}}' <<<"$page" | head -n 1)"
    printf '%s\n' "$page" >"$target"
}

mkdir -p "$TREE/fr"
cp "$ROOT_DIR/site/page.css" "$ROOT_DIR/site/icon.svg" "$TREE/"
cp "$TREE/rpm/$REPOSITORY_ID.asc" "$TREE/$REPOSITORY_ID.asc"
{
    printf 'system\tpackage\tprocessor\tversion\n'
    printf '%s\n' "$CONTENTS"
} >"$TREE/programs.tsv"
write_page en "$TREE/index.html" "" fr fr/
write_page fr "$TREE/fr/index.html" "../" en ../
note "page: $TREE/index.html and $TREE/fr/index.html"
