# Naming convention

AutoHCK identifies things by name in several places — the `-p` argument, image
filenames, kit files. This page explains how those names are built and what each
part means, so you can tell which platform you actually want before spending an
hour installing it.

## Platforms

A platform is the combination of a Windows release, an architecture, a firmware
mode and a set of VM features. Platforms are defined one file each in
`lib/engines/hcktest/platforms/<platform>.json`, and the filename stem is exactly
the string you pass to `-p`.

To list what your checkout supports:

```bash
ls lib/engines/hcktest/platforms/ | sed 's/\.json$//'
```

### Name grammar

```
Win<release><arch>[_<variant>]...
```

| Part | Meaning | Examples |
|---|---|---|
| `Win` | Prefix for QEMU/KVM platforms | — |
| `Phy` | Prefix for **physical** machines (uses the `physhck` setup manager, not QEMU) | `PhyWin2016`, `PhyWin2019` |
| `<release>` | Windows release. Server releases are years; client releases are version numbers | `2016`, `2019`, `2022`, `2025`, `10_22H2`, `11_24H2`, `11_25H2` |
| `<arch>` | Architecture | `x64`, `x86` |
| `<variant>` | Zero or more feature suffixes, see below | `_gui`, `_vsm`, `_bios` |

`next` in place of a release (`Win11nextx64`, `Win2025nextx64`) means a
pre-release / insider build.

### Variant suffixes

This is the part that matters most in practice, because **some suffixes need their
own gold images and some do not**. Installing `Win2022x64` gives you nothing
toward `Win2022x64_gui`; but installing `Win11_24H2x64` also covers
`Win11_24H2x64_vsm`, which reuses the same images.

Note that not every base/suffix combination exists — there is a
`Win2022x64_gui_vsm` but no `Win2022x64_vsm`. Check the table below for what
your checkout actually ships.

| Suffix | Meaning | What it changes | Needs its own images? |
|---|---|---|---|
| `_gui` | Desktop Experience edition instead of Server Core | `client_iso` → `<base>-gui`; client images → `…-gui.qcow2` | **Yes** — clients |
| `_bios` | Legacy BIOS/MBR boot instead of the default UEFI | **Two different forms — see below** | **Depends** |
| `_viommu` | Virtual IOMMU enabled on clients | `clients_options.viommu_state` and `enlightenments_state` → `true`; client images → `…-viommu.qcow2` | **Yes** — clients |
| `_vsm` | Virtual Secure Mode / VBS | adds `enlightenments_state`, `clients_options.vsm_state`, `clients_options.secure_boot`; also turns on `tpm_state` where the base platform lacks it | No — reuses base images |
| `_svvp` | Server Virtualization Validation Program layout | client roles change from `dut`/`support` to `sut`/`master` | No — reuses base images |

#### `_bios` is not uniform

The five `_bios` platforms split into two groups that behave differently. Check
which kind you have before assuming an install is reusable:

| Platforms | How BIOS is set | Studio firmware | Images |
|---|---|---|---|
| `Win2016x64_bios`, `Win2019x64_bios`, `Win2022x64_bios` | **top-level** `"fw_type": "bios"` — whole setup | BIOS | **Separate** — studio *and* clients get `…-bios.qcow2`. Also drops `tpm_state` |
| `Win10_2004x86_bios`, `Win10_22H2x86_bios` | `"clients_options": {"fw_type": "bios"}` — **clients only** | stays UEFI | **Shared** with the base platform — no `-bios` suffix anywhere. Also set `"client_arch": "x86"` |

So `Win2022x64_bios` is a completely separate installation from `Win2022x64`,
while `Win10_22H2x86_bios` reuses whatever `Win10_22H2x86` images you already
have.

Suffixes combine, and the order is fixed by the filename —
image/edition suffixes first, then feature suffixes:

```
Win2022x64_gui_vsm            GUI edition, VSM enabled
Win2022x64_gui_svvp           GUI edition, SVVP roles
Win11_25H2x64_viommu_vsm      vIOMMU and VSM
```

Notes:

- **UEFI is the default.** `fw_type` defaults to `uefi` in
  `lib/setupmanagers/qemuhck/qemu_machine.json`. Only the `_bios` platforms
  override it — either setup-wide via top-level `fw_type`, or for clients only
  via `clients_options.fw_type`. UEFI media needs the no-prompt boot patch
  described in [Image Installation](Image-Installation.md).
- `_vsm` platforms are what `--enable-vbs` requires; the flag needs a
  hypervisor providing VSM CPU features, SMM and a TPM TIS device.
- For the x64 server `_bios` platforms, which also swap the **studio** image, a
  BIOS platform is a fully separate installation from its UEFI sibling. The two
  x86 `_bios` platforms are not — see above.

### All platforms

The 46 platforms shipped in `lib/engines/hcktest/platforms/`. Regenerate
this list for your checkout with:

```bash
ls lib/engines/hcktest/platforms/ | sed 's/\.json$//'
```

| Platform (`-p`) | Kit | Client ISO | Studio image | Firmware | TPM | Arch |
|---|---|---|---|---|---|---|
| `PhyWin2016` | HLK1607 | `—` | `—` | uefi | — | x64 |
| `PhyWin2019` | HLK1809server | `—` | `—` | uefi | — | x64 |
| `Win10_2004x64` | HLK2004 | `Win10_2004x64` | `HLK2004.qcow2` | uefi | — | x64 |
| `Win10_2004x64_vsm` | HLK2004 | `Win10_2004x64` | `HLK2004.qcow2` | uefi | yes | x64 |
| `Win10_2004x86_bios` | HLK2004 | `Win10_2004x86` | `HLK2004.qcow2` | bios (clients) | — | x86 |
| `Win10_22H2x64` | HLK2004 | `Win10_22H2x64` | `HLK2004.qcow2` | uefi | — | x64 |
| `Win10_22H2x64_vsm` | HLK2004 | `Win10_22H2x64` | `HLK2004.qcow2` | uefi | yes | x64 |
| `Win10_22H2x86_bios` | HLK2004 | `Win10_22H2x86` | `HLK2004.qcow2` | bios (clients) | — | x86 |
| `Win11_22H2x64_viommu` | HLK11_22H2 | `Win11_22H2x64` | `HLK11_22H2.qcow2` | uefi | yes | x64 |
| `Win11_22H2x64_viommu_vsm` | HLK11_22H2 | `Win11_22H2x64` | `HLK11_22H2.qcow2` | uefi | yes | x64 |
| `Win11_23H2x64_viommu` | HLK11_23H2 | `Win11_23H2x64` | `HLK11_23H2.qcow2` | uefi | yes | x64 |
| `Win11_23H2x64_viommu_vsm` | HLK11_23H2 | `Win11_23H2x64` | `HLK11_23H2.qcow2` | uefi | yes | x64 |
| `Win11_24H2x64` | HLK11_24H2 | `Win11_24H2x64` | `HLK11_24H2.qcow2` | uefi | yes | x64 |
| `Win11_24H2x64_viommu` | HLK11_24H2 | `Win11_24H2x64` | `HLK11_24H2.qcow2` | uefi | yes | x64 |
| `Win11_24H2x64_viommu_vsm` | HLK11_24H2 | `Win11_24H2x64` | `HLK11_24H2.qcow2` | uefi | yes | x64 |
| `Win11_24H2x64_vsm` | HLK11_24H2 | `Win11_24H2x64` | `HLK11_24H2.qcow2` | uefi | yes | x64 |
| `Win11_25H2x64` | HLK11_25H2 | `Win11_25H2x64` | `HLK11_25H2.qcow2` | uefi | yes | x64 |
| `Win11_25H2x64_viommu` | HLK11_25H2 | `Win11_25H2x64` | `HLK11_25H2.qcow2` | uefi | yes | x64 |
| `Win11_25H2x64_viommu_vsm` | HLK11_25H2 | `Win11_25H2x64` | `HLK11_25H2.qcow2` | uefi | yes | x64 |
| `Win11_25H2x64_vsm` | HLK11_25H2 | `Win11_25H2x64` | `HLK11_25H2.qcow2` | uefi | yes | x64 |
| `Win11_26H2x64` | **(none)** | `Win11_26H2x64` | `HLK11_26H2.qcow2` | uefi | yes | x64 |
| `Win11_26H2x64_viommu` | **(none)** | `Win11_26H2x64` | `HLK11_26H2.qcow2` | uefi | yes | x64 |
| `Win11_26H2x64_viommu_vsm` | **(none)** | `Win11_26H2x64` | `HLK11_26H2.qcow2` | uefi | yes | x64 |
| `Win11_26H2x64_vsm` | **(none)** | `Win11_26H2x64` | `HLK11_26H2.qcow2` | uefi | yes | x64 |
| `Win11nextx64_viommu` | HLK11_next | `Win11nextx64` | `HLK11_next.qcow2` | uefi | yes | x64 |
| `Win2016x64` | HLK1607 | `Win2016x64` | `HLK1607.qcow2` | uefi | — | x64 |
| `Win2016x64_bios` | HLK1607 | `Win2016x64` | `HLK1607-bios.qcow2` | bios | — | x64 |
| `Win2016x64_gui` | HLK1607 | `Win2016x64-gui` | `HLK1607.qcow2` | uefi | — | x64 |
| `Win2016x64_gui_vsm` | HLK1607 | `Win2016x64-gui` | `HLK1607.qcow2` | uefi | yes | x64 |
| `Win2019x64` | HLK1809server | `Win2019x64` | `HLK1809.qcow2` | uefi | — | x64 |
| `Win2019x64_bios` | HLK1809server | `Win2019x64` | `HLK1809-bios.qcow2` | bios | — | x64 |
| `Win2019x64_gui` | HLK1809server | `Win2019x64-gui` | `HLK1809.qcow2` | uefi | — | x64 |
| `Win2019x64_gui_svvp` | HLK1809server | `Win2019x64-gui` | `HLK1809.qcow2` | uefi | — | x64 |
| `Win2019x64_gui_vsm` | HLK1809server | `Win2019x64-gui` | `HLK1809.qcow2` | uefi | yes | x64 |
| `Win2022x64` | HLK2022 | `Win2022x64` | `HLK2022.qcow2` | uefi | yes | x64 |
| `Win2022x64_bios` | HLK2022 | `Win2022x64` | `HLK2022-bios.qcow2` | bios | — | x64 |
| `Win2022x64_gui` | HLK2022 | `Win2022x64-gui` | `HLK2022.qcow2` | uefi | yes | x64 |
| `Win2022x64_gui_svvp` | HLK2022 | `Win2022x64-gui` | `HLK2022.qcow2` | uefi | yes | x64 |
| `Win2022x64_gui_vsm` | HLK2022 | `Win2022x64-gui` | `HLK2022.qcow2` | uefi | yes | x64 |
| `Win2022x64_viommu` | HLK2022 | `Win2022x64` | `HLK2022.qcow2` | uefi | yes | x64 |
| `Win2025nextx64_viommu` | HLK2025_next | `Win2025nextx64` | `HLK2025_next.qcow2` | uefi | yes | x64 |
| `Win2025x64` | HLK2025 | `Win2025x64` | `HLK2025.qcow2` | uefi | yes | x64 |
| `Win2025x64_gui` | HLK2025 | `Win2025x64-gui` | `HLK2025.qcow2` | uefi | yes | x64 |
| `Win2025x64_gui_svvp` | HLK2025 | `Win2025x64-gui` | `HLK2025.qcow2` | uefi | yes | x64 |
| `Win2025x64_gui_vsm` | HLK2025 | `Win2025x64-gui` | `HLK2025.qcow2` | uefi | yes | x64 |
| `Win2025x64_viommu` | HLK2025 | `Win2025x64` | `HLK2025.qcow2` | uefi | yes | x64 |

Platforms with `setupmanager: physhck` (`PhyWin2016`, `PhyWin2019`) drive
**physical** machines and have no studio image or client ISO entry.

> **The four `Win11_26H2x64*` platforms are incomplete.** Their `kit` field is
> an empty string and they reference a studio image `HLK11_26H2.qcow2` for a kit
> that does not exist — there is no `lib/engines/hckinstall/kits/HLK11_26H2.json`.
> They cannot be installed as shipped.

### Reading a platform file

Everything above is visible in the JSON. For `Win2022x64`:

```json
{
  "name": "Win2022x64",
  "client_iso": "Win2022x64",
  "kit": "HLK2022",
  "setupmanager": "qemuhck",
  "tpm_state": true,
  "st_image": "HLK2022.qcow2",
  "clients": {
    "c1": { "name": "CL1", "role": "dut",     "image": "HLK2022-C1-Win2022x64.qcow2", ... },
    "c2": { "name": "CL2", "role": "support", "image": "HLK2022-C2-Win2022x64.qcow2", ... }
  }
}
```

| Field | Meaning |
|---|---|
| `kit` | Which HLK/HCK kit to install — must match a filename in `lib/engines/hckinstall/kits/` |
| `client_iso` | Which `iso.json` entry supplies the **client** Windows media |
| `st_image` | Studio gold image filename |
| `clients.*.image` | Client gold image filenames |
| `clients.*.role` | `dut` (device under test) / `support`, or `sut` / `master` for SVVP |
| `setupmanager` | `qemuhck` (virtual) or `physhck` (physical) |
| `tpm_state` | Attach an emulated TPM (requires `swtpm` on the host) |
| `fw_type` | `uefi` (default) or `bios`. Applies to the whole setup, studio included |
| `client_arch` | Client architecture; defaults to `x64`. Set to `x86` on the two 32-bit platforms |
| `clients_options` | Per-client overrides applied to every client — e.g. `fw_type`, `vsm_state`, `secure_boot`, `viommu_state`, `enlightenments_state`. Note that settings here affect **clients only**, leaving the studio on the defaults |
| `clients.*.cpus` / `memory_gb` | Client sizing — 4 vCPU and 8 GB by default (4 GB on the x86 platforms) |

### Image filenames

Gold image names usually follow this shape:

```
studio    <kit>.qcow2                         HLK2022.qcow2
client 1  <kit>-C1-<client_iso>.qcow2         HLK2022-C1-Win2022x64.qcow2
client 2  <kit>-C2-<client_iso>.qcow2         HLK2022-C2-Win2022x64.qcow2
```

Because the studio is named after the **kit**, every platform sharing that kit
shares one studio image. Per-run overlays append `-snapshot`:
`HLK2022-C1-Win2022x64-snapshot.qcow2`. See
[Gold images and overlays](Gold-Images.md).

> **Do not derive the names — read them.** `st_image` is not always
> `<kit>.qcow2`. Every `Win2019x64*` platform uses kit **`HLK1809server`** but a
> studio image named **`HLK1809.qcow2`**, so the two names do not match. The
> `physhck` platforms have no `st_image` at all. Always take the actual values
> from `st_image` and `clients.*.image` in the platform file rather than
> constructing them yourself.

## HLK/HCK Kits

A kit is the Microsoft test framework installed on the studio and clients. Kits
are defined one file each in `lib/engines/hckinstall/kits/<kit>.json`, and the
`kit` field of a platform file must match the filename stem.

```bash
ls lib/engines/hckinstall/kits/ | sed 's/\.json$//'
```

### Kit name grammar

| Form | Meaning | Examples |
|---|---|---|
| `HCK` | The original Windows **H**ardware **C**ertification **K**it (Windows 8 era) | `HCK` |
| `HLK<release>` | **H**ardware **L**ab **K**it for a Windows release | `HLK1607`, `HLK2022`, `HLK2025` |
| `HLK11_<ver>` | HLK for a Windows **11** release | `HLK11_22H2`, `HLK11_24H2`, `HLK11_25H2` |
| `…server` | Server-specific variant of a client kit | `HLK1809server` |
| `…_next` | Pre-release / insider kit | `HLK11_next`, `HLK2025_next` |

A kit generally certifies **its own release and earlier** ones, which is why a
single kit file serves several platforms.

### Kit file fields

```json
{
  "name": "HLK2022",
  "download_url": "https://go.microsoft.com/fwlink/?linkid=2320003",
  "sha256": "fe6418b76a94b1103a69b5fdd7549871b467c35e00be646677cd0de841609170",
  "studio_platform": "Win2019x64",
  "extra_software": ["FOD_2022", "Test-NETHLK", "winfsp", "NDIS_Driver_Fix", "autoit"]
}
```

| Field | Meaning |
|---|---|
| `name` | Kit identifier, same as the filename stem |
| `download_url` | Where the kit installer is fetched from |
| `sha256` | Expected installer checksum |
| `studio_platform` | Which platform's Windows media builds the **studio** VM |
| `extra_software` | Packages installed on the studio during `install` — see [Image Installation](Image-Installation.md) |

### The studio runs a different Windows release than the clients

This surprises nearly everyone, so it is worth stating plainly: `studio_platform`
is frequently **not** the platform you passed to `-p`.

Installing `-p Win2022x64` uses kit `HLK2022`, whose `studio_platform` is
**`Win2019x64`**. So the studio VM is built from **Windows Server 2019** media
while the clients are built from **Windows Server 2022** media — and you need an
`iso.json` entry, and an actual ISO, for **both**.

Before installing a platform, resolve the chain:

```
platform JSON  →  kit  →  kits/<kit>.json  →  studio_platform  →  iso.json entry
platform JSON  →  client_iso                                   →  iso.json entry
```

Full mapping as shipped:

| Kit | Studio platform |
|---|---|
| `HCK` | `Win2012R2x64` — **no platform file ships for this**, see note below |
| `HLK1507`, `HLK1511`, `HLK1607`, `HLK1703`, `HLK1709`, `HLK1803`, `HLK1903`, `HLK1909`, `HLK20H2` | `Win2016x64` |
| `HLK1809`, `HLK1809server`, `HLK2022` | `Win2019x64` |
| `HLK2004`, `HLK11_22H2`, `HLK11_23H2`, `HLK11_24H2`, `HLK11_25H2`, `HLK11_next`, `HLK2025` | `Win2022x64` |
| `HLK2025_next` | `Win2025x64` |

Because the studio image is shared per kit, installing any `HLK2022` platform
builds one studio image from Server 2019 media, and later `HLK2022` platforms
reuse it.

> **Not every kit is usable.** 21 kit files ship, but far fewer are reachable
> from a working platform:
>
> - The `HCK` kit names `Win2012R2x64` as its `studio_platform`, and **no
>   `Win2012R2x64.json` exists** in `lib/engines/hcktest/platforms/`.
> - Conversely, the four `Win11_26H2x64*` platforms name an **empty** kit and a
>   studio image `HLK11_26H2.qcow2` for which no kit file exists.
>
> Before committing to a platform, confirm both ends of the chain resolve:
>
> ```bash
> PLATFORM=Win2022x64
> KIT=$(jq -r .kit "lib/engines/hcktest/platforms/${PLATFORM}.json")
> echo "kit=${KIT}"
> test -n "$KIT" && test -f "lib/engines/hckinstall/kits/${KIT}.json" \
>   && echo "kit file OK" || echo "KIT MISSING — platform not installable"
> jq -r .studio_platform "lib/engines/hckinstall/kits/${KIT}.json"
> ```
