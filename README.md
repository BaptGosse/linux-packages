# Linux packages by BaptGosse

One signed package repository (rpm, deb, pacman) for all the programs of [BaptGosse](https://github.com/BaptGosse):
<https://packages.baptgosse.eu>. Add it once; the usual update of the system then updates every program.

[En français](#en-français). For the owner: [what to do by hand](#what-the-owner-does-by-hand) and
[docs/maintenance.md](docs/maintenance.md).

## Use it

The key has this fingerprint, to compare before you trust it: `81F9713FF802032E525D7450016A27829811841F`.
The page of the repository lists the programs, and how to remove everything. `openstentor` is the example below.

Fedora, Nobara and other rpm systems of the Fedora family:

```
sudo dnf config-manager addrepo --from-repofile=https://packages.baptgosse.eu/rpm/baptgosse.repo
sudo dnf install baptgosse-release openstentor
```

openSUSE Leap 16.0 and Tumbleweed (`zypper` shows the key and asks whether to trust it):

```
sudo zypper addrepo https://packages.baptgosse.eu/rpm-suse/baptgosse.repo
sudo zypper install baptgosse-release openstentor
```

AlmaLinux, Rocky Linux, CentOS Stream, RHEL 10 (`dnf` 4 shows the key and asks whether to import it). A program that
wants `ffmpeg` only recommends it there: it comes from EPEL or RPM Fusion.

```
sudo dnf config-manager --add-repo https://packages.baptgosse.eu/rpm-el10/baptgosse.repo
sudo dnf install baptgosse-release openstentor
```

Debian, Ubuntu, Mint, Pop!_OS:

```
sudo curl -fsSL --create-dirs -o /etc/apt/keyrings/baptgosse.gpg https://packages.baptgosse.eu/deb/baptgosse.gpg -o /etc/apt/sources.list.d/baptgosse.sources https://packages.baptgosse.eu/deb/baptgosse.sources
sudo apt update && sudo apt install baptgosse-release openstentor
```

Arch, Manjaro, EndeavourOS:

```
curl -fsSL https://packages.baptgosse.eu/arch/baptgosse.asc | sudo pacman-key --add - && sudo pacman-key --lsign-key 81F9713FF802032E525D7450016A27829811841F && sudo pacman -U https://packages.baptgosse.eu/arch/baptgosse-release.pkg.tar.zst
printf '\n[baptgosse]\nInclude = /etc/pacman.d/baptgosse-mirrorlist\n' | sudo tee -a /etc/pacman.conf >/dev/null && sudo pacman -Syu openstentor
```

`baptgosse-release` carries the address and the key, so that a later change of either comes with an update.

## Add a program

Add an entry to [programs.conf](programs.conf) and push. Nothing else: no token of the other repository, no change of
a script. The file explains each setting.

```
[salut]
repository = BaptGosse/salut
summary    = Says hello.
summary.fr = Dit bonjour.
licence    = MIT
deb        = amd64 arm64
```

What its releases must have:

- the packages, named `salut` inside: `.rpm`, `.deb`, `.pkg.tar.zst`. Without an Arch package, an archive
  `salut-<version>-linux-<x86_64|aarch64>.tar.gz` that holds `usr/` is enough, with `arch.depends`;
- for the rpm, the family is read from the name of the file: `.suse.` is for openSUSE, `.el10.` for the RHEL 10 family, any other
  name for Fedora (the files with `.el9.`, `.mga` or `.oma` are left out). The three builds are not the same package: each goes to its own repository;
- every processor that the entry names. Others are served too when the release has them. With `rpm`, the openSUSE and RHEL 10
  packages are taken when the release has them and their absence is no error; a line `suse` or `el10` makes them required;
- `SHA256SUMS`, with every package in it;
- a build provenance attestation for each package (`actions/attest-build-provenance` in the workflow that builds them).

To remove a program, remove its entry: its packages leave the repository. Computers keep what they have installed.

## How it works

```
every hour: look at the latest release of each program  ->  nothing changed: stop
            take, check, sign  ->  rpm (three trees), deb, Arch  ->  check the whole  ->  Pages  ->  keep the tree
```

`.github/workflows/publish.yml` runs it, the scripts are in `scripts/`:

| Script | What it does |
|--------|--------------|
| `look.sh` | reads the latest published release of each program, and compares it with the last publication. Never a draft; a pre-release only if the entry says so |
| `fetch.sh` | downloads, then checks `SHA256SUMS`, the provenance (`gh attestation verify --repo`), the name inside each package and the processors |
| `build.sh` | `rpm` (Fedora, openSUSE and RHEL 10 family trees), `deb`, `arch`: adds the new packages to the previous ones, signs, makes the indexes. `check`: verifies every signature, every processor, the family of every rpm and the size |
| `page.sh` | the page, in English and in French ([how it is made](#the-page)), and `programs.tsv`, the list of everything served |
| `saved-tree.sh` | keeps the last two trees in the release `repository-tree` |

What it guarantees:

- **A program that fails a check is refused, not the repository.** What it served stays, the other programs are published, and
  the run ends red with the reason in its summary. It is tried again the next day, at its next release, or by hand.
- **A release that disappears takes nothing away.** The program keeps its last good version until its entry is removed.
- **Nothing unsigned is published**, nor a tree that lost a package or a processor, nor one over 900 MB (GitHub Pages stops
  at 1 GB). When a check of the whole fails, what is served stays as it was.
- **A package keeps its bytes** from one publication to the next, unless the program changed it.
- **The rpm families never meet.** Fedora (`rpm/`), openSUSE (`rpm-suse/`) and the RHEL 10 family (`rpm-el10/`) have their own
  packages, metadata, `.repo` file and `baptgosse-release`. The check refuses a tree where a package belongs to another family: `dnf`
  would take the openSUSE build on Fedora, because its release sorts higher. The Fedora addresses are the same as before the other two existed.

By hand: Actions, Publish, Run workflow, or `gh workflow run publish.yml -R BaptGosse/linux-packages`.

**At once instead of within the hour.** The workflow of a program can tell this repository after a release. It needs a
fine-grained token limited to `BaptGosse/linux-packages` with the permission "Contents: read and write", as a secret of the
program, here `LINUX_PACKAGES_TOKEN`:

```
gh api repos/BaptGosse/linux-packages/dispatches -f event_type=release
```

That token can change this repository, and so what its users install: prefer to wait an hour when nothing presses.

### The page

A flight case holds the commands, each one a ticket whose stub is the copy button; the programs are the cases stacked behind.
One program or thirty, nothing of it changes: the commands, the boxes to tick and the cases come from `programs.conf` and from the tree.
The words are in `site/words.en` and `site/words.fr`, the page in `site/page.html` and `site/page.css`.

`site/house.css`, `house.js`, `signature.svg` and `manrope.woff2` are the house style of BaptGosse. They are the same files in
[BaptGosse/helm](https://github.com/BaptGosse/helm): change one, copy it to the other. Manrope is under the
[SIL Open Font License](site/manrope-OFL.txt); the signature is not free to reuse.

## Moving the users of another repository

`FORMER_REPOSITORIES` in [settings.env](settings.env) names the repositories that this one replaces, today the one of
OpenStentor. For each, `openstentor` being the example:

| System | What is published here | What the update does |
|--------|------------------------|----------------------|
| rpm | `baptgosse-release` obsoletes `openstentor-release` | replaces it: `openstentor.repo` goes away, `baptgosse.repo` arrives. `dnf` then asks once to accept the same key for the new address |
| deb | `openstentor-release` also exists here, with the files of `baptgosse-release`; installing one replaces the other | writes `baptgosse.sources`, sets `openstentor.sources` aside as `.save`. `apt-get upgrade` is enough |
| Arch | `openstentor-release` also exists here, with the new address in its mirror file; the database is also served as `openstentor.db` | the section `[openstentor]` of `pacman.conf`, which a package cannot change, goes on working with the new address |

The other repository must publish `baptgosse-release` (rpm) and `openstentor-release` (deb, Arch) at its own address, once, and
keep that address serving: they are also served here without a version in their names, signed, in `rpm/`, `deb/` and `arch/`. Never take the
name out of `FORMER_REPOSITORIES` while Arch computers may still have the section.

## Try everything

```
gh release download v0.4.0 -R BaptGosse/OpenStentor --dir files --pattern '*.rpm' --pattern '*.deb' --pattern '*.pkg.tar.zst' --pattern SHA256SUMS
mkdir work && scripts/rehearse.sh work files
```

`rehearse.sh` makes three publications with a throwaway key, a made-up GitHub and three made-up programs, then installs,
updates and moves a Fedora, a Debian, an Arch, an openSUSE Tumbleweed and an AlmaLinux 10 container, one at a time. The release must be
one that has the Fedora and the openSUSE rpm (0.4.0 does; the RHEL 10 family is tried with a made-up program).
It needs podman, and about thirty minutes.

## What the owner does by hand

Once, in this order:

1. The secrets `REPOSITORY_SIGNING_KEY` and `REPOSITORY_SIGNING_PASSPHRASE` ([how](docs/maintenance.md#the-secrets)).
2. Settings, Pages, Source: GitHub Actions. Custom domain: `packages.baptgosse.eu`.
3. The DNS record, after step 2 and with the domain verified in the GitHub account
   ([why](docs/maintenance.md#the-domain)): `packages` CNAME `baptgosse.github.io.`
4. "Enforce HTTPS" in Settings, Pages, when the certificate is there. `apt` refuses a redirect from https to http.
5. A first run by hand, then the variable `PUBLISH` set to `true`: from then on everything is public and runs every hour.

Then: the [renewal of the key](docs/maintenance.md#expiry-and-renewal), three months before the date, and the runs that end red.

Before the DNS record exists, the address of GitHub works as well, as long as the custom domain is left empty in step 2:
`scripts/set-setting.sh REPOSITORY_BASE_URL https://baptgosse.github.io/linux-packages`, commit, push. Once the domain is set and
answers, the same command with the final address moves everybody, and GitHub redirects the first address to the second.

GitHub stops the schedule of a public repository after 60 days without a commit: the workflow makes one after 45
quiet days (`.github/last-quiet-day`). If a rule of the branch forbids it, GitHub sends an email before it stops, and
`gh workflow enable publish.yml` starts it again.

## Licence

[MPL-2.0](LICENSE) for this repository, without the font and the signature ([the page](#the-page)). Each program has its own licence, shown on the page.

## En français

Un seul dépôt de paquets signé (rpm, deb, pacman) pour tous les programmes de BaptGosse : <https://packages.baptgosse.eu>.
On l’ajoute une fois, puis la mise à jour habituelle du système suffit. Les commandes sont [plus haut](#use-it) et sur la
[page en français](https://packages.baptgosse.eu/fr/).

**Systèmes** : Fedora et Nobara (`/rpm/`, adresses inchangées), openSUSE Leap 16.0 et Tumbleweed (`/rpm-suse/`, `zypper`),
AlmaLinux, Rocky Linux, CentOS Stream et RHEL 10 (`/rpm-el10/`, `dnf`), Debian et dérivés, Arch et dérivés. Chaque famille rpm a
son propre dépôt, sa propre clé publique, son fichier `.repo` et son `baptgosse-release` : un paquet d’une autre famille ne doit
jamais se trouver dans le même dépôt, et la vérification de chaque publication le refuse. Sur la famille RHEL, `ffmpeg` vient
d’EPEL ou de RPM Fusion et n’est que recommandé.

**Ajouter un programme** : une entrée dans [programs.conf](programs.conf), puis pousser. Rien d’autre. Ses versions
publiées sur GitHub doivent contenir les paquets (`.rpm`, `.deb`, `.pkg.tar.zst`), un fichier `SHA256SUMS` qui les cite tous, et
l’attestation de provenance de chacun. Un programme peut n’exister que pour un système ou un processeur. Pour les rpm, la famille
se lit dans le nom du fichier (`.suse.`, `.el10.`, sinon Fedora) ; l’absence d’un rpm openSUSE ou RHEL 10 n’est pas une erreur, sauf si
l’entrée le demande par une ligne `suse` ou `el10`.

**Ce qui se passe** : toutes les heures, le dépôt regarde la dernière version publiée de chaque programme. Si rien n’a
changé, il s’arrête. Sinon il prend les paquets, les vérifie, les signe et les publie. Un programme qui échoue à une vérification
est refusé tout seul : sa version précédente reste servie, les autres programmes ne sont pas touchés, et l’exécution finit
en rouge avec la raison.

**Ce que le propriétaire fait à la main**, une fois et dans cet ordre :

1. Les secrets `REPOSITORY_SIGNING_KEY` et `REPOSITORY_SIGNING_PASSPHRASE`.
2. Settings, Pages : source « GitHub Actions », domaine `packages.baptgosse.eu`.
3. Ensuite seulement, l’enregistrement DNS : `packages` CNAME `baptgosse.github.io.`
4. « Enforce HTTPS » quand le certificat est prêt.
5. Une exécution à la main, puis la variable `PUBLISH` à `true`.

Plus tard : renouveler la clé trois mois avant sa date, et lire les exécutions qui finissent en rouge. Le détail est dans
[docs/maintenance.md](docs/maintenance.md) (en anglais).
