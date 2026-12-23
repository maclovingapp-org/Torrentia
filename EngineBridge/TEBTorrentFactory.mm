#import "TEBSession.h"
#import "Internal/TEBConversions.hpp"

#include <libtorrent/create_torrent.hpp>
#include <libtorrent/load_torrent.hpp>
#include <libtorrent/magnet_uri.hpp>
#include <libtorrent/read_resume_data.hpp>
#include <libtorrent/bencode.hpp>
#include <libtorrent/settings_pack.hpp>
#include <libtorrent/version.hpp>

#include <fnmatch.h>
#include <algorithm>

namespace lt = libtorrent;
using teb::str;
using teb::cxx;

namespace {

struct CreationCancelled {};

bool isHiddenComponent(std::string const &relative) {
    std::size_t start = 0;
    while (start < relative.size()) {
        std::size_t end = relative.find('/', start);
        if (end == std::string::npos) end = relative.size();
        if (end > start && relative[start] == '.') return true;
        start = end + 1;
    }
    return false;
}

} // namespace

@implementation TEBTorrentFactory

+ (NSString *)libtorrentVersion {
    return [NSString stringWithFormat:@"%s", lt::version()];
}

+ (TEBTorrentMetadata *)parseTorrentData:(NSData *)data error:(NSError **)error {
    if (data.length == 0 || data.length > 64 * 1024 * 1024) {
        if (error) *error = teb::makeError(TEBErrorCodeInvalidTorrent, @"The file is empty or larger than 64 MB.");
        return nil;
    }
    try {
        lt::error_code ec;
        lt::span<char const> buffer(static_cast<char const *>(data.bytes), static_cast<std::ptrdiff_t>(data.length));
        lt::load_torrent_limits limits;
        limits.max_buffer_size = 64 * 1024 * 1024;
        lt::add_torrent_params atp = lt::load_torrent_buffer(buffer, ec, limits);
        if (ec || !atp.ti) {
            if (error) *error = ec ? teb::makeError(TEBErrorCodeInvalidTorrent, ec)
                                   : teb::makeError(TEBErrorCodeInvalidTorrent, @"The torrent has no metadata.");
            return nil;
        }
        std::vector<std::string> raw;
        lt::bdecode_node root = lt::bdecode(buffer, ec, nullptr, 100, 8000000);
        if (!ec) {
            lt::bdecode_node info = root.dict_find_dict("info");
            if (info) raw = teb::rawPathsFromInfo(info);
        }
        TEBTorrentMetadata *m = teb::makeMetadata(*atp.ti, raw, nullptr, data);
        // Trackers from add_torrent_params (load_torrent moves them out of torrent_info).
        if (!atp.trackers.empty()) {
            NSMutableArray<TEBTrackerEntry *> *trackers = [NSMutableArray array];
            for (std::size_t i = 0; i < atp.trackers.size(); ++i) {
                int tier = i < atp.tracker_tiers.size() ? atp.tracker_tiers[i] : 0;
                [trackers addObject:[[TEBTrackerEntry alloc] initWithURL:str(atp.trackers[i]) tier:tier]];
            }
            m.trackers = trackers;
        }
        if (!atp.url_seeds.empty()) {
            NSMutableArray<NSString *> *seeds = [NSMutableArray array];
            for (auto const &s : atp.url_seeds) [seeds addObject:str(s)];
            m.webSeeds = seeds;
        }
        if (!atp.comment.empty()) m.comment = str(atp.comment);
        if (!atp.created_by.empty()) m.creator = str(atp.created_by);
        if (atp.creation_date != 0) m.creationDate = static_cast<int64_t>(atp.creation_date);
        return m;
    } catch (std::exception const &ex) {
        if (error) *error = teb::makeError(TEBErrorCodeInvalidTorrent, str(ex.what()));
        return nil;
    }
}

+ (TEBMagnetInfo *)parseMagnetURI:(NSString *)uri error:(NSError **)error {
    lt::error_code ec;
    lt::add_torrent_params atp = lt::parse_magnet_uri(cxx(uri), ec);
    if (ec) {
        if (error) *error = teb::makeError(TEBErrorCodeInvalidMagnet, ec);
        return nil;
    }
    TEBMagnetInfo *info = [[TEBMagnetInfo alloc] initInternal];
    info.infoHashV1 = teb::v1Hex(atp.info_hashes);
    info.infoHashV2 = teb::v2Hex(atp.info_hashes);
    info.name = teb::strOrNil(atp.name);
    NSMutableArray *trackers = [NSMutableArray array];
    for (auto const &t : atp.trackers) [trackers addObject:str(t)];
    info.trackers = trackers;
    return info;
}

+ (NSString *)torrentIDForResumeData:(NSData *)data error:(NSError **)error {
    lt::error_code ec;
    lt::add_torrent_params atp = lt::read_resume_data({static_cast<char const *>(data.bytes), static_cast<std::ptrdiff_t>(data.length)}, ec);
    if (ec) {
        if (error) *error = teb::makeError(TEBErrorCodeInvalidTorrent, ec);
        return nil;
    }
    std::string id = teb::idFor(atp.ti ? atp.ti->info_hashes() : atp.info_hashes);
    if (id.empty()) {
        if (error) *error = teb::makeError(TEBErrorCodeInvalidTorrent, @"The resume data has no info hash.");
        return nil;
    }
    return str(id);
}

+ (TEBCreateTorrentResult *)createTorrent:(TEBCreateTorrentOptions *)options
                                 progress:(void (^)(int, int))progress
                              isCancelled:(BOOL (^)(void))isCancelled
                                    error:(NSError **)error {
    std::string const source = cxx(options.sourcePath);
    if (source.empty()) {
        if (error) *error = teb::makeError(TEBErrorCodeInvalidArgument, @"Choose a file or folder to share.");
        return nil;
    }
    std::string const parent = cxx(options.sourcePath.stringByDeletingLastPathComponent);
    std::string const rootName = cxx(options.sourcePath.lastPathComponent);
    std::vector<std::string> patterns;
    for (NSString *p in options.excludePatterns) {
        std::string s = cxx([p stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet]);
        if (!s.empty()) patterns.push_back(s);
    }
    bool const includeHidden = options.includeHiddenFiles;

    try {
        // The predicate sees absolute paths; compare against the path relative to the source's parent.
        auto predicate = [&](std::string const &absolute) -> bool {
            std::string relative = absolute;
            if (relative.compare(0, parent.size(), parent) == 0) {
                relative = relative.substr(parent.size());
                if (!relative.empty() && relative[0] == '/') relative.erase(0, 1);
            }
            std::string inside = relative.size() > rootName.size() ? relative.substr(rootName.size() + 1) : std::string();
            if (!includeHidden && !inside.empty() && isHiddenComponent(inside)) return false;
            std::string const leaf = relative.substr(relative.find_last_of('/') == std::string::npos ? 0 : relative.find_last_of('/') + 1);
            for (auto const &pattern : patterns) {
                if (fnmatch(pattern.c_str(), leaf.c_str(), 0) == 0) return false;
                if (!inside.empty() && fnmatch(pattern.c_str(), inside.c_str(), FNM_PATHNAME) == 0) return false;
            }
            return true;
        };

        std::vector<lt::create_file_entry> files = lt::list_files(source, predicate, lt::create_torrent::symlinks);
        // Deterministic ordering regardless of directory enumeration order.
        std::sort(files.begin(), files.end(), [](lt::create_file_entry const &a, lt::create_file_entry const &b) {
            return a.filename < b.filename;
        });
        std::int64_t totalBytes = 0;
        for (auto const &f : files) totalBytes += f.size;
        if (files.empty() || totalBytes == 0) {
            if (error) *error = teb::makeError(TEBErrorCodeInvalidArgument, @"There are no non-empty files to share after exclusions.");
            return nil;
        }

        lt::create_flags_t flags = lt::create_torrent::symlinks;
        if (options.version == TEBTorrentVersionV1) flags |= lt::create_torrent::v1_only;
        if (options.version == TEBTorrentVersionV2) flags |= lt::create_torrent::v2_only;
        int pieceSize = options.pieceSize;
        if (pieceSize != 0 && (pieceSize < 16 * 1024 || (pieceSize & (pieceSize - 1)) != 0)) {
            if (error) *error = teb::makeError(TEBErrorCodeInvalidArgument, @"Piece size must be a power of two of at least 16 KiB.");
            return nil;
        }
        lt::create_torrent ct(std::move(files), pieceSize, flags);

        int tierFallback = 0;
        for (TEBTrackerEntry *t in options.trackers) {
            if (t.url.length == 0) continue;
            ct.add_tracker(cxx(t.url), t.tier >= 0 ? t.tier : tierFallback++);
        }
        for (NSString *seed in options.webSeeds) if (seed.length) ct.add_url_seed(cxx(seed));
        if (options.comment.length) ct.set_comment(options.comment.UTF8String);
        ct.set_creator(options.creator.length ? options.creator.UTF8String : "Torrentia");
        ct.set_creation_date(options.includeCreationDate ? std::time(nullptr) : 0);
        ct.set_priv(options.isPrivate);

        int const total = ct.num_pieces();
        lt::error_code ec;
        lt::settings_pack settings;
        settings.set_int(lt::settings_pack::hashing_threads, 2);
        auto callback = [&](lt::piece_index_t piece) {
            if (isCancelled && isCancelled()) throw CreationCancelled();
            if (progress) progress(static_cast<int>(piece) + 1, total);
        };
        lt::set_piece_hashes(ct, parent, settings, callback, ec);
        if (ec) {
            if (error) *error = teb::makeError(TEBErrorCodeIO, ec);
            return nil;
        }

        lt::entry e = ct.generate();
        if (options.source.length) e["info"]["source"] = cxx(options.source);
        std::vector<char> buffer;
        lt::bencode(std::back_inserter(buffer), e);
        NSData *data = [NSData dataWithBytes:buffer.data() length:buffer.size()];

        // Validate by parsing the result back through libtorrent.
        NSError *parseError = nil;
        TEBTorrentMetadata *metadata = [self parseTorrentData:data error:&parseError];
        if (!metadata) {
            if (error) *error = teb::makeError(TEBErrorCodeInvalidTorrent,
                [@"The generated torrent failed validation: " stringByAppendingString:parseError.localizedDescription ?: @"unknown"]);
            return nil;
        }
        TEBCreateTorrentResult *result = [[TEBCreateTorrentResult alloc] initInternal];
        result.torrentData = data;
        result.metadata = metadata;
        return result;
    } catch (CreationCancelled const &) {
        if (error) *error = teb::makeError(TEBErrorCodeCancelled, @"Torrent creation was cancelled.");
        return nil;
    } catch (std::exception const &ex) {
        if (error) *error = teb::makeError(TEBErrorCodeIO, str(ex.what()));
        return nil;
    }
}

@end
