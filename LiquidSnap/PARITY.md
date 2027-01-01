# Feature parity checklist

Target: the public feature list and guides at morphglass.app (version 1.1.3, read 1 January 2027, home page, changelog and privacy page checked again that evening).
Behaviour only: no names, artwork, wording or code are taken from it.

- **tested**: an automated run used it on a real macOS desktop and checked the result, on macOS 27
  and 26 (Apple silicon) and macOS 15 (Intel and Apple silicon) unless a row says otherwise.
  Not on macOS 26 on Intel: on GitHub's machines of that kind macOS's icon service hangs and even
  TextEdit opens no window, so only the edits that need no window are tested there.
- **built**: the code is there and compiles, but no run has used it, for the reason given or because no test exists yet.
- **missing**: not there.
- **left out**: on purpose.

No run can say whether the motion feels right. That needs a person at a Mac.

## Join windows
| Feature | Status |
|---|---|
| Beside, under; bridge; break by moving on | tested |
| Above another window | tested |
| Move one, the rest follow live | tested |
| Click one, all come forward | tested |
| Drag the glass between two, or around them all | tested |
| However fast the hand, they stay together | tested |
| Hold Command and drag one away: freed, old size back; let go too soon, it goes back | tested |
| To another display, all together | unit tests only: the test Macs have one display |
| Beside the system's tiling and other window managers | tested |
| Double-click the glass to part them | tested |
| No room: the window goes back, and a note says so | tested |
| Limit on the number of windows, by screen size or fixed | tested with a fixed limit; by screen size has unit tests |
| Melt into the Dock and pour back from its icon, together or alone | tested |
| Layouts: Columns | tested |
| Layouts stay open to try another, until Escape or a click elsewhere | tested |
| Layouts: Grid, Main + stack, Bento | tested with three windows |
| Save a frame, open it from the edge | tested |
| Open a frame from the menu or settings; rename, update, delete; apps that were quit or are missing | tested: opening from the edge, with an app that had quit and with one that isn't installed; rename, update, delete |
| Frame name on the glass: when pointing, always, never | tested |

## Find a window
| Feature | Status |
|---|---|
| Rest on a Dock app: its windows come out, minimized ones too | tested |
| Type to filter; click brings a window forward | tested |
| Arrows, Return, Command-W, Escape | tested |
| Windows on other desktops and in full screen | tested with a full-screen window, which has a desktop of its own |
| Drop a file into any window, which then goes back into the Dock | tested |

## Drop into any folder
| Feature | Status |
|---|---|
| Columns while dragging, any depth; undo note | tested |
| Remembers places; type to jump | tested |
| Folders in the Dock and the sidebar | tested |
| New folder; Option copies | tested |
| Shortcut on a folder: keys and going through it | tested |
| Quick Look; dragging a file out of the columns | tested |
| Editing a file inside the columns; the result and Undo show there | tested |
| Under another app's see-through window | tested |
| Columns slide over to make room; the file in hand stays small | built; to be judged by eye |

## Quick file edits
| Feature | Status |
|---|---|
| Panel beside the file, search, last used first, undo, crop | tested |
| Photos, videos, PDFs, sound, any file: the tools' results | tested, except as below |
| Blurring faces | tested: covering a place so that it can't be read, and no camera details in the copy. Finding the face is macOS's work and is not shown to work: it sees none in the drawn faces a Mac comes with, and there is no picture of a real person on the test Macs |
| AVIF | tested on macOS 26. macOS 15 can't write it, and it isn't offered there |
| Pages, Numbers and Keynote to PDF | built (the apps aren't on the test Macs) |
| Share menu, signature drawing, cover and timeline editors (trim, GIF) | tested |

## Menu bar
| Feature | Status |
|---|---|
| Apps under one arrow, macOS 14 and 15 | tested on 15, where macOS itself moves icons past the arrow |
| Apps under one arrow, macOS 27, through macOS's own switches: allowing the folder, an app's own menu, dragging an icon up or down, everything back on quitting | tested. On the test Macs macOS doesn't enforce the permission for that folder, so that part is only known to ask |
| The same on macOS 26 | tested. The other app offers nothing there |
| From the side of the screen | tested |
| Rest on the clock | tested |
| Rest on sound: where it plays, switching to another output and back | tested on 27 and 26 (the macOS 15 Mac has one output) |
| Rest on the song: its name, pause and play | tested with Music |
| Next meeting, after allowing the calendar | tested |
| Rest on battery, AirPods | the reading of macOS's reports is unit tested on made-up ones; no test Mac has either |
| Rest on Wi-Fi; the song in Spotify | built (the test Macs have neither) |

## Screen edge
| Feature | Status |
|---|---|
| Screenshots land there; drag out to a window or the desktop | tested |
| Search by name or by the words in the picture | tested |
| Saved frames in a row at the top | tested |
| AirDrops, another folder, Bring In | tested. AirDrop with a file marked the way macOS marks one, since a real AirDrop needs a second device |
| Peek and dragging from it, Keep, several at once, keys, menu | tested |
| Days, clearing out after a while | unit tests |

## Everything else
| Feature | Status |
|---|---|
| Double-tap Option; recorded keys | tested |
| Double-tap Control or Command | tested with Command. Control works the same way, but macOS uses it for Dictation |
| Pause and resume | tested |
| The menu says how to try each thing | tested |
| Six looks, three before macOS 26 | built; pictures of the settings looked at |
| Settings, nine languages, welcome guide | pictures looked at in English, German and Japanese. Translations not checked by native speakers |
| Open at login | tested: macOS lists it after the switch in settings is turned on, and no longer after it is off. No run has logged out and in |
| Name of the needed permission on macOS 27 and 27.3 | built from their guide, in English only |
| New features marked New after an update | left out: there has been no update |
| Joining windows switched off at first | differs on purpose: on here, since it is this app's main purpose (confirmed by the owner) |
| Licence keys, purchase | left out: this app isn't sold |
| Update check | left out on purpose: no network access (confirmed by the owner) |
