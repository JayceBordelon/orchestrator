"""Writes the logo sketches as SVG. The geometry is the source, the SVG files
are its output. Every mark sits in a 1024 square."""
import os, sys
out = sys.argv[1]
os.makedirs(out, exist_ok=True)

def rr(x, y, w, h, r):
    return f'<rect x="{x}" y="{y}" width="{w}" height="{h}" rx="{r}"/>'

def line(d, w):
    return f'<path d="{d}" fill="none" stroke="currentColor" stroke-width="{w}" stroke-linecap="round" stroke-linejoin="round"/>'

# 1 Trunk and bowl: a stem with one branch that leaves it and comes back.
s1 = line('M340 232 V792', 112) + line('M340 560 C340 440 700 440 700 616 C700 792 340 792 340 672', 112)
# 2 Three branches rising from the stem, the lowest closes the bowl.
s2 = line('M332 240 V784', 104) + line('M332 784 H560 A150 150 0 0 0 560 484 H332', 104) + line('M332 420 C420 420 440 300 560 284', 72)
# 3 Stacked rings: the bowl is a child orbiting the trunk.
s3 = line('M350 236 V788', 116) + '<circle cx="580" cy="620" r="168" fill="none" stroke="currentColor" stroke-width="100"/>'
# 4 Solid bowl, hollow cut: one form with a round window.
s4 = '<path fill-rule="evenodd" d="M276 288 a64 64 0 0 1 128 0 V452 a220 220 0 1 1 -128 200 Z M496 560 a92 92 0 1 0 0.1 0 Z"/>'
# 5 Branch tips: trunk with three rising arcs and dots.
s5 = line('M340 792 V300', 108) + line('M340 700 C520 700 600 640 600 520', 76) + line('M340 560 C450 560 500 500 500 410', 76) + '<circle cx="600" cy="470" r="64"/><circle cx="500" cy="360" r="54"/><circle cx="340" cy="262" r="64"/>'
# 6 Two planes: a slab and a leaf folded out of it, which read as a b.
s6 = rr(270, 226, 132, 572, 66) + '<path d="M402 516 C480 420 760 430 760 620 C760 800 500 830 402 760 C520 740 610 700 610 620 C610 550 500 540 402 600 Z"/>'
for i, s in enumerate([s1, s2, s3, s4, s5, s6], 1):
    open(f'{out}/sketch-{i}.svg', 'w').write(
        f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" color="#1b1d22" fill="currentColor">{s}</svg>\n')

# The two picks, refined. Both keep the stem of a b.
# A Open branch: it leaves the trunk at its foot, curls up, ends in a tip
# that does not touch the trunk. The gap is what makes it a branch.
a = (line('M356 236 V696 A132 132 0 0 0 488 828 H540 A190 190 0 1 0 508 454', 116))
# B Solid: one form with a round window, the child inside its parent.
b = '<path fill-rule="evenodd" d="M284 288 a66 66 0 0 1 132 0 V452 a222 222 0 1 1 -132 202 Z M506 566 a88 88 0 1 0 0.1 0 Z"/>'
# C Open branch over a straight trunk, sharper.
c = line('M352 232 V800', 116) + line('M352 800 H530 A186 186 0 0 0 530 428 C490 428 474 440 452 462', 116)
for name, s in (('pick-a', a), ('pick-b', b), ('pick-c', c)):
    open(f'{out}/{name}.svg', 'w').write(
        f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" color="#1b1d22" fill="currentColor">{s}</svg>\n')
