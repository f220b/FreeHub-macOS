#import "TorrentKit.h"

#include <sstream>
#include <libtorrent/session.hpp>
#include <libtorrent/settings_pack.hpp>
#include <libtorrent/magnet_uri.hpp>
#include <libtorrent/torrent_handle.hpp>
#include <libtorrent/torrent_info.hpp>
#include <libtorrent/torrent_status.hpp>
#include <libtorrent/peer_info.hpp>

namespace lt = libtorrent;

@interface LTTorrent ()
- (instancetype)initWithHandle:(lt::torrent_handle)h savePath:(NSString *)savePath;
- (lt::torrent_handle)handle;
@end

static NSString *str(std::string const &s) { return [NSString stringWithUTF8String:s.c_str()] ?: @""; }

@implementation LTFile
- (instancetype)initWithIndex:(NSInteger)index path:(NSString *)path size:(int64_t)size offset:(int64_t)offset {
    if ((self = [super init])) { _index = index; _path = path; _size = size; _offset = offset; }
    return self;
}
@end

@implementation LTStatus
- (instancetype)initWith:(lt::torrent_status const &)s {
    if ((self = [super init])) {
        _peers = s.num_peers;
        _knownPeers = s.list_peers;
        _downloadRate = s.download_payload_rate;
    }
    return self;
}
@end

@implementation LTTorrent {
    lt::torrent_handle _h;
}
- (instancetype)initWithHandle:(lt::torrent_handle)h savePath:(NSString *)savePath {
    if ((self = [super init])) {
        _h = h; _savePath = savePath;
        std::ostringstream os; os << h.info_hashes().v1;
        _infoHash = str(os.str());
    }
    return self;
}
- (lt::torrent_handle)handle { return _h; }
- (LTStatus *)status { return [[LTStatus alloc] initWith:_h.status()]; }
- (NSArray<LTFile *> *)files {
    auto ti = _h.torrent_file();
    if (!ti) return nil;
    auto const &fs = ti->layout();
    NSMutableArray *out = [NSMutableArray arrayWithCapacity:fs.num_files()];
    for (auto i : fs.file_range())
        [out addObject:[[LTFile alloc] initWithIndex:static_cast<int>(i) path:str(fs.file_path(i))
                                                size:fs.file_size(i) offset:fs.file_offset(i)]];
    return out;
}
- (int)pieceLength { auto ti = _h.torrent_file(); return ti ? ti->piece_length() : 0; }
- (int)pieceCount { auto ti = _h.torrent_file(); return ti ? ti->num_pieces() : 0; }
- (void)selectOnlyFile:(NSInteger)index {
    auto ti = _h.torrent_file();
    if (!ti) return;
    std::vector<lt::download_priority_t> prio(static_cast<size_t>(ti->num_files()), lt::dont_download);
    if (index >= 0 && index < NSInteger(prio.size())) prio[size_t(index)] = lt::default_priority;
    _h.prioritize_files(prio);
}
- (BOOL)havePiece:(int)piece { return _h.have_piece(lt::piece_index_t(piece)); }
- (void)setPieceDeadline:(int)piece milliseconds:(int)ms {
    _h.set_piece_deadline(lt::piece_index_t(piece), ms);
    // Set the priority here too, every time. Measured in the app: after selectOnlyFile, piece 0 took 43 s on a
    // 7,000-seeder torrent while ~100 MB of other pieces arrived; clearing and re-setting the deadlines cut that to
    // 8 s. The file priorities seem to land a moment later and flatten what the first deadline raised, and a
    // repeated deadline alone doesn't raise it again.
    // Every deadline piece gets the same top priority. Ranking the piece due now above the rest of the window was
    // tried and measured worse (first piece 15.7 s after the file list, against 7.6 s): it arrived after the whole
    // window, one run each.
    _h.piece_priority(lt::piece_index_t(piece), lt::top_priority);
}
- (NSString *)pieceProgress:(int)piece {
    try {
        if (_h.have_piece(lt::piece_index_t(piece))) return @"done";
        for (auto const &p : _h.get_download_queue()) {
            if (p.piece_index != lt::piece_index_t(piece)) continue;
            return [NSString stringWithFormat:@"%d/%d blocks in, %d on request", p.finished + p.writing, p.blocks_in_piece, p.requested];
        }
        return @"not started";
    } catch (std::exception const &) {
        return @"";
    }
}
- (NSString *)peerSummary {
    try {
        std::vector<lt::peer_info> peers;
        _h.get_peer_info(peers);
        int connecting = 0, handshake = 0, choking = 0, unchoked = 0, seeds = 0;
        // libtorrent only sends an urgent request to a peer whose queue of outstanding requests is under 2 s long.
        int ready = 0, longest = 0;
        long long shortest = -1;
        for (auto const &p : peers) {
            if (p.flags & lt::peer_info::connecting) ++connecting;
            else if (p.flags & lt::peer_info::handshake) ++handshake;
            else if (p.flags & lt::peer_info::remote_choked) ++choking;
            else {
                ++unchoked;
                long long const ms = lt::total_milliseconds(p.download_queue_time);
                if (shortest < 0 || ms < shortest) shortest = ms;
                if (ms <= 2000) ++ready;
                longest = std::max(longest, p.download_queue_length);
            }
            if (p.flags & lt::peer_info::seed) ++seeds;
        }
        // Where the bytes go: every piece in progress as index:blocks in+on request(priority), and the bytes
        // received twice or thrown away, which count in the download rate too.
        NSMutableString *queue = [NSMutableString string];
        auto const partial = _h.get_download_queue();
        int listed = 0;
        for (auto const &q : partial) {
            if (++listed > 40) break;   // ponytail: the first 40 are enough to see the pattern
            [queue appendFormat:@" %d:%d+%d(%d)", static_cast<int>(q.piece_index), q.finished + q.writing, q.requested,
                static_cast<int>(static_cast<std::uint8_t>(_h.piece_priority(q.piece_index)))];
        }
        auto const st = _h.status();
        return [NSString stringWithFormat:@"connecting %d, handshake %d, choking us %d, unchoked us %d (%d with a queue under 2 s, shortest %lld ms, longest %d blocks), seeds %d, candidates %d; received %lld KB, twice %lld KB, discarded %lld KB; %d in progress:%@",
                connecting, handshake, choking, unchoked, ready, shortest, longest, seeds, st.connect_candidates,
                st.total_payload_download / 1024, st.total_redundant_bytes / 1024, st.total_failed_bytes / 1024,
                int(partial.size()), queue];
    } catch (std::exception const &) {
        return @"";
    }
}
- (void)clearPieceDeadlines { _h.clear_piece_deadlines(); }
@end

@implementation LTSession {
    std::unique_ptr<lt::session> _s;
}
- (instancetype)initWithUploadLimit:(int)bytesPerSecond onProgress:(void (^)(void))onProgress {
    if ((self = [super init])) {
        lt::settings_pack p;
        // Only the alerts that say a wait may be over: metadata (status) and finished pieces.
        p.set_int(lt::settings_pack::alert_mask,
                  int(static_cast<std::uint32_t>(lt::alert_category::status | lt::alert_category::piece_progress)));
        p.set_bool(lt::settings_pack::enable_dht, true);
        p.set_bool(lt::settings_pack::enable_lsd, false);
        p.set_bool(lt::settings_pack::enable_upnp, false);
        p.set_bool(lt::settings_pack::enable_natpmp, false);
        p.set_str(lt::settings_pack::listen_interfaces, "0.0.0.0:0,[::]:0");
        p.set_int(lt::settings_pack::upload_rate_limit, bytesPerSecond);
        // Limit what is uploaded to peers, not the TCP/IP overhead of downloading: counted in (the default), the
        // acknowledgements for a fast download use the upload allowance up and hold the download back. Measured in
        // the app: download never passed ~4.4 MB/s under a 100 KB/s upload limit. That this is the cause is a guess.
        p.set_bool(lt::settings_pack::rate_limit_ip_overhead, false);
        // Streaming: re-request a stuck block from another peer after 5 s (defaults 60 s / 20 s).
        // Streaming: keep each peer's backlog short. A peer still ramping up is sent up to 500 requests whatever
        // request_queue_time says, and an urgent block then waits behind all of them. Measured in the app: a peer
        // held 164 to 347 requests while the first piece sat unfinished for 8 s.
        // ponytail: fixed 16 blocks (256 KB) caps one peer near 1.5 MB/s; scale it by peer rate if that binds.
        p.set_int(lt::settings_pack::max_out_request_queue, 16);
        p.set_int(lt::settings_pack::request_timeout, 5);
        p.set_int(lt::settings_pack::piece_timeout, 5);
        // Short per-peer queues so an urgent block isn't stuck behind seconds of ordinary requests
        // at a slow peer (default 3 s); allow duplicate requests for the last blocks.
        p.set_int(lt::settings_pack::request_queue_time, 1);
        p.set_bool(lt::settings_pack::strict_end_game_mode, false);
        // Find and reach peers sooner. Measured in the app: 13 peers connected 1 s after the file list, 47 after
        // 35 s, on a torrent with 7,000 seeders. By default only the first tracker that answers is asked.
        p.set_bool(lt::settings_pack::announce_to_all_tiers, true);
        p.set_bool(lt::settings_pack::announce_to_all_trackers, true);
        p.set_int(lt::settings_pack::connection_speed, 100);        // new connections a second
        p.set_int(lt::settings_pack::torrent_connect_boost, 100);   // and this many at once when a torrent is added
        p.set_str(lt::settings_pack::dht_bootstrap_nodes,
                  "dht.libtorrent.org:25401,router.bittorrent.com:6881,router.utorrent.com:6881,dht.transmissionbt.com:6881");
        _s = std::make_unique<lt::session>(std::move(p));
        // libtorrent calls this on its own thread, and only when the alert queue goes from empty to not, so the
        // queue is emptied each time. What the alerts say isn't read: the caller looks at the torrent again.
        // The session is never destroyed while the app runs, which is what makes the bare pointer safe.
        dispatch_queue_t queue = dispatch_queue_create("TorrentKit.alerts", DISPATCH_QUEUE_SERIAL);
        lt::session *s = _s.get();
        void (^progress)(void) = [onProgress copy];
        _s->set_alert_notify([queue, s, progress] {
            dispatch_async(queue, ^{
                std::vector<lt::alert *> alerts;
                s->pop_alerts(&alerts);
                progress();
            });
        });
    }
    return self;
}
- (LTTorrent *)addMagnet:(NSString *)magnet savePath:(NSString *)savePath error:(NSError **)error {
    lt::error_code ec;
    lt::add_torrent_params atp = lt::parse_magnet_uri(magnet.UTF8String, ec);
    if (!ec) {
        atp.save_path = savePath.UTF8String;
        lt::torrent_handle h = _s->add_torrent(std::move(atp), ec);
        if (!ec) return [[LTTorrent alloc] initWithHandle:h savePath:savePath];
    }
    if (error) *error = [NSError errorWithDomain:@"TorrentKit" code:ec.value()
                                        userInfo:@{NSLocalizedDescriptionKey: str(ec.message())}];
    return nil;
}
- (void)removeTorrent:(LTTorrent *)torrent deleteFiles:(BOOL)deleteFiles {
    _s->remove_torrent([torrent handle], deleteFiles ? lt::session::delete_files : lt::remove_flags_t{});
}
@end
