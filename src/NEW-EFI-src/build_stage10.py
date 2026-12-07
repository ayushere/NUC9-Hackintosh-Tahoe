"""Stage 10: IntelBtReset.efi (AX200 BT warm-reboot fix: HCI Intel Reset 0xFC01 if the controller is stuck in operational fw).
Run: python3 -I build_stage10.py <EFI dir> [--active]   (default Arguments 'probe' = report only)"""
import os, plistlib, shutil, sys
oc = os.path.join(sys.argv[1], "OC"); cfg = os.path.join(oc, "config.plist")
shutil.copy("/Users/d3vl0pr/Documents/Opencore/btreset/RELEASE/IntelBtReset.efi", os.path.join(oc, "Drivers"))
p = plistlib.load(open(cfg, "rb")); d = p["UEFI"]["Drivers"]
e = next((x for x in d if x.get("Path") == "IntelBtReset.efi"), None)
if e is None:
    e = {"Arguments": "", "Comment": "AX200 BT reset to bootloader", "Enabled": True, "HideVerbose": False, "LoadEarly": False, "Path": "IntelBtReset.efi"}
    d.insert(next(i for i, x in enumerate(d) if x.get("Path") == "OpenRuntime.efi") + 1, e)
e["Arguments"] = "" if "--active" in sys.argv else "probe"
plistlib.dump(p, open(cfg, "wb"), fmt=plistlib.FMT_XML, sort_keys=False)
print(cfg, "IntelBtReset Arguments =", repr(e["Arguments"]), "| Drivers:", [x["Path"] for x in d])
