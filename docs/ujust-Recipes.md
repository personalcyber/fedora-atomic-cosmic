# ujust Recipes

`ujust` is a wrapper around `just` provided by the `ublue-os-just` package. Run the
interactive picker or a recipe directly:

```bash
ujust --choose        # interactive menu
ujust <recipe>        # run directly
ujust <recipe> --help # some recipes print usage
```

## Available recipes

| Recipe | Description |
|---|---|
| `update` | Updates the base image, Flatpaks, and Homebrew packages in one shot |
| `rebase-helper` | Interactively rebase to a different tag of this image |
| `clean-system` | Removes old rpm-ostree deployments, unused podman images, and unused flatpak runtimes |
| `ipa-enroll` | Prompts for an IPA domain/server, runs `ipa-client-install --mkhomedir`, enables SSSD enumeration, and restarts affected services |
| `ipa-unenroll` | Removes this machine from its FreeIPA domain |
| `brew-status` | Shows whether Homebrew is installed and which group can install packages |
| `brew-resync` | Re-runs the Homebrew first-boot install and permission fixup (e.g. after a home directory wipe) |
| `enable-brew-install` | Adds the current user (local or FreeIPA domain) to the `brew` group, granting `brew install` rights |
| `distrobox-create NAME IMAGE` | Creates and enters a distrobox container |
| `toggle-tailscale` | Enables/disables the Tailscale VPN mesh client |
| `toggle-login-manager` | Switches between `cosmic-greeter` (default) and GDM; warns before switching to `cosmic-greeter` due to the known FreeIPA/AD login bug |
| `verify-hwaccel` | Runs `vainfo` to check Intel VA-API hardware video acceleration |
| `toggle-terminal-bling` | Turns the default Starship/eza/bat/fastfetch terminal setup on or off |
| `setup-hibernation` | Creates a swapfile (prompts for size, default = RAM), labels it for SELinux, and sets the resume kernel arguments — see [Hibernation](Hibernation.md) |
| `remove-hibernation` | Undoes `setup-hibernation` completely |
| `toggle-suspend-then-hibernate` | Maps lid close / suspend key to suspend-then-hibernate (hibernate after 90 min asleep) |

## Recipe source

Recipes are defined in
`system_files/usr/share/ublue-os/just/60-custom.just` in the repository. The
`ublue-os-just` package generates a master justfile at build time that imports this file.

## Examples

```bash
# Enroll in a FreeIPA domain interactively
ujust ipa-enroll

# Switch from cosmic-greeter to GDM (e.g. to work around the FreeIPA/AD login bug)
ujust toggle-login-manager

# Full system update
ujust update

# Clean up old deployments and unused images/runtimes
ujust clean-system

# Create a Debian distrobox container
ujust distrobox-create mydebian docker.io/library/debian:latest

# Check VA-API hardware acceleration
ujust verify-hwaccel

# Enable hibernation (creates the swapfile and sets kernel arguments)
ujust setup-hibernation

# After that: hibernate on lid close following 90 minutes of suspend
ujust toggle-suspend-then-hibernate
```
