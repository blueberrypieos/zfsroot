<!-- SPDX-License-Identifier: BSD-2-Clause -->
<!-- Copyright (c) 2026 The Blueberry Pie OS Authors -->
# Protected root trials

`pie-boot try ROOT [SECONDS]` stages one cold boot on the RG353V. Run it from the confirmed recovery bootfs. ROOT must be another root in the same pool. Both roots need recorded kernel sets. The command checks their contents again and holds a recovery snapshot. It leaves persistent bootfs and its boot-kernel record unchanged.

The candidate kernel must provide `pie-root-trial.version` with version 1. The FAT boot files must provide `pie-boot-trial.version` with version 1. The boot loader must have the matching upstream FAT, hash, expression and watchdog commands. Preparing these files does not establish that the loader on the card supports them. Its upgrade is a separate operation with backup and readback verification.

The controller copies loader, bundle, device tree, optional panel data and command line into separate `pie-recovery` and `pie-trial` FAT directories. It records their hashes in fixed binary manifests. An active recovery tree is verified and reused without replacement. Initial recovery publication writes and verifies payloads first, then publishes the manifest last. It arms the trial marker only after staging and readback. It performs no raw-sector writes.

The loader overwrites the 512-byte trial marker with zeros and checks its readback before loading a trial. It checks the trial manifest and every payload hash. Recovery uses a separate fixed path. Invalid state or a failed trial load cannot select another trial path. If recovery fails to load or fails verification, the loader resets the board on the same card.

`pie-boot try` refuses a top-level `cmdline.txt` with `pie_root`, `pie_trial`, `pie_watchdog`, `pie_watchdog_boot` or `pieboot.fallback`, even when quoted. Remove these arguments before arming a trial.

Staged command lines contain no trailing newline. A terminal CR from CRLF input is normalized. Interior CR and other non-ASCII input are rejected. The complete trial command line must fit in 1023 bytes before its NUL terminator.

The trial receives `pie_root=POOL/root/LEAF`, `pie_trial=1` and an absolute watchdog deadline. The default is 14400 seconds. An explicit deadline must be canonical decimal from 60 through 86400 seconds. Leading zeros, signs, whitespace and other characters are rejected. Recovery proofs can select 60 or 120 seconds instead of waiting for the default deadline. The hardware watchdog covers loader execution. The kernel keeps the absolute trial deadline after user-space check-ins. Time spent waiting during a trial counts against it. Test controllers must leave enough time for recovery and must not start a job near the deadline.

Protected startup mounts data but skips first-boot disk changes, stage creation, boot-file repair and automatic promotion. APT staging and direct live dpkg operations are refused while a trial is retained or running. Explicit offline installation with `DPKG_ROOT` remains available. The released boot-file updater is not trial-aware, so live package operations stay blocked. Success does not change persistent bootfs.

If `pie:trialroot` is empty or unreadable, startup logs the problem and skips trial recording and reboot. If the kernel denies a recorded trial root, startup records `denied` in the pool's `pie:trialresult` and reboots into recovery. On the trial root, startup records `passed` if `/etc/rc` succeeds. If it fails, startup records `failed` and reboots into recovery at once. A result write that fails three times is logged. A denial or failed startup still triggers the reboot. Recovery sets `pie:trialstate` to `recovered` and keeps the result.

If the controller lock is unavailable, startup logs a warning and continues without it. If the first read of `pie:trialroot` failed, a successful startup on the confirmed trial root also restores `pie:trialstate` and `pie:trialboot`.

`pie-boot status` shows the recorded root, kernel set, recovery root, state, result and deadline. Root can inspect whether the FAT marker is absent, consumed or present. An unprivileged status reports the marker as unknown.

`pie-boot cancel` disarms the marker, disables its recovery selector, clears the trial record and releases the snapshot hold. It keeps the snapshot. It does not extend or disable a running trial's watchdog deadline. A cold reboot returns to persistent bootfs. Use the existing explicit root selection commands only after cancellation and return to recovery.

## Bootstrap

Keep the original root and its held snapshot unchanged. Prepare a separate recovery clone with the new controller and U-Boot boot support. Its kernel remains the original working kernel. Cold-boot and verify that clone before retaining it as recovery. An old recovery root that runs its old loader updater can restore the old loader image and is not compatible with the new persistent loader policy.

The new loader image and FAT script require their own checked backup, deployment and readback gate before protected trials exist. A capability file alone cannot prove that the loader image on the card was upgraded. The controller never reads raw loader sectors.

After raw readback and a confirmed cold boot, run `pie-boot accept-recovery` on the recovery root. It records these dataset user properties on that root:

| Property | Accepted value |
| --- | --- |
| `pie:trialacceptedversion` | `1` |
| `pie:trialacceptedkernel` | Recorded kernel-set SHA-256 |
| `pie:trialacceptedloader` | Packaged loader image SHA-256 |
| `pie:trialacceptedupdater` | New loader updater binary SHA-256 |
| `pie:trialacceptedbootscr` | Installed boot script SHA-256 |
| `pie:trialacceptedboot` | Accepted cold boot session UUID |

`accept-recovery` runs only on the running bootfs, outside a trial and with no trial recorded. The root's recorded kernel set must be the one this cold boot started. The package guard must be installed. The boot partition must provide `pie-boot-trial.version` with version 1, and its `boot.scr` must match the installed one. The command sets all six properties in one `zfs set`. It does not read raw loader sectors, so run it only after the loader readback has passed. Run it again after a later loader, updater, boot script or kernel change has passed the same gate.

`try` requires the receipt and checks the current recorded kernel set, packaged files and FAT boot script against it. Both roots must contain an installed executable package guard. A missing helper is tolerated only by the package hook before the first controller unpack. It cannot arm a protected trial. Loader acceptance is a prior bootstrap receipt. It is not a new raw-sector verification by `try`.

The committed `pie-trial` helper and its matching `pie-zfsroot.sh` can run together from a separately verified transient directory. The helper loads its adjacent library. Verify both file hashes before execution. This does not require installing a new package into the untouched original root.

Install packages into clones only through explicit offline `DPKG_ROOT` operations. Package hooks and the loader updater skip a staged package root. The loader updater also compares the actual mounted root to persistent bootfs. No device trial may begin until the separate bootstrap gate and recovery receipt pass.
