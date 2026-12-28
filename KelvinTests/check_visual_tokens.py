"""Numerical audit of the opaque Kelvin design colours. No screenshot/UI claims."""
from pathlib import Path
import re

def luminance(rgb):
    def linear(x):
        c = x / 255
        return c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4
    return sum(k * linear(rgb >> shift & 255) for k, shift in
               [(0.2126, 16), (0.7152, 8), (0.0722, 0)])

def contrast(a, b):
    low, high = sorted([luminance(a), luminance(b)])
    return (high + 0.05) / (low + 0.05)

def main():
    source = (Path(__file__).resolve().parents[1] / "Kelvin/App/KelvinDesign.swift").read_text()
    colors = {name: (int(light, 16), int(dark, 16)) for name, light, dark in re.findall(
        r"static let (foreground|background|surface) = adaptive\((0x\w+), (0x\w+)\)", source)}
    palette = re.findall(r'\("(\w+)",\s+(0x\w+), (0x\w+), (0x\w+)\)', source)
    if len(palette) != 12 or len(colors) != 3 or dict((n, int(f,16)) for n,f,_,_ in palette).get("Amethyst") != 0x7948C5:
        raise SystemExit("Audit palette changed. Update checks against KelvinDesign.")
    results = []
    for mode, label in enumerate(("light", "dark")):
        for surface in ("background", "surface"):
            background = colors[surface][mode]
            for name, value in [("foreground", colors["foreground"][mode])] + [
                     (n, int((light, dark)[mode], 16)) for n, _, light, dark in palette]:
                result = contrast(value, background)
                results.append((result, name, label, surface))
                if name in ("Amethyst", "foreground") or result < 4.5:
                    print(f"{label} {surface} {name} {result:.3f}")
    print(f"{len(results)} opaque pairs, minimum ratio {min(results)}")
    if min(results)[0] < 4.5:
        raise SystemExit("An opaque text colour is below the chosen 4.5 ratio")

if __name__ == "__main__":
    main()
