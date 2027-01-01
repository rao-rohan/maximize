# Trying LiquidSnap

This is an early test version for macOS 14 or later, on Apple silicon and Intel.

## Open it

1. Unzip it and move **LiquidSnap** into **Applications**.
2. Open it. macOS says it can't check the app, because it isn't registered with Apple. Choose **Done**
   (not Move to Trash).
3. Open **System Settings > Privacy & Security**, scroll down, and choose **Open Anyway** next to
   LiquidSnap. On macOS 14 you can also Control-click the app and choose Open.
4. In the guide that appears, allow **Accessibility** (needed) and **Screen Recording** (for the
   animation). If macOS asks to quit and reopen the app, do.

LiquidSnap has no window of its own: look for the drop in the menu bar. **Try Each One…** in its menu
walks through the features. It never goes online and never writes over your files.

## What to try

Automated tests can't judge these. For each, note what you saw, and your Mac and macOS version.

| | Try | Look for |
|---|---|---|
| 1 | Drag a window slowly towards another, let go when the glass connects them | Is it smooth? Any flicker, jump or wrong corners? |
| 2 | Drag the pair around, then the glass between them | Do both follow without lagging? |
| 3 | Yellow button on one, then click its icon in the Dock | Do both melt in and come back where they were? |
| 4 | With two displays: drag the pair to the other one, and let go across the edge | Do they arrive together and fit? |
| 5 | Settings > Edge: switch on catching AirDrops, then AirDrop a photo from a phone | Does it appear at the edge of the screen? |
| 6 | Rest the pointer on the battery, Wi-Fi and sound icons, with AirPods connected | Are the numbers right? |
| 7 | Double-tap Option on a photo of people, choose Hide Private Details | Is every face covered? The original must be unchanged |
| 8 | Play a song in Spotify, rest on the playing icon in the menu bar | Right song? Does Pause work? |
| 9 | Double-tap Option on a Pages, Numbers or Keynote file, choose Save as PDF | Is the PDF complete? |
| 10 | Hold a file over a folder and go through its columns | Does the file stay small, and do columns make room? |
| 11 | Use it for an hour | Anything slow, warm or stuck? |

If something goes wrong, `~/Library/Logs/LiquidSnap.log` helps. It holds times and states, without
file names or contents.

## Remove it

Choose Quit LiquidSnap from its menu first, which puts screenshots and menu bar icons back. Then move
it to the Trash.
