# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this repo is

A bootc/rpm-ostree "Containerfile" build for a custom Fedora Atomic image: Fedora COSMIC
Atomic (`quay.io/fedora-ostree-desktops/cosmic-atomic:44`) as the base, layered with a
FreeIPA-joinable, developer-oriented desktop configuration. There is no application source
code here — this repo *is* the build definition for an OS image. All changes take effect by
rebuilding the container image, not by running a program.

## Build & test commands

There's no local unit test suite. "Testing" a change means building the image and checking
the build log / resulting container.

```bash
# Build the image locally (requires podman)
podman build -t fedora-atomic-cosmic .

# Syntax-check the build script before pushing (cheap, no image build required)
bash -n build_files/build.sh

# Validate a justfile recipe change without needing the ujust/ublue-os-just RPM installed
# (install `just` locally first: apt-get install just / brew install just)
just --justfile system_files/usr/share/ublue-os/just/60-custom.just --list
just --justfile system_files/usr/share/ublue-os/just/60-custom.just --dry-run <recipe>
```

Building a bootable installer ISO (not part of CI) uses a separate tool, `bootc-image-builder`,
run against the built container image — see the "Building an ISO installer" section in
`README.md` for the full command; it's not something `podman build` or this repo's own files
produce directly.

CI (`.github/workflows/build.yml`) builds on every push to `main`, on PRs (build-only, no
push), weekly (Monday 05:20 UTC, to pick up upstream base-image/package updates), and on
manual dispatch. It pushes `latest`, `44`, and a date tag to
`ghcr.io/nativetexan70/fedora-atomic-cosmic` on non-PR events.

There is no local dry-run of the full GitHub Actions build; the fastest real feedback loop is
pushing to a branch/PR and reading the Actions log, since RPM/COPR resolution failures only
surface inside the actual `dnf` transaction in the container build.

## Architecture

Three pieces compose the image, wired together by `Containerfile`:

1. **`Containerfile`** — pulls the base image (tag controlled via `FEDORA_VERSION` build
   arg, defaults to `44`), `COPY`s `system_files/` onto `/`, then `COPY`s and runs `build_files/build.sh`.
2. **`build_files/build.sh`** — the only place packages get installed and repos get enabled.
   Runs as a single `RUN` step with `set -euxo pipefail`; **order matters** — repo-enabling
   `dnf install`/`dnf copr enable` calls must happen in their own command *before* a later
   `dnf install` that pulls packages from that newly-enabled repo, because dnf doesn't
   retroactively see repos added mid-transaction. Ends with `ostree container commit`.
3. **`system_files/`** — a literal overlay onto `/`: systemd units, `/etc` defaults,
   `/etc/profile.d` + fish `vendor_conf.d` shell snippets, and `/usr/libexec` helper scripts.
   Whatever exists here at a given path simply becomes that file in the image.

### The `/root` and `/home` symlink trap

Fedora Atomic images ship `/root -> /var/roothome` and `/home -> /var/home` as symlinks whose
*targets* don't exist until first boot. Anything in `build_files/build.sh` that touches
`$HOME` will fail with a confusing `mkdir: cannot create directory '/root': File exists`
unless the target directory is pre-created first (`mkdir -p /var/roothome` /
`mkdir -p /var/home`). Nothing in `build.sh` currently touches `$HOME` — Homebrew's install
moved to first boot (see below), where `/var/home` is already populated — but if you add a
build-time tool that writes under `$HOME` or `~`, this bites again and that `mkdir -p` needs
to come back.

### Homebrew: shared-group permissions, first-boot install

Homebrew can't live in the read-only `/usr` tree, and installing its (thousands of files)
tree into `/var` at build time bought nothing — `ostree container commit` doesn't include
`/var` (see below), so it'd be rebuilt from scratch every CI run for no benefit to an
already-deployed machine's untouched `/var`. Instead:

- **Build time**: `build.sh` runs `systemd-sysusers` against
  `system_files/usr/lib/sysusers.d/homebrew.conf`, which declares the `linuxbrew` user (UID
  950) and `brew` group (GID 951) with pinned IDs. Pinning matters because `/etc/passwd`/
  `/etc/group` *are* part of the ostree commit and go through a three-way merge on upgrade —
  an unpinned ID could get reallocated differently across builds and silently orphan
  already-deployed files that baked in the old numeric UID.
- **First boot (and every boot after)**: `brew-setup.service` (unit in
  `system_files/usr/lib/systemd/system/`, script in `system_files/usr/libexec/brew-setup.sh`)
  installs Homebrew into `/home/linuxbrew/.linuxbrew` (privilege-dropped to the `linuxbrew`
  user via `setpriv`) if it isn't there yet, then unconditionally re-normalizes the prefix to
  be group-owned by `brew`, with setgid directories and a default ACL
  (`setfacl -d -m g:brew:rwx`) so every later `brew install`/`brew update` by any `brew`-group
  member keeps creating group-writable files regardless of that user's umask — group +
  setgid alone isn't enough; Fedora's default umask 022 strips group-write off newly created
  files even under a setgid directory.
- **Granting install rights**: `ujust enable-brew-install` adds the invoking user (local or
  FreeIPA domain) to the `brew` group. Any user, in the group or not, can already run
  installed binaries — `/etc/profile.d/brew.sh` and the fish equivalent put `brew`'s `bin` on
  every user's `PATH` unconditionally.

### `/etc` vs `/var`: only one of them survives the build

`ostree container commit` includes `/usr` and `/etc` in the image. `/var` is excluded
entirely — treated like a Docker `VOLUME`, not committed at all — so anything written under
`/var` during the `RUN` step in `Containerfile` is silently discarded and never reaches the
deployed system. Before configuring a tool at build time, check where its *actual* persistent
state lives, not just whether it has a config file that looks build-time-safe:

- **Safe to configure directly in `build.sh`**: firewalld's default zone
  (`firewall-offline-cmd --set-default-zone`, writes `/etc/firewalld/firewalld.conf`),
  container registry shortnames, `/etc/gitconfig`, SSH client config, `rpm-ostreed.conf` —
  all genuinely live under `/etc`, which is part of the commit and gets a 3-way merge on
  every deployment.
- **Not safe at build time**: Flatpak's system installation (`/var/lib/flatpak`) — this
  covers both the remote registration *and* any installed apps, since app data also lives
  under `/var/lib/flatpak/app/`. An earlier version of this repo ran `flatpak remote-add
  --system` directly in `build.sh`, reasoning (incorrectly) that it'd persist the same way
  `/etc`-based config does. It doesn't — the remote registration lives in
  `/var/lib/flatpak/repo/config`, gets discarded at commit time, and the deployed system
  boots with no Flathub remote at all (confirmed via a real-world migration where Flathub
  wasn't actually enabled after deploying). `flathub-setup.service` / `flathub-setup.sh` run
  `flatpak remote-add` *and* `flatpak install` for this image's default app set at first
  boot instead, same pattern as `brew-setup.service`. If you're tempted to "simplify" a
  first-boot service into a
  build-time `RUN` command, check whether the tool's state lives under `/var` first.

### cosmic-greeter stays the default login manager; GDM is an installed fallback

`cosmic-greeter`, the base image's default login manager, has a confirmed upstream bug
([pop-os/cosmic-greeter#376](https://github.com/pop-os/cosmic-greeter/issues/376)) where a
manually-typed domain (FreeIPA/AD) username never reaches PAM/SSSD at all; it silently opens
a session for a different local account with no error. Verified via a live
`journalctl -u cosmic-greeter -u cosmic-greeter-daemon` capture during a failed login: no
`pam_sss` line anywhere. SSSD config (enumeration, HBAC) was checked and ruled out first —
this is a client-side defect, not something fixable from this repo's config.

An earlier version of this repo made `gdm` the default to work around this. That's been
reverted: `build.sh` still installs `gdm` (so `ujust toggle-login-manager` can switch to it
without a network fetch) and explicitly disables `gdm.service` + re-enables
`cosmic-greeter.service`/`cosmic-greeter-daemon.service` at build time — defensively, since
installing the `gdm` RPM could in principle retarget the `display-manager.service` alias via
its own systemd preset/scriptlet, and the repo's own engineering culture (see comments
throughout `build.sh`) favors an explicit state over depending on package-install ordering.
The bug is specifically about *manually-typed* domain usernames; it doesn't affect local
accounts or (per the "IPA accounts at the login screen" README section) necessarily an
enumerated/clickable account. If you need `gdm` back as the default, flip the
`systemctl disable gdm.service` / `systemctl enable cosmic-greeter...` calls in `build.sh`'s
"Login manager" section.

### FreeIPA/sssd `/var` state via tmpfiles.d

`system_files/usr/lib/tmpfiles.d/freeipa-var-state.conf` declares sssd's runtime/cache
directories (`/var/lib/sss/db`, `/var/lib/sss/pipes/private`, `/var/lib/sss/keytabs`,
`/var/log/sssd`) and certmonger/freeipa-client's own state directories
(`/var/lib/certmonger/*`, `/var/lib/ipa-client/*`) via `systemd-tmpfiles` instead of leaving
them entirely to whatever the sssd/certmonger/freeipa-client RPMs' own `%install` happens to
create. Per the "`/etc` vs `/var`" note above, none of this is baked into the image at build
time regardless — `systemd-tmpfiles-setup.service` (re)creates these paths on every boot,
before sssd starts, which also covers the case where `/var/lib/sss` content is missing (e.g.
after `ipa-client-install --uninstall` followed by a re-enroll) without depending on the sssd
package's install-time directory creation alone.

### CI: native overlayfs storage driver, buildah invoked directly

`.github/workflows/build.yml` writes a `driver = "overlay"` (no `mount_program`) storage.conf
and removes any `fuse-overlayfs` binary from `PATH` before building, then calls `buildah bud`
directly instead of `redhat-actions/buildah-build`. GitHub's `ubuntu-latest` runners can
default container storage to `fuse-overlayfs`, which doesn't support atomic `rename()` the
way the kernel's native overlayfs does — fine for most builds, but on this image, job-log
timestamp analysis across several builds found the actual `build.sh` work (RPM Fusion, the
~200-package `dnf install`, Homebrew, cleanup) finishes in under 3 minutes, while the buildah
commit that writes the final image afterward silently took 19–30 minutes (80%+ of total build
time) — consistent with fuse-overlayfs falling back to a slow, non-atomic copy instead of an
atomic rename for a layer this large. `redhat-actions/buildah-build` can't be pointed at the
native driver even via `CONTAINERS_STORAGE_CONF`: it unconditionally re-injects
`overlay.mount_program=<fuse-overlayfs path>` whenever it finds that binary on `PATH`, with no
opt-out — so calling `buildah bud` directly is the only way to make the storage config
actually stick. This is the same root cause (and fix) documented in
[personalcyber/bluefin-freeipa](https://github.com/personalcyber/bluefin-freeipa), a sibling
image, where it cut build time roughly 3x.

### Chromebook hardware support (experimental, unverified on real hardware)

`build.sh` layers Chromebook-specific fixes ported from a sibling project (bluefin-freeipa),
where they were hardware-tested — here they are **not** confirmed working on real hardware,
only that the build produces a valid image. Two pieces:

- **SOF/SoundWire audio**: Tiger Lake-class Chromebook boards (e.g. Google's Volteer family)
  drive audio only through Intel's SOF DSP over SoundWire, with no conventional HD-Audio codec.
  `build.sh` installs `alsa-sof-firmware` + `alsa-ucm` and layers the community
  [alsa-ucm-conf-cros](https://github.com/WeirdTreeThing/alsa-ucm-conf-cros) UCM profile overlay
  (fetched at build time from its `standalone` branch — its only/default branch, not `main`) on
  top of `/usr/share/alsa/ucm2/`. Even with everything OS-side correct, SOF still can't
  initialize if Intel ME is disabled in firmware (the DSP ROM authenticates through a CSE
  handshake) — that's a firmware limitation, not something fixable here; see README's
  "No sound on Chromebook hardware" section.
- **Chromebook keyboard input source**: registers a selectable "English (Chromebook)" XKB
  variant of `us` (appending an `xkb_symbols "chromebook"` block to the RPM-owned
  `/usr/share/X11/xkb/symbols/us`, and a matching `<variant>` entry to xkeyboard-config's
  `evdev.extras.xml`/`base.extras.xml` via plain-text insertion, not an XML-tree rewrite, to
  avoid reformatting or dropping the DOCTYPE from files this repo doesn't own). Adds
  ChromeOS-style Home/End/PageUp/PageDown/Delete nav combos on Right Alt (`level3(ralt_switch)`
  is included explicitly — `us(basic)` alone doesn't wire Right Alt to `ISO_Level3_Shift`).
  **Deliberately does not port** the sibling project's Search+Esc "task manager" keybinding: it
  depended on a dconf default for GNOME's `org.gnome.settings-daemon` media-keys plugin, which
  has no equivalent in this image's COSMIC session (COSMIC uses its own compositor/settings
  mechanism, not dconf/gsettings, for shortcuts) — porting it as-is would have shipped a
  silent no-op. The XKB variant here also omits the `<ESC>` → `XF86TaskPane` level-3 override
  that the keybinding would have consumed, since it'd otherwise be dead weight. If you add a
  COSMIC-native shortcut for this later, both pieces (the `<ESC>` override and the shortcut
  itself) need to go back in together.

### `ujust` recipes

`system_files/usr/share/ublue-os/just/60-custom.just` is the one file that matters for
`ujust`. It's not a standalone justfile — the `ublue-os-just` package (from the
`ublue-os/packages` COPR) generates a master justfile at build time that
`import?`s this file, so recipe syntax must be valid `just` syntax but the file itself is
never invoked directly on a running system. `README.md` has the recipe table describing what
each one does; keep it in sync when adding/renaming recipes here.

### Non-Fedora-default package sources

Several packages here don't come from Fedora's stock repos — check `build.sh`'s `### COPR
repos` / `### RPM Fusion` / `### Tailscale repo` sections before assuming a package is a
plain `dnf install`:
- **RPM Fusion** (free + nonfree, installed via direct RPM URL from `mirrors.rpmfusion.org`)
  for `ffmpeg` and `mesa-va-drivers-freeworld`.
- **`atim/starship` COPR** — `starship` was removed from Fedora's official repos at F37.
- **`ublue-os/packages` COPR** — `ujust`/`ugum`.
- **Tailscale's own repo** — fetched directly via `curl` of their official `.repo` file.

If a `dnf install` fails with "No match for argument" in CI, check whether the package
actually needs one of these non-default sources, or whether the exact package name has
changed/split (this has happened before: `mesa-vdpau-drivers-freeworld` doesn't exist as a
distinct package on Fedora 44).

## Versioning

`FEDORA_VERSION` is set in two places that must stay in sync: the `ARG` default in
`Containerfile` and the `env.FEDORA_VERSION` in `.github/workflows/build.yml`. `build.sh` gets
the Fedora release number dynamically via `rpm -E %fedora` for RPM Fusion's URL, so it doesn't
need updating separately.

`quay.io/fedora-ostree-desktops/cosmic-atomic` does **not** publish a `:latest` tag — only
versioned tags (`:44`, `:43`, etc.). To update to a new Fedora release, bump `FEDORA_VERSION`
in both files above and update the version-specific output tag in the workflow's `tags:` lines
(e.g. `latest 45 ${{ steps.tags.outputs.date }}`).

The published image carries `latest`, the Fedora version number, and a `YYYYMMDD` date tag.
