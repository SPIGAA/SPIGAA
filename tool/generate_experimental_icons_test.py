#!/usr/bin/env python3
"""Tests for the Experimental launcher-icon generator (stdlib unittest)."""

from __future__ import annotations

import os
import sys
import unittest
from pathlib import Path

sys.path.insert(0, os.path.dirname(__file__))

import generate_experimental_icons as icons  # noqa: E402

REPO_ROOT = Path(__file__).resolve().parent.parent


class BadgeTests(unittest.TestCase):
    def test_color_badge_has_orange_and_white(self):
        badge = icons._draw_badge(100).convert("RGBA")
        pixels = badge.get_flattened_data()
        orange = sum(
            1 for r, g, b, a in pixels if a > 200 and r > 200 and 60 < g < 160 and b < 80
        )
        white = sum(
            1 for r, g, b, a in pixels if a > 200 and r > 240 and g > 240 and b > 240
        )
        self.assertGreater(orange, 500)
        self.assertGreater(white, 100)

    def test_monochrome_badge_is_a_silhouette_with_a_d_hole(self):
        alpha = icons._draw_badge(100, monochrome=True).getchannel("A")

        # A pixel on the "D" stroke (white in the coloured badge) is a hole.
        self.assertEqual(alpha.getpixel((35, 32)), 0)
        # Pixels inside the rounded square but outside the glyph stay opaque.
        self.assertEqual(alpha.getpixel((50, 10)), 255)
        self.assertEqual(alpha.getpixel((50, 50)), 255)
        # Outside the rounded square is transparent.
        self.assertEqual(alpha.getpixel((0, 0)), 0)

    def test_badge_box_is_within_adaptive_safe_zone_after_inset(self):
        left, top, right, bottom = icons.ADAPTIVE_BADGE_BOX
        inset = 0.16
        span = 1 - 2 * inset
        mapped = (
            inset + span * left,
            inset + span * top,
            inset + span * right,
            inset + span * bottom,
        )
        for value in mapped:
            self.assertGreaterEqual(value, 1 / 6 - 1e-9)
            self.assertLessEqual(value, 5 / 6 + 1e-9)


class ResourceTests(unittest.TestCase):
    def test_committed_resources_verify(self):
        icons.verify(REPO_ROOT)

    def test_dev_masters_exist(self):
        for name in ("app_icon.png", "icon_foreground.png", "icon_monochrome.png"):
            path = REPO_ROOT / "assets" / "branding" / "dev" / name
            self.assertTrue(path.is_file(), path)


if __name__ == "__main__":
    unittest.main()
