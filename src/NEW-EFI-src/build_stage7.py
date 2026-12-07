"""Stage 7: TurboRatioLimit.efi (MSR 0x1AD 50/50/50/50/46/45/44/42, #GP-guarded). Run: python3 -I build_stage7.py <EFI dir> [--disabled]"""
import os, plistlib, shutil, sys
oc = os.path.join(sys.argv[1], "OC"); cfg = os.path.join(oc, "config.plist")
shutil.copy("/Users/d3vl0pr/Documents/Opencore/turbo/RELEASE/TurboRatioLimit.efi", os.path.join(oc, "Drivers"))
p = plistlib.load(open(cfg, "rb")); d = p["UEFI"]["Drivers"]
e = next((x for x in d if x.get("Path") == "TurboRatioLimit.efi"), None)
if e is None:
    e = {"Arguments": "ratios=50,50,50,50,46,45,44,42 eet=0 c1e=0 ring=pin", "Comment": "Turbo ratio limits", "HideVerbose": False, "LoadEarly": False, "Path": "TurboRatioLimit.efi"}
    d.append(e)
e["Enabled"] = "--disabled" not in sys.argv
plistlib.dump(p, open(cfg, "wb"), fmt=plistlib.FMT_XML, sort_keys=False)
print(cfg, "TurboRatioLimit Enabled =", e["Enabled"])
