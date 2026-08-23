# FreeIPA Integration

This image ships `freeipa-client`, `krb5-workstation`, and `oddjob-mkhomedir` — all the
packages needed to join a FreeIPA realm are pre-installed. `oddjobd` is enabled so home
directories are created automatically on first login for IPA users.

## Enrolling

The easiest path is the interactive `ujust` recipe:

```bash
ujust ipa-enroll
```

This prompts for your IPA domain and (optionally) a specific server, runs
`ipa-client-install --mkhomedir`, enables SSSD enumeration in `sssd.conf` (useful for
`cosmic-greeter`, this image's default login manager — not required with GDM), then restarts
the affected services.

To enroll manually:

```bash
sudo ipa-client-install --mkhomedir --domain YOUR.DOMAIN
sudo systemctl restart sssd oddjobd certmonger
```

Restarting services avoids a reboot in most cases: `ipa-client-install` rewrites
`sssd.conf`/`krb5.conf`/PAM+NSS config, but already-running services cache the old config in
memory. A reboot may still be needed occasionally.

## IPA accounts at the login screen

This image's default login manager, `cosmic-greeter`, has a confirmed upstream bug where a
manually-typed domain username never reaches PAM/SSSD (see `README.md`'s "Why not
cosmic-greeter by default?" section) — and separately, IPA accounts won't appear in
`cosmic-greeter`'s own list by default because SSSD disables enumeration for IPA/AD domains.
Enable enumeration so accounts are at least selectable in the list:

```bash
sudo sed -i "/^\[domain\/YOUR.DOMAIN\]/a enumerate = True" /etc/sssd/sssd.conf
sudo systemctl restart sssd
```

`ujust ipa-enroll` sets this automatically. If login still fails (or for large corporate
directories, where you may not want enumeration's replication load at all), switch to GDM
instead:

```bash
ujust toggle-login-manager
```

GDM accepts any typed username and forwards it to PAM/SSSD directly — no enumeration needed.

## UID range note

FreeIPA sometimes auto-assigns UID ranges in the billions to avoid cross-domain collisions. If
accounts are enrolled but won't show in a greeter, check:

```bash
ipa idrange-show
```

Some greeters filter user lists to a "human user" UID range that may not include those values.

## Multi-factor authentication with a YubiKey (OTP)

FreeIPA supports requiring a one-time password alongside the Kerberos password, and a YubiKey
programmed for Yubico OTP (or HOTP) can serve as that second factor. This is entirely
server-side plus per-user token provisioning — nothing in this image's build needs to change,
since SSSD/PAM already prompt for the extra factor once IPA reports the account requires it.

**Provisioning a token against a user** (run against the IPA server, or via `ipa` CLI from an
enrolled client with sufficient privileges):

```bash
# Register a new soft token IPA generates for the user
ipa otptoken-add --type=totp --owner=USERNAME

# Or register a YubiKey's factory-programmed Yubico OTP slot as a hardware token
ipa otptoken-add --type=hotp --owner=USERNAME --key=BASE32_SECRET
```

For a real YubiKey, extract its AES secret when programming slot 2 with `ykpersonalize` (or
use `ykman` to reprogram a slot with a known secret) so the same secret can be registered with
`otptoken-add` — the device and the IPA server must agree on the same shared secret.

**What changes at login:** once a token is assigned, SSSD/PAM ask for `Password + OTP` instead
of just `Password` — enter the Kerberos password, then either type the code from `ykman oath`
or touch the YubiKey if it's programmed to emit Yubico OTP directly into the field. This works
identically at the GDM login screen and in the lock screen (same PAM stack).

**Enforcing OTP for a user or group:** set the user's authentication indicator/policy on the
IPA server (e.g. `ipa user-mod USERNAME --user-auth-type=otp`), or apply it via an HBAC/OTP
policy at the group level. This is IPA-server configuration, not something set from this
image.

**Troubleshooting:**

| Symptom | Check |
|---|---|
| Login only prompts for password, no OTP field | Confirm the token is assigned (`ipa otptoken-find --owner=USERNAME`) and `user-auth-type` includes `otp` |
| OTP rejected as invalid | Clock skew between the YubiKey/TOTP app and the IPA server (TOTP is time-based); for HOTP, counter desync between the token and IPA |
| OTP works at IPA CLI but not desktop login | Same PAM/SSSD stack as password auth — `systemctl restart sssd` after any recent `ipa-client-install`/config change |

## Unenrolling

```bash
ujust ipa-unenroll
```

or manually:

```bash
sudo ipa-client-install --uninstall
```

## Troubleshooting

| Symptom | Check |
|---|---|
| Login fails with "Authentication failure" | `systemctl status sssd` — restart if stopped; reboot if still failing |
| Home directory not created on first login | `systemctl status oddjobd` — must be running |
| Kerberos tickets not working | `klist` — check ticket expiry; `kinit` to renew |
| DNS resolution fails for IPA server | Check `/etc/resolv.conf` — `ipa-client-install` sets this; confirm nameserver is reachable |
| Lock screen authentication fails | Same PAM stack as login; if `sssd` is running and IPA server is reachable, try `sudo systemctl restart sssd` |
