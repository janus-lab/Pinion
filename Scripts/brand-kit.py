#!/usr/bin/env python3
"""Pinion's brand kit, made from the app icon's own layers (Play.icon).

Writes brand/: the icon and the mark as SVG and PNG, the wordmark and the
lockups for light and dark backgrounds, the readme banners, GitHub's social
preview, the disk image's background and a sheet showing it all. Text is
set in Nunito (SIL Open Font License) and turned into outlines, so the SVGs
need no font.

    pip install pillow resvg-py fonttools
    python3 Scripts/brand-kit.py

Nunito is downloaded once into ~/.cache/pinion-brand.
"""

import io
import math
import os
import re
import urllib.request

import resvg_py
from fontTools.pens.svgPathPen import SVGPathPen
from fontTools.pens.transformPen import TransformPen
from fontTools.ttLib import TTFont
from fontTools.varLib import instancer
from PIL import Image, ImageChops

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ICON = os.path.join(ROOT, "Play.icon", "Assets")
OUT = os.path.join(ROOT, "brand")
CACHE = os.path.expanduser("~/.cache/pinion-brand")
NUNITO_URL = "https://raw.githubusercontent.com/google/fonts/main/ofl/nunito/Nunito%5Bwght%5D.ttf"

# The palette, from the icon: the ball and the pinion's hub go from sunlight
# to orange; the gears are a quiet gray.
ORANGE = "#FFA500"
SUNLIGHT = "#FFE500"
GEAR = "#AEAEAE"
INK = "#1D1D1F"
PAPER = "#F5F5F7"
NIGHT = "#111113"
MUTED_ON_LIGHT = "#6E6E73"
MUTED_ON_DARK = "#A1A1A6"

TAGLINE = "A music player for Mac for libraries that live in folders"
BYLINE = "Built on Cog"


# MARK: Text as outlines

_fonts = {}


def font(weight):
	if weight not in _fonts:
		os.makedirs(CACHE, exist_ok=True)
		path = os.path.join(CACHE, "Nunito.ttf")
		if not os.path.exists(path):
			urllib.request.urlretrieve(NUNITO_URL, path)
		_fonts[weight] = instancer.instantiateVariableFont(TTFont(path), {"wght": weight})
	return _fonts[weight]


def text_path(text, weight, size, x=0.0, y=0.0, tracking=0.0, anchor="start"):
	"""An SVG path drawing `text` with its baseline at `y`, and its width."""
	f = font(weight)
	glyphs = f.getGlyphSet()
	cmap = f.getBestCmap()
	scale = size / f["head"].unitsPerEm
	names = [cmap.get(ord(c), ".notdef") for c in text]
	advances = [glyphs[n].width * scale + tracking for n in names]
	width = sum(advances) - (tracking if names else 0)
	if anchor == "middle":
		x -= width / 2
	elif anchor == "end":
		x -= width
	pen = SVGPathPen(glyphs)
	cursor = x
	for name, advance in zip(names, advances):
		glyphs[name].draw(TransformPen(pen, (scale, 0, 0, -scale, cursor, y)))
		cursor += advance
	return pen.getCommands(), width


# MARK: The icon's layers

def layer(name, prefix):
	"""The inside of one of the icon's layer SVGs (a 1024-point canvas), with
	its ids made unique."""
	with open(os.path.join(ICON, name), encoding="utf-8") as handle:
		svg = handle.read()
	start = svg.index(">", svg.index("<svg")) + 1
	inner = svg[start:svg.rindex("</svg>")]
	inner = re.sub(r'id="([^"]+)"', lambda m: f'id="{prefix}-{m.group(1)}"', inner)
	return re.sub(r"url\(#([^)]+)\)", lambda m: f"url(#{prefix}-{m.group(1)})", inner)


# Bottom to top, as in icon.json: the gears, the ball with the pinion's hub,
# the play glyph. Each group is drawn at 0.84 of the canvas.
GROUPS = [
	(["Cog 2.svg", "Pinion.svg"], "neutral"),
	(["Ellipse 2.svg", "PinionHub.svg"], "color"),
	(["PlayGlyph.svg"], "color"),
]


def artwork(shadows=True):
	"""The icon's artwork on its 1024-point canvas, without a background."""
	defs = []
	body = []
	for index, (files, shadow) in enumerate(GROUPS):
		content = "".join(layer(f, f"g{index}l{n}") for n, f in enumerate(files))
		attribute = ""
		if shadows:
			color = "#000000" if shadow == "neutral" else "#B86A00"
			opacity = 0.22 if shadow == "neutral" else 0.28
			defs.append(f'<filter id="shadow{index}" x="-20%" y="-20%" width="140%" height="140%">'
			            f'<feDropShadow dx="0" dy="10" stdDeviation="12" flood-color="{color}" flood-opacity="{opacity}"/></filter>')
			attribute = f' filter="url(#shadow{index})"'
		body.append(f'<g transform="translate(512 512) scale(0.84) translate(-512 -512)"{attribute}>{content}</g>')
	return "".join(defs), "".join(body)


def squircle(size, inset):
	"""macOS's continuous-cornered icon shape: a superellipse."""
	n = 5.0
	half = (size - 2 * inset) / 2
	center = size / 2
	points = []
	for step in range(360):
		t = 2 * math.pi * step / 360
		c, s = math.cos(t), math.sin(t)
		x = center + half * math.copysign(abs(c) ** (2 / n), c)
		y = center + half * math.copysign(abs(s) ** (2 / n), s)
		points.append(f"{x:.2f},{y:.2f}")
	return "M" + " L".join(points) + " Z"


def icon_svg(dark=False):
	"""The app icon as the Finder shows it on macOS before Liquid Glass: the
	artwork on a light (or dark) tile, with Apple's margins and shadow."""
	defs, body = artwork()
	shape = squircle(1024, 100)
	top, bottom = ("#333337", "#1E1E21") if dark else ("#FFFFFF", "#E4E4EA")
	edge = "#FFFFFF" if dark else "#000000"
	return f'''<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" width="1024" height="1024">
<defs>{defs}
<linearGradient id="tile" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="{top}"/><stop offset="1" stop-color="{bottom}"/></linearGradient>
<filter id="drop" x="-20%" y="-20%" width="140%" height="140%"><feDropShadow dx="0" dy="12" stdDeviation="14" flood-color="#000" flood-opacity="0.28"/></filter>
<clipPath id="clip"><path d="{shape}"/></clipPath>
</defs>
<path d="{shape}" fill="url(#tile)" filter="url(#drop)"/>
<g clip-path="url(#clip)"><g transform="translate(100 100) scale(0.8046875)">{body}</g></g>
<path d="{shape}" fill="none" stroke="{edge}" stroke-opacity="0.08" stroke-width="2"/>
</svg>'''


def mark_svg():
	"""The artwork alone, for places that have a background of their own."""
	defs, body = artwork()
	return f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="40 40 944 944" width="944" height="944"><defs>{defs}</defs>{body}</svg>'


def icon_group(x, y, size, dark=False):
	"""The icon, placed at (x, y) and `size` points wide, inside another SVG."""
	inner = icon_svg(dark)
	inner = inner[inner.index(">") + 1:inner.rindex("</svg>")]
	prefix = f"i{int(x)}x{int(y)}"
	inner = re.sub(r'id="([^"]+)"', lambda m: f'id="{prefix}-{m.group(1)}"', inner)
	inner = re.sub(r"url\(#([^)]+)\)", lambda m: f"url(#{prefix}-{m.group(1)})", inner)
	return f'<g transform="translate({x} {y}) scale({size / 1024})">{inner}</g>'


# MARK: Pieces

def wordmark_svg(on_dark):
	d, width = text_path("Pinion", 800, 200, x=0, y=200, tracking=-4)
	color = "#FFFFFF" if on_dark else INK
	return f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="-6 30 {width + 12:.0f} 230" width="{width + 12:.0f}" height="230"><path d="{d}" fill="{color}"/></svg>'


def lockup_svg(on_dark):
	words, width = text_path("Pinion", 800, 220, x=300, y=228, tracking=-4)
	color = "#FFFFFF" if on_dark else INK
	total = 300 + width + 20
	return (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {total:.0f} 300" width="{total:.0f}" height="300">'
	        f'{icon_group(-10, -10, 320, dark=on_dark)}<path d="{words}" fill="{color}"/></svg>')


def background(width, height, dark, glow=True):
	base = NIGHT if dark else PAPER
	lift = "#1C1C1F" if dark else "#FFFFFF"
	glow_color = ORANGE
	glow_opacity = 0.10 if dark else 0.12
	parts = [f'<linearGradient id="bg" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="{lift}"/><stop offset="1" stop-color="{base}"/></linearGradient>']
	if glow:
		parts.append(f'<radialGradient id="glow" cx="0.22" cy="0.5" r="0.6"><stop offset="0" stop-color="{glow_color}" stop-opacity="{glow_opacity}"/>'
		             f'<stop offset="1" stop-color="{glow_color}" stop-opacity="0"/></radialGradient>')
	rects = f'<rect width="{width}" height="{height}" fill="url(#bg)"/>'
	if glow:
		rects += f'<rect width="{width}" height="{height}" fill="url(#glow)"/>'
	return "".join(parts), rects


def banner_svg(dark):
	"""The readme's header: the lockup and the tagline."""
	width, height = 1600, 440
	defs, rects = background(width, height, dark)
	words, _ = text_path("Pinion", 800, 150, x=500, y=228, tracking=-3)
	tagline, _ = text_path(TAGLINE, 600, 40, x=504, y=300)
	byline, _ = text_path(BYLINE, 700, 30, x=504, y=352)
	text = "#FFFFFF" if dark else INK
	muted = MUTED_ON_DARK if dark else MUTED_ON_LIGHT
	return (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {width} {height}" width="{width}" height="{height}"><defs>{defs}</defs>{rects}'
	        f'{icon_group(140, 60, 320, dark=dark)}<path d="{words}" fill="{text}"/><path d="{tagline}" fill="{muted}"/><path d="{byline}" fill="{ORANGE}"/></svg>')


def social_svg():
	"""GitHub's social preview, 1280 by 640, on dark: it is shown on others'
	pages, light and dark."""
	width, height = 1280, 640
	defs, rects = background(width, height, dark=True)
	words, _ = text_path("Pinion", 800, 140, x=width / 2, y=438, tracking=-3, anchor="middle")
	tagline, _ = text_path(TAGLINE, 600, 34, x=width / 2, y=502, anchor="middle")
	byline, _ = text_path("Albums · Artists · Folders · Up Next · Lyrics  —  built on Cog", 700, 24, x=width / 2, y=556, anchor="middle")
	return (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {width} {height}" width="{width}" height="{height}"><defs>{defs}</defs>{rects}'
	        f'{icon_group(width / 2 - 150, 36, 300, dark=True)}<path d="{words}" fill="#FFFFFF"/><path d="{tagline}" fill="{MUTED_ON_DARK}"/>'
	        f'<path d="{byline}" fill="{ORANGE}"/></svg>')


# The disk image's window: 660 by 400 points, Pinion at (170, 190), the
# Applications folder at (490, 190), as Scripts/make-dmg.sh puts them.
DMG_SIZE = (660, 400)


def dmg_svg():
	width, height = DMG_SIZE
	defs, rects = background(width, height, dark=False, glow=False)
	arrow = (f'<path d="M262 190 L388 190" stroke="{ORANGE}" stroke-width="6" stroke-linecap="round"/>'
	         f'<path d="M370 172 L392 190 L370 208" fill="none" stroke="{ORANGE}" stroke-width="6" stroke-linecap="round" stroke-linejoin="round"/>')
	hint, _ = text_path("Drag Pinion to Applications to install it", 700, 17, x=width / 2, y=330, anchor="middle")
	small, _ = text_path("Then open it from Applications. The first time, macOS asks you to confirm.", 600, 12.5, x=width / 2, y=356, anchor="middle")
	return (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {width} {height}" width="{width}" height="{height}"><defs>{defs}</defs>{rects}'
	        f'{arrow}<path d="{hint}" fill="{INK}"/><path d="{small}" fill="{MUTED_ON_LIGHT}"/></svg>')


def swatch(x, y, color, name, on_dark):
	label, _ = text_path(name, 700, 22, x=x, y=y + 150)
	code, _ = text_path(color, 600, 18, x=x, y=y + 176)
	text = "#FFFFFF" if on_dark else INK
	muted = MUTED_ON_DARK if on_dark else MUTED_ON_LIGHT
	return (f'<rect x="{x}" y="{y}" width="160" height="116" rx="22" fill="{color}" stroke="#000" stroke-opacity="0.08"/>'
	        f'<path d="{label}" fill="{text}"/><path d="{code}" fill="{muted}"/>')


def card(x, y, width, height, dark):
	fill = NIGHT if dark else "#FFFFFF"
	return f'<rect x="{x}" y="{y}" width="{width}" height="{height}" rx="28" fill="{fill}" stroke="#000" stroke-opacity="{0 if dark else 0.06}"/>'


def placed(svg, x, y, scale, prefix):
	inner = svg[svg.index(">") + 1:svg.rindex("</svg>")]
	inner = re.sub(r'id="([^"]+)"', lambda m: f'id="{prefix}-{m.group(1)}"', inner)
	inner = re.sub(r"url\(#([^)]+)\)", lambda m: f"url(#{prefix}-{m.group(1)})", inner)
	return f'<g transform="translate({x} {y}) scale({scale})">{inner}</g>'


def sheet_svg():
	"""Everything at a glance."""
	width, height = 1600, 1240
	title, _ = text_path("Pinion brand kit", 800, 56, x=80, y=120)
	note, _ = text_path("Icon, mark, wordmark and colors, from the app icon's own layers. Type: Nunito ExtraBold and SemiBold.", 600, 24, x=82, y=164)
	parts = [f'<rect width="{width}" height="{height}" fill="{PAPER}"/>', f'<path d="{title}" fill="{INK}"/>', f'<path d="{note}" fill="{MUTED_ON_LIGHT}"/>']
	# The icon at its sizes, on light and on dark.
	parts.append(card(80, 210, 700, 300, False))
	parts.append(card(820, 210, 700, 300, True))
	for dark, left in ((False, 120), (True, 860)):
		x = left
		for size in (220, 110, 56, 32):
			parts.append(icon_group(x, 250 + (220 - size) / 2, size, dark=dark))
			x += size + 40
	# The lockups.
	parts.append(card(80, 550, 700, 260, False))
	parts.append(card(820, 550, 700, 260, True))
	parts.append(placed(lockup_svg(False), 130, 590, 0.6, "lockup-light"))
	parts.append(placed(lockup_svg(True), 870, 590, 0.6, "lockup-dark"))
	# The mark alone, and the colors.
	parts.append(placed(mark_svg(), 80, 870, 260 / 944, "mark"))
	x = 400
	for color, name in ((ORANGE, "Pinion Orange"), (SUNLIGHT, "Sunlight"), (GEAR, "Gear Gray"), (INK, "Ink"), (PAPER, "Paper"), (NIGHT, "Night")):
		parts.append(swatch(x, 900, color, name, False))
		x += 190
	return f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {width} {height}" width="{width}" height="{height}">{"".join(parts)}</svg>'


# MARK: Writing

def write_svg(name, svg):
	with open(os.path.join(OUT, name), "w", encoding="utf-8") as handle:
		handle.write(svg)


def write_png(name, svg, width, height=None, dithered=False):
	png = bytes(resvg_py.svg_to_bytes(svg_string=svg, width=width, height=height or width))
	image = Image.open(io.BytesIO(png)).convert("RGBA")
	# Only where dark gradients would show bands: noise costs PNGs their
	# compression.
	if dithered:
		image = dither(image)
	image.save(os.path.join(OUT, name), optimize=True)


def dither(image):
	"""A faint noise, a level or two, so that gradients show no bands."""
	red, green, blue, alpha = image.split()
	noisy = []
	for index, channel in enumerate((red, green, blue)):
		noise = Image.effect_noise(image.size, 1.1)
		noisy.append(ImageChops.add(channel, noise, scale=1.0, offset=-128))
	return Image.merge("RGBA", (*noisy, alpha))


def main():
	os.makedirs(os.path.join(OUT, "dmg"), exist_ok=True)
	icon = icon_svg()
	write_svg("pinion-icon.svg", icon)
	for size in (1024, 512, 256, 128, 64):
		write_png(f"pinion-icon-{size}.png", icon, size)
	icon_dark = icon_svg(dark=True)
	write_svg("pinion-icon-dark.svg", icon_dark)
	write_png("pinion-icon-dark-512.png", icon_dark, 512, dithered=True)
	mark = mark_svg()
	write_svg("pinion-mark.svg", mark)
	write_png("pinion-mark-512.png", mark, 512)
	for on_dark, suffix in ((False, "on-light"), (True, "on-dark")):
		words = wordmark_svg(on_dark)
		write_svg(f"pinion-wordmark-{suffix}.svg", words)
		w = int(re.search(r'width="(\d+)"', words).group(1))
		write_png(f"pinion-wordmark-{suffix}.png", words, w * 2, 460)
		lockup = lockup_svg(on_dark)
		write_svg(f"pinion-lockup-{suffix}.svg", lockup)
		w = int(re.search(r'width="(\d+)"', lockup).group(1))
		write_png(f"pinion-lockup-{suffix}.png", lockup, w * 2, 600)
	write_png("pinion-banner-light.png", banner_svg(False), 1600, 440)
	write_png("pinion-banner-dark.png", banner_svg(True), 1600, 440)
	write_png("social-preview.png", social_svg(), 1280, 640)
	dmg = dmg_svg()
	write_png("dmg/background.png", dmg, DMG_SIZE[0], DMG_SIZE[1])
	write_png("dmg/background@2x.png", dmg, DMG_SIZE[0] * 2, DMG_SIZE[1] * 2)
	write_png("brand-kit.png", sheet_svg(), 1600, 1240)


if __name__ == "__main__":
	main()
