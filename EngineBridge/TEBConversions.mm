#import "Internal/TEBConversions.hpp"

#include <libtorrent/torrent_flags.hpp>
#include <algorithm>

namespace teb {

TEBTorrentStatus *makeStatus(lt::torrent_status const &st, std::string const &torrentID) {
    TEBTorrentStatus *s = [[TEBTorrentStatus alloc] initInternal];
    s.torrentID = str(torrentID);
    s.infoHashV1 = v1Hex(st.info_hashes);
    s.infoHashV2 = v2Hex(st.info_hashes);
    s.name = str(st.name);
    s.state = static_cast<TEBTorrentState>(static_cast<int>(st.state));
    s.paused = bool(st.flags & lt::torrent_flags::paused);
    s.autoManaged = bool(st.flags & lt::torrent_flags::auto_managed);
    s.sequential = bool(st.flags & lt::torrent_flags::sequential_download);
    s.hasMetadata = st.has_metadata;
    s.hasIncoming = st.has_incoming;
    s.movingStorage = st.moving_storage;
    s.isSeeding = st.is_seeding;
    s.isFinished = st.is_finished;
    if (st.errc) {
        std::string message = st.errc.message();
        s.errorMessage = str(message);
    }
    s.progress = st.progress_ppm / 1000000.0;
    s.totalWanted = st.total_wanted;
    s.totalWantedDone = st.total_wanted_done;
    s.totalDone = st.total_done;
    s.downloadRate = st.download_payload_rate;
    s.uploadRate = st.upload_payload_rate;
    s.allTimeDownload = st.all_time_download;
    s.allTimeUpload = st.all_time_upload;
    s.sessionPayloadDownload = st.total_payload_download;
    s.sessionPayloadUpload = st.total_payload_upload;
    s.failedBytes = st.total_failed_bytes;
    s.redundantBytes = st.total_redundant_bytes;
    s.numPeers = st.num_peers;
    s.numSeeds = st.num_seeds;
    s.swarmComplete = st.num_complete;
    s.swarmIncomplete = st.num_incomplete;
    s.distributedCopies = st.distributed_copies;
    s.addedTime = st.added_time;
    s.completedTime = st.completed_time;
    s.secondsSinceDownload = secondsSince(st.last_download);
    s.secondsSinceUpload = secondsSince(st.last_upload);
    s.activeSeconds = st.active_duration.count();
    s.seedingSeconds = st.seeding_duration.count();
    s.finishedSeconds = st.finished_duration.count();
    s.savePath = str(st.save_path);
    s.queuePosition = static_cast<int>(st.queue_position);
    s.downloadLimit = st.download_limit;
    s.uploadLimit = st.upload_limit;
    s.connectionsLimit = st.connections_limit;
    s.uploadsLimit = st.uploads_limit;
    s.currentTracker = strOrNil(st.current_tracker);
    s.needsSaveResumeData = bool(st.need_save_resume_data);
    if (auto ti = st.torrent_file.lock()) {
        s.pieceLength = ti->piece_length();
        s.isPrivate = ti->priv();
        s.totalSize = ti->total_size();
        // The torrent's piece count; st.num_pieces is only how many have been downloaded.
        if (st.has_metadata) s.numPieces = ti->num_pieces();
    } else {
        s.totalSize = st.total;
    }
    return s;
}

namespace {

/// Raw names are kept only to explain what was wrong with them, so they're clipped: a long name
/// repeated in front of a few hundred thousand files would otherwise take gigabytes. A clipped
/// name is still longer than any file system allows, so it is still reported.
constexpr std::size_t kMaxRawComponent = 1024;
constexpr std::size_t kMaxRawPathBytes = 192 * 1024 * 1024;

std::string clipped(lt::string_view s) { return std::string(s.substr(0, std::min(s.size(), kMaxRawComponent))); }

std::string stringAt(lt::bdecode_node const &dict, char const *utf8Key, char const *key) {
    auto v = dict.dict_find_string_value(utf8Key);
    if (!v.empty()) return clipped(v);
    return clipped(dict.dict_find_string_value(key));
}

void walkFileTree(lt::bdecode_node const &node, std::string const &prefix, std::vector<std::string> &out, std::size_t &bytes, int depth) {
    if (depth > 128 || bytes > kMaxRawPathBytes || node.type() != lt::bdecode_node::dict_t) return;
    for (int i = 0; i < node.dict_size(); ++i) {
        auto [key, child] = node.dict_at(i);
        if (key.empty()) {
            // Leaf marker: the path up to here names a file.
            bytes += prefix.size();
            out.push_back(prefix);
            continue;
        }
        std::string path = prefix.empty() ? clipped(key) : prefix + "/" + clipped(key);
        walkFileTree(child, path, out, bytes, depth + 1);
    }
}

} // namespace

std::vector<std::string> rawPathsFromInfo(lt::bdecode_node const &info) {
    std::vector<std::string> out;
    if (info.type() != lt::bdecode_node::dict_t) return out;
    std::string const name = stringAt(info, "name.utf-8", "name");

    auto files = info.dict_find_list("files");
    std::size_t bytes = 0;
    if (files) {
        for (int i = 0; i < files.list_size(); ++i) {
            auto f = files.list_at(i);
            if (f.type() != lt::bdecode_node::dict_t) return {};
            auto path = f.dict_find_list("path.utf-8");
            if (!path) path = f.dict_find_list("path");
            std::string joined = name;
            if (path) {
                for (int j = 0; j < path.list_size(); ++j) {
                    joined += "/";
                    joined += clipped(path.list_string_value_at(j));
                    if (joined.size() > kMaxRawPathBytes) return {};
                }
            }
            bytes += joined.size();
            if (bytes > kMaxRawPathBytes) return {};
            out.push_back(joined);
        }
        return out;
    }
    auto tree = info.dict_find_dict("file tree");
    if (tree) {
        std::vector<std::string> leaves;
        walkFileTree(tree, "", leaves, bytes, 0);
        if (bytes + leaves.size() * name.size() > kMaxRawPathBytes) return {};
        // A v2 single-file torrent's tree holds just the name; multi-file trees are rooted at name.
        if (leaves.size() == 1 && leaves[0] == name) return leaves;
        for (auto &leaf : leaves) out.push_back(name + "/" + leaf);
        return out;
    }
    if (!name.empty()) out.push_back(name);
    return out;
}

TEBTorrentMetadata *makeMetadata(lt::torrent_info const &ti, std::vector<std::string> const &rawPaths,
                                 lt::renamed_files const *renamed, NSData *torrentData) {
    TEBTorrentMetadata *m = [[TEBTorrentMetadata alloc] initInternal];
    lt::file_storage const &fs = ti.layout();
    bool const rawUsable = static_cast<int>(rawPaths.size()) == fs.num_files();

    NSMutableArray<TEBFileEntry *> *files = [NSMutableArray arrayWithCapacity:static_cast<NSUInteger>(fs.num_files())];
    @autoreleasepool {
        for (auto const i : fs.file_range()) {
            std::string const path = renamed ? renamed->file_path(fs, i) : fs.file_path(i);
            std::string const raw = rawUsable ? rawPaths[static_cast<std::size_t>(static_cast<int>(i))] : path;
            auto const flags = fs.file_flags(i);
            NSString *target = (flags & lt::file_storage::flag_symlink) ? str(fs.symlink(i)) : nil;
            [files addObject:[[TEBFileEntry alloc] initWithIndex:static_cast<int>(i) path:str(path) rawPath:str(raw)
                                                            size:fs.file_size(i) offset:fs.file_offset(i)
                                                           flags:fileFlags(flags) symlinkTarget:target]];
        }
    }
    m.files = files;
    m.name = str(ti.name());
    m.infoHashV1 = v1Hex(ti.info_hashes());
    m.infoHashV2 = v2Hex(ti.info_hashes());
    m.totalSize = ti.total_size();
    m.pieceLength = ti.piece_length();
    m.numPieces = ti.num_pieces();
    m.isPrivate = ti.priv();
    // In libtorrent 2.1 comment, creator, creation date, trackers and web seeds live in
    // add_torrent_params; callers fill them in from there.
    m.trackers = @[];
    m.webSeeds = @[];
    m.torrentData = torrentData;
    return m;
}

TEBPeer *makePeer(lt::peer_info const &p) {
    TEBPeer *peer = [[TEBPeer alloc] initInternal];
    lt::tcp::endpoint const remote = p.remote_endpoint();
    peer.address = str(remote.address().to_string());
    peer.port = remote.port();
    peer.client = str(p.client);
    peer.isUTP = bool(p.flags & lt::peer_info::utp_socket);
    peer.isEncrypted = bool(p.flags & (lt::peer_info::rc4_encrypted | lt::peer_info::plaintext_encrypted));
    peer.isIncoming = !(p.flags & lt::peer_info::outgoing_connection);
    peer.isSeed = bool(p.flags & lt::peer_info::seed);
    peer.isWebSeed = bool(p.connection_type & (lt::peer_info::web_seed | lt::peer_info::http_seed));
    peer.interesting = bool(p.flags & lt::peer_info::interesting);
    peer.choked = bool(p.flags & lt::peer_info::choked);
    peer.remoteInterested = bool(p.flags & lt::peer_info::remote_interested);
    peer.remoteChoked = bool(p.flags & lt::peer_info::remote_choked);
    peer.snubbed = bool(p.flags & lt::peer_info::snubbed);
    peer.optimisticUnchoke = bool(p.flags & lt::peer_info::optimistic_unchoke);
    peer.onParole = bool(p.flags & lt::peer_info::on_parole);
    peer.isConnecting = bool(p.flags & lt::peer_info::connecting);
    TEBPeerSource sources = 0;
    if (p.source & lt::peer_info::tracker) sources |= TEBPeerSourceTracker;
    if (p.source & lt::peer_info::dht) sources |= TEBPeerSourceDHT;
    if (p.source & lt::peer_info::pex) sources |= TEBPeerSourcePEX;
    if (p.source & lt::peer_info::lsd) sources |= TEBPeerSourceLSD;
    if (p.source & lt::peer_info::resume_data) sources |= TEBPeerSourceResumeData;
    if (p.source & lt::peer_info::incoming) sources |= TEBPeerSourceIncoming;
    peer.sources = sources;
    peer.progress = p.progress_ppm / 1000000.0;
    peer.downloadRate = p.payload_down_speed;
    peer.uploadRate = p.payload_up_speed;
    peer.totalDownload = p.total_download;
    peer.totalUpload = p.total_upload;
    return peer;
}

TEBTracker *makeTracker(lt::announce_entry const &ae) {
    TEBTracker *t = [[TEBTracker alloc] initInternal];
    t.url = str(ae.url);
    t.tier = ae.tier;
    t.source = ae.source;
    t.verified = ae.verified;

    // A tracker is announced to from every listen socket (endpoint) and protocol version. It
    // is healthy when any endpoint works; errors from endpoints that can't reach it (e.g. an
    // IPv6 socket for an IPv4-only tracker) are only reported if nothing works.
    bool updating = false, announced = false, anyWorking = false, anyEnabled = ae.endpoints.empty();
    int minFails = -1;
    double nextAnnounce = -1;
    int complete = -1, incomplete = -1, downloaded = -1;
    std::string message, lastError, workingMessage;
    auto const now = lt::clock_type::now();

    for (auto const &ep : ae.endpoints) {
        if (ep.enabled) anyEnabled = true;
        for (auto const &ih : ep.info_hashes) {
            updating = updating || ih.updating;
            bool const working = ih.start_sent && ih.fails == 0 && !ih.last_error;
            announced = announced || ih.start_sent;
            anyWorking = anyWorking || working;
            if (ih.fails > 0 || ih.last_error) {
                minFails = minFails < 0 ? ih.fails : std::min<int>(minFails, ih.fails);
            }
            if (ih.next_announce != (lt::time_point32::min)()) {
                double secs = std::chrono::duration<double>(lt::time_point(ih.next_announce) - now).count();
                if (nextAnnounce < 0 || secs < nextAnnounce) nextAnnounce = std::max(0.0, secs);
            }
            complete = std::max(complete, ih.scrape_complete);
            incomplete = std::max(incomplete, ih.scrape_incomplete);
            downloaded = std::max(downloaded, ih.scrape_downloaded);
            if (working && workingMessage.empty() && !ih.message.empty()) workingMessage = ih.message;
            if (message.empty() && !ih.message.empty()) message = ih.message;
            if (lastError.empty() && ih.last_error) lastError = ih.last_error.message();
        }
    }
    if (anyWorking) {
        minFails = 0;
        lastError.clear();
        message = workingMessage;
    }
    t.updating = updating;
    t.announced = anyWorking || announced;
    t.enabled = anyEnabled;
    t.fails = std::max(0, minFails);
    t.secondsUntilNextAnnounce = nextAnnounce;
    t.scrapeComplete = complete;
    t.scrapeIncomplete = incomplete;
    t.scrapeDownloaded = downloaded;
    t.message = strOrNil(message);
    t.lastError = strOrNil(lastError);
    return t;
}

} // namespace teb
