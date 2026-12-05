#!/usr/bin/env python3
"""Generate the Experimental ("SPIGAA Dev") Android launcher icons.

The Experimental flavor must be visually distinguishable from Stable while
keeping the same brand artwork.  We reuse the committed Stable branding assets
and add the orange "D" badge that identifies development builds.

This script writes:

* ``assets/branding/dev/app_icon.png``          full 1024px preview
* ``assets/branding/dev/icon_foreground.png``   1024px adaptive foreground
* ``assets/branding/dev/icon_monochrome.png``   1024px adaptive monochrome
* ``android/app/src/experimental/res/mipmap-*/`` legacy square/round icons
* ``android/app/src/experimental/res/drawable-*/`` adaptive foreground/monochrome

The generated resources use the same names as ``main`` but live in the
``experimental`` source set, so Android's resource merger automatically gives
the Experimental flavor precedence.  The adaptive-icon XML already present in
``android/app/src/experimental/res/mipmap-anydpi-v26`` therefore picks up the
dev drawables without changing the manifest.

Requires Pillow.  Run from the repository root::

    python3 tool/generate_experimental_icons.py

After regenerating, rebuild both flavors to confirm the launcher preview.
"""

from __future__ import annotations

import argparse
import os
import sys
from pathlib import Path

from PIL import Image, ImageChops, ImageDraw, ImageFont

# Brand colours shared with android/app/src/main/res/values/colors.xml.
BRAND_GREEN = (6, 62, 22, 255)
BADGE_ORANGE = (255, 100, 0, 255)

# Legacy launcher icon sizes (px) per density bucket.
LEGACY_SIZES = {
    "mdpi": 48,
    "hdpi": 72,
    "xhdpi": 96,
    "xxhdpi": 144,
    "xxxhdpi": 192,
}

# Adaptive foreground layer sizes (px) per density bucket: 108dp.
ADAPTIVE_SIZES = {
    "mdpi": 108,
    "hdpi": 162,
    "xhdpi": 216,
    "xxhdpi": 324,
    "xxxhdpi": 432,
}

# Badge geometry, normalised to the icon edge.
# Legacy icons place the badge in the bottom-right corner.
LEGACY_BADGE_BOX = (0.6875, 0.6875, 0.9375, 0.9375)
# Adaptive icons are masked, so keep the badge inside the 72dp safe zone.
# The mipmap XML applies a 16% inset; these source coordinates map to
# roughly (0.61, 0.61, 0.73, 0.73) after that inset.
ADAPTIVE_BADGE_BOX = (0.66, 0.66, 0.84, 0.84)

BADGE_CORNER_RADIUS_RATIO = 0.20
BADGE_FONT_RATIO = 0.52  # font size relative to badge edge
# Themed icons are tinted from alpha only, so badges merge into the logo when
# they touch.  Use a slightly larger "D" and cut a transparent gap around the
# badge so it stays legible at launcher sizes.
MONO_BADGE_FONT_RATIO = 0.60
MONO_BADGE_GAP_RATIO = 0.028
# Android ignores RGB for monochrome drawables, but a dark colour keeps the
# committed PNGs visible in GitHub and file managers (white-on-white is not).
MONO_VISIBLE_RGB = (32, 32, 32)

SUPERSAMPLE = 4


def _font(size: int) -> ImageFont.FreeTypeFont:
    candidates = [
        "/usr/share/fonts/TTF/Arialbd.TTF",
        "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf",
        "/usr/share/fonts/TTF/DejaVuSans-Bold.ttf",
    ]
    for path in candidates:
        if os.path.exists(path):
            return ImageFont.truetype(path, size)
    raise RuntimeError(
        "No bold TrueType font found; install Arial or DejaVu Sans Bold."
    )


def _rounded_badge_mask(edge: int) -> Image.Image:
    """Return an L-mode rounded-square mask at the requested edge size."""
    big = edge * SUPERSAMPLE
    mask = Image.new("L", (big, big), 0)
    draw = ImageDraw.Draw(mask)
    radius = int(round(big * BADGE_CORNER_RADIUS_RATIO))
    draw.rounded_rectangle((0, 0, big - 1, big - 1), radius=radius, fill=255)
    return mask.resize((edge, edge), Image.LANCZOS)


def _draw_badge(edge: int, *, monochrome: bool = False) -> Image.Image:
    """Render the orange "D" badge at ``edge`` px.

    ``monochrome`` returns a white badge with a transparent "D" cut-out, which
    is what Android's themed-icon pipeline needs (only alpha is used).
    """
    big = edge * SUPERSAMPLE
    badge = Image.new("RGBA", (big, big), (0, 0, 0, 0))
    draw = ImageDraw.Draw(badge)

    radius = int(round(big * BADGE_CORNER_RADIUS_RATIO))
    fill = (255, 255, 255, 255) if monochrome else BADGE_ORANGE
    draw.rounded_rectangle((0, 0, big - 1, big - 1), radius=radius, fill=fill)

    font = _font(max(1, int(round(big * BADGE_FONT_RATIO))))
    # Centre the visible glyph box, compensating for font ascent/descent.
    box = draw.textbbox((0, 0), "D", font=font)
    glyph_w = box[2] - box[0]
    glyph_h = box[3] - box[1]
    x = (big - glyph_w) / 2 - box[0]
    y = (big - glyph_h) / 2 - box[1]
    draw.text((x, y), "D", font=font, fill=(255, 255, 255, 255))

    badge = badge.resize((edge, edge), Image.LANCZOS)
    if monochrome:
        # Keep only the badge silhouette; the "D" becomes a hole.
        square = _rounded_badge_mask(edge)
        glyph = Image.new("L", (edge, edge), 0)
        gdraw = ImageDraw.Draw(glyph)
        font_edge = _font(max(1, int(round(edge * MONO_BADGE_FONT_RATIO))))
        gbox = gdraw.textbbox((0, 0), "D", font=font_edge)
        gw = gbox[2] - gbox[0]
        gh = gbox[3] - gbox[1]
        gx = (edge - gw) / 2 - gbox[0]
        gy = (edge - gh) / 2 - gbox[1]
        gdraw.text((gx, gy), "D", font=font_edge, fill=255)
        silhouette = ImageChops.subtract(square, glyph)
        out = Image.new("RGBA", (edge, edge), MONO_VISIBLE_RGB + (0,))
        out.putalpha(silhouette)
        return out
    return badge


def _badge_box(size: int, box: tuple[float, float, float, float]) -> tuple[int, int, int, int]:
    return (
        int(round(size * box[0])),
        int(round(size * box[1])),
        int(round(size * box[2])),
        int(round(size * box[3])),
    )


def _badge_edge(size: int, box: tuple[float, float, float, float]) -> int:
    left, top, right, bottom = _badge_box(size, box)
    return min(right - left, bottom - top)


def _square_with_badge(base: Image.Image, size: int, box) -> Image.Image:
    icon = base.convert("RGBA").resize((size, size), Image.LANCZOS)
    badge = _draw_badge(_badge_edge(size, box))
    icon.alpha_composite(badge, _badge_box(size, box)[:2])
    return icon


def _round_with_badge(base: Image.Image, size: int, box) -> Image.Image:
    icon = base.convert("RGBA").resize((size, size), Image.LANCZOS)
    mask = Image.new("L", (size * SUPERSAMPLE, size * SUPERSAMPLE), 0)
    ImageDraw.Draw(mask).ellipse(
        (0, 0, size * SUPERSAMPLE - 1, size * SUPERSAMPLE - 1), fill=255
    )
    mask = mask.resize((size, size), Image.LANCZOS)
    icon.putalpha(ImageChops.multiply(icon.getchannel("A"), mask))
    badge = _draw_badge(_badge_edge(size, box))
    icon.alpha_composite(badge, _badge_box(size, box)[:2])
    return icon


def _adaptive_foreground(base: Image.Image, size: int, box) -> Image.Image:
    icon = base.convert("RGBA").resize((size, size), Image.LANCZOS)
    badge = _draw_badge(_badge_edge(size, box))
    icon.alpha_composite(badge, _badge_box(size, box)[:2])
    return icon


def _adaptive_monochrome(base: Image.Image, size: int, box) -> Image.Image:
    icon = base.convert("RGBA").resize((size, size), Image.LANCZOS)
    left, top, right, bottom = _badge_box(size, box)
    edge = min(right - left, bottom - top)
    badge = _draw_badge(edge, monochrome=True)

    # Clear a transparent gap around the badge so the themed icon reads as a
    # separate badge instead of merging with the leaf behind it.
    gap = max(1, int(round(size * MONO_BADGE_GAP_RATIO)))
    gap_mask = Image.new("L", (size, size), 0)
    radius = int(round(edge * BADGE_CORNER_RADIUS_RATIO)) + gap
    ImageDraw.Draw(gap_mask).rounded_rectangle(
        (left - gap, top - gap, right + gap, bottom + gap),
        radius=radius,
        fill=255,
    )
    icon.putalpha(ImageChops.subtract(icon.getchannel("A"), gap_mask))
    icon.alpha_composite(badge, (left, top))

    # Visible RGB for previews; Android uses only the alpha channel.
    out = Image.new("RGBA", (size, size), MONO_VISIBLE_RGB + (255,))
    out.putalpha(icon.getchannel("A"))
    return out


def _save(image: Image.Image, path: Path) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    image.save(path, "PNG", optimize=True)


def generate(repo_root: Path) -> None:
    branding = repo_root / "assets" / "branding"
    app_icon = Image.open(branding / "app_icon.png")
    foreground = Image.open(branding / "icon_foreground.png")
    monochrome = Image.open(branding / "icon_monochrome.png")

    dev_dir = branding / "dev"
    _save(_square_with_badge(app_icon, 1024, LEGACY_BADGE_BOX), dev_dir / "app_icon.png")
    _save(
        _adaptive_foreground(foreground, 1024, ADAPTIVE_BADGE_BOX),
        dev_dir / "icon_foreground.png",
    )
    _save(
        _adaptive_monochrome(monochrome, 1024, ADAPTIVE_BADGE_BOX),
        dev_dir / "icon_monochrome.png",
    )

    res = repo_root / "android" / "app" / "src" / "experimental" / "res"
    for density, size in LEGACY_SIZES.items():
        _save(
            _square_with_badge(app_icon, size, LEGACY_BADGE_BOX),
            res / f"mipmap-{density}" / "ic_launcher.png",
        )
        _save(
            _round_with_badge(app_icon, size, LEGACY_BADGE_BOX),
            res / f"mipmap-{density}" / "ic_launcher_round.png",
        )
    for density, size in ADAPTIVE_SIZES.items():
        _save(
            _adaptive_foreground(foreground, size, ADAPTIVE_BADGE_BOX),
            res / f"drawable-{density}" / "ic_launcher_foreground.png",
        )
        _save(
            _adaptive_monochrome(monochrome, size, ADAPTIVE_BADGE_BOX),
            res / f"drawable-{density}" / "ic_launcher_monochrome.png",
        )


def verify(repo_root: Path) -> None:
    res = repo_root / "android" / "app" / "src" / "experimental" / "res"
    failures: list[str] = []

    for density, size in LEGACY_SIZES.items():
        for name in ("ic_launcher.png", "ic_launcher_round.png"):
            path = res / f"mipmap-{density}" / name
            with Image.open(path) as image:
                if image.size != (size, size):
                    failures.append(f"{path}: {image.size} != {(size, size)}")
    for density, size in ADAPTIVE_SIZES.items():
        for name in ("ic_launcher_foreground.png", "ic_launcher_monochrome.png"):
            path = res / f"drawable-{density}" / name
            with Image.open(path) as image:
                if image.size != (size, size):
                    failures.append(f"{path}: {image.size} != {(size, size)}")

    # The dev foreground must contain the orange badge.
    with Image.open(res / "drawable-xxxhdpi" / "ic_launcher_foreground.png") as image:
        rgba = image.convert("RGBA")
        pixels = (
            rgba.get_flattened_data()
            if hasattr(rgba, "get_flattened_data")
            else rgba.getdata()
        )
        orange = sum(
            1
            for r, g, b, a in pixels
            if a > 200 and r > 200 and 60 < g < 160 and b < 80
        )
        if orange < 500:
            failures.append("dev adaptive foreground is missing the orange badge")

    if failures:
        raise SystemExit("Icon verification failed:\n" + "\n".join(failures))
    print("Experimental launcher icons verified.")


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--verify-only",
        action="store_true",
        help="Check the committed resources without regenerating them.",
    )
    args = parser.parse_args(argv)

    repo_root = Path(__file__).resolve().parent.parent
    if not args.verify_only:
        generate(repo_root)
        print("Experimental launcher icons generated.")
    verify(repo_root)
    return 0


if __name__ == "__main__":
    sys.exit(main())
