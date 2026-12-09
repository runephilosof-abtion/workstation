# Librem 14 Bluetooth LE drops on kernel 6.1: upstream draft

Tracker: https://source.puri.sm/pureos/tasking/-/issues (tracker.pureos.net redirects here)
Checked 2026-12-09: no existing issue there or on forums.puri.sm for this bug.

Why Tasking: its README is for work that does not fit another repository, e.g. archive
maintenance and forking packages whose repo doesn't exist yet. PureOS has no repository for the
x86 kernel: it ships Debian's kernel packages unchanged (Maintainer: Debian Kernel Team, versions
`~deb12uN`). Changing the default kernel means forking or overriding the `linux-signed-amd64`
metapackage in the archive, which is the kind of work Tasking covers. A backport to 6.1 is not
something PureOS would do; that belongs with Debian or the 6.1 stable maintainers.

Before posting:
- New issues need a source.puri.sm account; registration may need manual approval.
- Chromium from PureOS was not tested, only Google Chrome. Chromium uses the same
  Web Authentication code, so it is very likely affected, but verify or keep the wording as is.
- The same bug is in plain Debian 12. If Purism prefers to follow Debian here, the same text
  works as a Debian bug against `src:linux`; drop the PureBoot/DKMS lines.

---

## Issue

**Title:** Librem 14: Bluetooth LE devices drop every few seconds while an app scans on kernel 6.1; fixed in linux-image-6.12-amd64

```markdown
**Hardware:** Librem 14, stock Atheros AR9462 Wi-Fi/Bluetooth card (Bluetooth: AR3012, USB `04ca:300d`), PureBoot 30.1
**Software:** PureOS 11 Crimson, `linux-image-amd64` 6.1.192, BlueZ 5.66-1+deb12u2, GNOME on Wayland
**Device:** Logitech MX Master 3 mouse over Bluetooth LE

## Symptom

While any application runs a *filtered* Bluetooth discovery, connected Bluetooth LE devices drop and reconnect every few seconds to minutes. The mouse freezes for several seconds each time. Now and then the adapter itself drops off USB and reloads its firmware.

The common trigger is Google Chrome with a passkey-capable sign-in page open, e.g. Google's account sign-in page. Chrome then holds an LE-only discovery for as long as the tab is open. That tab alone caused 7 mouse reconnects and 1 adapter crash in about 3.5 minutes.

The disconnect reason is `MIC Failure (0x3d)`.

## Cause

`btusb` sets `HCI_QUIRK_STRICT_DUPLICATE_FILTER` for `BTUSB_ATH3012` devices. On 6.1, a discovery with result filtering on such an adapter makes the kernel stop and restart the LE scan about every 213 ms (the `le_scan_restart` work). The AR3012 occasionally corrupts the encrypted link of a connected device at the moment of a scan restart. Every captured drop came 16.6–17.0 ms after a restart.

Mainline removed the restart loop in v6.8 with commit 78db544b5d27 ("Bluetooth: hci_core: Remove le_restart_scan work"). Since then the kernel disables the controller's duplicate filter instead of restarting the scan. The commit is not in 6.1.y or 6.6.y.

## Measurements

| Test | Duration | Reconnects |
|---|---|---|
| 6.1, plain unfiltered scan (`bluetoothctl scan on`) | 180 s | 0 |
| 6.1, filtered LE scan (`bluetoothctl`: `menu scan`, `transport le`, `back`, `scan on`) | 120 s | 5 |
| 6.1, same filtered scan with the quirk cleared via debugfs | 120 s | 0 |
| 6.1, Chrome sign-in tab, quirk cleared via debugfs | 6 min | 0 |
| **6.12.117-1~deb12u1, Chrome sign-in tab, default settings** | **6 min** | **0** |

Clearing the quirk on 6.1 (temporary, as root, until reboot or adapter reset):

    bluetoothctl power off
    echo N > /sys/kernel/debug/bluetooth/hci0/quirk_strict_duplicate_filter
    bluetoothctl power on

## Workaround

Install the 6.12 kernel that crimson-security already ships:

    sudo apt install linux-image-6.12-amd64 linux-headers-6.12-amd64

On this Librem 14 it has run for several days without problems. `librem-ec-acpi-dkms` builds for it, and PureBoot only asks to re-sign `/boot` once.

## Request

Every Librem 14 with the stock wireless card has this adapter, and many users will have Chrome or Chromium open. Since crimson already carries Debian's 6.12 kernel, could PureOS either:

1. make 6.12 the default kernel on Crimson, or at least on Librem 14 installs (e.g. by pointing `linux-image-amd64` at 6.12 in the archive, or through a Librem-specific metapackage), or
2. at least document `linux-image-6.12-amd64` as the fix for Bluetooth drops on the Librem 14?

A backport of 78db544b5d27 to 6.1 would also fix it, but that would have to come from Debian or the 6.1 stable series.
```
