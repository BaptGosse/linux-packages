#!/usr/bin/env bash
# Functions shared by the scripts. Source it, do not run it.

SCRIPTS_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT_DIR=$(cd "$SCRIPTS_DIR/.." && pwd)
TAB=$'\t'
SYSTEMS=(rpm deb arch suse el10)

die() {
    printf 'error: %s\n' "$*" >&2
    exit 1
}

note() {
    printf '%s\n' "$*" >&2
}

need() {
    local tool
    for tool in "$@"; do
        command -v "$tool" >/dev/null 2>&1 || die "$tool is not installed (the header of each script names its tools)"
    done
}

# Writes "name=value" for the next jobs of the workflow, or on the terminal.
output() {
    printf '%s\n' "$1" >>"${GITHUB_OUTPUT:-/dev/stdout}"
}

load_settings() {
    local line key value
    while IFS= read -r line || [ -n "$line" ]; do
        case $line in '' | '#'*) continue ;; esac
        key=${line%%=*}
        value=${line#*=}
        [[ $key =~ ^[A-Z_0-9]+$ ]] || die "settings.env: bad line: $line"
        value=${value#\"}
        value=${value%\"}
        if [ -z "${!key+x}" ]; then
            printf -v "$key" '%s' "$value"
        fi
        export "${key?}"
    done <"$ROOT_DIR/settings.env"
    [[ $REPOSITORY_BASE_URL =~ ^https?://[A-Za-z0-9.:-]+(/[A-Za-z0-9._~/-]*[A-Za-z0-9._~-])?$ ]] \
        || die "REPOSITORY_BASE_URL is not an address without a trailing slash: $REPOSITORY_BASE_URL"
    [ "$RELEASE_PACKAGE_NAME" = "$REPOSITORY_ID-release" ] || die "RELEASE_PACKAGE_NAME must be $REPOSITORY_ID-release"
    [[ $REPOSITORY_CONFIG_REVISION =~ ^[0-9]+$ ]] || die "REPOSITORY_CONFIG_REVISION must be a number"
    is_fingerprint "$REPOSITORY_KEY_FINGERPRINT" || die "REPOSITORY_KEY_FINGERPRINT must be 40 hexadecimal digits in capitals"
}

is_fingerprint() {
    [[ ${1:-} =~ ^[0-9A-F]{40}$ ]]
}

escape_sed() {
    printf '%s' "$1" | sed 's/[][\.*^$|/&]/\\&/g'
}

# ---------------------------------------------------------------------------------------------
# programs.conf

# Fills PROGRAMS (the names, in the order of the file) and PROGRAM (name.key to value).
load_programs() {
    local file=${PROGRAMS_FILE:-$ROOT_DIR/programs.conf} line name='' key value number=0
    PROGRAMS=()
    declare -gA PROGRAM=()
    [ -f "$file" ] || die "$file does not exist"
    while IFS= read -r line || [ -n "$line" ]; do
        number=$((number + 1))
        line=${line%$'\r'}
        [[ $line =~ ^[[:space:]]*(#.*)?$ ]] && continue
        if [[ $line =~ ^\[([a-z0-9][a-z0-9+.-]*)\][[:space:]]*$ ]]; then
            name=${BASH_REMATCH[1]}
            [ -z "${PROGRAM[$name.name]:-}" ] || die "programs.conf:$number: $name is there twice"
            is_release_name "$name" && die "programs.conf:$number: $name is the name of a package of the repository itself"
            PROGRAMS+=("$name")
            PROGRAM[$name.name]=$name
        elif [[ -n $name && $line =~ ^[[:space:]]*([a-z0-9.]+)[[:space:]]*=[[:space:]]*(.*[^[:space:]])[[:space:]]*$ ]]; then
            key=${BASH_REMATCH[1]}
            value=${BASH_REMATCH[2]}
            case $key in
                repository | title | summary | summary.fr | licence | homepage | rpm | suse | el10 | deb | arch | versions | prereleases | arch.depends) ;;
                *) die "programs.conf:$number: unknown setting $key" ;;
            esac
            [ -z "${PROGRAM[$name.$key]:-}" ] || die "programs.conf:$number: $key is there twice for $name"
            PROGRAM[$name.$key]=$value
        else
            die "programs.conf:$number: cannot read: $line"
        fi
    done <"$file"
    for name in "${PROGRAMS[@]}"; do check_program "$name"; done
}

check_program() {
    local name=$1 key
    for key in repository summary licence; do
        [ -n "${PROGRAM[$name.$key]:-}" ] || die "programs.conf: $name has no $key"
    done
    [[ ${PROGRAM[$name.repository]} =~ ^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$ ]] || die "programs.conf: $name: repository must be OWNER/NAME"
    [ -n "${PROGRAM[$name.rpm]:-}${PROGRAM[$name.suse]:-}${PROGRAM[$name.el10]:-}${PROGRAM[$name.deb]:-}${PROGRAM[$name.arch]:-}" ] || die "programs.conf: $name exists for no system: give rpm, deb or arch"
    for key in rpm suse el10 deb arch arch.depends; do
        [[ ${PROGRAM[$name.$key]:-} =~ ^[A-Za-z0-9_.+\ -]*$ ]] || die "programs.conf: $name: $key must be words separated by spaces"
    done
    : "${PROGRAM[$name.title]:=$name}"
    : "${PROGRAM[$name.summary.fr]:=${PROGRAM[$name.summary]}}"
    : "${PROGRAM[$name.homepage]:=https://github.com/${PROGRAM[$name.repository]}}"
    : "${PROGRAM[$name.versions]:=$KEEP_VERSIONS}"
    : "${PROGRAM[$name.prereleases]:=no}"
    [[ ${PROGRAM[$name.homepage]} =~ ^https://[^[:space:]\"\<\>]+$ ]] || die "programs.conf: $name: homepage must start with https://"
    [[ ${PROGRAM[$name.versions]} =~ ^[1-9]$ ]] || die "programs.conf: $name: versions goes from 1 to 9"
    [[ ${PROGRAM[$name.prereleases]} =~ ^(yes|no)$ ]] || die "programs.conf: $name: prereleases is yes or no"
}

# Changes when a setting of the program that decides what is taken from its releases changes.
program_entry() {
    local name=$1 key
    for key in repository rpm suse el10 deb arch prereleases arch.depends licence summary homepage; do
        printf '%s=%s\n' "$key" "${PROGRAM[$name.$key]:-}"
    done | sha256sum | cut -c1-16
}

# True when the program is in the list for this system. A program with an rpm line is also taken for suse and el10
# when its release has them, and need not have them.
is_listed() {
    case $1 in
        suse | el10) [ -n "${PROGRAM[$2.$1]:-}${PROGRAM[$2.rpm]:-}" ] ;;
        *) [ -n "${PROGRAM[$2.$1]:-}" ] ;;
    esac
}

former_ids() {
    local pair
    for pair in $FORMER_REPOSITORIES; do printf '%s\n' "${pair%%=*}"; done
}

former_address() {
    local pair
    for pair in $FORMER_REPOSITORIES; do
        if [ "${pair%%=*}" = "$1" ]; then printf '%s\n' "${pair#*=}"; fi
    done
}

# True for the package of the repository itself, under its name or a former one.
is_release_name() {
    local id
    [ "$1" = "$RELEASE_PACKAGE_NAME" ] && return 0
    for id in $(former_ids); do
        [ "$1" = "$id-release" ] && return 0
    done
    return 1
}

# ---------------------------------------------------------------------------------------------
# Packages. Every file of a tree has the name its own metadata give: the functions below rely on it.

# Prints "name TAB version TAB processor" from the name of a package file.
file_identity() {
    local base stem arch version release
    base=$(basename "$1")
    case $base in
        *.rpm)
            stem=${base%.rpm}
            arch=${stem##*.}
            stem=${stem%.*}
            release=${stem##*-}
            stem=${stem%-*}
            version=${stem##*-}-$release
            stem=${stem%-*}
            ;;
        *.deb)
            stem=${base%.deb}
            arch=${stem##*_}
            stem=${stem%_*}
            version=${stem##*_}
            stem=${stem%_*}
            ;;
        *.pkg.tar.zst)
            stem=${base%.pkg.tar.zst}
            arch=${stem##*-}
            stem=${stem%-*}
            release=${stem##*-}
            stem=${stem%-*}
            version=${stem##*-}-$release
            stem=${stem%-*}
            ;;
        *) die "not a package: $1" ;;
    esac
    printf '%s\t%s\t%s\n' "$stem" "$version" "$arch"
}

list_files() {
    local folder=$1
    shift
    [ -d "$folder" ] || return 0
    find "$folder" -type f "$@" | sort
}

# The folder of a system in a tree. The three rpm families never share one: a package of another family would win in
# dnf by its release number.
tree_dir() {
    case $1 in
        suse) echo rpm-suse ;;
        el10) echo rpm-el10 ;;
        *) echo "$1" ;;
    esac
}

is_rpm_system() {
    case $1 in rpm | suse | el10) return 0 ;; *) return 1 ;; esac
}

# The packages of one system in a tree.
tree_packages() {
    local tree=$1 system=$2
    case $system in
        rpm | suse | el10) list_files "$tree/$(tree_dir "$system")" -mindepth 2 -name '*.rpm' ;;
        deb) list_files "$tree/deb/pool" -name '*.deb' ;;
        arch) list_files "$tree/arch" -mindepth 2 -name '*.pkg.tar.zst' ;;
    esac
}

# Prints "system TAB name TAB processor TAB version" for each package of a tree, once.
tree_contents() {
    local tree=$1 system file name version arch
    for system in "${SYSTEMS[@]}"; do
        while IFS= read -r file; do
            IFS=$TAB read -r name version arch < <(file_identity "$file")
            printf '%s\t%s\t%s\t%s\n' "$system" "$name" "$arch" "$version"
        done < <(tree_packages "$tree" "$system")
    done | sort -u
}

words_of() {
    case $1 in
        rpm | suse | el10) printf '%s\n' "$RPM_ARCHES" ;;
        deb) printf '%s\n' "$DEB_ARCHES" ;;
        arch) printf '%s\n' "$ARCH_ARCHES" ;;
    esac
}

is_any_processor() {
    case $1 in noarch | all | any) return 0 ;; *) return 1 ;; esac
}

# Processors that must have a repository for a system: the settings, the programs, and those the previous
# tree served, because a computer that asks for a folder that went away gets an error.
served_arches() {
    local system=$1 previous=$2 name arch
    {
        for arch in $(words_of "$system"); do echo "$arch"; done
        for name in "${PROGRAMS[@]}"; do
            for arch in ${PROGRAM[$name.$system]:-}; do echo "$arch"; done
        done
        case $system in
            deb) [ ! -d "$previous/deb/dists/stable/main" ] || find "$previous/deb/dists/stable/main" -mindepth 1 -maxdepth 1 -type d -name 'binary-*' -printf '%f\n' | sed 's/^binary-//' ;;
            *) [ ! -d "$previous/$(tree_dir "$system")" ] || find "$previous/$(tree_dir "$system")" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' ;;
        esac
    } | grep -vxE 'noarch|all|any' | sort -u
}

# Reads "name TAB arch TAB version TAB path TAB priority" lines, prints "arch TAB path" for the highest
# versions of each name and processor, as many as the program keeps. For one version, the highest priority wins.
keep_newest() {
    local name
    local -a limits=()
    for name in "${PROGRAMS[@]}"; do limits+=("$name=${PROGRAM[$name.versions]}"); done
    sort -t "$TAB" -k1,1 -k2,2 -k3,3Vr -k5,5nr | awk -F '\t' -v only="${KEEP_ONLY:-0}" -v keep="$KEEP_VERSIONS" -v limits="${limits[*]}" '
        BEGIN { n = split(limits, pair, " "); for (i = 1; i <= n; i++) { split(pair[i], part, "="); limit[part[1]] = part[2] } }
        { key = $1 "\t" $2
          if (key != lastkey) { count = 0; lastkey = key; lastversion = "" }
          if ($3 == lastversion) next
          lastversion = $3; count++
          most = only ? only : ($1 in limit ? limit[$1] : keep)
          if (count <= most) print $2 "\t" $4 }'
}

# Same selection, but only the highest version of each name and processor.
keep_latest() {
    KEEP_ONLY=1 keep_newest
}

# ---------------------------------------------------------------------------------------------
# The signing key

setup_gpg() {
    need gpg
    [ -n "${REPOSITORY_SIGNING_KEY:-}" ] || die "REPOSITORY_SIGNING_KEY is empty: give the armored private key in the environment"
    if [ -z "${GNUPGHOME:-}" ]; then
        GNUPGHOME=$(mktemp -d)
        note "GNUPGHOME was not set: the key is imported into $GNUPGHOME, which stays after the run"
    fi
    export GNUPGHOME
    chmod 700 "$GNUPGHOME"
    GPG_OPTS=(--batch --yes --no-tty)
    PASSFILE=
    if [ -n "${REPOSITORY_SIGNING_PASSPHRASE:-}" ]; then
        PASSFILE=$GNUPGHOME/passphrase
        (umask 077 && printf '%s' "$REPOSITORY_SIGNING_PASSPHRASE" >"$PASSFILE")
        GPG_OPTS+=(--pinentry-mode loopback --passphrase-file "$PASSFILE")
    fi
    printf '%s\n' "$REPOSITORY_SIGNING_KEY" | gpg "${GPG_OPTS[@]}" --import 2>/dev/null || die "the signing key cannot be imported"
    local secrets
    secrets=$(gpg --batch --list-secret-keys --with-colons | awk -F: '$1=="sec"||$1=="sec#"{n++} END{print n+0}')
    [ "$secrets" = 1 ] || die "the keyring holds $secrets secret keys, exactly one is expected: use an empty GNUPGHOME"
    KEY_FPR=$(gpg --batch --list-secret-keys --with-colons | awk -F: '$1=="fpr"{print $10; exit}')
    is_fingerprint "$KEY_FPR" || die "cannot read the fingerprint of the signing key"
    [ "$KEY_FPR" = "$REPOSITORY_KEY_FINGERPRINT" ] || die "the signing key is $KEY_FPR but settings.env expects $REPOSITORY_KEY_FINGERPRINT"
    if ! gpg --batch --list-secret-keys --with-colons "$KEY_FPR" | awk -F: '$1=="ssb"&&$12~/s/{ok=1} $1=="sec"&&$12~/s/{ok=1} END{exit !ok}'; then
        die "the key has no signing key with its private part"
    fi
    trap 'gpgconf --kill gpg-agent >/dev/null 2>&1 || true' EXIT
}

# Signs FILE into OUT, replacing it.
sign_detached() {
    local file=$1 out=$2 armor=${3:-}
    local -a opts=("${GPG_OPTS[@]}" --local-user "$KEY_FPR" --detach-sign --output "$out")
    [ -z "$armor" ] || opts+=(--armor)
    gpg "${opts[@]}" "$file" || die "cannot sign $file"
}

export_public_key() {
    local dir=$1
    gpg --batch --export --armor "$KEY_FPR" >"$dir/$REPOSITORY_ID.asc"
    gpg --batch --export "$KEY_FPR" >"$dir/$REPOSITORY_ID.gpg"
    [ -s "$dir/$REPOSITORY_ID.asc" ] || die "cannot export the public key"
}
