"""Stage 6: boot-speed from Fable review. Run: python3 -I build_stage6.py <EFI dir>"""
import os, plistlib, sys
cfg = os.path.join(sys.argv[1], "OC", "config.plist")
p = plistlib.load(open(cfg, "rb"))
# APFS trimmed 641,976 extents (~25 s) every boot on the P3 Plus; 0 skips boot-time trim (Configuration.tex SetApfsTrimTimeout).
p["Kernel"]["Quirks"]["SetApfsTrimTimeout"] = 0
# DefaultBackgroundColor was rewritten to flash every boot; drop it from the delete list (no visible change).
for g, keys in p["NVRAM"]["Delete"].items():
    p["NVRAM"]["Delete"][g] = [k for k in keys if k != "DefaultBackgroundColor"]
plistlib.dump(p, open(cfg, "wb"), fmt=plistlib.FMT_XML, sort_keys=False)
print("SetApfsTrimTimeout=0; DefaultBackgroundColor removed from NVRAM.Delete")
