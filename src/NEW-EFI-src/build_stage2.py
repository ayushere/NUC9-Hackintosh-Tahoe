"""Stage-2 (after-stable) changes from the research synthesis + Fable critique. Run: python3 -I build_stage2.py <EFI dir>
Keeps the DEBUG build + Target=67 so the test boot still leaves a log. Revert path: CURRENT-EFI / previous stick copy."""
import copy
import os
import plistlib
import sys

oc = os.path.join(sys.argv[1], "OC")
cfg = os.path.join(oc, "config.plist")
with open(cfg, "rb") as f:
    p = plistlib.load(f)
log = []
dp = p["DeviceProperties"]["Add"]
G = "7C436110-AB2A-4BBB-A880-FE41995C9F82"
OCG = "4D1FDA02-38C7-4A6A-9CC6-4BCCA8B30102"

def kext(name, enabled):
    k = next(x for x in p["Kernel"]["Add"] if x["BundlePath"] == f"{name}.kext")
    k["Enabled"] = enabled
    log.append(f"Kernel.Add {name}: Enabled={enabled}")

# Fan/temperature readout: SMCSuperIO's NUC9 EC profile (LGMR 0xFE410001 verified enabled in Linux dump).
dp.setdefault("PciRoot(0x0)/Pci(0x1f,0x0)", {})["ec-device"] = "Intel_EC_V9"
log.append("DeviceProperties Pci(0x1f,0x0): + ec-device=Intel_EC_V9")

# HDMI audio test: AppleALC blocks Tahoe's AppleGFXHDA on HDEF; disable it (kept on disk for one-flip revert).
kext("AppleALC", False)
dp["PciRoot(0x0)/Pci(0x1f,0x3)"].pop("layout-id", None)
# hda-gfx tried 2026-12-03: AppleGFXHDA probes HDAS then frees (class-code 0x040380 = SST/DSP mode). No HDMI audio.
log.append("Audio: AppleALC off, layout-id removed (Tahoe has no AppleHDA)")

# AMFIPass: nothing in this EFI needs it (no root patches, sealed volume). Disabled, not deleted, for revert.
kext("AMFIPass", False)
ba = [a for a in p["NVRAM"]["Add"][G]["boot-args"].split() if a not in ("-amfipassbeta", "-v", "debug=0x100")]
p["NVRAM"]["Add"][G]["boot-args"] = " ".join(ba)
log.append(f"boot-args: {p['NVRAM']['Add'][G]['boot-args']}  (Cmd+V in picker for verbose)")

# RestrictEvents: sbvmm (OTA) + pci (hide 'PCI devices not configured' notice on MacPro7,1).
p["NVRAM"]["Add"][OCG]["revpatch"] = "sbvmm,pci"
dl = p["NVRAM"]["Delete"].setdefault(OCG, [])
if "revpatch" not in dl:
    dl.append("revpatch")
log.append("NVRAM revpatch=sbvmm,pci (+ in NVRAM.Delete so it applies)")

# OC log (MAT test boot): 'All slides are usable! You can disable ProvideCustomSlide!'
p["Booter"]["Quirks"]["ProvideCustomSlide"] = False
p["Booter"]["Quirks"]["EnableSafeModeSlide"] = False  # only valid together with ProvideCustomSlide (ocvalidate)
log.append("Booter ProvideCustomSlide=false, EnableSafeModeSlide=false")

# GUI picker: OpenCanopy from the same 1.0.9 build; GoldenGate icons already in Resources.
drv = p["UEFI"]["Drivers"]
if not any(d.get("Path") == "OpenCanopy.efi" for d in drv):
    e = copy.deepcopy(next(d for d in drv if d.get("Path") == "OpenRuntime.efi"))
    e.update(Path="OpenCanopy.efi", Enabled=True, LoadEarly=False, Arguments="", Comment="GUI picker (1.0.9)")
    drv.append(e)
p["Misc"]["Boot"].update(PickerMode="External", PickerVariant="Acidanthera\\GoldenGate")
log.append("UEFI.Drivers + OpenCanopy.efi; PickerMode=External PickerVariant=Acidanthera\\GoldenGate")

with open(cfg, "wb") as f:
    plistlib.dump(p, f, fmt=plistlib.FMT_XML, sort_keys=False)
print("\n".join(log))
