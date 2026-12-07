"""Stage 8: iGPU dynamic VRAM cap 1536 MB -> 4095 MB (WhateverGreen framebuffer-unifiedmem, 32-bit max). Run: python3 -I build_stage8.py <EFI dir>"""
import os, plistlib, sys
cfg = os.path.join(sys.argv[1], "OC", "config.plist")
p = plistlib.load(open(cfg, "rb"))
ig = p["DeviceProperties"]["Add"]["PciRoot(0x0)/Pci(0x2,0x0)"]
ig["framebuffer-patch-enable"] = (1).to_bytes(4, "little")   # WEG applies framebuffer-* only with this on
ig["framebuffer-unifiedmem"] = bytes.fromhex("FFFFFFFF")      # 0xFFFFFFFF = 4095 MB; 4096 MB overflows the 32-bit field
plistlib.dump(p, open(cfg, "wb"), fmt=plistlib.FMT_XML, sort_keys=False)
print("iGPU:", {k: (v.hex() if isinstance(v, bytes) else v) for k, v in ig.items()})
