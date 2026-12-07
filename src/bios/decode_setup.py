"""Decode a dumped UEFI 'Setup' variable using IFRExtractor-RS verbose output.
Usage: python3 -I decode_setup.py <ifr.txt> <Setup-<guid>.bin (efivarfs: 4-byte attr header)> <varstore id, e.g. 0x1> [filter-regex]"""
import re
import sys

ifr, var, vsid = sys.argv[1], sys.argv[2], int(sys.argv[3], 16)
flt = re.compile(sys.argv[4], re.I) if len(sys.argv) > 4 else None
data = open(var, "rb").read()[4:]  # efivarfs prepends UINT32 attributes

q = re.compile(r'(OneOf|Numeric|CheckBox) Prompt: "([^"]*)".*?VarStoreId: (0x[0-9A-F]+), VarOffset: (0x[0-9A-F]+)(?:.*?Size: (\d+))?', re.I)
opt = re.compile(r'OneOfOption Option: "([^"]*)" Value: (\d+)(.*)')
items, cur = [], None
for line in open(ifr, encoding="utf-8", errors="replace"):
    m = q.search(line)
    if m:
        kind, prompt, sid, off, size = m.groups()
        cur = None
        if int(sid, 16) == vsid:
            cur = {"kind": kind, "prompt": prompt.strip(), "off": int(off, 16),
                   "bytes": 1 if kind == "CheckBox" else int(size or 8) // 8, "opts": {}, "default": None}
            items.append(cur)
        continue
    m = opt.search(line)
    if m and cur is not None:
        cur["opts"][int(m.group(2))] = m.group(1)
        if "Default" in m.group(3):
            cur["default"] = int(m.group(2))

seen = set()
for it in items:
    key = (it["prompt"], it["off"])
    if key in seen or not it["prompt"] or it["off"] + it["bytes"] > len(data):
        continue
    seen.add(key)
    v = int.from_bytes(data[it["off"]:it["off"] + it["bytes"]], "little")
    shown = it["opts"].get(v, v) if it["opts"] else ("Enabled" if (it["kind"] == "CheckBox" and v) else ("Disabled" if it["kind"] == "CheckBox" else v))
    nondef = "" if it["default"] is None or it["default"] == v else f"   (default: {it['opts'].get(it['default'], it['default'])})"
    line = f"0x{it['off']:04X}  {it['prompt'][:60]:60} = {shown}{nondef}"
    if not flt or flt.search(it["prompt"]):
        print(line)
