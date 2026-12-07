"""Stage-1 changes from the research workflow (ranks 2, 5, 6, 7), applied on top of build_config.py output.
Run: python3 -I build_stage1.py <EFI dir>   (edits <EFI>/OC/config.plist and <EFI>/OC/Kexts/UTBMap.kext in place)"""
import os
import plistlib
import sys

oc = os.path.join(sys.argv[1], "OC")
cfg = os.path.join(oc, "config.plist")
with open(cfg, "rb") as f:
    p = plistlib.load(f)
log = []

# Rank 2: first test boot logs to a file on the EFI so MAT / slide / PowerTimeout patch paths are provable.
d = p["Misc"]["Debug"]
d.update(Target=67, DisplayLevel=2147483714, AppleDebug=True, ApplePanic=True)
log.append("Misc.Debug: Target=67 DisplayLevel=0x80000042 AppleDebug=true ApplePanic=true (revert to 3/false after testing)")

# Rank 5: CMD+V / CMD+R / Shift work from the picker once -v is dropped.
p["Misc"]["Boot"]["PollAppleHotKeys"] = True
log.append("Misc.Boot.PollAppleHotKeys=true")

# Rank 6: pin the H_EC _STA->XSTA rename to the DSDT, exactly one match (verified once in raw DSDT).
for patch in p["ACPI"]["Patch"]:
    if patch.get("Comment") == "H_EC _STA to XSTA Rename":
        patch.update(TableSignature=b"DSDT", Count=1)
        log.append("ACPI.Patch 'H_EC _STA to XSTA': TableSignature=DSDT Count=1")

with open(cfg, "wb") as f:
    plistlib.dump(p, f, fmt=plistlib.FMT_XML, sort_keys=False)

# Rank 7: UTBMap's Titan Ridge personality matches pcidebug 8:0:0 but the controller is 7:0:0 -> never applied; delete.
utb = os.path.join(oc, "Kexts", "UTBMap.kext", "Contents", "Info.plist")
with open(utb, "rb") as f:
    u = plistlib.load(f)
if u["IOKitPersonalities"].pop("_SB.PCI0.RP05.PXSX.TBDU.XHC", None) is not None:
    log.append("UTBMap: - dead Thunderbolt XHC personality (pcidebug 8:0:0)")
assert list(u["IOKitPersonalities"]) == ["_SB.PCI0.XHC"], u["IOKitPersonalities"].keys()
with open(utb, "wb") as f:
    plistlib.dump(u, f, fmt=plistlib.FMT_XML, sort_keys=False)
print("\n".join(log))
