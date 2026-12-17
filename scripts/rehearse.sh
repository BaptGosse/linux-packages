#!/usr/bin/env bash
# Full rehearsal of the repository on one computer, with a throwaway key, a made-up GitHub and containers.
#
# Usage: rehearse.sh WORKDIR RELEASE_FILES [SYSTEMS]
#   WORKDIR        empty folder, where everything is written: keyring, trees, logs. Nothing is written elsewhere.
#   RELEASE_FILES  folder with the files of one published release of openstentor and its SHA256SUMS, one that
#                  has the Fedora and the openSUSE rpm (0.4.0 does):
#                  gh release download v0.4.0 -R BaptGosse/OpenStentor --pattern '*.rpm' --pattern '*.deb' \
#                      --pattern '*.pkg.tar.zst' --pattern SHA256SUMS
#   SYSTEMS        clients to try, among rpm suse el10 deb arch (default: all five)
#   IMAGE_SUSE     image of the openSUSE client (default: Tumbleweed; registry.opensuse.org/opensuse/leap:16.0 for Leap)
#
# Three publications, with the scripts that the workflow runs:
#   1. openstentor (a release with a Fedora and an openSUSE rpm, none for RHEL 10), bonjour (made up, for deb and
#      the RHEL 10 family), cigale (made up, for Arch only, from its archive) and criquet (made up, wants an
#      openSUSE rpm that its release lacks: refused), served at an address with a folder, like the one of GitHub
#      Pages; each client adds the repository and installs.
#   2. bonjour has an update, openstentor a release whose checksum is wrong: it is refused and its last version
#      stays; cigale a release without attestation: refused too. The address changes: each client updates and
#      follows, then the first address stops and the client still works.
#   3. the releases of bonjour are gone from GitHub: it stays served; openstentor is taken out of the list: it goes.
# Between them, a look without any change must find nothing to do.
# Needs podman, python3 and gpg. One container at a time, all with --rm.
set -euo pipefail

. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

[ $# -ge 2 ] || die "usage: rehearse.sh WORKDIR RELEASE_FILES [SYSTEMS]"
work=$(cd "$1" && pwd)
files=$(cd "$2" && pwd)
systems=${3:-rpm deb arch suse el10}
[ -z "$(ls -A "$work")" ] || die "$work must be empty"
need podman python3 gpg sha256sum

address_a=http://127.0.0.1:8081/linux-packages
address_b=http://127.0.0.1:8082
image_rpm=registry.fedoraproject.org/fedora:44
image_deb=docker.io/library/debian:stable-slim
image_arch=docker.io/library/archlinux:base-devel
image_suse=${IMAGE_SUSE:-registry.opensuse.org/opensuse/tumbleweed:latest}
image_el10=docker.io/library/almalinux:10
github=$work/github
mkdir -p "$work"/{log,gnupg,bin,live-a,live-b,make,cache/dnf,cache/pacman} "$github"
chmod 700 "$work/gnupg"
cp "$SCRIPTS_DIR/rehearsal-gh.sh" "$work/bin/gh"

pids=()
cleanup() {
    local pid
    for pid in "${pids[@]}"; do kill "$pid" 2>/dev/null || true; done
}
trap cleanup EXIT

make_key() {
    local passphrase=rehearsal-only
    export GNUPGHOME=$work/gnupg
    gpg --batch --pinentry-mode loopback --passphrase "$passphrase" --quick-generate-key "Rehearsal key" rsa3072 cert 1y 2>/dev/null
    REPOSITORY_KEY_FINGERPRINT=$(gpg --batch --list-keys --with-colons | awk -F: '$1=="fpr"{print $10; exit}')
    gpg --batch --pinentry-mode loopback --passphrase "$passphrase" --quick-add-key "$REPOSITORY_KEY_FINGERPRINT" rsa3072 sign 1y 2>/dev/null
    REPOSITORY_SIGNING_KEY=$(gpg --batch --pinentry-mode loopback --passphrase "$passphrase" --armor --export-secret-subkeys "$REPOSITORY_KEY_FINGERPRINT" 2>/dev/null)
    REPOSITORY_SIGNING_PASSPHRASE=$passphrase
    export REPOSITORY_SIGNING_KEY REPOSITORY_SIGNING_PASSPHRASE REPOSITORY_KEY_FINGERPRINT
    gpgconf --kill gpg-agent
    unset GNUPGHOME
}

# release REPOSITORY TAG DATE FILE...   publishes a release on the made-up GitHub
release() {
    local repository=$1 date=$3 folder=$github/$1/$2
    shift 3
    mkdir -p "$folder"
    cp -n "$@" "$folder/"
    [ -e "$folder/SHA256SUMS" ] || (cd "$folder" && sha256sum -- * >"$work/make/sums" && mv "$work/make/sums" SHA256SUMS)
    (cd "$folder" && sha256sum -- *) >>"$github/$repository/attested"
    echo "false false $date" >"$folder.release"
}

run() {
    local image=$1 log=$2
    shift 2
    podman run --rm --network=host --security-opt label=disable \
        -v "$ROOT_DIR:/repo:ro" -v "$work:/work" -v "$work/bin/gh:/usr/local/bin/gh:ro" \
        -v "$work/cache/dnf:/var/cache/libdnf5" -v "$work/cache/pacman:/var/cache/pacman/pkg" \
        -e REPOSITORY_SIGNING_KEY -e REPOSITORY_SIGNING_PASSPHRASE -e REPOSITORY_KEY_FINGERPRINT -e REPOSITORY_BASE_URL \
        -e REPOSITORY_CONFIG_REVISION -e PROGRAMS_FILE=/work/programs.conf -e REHEARSAL_GITHUB=/work/github \
        -e RETRY_PAUSE=0 -e GH_TOKEN=none -e ALLOW_NEW_TREE=yes "$image" "$@" >"$log" 2>&1
}

tools_rpm='dnf -y -q --setopt=keepcache=1 install createrepo_c rpm-build rpm-sign gnupg2 findutils diffutils dpkg zstd jq >/dev/null 2>&1'
tools_deb='apt-get update -qq >/dev/null && apt-get install -y -qq --no-install-recommends apt-utils gnupg gpgv xz-utils >/dev/null 2>&1'
tools_arch='pacman -Sy --noconfirm --needed base-devel zstd gnupg util-linux >/dev/null 2>&1'

# look N                 looks, and leaves the plan in step-N
look() {
    local step=$work/step-$1
    mkdir -p "$step"
    run "$image_rpm" "$step/look.log" bash -euo pipefail -c "$tools_rpm; cd /work/step-$1 && /repo/scripts/saved-tree.sh state previous && GITHUB_OUTPUT=look.out /repo/scripts/look.sh --state previous --out plan" \
        || die "look failed, see $step/look.log"
    sed 's/^/   /' "$step/plan/plan.tsv" | cut -f1-3 >&2
}

# publish N ADDRESS REVISION     the jobs of the workflow, one after the other
publish() {
    local n=$1 step=$work/step-$1
    export REPOSITORY_BASE_URL=$2 REPOSITORY_CONFIG_REVISION=$3
    note "== publication $n at $2"
    look "$n"
    grep -q '^changed=true' "$step/look.out" || die "nothing changed for the publication $n"
    run "$image_rpm" "$step/fetch.log" bash -euo pipefail -c "$tools_rpm; cd /work/step-$n && touch summary.md && GITHUB_STEP_SUMMARY=summary.md GITHUB_OUTPUT=fetch.out /repo/scripts/fetch.sh --plan plan --state previous --out . && /repo/scripts/saved-tree.sh tree previous && mkdir -p tree" \
        || die "fetch failed, see $step/fetch.log"
    sed 's/^/   /' "$step/summary.md" >&2
    local arguments="--packages /work/step-$n/packages --previous /work/step-$n/previous --out /work/step-$n/tree"
    note "   rpm"
    run "$image_rpm" "$step/rpm.log" bash -euo pipefail -c "$tools_rpm; /repo/scripts/build.sh rpm $arguments" || die "see $step/rpm.log"
    note "   deb"
    run "$image_deb" "$step/deb.log" bash -euo pipefail -c "$tools_deb; /repo/scripts/build.sh deb $arguments" || die "see $step/deb.log"
    note "   arch"
    run "$image_arch" "$step/arch.log" bash -euo pipefail -c "$tools_arch; /repo/scripts/build.sh arch $arguments" || die "see $step/arch.log"
    note "   check, page and save"
    run "$image_rpm" "$step/check.log" bash -euo pipefail -c "$tools_rpm; /repo/scripts/build.sh check $arguments && /repo/scripts/page.sh /work/step-$n/tree && /repo/scripts/saved-tree.sh save /work/step-$n/state.tsv /work/step-$n/tree $n" || die "see $step/check.log"
    cut -f1-4 "$step/tree/programs.tsv" | sed 's/^/   /' >&2
}

# expect N SYSTEM NAME VERSION    the tree of the publication N serves it; "none" for nothing
expect() {
    local found
    found=$(awk -F '\t' -v s="$2" -v n="$3" '$1==s&&$2==n{print $4}' "$work/step-$1/tree/programs.tsv" | sort -uV | paste -sd' ')
    [ "${found:-none}" = "$4" ] || die "publication $1: $3 for $2 is ${found:-none}, expected $4"
}

serve() {
    python3 -m http.server "$2" --bind 127.0.0.1 --directory "$1" >"$work/log/http-$2.log" 2>&1 &
    pids+=($!)
    SERVER_PID=$!
}

# Runs a command in the client of the moment. Its output goes to the log; a failure stops the rehearsal.
client() {
    printf '\n$ %s\n' "$1"
    if ! podman exec "$CLIENT" bash -euo pipefail -c "$1"; then
        podman stop -t 1 "$CLIENT" >/dev/null 2>&1 || true
        note_out "the client $CLIENT failed on: $1"
        exit 1
    fi
}

exec 3>&2
note_out() {
    printf 'error: %s\n' "$1" >&3
}

try_system() {
    local system=$1 image log=$work/log/client-$1.log server_a
    CLIENT=packages-rehearsal-$1
    case $system in rpm) image=$image_rpm ;; deb) image=$image_deb ;; arch) image=$image_arch ;; suse) image=$image_suse ;; el10) image=$image_el10 ;; esac
    note "== client $system"
    ln -sfn "$work/step-1/tree" "$work/live-a/linux-packages"
    ln -sfn "$work/step-2/tree" "$work/live-b-tree"
    serve "$work/live-a" 8081
    server_a=$SERVER_PID
    serve "$work/live-b-tree" 8082
    podman run -d --rm --name "$CLIENT" --network=host --security-opt label=disable "$image" sleep 3600 >/dev/null
    sleep 1
    {
        case $system in
            rpm)
                client "dnf config-manager addrepo --from-repofile=$address_a/rpm/baptgosse.repo && dnf -y install baptgosse-release openstentor && rpm -q openstentor baptgosse-release && grep -E '^(baseurl|gpgkey)=' /etc/yum.repos.d/baptgosse.repo"
                client "rpm -q --qf '%{RELEASE}\n' openstentor | grep -x 1.fc44"
                client "! dnf -q list --available bonjour 2>/dev/null"
                client "! dnf -q list --available criquet 2>/dev/null"
                ln -sfn "$work/step-2/tree" "$work/live-a/linux-packages"
                client "dnf -y --refresh upgrade && rpm -q baptgosse-release-3 && grep -x 'baseurl=$address_b/rpm/\$basearch' /etc/yum.repos.d/baptgosse.repo"
                kill "$server_a"
                client "dnf -y --refresh upgrade && dnf -y reinstall openstentor && dnf -y remove openstentor baptgosse-release && ! ls /etc/yum.repos.d | grep -x baptgosse.repo"
                ;;
            suse)
                client "zypper --non-interactive addrepo $address_a/rpm-suse/baptgosse.repo && zypper --non-interactive --gpg-auto-import-keys install baptgosse-release openstentor && rpm -q openstentor baptgosse-release && grep -E '^(baseurl|gpgkey)=' /etc/zypp/repos.d/baptgosse.repo"
                client "rpm -q --qf '%{RELEASE}\n' openstentor | grep -x 1.suse"
                client "test -x /usr/bin/openstentor && ! zypper --non-interactive search --match-exact bonjour | grep -q '| bonjour'"
                ln -sfn "$work/step-2/tree" "$work/live-a/linux-packages"
                client "zypper --non-interactive refresh && zypper --non-interactive update && rpm -q baptgosse-release-3 && grep -x 'baseurl=$address_b/rpm-suse/\$basearch' /etc/zypp/repos.d/baptgosse.repo"
                kill "$server_a"
                client "zypper --non-interactive refresh && zypper --non-interactive install --force openstentor && zypper --non-interactive remove openstentor baptgosse-release && ! rpm -q openstentor baptgosse-release && ! ls /etc/zypp/repos.d | grep -x baptgosse.repo"
                ;;
            el10)
                client "dnf config-manager --add-repo $address_a/rpm-el10/baptgosse.repo && dnf -y install baptgosse-release bonjour && bonjour && rpm -q bonjour baptgosse-release && grep -E '^(baseurl|gpgkey)=' /etc/yum.repos.d/baptgosse.repo"
                client "rpm -q --qf '%{RELEASE}\n' bonjour | grep -x 1.el10 && ! dnf -q list --available openstentor 2>/dev/null"
                ln -sfn "$work/step-2/tree" "$work/live-a/linux-packages"
                client "dnf -y --refresh upgrade && bonjour | grep -x 'bonjour 1.1' && rpm -q baptgosse-release-3 && grep -x 'baseurl=$address_b/rpm-el10/\$basearch' /etc/yum.repos.d/baptgosse.repo"
                kill "$server_a"
                client "dnf -y --refresh upgrade && dnf -y reinstall bonjour && dnf -y remove bonjour baptgosse-release && ! ls /etc/yum.repos.d | grep -x baptgosse.repo"
                ;;
            deb)
                client "apt-get update -qq && apt-get install -y -qq curl ca-certificates >/dev/null 2>&1 && curl -fsSL --create-dirs -o /etc/apt/keyrings/baptgosse.gpg $address_a/deb/baptgosse.gpg -o /etc/apt/sources.list.d/baptgosse.sources $address_a/deb/baptgosse.sources && apt-get update && apt-get install -y baptgosse-release openstentor bonjour && bonjour && dpkg -l openstentor bonjour baptgosse-release | grep ^ii"
                ln -sfn "$work/step-2/tree" "$work/live-a/linux-packages"
                client "apt-get update && apt-get upgrade -y && bonjour && dpkg -s baptgosse-release | grep -x 'Version: 3' && grep -x 'URIs: $address_b/deb' /etc/apt/sources.list.d/baptgosse.sources"
                kill "$server_a"
                client "apt-get update 2>&1 | tee /tmp/update && ! grep -E '^(W|E|Err)' /tmp/update && apt-get install -y --reinstall bonjour && apt-get purge -y openstentor bonjour baptgosse-release && ! ls /etc/apt/sources.list.d | grep baptgosse"
                ;;
            arch)
                client "pacman-key --init >/dev/null 2>&1 && pacman-key --populate archlinux >/dev/null 2>&1 && curl -fsSL $address_a/arch/baptgosse.asc | pacman-key --add - && pacman-key --lsign-key $REPOSITORY_KEY_FINGERPRINT && pacman -U --noconfirm $address_a/arch/baptgosse-release.pkg.tar.zst && printf '\n[baptgosse]\nInclude = /etc/pacman.d/baptgosse-mirrorlist\n' >>/etc/pacman.conf && pacman -Syu --noconfirm openstentor cigale && cigale && pacman -Q openstentor cigale baptgosse-release"
                ln -sfn "$work/step-2/tree" "$work/live-a/linux-packages"
                client "pacman -Syu --noconfirm && pacman -Q baptgosse-release | grep 'baptgosse-release 3-1' && grep -x 'Server = $address_b/arch/\$arch' /etc/pacman.d/baptgosse-mirrorlist"
                kill "$server_a"
                client "pacman -Syu --noconfirm && pacman -S --noconfirm cigale && pacman -Rns --noconfirm openstentor cigale && ! pacman -Q cigale"
                ;;
        esac
    } >"$log" 2>&1
    note "   done, see $log"
    podman stop -t 1 "$CLIENT" >/dev/null
    kill "${pids[@]}" 2>/dev/null || true
    pids=()
}

make_key
note "rehearsal key $REPOSITORY_KEY_FINGERPRINT"

# bonjour VERSION and cigale VERSION: small programs, one for deb only, one for Arch only.
make_bonjour() {
    local tree=$work/make/bonjour-$1
    mkdir -p "$tree/DEBIAN" "$tree/usr/bin"
    printf '#!/bin/sh\necho "bonjour %s"\n' "$1" >"$tree/usr/bin/bonjour"
    chmod 755 "$tree/usr/bin/bonjour" "$tree" "$tree/DEBIAN" "$tree/usr" "$tree/usr/bin"
    printf 'Package: bonjour\nVersion: %s\nArchitecture: all\nMaintainer: Nobody <nobody@example.org>\nDescription: Says hello\n' "$1" >"$tree/DEBIAN/control"
}
make_cigale() {
    local tree=$work/make/cigale-$1
    mkdir -p "$tree/usr/bin"
    printf '#!/bin/sh\necho "cigale %s"\n' "$1" >"$tree/usr/bin/cigale"
    chmod 755 "$tree/usr/bin/cigale"
    tar -C "$tree" -czf "$work/make/cigale-$1-linux-x86_64.tar.gz" usr
}
for version in 1.0 1.1; do
    make_bonjour "$version"
    make_cigale "$version"
done
run "$image_deb" "$work/log/make.log" bash -euc 'for v in 1.0 1.1; do dpkg-deb --root-owner-group --build /work/make/bonjour-$v /work/make/bonjour_${v}_all.deb; done' || die "see $work/log/make.log"

# bonjour for the RHEL 10 family (it recommends ffmpeg, like a program that wants it from EPEL) and criquet for Fedora.
cat >"$work/make/made-up.spec" <<'END'
Name:           %{pname}
Version:        %{pversion}
Release:        %{prelease}
Summary:        Made up for the rehearsal
License:        MIT
BuildArch:      noarch
Source0:        %{pname}
Recommends:     /usr/bin/ffmpeg

%description
Made up for the rehearsal.

%install
install -Dm755 %{SOURCE0} %{buildroot}/usr/bin/%{pname}

%files
/usr/bin/%{pname}
END
run "$image_rpm" "$work/log/make-rpm.log" bash -euo pipefail -c "$tools_rpm; "'
make_rpm() {
    printf "#!/bin/sh\necho \"%s %s\"\n" "$1" "$2" >/work/make/$1
    rpmbuild -bb --quiet --define "_topdir /work/make/top" --define "_sourcedir /work/make" --define "_rpmdir /work/make/rpms" \
        --define "_rpmfilename %{NAME}-%{VERSION}-%{RELEASE}.%{ARCH}.rpm" --define "pname $1" --define "pversion $2" --define "prelease $3" /work/make/made-up.spec
}
make_rpm bonjour 1.0 1.el10
make_rpm bonjour 1.1 1.el10
make_rpm criquet 1.0 1.fc44
' || die "see $work/log/make-rpm.log"

cat >"$work/programs.conf" <<'END'
[openstentor]
repository = BaptGosse/OpenStentor
title      = OpenStentor
summary    = Unofficial desktop companion for RØDECaster Pro II consoles.
summary.fr = Compagnon de bureau non officiel des consoles RØDECaster Pro II.
licence    = MPL-2.0
homepage   = https://openstentor.baptgosse.eu
rpm        = x86_64 aarch64
deb        = amd64 arm64
arch       = x86_64 aarch64

[bonjour]
repository = Nobody/bonjour
title      = Bonjour
summary    = Says "hello" & nothing more.
summary.fr = Dit « bonjour » & rien de plus.
licence    = MIT
deb        = all
el10       = noarch
versions   = 1

[criquet]
repository = Nobody/criquet
title      = Criquet
summary    = Wants an openSUSE package that its release does not have.
licence    = MIT
rpm        = noarch
suse       = x86_64

[cigale]
repository   = Nobody/cigale
title        = Cigale
summary      = It's a program that exists for Arch only.
summary.fr   = C'est un programme qui n'existe que pour Arch.
licence      = MIT
arch         = x86_64
arch.depends = sh
END
mapfile -t release_files < <(find "$files" -maxdepth 1 -type f ! -name '*.tar.gz' | sort)
release BaptGosse/OpenStentor v0.4.0 2026-01-02T00:00:00Z "${release_files[@]}"
release Nobody/bonjour v1.0 2026-01-02T00:00:00Z "$work/make/bonjour_1.0_all.deb" "$work/make/rpms/bonjour-1.0-1.el10.noarch.rpm"
release Nobody/criquet v1.0 2026-01-02T00:00:00Z "$work/make/rpms/criquet-1.0-1.fc44.noarch.rpm"
release Nobody/cigale 1.0 2026-01-02T00:00:00Z "$work/make/cigale-1.0-linux-x86_64.tar.gz"
publish 1 "$address_a" 2
expect 1 rpm openstentor 0.4.0-1.fc44
expect 1 suse openstentor 0.4.0-1.suse
expect 1 el10 openstentor none
expect 1 deb bonjour 1.0
expect 1 el10 bonjour 1.0-1.el10
expect 1 arch cigale 1.0-1
expect 1 rpm bonjour none
expect 1 suse bonjour none
expect 1 rpm criquet none
grep -qx 'refused=criquet' "$work/step-1/fetch.out" || die "criquet should have been refused, and only it"
grep -q 'criquet v1.0: refused.* no suse package for x86_64' "$work/step-1/summary.md" || die "criquet was not refused for its missing openSUSE package"
for pair in rpm:fc44 rpm-suse:suse rpm-el10:el10; do
    foreign=$(find "$work/step-1/tree/${pair%%:*}" -name '*.rpm' ! -name "baptgosse-release*" ! -name "*.${pair##*:}.*")
    [ -z "$foreign" ] || die "${pair%%:*} holds a package of another family: $foreign"
done

note "== a look without any change"
look 1-again
grep -q '^changed=false' "$work/step-1-again/look.out" || die "a look without any change found something to do"

release Nobody/bonjour v1.1 2026-02-02T00:00:00Z "$work/make/bonjour_1.1_all.deb" "$work/make/rpms/bonjour-1.1-1.el10.noarch.rpm"
release Nobody/cigale 1.1 2026-02-02T00:00:00Z "$work/make/cigale-1.1-linux-x86_64.tar.gz"
grep -v "$(sha256sum "$work/make/cigale-1.1-linux-x86_64.tar.gz" | cut -d' ' -f1)" "$github/Nobody/cigale/attested" >"$work/make/attested"
cp "$work/make/attested" "$github/Nobody/cigale/attested"
release BaptGosse/OpenStentor v0.4.1 2026-02-02T00:00:00Z "${release_files[@]}"
sed -i 's/^\(.\{60\}\)....\(.*amd64\.deb\)$/\10000\2/' "$github/BaptGosse/OpenStentor/v0.4.1/SHA256SUMS"
publish 2 "$address_b" 3
expect 2 deb openstentor 0.4.0
expect 2 suse openstentor 0.4.0-1.suse
expect 2 deb bonjour 1.1
expect 2 el10 bonjour 1.1-1.el10
expect 2 arch cigale 1.0-1
grep -qx 'refused=openstentor cigale' "$work/step-2/fetch.out" || die "openstentor and cigale should have been refused"
note "== a look without any change, after two refusals"
look 2-again
grep -q '^changed=false' "$work/step-2-again/look.out" || die "a refused release is taken again the same day"

for system in $systems; do try_system "$system"; done

mv "$github/Nobody/bonjour/v1.0.release" "$github/Nobody/bonjour/v1.0.gone"
mv "$github/Nobody/bonjour/v1.1.release" "$github/Nobody/bonjour/v1.1.gone"
awk '/^\[/{skip = ($0 == "[openstentor]")} !skip' "$work/programs.conf" >"$work/make/programs.conf"
cp "$work/make/programs.conf" "$work/programs.conf"
publish 3 "$address_b" 3
expect 3 deb bonjour 1.1
expect 3 deb openstentor none
expect 3 rpm openstentor none
expect 3 suse openstentor none
expect 3 el10 bonjour 1.1-1.el10
expect 3 arch cigale 1.0-1
note "rehearsal finished: logs in $work"
