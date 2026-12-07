"""Build an iSetupCfg import script with only the changed questions, copied from backup.txt.
Run: python3 -I make_tuned.py backup.txt tuned.txt"""
import re
import sys

src, dst = sys.argv[1], sys.argv[2]
raw = open(src, encoding="latin-1").read().replace("\r", "")
head, *blocks = raw.split("\n\n")
# Map String -> ('value', n) for numeric/checkbox, or ('option', label) for one-of (match by option label)
CHANGES = {
    "SPG001": ("option", "Disabled"),      # SATA Controller(s): no SATA drives, macOS probes 6 empty ports (~7 s)
    "SPG0DF": ("option", "Disabled"),      # Network Boot
    "SPG0E3": ("value", 0),                # POST Function Hotkeys Displayed
    "SPG061": ("option", "Custom"),        # Fan Control Mode: aggressive curve
    "SPG065": ("value", 30),               # Fan Off Temperature (C): never stop in normal use
    "SPG066": ("value", 40),               # Minimum Temperature (C): ramp starts at 40 C
    "SPG067": ("value", 40),               # Minimum Duty Cycle (%)
    "SPG068": ("value", 6),                # Duty Cycle Increment (%/C): 100% at 50 C
    "SPGE1A": ("value", 95),               # Package Power Limit 1 (sustained); VR_TDC caps ~95 W anyway
    "SPGE1B": ("value", 107),              # Package Power Limit 2 (Intel default for i9-9980HK)
}
out, done = [head], set()
for b in blocks:
    m = re.search(r"Map String\t= (\S+)", b)
    if not m or m.group(1) not in CHANGES:
        continue
    kind, want = CHANGES[m.group(1)]
    if kind == "value":
        b2 = re.sub(r"(Value\t=)(<?)\d+(>?)", lambda x: f"{x.group(1)}{x.group(2)}{want}{x.group(3)}", b, count=1)
    else:
        lines = [l.replace("*[", "[", 1) for l in b.split("\n")]
        hit = [i for i, l in enumerate(lines) if re.search(r"\[\w+\]" + re.escape(want) + r"(\s|$|\t)", l)]
        assert len(hit) == 1, (m.group(1), want, hit)
        lines[hit[0]] = lines[hit[0]].replace("[", "*[", 1)
        b2 = "\n".join(lines)
    assert b2 != b, f"{m.group(1)} unchanged"
    out.append(b2)
    done.add(m.group(1))
assert done == set(CHANGES), f"missing {set(CHANGES) - done}"
open(dst, "w", encoding="latin-1", newline="\r\n").write("\n\n".join(out) + "\n")
print(f"{len(done)} questions written to {dst}")
