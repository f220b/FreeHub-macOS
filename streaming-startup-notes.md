# Streaming start-up time: working notes

Written 2026-12-06. Nothing is committed; the repo is on `main` with all files untracked.

## Goal

Cut the time from clicking a stream to the first video frame. It is 18 to 26 s on the test stream. The target is
a few seconds.

Test stream: 7,253 seeders, 3,418 MB file, 3,260 KB pieces (204 blocks each).

## Next step

1. In Xcode, press ⌘R.
2. Run `log stream --predicate 'category == "play"'`.
3. Play the test stream once and wait for the video.
4. Read the end of each per-second line (see "What the current log shows").

The build in the tree already contains the diagnostic. It has not been run yet.

## Where the time goes

| Step | Time |
|---|---|
| Click to file list ("metadata") | about 2.5 s |
| File list to first piece on disk | 7 to 17 s |
| First piece to video playing | 2 to 14 s |

Reopening the same film within 3 minutes plays in 0.35 s (the torrent is kept alive for 180 s after close).

## The open problem

- The player appears to start once the first three pieces (about 10 MB) are on disk. This is inferred from
  timestamps, not logged.
- The download rate reaches 3 to 4 MB/s, so those pieces should take about 3 s.
- They take 10 to 20 s. The piece the player is waiting on receives a tenth to a third of the downloaded bytes.
- In one run about 22 MB arrived in 10 s; piece 0 got 2.5 MB and one other piece in the read-ahead window got
  0.5 MB. Where the other 19 MB went is unknown.

## What the current log shows

Each per-second line now ends with:

- `received … KB, twice … KB, discarded … KB`: total payload, bytes that arrived a second time, bytes thrown away.
- `N in progress:` then one entry per piece as `index:blocks in+on request(priority)`, first 40 pieces.
- `first pieces:` the first 18 pieces of the file as `blocks in/204+on request`, `done`, or `-`.

How to read it:

| Observation | Meaning |
|---|---|
| `twice` is large | The missing bytes are duplicates, caused by the 2 s re-request patch |
| Many pieces in progress with priority below 7 | Bytes go to pieces the player did not ask for |
| Piece 0 has priority below 7 | Its priority is overwritten after the app sets it |

## Measurements so far

Single runs vary by about 2×, so one run proves little.

| Build | first piece (s after file list) | first byte to playing (s) | total (s) |
|---|---|---|---|
| Baseline with queue cap and 2 s re-request, 2 runs | 11.26 / 7.47 | 6.54 / 7.91 | 20.53 / 18.55 |
| Only the blocking piece urgent, 2 runs | 12.57 / 9.45 | 10.13 / 9.38 | 25.03 / 21.27 |
| Baseline again, 1 run | 7.24 | 8.20 | 18.49 |
| `initial_picker_threshold = 0`, 2 runs | 9.85 / 16.88 | 13.82 / 2.22 | 26.01 / 21.57 |

## Tried and reverted (no improvement)

1. Making only the piece the player waits on urgent, in `TorrentEngine.waitForBytes`. The piece still got about a
   fifth of the bytes.
2. `initial_picker_threshold = 0` (libtorrent picks at random until 4 pieces are complete by default). Piece 0
   still got about a tenth of the bytes.
3. Earlier, by someone else, noted in `TorrentKit.mm`: ranking the piece due now above the rest of the window.
   Measured worse, one run each.

## Kept changes that are measured

- `max_out_request_queue = 16` in `TorrentKit/TorrentKit.mm`, plus the patch below so a peer's own limit cannot
  raise it. Longest per-peer queue fell from 228–500 blocks to 33 or fewer.
- `TorrentKit/libtorrent-first-piece.patch` (applied by `build.sh`):
  - `src/torrent.cpp`: a stalled urgent block is re-requested after at most 2 s.
  - `src/bt_peer_connection.cpp`: the peer's `reqq` may lower our request-queue limit, not replace it.
- Keeping the torrent for 180 s after close: reopen plays in 0.35 s.
- `networkCachingMs` is read with `integer(forKey:)`. With data on disk VLC starts in 0.26 s at 1000 ms, so tuning
  it can save at most 0.26 s. The stored override was deleted; the app uses 1000 ms.

## Backlog items still unmeasured

These are in the tree but their benefit has not been measured. The rule set for this work: a "hypothesis" item is
reverted if a measurement shows no improvement.

- Item 2: warm session at launch and more DHT routers (hypothesis).
- Item 3: always add fallback trackers (hypothesis).
- Item 4: rank sources by seeders, dedupe by info hash (hypothesis).
- Item 5: read-ahead `max(30 MB, fileSize / 60)`: stall counts not measured.
- Item 7: streams shown as each add-on answers: not checked in the app.
- Item 8: VLC caching at values other than 1000 ms (hypothesis).
- Item 9: alerts instead of polling: not checked in the app.

Also unexplained: only 20 to 30 of about 3,000 known peers connect, and about two thirds of those keep us choked.

## Rules for this work

- Ask before running `TorrentKit/build.sh` or otherwise rebuilding the xcframework. Each rebuild so far was
  approved individually. A rebuild takes about 5 s when libtorrent itself is unchanged.
- Ask before deleting a file, adding a dependency, or changing a persisted settings key.
- One item per change set. After each: build, then run `LogicTests/run.sh`. Both must pass.
- No commits or pushes unless asked.
- State only what tool output verified; label the rest unmeasured.

## Commands

```sh
# Build check (no signing)
xcodebuild -project FreeHubStream.xcodeproj -scheme FreeHubStream -configuration Debug CODE_SIGNING_ALLOWED=NO build

# Logic checks
LogicTests/run.sh

# Timing log while the app runs
log stream --predicate 'category == "play"'

# Rebuild the framework (ask first)
TorrentKit/build.sh
```

## Files

- `FreeHubStream/Streaming/TorrentEngine.swift`: `PlayTiming` (the log), `waitForBytes`, `startProgress`.
- `TorrentKit/TorrentKit.mm`: libtorrent settings, `peerSummary` (the per-second diagnostics), piece deadlines.
- `TorrentKit/libtorrent-first-piece.patch`: the two libtorrent changes.
- `TorrentKit/.build/libtorrent`: libtorrent v2.1.2 source, for reading.
- `TorrentKit/.build/TorrentKit.xcframework.prev`: the framework from before the last two rebuilds.
