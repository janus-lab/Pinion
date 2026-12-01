#!/usr/bin/env python3
#
# Frames screenshots of Pinion for the readme and GitHub's social preview, on
# the brand kit's dark background. Take them on a Mac with
#
#     screencapture -iW library.png
#
# and click Pinion's window, which keeps the window's shadow. Then
#
#     python3 Scripts/frame-screenshots.py library.png album.png player.png
#
# makes brand/screenshots/pinion-library.jpg from the first (immersive mode's
# library, with the player and Up Next), pinion-album-and-player.jpg from the
# other two (an album's page, and the compact player) side by side, and
# brand/social-preview-screenshot.jpg. The screenshots themselves stay out of
# the repository; only the framed images, as JPEG to keep them small, go in.
#
# Needs what Scripts/brand-kit.py needs: pip install pillow resvg-py fonttools

import importlib.util
import io
import os
import sys

import resvg_py
from PIL import Image, ImageCms

# Loading brand-kit.py as a module would leave a __pycache__ in Scripts.
sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("brand_kit", os.path.join(HERE, "brand-kit.py"))
kit = importlib.util.module_from_spec(spec)
spec.loader.exec_module(kit)

SHOTS = os.path.join(kit.OUT, "screenshots")


def load(path):
	"""A screenshot in sRGB: the Mac saves them in the display's color space,
	which read as sRGB looks washed out."""
	image = Image.open(path)
	icc = image.info.get("icc_profile")
	image = image.convert("RGBA")
	if icc:
		alpha = image.getchannel("A")
		source = ImageCms.ImageCmsProfile(io.BytesIO(icc))
		image = ImageCms.profileToProfile(image.convert("RGB"), source, ImageCms.createProfile("sRGB"),
		                                  renderingIntent=ImageCms.Intent.PERCEPTUAL, outputMode="RGB")
		image.putalpha(alpha)
	return image


def render(svg, width, height):
	png = bytes(resvg_py.svg_to_bytes(svg_string=svg, width=width, height=height))
	return Image.open(io.BytesIO(png)).convert("RGBA")


def backdrop(width, height):
	defs, rects = kit.background(width, height, dark=True)
	return render(f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {width} {height}" width="{width}" height="{height}"><defs>{defs}</defs>{rects}</svg>', width, height)


def scaled(shot, height):
	return shot.resize((round(shot.width * height / shot.height), height), Image.LANCZOS)


def save_jpeg(image, path):
	os.makedirs(os.path.dirname(path), exist_ok=True)
	# No chroma subsampling, which would blur the accent-colored text.
	image.convert("RGB").save(path, quality=86, subsampling=0, optimize=True, progressive=True)
	print(f"{os.path.relpath(path, kit.ROOT)}: {image.width}×{image.height}, {os.path.getsize(path) // 1024} KB")


def framed(shots, height, margin, gap):
	"""The screenshots side by side on the background, the tallest as tall as
	height and the others centered beside it, at their true sizes. Their
	shadows are part of them, so the margin can be small."""
	factor = height / max(shot.height for shot in shots)
	shots = [scaled(shot, round(shot.height * factor)) for shot in shots]
	width = sum(shot.width for shot in shots) + gap * (len(shots) - 1) + margin * 2
	image = backdrop(width, height + margin * 2)
	x = margin
	for shot in shots:
		image.alpha_composite(shot, (x, margin + (height - shot.height) // 2))
		x += shot.width + gap
	return image


def social(shot):
	"""1280 by 640: the icon, the name and the tagline at the left, the
	window at the right."""
	width, height = 1280, 640
	lines = ["A music player for Mac", "for libraries that", "live in folders"]
	parts = [kit.icon_group(56, 110, 150, dark=True)]
	words, _ = kit.text_path("Pinion", 800, 104, x=72, y=360, tracking=-2)
	parts.append(f'<path d="{words}" fill="#FFFFFF"/>')
	for index, line in enumerate(lines):
		path, _ = kit.text_path(line, 600, 32, x=76, y=420 + index * 42)
		parts.append(f'<path d="{path}" fill="{kit.MUTED_ON_DARK}"/>')
	byline, _ = kit.text_path(kit.BYLINE, 700, 26, x=76, y=566)
	parts.append(f'<path d="{byline}" fill="{kit.ORANGE}"/>')
	defs, rects = kit.background(width, height, dark=True)
	image = render(f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {width} {height}" width="{width}" height="{height}"><defs>{defs}</defs>{rects}{"".join(parts)}</svg>', width, height)
	window = scaled(shot, 600)
	image.alpha_composite(window, (width - window.width - 14, 20))
	return image


def main():
	if len(sys.argv) != 4:
		sys.exit("Usage: frame-screenshots.py library.png album.png player.png")
	library, album, player = (load(path) for path in sys.argv[1:])
	save_jpeg(framed([library], 1240, 40, 0), os.path.join(SHOTS, "pinion-library.jpg"))
	save_jpeg(framed([album, player], 1100, 40, 40), os.path.join(SHOTS, "pinion-album-and-player.jpg"))
	save_jpeg(social(library), os.path.join(kit.OUT, "social-preview-screenshot.jpg"))


if __name__ == "__main__":
	main()
