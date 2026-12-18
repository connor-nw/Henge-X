# App icon

Zereth's icon is a black Mac window on ivory with a lozenge of light inside it: the Founders' light, a
white core fading into pale gold.

    python3 tools/icon/render.py

- `zereth.svg` — the icon (light), opaque and full bleed: iOS rounds the corners.
- `zereth-dark.svg` — the dark variant: the same window drawn in ivory on black.

Writes `Icon-Default.png`, `Icon-Dark.png` and `Icon-Tinted.png` (1024 px, the tinted one is the dark one in
grey, which iOS tints by brightness) into `ios/Henge/Assets.xcassets/AppIcon.appiconset`, and `docs/icon.png`
(512 px, corners rounded) for the README. Needs `rsvg-convert` and Pillow.
