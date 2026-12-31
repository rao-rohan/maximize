# LiquidSnap

A macOS 14+ menu bar app that joins real third-party windows. Drag one near another and a
glass-like rim bridges the gap; release, and they snap together at the same height.

## Use

| Action | Result |
|---|---|
| Drag a window near another's left, right or bottom edge | A bridge forms; release to snap |
| Pull away before releasing | The bridge stretches and breaks |
| Hold Option while dragging | No snapping. On a snapped window, detaches it |
| Drag a snapped window | The rest of the group follows on release |
| Drag the gap between snapped windows | Resizes the group |
| Click a snapped window's yellow button, or Control-Option-M | Collapses the group into the Dock |
| Control-Option-R | Restores a collapsed group |
| Control-Option-Z | Undoes the last change |

**Tuning…** in the menu has live sliders and copies their values as Swift defaults.

## Setup

Needs Xcode and an Apple Development certificate (Xcode > Settings > Accounts > Manage
Certificates). Set `SIGN_IDENTITY` to choose between several.

    ./scripts/build.sh
    open build/LiquidSnap.app

Ad-hoc signing is refused because macOS can forget permissions between ad-hoc builds.

| Permission | Used for | Without it |
|---|---|---|
| Accessibility | Moving and resizing windows, shortcuts | Nothing works |
| Screen Recording | Animation, and the wallpaper colour in the rim | Windows snap without animation; the rim is plain |

Captures stay in memory. There is no network code.

## Architecture

`Sources/SnapCore` is pure Swift and tested on any platform:

- `ScreenSpace`: the only conversion between top-left and bottom-left coordinates
- `SnapEngine`: which window to join, with hysteresis; `Bridge`: the liquid's shape
- `SnapGroup`: columns and stacks, dividers, minimum sizes
- `CornerRadius`: a window's radius from its transparent corner
- `FrameApplier`: the size-position-size sequence and its failure rules; `Spring`

`Sources/LiquidSnap` is the app:

- `Coordinator`: drags, groups, undo, collapse
- `Stage`: one click-through panel per display; its display link stops when nothing moves
- `RimRenderer`: the Metal distance field
- `WindowCapture`, `AXWindow`, `WindowList`, `WindowEvents`: the system adapters
- `PrivateWindowID`: the only private symbol, looked up at run time, with a fallback
- `DemoDriver`: `LiquidSnap --drive <main> <second> <third>` performs the demo with synthetic
  mouse input against a separately running copy, and checks the windows' real frames

To animate, the app covers the display with a capture of everything except the moving windows,
puts snapshots of those windows on top, and resizes the real ones out of sight. Then it fades out.

## Testing

`swift test` covers `SnapCore`. The workflow `.github/workflows/liquidsnap.yml` runs the real app
on real macOS desktops, performs the whole demo against Finder, TextEdit and Terminal, checks every
window's frame, and uploads a screen recording. It can't judge a Retina or 120 Hz display, several
displays, or how the motion feels under a hand.

## Known limitations

- macOS can stop a dragged window short of the bottom of the screen, so dropping one over the lower
  half of a grouped window also stacks it there.

- Anything playing behind the animation freezes until it ends, for under a second.
- Windows in a group can't follow live while you drag one of them; they catch up on release.
- During a divider drag, windows resize as fast as their apps allow, so slow apps lag.
- The rim is hidden whenever another window covers part of the group.
- Apps that resize in steps (Terminal) can end a few points short of the matched height.
- Corner radius has no public API, so it is measured from each window's capture. The slider
  shifts every measured radius; before the first capture it is used as is.
- macOS 15 and later has its own tiling on Option-drag and at screen edges, which can overlap.
- AX runs on one background queue per app. A developer reported in 2020 that Apple support called
  AX safe only on the main thread (https://developer.apple.com/forums/thread/94878), but there a
  hung app would freeze this one.
