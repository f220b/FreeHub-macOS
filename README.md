# FreeHub

A macOS app that plays streams from Stremio add-ons, including torrents it streams itself through libtorrent.

## Requirements

- macOS 26.0 or later
- Apple Silicon. The app and TorrentKit are built for arm64 only.
- Xcode 26 or later (tested with Xcode 27.2)

## Install

From the repo root:

```bash
xcodebuild -project FreeHubStream.xcodeproj -scheme FreeHubStream -configuration Release -derivedDataPath build build \
  && ditto build/Build/Products/Release/FreeHubStream.app /Applications/FreeHubStream.app
```

The build is signed ad hoc, so Gatekeeper may block the first launch. Right-click the app in Finder and choose **Open**, or clear the quarantine flag:

```bash
xattr -dr com.apple.quarantine /Applications/FreeHubStream.app
```

## Build from Xcode

Open `FreeHubStream.xcodeproj`, pick the **FreeHubStream** scheme, and press Run (⌘R). Xcode fetches VLCKit through Swift Package Manager on first open.

## Rebuilding TorrentKit

`TorrentKit/TorrentKit.xcframework` is checked in, so a normal build doesn't need this. Rebuild it when anything in `TorrentKit/` changes, or when you bump the libtorrent version in `build.sh`. It needs CMake and Boost:

```bash
brew install cmake boost
TorrentKit/build.sh
```

## Logic tests

Needs only the Command Line Tools:

```bash
LogicTests/run.sh
```

## Uninstall

```bash
rm -rf /Applications/FreeHubStream.app
```

## Notes

- [Improvements.md](Improvements.md): code review and suggested improvements
- [streaming-startup-notes.md](streaming-startup-notes.md): notes on stream startup time
