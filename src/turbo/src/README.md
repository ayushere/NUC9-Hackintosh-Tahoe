# TurboRatioLimit

An OpenCore driver that programs the per-core-count turbo ratio limits
(`MSR_TURBO_RATIO_LIMIT`, 0x1AD) on every boot, before macOS starts. It was
written for an Intel NUC9 (i9-9980HK), where the BIOS option for these
ratios is write-protected.

Default table, for 1 to 8 active cores: `50,50,50,50,46,45,44,42`.
Stock on the i9-9980HK is `50,49,48,47,46,45,44,42`. The default raises only
the 2-, 3- and 4-core limits. Don't raise the 5- to 8-core values: on the
NUC9, VR current limits (ICCMax, VR_TDC at about 95 W) cut in first, so
higher values only add heat.

## Optional extras

All are off unless their key is in `Arguments`. Arguments are separated by
**spaces**, not commas, because OpenCore splits load options on whitespace:

```
ratios=50,50,50,50,46,45,44,42 eet=0 c1e=0 ring=pin
```

| Key | MSR | Effect |
|---|---|---|
| `eet=0` | 0x1FC bit 19 set | Disable Energy Efficient Turbo |
| `c1e=0` | 0x1FC bit 1 cleared | Disable C1E |
| `epb=<1..15>` | 0x1B0 bits 3:0 | Energy/performance bias. 0 is refused, because XCPM treats it as invalid |
| `ring=<n>` | 0x620 bits 6:0 | Max ring ratio. Must be at most the current 1-core turbo ratio and at least the current min ring ratio |
| `ring=pin` | 0x620 bits 14:8 | Sets the min ring ratio to the current max, so the ring stays at max (lower latency, more idle power) |
| `ring=max` | none | Reports 0x620/0x621 only. There is no documented fused ring max on Coffee Lake, so there's nothing higher to set |

`eet` and `c1e` are one read-modify-write of 0x1FC. Each feature runs on its
own: a skipped one doesn't stop the others. Each one writes the boot CPU first
and reads it back. If the CPU didn't keep the value, it restores the old value
(and says if that failed). Only then does every other CPU, one at a time, do
its own read-modify-write and read-back. If an AP pass fails, later features
skip their AP pass and report `partial`. Without `ratios=` the default table
applies. A key that's unknown, repeated or mistyped (for example `Ratios=`)
skips everything. A `ring=<n>` cap uses the lower of the 1-core ratio before
and after the 0x1AD write.

Bit sources:

- 0x1FC bit 1 is C1E Enable. Source: Intel SDM Vol. 4 Skylake-family table, as
  copied in MdePkg `SkylakeMsr.h`.
- 0x1FC bit 19: the SDM table names it "Disable Race to Halt Optimization", and
  puts energy-efficiency disable at bit 20. Linux uses bit 19
  (`MSR_IA32_POWER_CTL_BIT_EE`, intel_pstate on model 0x9E). On this NUC9,
  Linux logged "Disabling energy efficiency optimization", and 0x1FC then read
  `0x2C005D`, so bit 19 was set.
- 0x620: bits 6:0 are the max ratio and bits 14:8 the min ratio. Sources: the
  SDM and Linux uncore-frequency.
- 0x621 bits 6:0 hold the current ring ratio. This comes from Linux
  uncore-frequency, not the SDM.
- 0x1B0 bits 3:0: SDM Vol. 3B 14.3.4, `CPUID.06H:ECX[3]`.
- None of them documents a lock bit. Only the read-back shows whether a write
  was kept.

Caveats:

- A raised `ring=<n>` may be stored but ignored by the hardware above the BIOS
  ceiling. Compare `0x621` under load to see the real ratio.
- macOS (XCPM) is reported to rewrite EPB from the board's FrequencyVectors
  after boot. The status shows only the boot-time value, so `epb=` mainly
  matters before the OS and for non-XCPM OSes.
- The status reflects the boot. macOS can change any of these registers later.
  After sleep (S3) the firmware restores its own values for all of them, but
  the status still reads `applied`.

## What it does

1. Reads `ratios=a,b,c,d,e,f,g,h` from the driver arguments. Without it, it uses
   the default table. If `ratios=` is malformed, it doesn't write 0x1AD. If any
   key is unknown or repeated (for example a typo such as `Ratios=`), it writes
   nothing.
2. Checks the CPU: GenuineIntel, family 6, and one of the Skylake-derived
   client models whose 0x1AD holds eight 1-byte ratios (model 0x4E, 0x5E,
   0x8E, 0x9E, 0xA5 or 0xA6). It skips any other CPU, including VMs that report
   another model.
3. Installs a temporary #GP (vector 13) handler through
   `EFI_CPU_ARCH_PROTOCOL.RegisterInterruptHandler`. If a `RDMSR` or `WRMSR`
   faults, the handler skips that instruction, a faulting read returns 0, and
   the fault is counted. A CPU or BIOS that rejects the write produces
   `skipped: wrmsr #GP` and the boot continues. It does not hang. If the
   handler can't be installed, the driver writes nothing.
4. Reads 0xCE, 0x194 and 0x1AD, then refuses to write unless:
   - 0xCE bit 28 (programmable turbo ratios) is set;
   - 0x194 bit 20 (overclocking lock) is clear;
   - every ratio is at least the max-efficiency ratio (0xCE bits 47:40) and
     not 0;
   - every ratio is at most the current 1-core ratio plus the OC bins (0x194
     bits 19:17). Bins = 7 means unlimited;
   - every ratio is at most the current 1-core ratio + 4, whatever the bins
     allow. This catches typos like `90`. The built-in default table may not
     exceed the current 1-core ratio at all. On the i9-9980HK (1-core 50) it
     applies, but on another CPU, such as a 6700K or 8700K, it is refused
     instead of overclocking that CPU;
   - the ratios never increase from 1 core to 8 cores.
5. Writes the boot CPU first and reads the value back (as `trl=` in the status). If the CPU kept a
   different value (clamped or ignored), it writes the old value back and
   reports `skipped`. Only if the read-back matches
   does it run the same write and read-back on every other enabled logical
   CPU, through `EFI_MP_SERVICES_PROTOCOL.StartupAllAPs` with a 1 s timeout.
   The MSR is package-scoped, so the extra writes are redundant but harmless.
6. Publishes the result in a volatile (boot-services and runtime, not
   non-volatile) variable. It never writes to flash.

   `35979BBE-25D7-4ECE-A94E-F6F889DB6534:TurboRatioLimitStatus`

   Parts are separated by `; `, one for each requested feature, for example:

   `trl=applied(0x1AD 0x2A2C2D2E2F303132->0x2A2C2D2E32323232 cpus=16/16); eet,c1e=disabled(0x1FC 0x24005F->0x2C005D cpus=16/16); ring=applied(0x620 0x82B->0x2B2B cpus=16/16); 0x621=0x8`

   | Part | Meaning |
   |---|---|
   | `<key>=applied(...)` / `disabled(...)` | done and confirmed on every CPU |
   | `<key>=already(...)` | the value was already set; every CPU confirmed it |
   | `<key>=partial(... cpus=N/M)` | the boot CPU took it, but some APs did not confirm it or the AP pass failed |
   | `<key>=skipped: <reason>` | that feature wrote nothing (`ring=skipped(0x620=0x...)` still shows the current value) |
   | `skipped: <reason>` (alone) | nothing was written at all (bad arguments, wrong CPU, no #GP hook) |

The driver prints nothing on screen and always returns `EFI_SUCCESS`. Its
`TRL:` lines appear in the OpenCore log.

## Install

Copy `TurboRatioLimit.efi` (RELEASE build) to `EFI/OC/Drivers/` and add this
entry to `config.plist` under `UEFI` > `Drivers`:

```xml
<dict>
	<key>Arguments</key>
	<string>ratios=50,50,50,50,46,45,44,42</string>
	<key>Comment</key>
	<string>Turbo ratio limits</string>
	<key>Enabled</key>
	<true/>
	<key>HideVerbose</key>
	<false/>
	<key>LoadEarly</key>
	<false/>
	<key>Path</key>
	<string>TurboRatioLimit.efi</string>
</dict>
```

Leave `Arguments` empty to use the built-in default table. No NVRAM entry is
needed. The variable is volatile, so `NVRAM` > `Add`/`Delete`, `WriteFlash`
and `LegacySchema` don't affect it. OpenRuntime's `SetVariable` filter only
blocks non-volatile writes.

Test it from a USB copy of your EFI first. If it misbehaves, you can then
fall back to the internal disk.

## Verify from macOS

```sh
nvram 35979BBE-25D7-4ECE-A94E-F6F889DB6534:TurboRatioLimitStatus
```

You should see `trl=applied(... cpus=16/16)`, plus one part for each extra you enabled. For an independent check, run a
2-4 thread load with `sudo powermetrics -s cpu_power -i 1000`. Before the
change those cores top out at 4.7-4.9 GHz; after it they should reach 5.0 GHz,
subject to power and thermal limits.

With the DEBUG build and OpenCore logging on (`Misc` > `Debug` > `Target`),
the OpenCore log shows the raw MSR values and the outcome:

```
TRL: 0xCE=0x... 0x194=0x00000000000F0000 0x1AD=0x2A2C2D2E2F303132 table=50,50,...
TRL: applied old=0x2A2C2D2E2F303132 new=0x2A2C2D2E32323232 cpus=16/16
```

## Revert

1. Set `Enabled` to `false` on the entry, or remove the entry and the file.
2. Shut down fully and power on again. Don't just restart: a full power cycle
   guarantees the CPU and BIOS restore the stock 0x1AD value.

If the machine won't boot, start from the USB EFI or another OpenCore copy.
Then mount the internal EFI partition and disable the entry.

## Build

From `OpenCorePkg/UDK`, with the module listed in `OpenCorePkg.dsc`
`[Components]`:

```sh
source edksetup.sh
build -a X64 -b RELEASE -t XCODE5 -p OpenCorePkg/OpenCorePkg.dsc \
  -m OpenCorePkg/Platform/TurboRatioLimit/TurboRatioLimit.inf
```

The parsing and validation logic lives in `TurboRatioTable.c`, with no
hardware access. The host test runs it against the live NUC9 MSR values:

```sh
Platform/TurboRatioLimit/Test/run.sh
```

## Limits

- The driver runs once per boot. After sleep (S3) the firmware restores its
  own CPU state, so 0x1AD most likely returns to stock. The status variable
  still says `applied`, because it describes the boot. Check frequencies after
  waking. Surviving sleep would need a macOS-side component.

- On a warm restart the BIOS may not reset 0x1AD. The OC-bins ceiling is
  computed from the current 1-core ratio, so it may already be the
  programmed one. With bins = 7 (unlimited, as on the NUC9) this makes no
  difference.
- The #GP handler covers the boot CPU. APs are covered only when the firmware
  gives them the boot CPU's interrupt handler table, as EDK2's MpInitLib
  does. APs are written only after the boot CPU write succeeded, and the MSR
  is package-scoped, so an AP fault is not expected.
- ASUS states that NUC9 BIOS 0059 and later "do not support
  overclocking". This machine's MSR bits still allow the write, but the CPU
  may ignore or reject it. The driver then reports that in the status
  variable.
