"""Add rear USB-A ports 2 and 3 (HS02/HS03 + SS02/SS03 in Linux/ACPI naming) to UTBMap's PCH XHC map."""
import plistlib, sys
path = sys.argv[1]
with open(path, "rb") as f:
    p = plistlib.load(f)
ports = p["IOKitPersonalities"]["_SB.PCI0.XHC"]["IOProviderMergeProperties"]["ports"]
add = {"HS07": (2, "rear USB-A port 2, USB 2 side"), "HS08": (3, "rear USB-A port 3, USB 2 side"),
       "SS05": (18, "rear USB-A port 2, USB 3 side"), "SS06": (19, "rear USB-A port 3, USB 3 side")}
have = {int.from_bytes(v["port"], "little") for v in ports.values()}
for name, (num, comment) in add.items():
    assert name not in ports and num not in have, f"{name}/{num} already mapped"
    ports[name] = {"port": num.to_bytes(4, "little"), "UsbConnector": 3, "Comment": comment}
assert len(ports) <= 15, f"{len(ports)} ports > 15"
with open(path, "wb") as f:
    plistlib.dump(p, f, fmt=plistlib.FMT_XML, sort_keys=False)
print(len(ports), "ports:", sorted(int.from_bytes(v["port"], "little") for v in ports.values()))
