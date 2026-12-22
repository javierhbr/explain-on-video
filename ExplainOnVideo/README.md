# ExplainOnVideo

A native macOS app for recording explainer videos. It records your screen, a single window or a selected area, shows your camera in a floating bubble, and captures your microphone. It saves everything as a local `.mov` file.

It is written in Swift with Apple's public frameworks: ScreenCaptureKit, AVFoundation, SwiftUI and AppKit. It has no third-party dependencies.

## Contents

1. [Features](#features)
2. [Requirements](#requirements)
3. [Quick start](#quick-start)
4. [Step-by-step setup](#step-by-step-setup)
5. [Build, run and install commands](#build-run-and-install-commands)
6. [Code signing](#code-signing)
7. [Granting permissions](#granting-permissions)
8. [Using the app](#using-the-app)
9. [Where recordings are saved](#where-recordings-are-saved)
10. [Testing from the command line](#testing-from-the-command-line)
11. [Project structure](#project-structure)
12. [Troubleshooting](#troubleshooting)
13. [Uninstalling](#uninstalling)

---

## Features

- Record a **full screen**, a **single window** (cropped to the window's size), or an **area** you drag on any connected display.
- **Camera bubble** that floats over everything. You can move it, resize it and pick its shape: Bubble, Rounded square or Rectangle.
  - The border slowly cycles through colors while recording. It turns yellow while paused and stays static purple when idle. You can turn the animation off.
  - A small **recording timer** and a **microphone level meter** sit inside the bubble.
  - A **pause/resume button** appears when you hover over the bubble during a recording.
- **Microphone** recording with a device picker and a live level meter.
- Optional **separate audio file**: an `.m4a` with just the microphone, saved next to the video and in sync with it.
- **3-second countdown**, **pause and resume** with paused time cut out of the video, and a **recording timer**.
- **Teleprompter** you can see while recording. It never appears in the video. It has adjustable text size and scroll speed, plus pause and resume.
- **Resolution picker**: Native, 4K, 1440p, 1080p (the default) or 720p, with an estimated file size per minute.
- **Recording names** saved in kebab-case. For example, "Product Demo" becomes `product-demo-2026-10-23-094023.mov`.
- An **alert** if you try to quit during a recording, showing where the file will be saved.
- Full menu bar with keyboard shortcuts.

---

## Requirements

| Requirement | Version | How to check |
|---|---|---|
| macOS | 15.0 (Sequoia) or later | Apple menu › About This Mac |
| Xcode | 16 or later, with Swift 6 | `xcodebuild -version` |
| Command line tools | Selected for that Xcode | `xcode-select -p` |
| Mac with a camera and microphone | Built-in or external | — |
| Apple Development certificate | Optional, strongly recommended | `security find-identity -v -p codesigning` |

The project uses **Swift Package Manager tools version 6.0** and targets **macOS 15**. ScreenCaptureKit's built-in microphone capture requires macOS 15.

The Apple Development certificate is free with any Apple ID. See [Code signing](#code-signing) for why it matters.

---

## Quick start

If you already have Xcode 16+ installed:

```bash
cd ExplainOnVideo
make install     # build and install to ~/Applications
make open        # launch the installed app
```

Then grant the permissions described in [Granting permissions](#granting-permissions).

---

## Step-by-step setup

### 1. Install Xcode

Install **Xcode** from the Mac App Store, then open it once so it can finish installing its components.

Point the command line tools at it and accept the license:

```bash
sudo xcode-select --switch /Applications/Xcode.app/Contents/Developer
sudo xcodebuild -license accept
```

Confirm Swift is available and is version 6 or newer:

```bash
swift --version
# Apple Swift version 6.x ...
```

### 2. (Recommended) Create an Apple Development certificate

This keeps macOS from asking for permissions again after every rebuild.

1. Open **Xcode › Settings › Accounts**.
2. Click **+** and sign in with your Apple ID.
3. Select your account, then your personal team, and click **Manage Certificates…**.
4. Click **+** and choose **Apple Development**.

Check that it is installed:

```bash
security find-identity -v -p codesigning
#   1) ABCDEF... "Apple Development: Your Name (TEAMID)"
```

### 3. Get the source code

Open a terminal in the folder that contains `Package.swift`:

```bash
cd /path/to/ExplainOnVideo
ls
# Makefile  Package.swift  README.md  Resources  Sources  build.sh
```

### 4. Build

```bash
make
```

This runs `build.sh`, which does the following:

1. Compiles the Swift code in release mode with `swift build -c release`.
2. Creates the app bundle at `build/ExplainOnVideo.app`.
3. Copies in `Resources/Info.plist`.
4. Draws the app icon, generates every icon size and packs them into `AppIcon.icns`.
5. Signs the bundle with the hardened runtime and the camera and microphone entitlements from `Resources/ExplainOnVideo.entitlements`, using your Apple Development certificate, or ad-hoc if none is found.

A successful build ends with:

```
Signed with: Apple Development: Your Name (TEAMID)
Done: /path/to/ExplainOnVideo/build/ExplainOnVideo.app
```

The first build takes a minute or two. Later builds are faster.

### 5. Run without installing

```bash
make run
```

This builds and opens the app directly from `build/ExplainOnVideo.app`.

### 6. Install

```bash
make install
```

This builds the app, quits any running copy, and copies the app to `~/Applications/ExplainOnVideo.app`. Any earlier copy is replaced. It then verifies the code signature and registers the app with macOS so it appears in Spotlight and Launchpad.

To install for all users in `/Applications` instead:

```bash
sudo make install PREFIX=/Applications
```

### 7. Check the setup

```bash
make doctor
```

This checks macOS, Swift, your signing certificate, the build and the installed copy: signature, hardened runtime, entitlements, and whether the installed copy is up to date. It prints how to fix anything it finds.

`make doctor-fix` runs the same checks and also requests what can be requested automatically. It opens the app so it can check its own permissions. If your terminal lacks Accessibility access, which only matters for automated UI tests, it opens the Accessibility page in System Settings. Turn your terminal on there, then fully quit and reopen it. macOS does not let a script add the terminal for you: a request made from a helper process would add that helper instead.

### 8. Launch

```bash
make open
```

Or open it from Spotlight, Launchpad or Finder in `~/Applications`.

---

## Build, run and install commands

| Command | What it does |
|---|---|
| `make` | Build `build/ExplainOnVideo.app` |
| `make run` | Build and open the app from the build folder |
| `make install` | Build, quit any running copy, and install to `~/Applications` |
| `make install PREFIX=/Applications` | Install to a different folder |
| `make open` | Open the installed app |
| `make uninstall` | Quit the app and delete the installed copy |
| `make clean` | Delete build output |
| `make selftest-build` | Build a local test version with the self-tests compiled in |
| `make doctor` | Check the toolchain, signing, build and install |
| `make doctor-fix` | Same checks, and request what can be requested automatically |
| `make help` | List the commands |

You can also call the build script directly:

```bash
./build.sh
```

Or compile only the executable, without creating an app bundle:

```bash
swift build -c release
```

The bare executable is not enough to record. macOS grants camera, microphone and screen permissions to a signed **app bundle** with an `Info.plist`, so always use `make` or `./build.sh` to get a working app.

---

## Code signing

macOS remembers your screen, camera and microphone approvals using the app's **code signature**.

| Signing | What happens on rebuild |
|---|---|
| **Apple Development certificate**, the default when available | Permissions are kept. |
| **Ad-hoc**, the fallback with no certificate | Every rebuild looks like a new app, so macOS silently denies screen recording until you approve it again. |

`build.sh` picks the first **Apple Development** identity in your keychain automatically. To use a specific identity:

```bash
SIGN_IDENTITY="Apple Development: Your Name (TEAMID)" make install
```

To force ad-hoc signing:

```bash
SIGN_IDENTITY="-" make install
```

---

## Granting permissions

On first launch, and whenever something is missing, ExplainOnVideo opens an **Enable Permissions** window. It lists Camera, Microphone and Screen Recording with their status:

- **Allow** shows the macOS prompt for that permission.
- **Open Settings** appears when a permission was turned off. It opens the right page in System Settings.
- **Screen Recording** cannot be switched on by any app. Clicking **Allow** adds ExplainOnVideo to the list and opens the page, so you only flip the switch. A **Restart App** button then appears, because macOS applies it only after a restart.

The window updates by itself while you change settings. Open it any time from **Help › Permissions & System Check… (⌥⌘D)**.

The same window has a **System Check** section that shows:
- the app's code signature and hardened runtime;
- the recordings folder, and whether it can be written;
- free disk space;
- the cameras, microphones and displays found;
- whether the app runs from Applications or the build folder.

A shield at the bottom left of the main panel summarizes it: **green** when everything is fine, **orange** for warnings, **red** when a permission is missing or something fails. Click it to open the window.

The app never asks for Accessibility: it doesn't need control of your mouse or keyboard.

The permissions are:

| Permission | When it is asked | Where to change it |
|---|---|---|
| Camera | First launch | System Settings › Privacy & Security › Camera |
| Microphone | First launch | System Settings › Privacy & Security › Microphone |
| Screen & System Audio Recording | First launch | System Settings › Privacy & Security › Screen & System Audio Recording |

**Screen recording needs a restart.** After you switch it on, macOS applies it only when the app is reopened. The app shows an orange banner with **Open Settings**, **Retry** and **Restart App** buttons until access works.

macOS may also show a prompt saying the app wants to **bypass the system private window picker**. Click **Allow**. macOS repeats this prompt from time to time for apps that capture the screen directly. If it appears while you are recording, it will be visible in the video.

The **Help** menu has shortcuts to each privacy pane.

---

## Using the app

1. **Choose what to record.** Pick **Full Screen**, **Window** or **Area**, then the display, the window, or click **Select Area…** and drag over any display; when you release the mouse you are back in the main panel. To change it, click **Adjust…** as often as you like: drag the edges or corners to resize it, drag inside to move it, then click **Use This Area** (or press **Enter**). **Cancel** or **Esc** keeps the previous area. Once the countdown starts the area is locked. Click **Refresh** if a window is missing.
2. **Choose a resolution.** 1080p is selected the first time; the app remembers your choice. Each option shows its output size and an estimated file size per minute.
3. **Set up the camera.** Pick the device and shape. Drag the bubble to move it, and drag the handle in its corner to resize it.
4. **Set up the microphone.** Pick the device and check that the meter moves when you speak. Switch on **Also save audio as a separate file (.m4a)** if you want the audio on its own too.
5. **Optional teleprompter.** Switch it on, click **Edit**, paste your script, then click **Read**. Use **Next to Camera** to place it beside the bubble.
6. **Name the recording.** Type a name, or the app will ask when you press Record.
7. **Record.** Press **Record** or ⇧⌘R. A 3-second countdown runs first.
8. **Pause and resume** with the button, ⇧⌘P, or the button on the bubble.
9. **Stop** with **Stop** or ⇧⌘S. The video is saved automatically.

In window and area modes, the bubble moves inside the chosen window or area before recording starts, because the video is cropped to it. In area mode a dashed frame (red while recording) marks the area; it is never part of the video.

### Keyboard shortcuts

| Action | Shortcut |
|---|---|
| Record | ⇧⌘R |
| Pause / Resume | ⇧⌘P |
| Stop and save | ⇧⌘S |
| Cancel countdown | Esc |
| Full screen / Window / Area mode | ⌘1 / ⌘2 / ⌘3 |
| Refresh displays and windows | ⌘R |
| Microphone on/off | ⇧⌘M |
| Camera on/off | ⇧⌘C |
| Show teleprompter | ⇧⌘T |
| Scroll / pause teleprompter | ⌥⌘P |
| Larger / smaller teleprompter text | ⌥⌘+ / ⌥⌘- |
| Faster / slower teleprompter | ⌥⌘] / ⌥⌘[ |
| Open recordings folder | ⇧⌘O |
| Save copy of last video | ⌘S |

---

## Where recordings are saved

```
~/Movies/ExplainOnVideo/
```

The full path is `/Users/<you>/Movies/ExplainOnVideo/`. Files are named after the recording, in kebab-case, with the date and time added:

```
product-demo-2026-10-23-094023.mov
```

Each file contains **H.264 video** at 30 fps and **AAC audio** at 48 kHz mono when the microphone is on.

With **Also save audio as a separate file (.m4a)** switched on, every recording also gets an audio-only file with the same name:

```
product-demo-2026-10-23-094023.mov   video with audio
product-demo-2026-10-23-094023.m4a   microphone audio only
```

Both files cover exactly the same time, including pauses, so they line up when placed together in a video editor. The option is in the Microphone section and in **Recording › Save Audio as Separate File**.

Open the folder with **Open Recordings Folder** in the main window, **File › Open Recordings Folder**, or:

```bash
open ~/Movies/ExplainOnVideo
```

---

## Testing from the command line

Two self-tests help check a build. For security they are **not included in normal builds**: otherwise any program on the Mac could launch the app with these flags and record using its permissions. Build a local test version first:

```bash
make selftest-build      # same as: SELFTEST=1 ./build.sh
```

Run `make` again afterwards so the normal build is back in place. Never distribute or install a self-test build. Both tests need the permissions above.

**Recording engine only.** This records the main display and the microphone for 6 seconds with a 2-second pause, so the result should be about 4 seconds long:

```bash
build/ExplainOnVideo.app/Contents/MacOS/ExplainOnVideo --autoprueba ~/Desktop/test.mov
```

**Full app.** This runs the real interface through one full-screen and one window recording, with the bubble, teleprompter, pause and resume. It also records a small area on the main display (and on one with a different scale, if connected). It writes `pantalla.mov`, `ventana.mov`, `area-N.mov` with a frame of each as `area-N.png`, `teleprompter-mid.mov` (the teleprompter opened mid-recording, checked with OCR to be absent from the video), and a `resultado.txt` report into the folder you give it, then quits. It needs at least one titled window open, such as a Finder window:

```bash
mkdir -p ~/Desktop/eov-test
open ~/Desktop/eov-test
open -n build/ExplainOnVideo.app --args --autoprueba-ui ~/Desktop/eov-test
# after about 30 seconds:
cat ~/Desktop/eov-test/resultado.txt
```

Your saved teleprompter script and settings are restored after the test.

---

## Project structure

```
ExplainOnVideo/
├── Makefile                 build, run, install, uninstall, clean
├── build.sh                 compiles, assembles the .app, makes the icon, signs
├── Package.swift            Swift package (tools 6.0, macOS 15)
├── Resources/
│   ├── Info.plist           bundle ID, permission descriptions, icon name
│   └── Icon/
│       ├── make_icon.swift  draws the 1024 px app icon
│       └── icon_1024.png    generated icon master
└── Sources/ExplainOnVideo/
    ├── main.swift           app delegate, quit-during-recording alert, self-tests
    ├── AppMenu.swift        menu bar
    ├── AreaSelector.swift   drag-to-select area overlay and area frame
    ├── ControlView.swift    main window (SwiftUI)
    ├── RecorderModel.swift  app state: sources, devices, recording, files
    ├── ScreenRecorder.swift ScreenCaptureKit capture and AVAssetWriter output
    ├── CameraBubble.swift   camera bubble, border, timer, mic meter, pause button
    ├── Teleprompter.swift   teleprompter panel
    ├── MicLevelMonitor.swift microphone level reading
    ├── CountdownOverlay.swift 3-2-1 overlay
    └── VideoResolution.swift resolution presets and size estimates
```

Build output goes to `build/` for the app and `.build/` for Swift's intermediate files. Both can be deleted with `make clean`.

To change the icon, edit `Resources/Icon/make_icon.swift` and rebuild. The icon is regenerated on every build.

---

## Troubleshooting

### The display or window list is empty

Screen recording permission is missing or no longer matches the app.

1. Open System Settings › Privacy & Security › Screen & System Audio Recording.
2. Switch **ExplainOnVideo** off and on again. If it is not listed, add it with **+**.
3. Quit and reopen the app.

If it still fails, reset the app's permissions and approve them again:

```bash
tccutil reset All local.explainonvideo.app
make open
```

This usually happens after building with **ad-hoc** signing. See [Code signing](#code-signing).

### "No frames were captured"

This is the same cause as above. Grant screen recording and restart the app.

### The camera or microphone does not work

Check the Camera and Microphone panes in Privacy & Security. Make sure no other app is using the camera exclusively, and pick the right device in the main window.

### The microphone meter does not move

Check the selected microphone device and its input level in System Settings › Sound › Input.

### I can't paste into the teleprompter

Click **Edit** in the teleprompter first, then click inside the text area and press ⌘V. You can also right-click and choose **Paste**.

### The app shows a blank or old icon

macOS caches icons. Remove the app from the Dock and open it again. You can also re-register it:

```bash
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f ~/Applications/ExplainOnVideo.app
```

### Build fails with "'v15' is unavailable" or a manifest error

Your Swift is older than 6.0. Install Xcode 16 or later and select it:

```bash
sudo xcode-select --switch /Applications/Xcode.app/Contents/Developer
swift --version
```

### Build fails at code signing

Your keychain may be locked, or the certificate may have expired. Unlock it, or build ad-hoc:

```bash
security unlock-keychain ~/Library/Keychains/login.keychain-db
# or
SIGN_IDENTITY="-" make
```

---

## Uninstalling

```bash
make uninstall                          # removes ~/Applications/ExplainOnVideo.app
make uninstall PREFIX=/Applications     # if you installed there (may need sudo)
```

Optional cleanup:

```bash
tccutil reset All local.explainonvideo.app   # forget granted permissions
defaults delete local.explainonvideo.app     # forget saved settings and script
make clean                                   # delete build output
```

Your recordings in `~/Movies/ExplainOnVideo` are **never** deleted by these commands.
