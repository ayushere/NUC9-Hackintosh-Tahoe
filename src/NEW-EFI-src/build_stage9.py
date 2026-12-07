"""Stage 9: populate System Information > PCI (model / device_type / AAPL,slot-name) for the NUC9's devices.
Paths from Output/extracted/.../HARDWARE.txt. Run: python3 -I build_stage9.py <EFI dir>"""
import os, plistlib, sys
DEV = {  # OpenCore path: (model, device_type, slot)
    "PciRoot(0x0)/Pci(0x2,0x0)":  ("Intel UHD Graphics 630", "VGA compatible controller", "Internal@0,2,0"),
    "PciRoot(0x0)/Pci(0x14,0x0)": ("Cannon Lake PCH USB 3.1 xHCI Host Controller", "USB controller", "Internal@0,20,0"),
    "PciRoot(0x0)/Pci(0x16,0x0)": ("Cannon Lake PCH HECI Controller", "Communication controller", "Internal@0,22,0"),
    "PciRoot(0x0)/Pci(0x1f,0x0)": ("CM246 Chipset LPC/eSPI Controller", "ISA bridge", "Internal@0,31,0"),
    "PciRoot(0x0)/Pci(0x1f,0x3)": ("Cannon Lake PCH cAVS Audio", "Audio device", "Internal@0,31,3"),
    "PciRoot(0x0)/Pci(0x1f,0x4)": ("Cannon Lake PCH SMBus Controller", "SMBus", "Internal@0,31,4"),
    "PciRoot(0x0)/Pci(0x1f,0x6)": ("Intel Ethernet Connection (7) I219-LM", "Ethernet controller", "Internal@0,31,6"),
    "PciRoot(0x0)/Pci(0x12,0x0)": ("Cannon Lake PCH Thermal Controller", "Signal processing controller", "Internal@0,18,0"),
    "PciRoot(0x0)/Pci(0x1b,0x0)/Pci(0x0,0x0)": ("Crucial P3 Plus NVMe SSD (Micron 2550)", "Non-Volatile memory controller", "M.2 Slot"),
    "PciRoot(0x0)/Pci(0x1c,0x0)/Pci(0x0,0x0)": ("Intel Wi-Fi 6 AX200", "Network controller", "M.2 Slot (Wi-Fi)"),
    "PciRoot(0x0)/Pci(0x1d,0x0)/Pci(0x0,0x0)": ("Intel I210 Gigabit Network Connection", "Ethernet controller", "Internal@110,0,0"),
}
cfg = os.path.join(sys.argv[1], "OC", "config.plist")
p = plistlib.load(open(cfg, "rb")); add = p["DeviceProperties"]["Add"]
for path, (model, dtype, slot) in DEV.items():
    d = add.setdefault(path, {})  # keeps existing keys (ig-platform-id, ec-device, unifiedmem...)
    d.update({"model": model, "device_type": dtype, "AAPL,slot-name": slot})
plistlib.dump(p, open(cfg, "wb"), fmt=plistlib.FMT_XML, sort_keys=False)
print(len(DEV), "devices named; total DeviceProperties paths:", len(add))
