#!/usr/bin/env python3
"""Compare two screenshot folders from scripts/screenshots.sh.

Usage: scripts/diff-shots.py <baseline-dir> <new-dir> [threshold]
Prints each screen whose share of changed pixels exceeds the threshold (default 0.002).
Live-preview animation and the yellow Status Light pulse make a few pixels differ run to run.
"""
import sys, os
from PIL import Image, ImageChops

base, new = sys.argv[1], sys.argv[2]
threshold = float(sys.argv[3]) if len(sys.argv) > 3 else 0.002
changed = 0
for name in sorted(os.listdir(base)):
    if not name.endswith('.png'):
        continue
    b = os.path.join(base, name); n = os.path.join(new, name)
    if not os.path.exists(n):
        print(f'MISSING {name}'); changed += 1; continue
    a, c = Image.open(b).convert('RGB'), Image.open(n).convert('RGB')
    if a.size != c.size:
        print(f'SIZE    {name} {a.size} -> {c.size}'); changed += 1; continue
    diff = ImageChops.difference(a, c).convert('L').point(lambda v: 255 if v > 24 else 0)
    share = sum(diff.histogram()[255:]) / (a.size[0] * a.size[1])
    if share > threshold:
        print(f'CHANGED {name} {share:.2%}'); changed += 1
print(f'{changed} screen(s) differ')
