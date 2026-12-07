"""Stage 5: Dortania post-install 'fast, silent boot'. Run: python3 -I build_stage5.py <EFI dir>
Picker still reachable by holding Option/Esc at power-on (KeySupport=true)."""
import os
import plistlib
import sys

oc = os.path.join(sys.argv[1], "OC")
cfg = os.path.join(oc, "config.plist")
with open(cfg, "rb") as f:
    p = plistlib.load(f)
assert p["UEFI"]["Input"]["KeySupport"], "KeySupport must stay on or the hidden picker is unreachable"

p["Misc"]["Boot"].update(ShowPicker=False, Timeout=0, TakeoffDelay=0, PickerMode="Builtin", PickerVariant="Auto")
p["Misc"]["Debug"].update(Target=0, AppleDebug=False, ApplePanic=False)
p["Misc"]["Security"]["ScanPolicy"] = 17760515  # 0x010F0103: APFS only, on SATA/SAS/SCSI/NVMe/PCI disks; USB disks not scanned (Dortania security.md)
G = "7C436110-AB2A-4BBB-A880-FE41995C9F82"
ba = [a for a in p["NVRAM"]["Add"][G]["boot-args"].split() if a != "keepsyms=1"]
p["NVRAM"]["Add"][G]["boot-args"] = " ".join(ba)

drop = {"OpenCanopy.efi", "HfsPlus.efi"}
p["UEFI"]["Drivers"] = [d for d in p["UEFI"]["Drivers"] if d.get("Path") not in drop]
for d in drop:
    f = os.path.join(oc, "Drivers", d)
    if os.path.exists(f):
        os.remove(f)

with open(cfg, "wb") as f:
    plistlib.dump(p, f, fmt=plistlib.FMT_XML, sort_keys=False)
print("Boot: ShowPicker=false Timeout=0 TakeoffDelay=0 PickerMode=Builtin | Debug Target=0 | ScanPolicy=17760515")
print("boot-args:", p["NVRAM"]["Add"][G]["boot-args"], "| Drivers:", [d["Path"] for d in p["UEFI"]["Drivers"]])
