#!/usr/bin/env bash
# Writes the page of the repository in a tree: index.html, fr/index.html, the files they need, the public key
# and programs.tsv, the list of everything served.
#
# Usage: page.sh TREE     (the assembled tree, with rpm/, rpm-suse/, rpm-el10/, deb/ and arch/)
# The texts are in site/words.en and site/words.fr, the programs in programs.conf, the versions in the tree.
# site/house.css, house.js, signature.svg and manrope.woff2 are shared with the repository BaptGosse/helm.
set -euo pipefail

. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_settings
load_programs

TREE=${1:?usage: page.sh TREE}
[ -d "$TREE/rpm" ] && [ -d "$TREE/rpm-suse" ] && [ -d "$TREE/rpm-el10" ] && [ -d "$TREE/deb" ] && [ -d "$TREE/arch" ] || die "$TREE is not an assembled tree"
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

# A command is a ticket. @ stands for the names of the programs, which the page changes when others are chosen.
#   ticket WHAT COMMAND [NAMES] [STEP]
ticket() {
    local what=$1 command names=${3:-} step=${4:-}
    command=$(escape "$2")
    [ -z "$names" ] || command=${command//@/"<span class=\"names\">$(escape "$names")</span>"}
    printf '<div class="ticket"><div class="ticket-main">'
    [ -z "$step" ] || printf '<span class="step" aria-hidden="true">%s</span>' "$step"
    [ -z "$what" ] || printf '<p class="what">%s</p>' "$what"
    printf '<pre><code>%s</code></pre></div>' "$command"
    printf '<button class="stub" type="button" data-copied="%s">%s</button></div>\n' "${WORDS[copied]}" "${WORDS[copy]}"
}

# The hatching, the dots or the grid: always the same one for a name.
pattern_of() {
    local name=$1 sum=0 i patterns=(hatch dots grid)
    for ((i = 0; i < ${#name}; i++)); do sum=$((sum + $(printf '%d' "'${name:i:1}"))); done
    printf '%s' "${patterns[sum % 3]}"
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
    local name=$1 system rows='' newest earlier
    for system in "${SYSTEMS[@]}"; do
        newest=$(versions_of "$name" "$system" | head -n 1)
        [ -n "$newest" ] || continue
        earlier=$(versions_of "$name" "$system" | sed 1d | paste -sd' ' | sed 's/ /, /g')
        rows+="<tr><th scope=\"row\">${WORDS[system.short.$system]}</th>"
        rows+="<td><b>$(escape "$newest")</b>${earlier:+ <span class=\"soft\">${WORDS[program.and]} $(escape "$earlier")</span>}</td>"
        rows+="<td>$(processors_of "$name" "$system" "$newest")</td></tr>"$'\n'
    done
    [ -n "$rows" ] || return 0
    cat <<END
<article class="program $(pattern_of "$name")" id="$name">
<div class="inside">
<div class="face"><h3 class="label">$(escape "${PROGRAM[$name.title]}")</h3></div>
<div class="sheet">
<p>$(escape "${PROGRAM[$name.$SUMMARY]}")</p>
<table>
<thead><tr><th scope="col">${WORDS[program.system]}</th><th scope="col">${WORDS[program.version]}</th><th scope="col">${WORDS[program.processors]}</th></tr></thead>
<tbody>
$rows</tbody>
</table>
<p class="links"><a href="$(escape "${PROGRAM[$name.homepage]}")">${WORDS[program.site]}</a> <span class="soft">${WORDS[program.licence]} $(escape "${PROGRAM[$name.licence]}")</span></p>
</div>
</div>
</article>
END
}

# The other programs of a system: boxes to tick, or a sentence for a browser without script.
pick_block() {
    local system=$1 name checked=' checked'
    echo "<p class=\"others\">${WORDS[add.others]} $(served_on "$system" | sed 1d | paste -sd' ' | sed 's/ /, /g')</p>"
    echo "<fieldset class=\"pick\"><legend>${WORDS[add.pick]}</legend>"
    while IFS= read -r name; do
        echo "<label class=\"label\"><input type=\"checkbox\" value=\"$name\" autocomplete=\"off\"$checked> $name</label>"
        checked=
    done < <(served_on "$system")
    echo "</fieldset>"
}

# True when a package of the RHEL 10 family tree recommends ffmpeg and none requires it: only then the page says so.
el10_recommends_ffmpeg() {
    local file found=no
    while IFS= read -r file; do
        [[ $(basename "$file") == "$RELEASE_PACKAGE_NAME"-* ]] && continue
        if rpm -qp --requires "$file" 2>/dev/null | grep -q ffmpeg; then return 1; fi
        if rpm -qp --recommends "$file" 2>/dev/null | grep -q ffmpeg; then found=yes; fi
    done < <(tree_packages "$TREE" el10)
    [ "$found" = yes ]
}

# The commands of one system. They are the ones of README.md.
system_block() {
    local system=$1 base=$REPOSITORY_BASE_URL id=$REPOSITORY_ID release=$RELEASE_PACKAGE_NAME fpr=$REPOSITORY_KEY_FINGERPRINT first add install
    first=$(served_on "$system" | head -n 1)
    [ -n "$first" ] || return 0
    case $system in
        rpm)
            add="sudo dnf config-manager addrepo --from-repofile=$base/rpm/$id.repo"
            install="sudo dnf install $release @"
            ;;
        deb)
            add="sudo curl -fsSL --create-dirs -o /etc/apt/keyrings/$id.gpg $base/deb/$id.gpg -o /etc/apt/sources.list.d/$id.sources $base/deb/$id.sources"
            install="sudo apt update && sudo apt install $release @"
            ;;
        suse)
            add="sudo zypper addrepo $base/rpm-suse/$id.repo"
            install="sudo zypper install $release @"
            ;;
        el10)
            add="sudo dnf config-manager --add-repo $base/rpm-el10/$id.repo"
            install="sudo dnf install $release @"
            ;;
        arch)
            add="curl -fsSL $base/arch/$id.asc | sudo pacman-key --add - && sudo pacman-key --lsign-key $fpr && sudo pacman -U $base/arch/$release.pkg.tar.zst"
            install="printf '\\n[$id]\\nInclude = /etc/pacman.d/$id-mirrorlist\\n' | sudo tee -a /etc/pacman.conf >/dev/null && sudo pacman -Syu @"
            ;;
    esac
    echo "<section class=\"system\" id=\"$system\" aria-labelledby=\"$system-title\">"
    echo "<h3 id=\"$system-title\">${WORDS[system.$system]}</h3>"
    echo "<ol class=\"steps\"><li>$(ticket "${WORDS[add.first]}" "$add" '' 1)</li><li>$(ticket "${WORDS[add.second]}" "$install" "$first" 2)</li></ol>"
    [ "$(served_on "$system" | wc -l)" -lt 2 ] || pick_block "$system"
    echo "<div class=\"notes\">"
    case $system in
        rpm)
            echo "<p>${WORDS[rpm.ask]}</p>"
            echo "<div class=\"more\">"
            echo "<details><summary>Silverblue, Kinoite, Bazzite, dnf 4</summary>"
            ticket "${WORDS[rpm.atomic]}" "sudo curl -fsSLo /etc/yum.repos.d/$id.repo $base/rpm/$id.repo && rpm-ostree install $release @" "$first"
            ticket "${WORDS[rpm.old]}" "sudo dnf config-manager --add-repo $base/rpm/$id.repo"
            echo "</details>"
            echo "<details><summary>${WORDS[remove]}</summary>"
            ticket '' "sudo dnf remove @ $release" "$first"
            ;;
        suse)
            echo "<p>${WORDS[suse.ask]}</p>"
            echo "<div class=\"more\">"
            echo "<details><summary>${WORDS[remove]}</summary>"
            ticket '' "sudo zypper remove @ $release" "$first"
            ;;
        el10)
            echo "<p>${WORDS[rpm.ask]}</p>"
            if el10_recommends_ffmpeg; then echo "<p>${WORDS[el10.ffmpeg]}</p>"; fi
            echo "<div class=\"more\">"
            echo "<details><summary>${WORDS[remove]}</summary>"
            ticket '' "sudo dnf remove @ $release" "$first"
            ;;
        deb)
            echo "<p>${WORDS[note.deb]}</p>"
            echo "<div class=\"more\">"
            echo "<details><summary>${WORDS[remove]}</summary>"
            ticket '' "sudo apt purge @ $release" "$first"
            ;;
        arch)
            echo "<p>${WORDS[note.arch]}</p>"
            echo "<div class=\"more\">"
            echo "<details><summary>${WORDS[remove]}</summary>"
            ticket "${WORDS[remove.from.arch]}" "sudo pacman -Rns @ $release && sudo pacman-key --delete $fpr" "$first"
            ;;
    esac
    echo "</details></div></div></section>"
}

# The fingerprint as gpg and dnf show it: ten groups of four digits.
fingerprint_groups() {
    local i
    for ((i = 0; i < 40; i += 4)); do printf '<span>%s</span> ' "${REPOSITORY_KEY_FINGERPRINT:i:4}"; done
}

repeat() {
    local i
    for ((i = 0; i < $2; i++)); do printf '%s' "$1"; done
}

hardware() {
    repeat '<svg class="corner" aria-hidden="true"><use href="#corner"/></svg>' 4
    printf '<div class="castors" aria-hidden="true">'
    repeat '<svg viewBox="0 0 64 52"><use href="#castor"/></svg>' 4
    printf '</div>'
}

day() {
    local months number
    IFS='|' read -ra months <<<"${WORDS[months]}"
    number=$(date -u +%-d)
    [ "$1$number" != fr1 ] || number=1er
    printf '%s %s %s' "$number" "${months[$(date -u +%-m) - 1]}" "$(date -u +%Y)"
}

languages() {
    local lang=$1 href=$2 one name out=''
    for one in fr en; do
        out+=${out:+ <span aria-hidden=\"true\">/</span> }
        case $one in fr) name=Français ;; en) name=English ;; esac
        if [ "$one" = "$lang" ]; then
            out+="<a aria-current=\"true\" lang=\"$one\" aria-label=\"${one^^}, $name\">${one^^}</a>"
        else
            out+="<a href=\"$href\" lang=\"$one\" hreflang=\"$one\" aria-label=\"${one^^}, $name\">${one^^}</a>"
        fi
    done
    printf '%s' "$out"
}

write_page() {
    local lang=$1 target=$2 root=$3 other=$4 href=$5 page key name programs='' systems='' tabs='' served=''
    SUMMARY=summary
    [ "$lang" = en ] || SUMMARY=summary.$lang
    load_words "$lang"
    for name in "${PROGRAMS[@]}"; do programs+=$(program_block "$name")$'\n'; done
    for name in "${SYSTEMS[@]}"; do
        [ -n "$(served_on "$name")" ] || continue
        served+="${served:+ }$name"
        tabs+="<a class=\"label\" href=\"#$name\">${WORDS[system.short.$name]}</a>"
        systems+=$(system_block "$name")$'\n'
    done
    if [ -n "$served" ]; then
        programs="<div class=\"stack\">$programs</div>"
        systems="$(repeat '<svg class="latch" viewBox="0 0 80 60" aria-hidden="true"><use href="#latch"/></svg>' 2)<nav class=\"systems\" aria-label=\"${WORDS[systems.label]}\">$tabs</nav>$systems"
    else
        programs=''
        systems="<div class=\"empty\"><svg class=\"lamp lit\" viewBox=\"0 0 40 64\" aria-hidden=\"true\"><use href=\"#lamp\"/></svg><p>${WORDS[programs.none]}</p></div>"
    fi
    page=$(<"$ROOT_DIR/site/page.html")
    page=${page//"{{PROGRAMS}}"/"$programs"}
    page=${page//"{{SYSTEMS}}"/"$systems"}
    page=${page//"{{SERVED}}"/"$served"}
    page=${page//"{{HARDWARE}}"/"$(hardware)"}
    page=${page//"{{LANGUAGES}}"/"$(languages "$lang" "$href")"}
    page=${page//"{{SIGNATURE}}"/"$(grep -o '<path.*/>' "$ROOT_DIR/site/signature.svg")"}
    page=${page//"{{FINGERPRINT}}"/"$(fingerprint_groups)"}
    page=${page//"{{KEY_COMMAND}}"/"$(ticket "${WORDS[key.command]}" "curl -fsSL $REPOSITORY_BASE_URL/$REPOSITORY_ID.asc | gpg --show-keys --fingerprint")"}
    page=${page//"{{DAY}}"/"$(day "$lang")"}
    WORDS[lang]=$lang WORDS[root]=$root WORDS[other.lang]=$other WORDS[other.href]=$href
    for key in "${!WORDS[@]}"; do page=${page//"{{$key}}"/"${WORDS[$key]}"}; done
    page=${page//"{{ID}}"/"$REPOSITORY_ID"}
    page=${page//"{{PROJECT}}"/"$PROJECT_REPOSITORY"}
    page=${page//"{{DATE}}"/"$(date -u +%F)"}
    [[ $page != *"{{"* ]] || die "the page $lang has a word without a text: $(grep -o '{{[^}]*}}' <<<"$page" | head -n 1)"
    printf '%s\n' "$page" >"$target"
}

mkdir -p "$TREE/fr"
for file in house.css house.js page.css icon.svg manrope.woff2 manrope-OFL.txt; do cp "$ROOT_DIR/site/$file" "$TREE/"; done
cp "$TREE/rpm/$REPOSITORY_ID.asc" "$TREE/$REPOSITORY_ID.asc"
{
    printf 'system\tpackage\tprocessor\tversion\n'
    printf '%s\n' "$CONTENTS"
} >"$TREE/programs.tsv"
write_page en "$TREE/index.html" "" fr fr/
write_page fr "$TREE/fr/index.html" "../" en "../?lang=en"
note "page: $TREE/index.html and $TREE/fr/index.html"
