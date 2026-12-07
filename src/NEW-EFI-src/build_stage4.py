"""Stage 4 (final): production logging. Binaries are swapped to RELEASE by the caller.
Run: python3 -I build_stage4.py <EFI dir> [--full-sip]   (--full-sip only after Fable review per CLAUDE.md)"""
import os
import plistlib
import sys

cfg = os.path.join(sys.argv[1], "OC", "config.plist")
with open(cfg, "rb") as f:
    p = plistlib.load(f)
p["Misc"]["Debug"].update(Target=3, DisplayLevel=2147483650, AppleDebug=False, ApplePanic=False)
log = ["Misc.Debug: Target=3 DisplayLevel=0x80000002 AppleDebug=false ApplePanic=false (no file log)"]
if "--full-sip" in sys.argv:
    G = "7C436110-AB2A-4BBB-A880-FE41995C9F82"
    p["NVRAM"]["Add"][G]["csr-active-config"] = bytes(4)
    assert "csr-active-config" in p["NVRAM"]["Delete"][G], "csr-active-config must be in NVRAM.Delete"
    log.append("NVRAM csr-active-config=00000000 (full SIP)")
with open(cfg, "wb") as f:
    plistlib.dump(p, f, fmt=plistlib.FMT_XML, sort_keys=False)
print("\n".join(log))
