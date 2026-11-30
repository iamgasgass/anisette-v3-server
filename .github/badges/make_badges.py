"""Generate the README buttons in GitHub's workflow-badge style.

Run from the repository root:  python3 .github/badges/make_badges.py
Needs Pillow and the DejaVu Sans font (used to measure text the way
GitHub's badges do). The output SVGs are committed; the Public server
workflow only copies public-server-online.svg / -offline.svg.
"""
from pathlib import Path

from PIL import ImageFont

FONT = ImageFont.truetype("/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf", 11)
FAMILY = "'DejaVu Sans',Verdana,Geneva,sans-serif"
OUT = Path(__file__).resolve().parent

GITHUB = ("M8 0C3.58 0 0 3.58 0 8c0 3.54 2.29 6.53 5.47 7.59.4.07.55-.17.55-.38 0-.19-.01-.82-.01-1.49-2.01.37-2.53-.49-2.69-.94"
          "-.09-.23-.48-.94-.82-1.13-.28-.15-.68-.52-.01-.53.63-.01 1.08.58 1.23.82.72 1.21 1.87.87 2.33.66.07-.52.28-.87.51-1.07"
          "-1.78-.2-3.64-.89-3.64-3.95 0-.87.31-1.59.82-2.15-.08-.2-.36-1.02.08-2.12 0 0 .67-.21 2.2.82.64-.18 1.32-.27 2-.27.68 0"
          " 1.36.09 2 .27 1.53-1.04 2.2-.82 2.2-.82.44 1.1.16 1.92.08 2.12.51.56.82 1.27.82 2.15 0 3.07-1.87 3.75-3.65 3.95.29.25.54"
          ".73.54 1.48 0 1.07-.01 1.93-.01 2.2 0 .21.15.46.55.38A8.013 8.013 0 0016 8c0-4.42-3.58-8-8-8z")
# Render logo (Simple Icons, 24x24 viewBox).
RENDER = ("M18.263.007c-3.121-.147-5.744 2.109-6.192 5.082-.018.138-.045.272-.067.405-.696 3.703-3.936 6.507-7.827 6.507"
          "-1.388 0-2.691-.356-3.825-.979a.2024.2024 0 0 0-.302.178V24H12v-8.999c0-1.656 1.338-3 2.987-3h2.988c3.382 0 "
          "6.103-2.817 5.97-6.244-.12-3.084-2.599-5.603-5.682-5.75")

LOGOS = {
    "github": ('<path fill="#959DA5" transform="translate(6,3) scale(0.875)" d="%s"/>' % GITHUB),
    "render": ('<path fill="#959DA5" transform="translate(6,3.5) scale(0.5417)" d="%s"/>' % RENDER),
}
GREEN = ("#34D058", "#28A745")
RED = ("#D73A49", "#CB2431")
PINK = ("#FEA59F", "#F27D74")


def badge(label, state, colors, logo="github"):
    left = round(FONT.getlength(label) + 28)
    right = round(FONT.getlength(state) + 8.5)
    if not state.isascii():
        right = max(right, 22)  # emoji are wider than DejaVu Sans measures them
    width = left + right
    return f'''<svg xmlns="http://www.w3.org/2000/svg" width="{width}" height="20" role="img" aria-label="{label}: {state}">
  <title>{label} - {state}</title>
  <defs>
    <linearGradient id="workflow-fill" x1="50%" y1="0%" x2="50%" y2="100%">
      <stop stop-color="#444D56" offset="0%"/>
      <stop stop-color="#24292E" offset="100%"/>
    </linearGradient>
    <linearGradient id="state-fill" x1="50%" y1="0%" x2="50%" y2="100%">
      <stop stop-color="{colors[0]}" offset="0%"/>
      <stop stop-color="{colors[1]}" offset="100%"/>
    </linearGradient>
  </defs>
  <g fill="none" fill-rule="evenodd">
    <g font-family="{FAMILY}" font-size="11">
      <path id="workflow-bg" d="M0,3 C0,1.343 1.343,0 3,0 L{left},0 L{left},20 L3,20 C1.343,20 0,18.657 0,17 L0,3 Z" fill="url(#workflow-fill)" fill-rule="nonzero"/>
      <text fill="#010101" fill-opacity=".3" aria-hidden="true"><tspan x="22.2" y="15">{label}</tspan></text>
      <text fill="#FFFFFF"><tspan x="22.2" y="14">{label}</tspan></text>
    </g>
    <g transform="translate({left})" font-family="{FAMILY}" font-size="11">
      <path id="state-bg" d="M0,0 L{right - 3},0 C{right - 1.343},0 {right},1.343 {right},3 L{right},17 C{right},18.657 {right - 1.343},20 {right - 3},20 L0,20 L0,0 Z" fill="url(#state-fill)" fill-rule="nonzero"/>
      <text fill="#010101" fill-opacity=".3" aria-hidden="true"><tspan x="4.25" y="15">{state}</tspan></text>
      <text fill="#FFFFFF"><tspan x="4.25" y="14">{state}</tspan></text>
    </g>
    {LOGOS[logo]}
  </g>
</svg>
'''


BADGES = {
    "fork-repository.svg": ("Fork repository", "fork", GREEN, "github"),
    "sponsor.svg": ("Sponsor", "\u2764\ufe0f", PINK, "github"),
    "public-server-online.svg": ("Public server", "online", GREEN, "render"),
    "public-server-offline.svg": ("Public server", "offline", RED, "render"),
}

if __name__ == "__main__":
    for name, args in BADGES.items():
        (OUT / name).write_text(badge(*args), encoding="utf-8")
        print("wrote", name)
    # Initial state until the workflow's first check.
    (OUT / "public-server.svg").write_text((OUT / "public-server-online.svg").read_text(encoding="utf-8"), encoding="utf-8")
