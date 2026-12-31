#!/usr/bin/env python3
"""Draws the birds seen in the screenshots: draw-birds.py <folder>. Needs Google Chrome and sips.
Then: Tools/mock-camera.py <folder>, and point the app at localhost:8099."""
import os, random, subprocess, sys, tempfile

CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
BIRDS = {  # cap, face, cheek, back, belly, wing, wing bar, tail, beak, bib
    "great": ("#15181d", "#15181d", "#f7f6ee", "#7e8d4a", "#f2cf3e", "#5f7d95", "#eef2f2", "#46596b", "#23262b", "#15181d"),
    "blue": ("#3f8fd2", "#f5f5ee", "#f5f5ee", "#7f9a5c", "#f5d755", "#3a82c4", "#f3f6f6", "#3a7cba", "#33383e", None),
    "robin": ("#80654a", "#e8702a", "#e8702a", "#80654a", "#f0e7da", "#6d553e", "#8b7057", "#6a523c", "#2c241d", "#e8702a"),
    "black": ("#1d1d21", "#1d1d21", "#1d1d21", "#1d1d21", "#26262b", "#131316", "#1d1d21", "#131316", "#f49a1c", None),
    "gold": ("#17171a", "#c9202b", "#f6f1e8", "#b98a58", "#f1e6d6", "#17171a", "#f6c51f", "#17171a", "#ecd6c0", None),
    "bull": ("#16171b", "#16171b", "#e2604f", "#8b96a3", "#e2604f", "#1b1d23", "#dfe3e6", "#16171b", "#1a1a1d", None),
}

def bird(kind, x, y, size, flip=False, tilt=0):
    cap, face, cheek, back, belly, wing, bar, tail, beak, bib = BIRDS[kind]
    line = '<path d="M206 196 C196 176 214 142 262 128 L250 118 C206 128 178 160 190 206Z" fill="#15181d" opacity=".9"/>' if kind == "great" else ""
    chest = f'<path d="M196 196 C186 150 214 112 262 104 L290 112 C292 150 262 196 214 206Z" fill="{bib}"/>' if kind == "robin" else ""
    eyeline = '<path d="M214 84 L292 94 L290 100 L212 92Z" fill="#20344f"/>' if kind == "blue" else ""
    ring = "#f49a1c" if kind == "black" else "none"
    return f'''<g transform="translate({x} {y}) scale({-size if flip else size} {size}) rotate({tilt}) translate(-185 -240)">
  <path d="M170 205 L176 242 M196 205 L204 242 M164 243 L188 243 M192 243 L218 243" stroke="#4a3f38" stroke-width="5" stroke-linecap="round" fill="none"/>
  <path d="M12 226 L108 158 L132 188 L34 244Z" fill="{tail}"/><path d="M20 230 L110 172" stroke="#000" stroke-opacity=".25" stroke-width="3"/>
  <clipPath id="b{x}{y}"><path d="M84 190 C92 138 150 92 214 74 C262 64 296 84 292 122 C288 172 236 218 172 216 C128 216 92 212 84 190Z"/></clipPath>
  <g clip-path="url(#b{x}{y})"><rect width="400" height="300" fill="{back}"/>
   <path d="M96 214 C150 188 196 150 226 112 L320 110 L300 240 L90 240Z" fill="{belly}"/>{chest}{line}
   <ellipse cx="196" cy="222" rx="130" ry="34" fill="#000" opacity=".16"/></g>
  <circle cx="248" cy="96" r="45" fill="{face}"/>
  <path d="M203 98 C202 60 232 46 256 50 C280 54 292 72 293 88 C262 80 230 84 203 98Z" fill="{cap}"/>
  <ellipse cx="244" cy="112" rx="25" ry="17" fill="{cheek}"/>{eyeline}
  <path d="M289 86 L{322 if kind in ("black", "gold") else 314} 100 L288 109Z" fill="{beak}"/>
  <circle cx="266" cy="88" r="8.5" fill="{ring}"/><circle cx="266" cy="88" r="6.5" fill="#0c0c0e"/><circle cx="268.5" cy="85.5" r="2.2" fill="#fff"/>
  <path d="M212 134 C176 112 112 140 52 210 C112 216 186 206 216 168 C222 156 220 142 212 134Z" fill="{wing}"/>
  <path d="M196 140 C168 146 140 164 118 190 L134 192 C152 172 176 158 202 152Z" fill="{bar}"/>
  <path d="M70 206 C116 186 160 184 204 172 M88 208 C128 198 164 196 196 186" stroke="#000" stroke-opacity=".28" stroke-width="3" fill="none"/></g>'''

def feeder(x, y):
    seeds = "".join(f'<circle cx="{random.randint(-68, 68)}" cy="{random.randint(-250, 190)}" r="{random.randint(6, 9)}" fill="{random.choice(["#d9b45c", "#c89a48", "#e8cf8a", "#8b6a3a", "#f0dca4"])}"/>' for _ in range(520))
    return f'''<g transform="translate({x} {y})"><path d="M0 -700V-370" stroke="#3b3f3c" stroke-width="7"/><rect x="-76" y="-300" width="152" height="510" rx="10" fill="#b78f4c"/>{seeds}
  <rect x="-76" y="-300" width="152" height="510" fill="url(#glass)"/><path d="M-128 -290 C-110 -376 110 -376 128 -290Z" fill="#2f6b4c"/><path d="M-128 -290H128V-276H-128Z" fill="#1f4c35"/>
  <circle cx="0" cy="96" r="44" fill="#2f6b4c"/><circle cx="0" cy="96" r="28" fill="#3a2a16"/><rect x="-190" y="206" width="380" height="24" rx="12" fill="#2f6b4c"/><rect x="-190" y="220" width="380" height="10" rx="5" fill="#1f4c35"/></g>'''

def branch(y, slope=0, snow=False):
    top = f'<path d="M-20 {y - 13} C500 {y - 40 + slope} 1200 {y + 14} 1940 {y - 13 + slope}" stroke="#f7fbff" stroke-width="22" stroke-linecap="round" fill="none"/>' if snow else ""
    return f'<path d="M-20 {y} C500 {y - 27 + slope} 1200 {y + 27} 1940 {y + slope}" stroke="#5a4433" stroke-width="36" fill="none"/><path d="M-20 {y + 10} C500 {y - 17 + slope} 1200 {y + 37} 1940 {y + 10 + slope}" stroke="#3f2f23" stroke-width="14" fill="none"/>{top}'

def scene(sky, ground, lights, content, snow=False, seed=1):
    random.seed(seed)
    blur = "".join(f'<circle cx="{random.randint(0, 1920)}" cy="{random.randint(0, 1000)}" r="{random.randint(40, 130)}" fill="{random.choice(lights)}" opacity="{random.uniform(.18, .5):.2f}"/>' for _ in range(46))
    flakes = "".join(f'<circle cx="{random.randint(0, 1920)}" cy="{random.randint(0, 1080)}" r="{random.randint(3, 10)}" fill="#fff" opacity="{random.uniform(.5, .95):.2f}"/>' for _ in range(90)) if snow else ""
    return f'''<svg xmlns="http://www.w3.org/2000/svg" width="1920" height="1080"><defs>
  <linearGradient id="sky" x2="0" y2="1"><stop stop-color="{sky}"/><stop offset="1" stop-color="{ground}"/></linearGradient>
  <linearGradient id="glass"><stop stop-color="#fff" stop-opacity=".5"/><stop offset=".25" stop-color="#fff" stop-opacity=".05"/><stop offset=".8" stop-opacity=".08"/><stop offset="1" stop-opacity=".4"/></linearGradient>
  <radialGradient id="edge" r=".75"><stop offset=".6" stop-opacity="0"/><stop offset="1" stop-opacity=".38"/></radialGradient>
  <filter id="soft" x="-20%" y="-20%" width="140%" height="140%"><feGaussianBlur stdDeviation="26"/></filter></defs>
  <rect width="1920" height="1080" fill="url(#sky)"/><g filter="url(#soft)">{blur}</g>{content() if callable(content) else content}{flakes}<rect width="1920" height="1080" fill="url(#edge)"/></svg>'''

GREEN, GOLD, COLD, PINK = ["#8fbf6a", "#cfe39a", "#5d8f4e"], ["#f3c667", "#d98a3d", "#fbe3a4"], ["#dfeaf3", "#b4c8d8", "#8ea7ba"], ["#f3b8b0", "#f7d9c4", "#c98a92"]
SCENES = [
    scene("#a9c97e", "#5c8247", GREEN, lambda: feeder(820, 640) + bird("great", 1040, 850, 1.75, True)),
    scene("#c5d8e4", "#8197a8", COLD, branch(760, 20, True) + bird("robin", 1000, 748, 2.1), snow=True, seed=2),
    scene("#e6b661", "#8a5a34", GOLD, branch(720, -20) + bird("blue", 760, 716, 1.8) + bird("great", 1330, 716, 1.9, True), seed=3),
    scene("#9fc07a", "#47693c", GREEN, branch(800, 30) + bird("black", 900, 800, 2.5, True), seed=4),
    scene("#e9c9bf", "#a87a7b", PINK, branch(740, 0) + bird("bull", 980, 744, 2.2), seed=5),
    scene("#b7d08a", "#64894c", GREEN, lambda: feeder(1180, 620) + bird("gold", 960, 836, 1.65), seed=6),
    scene("#cfdfe9", "#93a8b7", COLD, branch(780, -30, True) + bird("blue", 1120, 765, 2.0, True), snow=True, seed=7),
    scene("#dfa14f", "#7a4d2c", GOLD, lambda: feeder(760, 660) + bird("robin", 980, 872, 1.7, True), seed=8),
    scene("#a4c486", "#527a49", GREEN, branch(760, 10) + bird("great", 940, 756, 2.4), seed=9),
]

out = os.path.abspath(sys.argv[1]); os.makedirs(out, exist_ok=True)
with tempfile.TemporaryDirectory() as work:
    jobs = []
    for i, svg in enumerate(SCENES):
        page = f"{work}/{i}.html"; open(page, "w").write(f'<body style="margin:0;overflow:hidden">{svg}</body>')
        subprocess.run([CHROME, "--headless", f"--user-data-dir={work}/profile", "--hide-scrollbars", "--window-size=1920,1080", f"--screenshot={work}/{i}.png", f"file://{page}"],
                       check=True, stderr=subprocess.DEVNULL, stdout=subprocess.DEVNULL)
        subprocess.run(["sips", "-s", "format", "jpeg", "-s", "formatOptions", "82", f"{work}/{i}.png", "--out", f"{out}/{i}.jpg"], check=True, stdout=subprocess.DEVNULL)
print(len(SCENES), "pictures in", out)
