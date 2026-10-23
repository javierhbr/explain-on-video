# ExplainOnVideo

A native macOS app for recording explainer videos. It records your screen or a single window, shows your camera in a floating bubble, and captures your microphone. It saves everything as a local `.mov` file.

The app lives in the [`ExplainOnVideo/`](ExplainOnVideo/) folder. Its [full README](ExplainOnVideo/README.md) covers features, usage and troubleshooting.

## Install locally

### 1. Requirements

| Requirement | Version | How to check |
|---|---|---|
| macOS | 15.0 (Sequoia) or later | Apple menu › About This Mac |
| Xcode | 16 or later, with Swift 6 | `xcodebuild -version` |
| Command line tools | Selected for that Xcode | `xcode-select -p` |
| Apple Development certificate | Optional, strongly recommended | `security find-identity -v -p codesigning` |

If you just installed Xcode, open it once, then run:

```bash
sudo xcode-select --switch /Applications/Xcode.app/Contents/Developer
sudo xcodebuild -license accept
```

Without an Apple Development certificate the app is signed ad-hoc, and macOS asks for screen recording permission again after every rebuild. To create one for free, see [Code signing](ExplainOnVideo/README.md#code-signing).

### 2. Clone

```bash
git clone https://github.com/javierhbr/explain-on-video.git
cd explain-on-video/ExplainOnVideo
```

### 3. Build and install

```bash
make install     # build and install to ~/Applications
make open        # launch the installed app
```

To install for all users instead:

```bash
sudo make install PREFIX=/Applications
```

To try it without installing, run `make run`. It opens the app from `build/ExplainOnVideo.app`.

### 4. Grant permissions

On first launch the app opens an **Enable Permissions** window for Camera, Microphone and Screen Recording. Click **Allow** for each one. Screen Recording must be switched on in System Settings, and macOS applies it only after the app restarts, so click **Restart App** when it appears.

See [Granting permissions](ExplainOnVideo/README.md#granting-permissions) for details.

### 5. Check the setup

```bash
make doctor
```

This checks macOS, Swift, signing, the build and the installed copy, and prints how to fix anything it finds.

## Update

```bash
git pull
make install
```

## Uninstall

```bash
make uninstall
```
