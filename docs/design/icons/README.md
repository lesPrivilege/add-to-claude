# Icons

Add to Claude ships two icons that share one drawing: **an opening quotation mark set down before a text caret.** The conversation is quoted into the composer where you type. Nothing is sent, so nothing in either icon points away. The owner adopted them on 2026-12-03.

| Icon           | Source                                                    |
| -------------- | --------------------------------------------------------- |
| Menu-bar glyph | `native/icons/brand.svg`                                  |
| App icon       | `native/brand/app-icon.svg` → `native/brand/AppIcon.icns` |

- **Glyph.** A template image (black and alpha only) on a 24 grid, drawn at 18 pt by `glyph("brand", size: 18)` in `native/App.swift`. The quotation mark is two filled typographic sixes. The caret is a 1.6 stroke with round caps.
- **App icon.** "Ink": an ink-navy tile with an ivory quotation mark. The peach caret (#FF9F63, in the #FFB27A family) is the only colour, with one soft glow under it. It uses the glyph's 24 grid at 26.4 px per unit, centred on the plate. No Anthropic marks and no clay-orange plate.

## Why a quotation mark

A quotation mark says "these words come from elsewhere". That is what the app does: it carries a ChatGPT conversation into another composer as context. The caret says where the words go, which is the place you type. People know the sign already, but it is not a stock action pictogram (download, share, send, plus), so it stands out in the menu bar. That was the brief: unfamiliar in place, obvious in meaning.

Rejected in the same round, after rendering at 16 and 18 pt:

- the inverted Share mark (an arrow into a tray) from the 8c5add4 polish: it is the Save and Download symbol.
- R1 Calm Arc and R3 Ink on Paper: the owner found them unattractive and their meaning unclear.
- two speech bubbles shaped as a quotation mark: at menu-bar size they read as the letter P.
- the quotation inside a composer field: a box with marks inside reads as the battery beside it.
- a proofreader's insertion caret cut into the composer's lower edge: the notch reads as a goggles bridge.

## Changing them

1. Edit `native/icons/brand.svg` for the glyph; no code change is needed.
2. Edit `native/brand/app-icon.svg` for the app icon, then run `bash scripts/make-app-icon.sh`. It regenerates `native/brand/AppIcon.icns` and `artifacts/app-icon.png` (the README's header image).
3. Rebuild (`bash scripts/build-macos.sh`) and look at the real menu bar, light and dark, and the Dock.

## Further reading

- [grammar.md](grammar.md): the rules both icons follow (stroke, canvas, colour, light, small-size tests).
- [ref/](ref/): neutral reference glyphs drawn for this project, used to match the glyph's weight.
- History: the first round (D1–D3), R1–R3 and [their refinement](../../archive/design-icons/refine.md), the reference sources and the reference board are in [../../archive/design-icons/](../../archive/design-icons/README.md).
