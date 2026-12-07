"""Turn CURRENT-EFI's config.plist into NEW-EFI's. Run: python3 -I build_config.py <in.plist> <out.plist>"""
import copy
import plistlib
import sys

src, dst = sys.argv[1], sys.argv[2]
with open(src, "rb") as f:
    p = plistlib.load(f)
log = []

# ACPI: SSDT-GPRW + GPRW->XPRW rename (DSDT has exactly one 'GPRW' method with 2 args).
acpi_add = p["ACPI"]["Add"]
e = copy.deepcopy(acpi_add[0])
e.update(Comment="NUC9 instant-wake fix: GPE 0x69 (PCIe) no wake in macOS", Enabled=True, Path="SSDT-GPRW.aml")
acpi_add.append(e)
patch = copy.deepcopy(p["ACPI"]["Patch"][0])
patch.update(Comment="GPRW to XPRW Rename (pairs with SSDT-GPRW)", Enabled=True, Count=1,
             Find=bytes.fromhex("4750525702"), Replace=bytes.fromhex("5850525702"),
             Mask=b"", ReplaceMask=b"", TableSignature=b"DSDT", OemTableId=b"", TableLength=0, Skip=0, Limit=0, Base="", BaseSkip=0)
p["ACPI"]["Patch"].append(patch)
log.append("ACPI: + SSDT-GPRW.aml, + GPRW->XPRW rename")

# Booter: firmware publishes a Memory Attributes Table (MEMATTR in dmesg) -> MAT-style quirks.
q = p["Booter"]["Quirks"]
q["EnableWriteUnprotector"] = False
q["RebuildAppleMemoryMap"] = True
q["SyncRuntimePermissions"] = True
log.append("Booter: EnableWriteUnprotector=false, RebuildAppleMemoryMap=true, SyncRuntimePermissions=true")

# DeviceProperties: drop the dead dGPU-audio path and the Broadcom IOName spoof (ForbiddenItlwm needs no OCLP).
for k in ("PciRoot(0x0)/Pci(0x1,0x0)/Pci(0x0,0x1)", "PciRoot(0x0)/Pci(0x1c,0x0)/Pci(0x0,0x0)"):
    if p["DeviceProperties"]["Add"].pop(k, None) is not None:
        log.append(f"DeviceProperties: - {k}")

# Kernel.Add: Wi-Fi stack swap + dead kexts out.
drop = {"AirportItlwm.kext", "IO80211FamilyLegacy.kext", "IO80211FamilyLegacy.kext/Contents/PlugIns/AirPortBrcmNIC.kext",
        "IOSkywalkFamily.kext", "XHCI-unsupported.kext", "IntelLucy.kext", "IntelBTPatcher.kext"}
kadd = p["Kernel"]["Add"]
removed = [k["BundlePath"] for k in kadd if k["BundlePath"] in drop]
kadd[:] = [k for k in kadd if k["BundlePath"] not in drop]
log.append(f"Kernel.Add: - {', '.join(removed)}")
assert len(removed) == len(drop), f"expected to remove {drop}, removed {removed}"

def kext(name, comment):
    k = copy.deepcopy(next(x for x in kadd if x["BundlePath"] == "Lilu.kext"))
    k.update(BundlePath=f"{name}.kext", ExecutablePath=f"Contents/MacOS/{name}", PlistPath="Contents/Info.plist",
             Comment=comment, Enabled=True, MinKernel="25.0.0", MaxKernel="25.99.99", Arch="x86_64")
    return k

i = next(n for n, x in enumerate(kadd) if x["BundlePath"] == "BlueToolFixup.kext")
lilu = next(n for n, x in enumerate(kadd) if x["BundlePath"] == "Lilu.kext")
assert lilu < i, "Lilu must load before BlueToolFixup/BTLEAdvFixup"
kadd.insert(i + 1, kext("BTLEAdvFixup", "ForbiddenItlwm 0.7.0-beta.1: BLE adv fix, replaces IntelBTPatcher (Tahoe only)"))
kadd.append(kext("ForbiddenItlwm", "ForbiddenItlwm 0.7.0-beta.1 Intel Wi-Fi + AWDL (Tahoe only)"))
log.append("Kernel.Add: + BTLEAdvFixup (after BlueToolFixup), + ForbiddenItlwm (25.0.0-25.99.99)")

# Kernel.Block: IOSkywalkFamily block was only for the OCLP Modern Wireless route.
blk = p["Kernel"]["Block"]
n0 = len(blk)
blk[:] = [b for b in blk if b.get("Identifier") != "com.apple.iokit.IOSkywalkFamily"]
log.append(f"Kernel.Block: - IOSkywalkFamily ({n0 - len(blk)} entry)")

# NVRAM: -btleadv turns on AirDrop/BLE fixes (boot once without it before a macOS update).
g = "7C436110-AB2A-4BBB-A880-FE41995C9F82"
ba = p["NVRAM"]["Add"][g]["boot-args"].split()
if "-btleadv" not in ba:
    ba.append("-btleadv")
p["NVRAM"]["Add"][g]["boot-args"] = " ".join(ba)
assert "boot-args" in p["NVRAM"]["Delete"][g], "boot-args must be in NVRAM.Delete so the new value applies"
log.append(f"NVRAM boot-args: {p['NVRAM']['Add'][g]['boot-args']}")

with open(dst, "wb") as f:
    plistlib.dump(p, f, fmt=plistlib.FMT_XML, sort_keys=False)
print("\n".join(log))
