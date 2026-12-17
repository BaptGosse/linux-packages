# Maintenance

For the owner of the repository. The daily work is nothing: see [README.md](../README.md) for how it runs.

## The signing key

One key signs every package and every index. It was made for OpenStentor and stays the same, so that the computers that
trust it have nothing to accept again. The primary key stays offline and only certifies; GitHub holds a signing subkey,
the only secret it needs. Below, `<private folder>` is the folder that holds the keyring, and that no repository holds:

```
export GNUPGHOME="<private folder>/gnupg"
FPR=81F9713FF802032E525D7450016A27829811841F
```

### The secrets

```
gpg --armor --export-secret-subkeys "$FPR" | gh secret set REPOSITORY_SIGNING_KEY -R BaptGosse/linux-packages
gh secret set REPOSITORY_SIGNING_PASSPHRASE -R BaptGosse/linux-packages
```

The second command asks for the passphrase. `--export-secret-subkeys` leaves out the primary key.

### The name of the key

Its name is "OpenStentor repositories". `dnf` shows it when it asks to accept the key, which reads oddly for another
program. A name can be added without changing the fingerprint, the trust or any signature; it needs the primary key:

```
gpg --quick-add-uid "$FPR" "BaptGosse packages"
gpg --quick-set-primary-uid "$FPR" "BaptGosse packages"
gpg --armor --export-secret-subkeys "$FPR" | gh secret set REPOSITORY_SIGNING_KEY -R BaptGosse/linux-packages
scripts/set-setting.sh REPOSITORY_CONFIG_REVISION next
git commit -am "Name the key after the repository" && git push
```

Replace the secret of the other repositories that sign with this key as well. Leave the old name in place: some tools
show the first one they knew.

### Expiry and renewal

The signing subkey expires two years after it was made, the primary key after five. `apt` refuses a repository whose key has expired: renew
**three months before**. The check of each publication warns during the last 90 days.

```
SUB=$(gpg --list-keys --with-colons "$FPR" | awk -F: '$1=="sub"{getline; print $10; exit}')
gpg --quick-set-expire "$FPR" 2y "$SUB"
gpg --armor --export-secret-subkeys "$FPR" | gh secret set REPOSITORY_SIGNING_KEY -R BaptGosse/linux-packages
scripts/set-setting.sh REPOSITORY_CONFIG_REVISION next
git commit -am "Renew the signing key" && git push
```

The new `baptgosse-release` carries the renewed key to every computer with its next update. The primary key is renewed the
same way: `gpg --quick-set-expire "$FPR" 5y`.

If the secret was replaced and the revision was not raised, the build stops and says so: a release package of one
revision never has two contents.

### When the key must change

- **A new subkey** (another algorithm): `gpg --quick-add-key "$FPR" rsa4096 sign 2y`, then the last three lines above. The
  fingerprint does not change.
- **The secret leaked**: revoke the subkey with the primary key (`gpg --edit-key "$FPR"`, `key 2`, `revkey`), add a new one,
  replace the secret, raise the revision, set the variable `RESIGN_OLD` to `yes`, push, and remove the variable after the run:
  the packages already served are signed again.
- **The primary key is lost or leaked**: make a new key, `scripts/set-setting.sh REPOSITORY_KEY_FINGERPRINT <new>`, replace
  the secret, and publish the revocation certificate of the old one. The users then repeat the two commands.

Keep the secret primary key, its revocation certificate and the passphrase offline, in two places.

## The rpm families

Three rpm trees, three metadata, one key. The family of a file comes from its name in the release of the program (`fetch.sh`):

| Tree | Address of the `.repo` file | File name | Client |
|------|-----------------------------|-----------|--------|
| `rpm/` | `/rpm/baptgosse.repo` | anything else (Fedora) | `dnf` 5 |
| `rpm-suse/` | `/rpm-suse/baptgosse.repo` | `*.suse.*` | `zypper` (Leap 16.0, Tumbleweed) |
| `rpm-el10/` | `/rpm-el10/baptgosse.repo` | `*.el10.*` | `dnf` 4 (AlmaLinux, Rocky, CentOS Stream, RHEL 10) |

They must stay apart: `dnf` on Fedora would take the openSUSE build of a version, which sorts higher. `build.sh check` refuses a package
in the wrong tree. The Fedora tree and its release package are made by `release-package.sh`, which does not change: a change of that
file asks for a new `REPOSITORY_CONFIG_REVISION`, and so for a new `baptgosse-release` on every Fedora computer. The other two trees are made by
`release-package-families.sh`, which can change without touching Fedora; it asks for the new revision only for them.

A program without a `suse` or `el10` line is simply absent from that tree when its release has no such file (0.4.0 of OpenStentor has no
`.el10.`). The page lists a system only when a program is served on it. The line `suse = x86_64 aarch64` makes the packages required:
the program is refused until its release has them.

The RHEL 10 note about `ffmpeg` (EPEL or RPM Fusion) appears on the page only when a package of that tree recommends `ffmpeg` and none requires it.

**Another rpm family** (for example `el11`): a name in `SYSTEMS` and `tree_dir` of `scripts/lib.sh`, a case in `fetch.sh`, `family_repo_path` of
`release-package-families.sh`, the loops of `build.sh` (`step_rpm`, `step_check`), `page.sh`, the words and the rehearsal. Add the folder to
`saved-tree.sh` too, or the tree is not kept.

Other package systems are not built yet. An Alpine tree (an `APKINDEX.tar.gz` signed with an RSA key in PEM, a different key from the GPG one)
and a Void tree (`xbps-rindex`, with its own RSA key and a signature per index and per package) each need a new signing key, kept as a secret
of the repository next to the GPG one, and a run of their own tools in a container of their system.

## The domain

A CNAME that points to GitHub Pages can be claimed by anyone who sets it as the domain of their own repository, when
nobody else holds it: they would then serve packages to your users. Hence the order:

1. Settings, Pages, custom domain `packages.baptgosse.eu`.
2. In the GitHub account, Settings, Pages: `baptgosse.eu` is verified (a TXT record).
3. Then the DNS record, one name and never a wildcard: `packages` CNAME `baptgosse.github.io.`
4. Wait for the certificate, tick "Enforce HTTPS".

Remove the record first if the repository is ever retired.

**To change the address**: `scripts/set-setting.sh REPOSITORY_BASE_URL https://new.example.org`, commit, push. The old address
must go on serving the new tree for some weeks. GitHub redirects to the custom domain the address it had
before it; from one custom domain to another, nothing redirects: serve a copy.

## When something fails

| What is seen | What it means | What to do |
|--------------|---------------|------------|
| The job "Refused programs" is red | a program failed a check; the others were published | read the summary of the run, correct the release of the program |
| "has no DNS record yet" | the address of `settings.env` leads nowhere | add the record, or use the address of GitHub |
| "serves a tree but the release repository-tree holds no state" | the saved tree was removed | put its files back; as a last resort, run by hand with "Start from nothing": only the latest release of each program comes back |
| "changed since baptgosse-release N was published" | the key, the address or the recipe changed without a new revision | `scripts/set-setting.sh REPOSITORY_CONFIG_REVISION next`, commit, push |
| "more than the 900 MB allowed" | too many versions or programs | lower `versions` in `programs.conf` |
| "does not serve the new tree" | Pages or its domain is not set | Settings, Pages. The next hour tries again |

To stop everything without taking it offline: `gh variable set PUBLISH --body false -R BaptGosse/linux-packages`.

## Room

A program that weighs 20 MB per package, built for two processors in each of the three rpm families, five deb and two Arch processors,
takes about 260 MB per version: GitHub Pages has room for three such versions, all programs together. Keep one version of the heavy
programs, or leave out the processors that nobody uses.
