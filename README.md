<p align="center"><img src="logo.png" width="128" alt="TVQuality logo"></p>

<h1 align="center">TVQuality</h1>

Shows the resolution the Apple TV app on your Mac is actually streaming right now, in a small badge over the video and in the menu bar:

> **4K** Dolby Vision
> 3840×2076 · 25.2 Mbps

## Install

You need an Apple silicon Mac, macOS 13 or later and an admin account.

1. Download the zip from the [latest release](https://github.com/4o4x/TVQuality/releases/latest) and open it.
2. Move `TVQuality.app` to your Applications folder and open it.
3. The app is not notarized by Apple, so macOS blocks it the first time. Go to **System Settings → Privacy & Security**, scroll down and click **Open Anyway**. You only do this once.

### Build from source

This needs the Xcode command line tools (`xcode-select --install`).

```bash
git clone https://github.com/4o4x/TVQuality.git
cd TVQuality
./build.sh
open TVQuality.app
```

## Use

Start a video in the Apple TV app. From the menu bar icon you can:

- turn the badge on or off and pick its corner
- hide the details and show only "4K"
- show the badge for just 6 seconds when the quality changes or you pause or resume
- switch the language (English, Turkish)

## How it works

```mermaid
flowchart LR
    A[Apple TV app] -->|writes the variant it plays| B[macOS system log]
    B -->|read live| C[TVQuality]
    C --> D[Badge over the video]
    C --> E[Menu bar]
```

TVQuality reads the player's own log entries. It does not measure the screen, connect to the internet or collect data.

## Known limits

- Apple does not document these log entries, so a macOS update may break the app. Only tested on macOS 26.
- It shows the resolution of the incoming video. A smaller display scales it down.
- Mbps is the average for the variant, not the current speed.
- Downloaded videos are untested and may not work.
- The badge hides during picture in picture. The menu bar still shows the quality.

## License

[MIT](LICENSE). Not affiliated with Apple.
