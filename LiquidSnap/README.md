# LiquidSnap

A macOS 14+ menu bar app that will join and snap real third-party windows with a liquid rim.
**Current state: Milestone 0 only**, a test harness for the snapshot handoff. There is no menu bar
app, rim, drag detection or snapping yet.

> The macOS code was written on Linux. `SnapCore` was compiled and tested there. The
> `HandoffSpike` target has never been compiled against Apple's SDK or run.

## Setup

You need Xcode 15.3 or later and an Apple Development certificate (Xcode > Settings > Accounts >
Manage Certificates).

    ./scripts/build-spike.sh
    open build/HandoffSpike.app

The script runs the tests, builds, and signs. It uses the first Apple Development certificate, or
the one named in `SIGN_IDENTITY`. It refuses ad-hoc signing because macOS can forget permissions
between ad-hoc builds.

## Permissions

| Permission | Used for | Without it |
|---|---|---|
| Accessibility | Listing, moving and resizing windows | Nothing works |
| Screen Recording | The snapshot and the background behind it | Windows move without animation |

Quit and reopen after allowing Screen Recording. Captures stay in memory. There is no network code.

## Milestone 0 test

1. Open Safari, Chrome, Notes, Terminal and an Electron app, with one window each on one display.
   Keep the anchor window (Safari, say) under half the display's width.
2. Click **Refresh**. Set **Next to** to Safari and **Move** to Chrome.
3. Click **Run 5 times** in Reflow mode, then again in Stretch mode. Use **Restore** between them.
4. Repeat with each other app as **Move**, then once with Safari as **Move**.
5. Click **Copy Results** and paste the table back.

Watch for:

- **Start:** does anything jump when the snapshot appears, especially the shadow?
- **Motion:** which mode looks better? Is the real window ever visible behind the snapshot?
- **End:** do the corners, shadow or text jump in the crossfade?

Failure tests:

- Turn Screen Recording off: the window should move without animation.
- Turn Reduce Motion on: it should fade without moving.
- Run `kill -STOP <pid>` on the Move app after Refresh, then click Run. The harness should stay
  usable and report an error. Run `kill -CONT <pid>` afterwards.

## Architecture

- `Sources/SnapCore`: pure Swift, tested. `ScreenSpace` is the only coordinate conversion.
  `SnapLayout` picks targets, `FrameApplier` holds the size-position-size sequence and its failure
  rules, and `Spring` is frame-rate independent.
- `Sources/HandoffSpike`: the AppKit, AX and ScreenCaptureKit code. `PrivateWindowID.swift` holds
  the only private symbol, looked up at run time, with a PID + frame fallback.

A run goes: capture the window and the background without it, cover the area with both, wait two
display ticks, resize the real window underneath, steer the spring to the frame the app accepted,
fade in a capture of the resized window (Reflow mode), then fade the overlay out.

## Known limitations

- The background capture is frozen while the animation runs, so video behind it pauses.
- The snapshot's shadow and corner radius are approximations.
- "Late ticks" counts late display-link callbacks. It doesn't prove which frames reached the
  screen; use Instruments for that.
- An app that times out may still apply the resize later.
- AX runs on one background queue per app. A developer reported in 2020 that Apple support called AX
  safe only on the main thread: https://developer.apple.com/forums/thread/94878. The main thread
  would let a hung app freeze this one, so the risk is accepted; watch for crashes.
- Both windows must be on the same display.
