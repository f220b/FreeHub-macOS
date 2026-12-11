# FreeHub

A macOS app that plays streams from Stremio add-ons, including torrents it streams itself through libtorrent.

## Requirements

- macOS 26.0 or later
- Apple Silicon Mac

## Install

Paste this into Terminal:

```bash
curl -fL -o /tmp/FreeHub.dmg https://github.com/f220b/FreeHub-macOS/releases/latest/download/FreeHub.dmg \
  && hdiutil attach -nobrowse /tmp/FreeHub.dmg \
  && mkdir -p ~/Applications \
  && ditto /Volumes/FreeHub/FreeHubStream.app ~/Applications/FreeHubStream.app \
  && hdiutil detach /Volumes/FreeHub \
  && open ~/Applications/FreeHubStream.app
```

This downloads the app from the latest release, copies it to your user `~/Applications` folder (no admin rights needed), and opens it. No `git clone` and no Xcode needed.
