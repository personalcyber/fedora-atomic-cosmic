#!/usr/bin/env bash
# Build script for the fedora-atomic-cosmic image.
# Runs inside the container build on top of quay.io/fedora-ostree-desktops/cosmic-atomic.
set -euxo pipefail

### RPM Fusion ##################################################################
# Free + nonfree repos for patent-encumbered codecs and hardware video accel
# drivers - the single most common manual step on any Fedora desktop.
#
# CI has repeatedly hit individual RPM Fusion mirrors timing out or failing
# DNS resolution (mirrors.rpmfusion.org is a redirector that hands out a
# mirror per request - a bad one can make dnf's own retry-across-mirrors
# exhaust its attempts). curl --retry re-queries the redirector fresh on each
# attempt, so it can land on a different, working mirror instead.
# --max-time bounds each attempt's total wall-clock time (not just connect
# time) - a mirror that accepts the connection but drips data arbitrarily
# slowly would otherwise hang well past what --connect-timeout catches.
curl --retry 5 --retry-all-errors --retry-delay 3 --connect-timeout 15 --max-time 40 -fsSL \
    "https://mirrors.rpmfusion.org/free/fedora/rpmfusion-free-release-$(rpm -E %fedora).noarch.rpm" \
    -o /tmp/rpmfusion-free-release.rpm
curl --retry 5 --retry-all-errors --retry-delay 3 --connect-timeout 15 --max-time 40 -fsSL \
    "https://mirrors.rpmfusion.org/nonfree/fedora/rpmfusion-nonfree-release-$(rpm -E %fedora).noarch.rpm" \
    -o /tmp/rpmfusion-nonfree-release.rpm
dnf -y install /tmp/rpmfusion-free-release.rpm /tmp/rpmfusion-nonfree-release.rpm
rm -f /tmp/rpmfusion-free-release.rpm /tmp/rpmfusion-nonfree-release.rpm

### Tailscale repo ##############################################################
curl -fsSL https://pkgs.tailscale.com/stable/fedora/tailscale.repo \
    -o /etc/yum.repos.d/tailscale.repo

### COPR repos ###################################################################
# - ublue-os/packages: ujust/ugum and the composable
#   /usr/share/ublue-os/just/*.just recipe mechanism (our recipes live in
#   60-custom.just below)
# - atim/starship: starship was removed from Fedora's official repos at F37,
#   this is the community-maintained COPR build used ever since
dnf -y install dnf5-plugins
dnf -y copr enable ublue-os/packages
dnf -y copr enable atim/starship

### Layered packages ##########################################################
# - freeipa-client / krb5-workstation / oddjob-mkhomedir: FreeIPA enrollment
#   support (run `ipa-client-install --mkhomedir` on a deployed machine)
# - distrobox: mutable container distros for every user
# - git-core: Homebrew's own git-based tap/update mechanism needs it at
#   runtime (`brew update`)
# - acl: provides setfacl/getfacl, used by brew-setup.sh's first-boot
#   Homebrew install to set a default ACL on the shared Homebrew prefix -
#   see the comment above the setfacl call there for why that's needed on
#   top of the group/setgid bits, and needed for every 'brew' group member
#   regardless of that user's umask.
# - ffmpeg / mesa-va-drivers-freeworld: full RPM Fusion codec + hardware
#   video accel (replaces the patent-limited *-free builds shipped by
#   default; there's no separate freeworld VDPAU package on Fedora 44)
# - intel-media-driver / libva-intel-driver / libva-utils: VA-API (DRM)
#   hardware video decode/encode for Intel integrated graphics - iHD driver
#   for Broadwell (2014) and newer, legacy i965 driver for older chips
# - firewalld / avahi / nss-mdns / cups*: LAN discovery and network printing
# - tailscale: VPN mesh client (service enabled below; run `tailscale up`
#   after first boot to authenticate against your tailnet)
# - jetbrains-mono-fonts / fira-code-fonts: monospace coding fonts
# - starship / eza / bat / fastfetch: decorative terminal setup (prompt,
#   `ls`/`cat` replacements, startup system-info banner); wired up for every
#   user via /etc/profile.d and the fish vendor conf dir
# - ublue-os-just: ujust/ugum plus the recipe-import mechanism used by
#   system_files/usr/share/ublue-os/just/60-custom.just
# - policycoreutils-python-utils: semanage, used by `ujust setup-hibernation`
#   to persistently label the hibernation swapfile swapfile_t (systemd's
#   boot-time swapon is denied by SELinux on the default var_t label)
# - gdm: NOT enabled by default (cosmic-greeter, the base image's default
#   login manager, is used instead - see below), but still installed so
#   `ujust toggle-login-manager` can switch to it without a network fetch.
#   GDM correctly hands manually-typed domain usernames to PAM/SSSD, unlike
#   cosmic-greeter (https://github.com/pop-os/cosmic-greeter/issues/376) -
#   FreeIPA/AD users hitting that bug can switch to GDM as a workaround.
# - alsa-sof-firmware / alsa-ucm: SOF DSP firmware and the ALSA UCM profile
#   database, needed for Chromebook SoundWire/SOF audio (see "Chromebook
#   SoundWire/SOF audio support" below) - alsa-ucm is the alsa-lib
#   subpackage that actually provides /usr/share/alsa/ucm2, not a package
#   literally named alsa-ucm-conf
# - powertop: provides the --auto-tune power-saving profile applied at
#   every boot by powertop-autotune.service (see below); its tuning
#   targets volatile kernel/sysfs state that doesn't persist across boots
dnf -y install --allowerasing \
    distrobox \
    ublue-os-just \
    freeipa-client \
    krb5-workstation \
    oddjob-mkhomedir \
    git-core \
    acl \
    ffmpeg \
    mesa-va-drivers-freeworld \
    intel-media-driver \
    libva-intel-driver \
    libva-utils \
    firewalld \
    avahi \
    nss-mdns \
    cups \
    cups-filters \
    cups-browsed \
    tailscale \
    jetbrains-mono-fonts \
    fira-code-fonts \
    starship \
    eza \
    bat \
    fastfetch \
    policycoreutils-python-utils \
    alsa-sof-firmware \
    alsa-ucm \
    powertop \
    gdm

### Homebrew ###################################################################
# Homebrew is installed to /home/linuxbrew/.linuxbrew (the standard Linux
# prefix). In a bootc deployment, /home is a symlink to /var/home.
#
# The account is created here, at build time, so /etc/passwd/group ship with
# it on every image. The actual Homebrew installation, though, is deferred
# to a first-boot systemd unit (brew-setup.service) instead of running
# here: ostree only seeds /var from the image on a machine's very first
# deployment, and leaves an already-provisioned machine's /var alone on
# every later bootc upgrade. Installing the (thousands of files) Homebrew
# tree into /var at build time meant CI rebuilt it from scratch every day
# for no benefit to any already-deployed machine, and even a brand-new
# machine's baked-in copy is immediately superseded by Homebrew's own
# `brew update` anyway. See brew-setup.sh/.service for the actual install
# logic.
#
# The 'brew' group grants write access to the installation. Local users and
# FreeIPA domain users added to this group (via `ujust enable-brew-install`)
# can run 'brew install'. Users not in the group can still run any package
# that is already installed.
#
# The linuxbrew user/brew group are declared via systemd-sysusers rather
# than useradd/groupadd, with pinned UID/GID (950/951), instead of letting
# useradd/groupadd allocate whatever system ID happens to be free that day.
# /etc/passwd and /etc/group ARE part of bootc's three-way /etc merge on
# upgrade (unlike /var — see below), so if two builds of this image
# allocate a different UID for the same username (a real risk across daily
# rebuilds, since the free-ID choice depends on whatever other system
# accounts exist in that day's build), the merge applies that UID change to
# already-deployed machines. The on-disk files under /var/home/linuxbrew
# (seeded once, at first install, with the numeric UID baked into their
# inodes) don't get renumbered to match, so the account silently stops
# owning its own files. A fixed UID/GID makes every build produce
# byte-identical passwd/group entries for this account, so there's never a
# diff for the merge to apply.
systemd-sysusers /usr/lib/sysusers.d/homebrew.conf

### Flatpak ####################################################################
# Deliberately NOT `flatpak remote-add` here: unlike /etc, /var is excluded
# from the ostree commit entirely (treated like a Docker VOLUME - see
# `ostree container commit`'s docs), so a remote registered during the build
# lives in /var/lib/flatpak/repo/config and is silently discarded, never
# reaching the deployed system. (Confirmed via a real-world migration where
# Flathub wasn't actually enabled after deploying.) flathub-setup.service
# below runs `flatpak remote-add` at first boot instead, when /var is real.

### Firewalld default zone #####################################################
# firewall-offline-cmd edits the on-disk zone config directly (no running
# daemon needed during the build). FedoraWorkstation is the zone Fedora
# Workstation itself uses: it permits mDNS/DNS-SD, SMB client, and SSH -
# the profile an actual desktop machine wants.
firewall-offline-cmd --set-default-zone=FedoraWorkstation

### Login manager: cosmic-greeter (base image default) ########################
# cosmic-greeter has a confirmed upstream bug where a manually-typed domain
# (FreeIPA/AD) username never reaches PAM/SSSD at all - it silently opens a
# session for a different local account instead
# (https://github.com/pop-os/cosmic-greeter/issues/376). This image ships
# gdm (installed above) as an opt-in workaround via `ujust
# toggle-login-manager` for anyone hitting that bug, but keeps
# cosmic-greeter as the default - it's the base image's native greeter and
# the bug only affects manually-typed domain usernames, not local accounts.
# Installing the gdm package could in principle retarget the
# display-manager.service alias via its own systemd preset/scriptlet -
# disable it and re-enable cosmic-greeter explicitly so the default doesn't
# silently depend on package-install ordering or preset policy.
systemctl disable gdm.service || true
systemctl enable cosmic-greeter.service cosmic-greeter-daemon.service

### Chromebook SoundWire/SOF audio support (e.g. Tiger Lake "Volteer" boards) ##
#
# Many recent Chromebooks - including Tiger Lake models such as Google's
# Volteer family (e.g. Lindar/"Lillipup") - drive audio entirely through
# Intel's SOF (Sound Open Firmware) DSP over SoundWire, with no
# conventional HD-Audio codec at all. Without extra setup, the desktop
# shows only a routeless "Dummy Output" sink and the speakers stay silent.
# This is a hardware/firmware-dependent feature, unverified on real
# hardware in this repo (ported from a sibling project where it was
# hardware-tested) - see README's Chromebook troubleshooting section for
# the known Intel ME/CSE firmware caveat that no OS-side fix can work
# around.
#
#   1. The kernel must let SOF (dsp_driver=3) or auto-detection
#      (dsp_driver=0) claim the audio controller. Some distro images/
#      overrides force the legacy HD-Audio driver (dsp_driver=1), which
#      prevents the SoundWire codec/amps from ever registering a card at
#      all. This image ships no such override, but remove one defensively
#      in case a future base-image layer adds it.
rm -f /etc/modprobe.d/alsa-legacy.conf

#   2. Even once the card exists, WirePlumber/PipeWire import ALSA cards
#      through the ALSA UCM (Use Case Manager) database - a card with no
#      matching profile only gets the routeless stereo-fallback node
#      ("Dummy Output"). Upstream alsa-ucm-conf does not cover every
#      Chromebook SOF card name (e.g. "sof-rt5682", used by Volteer boards
#      pairing an RT5682 headset codec with RT1011 speaker amps over
#      SoundWire). alsa-ucm-conf-cros is a community-maintained overlay of
#      UCM profiles for Chromebook SOF boards - it probes DMI
#      product_family and i2c modalias at runtime, so this one overlay
#      covers many Chromebook boards, not just Tiger Lake. alsa-sof-firmware
#      (the DSP firmware) and alsa-ucm (the Fedora package providing
#      /usr/share/alsa/ucm2 - not "alsa-ucm-conf") are installed in the
#      main package list above; this fetches the overlay on top of the
#      upstream UCM2 tree that alsa-ucm installs. The repo's only/default
#      branch is "standalone", not "main".
_ucm_cros_workdir="$(mktemp -d)"
curl --retry 5 --retry-all-errors --retry-delay 3 --connect-timeout 15 --max-time 60 -fsSL \
    https://github.com/WeirdTreeThing/alsa-ucm-conf-cros/archive/refs/heads/standalone.tar.gz \
    -o "${_ucm_cros_workdir}/alsa-ucm-conf-cros.tar.gz"
tar -xzf "${_ucm_cros_workdir}/alsa-ucm-conf-cros.tar.gz" \
    -C "${_ucm_cros_workdir}" --strip-components=1
# ucm2/ adds new card profiles (e.g. conf.d/sof-rt5682, codecs/rt1011,
# platforms/intel-sof) that don't exist upstream; overrides/ replaces
# incomplete upstream ones for cards alsa-ucm partially covers already -
# both are installed under alsa-ucm's conf.d.
cp -a "${_ucm_cros_workdir}/ucm2/." /usr/share/alsa/ucm2/
cp -a "${_ucm_cros_workdir}/overrides/." /usr/share/alsa/ucm2/conf.d/
rm -rf "${_ucm_cros_workdir}"

### Register a "Chromebook" keyboard input source, selectable in Settings ######
#
# On Chromebooks converted to run this image via MrChromebox coreboot
# firmware, every Chromebook-specific key (Search/Launcher -> Super, etc.)
# is already correct at the firmware/generic-keycode level, independent of
# XKB layout. What's missing is the ChromeOS Search-key nav combos
# (Home/End/PageUp/PageDown/Delete, normally reached via Search held with
# another key) - this hardware has no dedicated physical keys for them.
# This registers a selectable "English (Chromebook)" input source that
# adds those combos on Right Alt (this hardware's Search key is already
# this image's Super key, so Right Alt stands in as the nav-combo
# modifier instead) - plain "English (US)" stays a completely standard
# layout; nothing here changes unless a user explicitly selects the
# Chromebook variant.
#
# NOTE: unlike the sibling project this was ported from (a GNOME-based
# image), this image's desktop session is COSMIC, not GNOME - COSMIC's own
# Settings app is a separate libxkbregistry consumer, so the XKB variant
# registration below (xkeyboard-config's *.extras.xml mechanism) is
# desktop-agnostic and should still surface there. What's deliberately
# NOT ported is the sibling project's Search+Esc "task manager" keybinding:
# it was wired up via a dconf default for org.gnome.settings-daemon's
# media-keys plugin, which only exists in a GNOME session - COSMIC uses
# its own compositor/settings-daemon (cosmic-comp / cosmic-settings-daemon)
# with a different (RON-based, not dconf/gsettings) shortcut config
# mechanism, so that binding would silently do nothing here. The nav
# cluster below (Home/End/PageUp/PageDown/Delete) still works regardless,
# since those are plain XKB keysyms any toolkit/app interprets directly -
# only the Esc override tied to the GNOME-only keybinding is dropped.
if ! grep -q 'xkb_symbols "chromebook"' /usr/share/X11/xkb/symbols/us; then
    cat >> /usr/share/X11/xkb/symbols/us << 'XKBEOF'

// Added by fedora-atomic-cosmic: a labeled input source for
// Chromebook hardware. The Search key, action row, and Overview key need
// no overrides - they're already correct at the firmware/generic-keycode
// level regardless of which XKB layout is active. What this variant adds
// is a Home/End/PageUp/PageDown/Delete cluster, which this hardware has
// no dedicated physical keys for at all: ChromeOS only ever reaches them
// via Search+arrow/Backspace combos. Search is already this image's
// Super key system-wide, so Right Alt stands in as the combo modifier
// instead. us(basic) alone does NOT wire Right Alt to ISO_Level3_Shift -
// that binding lives in the separate level3(ralt_switch) option and only
// applies if a machine's XKB options string happens to request it - so
// it's included explicitly here to make this variant self-contained.
xkb_symbols "chromebook" {
    include "us(basic)"
    include "level3(ralt_switch)"
    name[Group1] = "English (Chromebook)";

    key <LEFT> { type[Group1] = "FOUR_LEVEL", symbols[Group1] = [ Left,      Left,      Home,   Home   ] };
    key <RGHT> { type[Group1] = "FOUR_LEVEL", symbols[Group1] = [ Right,     Right,     End,    End    ] };
    key <UP>   { type[Group1] = "FOUR_LEVEL", symbols[Group1] = [ Up,        Up,        Prior,  Prior  ] };
    key <DOWN> { type[Group1] = "FOUR_LEVEL", symbols[Group1] = [ Down,      Down,      Next,   Next   ] };
    key <BKSP> { type[Group1] = "FOUR_LEVEL", symbols[Group1] = [ BackSpace, BackSpace, Delete, Delete ] };
};
XKBEOF
fi

# Register the variant in xkeyboard-config's *.extras.xml so any
# libxkbregistry-based Input Sources picker (COSMIC Settings included) can
# find it - plain-text insertion, not an XML-tree rewrite, to avoid
# reformatting or dropping the DOCTYPE from files this repo doesn't own.
# popularity="standard" (not "exotic") so the entry appears in the default
# picker without requiring an extra opt-in toggle for "additional"/exotic
# layouts (the exact toggle name is GNOME Tweaks-specific, but the
# popularity attribute itself is read by libxkbregistry generically).
python3 - << 'PYEOF'
for path in (
    "/usr/share/X11/xkb/rules/evdev.extras.xml",
    "/usr/share/X11/xkb/rules/base.extras.xml",
):
    with open(path, "r", encoding="utf-8") as f:
        content = f.read()

    if "English (Chromebook)" in content:
        continue  # already registered

    anchor = "<description>English (US)</description>"
    us_idx = content.index(anchor)
    close_idx = content.index("</variantList>", us_idx)
    # Insert at the start of the </variantList> line, not right before the
    # tag itself, so that line's own pre-existing indentation stays where
    # it is instead of prefixing the inserted block.
    line_start = content.rfind("\n", 0, close_idx) + 1

    insertion = (
        "        <variant>\n"
        '          <configItem popularity="standard">\n'
        "            <name>chromebook</name>\n"
        "            <description>English (Chromebook)</description>\n"
        "          </configItem>\n"
        "        </variant>\n"
    )
    content = content[:line_start] + insertion + content[line_start:]

    with open(path, "w", encoding="utf-8") as f:
        f.write(content)
PYEOF

### Helper scripts and services ###############################################
chmod 0755 /usr/libexec/brew-setup.sh /usr/libexec/flathub-setup.sh \
    /usr/libexec/hibernation-setup.sh /usr/libexec/hibernation-remove.sh
systemctl enable \
    brew-setup.service \
    flathub-setup.service \
    oddjobd.service \
    firewalld.service \
    avahi-daemon.service \
    cups.service \
    cups-browsed.service \
    tailscaled.service \
    rpm-ostreed-automatic.timer \
    powertop-autotune.service

### Cleanup ###################################################################
dnf clean all
rm -rf /var/cache/* /var/log/* /var/tmp/* 2>/dev/null || true
ostree container commit
