FreeHubStream review

1. Verdict

- Streaming win: time the click-to-first-frame path first (there are no timings anywhere), then warm the libtorrent session at launch instead of on the first Play click (TorrentEngine.swift:52).
- Most serious bug: TorrentKit.mm catches no C++ exceptions, and libtorrent throws on a removed torrent handle. A stream request racing the player's close can abort the app (TorrentEngine.swift:105-121, 135-142).
- Checked: LogicTests/run.sh prints "All logic checks passed" and xcodebuild reports BUILD SUCCEEDED. No real torrent was played, so every speed claim is "read from code" or "hypothesis".
- Not reviewable: libtorrent source (TorrentKit/.build is absent) and VLCKit internals; only the static library's symbols and the VLCKit headers were inspected.

2. Playback path

1. MetaDetailView.swift:80 Play pushes a StreamsRoute; StreamsView.swift:64-69 calls client.streams.
2. Addons.swift:363-383 queries every stream add-on in parallel but returns only when all have answered (group.reduce, :380), with a 15 s timeout each (:261).
3. A row click runs StreamsView.swift:71-79, then RootView.play (FreeHubStreamApp.swift:112-115), which swaps the whole window to TorrentPlayerView (:53-58).
4. TorrentPlayerView.swift:72 starts playback.run, which calls TorrentEngine.open (:332).
5. TorrentEngine.swift:52 creates the session lazily here: listen sockets and DHT bootstrap start now. Settings are at TorrentKit.mm:79-94.
6. TorrentEngine.swift:68 adds the magnet (TorrentKit.mm:98-109), built from the hash plus trackers (Torrent.swift:34-40).
7. TorrentEngine.swift:74-83 polls for metadata every 250 ms, up to 30 s (:46).
8. :84-99 picks the file, checks free space, calls selectOnlyFile, and sets deadlines on the first 10 MB and last 2 MB, staggered 200 ms per piece (:145-149).
9. TorrentPlayerView.swift:335-338 starts LocalStreamServer and calls player.play() on a VLCMedia(url:) with no options.
10. VLC's GET lands in LocalStreamServer.swift:65-93; sendBody (:95-112) loops in 256 KB chunks, calling waitForBytes and then reading the file with FileHandle.
11. TorrentEngine.swift:105-122 sets a 30 MB deadline window from the read position and polls havePiece every 100 ms.
12. TorrentPlayerView.swift:340-345 polls VLC at 4 Hz; .playing flips the phase (:366-368) and the spinner fades.
13. Seek: :392-397 sets player.position; VLC drops the connection and opens a new Range request. The old request ends when waitForHangUp fires (LocalStreamServer.swift:86-92, 114-118). The new one clears all deadlines and re-targets (TorrentEngine.swift:108-113).

3. Project findings

┌─────────────┬───────────────────────────────────────┬────────────────────────────────────────────────────────────────────────────────────────────────────────┬─────────────────────────────────────────────┐
│  Severity   │               file:line               │                                                Problem                                                 │                     Fix                     │
├─────────────┼───────────────────────────────────────┼────────────────────────────────────────────────────────────────────────────────────────────────────────┼─────────────────────────────────────────────┤
│             │                                       │ No try/catch in the wrapper. The library contains throw_invalid_handle and was built with exceptions   │ In waitForBytes and status, bail if         │
│ High        │ TorrentKit.mm:49-72;                  │ (measured: nm). sendBody loops without a cancellation check (LocalStreamServer.swift:100-102), so a    │ torrents[f.infoHash] == nil (both run on    │
│             │ TorrentEngine.swift:105-121, 135-142  │ waitForBytes that starts after close() calls havePiece on a removed handle. From memory, libtorrent    │ the actor). Wrap the .mm calls in try/catch │
│             │                                       │ throws there, which would abort. Narrow race, on every player close.                                   │  as a backstop.                             │
├─────────────┼───────────────────────────────────────┼────────────────────────────────────────────────────────────────────────────────────────────────────────┼─────────────────────────────────────────────┤
│             │                                       │ Bytes are read straight from the payload file once have_piece is true. The default disk backend here   │ Test: hash the bytes read against the piece │
│ High,       │ LocalStreamServer.swift:102-106       │ is pread_disk_io (measured: the object defining default_disk_io_constructor imports it). I am not sure │  hash in a debug build. If it fails, serve  │
│ unverified  │                                       │  that backend has flushed a piece to disk by the time have_piece flips. If not, the player gets zeros  │ via read_piece.                             │
│             │                                       │ or a short read, and the connection closes silently (:105-106).                                        │                                             │
├─────────────┼───────────────────────────────────────┼────────────────────────────────────────────────────────────────────────────────────────────────────────┼─────────────────────────────────────────────┤
│ High        │ TorrentPlayerView.swift:365-372       │ No timeout after metadata. If VLC stops at time 0 without .error, or pieces never arrive, the phase    │ Fail after N seconds with no state change   │
│             │                                       │ stays .connecting and the spinner runs forever.                                                        │ or zero peers.                              │
├─────────────┼───────────────────────────────────────┼────────────────────────────────────────────────────────────────────────────────────────────────────────┼─────────────────────────────────────────────┤
│ Medium      │ TorrentPlayerView.swift:370           │ Any .stopped with time > 0 counts as "ended": a mid-film stream failure closes the player silently and │ Treat it as ended only near the end of      │
│             │                                       │  deletes the download.                                                                                 │ lengthMs; otherwise report an error.        │
├─────────────┼───────────────────────────────────────┼────────────────────────────────────────────────────────────────────────────────────────────────────────┼─────────────────────────────────────────────┤
│             │                                       │                                                                                                        │ Send non-mp4/m3u8 URLs, or AVPlayer         │
│ Medium      │ StreamsView.swift:72-73, 185-189      │ Every direct http(s) URL goes to AVPlayer, which cannot play MKV. Such streams end in the "Can't Play  │ failures, to the VLC player. Caveat: I      │
│             │                                       │ This Stream" alert.                                                                                    │ don't know that VLC accepts arbitrary       │
│             │                                       │                                                                                                        │ request headers.                            │
├─────────────┼───────────────────────────────────────┼────────────────────────────────────────────────────────────────────────────────────────────────────────┼─────────────────────────────────────────────┤
│ Medium      │ FreeHubStreamApp.swift:52-63          │ The player replaces the browser view, so its @State is destroyed: search query, filters and scroll     │ Keep the browser in a ZStack under the      │
│             │                                       │ position are lost, and the stream list refetches on return.                                            │ player, or give the player its own window.  │
├─────────────┼───────────────────────────────────────┼────────────────────────────────────────────────────────────────────────────────────────────────────────┼─────────────────────────────────────────────┤
│ Medium      │ Addons.swift:369-370;                 │ Add-on failures are swallowed (try?), so a timeout shows "No Streams… Install an add-on".              │ Return per-add-on failures and show "X      │
│             │ StreamsView.swift:47-51               │                                                                                                        │ didn't answer · Retry".                     │
├─────────────┼───────────────────────────────────────┼────────────────────────────────────────────────────────────────────────────────────────────────────────┼─────────────────────────────────────────────┤
│ Medium      │ TorrentEngine.swift:66-71, 135-142    │ Torrent reuse "for season packs" never happens: close always removes the torrent and deletes its data, │ Either delete the reuse branch, or          │
│             │                                       │  and only one player exists.                                                                           │ implement a keep-alive (section 4, item 6). │
├─────────────┼───────────────────────────────────────┼────────────────────────────────────────────────────────────────────────────────────────────────────────┼─────────────────────────────────────────────┤
│ Low         │ TorrentKit.mm:80                      │ alert_mask is 0, so disk errors and tracker failures are invisible; the UI just buffers.               │ Enable error alerts and log them.           │
├─────────────┼───────────────────────────────────────┼────────────────────────────────────────────────────────────────────────────────────────────────────────┼─────────────────────────────────────────────┤
│ Low         │ TorrentEngine.swift:112, 145-149      │ Every 256 KB chunk re-walks the whole window with one blocking havePiece call per piece, all on one    │ Re-request only when the read position      │
│             │                                       │ actor.                                                                                                 │ enters a new piece.                         │
├─────────────┼───────────────────────────────────────┼────────────────────────────────────────────────────────────────────────────────────────────────────────┼─────────────────────────────────────────────┤
│ Low         │ Info.plist:7-11; Addons.swift:274     │ http:// add-on URLs are accepted, but only media loads are exempt from ATS; I expect plain-http add-on │ Reject http for public hosts at install, or │
│             │                                       │  hosts to fail. Not run.                                                                               │  add an exception.                          │
├─────────────┼───────────────────────────────────────┼────────────────────────────────────────────────────────────────────────────────────────────────────────┼─────────────────────────────────────────────┤
│ Low         │ FreeHubStream.entitlements:13-15      │ Entitlement for opening or dropping .torrent files; no code does that (no onDrop, onOpenURL or         │ Remove it, or build the feature.            │
│             │                                       │ fileImporter).                                                                                         │                                             │
├─────────────┼───────────────────────────────────────┼────────────────────────────────────────────────────────────────────────────────────────────────────────┼─────────────────────────────────────────────┤
│ Low         │ AddonsView.swift:98                   │ A "Subtitles" badge is shown, but the app never requests the subtitles resource.                       │ Drop the badge until it is used.            │
├─────────────┼───────────────────────────────────────┼────────────────────────────────────────────────────────────────────────────────────────────────────────┼─────────────────────────────────────────────┤
│ Low         │ Package.resolved (VLCKit 4.0.0-a26);  │ The player is pinned to an alpha; the engine is arm64-only.                                            │ Accept knowingly; re-test on each VLCKit    │
│             │ build.sh:18                           │                                                                                                        │ bump.                                       │
└─────────────┴───────────────────────────────────────┴────────────────────────────────────────────────────────────────────────────────────────────────────────┴─────────────────────────────────────────────┘

4. Streaming improvements (ranked by impact ÷ effort)

1. Add timing logs. Log at click, magnet added, metadata, first piece, first byte served and VLC .playing (TorrentPlayerView.swift:328-345, TorrentEngine.swift:62-100).
   - Why: every item below is unmeasured.
   - Effort S. Label: read from code. Risk: none.
2. Warm the session at launch. Touch TorrentEngine.shared from FreeHubStreamApp.init when torrent streaming is on, and add more DHT bootstrap routers at TorrentKit.mm:82.
   - Why: the session is created on the first click (TorrentEngine.swift:52), and the library's only bootstrap string is dht.libtorrent.org:25401 (measured: strings).
   - Effort S, plus a rebuild of the xcframework. Label: hypothesis; measure click-to-metadata cold versus warm.
   - Risk: the app joins the DHT before the user plays anything, which the Settings disclosure should mention.
   - Follow-up (M): persist DHT state across launches.
3. Always add the fallback trackers. Torrent.swift:31 uses them only when the add-on lists none.
   - Effort S. Label: hypothesis; measure time to first peer. Risk: slightly more announce traffic.
4. Rank sources by seeders. Parse seeders and size from the description, sort on them, and dedupe by info hash (StreamsView.swift:20-29, Addons.swift:371-377).
   - Why: the list is in raw add-on order, and the swarm bounds both metadata and piece time.
   - Effort M. Label: hypothesis; correlate seeders with the item 1 timings. Risk: the text format varies per add-on, so fall back to add-on order.
5. Size the read-ahead by file, not a fixed 30 MB (TorrentEngine.swift:49, :107), for example max(30 MB, size / 60), together with the per-chunk fix from section 3.
   - Why: on a high-bitrate file, 30 MB is only seconds of prioritised read-ahead.
   - Effort S. Label: read from code for the window size; hypothesis for fewer stalls (count isStalled flips with the download rate capped).
   - Risk: a larger window costs more to abandon on a seek.
6. Keep the torrent alive for a few minutes after close instead of removing it at once (TorrentEngine.swift:135-142).
   - Why: the next episode of a pack, or reopening the same film, skips metadata and re-download.
   - Effort M. Label: read from code. Risk: disk use and upload continue for the grace period.
7. Show streams as each add-on answers (Addons.swift:380).
   - Why: the list currently waits for the slowest add-on, up to 15 s.
   - Effort M. Label: read from code. Risk: the list reorders while it loads.
8. Set VLC caching explicitly with media.addOption (present in VLCMedia.h:313) before play() at TorrentPlayerView.swift:337.
   - Effort S. Label: hypothesis; I don't know this alpha's default. Try several values against the item 1 timings.
9. Replace polling with libtorrent alerts (TorrentEngine.swift:81, :118).
   - Why: saves at most 250 ms once and 100 ms per blocked chunk.
   - Effort M. Label: read from code. Low priority.

Leave these alone:
- Sequential download: deadline pieces already outrank the rest, as far as I recall libtorrent's picker. A sequential flag would spend spare capacity on the file's start after a seek. Only if item 1 shows stalls with spare bandwidth.
- Encryption and connection limits: left at defaults (TorrentKit.mm:79-94); RC4 support is compiled in (measured: symbols). No TLS, so https trackers would not work (build.sh:24).
- Disk I/O: one FileHandle per request and 256 KB reads over loopback are not the limit; piece arrival is.
- Range serving: blocking on missing pieces is the right design; fix only the lifetime bug.

5. Language/engine shift

┌─────────────────────┬───────────────────────────────────────┬─────────────────────────────────────┬────────────────────────────────────────────────────────────┬──────────────────────────────────────────┐
│       Option        │              What moves               │            What it buys             │                            Cost                            │              Recommendation              │
├─────────────────────┼───────────────────────────────────────┼─────────────────────────────────────┼────────────────────────────────────────────────────────────┼──────────────────────────────────────────┤
│ Tune the current    │ Nothing                               │ Everything in section 4             │ S–M items                                                  │ Do                                       │
│ stack               │                                       │                                     │                                                            │                                          │
├─────────────────────┼───────────────────────────────────────┼─────────────────────────────────────┼────────────────────────────────────────────────────────────┼──────────────────────────────────────────┤
│ Server or engine    │ LocalStreamServer and TorrentEngine   │ Removes the actor hop and per-piece │ L, and harder to test                                      │ Don't. The engine is already C++, and    │
│ glue into C++       │ logic into TorrentKit.mm              │  calls                              │                                                            │ the time goes to waiting for pieces.     │
├─────────────────────┼───────────────────────────────────────┼─────────────────────────────────────┼────────────────────────────────────────────────────────────┼──────────────────────────────────────────┤
│ Rust engine (e.g.   │ Replace libtorrent                    │ A built-in streaming API            │ L, and a second build toolchain                            │ Don't. It doesn't beat tuning, and you   │
│ librqbit)           │                                       │                                     │                                                            │ lose libtorrent's deadline support.      │
├─────────────────────┼───────────────────────────────────────┼─────────────────────────────────────┼────────────────────────────────────────────────────────────┼──────────────────────────────────────────┤
│ Custom VLC input    │ VLCMedia(stream:) (VLCMedia.h:164)    │ Explicit seeks; no hang-up race or  │ M–L: a blocking InputStream bridged to the actor. I        │ Only if the HTTP hop keeps producing     │
│ instead of HTTP     │ replaces the loopback server          │ HTTP parsing                        │ haven't confirmed it supports seeking.                     │ bugs. No speed gain.                     │
├─────────────────────┼───────────────────────────────────────┼─────────────────────────────────────┼────────────────────────────────────────────────────────────┼──────────────────────────────────────────┤
│ Swap player to      │ VLCKit to mpv                         │ A stable release instead of an      │ L: ship ffmpeg, new render path                            │ Only if the VLCKit alpha proves          │
│ libmpv              │                                       │ alpha; more demuxer-cache control   │                                                            │ unstable.                                │
├─────────────────────┼───────────────────────────────────────┼─────────────────────────────────────┼────────────────────────────────────────────────────────────┼──────────────────────────────────────────┤
│ AVPlayer for mp4    │ Route mp4 files to the existing AVKit │ Picture in Picture, native controls │ M. Unsure AVPlayer accepts this server's                   │ Only if mp4 torrents are common for you. │
│ torrents            │  view via the local server            │                                     │ application/octet-stream (LocalStreamServer.swift:81).     │                                          │
└─────────────────────┴───────────────────────────────────────┴─────────────────────────────────────┴────────────────────────────────────────────────────────────┴──────────────────────────────────────────┘

Recommended: tune the current stack. No language change addresses where the time goes.

6. First two things to do

1. Add the six timing logs from section 4, item 1, and play one well-seeded and one poorly seeded stream. About 30 minutes.
2. Add the torrents[f.infoHash] == nil guard to waitForBytes and status (TorrentEngine.swift:105, 124). About 15 minutes.
