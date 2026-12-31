# Gold images and overlays

**A gold image is one of the installed VM disks that `bin/auto_hck install`
produces — the studio and its clients.** Installing a platform builds three of
them:

| VM | Role | Example filename |
|---|---|---|
| **Studio** | HLK controller — runs the HLK Studio application | `HLK2022.qcow2` |
| **Client 1** | `dut` — the device under test | `HLK2022-C1-Win2022x64.qcow2` |
| **Client 2** | `support` — second machine for multi-machine tests | `HLK2022-C2-Win2022x64.qcow2` |

Each is a fully installed, fully configured Windows disk in qcow2 format:
Windows installed unattended, the HLK/HCK kit installed, extra software applied,
and the machine joined to the test setup. Building them takes **1–2 hours**,
which is why they are built once and reused by every later test run.

They are called *gold* because they are never written to again. A test run boots
a disposable **overlay** layered on top, so the image underneath stays pristine
run after run.

This page covers how they are created, where they live, how much disk they need,
how to verify them, and how to inspect one without damaging it.

See also: [Image Installation](Image-Installation.md) for the full install
procedure, and [Naming convention](Naming-convention.md) for how image filenames
are derived.

## The two-layer model

AutoHCK keeps test VM disks in two layers.

| Layer | Created by | Lives in | Lifetime | Mutated by tests? |
|---|---|---|---|---|
| **Gold image** (base) | `bin/auto_hck install` | `images_path` | Permanent — reused by every run | **No** |
| **Overlay** (snapshot) | `bin/auto_hck test` | the run's workspace directory | Per run | Yes — all writes land here |

When you run a test, AutoHCK does **not** boot the gold image. It creates a
throwaway qcow2 **overlay** backed by the gold image:

```bash
qemu-img create -f qcow2 -F qcow2 -b <gold image> <workspace>/<name>-snapshot.qcow2
```

The VM boots the overlay. Every write the guest performs — test artifacts,
registry changes, crashes, driver installs — is captured in the overlay. The gold
image underneath is opened read-only and is never modified.

Implementation: `create_snapshot_from` in
`lib/setupmanagers/qemuhck/storage_manager.rb`. The `install` engine is the only
code path that writes a base image directly; it runs with `snapshot: false`
(`lib/engines/hckinstall/hckinstall.rb`).

### What this guarantees

- **Tests are non-destructive.** A failed, crashed, or force-killed test run
  cannot corrupt a gold image.
- **One install serves unlimited test runs.** You do not reinstall between drivers
  or between repeated runs of the same driver.
- **Every run starts from an identical state.** Results are reproducible because
  each run begins from the same base, not from whatever the previous run left
  behind.

You can verify the guarantee yourself. Record the base image state, run a test,
and compare:

```bash
stat -c '%y %s %n' "$IMAGES_PATH"/*.qcow2
# ... run bin/auto_hck test ...
stat -c '%y %s %n' "$IMAGES_PATH"/*.qcow2   # identical timestamps and sizes
```

## Which images get created

`install` builds up to three VMs for a platform:

| VM | Role | Filename |
|---|---|---|
| Studio | HLK controller | `<kit>.qcow2` |
| Client 1 | `dut` — the device under test | `<kit>-C1-<client_iso>.qcow2` |
| Client 2 | `support` — second machine for multi-machine tests | `<kit>-C2-<client_iso>.qcow2` |

The exact names come from the platform file,
`lib/engines/hcktest/platforms/<platform>.json`: the studio from `st_image`, the
clients from `clients.c1.image` and `clients.c2.image`. Read that file to know
precisely what a given platform expects.

For example `-p Win2022x64` (kit `HLK2022`, `client_iso` `Win2022x64`) produces:

```
HLK2022.qcow2                      studio
HLK2022-C1-Win2022x64.qcow2        client 1 (dut)
HLK2022-C2-Win2022x64.qcow2        client 2 (support)
```

The studio image is generally named after the **kit**, not the platform, so
every platform using the same kit shares one studio image. Installing a second
`HLK2022` platform reuses the existing studio rather than rebuilding it — unless
you pass `--force`.

The name is not always derivable, though: all `Win2019x64*` platforms use kit
`HLK1809server` but a studio image called `HLK1809.qcow2`. **Read `st_image` and
`clients.*.image` from the platform file rather than constructing the names.**

> **Not every platform variant shares images.** `_gui` and `_viommu` each
> require their **own** client images, so installing `Win2022x64` gives you
> nothing toward `Win2022x64_gui`. `_vsm` and `_svvp` reuse their base
> platform's images. `_bios` goes **both ways** — `Win2022x64_bios` needs a
> separate studio *and* clients, while `Win10_22H2x86_bios` shares the base
> platform's images entirely. See
> [Naming convention](Naming-convention.md) for the per-platform table.

## Where gold images are stored

`images_path` in `lib/setupmanagers/qemuhck/qemu_machine.json`.

The values shipped in that file are the maintainers' own paths and are **not**
usable as-is. Set your own via `override.json` rather than editing the tracked
file — see [Getting Started](Getting-Started.md).

```json
{
  "lib/setupmanagers/qemuhck/qemu_machine.json": {
    "images_path": "/home/youruser/HCK-CI/images"
  }
}
```

The directory must exist and be writable by the user running AutoHCK.

## Disk space

Gold images are created as **150 GiB** qcow2 files
(`create_boot_image` in `lib/setupmanagers/qemuhck/storage_manager.rb`), but qcow2
is sparse, so actual consumption is far smaller. Realistic figures for a
`Win2022x64` install:

| File | Virtual | Actual on disk |
|---|---|---|
| `HLK2022.qcow2` (studio) | 150 GiB | ~23 GiB |
| `HLK2022-C1-Win2022x64.qcow2` | 150 GiB | ~14 GiB |
| `HLK2022-C2-Win2022x64.qcow2` | 150 GiB | ~14 GiB |
| **Total per platform** | | **~50 GiB** |

Budget roughly **50 GiB per installed platform**, plus space for ISOs and for
per-run workspaces. Use `du -h --apparent-size` versus `du -h` to see the
difference between virtual and actual size.

Overlays are additional and are **retained** after a run (see below).

## Creating gold images

```bash
bin/auto_hck install -p Win2022x64
```

Prerequisites and the full configuration procedure — Windows ISO, `iso.json`
entry, product keys, extra software — are covered in
[Image Installation](Image-Installation.md). Expect 1–2 hours.

Useful flags:

| Flag | Effect |
|---|---|
| `--force` | Rebuild the studio image even if one already exists |
| `--skip_client` | Build only the studio image |
| `-d <drivers>` | Attach drivers during installation |
| `--debug` | Verbose install logging |

## Verifying gold images

After `install`, confirm the images exist, are intact, and match the names the
platform expects:

```bash
IMAGES_PATH=$(...)      # value from qemu_machine.json / override.json

ls -la "$IMAGES_PATH"

for img in "$IMAGES_PATH"/*.qcow2; do
  echo "== $img"
  qemu-img info "$img"
  qemu-img check "$img"
done
```

`qemu-img check` should report no errors. Also check the install log under
`<workspace_path>/hckinstall/<platform>/<timestamp>/<platform>.log`.

## Inspecting a gold image safely

**Do not boot a gold image directly** — doing so writes to it and destroys the
guarantee above. Boot a disposable overlay instead:

```bash
qemu-img create -f qcow2 -F qcow2 \
  -b "$IMAGES_PATH/HLK2022.qcow2" /tmp/inspect.qcow2

qemu-system-x86_64 -enable-kvm -m 4G \
  -drive file=/tmp/inspect.qcow2,if=virtio \
  -vnc :1

rm -f /tmp/inspect.qcow2     # discard when done
```

The `-b` path is recorded inside the overlay, so do not move or rename a gold
image while overlays reference it.

## Overlays are kept after a run

When a test run finishes, AutoHCK **deliberately keeps** the run's overlays in the
workspace directory rather than deleting them. This is required: resuming a
session with `--latest-session` boots those same overlays, so deleting them makes
the run unresumable. See [Resuming a session](Resuming-a-Session.md).

The cost is real. A single-driver run retains roughly:

```
HLK2022-snapshot.qcow2                 ~2.2 GiB   (studio)
HLK2022-C1-Win2022x64-snapshot.qcow2   ~1.2 GiB   (client 1)
```

so about **3.4 GiB per run**, and more for runs that crash-dump (a kernel dump can
be several times the client's RAM). Overlays accumulate until something removes
them. Your options:

- `bin/auto_hck test --cleanup-workspace ...` — delete this run's workspace on
  exit, after results are generated and uploaded.
- `bin/cleanup_workspace` — sweeper that removes run directories older than 30
  days. Intended to be scheduled as a cron job.
- Delete old workspace directories by hand. This is safe: it only forfeits the
  ability to resume that session. Gold images are unaffected.

Note the distinction — `--cleanup-workspace` removes the **overlays and workspace**;
nothing in normal operation removes a **gold image**. To reclaim gold image space
you must delete the file yourself and re-run `install` when you need it again.

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `Could not open backing file` | Gold image moved, renamed, or deleted while an overlay still references it | Restore the path, or discard the overlay and start a fresh run |
| `install` reports the studio already exists and skips it | A `<kit>.qcow2` is already present | Intended behaviour — pass `--force` to rebuild |
| Test fails immediately, complaining about a missing image | Platform expects a filename `install` did not produce (commonly a `_gui` / `_bios` / `_viommu` variant) | Check `st_image` and `clients.*.image` in the platform JSON and install that exact platform |
| Disk fills during a long run | Retained overlays and crash dumps | See "Overlays are kept after a run" above |
| Gold image far larger than expected | qcow2 has grown with use | Expected; `qemu-img info` shows virtual vs actual |
