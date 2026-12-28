# Kadr

A camera app for iPhone 11 that coaches your framing live and edits each photo by itself. Everything runs on the phone.

## Install from Windows

1. Install **iTunes** and **iCloud** from Apple's website, then [Sideloadly](https://sideloadly.io).
2. Download `Kadr.ipa` from this repository's `build-output` branch.
3. Connect the iPhone by USB, unlock it and tap **Trust**.
4. Open Sideloadly, drop in `Kadr.ipa`, enter your Apple ID and press **Start**. Sideloadly isn't made by Apple, so a second Apple ID is safer than your main one.
5. On the iPhone, turn on **Settings > Privacy & Security > Developer Mode** and restart when asked. The switch appears after the first install attempt.
6. Open **Settings > General > VPN & Device Management**, tap your Apple ID and choose **Trust**.

With a free Apple ID the app stops opening after 7 days. Repeat step 4 to renew it. Your photos in Kadr stay as long as you don't delete the app.

With a Mac instead: run `brew install xcodegen && xcodegen generate`, open `Kadr.xcodeproj`, pick your team under Signing and press Run.

## Check it on the phone

The cloud build can't test a real camera. Turn on **Settings > Show live readout** in the app first.

| # | Try this | Expect |
|---|---|---|
| 1 | Open the app and allow the camera | Live picture |
| 2 | Point at a person near the edge | An arrow and a "Turn" instruction, readout under about 150 ms |
| 3 | Follow the arrow | The dot meets the ring, then the frame turns green |
| 4 | Tilt the phone about 5° | A yellow level line and "Level the phone" |
| 5 | Turn the phone sideways | Instructions turn with it and arrows still point the right way |
| 6 | Tap **0.5** and **1** | Smooth change of lens |
| 7 | Tap to focus at 1×, then at 0.5× | Focus square at 1×, "Fixed focus" at 0.5× |
| 8 | Point at a person in front of a bright window | The exposure value rises by itself |
| 9 | Take a photo upright and one sideways | Both are upright in Photos |
| 10 | Open the photo | Original on the left, enhanced on the right, with a list of changes |
| 11 | Tap **Redo as Bright**, then **Save** | A new version, saved as another photo |
| 12 | Look in the Photos app | The original and the enhanced photo are both there |
| 13 | Press a volume button in the camera | Takes a photo |

## What an iPhone 11 can't do

- **Optical zoom in.** There is no telephoto lens. Kadr suggests stepping closer and stops at 2×.
- **Focus at 0.5×.** That lens has fixed focus.
- **Night mode.** Apple doesn't offer it to other apps. Dark photos won't match Apple's Camera.
- **Aperture control.** Both lenses have a fixed aperture.
- **Apple Intelligence.** It needs a newer iPhone. Kadr uses Apple's Vision models and its own rules.
- **Naming every distraction.** Kadr shows where something distracting is, not always what it is. It never erases objects.

## How it works

| Folder | Job |
|---|---|
| `Kadr/Camera` | Capture session, lenses, focus, exposure, motion |
| `Kadr/Analysis` | Reads each frame, then picks one instruction, a lens and an exposure |
| `Kadr/Editing` | Measures a photo, plans an edit for it, renders it |
| `Kadr/Library` | Keeps originals and versions, saves to Photos |
| `Kadr/UI` | Screens |
| `KadrTests` | Tests for guidance, editing, storage and layout |

- Originals are written once and never changed. Every redo starts from the original.
- About six frames a second are analyzed, fewer when the phone is warm.
- Every push builds the app twice and runs the tests on a simulated iPhone 11 each time.
  - Xcode 27 results go to the `build-output` branch. This is the version to install. GitHub has few Macs with Xcode 27, so this can take a while. It retries by itself.
  - Xcode 26 results go to the `check-output` branch, as a quicker check and a fallback.
- The simulator has no camera, and some of Apple's Vision models don't work in it. Scene names and subject outlines can only be checked on the phone.
