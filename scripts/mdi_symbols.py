"""Turn Material Design Icons (@mdi/svg) into custom SF Symbol sets.

Usage: python3 -I mdi_symbols.py <mdi svg dir> <Assets.xcassets> name...
Each icon becomes <Assets>/MDI/mdi.<name>.symbolset with a Regular-M glyph,
so Image("mdi.<name>") sizes and weights with text like an SF Symbol.
"""
import json
import os
import re
import sys

# Apple's template geometry (Template v.3.0), medium scale: cap height 70.46.
BASELINE_M, CAPLINE_M = 1126.0, 1055.54
SCALE = 3.7  # 24-unit MDI glyph -> ~89 units, a bit taller than the cap height
SIZE = 24 * SCALE
LEFT = 1391.0
TOP = (BASELINE_M + CAPLINE_M) / 2 - SIZE / 2


# Small, medium and large symbol scales: (row baseline, capline, size factor).
ROWS = {"S": (696.0, 625.54, 0.783), "M": (BASELINE_M, CAPLINE_M, 1.0), "L": (1556.0, 1485.54, 1.29)}


def template(path_d: str) -> str:
    margins, symbols = [], []
    for row, (base, cap, factor) in ROWS.items():
        scale = SCALE * factor
        size = 24 * scale
        top = (base + cap) / 2 - size / 2
        margins.append(f'<line id="left-margin-Regular-{row}" x1="{LEFT}" x2="{LEFT}" y1="{base - 95}" y2="{base + 25}" stroke="none"/>'
                       f'<line id="right-margin-Regular-{row}" x1="{LEFT + size:.3f}" x2="{LEFT + size:.3f}" y1="{base - 95}" y2="{base + 25}" stroke="none"/>')
        symbols.append(f'<g id="Regular-{row}" transform="matrix({scale:.4f} 0 0 {scale:.4f} {LEFT} {top:.3f})"><path d="{path_d}"/></g>')
    margins, symbols = "\n  ".join(margins), "\n  ".join(symbols)
    def guides(scale, base, cap):
        return (f'<line id="Baseline-{scale}" x1="263" x2="3036" y1="{base}" y2="{base}" stroke="none"/>'
                f'<line id="Capline-{scale}" x1="263" x2="3036" y1="{cap}" y2="{cap}" stroke="none"/>')

    return f'''<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE svg PUBLIC "-//W3C//DTD SVG 1.1//EN" "http://www.w3.org/Graphics/SVG/1.1/DTD/svg11.dtd">
<svg version="1.1" xmlns="http://www.w3.org/2000/svg" width="3300" height="2200">
 <g id="Notes">
  <text id="template-version" x="2970" y="1924">Template v.3.0</text>
 </g>
 <g id="Guides">
  {guides("S", 696, 625.54)}
  {guides("M", BASELINE_M, CAPLINE_M)}
  {guides("L", 1556, 1485.54)}
 {margins}
 </g>
 <g id="Symbols">
 {symbols}
 </g>
</svg>
'''


def main():
    src, assets, names = sys.argv[1], sys.argv[2], sys.argv[3:]
    group = os.path.join(assets, "MDI")
    os.makedirs(group, exist_ok=True)
    contents = {"info": {"author": "xcode", "version": 1}}
    for top in (assets, group):
        with open(os.path.join(top, "Contents.json"), "w") as f:
            json.dump(contents, f, indent=2)
    for name in names:
        svg = open(os.path.join(src, f"{name}.svg")).read()
        paths = re.findall(r'<path d="([^"]+)"', svg)
        assert len(paths) == 1, f"{name}: expected one path, found {len(paths)}"
        folder = os.path.join(group, f"mdi.{name}.symbolset")
        os.makedirs(folder, exist_ok=True)
        with open(os.path.join(folder, f"mdi.{name}.svg"), "w") as f:
            f.write(template(paths[0]))
        with open(os.path.join(folder, "Contents.json"), "w") as f:
            json.dump({"info": {"author": "xcode", "version": 1},
                       "symbols": [{"filename": f"mdi.{name}.svg", "idiom": "universal"}]}, f, indent=2)
        print("ok", name)


main()
