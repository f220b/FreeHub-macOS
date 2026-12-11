# FreeHub

A macOS app that plays streams from Stremio add-ons, including torrents it streams itself through libtorrent.

## Requirements

- macOS 26.0 or later
- Apple Silicon. The app and TorrentKit are built for arm64 only.
- Xcode 26 or later (tested with Xcode 27.2)

## Install

Download `FreeHub.dmg` from the [latest release](https://github.com/f220b/FreeHub-macOS/releases/latest), open it, and drag FreeHubStream onto the Applications shortcut.

The app is signed ad hoc and not notarized, so macOS blocks the first launch. Try to open it once, then go to **System Settings → Privacy & Security** and click **Open Anyway**. Or clear the quarantine flag:

```bash
xattr -dr com.apple.quarantine /Applications/FreeHubStream.app
```

## Build from source

From the repo root:

```bash
xcodebuild -project FreeHubStream.xcodeproj -scheme FreeHubStream -configuration Release -derivedDataPath build build \
  && ditto build/Build/Products/Release/FreeHubStream.app /Applications/FreeHubStream.app
```

An app built on your own Mac has no quarantine flag, so it opens without the Gatekeeper step.

## Making the DMG

After a Release build:

```bash
rm -rf build/dmg && mkdir -p build/dmg \
  && ditto build/Build/Products/Release/FreeHubStream.app build/dmg/FreeHubStream.app \
  && ln -s /Applications build/dmg/Applications \
  && hdiutil create -volname FreeHub -srcfolder build/dmg -ov -format UDZO build/FreeHub.dmg
```

This writes `build/FreeHub.dmg`. On macOS 27, `hdiutil create` prints a deprecation warning and still works.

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
