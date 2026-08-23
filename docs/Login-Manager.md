# Login Manager

## Default: cosmic-greeter

This image uses **`cosmic-greeter`** (COSMIC's own login manager) as the default, matching the
base image. GDM is also installed and can be switched to at any time as a workaround for a
known FreeIPA/AD login bug (see below) — it correctly authenticates any typed username,
including domain accounts, by forwarding it to PAM/SSSD.

To switch between `cosmic-greeter` and GDM:

```bash
ujust toggle-login-manager
```

The recipe detects which display manager is currently active and switches to the other.
Switching to `cosmic-greeter` shows a warning about the known upstream bug (see below) and
asks for confirmation before proceeding. Reboot after switching for the change to take effect.

## Why not cosmic-greeter for FreeIPA/AD login?

`cosmic-greeter` has a confirmed upstream bug
([pop-os/cosmic-greeter#376](https://github.com/pop-os/cosmic-greeter/issues/376)) where a
manually typed domain username (FreeIPA or Active Directory) never reaches PAM/SSSD at all.
Instead it silently opens a session for a different local account with no error shown.

Verified during a live failed IPA login attempt via:

```bash
journalctl -u cosmic-greeter -u cosmic-greeter-daemon -f
```

No `pam_sss` invocation appeared anywhere in the log, confirming the typed username was never
submitted to PAM. SSSD configuration (enumeration, HBAC), IPA server config, and UID ranges
were all checked and ruled out — this is a client-side defect in `cosmic-greeter` itself.

The bug is specific to *manually typed* usernames — local accounts and (per `ujust ipa-enroll`
enabling SSSD enumeration) accounts that are already listed and clicked in the greeter are a
different code path and may not be affected; this hasn't been independently verified here. If
you hit the bug or want to be certain of correct domain login, switch to GDM:

```bash
ujust toggle-login-manager
```

GDM does not have this problem: it correctly passes the typed username to PAM/SSSD and
`pam_sss` authenticates against the IPA realm normally.

## Why is cosmic-greeter the default at all, then?

It's the base image's native greeter, matching the look and integration of the rest of the
COSMIC desktop, and the bug above only affects manually-typed domain usernames — not local
accounts, and not necessarily enumerated/clickable domain accounts either. GDM is installed
and one command away (`ujust toggle-login-manager`) for anyone who needs it, so the tradeoff
is "different login screen for domain users who hit this specific bug," not "install a whole
new package after the fact."

## Lock screen

The lock screen is **not** handled by either login manager. It is provided by `cosmic-comp`
(the COSMIC compositor) via the `ext-session-lock-v1` Wayland protocol. When you lock your
session (Super+L or idle timeout), control goes to `cosmic-comp`'s built-in lock screen —
neither `cosmic-greeter` nor GDM is involved. This means:

- **Login screen** (boot / log out): `cosmic-greeter` by default, GDM if switched — GDM
  handles typed IPA usernames correctly, `cosmic-greeter` doesn't for manually-typed ones
- **Lock screen** (Super+L / idle): `cosmic-comp` — uses the standard PAM stack and works
  correctly for IPA users regardless of which login manager is active

The `cosmic-greeter` upstream bug specifically affects the initial login manager, not the lock
screen. FreeIPA password authentication at the lock screen goes through `pam_sss` normally.
