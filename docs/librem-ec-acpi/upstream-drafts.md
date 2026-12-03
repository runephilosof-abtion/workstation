# librem-ec-acpi-dkms: upstream drafts

Upstream: https://source.puri.sm/firmware/librem-ec-acpi-dkms
Patch: 0001-fix-compilation-on-linux-6.1.191.patch (in this directory; apply with `git am` on master 921b00d)

Before posting:
- Remove "and loads with DKMS on a Librem 14" from the MR unless you've applied the fix,
  run `sudo dpkg --configure -a`, and booted 6.1.0-56 successfully.
- Open the issue first, then put its number into the MR's `Closes #`, and the MR number into the issue.
- Fork on source.puri.sm, then: `git remote add fork <your-fork-url> && git push fork fix-battery-hook-6.1.191`

---

## Issue

**Title:** Build fails on Linux 6.1.191+ (battery hook callback signature backported to 6.1 stable)

```markdown
DKMS fails to build librem_ec_acpi 0.9.2 for the Debian bookworm / PureOS crimson kernel 6.1.0-56 (6.1.192):

    librem_ec_acpi.c:285:24: error: initialization of 'int (*)(struct power_supply *, struct acpi_battery_hook *)'
    from incompatible pointer type 'int (*)(struct power_supply *)' [-Werror=incompatible-pointer-types]
      285 |         .add_battery = librem_ec_battery_add,
    librem_ec_acpi.c:286:27: error: ... .remove_battery = librem_ec_battery_remove,

This breaks `apt upgrade`. The kernel and header packages are left unconfigured because the dkms postinst fails.

**Cause:** 6.1.191 backported the upstream commit 878a82c23469 ("ACPI: battery: Pass battery hook pointer to hook callbacks") as a `Stable-dep-of` a dell-laptop fix (6.1.y commit d4dac516de17). The driver only uses the new prototypes for `LINUX_VERSION_CODE >= KERNEL_VERSION(6,2,0)`.

**Affected:** 6.1.191 and later in the 6.1 series. 5.15.y and 5.10.y have not backported the commit, and 6.2+ already works.

**Fix:** lower the check on the two battery hook callbacks to 6.1.191. MR: !<number>
```

---

## Merge request

**Title:** fix compilation on linux 6.1.191

**Source branch:** fix-battery-hook-6.1.191

```markdown
The 6.1 stable series backported 878a82c23469 ("ACPI: battery: Pass battery hook pointer to hook callbacks") in 6.1.191, so the `KERNEL_VERSION(6,2,0)` check on `librem_ec_battery_add`/`librem_ec_battery_remove` now chooses the wrong prototypes on current Debian bookworm / PureOS crimson kernels, and the build fails.

This lowers both checks to `KERNEL_VERSION(6,1,191)`. That covers 6.2+ unchanged and 6.1.191+. 5.15.y and 5.10.y have not backported the change.

The `librem_ec_remove` check (void vs int return) is left at 6.2.0. That part still builds on 6.1.192.

Tested: the module builds against the 6.1.0-56-amd64 (6.1.192) and 6.1.0-54-amd64 (6.1.190) headers, and loads with DKMS on a Librem 14.

Closes #<issue number>
```
