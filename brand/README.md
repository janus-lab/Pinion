# Pinion's brand kit

![The kit at a glance](brand-kit.png)

Everything here is made by `Scripts/brand-kit.py` from the app icon's own
layers in `Play.icon`, so the kit and the icon can't drift apart. Change the
icon or the script, then run it again:

```sh
pip install pillow resvg-py fonttools
python3 Scripts/brand-kit.py
```

## Screenshots

`Scripts/frame-screenshots.py` frames screenshots of Pinion on the kit's
background, for the readme and the social preview. Take each with
`screencapture -iW name.png` and a click on Pinion's window, then:

```sh
python3 Scripts/frame-screenshots.py library.png album.png player.png
```

The first is immersive mode's library with the player and Up Next, the
second an album's page with lyrics, the third the compact player. The
screenshots stay out of the repository; the framed JPEGs go in.

## The mark

Pinion's icon is Cog's: a gray gear around a sunlit ball with a play
symbol. A small pinion gear with an orange hub meshes with it, as Pinion
works with Cog's engine.

| File | For |
| --- | --- |
| `pinion-icon.svg`, `pinion-icon-{1024,512,256,128,64}.png` | The app icon on its light tile, with macOS's margins and shadow |
| `pinion-icon-dark.svg`, `pinion-icon-dark-512.png` | The same on a dark tile |
| `pinion-mark.svg`, `pinion-mark-512.png` | The gears and the ball alone, for a background of your own |
| `pinion-wordmark-on-light.svg`/`.png`, `…-on-dark` | "Pinion", set in Nunito ExtraBold |
| `pinion-lockup-on-light.svg`/`.png`, `…-on-dark` | The icon and the wordmark side by side |
| `pinion-banner-light.png`, `pinion-banner-dark.png` | The readme's header |
| `social-preview-screenshot.jpg` | GitHub's social preview (Settings → General → Social preview), with a screenshot |
| `social-preview.png` | The same without a screenshot |
| `screenshots/` | The readme's screenshots, framed |
| `dmg/background.png`, `dmg/background@2x.png` | The disk image's window, used by `Scripts/make-dmg.sh` |

The icon here is drawn flat, from the layers. On macOS 26 and later, the
system renders the same layers in Liquid Glass.

- Leave space around the mark of at least a quarter of its width.
- Use the on-light versions on light backgrounds and the on-dark versions on
  dark ones. Don't recolor the gears or the ball, stretch the mark, or set
  the wordmark in another typeface.

## Colors

| Name | Hex | Use |
| --- | --- | --- |
| Pinion Orange | `#FFA500` | Accents, links, the byline |
| Sunlight | `#FFE500` | The ball's light; sparingly |
| Gear Gray | `#AEAEAE` | The gears |
| Ink | `#1D1D1F` | Text on light |
| Paper | `#F5F5F7` | Light backgrounds |
| Night | `#111113` | Dark backgrounds |

## Type

[Nunito](https://github.com/googlefonts/nunito), ExtraBold for the
wordmark and SemiBold for text, under the SIL Open Font License 1.1. In the
app itself, Pinion uses the system's SF Pro Rounded, which Nunito resembles.
The SVGs carry their text as outlines and need no font.

## Credits

The icon's gear, ball and play symbol come from Cog's icon, by Cog's
authors, and are distributed with Pinion under the GNU General Public
License, version 2, as the rest of Cog is.
