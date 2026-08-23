# Homebrew

Homebrew is installed on first boot and made available to all users without requiring each
user to install it themselves. Package install rights are shared via a group, not tied to a
single user.

## How it works

Homebrew can't live in the read-only `/usr` tree, and `/var` (where `/home` actually lives on
a bootc deployment) isn't part of the OSTree commit, so it can't be baked into the image at
build time either — see the "`/etc` vs `/var`" note in `CLAUDE.md` for why. Instead:

1. At build time, `systemd-sysusers` creates the `linuxbrew` user (UID 950) and `brew` group
   (GID 951) with pinned IDs, so `/etc/passwd`/`/etc/group` — which *are* part of the image —
   ship with them on every build.
2. On first boot, `brew-setup.service` installs Homebrew into
   `/home/linuxbrew/.linuxbrew` (a symlink target under `/var/home/linuxbrew`), running the
   installer as the `linuxbrew` user via `setpriv`.
3. `brew-setup.service` then re-normalizes the prefix's group ownership and permissions —
   see "Package management" below — and does so **on every boot**, not just the first, so the
   prefix stays correctly shared no matter who happens to create new files under it.

`/etc/profile.d/brew.sh` (and a fish equivalent) add the Homebrew bin directory to `PATH` for
every user automatically.

## Package management

The `brew` group grants write access to the Homebrew prefix. Any local or FreeIPA domain user
added to that group can install and update packages:

```bash
ujust enable-brew-install   # adds $USER to the 'brew' group
# log out and back in (or `newgrp brew`), then:
brew install <package>
brew update && brew upgrade
```

All users — in the group or not — can run any Homebrew-installed binary; only `brew` group
members can install or update packages. `brew-setup.sh` keeps the prefix group-writable for
every member regardless of umask, using group ownership, setgid directories, and a default
ACL (`setfacl -d -m g:brew:rwx`) so newly created files (new formulae, `brew update`'s git
tree, lock files) inherit group-write even though a plain `chmod`/setgid pair alone wouldn't
survive a strict umask.

## Status and maintenance

```bash
# Check whether Homebrew is installed and which group can install packages
ujust brew-status

# Re-run the first-boot install and permission fixup (e.g. after a home directory wipe,
# or to pick up a newly created 'brew' group member's files)
ujust brew-resync

# Update Homebrew and all installed packages (also part of `ujust update`)
brew update && brew upgrade
```

## Note on system updates

Homebrew lives in `/var`, which is separate from the ostree image. A `bootc upgrade` does not
modify or reset Homebrew — your installed packages persist across image updates.
`brew-setup.service` still runs on every boot to keep group permissions correct, but it's a
no-op re-normalization once Homebrew is already installed.

## Homebrew vs Nix

Nix (with Home Manager) is an alternative to Homebrew for user-level package management that
offers declarative package specs, exact version pinning via `flake.lock`, and per-user
rollback via Nix generations. The current release uses Homebrew; Nix is under consideration
for a future variant.

See [Package Manager Comparison](Package-Manager-Comparison.md) for a full side-by-side
analysis, including what Nix can and cannot replace on a Fedora Atomic base, how the
`/nix` store interacts with OSTree, and the rationale for the current choice.
