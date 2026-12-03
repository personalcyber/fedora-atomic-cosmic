> [!IMPORTANT]
> This repository is no longer maintained.  Go to [Fedora Mojo](https://github.com/personalcyber/fedora-mojo) for my current COSMIC build

# Fedora Atomic with Cosmic Desktop

A custom [Fedora Atomic (bootc)](https://docs.fedoraproject.org/en-US/bootc/) image
based on the official **Fedora COSMIC Atomic** desktop, with:

- **COSMIC desktop** — from the `quay.io/fedora-ostree-desktops/cosmic-atomic` base image, with `cosmic-greeter` as the default login manager; **GDM** is also installed and selectable via `ujust toggle-login-manager` as a workaround for a known FreeIPA/AD login bug (see below)
- **FreeIPA client** — `freeipa-client`, `krb5-workstation`, and `oddjob-mkhomedir` baked in, ready for domain enrollment
- **Homebrew for all users** — installed to `/home/linuxbrew/.linuxbrew` on first boot; the shared `brew` group (join it with `ujust enable-brew-install`) grants `brew install` rights to local or FreeIPA domain users, and `/etc/profile.d/brew.sh` (and a fish snippet) put `brew` on every user's PATH regardless
- **Distrobox** — available to all users for mutable container distros
- **Flathub + default apps** — the Flathub remote is configured and a curated app set is installed on first boot (must run at first boot, not build time: `/var`, where flatpak's system installation lives, isn't part of the ostree commit): Firefox, Thunderbird, Flatseal, Warehouse, DejaDup, Mission Center, GNOME Connections, Loupe, Papers, Amberol, Celluloid, Gear Lever, ONLYOFFICE, and Proton Mail/Pass/VPN (see `docs/Flatpak-and-Flathub.md` for the full list)
- **RPM Fusion (free + nonfree)** — full `ffmpeg` and hardware video acceleration (`mesa-*-freeworld`) instead of the patent-limited defaults
- **Intel integrated graphics** — `intel-media-driver` (Broadwell/2014+) and `libva-intel-driver` (legacy) for VA-API hardware video decode/encode through the kernel DRM stack, plus `libva-utils` (`vainfo`) for diagnostics
- **Container registry shortnames** — `docker.io`/`ghcr.io`/`quay.io` are pre-configured as unqualified-search registries for Podman/Distrobox
- **Automatic staged updates** — `rpm-ostreed-automatic.timer` is enabled with `AutomaticUpdatePolicy=stage`, so machines pick up new image builds without a manual `bootc upgrade`
- **LAN discovery + printing** — `avahi`/`nss-mdns`, `cups` + `cups-browsed`, and `firewalld`'s default zone set to `FedoraWorkstation`
- **Tailscale** — repo + package installed and `tailscaled` enabled; run `tailscale up` after first boot to authenticate
- **Developer defaults** — JetBrains Mono / Fira Code fonts, `init.defaultBranch = main` in `/etc/gitconfig`, and SSH keepalive tuning in `/etc/ssh/ssh_config.d/`
- **Decorative terminal** — Starship prompt, `eza`/`bat` as `ls`/`cat` replacements, and a `fastfetch` banner on shell open, wired up for every user (bash, zsh, and fish) in interactive shells only
- **Hibernation support** — `ujust setup-hibernation` creates a swapfile, labels it for SELinux, and sets the `resume=`/`resume_offset=` kernel arguments (per-machine state, so it can't be baked into the image); `ujust toggle-suspend-then-hibernate` adds hibernate-after-90-minutes-asleep as a power-saving mode (see `docs/Hibernation.md`)
- **Power saving** — `powertop-autotune.service` reapplies `powertop`'s recommended auto-tune profile on every boot (its tuning targets volatile kernel/sysfs state that doesn't persist across reboots)
- **Chromebook hardware support** (experimental, unverified on real hardware) — SoundWire/SOF audio support for Chromebooks converted to run this image via MrChromebox coreboot firmware, plus a selectable "English (Chromebook)" keyboard input source with ChromeOS-style Home/End/PageUp/PageDown/Delete nav combos on Right Alt (see below)
- **`ujust` recipes** — `ujust`/`ugum` (from the [`ublue-os/packages`](https://copr.fedorainfracloud.org/coprs/ublue-os/packages/) COPR) plus a custom recipe set for this image (see below)

The image is built weekly (and on every push to `main`) by GitHub Actions and published to GHCR.

## Installing / rebasing

From any existing Fedora Atomic or bootc system:

```bash
sudo bootc switch ghcr.io/personalcyber/fedora-atomic-cosmic:latest
```

or with rpm-ostree:

```bash
sudo rpm-ostree rebase ostree-unverified-registry:ghcr.io/personalcyber/fedora-atomic-cosmic:latest
```

then reboot.

## Joining a FreeIPA domain

After deploying, enroll the machine into your IPA realm (or run `ujust ipa-enroll`, which does the same thing interactively and also restarts the affected services):

```bash
sudo ipa-client-install --mkhomedir
sudo systemctl restart sssd oddjobd certmonger
```

`oddjobd` is already enabled, so home directories are created automatically on first login for IPA users. `ipa-client-install` rewrites `sssd.conf`/`krb5.conf`/PAM+NSS config, but already-running services have the old config cached in memory — restarting them usually avoids needing a reboot before authentication works, though a reboot may still be required in some cases.

### IPA accounts at the login screen

This image's default login manager, `cosmic-greeter`, has a confirmed upstream bug affecting FreeIPA/AD login — see "Why not cosmic-greeter by default?" below. If you hit it, switch to GDM (`ujust toggle-login-manager`): GDM accepts any typed username and forwards it to PAM/SSSD, so IPA users can log in simply by typing their username at the login screen, without needing to appear in any enumerated list first.

`ujust ipa-enroll` sets `enumerate = True` in `sssd.conf` so IPA accounts appear in `cosmic-greeter`'s own NSS-enumerated user list — the confirmed upstream bug is specifically about manually-typed usernames never reaching PAM/SSSD, so this at least gets an account onto the clickable list instead of requiring it be typed (whether clicking an enumerated account avoids the bug hasn't been independently verified here — if login still fails, switch to GDM). To enable enumeration manually:

```bash
sudo sed -i "/^\[domain\/YOUR.DOMAIN\]/a enumerate = True" /etc/sssd/sssd.conf
sudo systemctl restart sssd
```

Full enumeration means SSSD periodically syncs the entire directory into its local cache — fine for a small IPA deployment but adds real load on a large corporate directory.

If authentication fails after enrollment (lock screen or `sudo`), check that `sssd` is running (`systemctl status sssd`) and the IPA server is reachable. A reboot after initial enrollment is sometimes needed if services didn't pick up the new config.

### Multi-factor authentication with a YubiKey

FreeIPA can require a one-time password in addition to the Kerberos password, and a YubiKey
programmed for Yubico OTP/HOTP or a TOTP app can act as that second factor. This is server-side
IPA configuration — no packages or build changes are needed on this image, since SSSD/PAM
already prompt for `Password + OTP` once a token is assigned to the account. See
[FreeIPA Integration § Multi-factor authentication with a YubiKey (OTP)](docs/FreeIPA-Integration.md#multi-factor-authentication-with-a-yubikey-otp)
for token provisioning and troubleshooting.

### Why not cosmic-greeter by default?

`cosmic-greeter` (COSMIC's own login manager, and this image's default) has a confirmed upstream bug affecting FreeIPA and Active Directory alike: manually typing a domain username that isn't in its enumerated list never actually gets submitted to PAM/SSSD for authentication at all — it silently opens a session for a different local account instead, with no error shown. Verified via `journalctl -u cosmic-greeter -u cosmic-greeter-daemon` during a live failed attempt: no `pam_sss` invocation appears anywhere in the log. See [pop-os/cosmic-greeter#376](https://github.com/pop-os/cosmic-greeter/issues/376) — this is an upstream defect, not something fixable via `sssd.conf`, HBAC, or IPA configuration (both were checked and ruled out before concluding this).

This image ships `gdm` as an installed-but-not-enabled fallback: run `ujust toggle-login-manager` to switch to it if you hit the bug above, without a network fetch. GDM correctly authenticates manually-typed domain usernames, and its own session switcher still lists the COSMIC session — switching to it doesn't require giving up the COSMIC desktop, just the default greeter. `cosmic-greeter` stays the default because it's the base image's native greeter and this bug only affects manually-typed domain usernames specifically, not local-account or already-enumerated logins; if it matters for your setup, switch to GDM (or enable SSSD enumeration — see "IPA accounts at the login screen" above).

## Homebrew notes

Homebrew's prefix (`/home/linuxbrew/.linuxbrew`, backed by `/var/home/linuxbrew`) is
group-owned by the `brew` group. Local or FreeIPA domain users can gain `brew install` rights
by joining that group: `ujust enable-brew-install`. Every user gets the installed binaries on
their PATH automatically, whether or not they're in the group. See
[Homebrew](docs/Homebrew.md) for the full permission model.

## `ujust` recipes

Run `ujust --choose` for an interactive picker, or `ujust <recipe>` directly:

| Recipe | Description |
|---|---|
| `update` | Updates the base image, Flatpaks, and Homebrew packages in one shot |
| `rebase-helper` | Interactively rebase to a different tag of this image |
| `clean-system` | Removes old rpm-ostree deployments, unused podman images, and unused flatpak runtimes |
| `ipa-enroll` | Prompts for an IPA domain/server, runs `ipa-client-install --mkhomedir`, enables SSSD enumeration (so accounts show on the COSMIC login screen), and restarts the affected services |
| `ipa-unenroll` | Removes this machine from its FreeIPA domain |
| `brew-status` | Shows whether Homebrew is installed and which group can install packages |
| `brew-resync` | Re-runs the Homebrew first-boot install and permission fixup (e.g. after a home directory wipe) |
| `enable-brew-install` | Adds the current user (local or FreeIPA domain) to the `brew` group, granting `brew install` rights |
| `distrobox-create NAME IMAGE` | Creates and enters a distrobox container |
| `toggle-tailscale` | Enables/disables the Tailscale VPN mesh client |
| `verify-hwaccel` | Runs `vainfo` to check Intel VA-API hardware video acceleration |
| `toggle-login-manager` | Switches between `cosmic-greeter` (default) and GDM; warns before switching to `cosmic-greeter` due to the known FreeIPA/AD login bug ([#376](https://github.com/pop-os/cosmic-greeter/issues/376)) |
| `toggle-terminal-bling` | Turns the default Starship/eza/bat/fastfetch terminal setup on or off |
| `setup-hibernation` | Creates a swapfile (prompts for size, default = RAM), labels it `swapfile_t`, adds it to fstab, and sets the `resume=`/`resume_offset=` kernel arguments — reboot afterwards |
| `remove-hibernation` | Undoes `setup-hibernation`: removes the swapfile, fstab entry, SELinux rule, and kernel arguments |
| `toggle-suspend-then-hibernate` | Maps lid close / suspend key to suspend-then-hibernate (hibernates after 90 min asleep); requires `setup-hibernation` first |

## Building locally

```bash
podman build -t fedora-atomic-cosmic .
```

## Building an ISO installer

For a bootable installer ISO (e.g. bare-metal installs), use [`bootc-image-builder`](https://github.com/osbuild/bootc-image-builder). It runs privileged since it partitions/formats a disk image.

```bash
mkdir -p output
sudo podman run --rm -it --privileged --pull=newer \
    --security-opt label=type:unconfined_t \
    -v ./output:/output \
    -v /var/lib/containers/storage:/var/lib/containers/storage \
    quay.io/centos-bootc/bootc-image-builder:latest \
    --type iso \
    --rootfs ext4 \
    ghcr.io/personalcyber/fedora-atomic-cosmic:latest
```

The resulting `install.iso` lands in `./output/bootiso/`. `--rootfs ext4` is required since this image doesn't set a default root filesystem.

To build against a local `podman build` image instead of the published GHCR one, reference it with the `containers-storage:` prefix instead of the registry path:

```bash
    containers-storage:localhost/fedora-atomic-cosmic
```

### Unattended installs

For an unattended installer (disk partitioning, network config, etc. baked in), use `--type anaconda-iso` with a kickstart override in `config.toml`:

```bash
sudo podman run --rm -it --privileged --pull=newer \
    --security-opt label=type:unconfined_t \
    -v ./config.toml:/config.toml:ro \
    -v ./output:/output \
    -v /var/lib/containers/storage:/var/lib/containers/storage \
    quay.io/centos-bootc/bootc-image-builder:latest \
    --type anaconda-iso \
    --rootfs ext4 \
    ghcr.io/personalcyber/fedora-atomic-cosmic:latest
```

```toml
# config.toml
[customizations.installer.kickstart]
contents = """
text --non-interactive
zerombr
clearpart --all --initlabel --disklabel=gpt
autopart --noswap --type=lvm
network --bootproto=dhcp --device=link --activate --onboot=on
"""
```

`bootc-image-builder` appends the container install step to the kickstart automatically — don't duplicate it. On SELinux-enforcing hosts, the `osbuild-selinux` package must be installed.

## Chromebook hardware support

This image includes experimental support for Chromebooks converted to run Linux via [MrChromebox](https://mrchromebox.tech/) coreboot firmware. It is **unverified on real hardware in this repo** — it was ported from a sibling project (bluefin-freeipa) where it was hardware-tested, but has not been confirmed working on an actual Chromebook here. Report an issue if you try it.

### No sound on Chromebook hardware

Many recent Chromebooks — including Tiger Lake models in Google's Volteer family — drive audio entirely through Intel's SOF DSP over SoundWire rather than a conventional HD-Audio codec. `build.sh` installs `alsa-sof-firmware` and `alsa-ucm`, plus a community UCM profile overlay ([alsa-ucm-conf-cros](https://github.com/WeirdTreeThing/alsa-ucm-conf-cros)) covering Chromebook-specific SOF card names.

**If you still get no sound after deploying this image, and you converted the Chromebook's firmware yourself:** check whether Intel ME (Management Engine) is disabled in your coreboot/MrChromebox configuration. On Tiger Lake-class silicon, SOF's DSP firmware boot authenticates through a handshake with CSE (part of the ME subsystem) — with ME disabled, that handshake times out and no sound card is ever registered (`journalctl -k` shows `CSE_IPC_RESET_PHASE_1, waiting for: CSE_CSR, running` then `dsp init failed ... err: -110`). This is a firmware-level limitation outside this repo's control — re-enable ME in the MrChromebox firmware utility and reflash.

### Chromebook keyboard input source

An "English (Chromebook)" keyboard layout is registered and selectable from Settings' input sources picker. It adds ChromeOS-style Home/End/PageUp/PageDown/Delete navigation on Right Alt + arrow/Backspace (this hardware has no dedicated physical keys for those) — the Search key, action row, and Overview key need no special handling since they're already correct at the firmware/keycode level on converted hardware, under any layout. Plain "English (US)" is unaffected unless you explicitly select the Chromebook variant.

## Layout

| Path | Purpose |
|---|---|
| `Containerfile` | Image definition (base image + overlays + build script) |
| `build_files/build.sh` | Package installs, Homebrew packaging, service enablement |
| `system_files/` | Files overlaid onto `/` (systemd units, profile scripts, helpers, `/etc` defaults) |
| `.github/workflows/build.yml` | CI build and push to GHCR |
