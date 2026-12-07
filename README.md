# Intel NUC9 Extreme (NUC9i9QNX) · macOS Tahoe · OpenCore

![macOS](https://img.shields.io/badge/macOS-26.7.3_Tahoe-000000?logo=apple&logoColor=white)
![OpenCore](https://img.shields.io/badge/OpenCore-1.0.9-2f6db5)
![SMBIOS](https://img.shields.io/badge/SMBIOS-MacPro7%2C1-555555)
![SIP](https://img.shields.io/badge/SIP-fully_enabled-2e8b57)
![License](https://img.shields.io/badge/license-BSD--3--Clause-lightgrey)

A working, daily-driven OpenCore EFI for the Intel NUC 9 Extreme "Ghost
Canyon" (NUC9i9QNX), running macOS Tahoe 26.7.3 with full SIP, FileVault and
over-the-air updates. The config changes from the original EFI are scripted in
[`src/NEW-EFI-src`](src/NEW-EFI-src), so you can see what was changed and why.
(Not scripted: the kext and OpenCore binary updates, removing the disabled
AppleALC and AMFIPass, and blanking the SMBIOS.)

> [!IMPORTANT]
> The SMBIOS fields in `config.plist` are placeholders (`XXXXXXXXXXXX`, zero
> UUID, zero ROM). You **must** generate your own before booting. See
> [Install](#install).

## Contents

- [Hardware](#hardware)
- [What works](#what-works)
- [What doesn't work](#what-doesnt-work)
- [Highlights](#highlights)
- [Benchmarks](#benchmarks)
- [Install](#install)
- [Updating macOS](#updating-macos)
- [Troubleshooting](#troubleshooting)
- [Repository layout](#repository-layout)
- [Credits](#credits)
- [Disclaimer](#disclaimer)

## Hardware

| Component | Model |
|---|---|
| Kit | Intel NUC 9 Extreme, NUC9i9QNX |
| CPU | Intel Core i9-9980HK (Coffee Lake-H, 8 cores / 16 threads) |
| iGPU | Intel UHD Graphics 630 (`AAPL,ig-platform-id` `0x3E9B0007`) |
| RAM | 64 GB DDR4-3200 |
| SSD | Crucial P3 Plus NVMe (CT1000P3PSSD8) |
| Ethernet | Intel I219-LM (IntelMausiEthernet) and Intel I210 (AppleIGB) |
| Wi-Fi / Bluetooth | Intel Wi-Fi 6 AX200 |
| Audio codec | Realtek ALC256 |
| Thunderbolt | Intel Titan Ridge, Thunderbolt 3 |
| BIOS | QXCFL579.0077 |
| dGPU | None |

## What works

- **Wi-Fi and AirDrop** on the AX200, with [ForbiddenItlwm](https://github.com/retropineaple/ForbiddenItlwm) 0.7.0-beta.1. No root patches, so the system volume stays sealed.
- **Bluetooth** (IntelBluetoothFirmware + BlueToolFixup, with BTLEAdvFixup and `-btleadv` for the AirDrop/BLE fixes), plus IntelBtReset.efi so it comes back after every restart.
- **Both Ethernet ports**: I219-LM and I210.
- **USB**: a 14-port map in `UTBMap.kext` (8 USB 2 + 6 USB 3 on the PCH controller), inside the 15-port limit.
- **iGPU over HDMI**, with Metal acceleration. The dynamic VRAM cap is raised to 4095 MB (`framebuffer-unifiedmem`).
- **Thunderbolt 3** ACPI for the Titan Ridge controller, from the NUC9 TB3 SSDT.
- **Fan and temperature readout** through SMCSuperIO's NUC9 embedded-controller profile (`ec-device` = `Intel_EC_V9`).
- **Full SIP** (`csr-active-config` = `00000000`) and **FileVault**.
- **OTA updates** through Software Update, with a sealed system volume. RestrictEvents `revpatch=sbvmm,pci` is set for this. On this machine 26.7 → 26.7.1 → 26.7.3 installed over the air with an earlier revision of this EFI; this exact EFI has not been through a macOS update yet.
- **NVMe power management** with NVMeFix.
- System Information > PCI names the 11 onboard PCI devices.

## What doesn't work

| Feature | Status |
|---|---|
| **Analog audio** (headphone jack, speakers) | Tahoe ships no AppleHDA, so there is no driver for the ALC256. |
| **HDMI audio** | Tahoe's AppleGFXHDA probes the controller and then gives up: the HDA controller runs in SST/DSP mode (class code `0x040380`). Use USB or Bluetooth audio. |
| **DRM streaming** | Expected to be limited, not tested here: MacPro7,1 counts as a Mac without an iGPU, so Safari's hardware DRM has no supported GPU on an iGPU-only build ([WhateverGreen DRM chart](https://github.com/acidanthera/WhateverGreen/blob/master/Manual/FAQ.Chart.md)). |
| **Sleep** | The machine falls into a DarkWake loop. This is still being investigated. For now, turn off system sleep: `sudo pmset -a sleep 0`. |

## Highlights

### APFS boot trim: a 25-second stall removed

On every boot, APFS trimmed all free space on the DRAM-less P3 Plus: 641,976
extents, about 25 seconds of stall. `Kernel > Quirks > SetApfsTrimTimeout = 0`
skips that boot-time trim. According to the OpenCore documentation, the quirk
only affects the boot phase, when the startup volume is mounted; trim in normal
macOS use is unaffected ([`build_stage6.py`](src/NEW-EFI-src/build_stage6.py)).

### TurboRatioLimit.efi: a small OpenCore driver

The NUC9 BIOS write-protects its turbo ratio options. This driver
([source](src/turbo/src), BSD-3-Clause) runs before macOS and:

- writes `MSR_TURBO_RATIO_LIMIT` (0x1AD) on all 16 logical CPUs. The table is `50,50,50,50,46,45,44,42`; it raises only the 2-, 3- and 4-core bins;
- can turn off Energy Efficient Turbo and C1E (`MSR_POWER_CTL`, 0x1FC);
- can pin the ring ratio at its maximum (0x620);
- runs every MSR access under a temporary #GP handler, so a rejected write is reported instead of hanging the boot;
- reads back every write, restores the old value on a mismatch, and publishes the result in the volatile NVRAM variable `TurboRatioLimitStatus`.

Honest result: it applies on 16 of 16 CPUs, but gives no measurable gain in
macOS. The VR current limits (ICCMax) cut in first, and macOS rarely keeps four
or fewer cores awake. It is included as a reference for MSR work in OpenCore.
**Its ratio table is for the i9-9980HK. On any other CPU, set its `Enabled` to
`false` in `UEFI > Drivers` before booting.**

### IntelBtReset.efi: Bluetooth that survives a restart

The AX200 keeps its Bluetooth firmware from the last session, on this NUC9
even through a full Shut Down (the board keeps USB standby power). Sometimes
the controller then stops answering, bluetoothd gives up ("Third Party USB
Bluetooth dongle failed initialization"), latches
`bluetoothExternalDongleFailed`, and Bluetooth stays off until the next lucky
boot. Restarting bluetoothd or clearing NVRAM in macOS doesn't help.

This driver ([source and README](src/btreset), BSD-3-Clause) runs before macOS:

- it asks `8087:0029` for its Intel Read Version over USB. A controller left
  scanning floods LE advertising reports first, so it reads up to 64 packets;
- if the controller is in operational firmware (`fw 0x23`), silent, or
  scanning, it sends the Intel Reset (`0xFC01`, the parameters of Linux
  `btintel_reset_to_bootloader`). The controller re-enumerates in its
  bootloader (`fw 0x06`), and IntelBluetoothFirmware loads it fresh, exactly
  as after a true power-off;
- every USB transfer has a timeout, it resets at most once per boot, and it
  publishes what it saw and did in the volatile NVRAM variable
  `IntelBtResetStatus`. The `probe` argument only reports.

Measured on the first boot in reset mode:
`hw 37/14 fw 0x23, reset sent - Success; after reset: hw 37/14 fw 0x06, ok`.

### SSDT-GPRW: blocks one wake source, not all of them

On this board every PCIe root port's `_PRW` goes through one DSDT method,
`GPRW`. [`SSDT-GPRW`](src/ssdt/SSDT-GPRW.dsl) plus a `GPRW` → `XPRW` rename
returns a no-wake answer for **GPE 0x69 (PCIe PME) only**, and only under
macOS. GPE 0x6D (XHCI, LAN, HDA) is untouched, so a USB keyboard or mouse still
wakes the machine. The common GPRW patches block both.

### MAT-style Booter quirks

The firmware publishes a UEFI Memory Attributes Table, so the EFI uses the
memory-protection quirks meant for it: `RebuildAppleMemoryMap = true`,
`SyncRuntimePermissions = true`, `EnableWriteUnprotector = false`. A debug
boot logged "All slides are usable", so `ProvideCustomSlide` is off too
([`build_config.py`](src/NEW-EFI-src/build_config.py),
[`build_stage2.py`](src/NEW-EFI-src/build_stage2.py)).

### BIOS tuning through iSetupCfg

Some settings were applied with Intel's iSetupCfg tool from a script built by
[`make_tuned.py`](src/bios/isetupcfg/make_tuned.py):

| Setting | Value |
|---|---|
| Package Power Limit 1 (sustained) | 95 W |
| Package Power Limit 2 (burst) | 107 W |
| Fan Control Mode | Custom: fans never stop, ramp from 40 °C at 40 % duty, +6 %/°C, so 100 % at 50 °C |
| SATA controller | Disabled (no SATA drives; macOS otherwise probes six empty ports) |
| Network Boot | Disabled |

iSetupCfg and the BIOS dumps are **not** included. The script only edits an
export you make from your own machine. Writing BIOS variables can brick a
board, so only do this if you understand iSetupCfg.

### Measured performance

| Test | Result |
|---|---|
| All-core clock under sustained load (Linux, turbostat) | 4.0 to 4.15 GHz at about 95 W; thermally limited at 100 °C |
| Single-core boost | up to 5.0 GHz |
| 7-Zip benchmark (Linux live USB), all threads | 66,164 |
| 7-Zip benchmark (Linux live USB), one thread | 7,576 |

## Benchmarks

Geekbench 7.1.0 on macOS 26.7.3 (25G342), SMBIOS MacPro7,1.

| Test | Score | Details |
|---|---:|---|
| CPU, single-core | 1624 | [geekbench-cpu.md](docs/benchmarks/geekbench-cpu.md) · [result](https://browser.geekbench.com/v7/cpu/1044475) |
| CPU, multi-core | 6952 | [geekbench-cpu.md](docs/benchmarks/geekbench-cpu.md) · [result](https://browser.geekbench.com/v7/cpu/1044475) |
| GPU, Metal (Intel UHD Graphics 630) | 5197 | [geekbench-gpu.md](docs/benchmarks/geekbench-gpu.md) · [result](https://browser.geekbench.com/v7/gpu/478489) |

## Install

### 1. Generate your own SMBIOS

1. Run [GenSMBIOS](https://github.com/corpnewt/GenSMBIOS) (it uses
   macserial) and generate one **MacPro7,1** entry.
2. In `EFI/OC/config.plist` > `PlatformInfo` > `Generic`, set:
   - `SystemSerialNumber`: the serial;
   - `MLB`: the board serial;
   - `SystemUUID`: the SmUUID.
3. Set `ROM` to the MAC address of your built-in I219-LM, as 6 bytes
   (in macOS: `networksetup -listallhardwareports`, take the I219-LM port's
   address; it is usually en0). Drop the colons:
   the plist value is the 12 hex digits as `<data>`.
4. Check the serial at [checkcoverage.apple.com](https://checkcoverage.apple.com).
   You want "unable to check coverage". A valid serial belongs to a real Mac;
   generate another.

Never publish your filled-in `config.plist`.

### 2. BIOS settings

Press F2 at power-on. Check these:

- Secure Boot off, Fast Boot off, legacy/CSM boot off.
- Intel SGX disabled, Intel Platform Trust Technology off.
- VT-x on. VT-d can stay as it is: `DisableIoMapper` covers both states.
- Network Boot disabled.
- Turbo Boost and Hyper-Threading enabled. **Never** set Intel Dynamic Power
  Technology to Off; that disables SpeedStep and Turbo.
- Never downgrade the BIOS below 0059. According to ASUS's FAQ it is blocked
  after the ME update, and it risks bricking the board.

There is no CFG Lock option on this BIOS. `AppleXcpmCfgLock` handles it.

### 3. Adjust what is specific to this machine

- **IntelBtReset.efi** only acts on USB `8087:0029` (AX200). With any other
  Bluetooth card it does nothing; you can remove it.
- **TurboRatioLimit.efi** is enabled with `ratios=50,50,50,50,46,45,44,42 eet=0 c1e=0 ring=pin`.
  The ratio table is for the i9-9980HK. On any other CPU, set its entry in
  `UEFI > Drivers` to `Enabled = false`. It gives no measurable gain in macOS
  (see [Highlights](#turboratiolimitefi-a-small-opencore-driver)), so disabling
  it costs nothing.
- The `model` names under `DeviceProperties` (Crucial P3 Plus, AX200, and so
  on) are cosmetic. Edit them if your hardware differs.
- `framebuffer-unifiedmem` (4095 MB iGPU memory cap) was chosen for this 64 GB
  machine. Remove it if you have little RAM.

### 4. Test from a USB stick first

1. Format a USB stick as FAT32 (MBR or GPT) and copy this repository's `EFI`
   folder to its root.
2. Boot it from the NUC boot menu (F10).
3. Only when it boots reliably, mount your internal EFI partition, back up its
   current `EFI` folder, and copy this one in.

This EFI is tuned for an installed system:

- The picker is hidden, with a 0-second timeout.
- `ScanPolicy` (`0x010F0103`) only shows APFS volumes on SATA, NVMe and PCI
  disks. **macOS installed on a USB disk does not appear**; add `0x00200000`
  (USB) to `ScanPolicy` if you need it. Booting this EFI *from* a USB stick to
  start macOS on the internal NVMe works.
- No HFS+ driver.

To **install** macOS from a `createinstallmedia` stick, use a copy of the EFI
with `ShowPicker = true`, `ScanPolicy = 0`, and `HfsPlus.efi` (from
[OcBinaryData](https://github.com/acidanthera/OcBinaryData/tree/master/Drivers))
added to `Drivers` and to `UEFI > Drivers`. Follow the
[Dortania install guide](https://dortania.github.io/OpenCore-Install-Guide/)
for the installer itself.

## Updating macOS

Before every macOS update:

1. Remove `-btleadv` from `NVRAM > Add > 7C436110-AB2A-4BBB-A880-FE41995C9F82 >
   boot-args` and reboot once without it.
2. Check that the ForbiddenItlwm / BTLEAdvFixup release supports the new macOS
   build. Both are beta.
3. Install the update through Software Update.
4. Put `-btleadv` back and reboot.

Updating OpenCore and the acidanthera kexts before a major macOS update is
also a good habit. Keep the USB stick EFI ready as a fallback.

## Troubleshooting

| Problem | Fix |
|---|---|
| Bluetooth fails after a restart | Fixed by [IntelBtReset.efi](#intelbtresetefi-bluetooth-that-survives-a-restart). Check `nvram CA17EF25-B22C-4577-B035-795382244719:IntelBtResetStatus`: it should end in `fw 0x06, ok`. |
| I need the boot picker (Recovery, another disk, Reset NVRAM) | Hold **Option** (Alt) at power-on. In the picker, press **Space** to show Recovery and the tools. |
| Verbose boot for debugging | In the picker, select the macOS entry and press **Cmd+V**. |
| Wi-Fi missing after an update | The new build is probably not supported yet. Check the ForbiddenItlwm releases. |
| It won't boot after an EFI change | Boot the USB stick (F10), mount the internal EFI and restore your backup. |

## Repository layout

```
EFI/                      the EFI, ready to copy (fill in your SMBIOS first)
├── BOOT/BOOTx64.efi
└── OC/
    ├── ACPI/             9 SSDTs
    ├── Drivers/          OpenRuntime, IntelBtReset, ResetNvramEntry, apfs_aligned, TurboRatioLimit
    ├── Kexts/            15 kexts
    ├── OpenCore.efi
    └── config.plist
src/
├── NEW-EFI-src/          build_config.py and build_stage1–10.py: every change, with the reason
├── ssdt/                 decompiled .dsl for every SSDT in EFI/OC/ACPI
├── turbo/src/            TurboRatioLimit driver source, host test and README
├── btreset/              IntelBtReset driver source, host test, macOS probe tool and README
├── bios/                 decode_setup.py (decode a dumped Setup variable) and isetupcfg/make_tuned.py
└── collect-nuc9.sh       hardware data collector for an Ubuntu live USB
docs/benchmarks/          Geekbench CPU and GPU results (.md summary, sanitized saved page)
THIRD_PARTY.md            every bundled binary: version, license, source
LICENSES/                 upstream license texts for the bundled components
LICENSE                   BSD-3-Clause, for this repository's own work
```

The build scripts edit a `config.plist` in place, one stage at a time. Run
them with `python3 -I <script> <EFI dir>`. They are written for this machine
(some contain absolute paths), so read them as documentation rather than run
them on your own EFI.

`collect-nuc9.sh` writes an **unfiltered** report that contains serial
numbers, UUIDs and MAC addresses. Don't post its output publicly.

## Credits

- [Acidanthera](https://github.com/acidanthera): OpenCore, Lilu, WhateverGreen, VirtualSMC, RestrictEvents, NVMeFix, BlueToolFixup.
- [OpenIntelWireless](https://github.com/OpenIntelWireless): itlwm and IntelBluetoothFirmware.
- [retropineaple/ForbiddenItlwm](https://github.com/retropineaple/ForbiddenItlwm): Tahoe Wi-Fi, AirDrop and BTLEAdvFixup.
- [daliansky/Intel-NUC9-Hackintosh](https://github.com/daliansky/Intel-NUC9-Hackintosh): the NUC9 Thunderbolt 3 SSDT (by HackinDROM) and NUC9 groundwork.
- [Dortania](https://dortania.github.io/): install and post-install guides, nightly OpenCore builds, OpenCore Legacy Patcher.
- Mieze (IntelMausiEthernet), donatengit (AppleIGB), Dhinak G (USBToolBox), CorpNewt (SSDTTime, GenSMBIOS).

## Disclaimer

This is a personal project, shared as-is with no warranty. It is built for
one specific machine: the NUC9i9QNX with BIOS QXCFL579.0077. Other NUC9
models (i7-9750H, i5-9300H) or BIOS versions may need changes. You are
responsible for your hardware, your data and for complying with Apple's
macOS license. Back up before you change your EFI or BIOS. Not affiliated
with Apple, Intel or ASUS.
