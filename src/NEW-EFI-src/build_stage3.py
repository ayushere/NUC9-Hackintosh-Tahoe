"""Stage 3: native-style Thunderbolt 3 ACPI for the NUC9 (from daliansky/Intel-NUC9-Hackintosh, HackinDROM SSDT).
Run: python3 -I build_stage3.py <EFI dir>  (expects NEW-EFI-src/tb3/*.aml copied into <EFI>/OC/ACPI by the caller)"""
import copy
import os
import plistlib
import sys

cfg = os.path.join(sys.argv[1], "OC", "config.plist")
with open(cfg, "rb") as f:
    p = plistlib.load(f)
add = p["ACPI"]["Add"]
# DTGP helper must load before the TB3 table that calls it.
for path, comment in (("SSDT-DTPG.aml", "DTGP helper for TB3 _DSM"),
                      ("NUC9-SSDT-TB3-HackinDROM.aml", "NUC9 Titan Ridge TB3: UPSB/DSB/NHI0/XHC3, ThunderboltDROM")):
    assert os.path.exists(os.path.join(sys.argv[1], "OC", "ACPI", path)), path
    if not any(a["Path"] == path for a in add):
        e = copy.deepcopy(add[0])
        e.update(Path=path, Comment=comment, Enabled=True)
        add.append(e)
with open(cfg, "wb") as f:
    plistlib.dump(p, f, fmt=plistlib.FMT_XML, sort_keys=False)
print("ACPI.Add:", [a["Path"] for a in add])
