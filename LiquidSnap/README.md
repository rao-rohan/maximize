# LiquidSnap

A macOS 14+ menu bar app that makes windows, files, the Dock and the menu bar flow. Drag one window
near another and a glass-like rim bridges the gap; let go, and they are joined.

[PARITY.md](PARITY.md) lists every feature and whether it has been tested.

## Use

**Windows**

| Action | Result |
|---|---|
| Drag a window near another's edge, slow down, let go | They join. Moving on breaks the bridge |
| Drag a joined window | The others come along |
| Hold Command (or Option) and drag one away | It is free and gets its old size back. Let go close by, it goes back |
| Drag the glass between two, or around them all | Resizes them |
| Double-click the glass | Parts them all |
| Point at the glass | Name, layouts and other frames |
| Right-click the glass | Save as a frame, layouts |
| Yellow button | They melt into the Dock; a click on the icon brings them back |
| Control-Option-Z / M / R | Undo / into the Dock / back out |

**With the shortcut** (double-tap Option, or your own keys), point at:

- a file: crop, convert, shrink, trim, sign and more. The original is never written over
- a folder: what is inside, to go through or drag out
- an app in the Dock: its windows
- the edge of the screen: screenshots that landed there
- a menu bar icon: a line about it

**While holding a file**: rest on a folder and steer through its columns, or on an app in the Dock
to drop into any of its windows (off at first).

Catching screenshots and putting menu bar apps under one arrow are off at first.

## Download

Test versions are under [Releases](https://github.com/rao-rohan/maximize/releases). They aren't checked
by Apple, so macOS asks before the first start; [TESTING.md](TESTING.md) says what to do, and what is
worth trying. A new version needs its permissions switched off and on again.

To make one, raise the version in `Support/Info.plist` and push.
`.github/workflows/liquidsnap-release.yml` builds it, tries that same file on macOS 15, 26 and 27, and
publishes it only if that works.

## Setup

Needs Xcode and an Apple Development certificate (Xcode > Settings > Accounts > Manage
Certificates). Set `SIGN_IDENTITY` to choose between several.

    ./scripts/build.sh
    open build/LiquidSnap.app

Ad-hoc signing is refused because macOS can forget permissions between ad-hoc builds.
Building with Xcode 26 or later is needed for the Liquid Glass looks.

| Permission | Used for | Without it |
|---|---|---|
| Accessibility | What is under the pointer, moving windows, the shortcut | Nothing works |
| Screen Recording | Still pictures of windows as they move | No pictures; windows join without animation |
| Files & Folders | New files next to yours, screenshots, AirDrops | Not in those folders |
| Calendars | Next meeting on the clock | Only the date |
| Location | Name of the Wi-Fi network | Only its strength |
| Menu bar switches (macOS 26 and later) | Menu bar apps under one arrow. Asked for in an open panel, already in the right folder | The icons stay in the bar; their menus still open from the arrow |
| Automation | The song in Music or Spotify; Pages, Numbers, Keynote to PDF | Not offered |

Only the first is needed. The app has no network code. Window captures stay in memory. It does keep
on this Mac: settings, saved frames, your signature, the words found in caught screenshots (to
search them), and a short log without names or contents at `~/Library/Logs/LiquidSnap.log`.

## Architecture

`Sources/SnapCore` is pure Swift, tested on any platform: coordinates (`ScreenSpace`), which window to
join (`SnapEngine`, `Bridge`), groups and layouts (`SnapGroup`), applying frames (`FrameApplier`),
springs, saved frames, preferences, and the rules for the Dock, folders, edits, edge and menu bar.

`Sources/LiquidSnap` is the app:

- `AppController`, `SettingsView`: menu, settings, welcome guide
- `Pointer`, `HotKey`, `FileDrag`: input
- `Coordinator`: joining and undo, with an extension each for the glass strips (`+Dividers`), names,
  layouts and frames (`+Groups`), and melting (`+Dock`). `Stage` and `RimRenderer` (Metal) draw it
- `MorphPanel`, `Glass`: springing drops of glass, used by everything below
- `DockPicker`, `FolderColumns`, `EditPanel`, `EdgeShelf`, `MenuBar`: one file per place
- `BarApps`, `SwitchFolder`: menu bar apps under the arrow, and macOS's switches for their icons
- `PhotoEdits`, `MediaEdits`, `PDFEdits`, `FileWork`, `Scripts`: work on files
- `WindowCapture`, `AXWindow`, `WindowList`, `WindowEvents`: system adapters
- `PrivateWindowID`: the only private symbol, looked up at run time, with a fallback
- `QuickLook`: the system's preview, for the edge and the columns
- `Testing`: what the runs on a real Mac use. It is left out unless `LIQUIDSNAP_DRIVE=1` is set when building

To animate, the app covers the display with a capture of everything except the moving windows, puts
snapshots of those windows on top, and resizes the real ones out of sight. Then it fades out.

Words in the code are the English ones; `Support/Languages` has the rest.
`scripts/check-strings.py` fails the build if one is missing.

## Testing

`swift test` covers `SnapCore`. `.github/workflows/liquidsnap.yml` runs the real app on real macOS
desktops with synthetic mouse and keyboard input, checks windows and files, and uploads recordings.
Those Macs have one display at 1x and 60 Hz, so Retina, 120 Hz and several displays are untested.

## Known limitations

- macOS can stop a dragged window short of the bottom of the screen, so dropping one over the lower
  half of a joined window also stacks it there.
- Anything playing behind an animation freezes until it ends, for under a second.
- Windows resize as fast as their apps allow, so slow apps lag behind the glass.
- The rim is hidden while another window covers part of the group.
- Apps that resize in steps (Terminal) can end a few points short.
- Corner radius has no public API, so it is measured from each window's capture. The tuning slider
  shifts every measured radius.
- macOS 15 and later has its own tiling on Option-drag and at screen edges, which can overlap.
- On macOS 26 and later the arrow turns macOS's own *Allow in the Menu Bar* switches off and on. Apple
  doesn't document the file they are in, so an update can break this; the icons then stay in the bar.
  If LiquidSnap is killed rather than quit, they come back the next time it runs, or in System
  Settings > Menu Bar.
- On macOS 15 the system never returns a picture of a minimized window, so
  the Dock previews show how it last looked there, or the app's icon if it was never shown before.
  macOS 26 and 27 return them.
- Once in about 24 automated runs, on macOS 27, dragging files stopped working in every app after the
  first drag onto a folder, until LiquidSnap was started again. The app now introduces itself to macOS
  as a drop target at launch instead of during that drag. That is the likely cause, not a proven one.
- Double-tapping Control is also macOS's shortcut for Dictation. Choosing it here means switching
  that off in System Settings > Keyboard.
- Melting needs the Dock at the bottom and showing.
- Reading a screenshot's words takes from a few seconds to over half a minute on an old Mac.
- AX runs on one background queue per app. A developer reported in 2020 that Apple support called
  AX safe only on the main thread (https://developer.apple.com/forums/thread/94878), but there a
  hung app would freeze this one.
