# Hibernation

Hibernation (suspend-to-disk) writes the whole memory image to swap and powers the
machine off completely — zero power draw, and the session comes back exactly where it
left off. This image ships everything needed for it, but the final setup step runs on
the deployed machine, not at image build time.

## Why setup happens on the machine

Three ingredients are inherently per-machine, so they can't be baked into the image:

1. **The swapfile** lives under `/var`, which is excluded from the ostree commit
   entirely (same reason Flathub setup runs at first boot — see
   [Flatpak and Flathub](Flatpak-and-Flathub.md)).
2. **`resume_offset=`** is the physical location of the swapfile inside the
   filesystem, which doesn't exist until the file is created on that machine's disk.
3. **`resume=UUID=...`** is the machine's own filesystem UUID.

What *is* baked in: the dracut drop-in keeping resume support in any locally
regenerated initramfs, `semanage` for the SELinux labeling below, and the `ujust`
recipes that do the setup.

## Setup

```bash
ujust setup-hibernation
```

Prompts for a swapfile size in GiB (blank = total RAM, the safe default — a
fully-dirty memory image always fits), then:

- creates `/var/swap/swapfile` — on btrfs as a NOCOW file on its own subvolume (so
  snapshots of `/var` never touch it), on ext4/xfs via `fallocate` + `mkswap`
- labels it `swapfile_t` persistently via `semanage fcontext` — systemd's boot-time
  `swapon` runs as `init_t`, which SELinux only permits on that label, not the
  default `var_t`
- adds it to `/etc/fstab` and activates it immediately
- appends `resume=UUID=<fs>` and `resume_offset=<n>` kernel arguments via
  `rpm-ostree kargs`

Then **reboot** (the kernel arguments apply to the next deployment) and hibernate
with:

```bash
systemctl hibernate
```

Once logind sees a usable hibernation target, hibernate also becomes available to
desktop power menus and lid/key handling (`org.freedesktop.login1`'s `CanHibernate`
flips to `yes`).

## Suspend-then-hibernate

The best-of-both power-saving mode: closing the lid suspends immediately (instant
wake), and after 90 minutes asleep the machine wakes briefly and hibernates (zero
power draw from then on).

```bash
ujust toggle-suspend-then-hibernate
```

Writes (or removes) drop-ins in `/etc/systemd/logind.conf.d/` and
`/etc/systemd/sleep.conf.d/` mapping the lid switch and suspend key to
`suspend-then-hibernate` with `HibernateDelaySec=90min`. Edit the sleep drop-in to
tune the delay. Requires `ujust setup-hibernation` to have been run first.

## zram interplay

Fedora's default zram swap stays as-is: it keeps its high priority for everyday
swapping, while the swapfile's default low priority leaves it idle until the kernel
writes a hibernation image to it (the `resume=` argument tells the kernel exactly
where that image goes — zram can't hold one, since it lives in RAM).

## Secure Boot caveat

With Secure Boot enabled, the kernel runs in lockdown mode, which **refuses to
hibernate** — the resume image isn't signed, so restoring it would bypass boot
verification. `setup-hibernation` warns about this but completes anyway; hibernation
starts working as soon as Secure Boot is disabled in firmware. (Signed/encrypted
hibernation images are an area of active upstream work; revisit if that lands in
Fedora.)

## Removal

```bash
ujust remove-hibernation
```

Deactivates and deletes the swapfile (and its subvolume on btrfs), removes the fstab
entry, SELinux context rule, `resume=`/`resume_offset=` kernel arguments, and any
suspend-then-hibernate drop-ins. Reboot to apply the kernel argument removal.

## Troubleshooting

- **`systemctl hibernate` says "not enough swap space"** — the swapfile is smaller
  than the memory image needs; `ujust remove-hibernation`, then re-run setup with a
  bigger size.
- **Hibernates but boots fresh instead of resuming** — check both kernel arguments
  survived the reboot (`cat /proc/cmdline | tr ' ' '\n' | grep resume`); a later
  `rpm-ostree kargs` operation or manual rollback can drop them.
- **"Failed to hibernate: Sleep verb 'hibernate' not supported"** with Secure Boot
  on — that's kernel lockdown (see above), not a configuration error.
- **SELinux denials on `swapon` at boot** — `ls -Z /var/swap/swapfile` should show
  `swapfile_t`; if not, `sudo restorecon /var/swap/swapfile`.
- **`CanHibernate` says `no` (and suspend-then-hibernate falls back to plain
  suspend) with the journal full of `avc: denied { search } ...
  comm="systemd-logind" name="swap" ... tcontext=...unlabeled_t`** — the
  `/var/swap` btrfs subvolume lost (or never got) its SELinux label, so logind
  can't even look inside it. `sudo restorecon -R /var/swap` fixes it
  immediately, no reboot needed. Setup relabels the directory itself on
  current images; this can only bite on a swapfile created by an older
  version of the recipe.
