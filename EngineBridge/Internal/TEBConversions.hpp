// Internal C++ helpers shared by the bridge's .mm files. Never included by public headers.
#pragma once

#import <Foundation/Foundation.h>
#import "TEBInternalTypes.h"

#include <libtorrent/add_torrent_params.hpp>
#include <libtorrent/announce_entry.hpp>
#include <libtorrent/bdecode.hpp>
#include <libtorrent/error_code.hpp>
#include <libtorrent/file_storage.hpp>
#include <libtorrent/hex.hpp>
#include <libtorrent/info_hash.hpp>
#include <libtorrent/peer_info.hpp>
#include <libtorrent/time.hpp>
#include <libtorrent/torrent_info.hpp>
#include <libtorrent/torrent_status.hpp>

#include <string>
#include <vector>

namespace teb {

namespace lt = libtorrent;

/// UTF-8 string → NSString. Torrent metadata is supposed to be UTF-8 but often isn't;
/// fall back to Latin-1 so a name is never lost.
inline NSString *str(std::string const &s) {
    if (s.empty()) return @"";
    NSString *r = [[NSString alloc] initWithBytes:s.data() length:s.size() encoding:NSUTF8StringEncoding];
    if (!r) r = [[NSString alloc] initWithBytes:s.data() length:s.size() encoding:NSISOLatin1StringEncoding];
    return r ?: @"";
}

inline NSString *strOrNil(std::string const &s) { return s.empty() ? nil : str(s); }

inline std::string cxx(NSString *s) { return s ? std::string(s.UTF8String ?: "") : std::string(); }

inline std::string hex(lt::sha1_hash const &h) { return lt::aux::to_hex({h.data(), static_cast<std::ptrdiff_t>(h.size())}); }
inline std::string hex(lt::sha256_hash const &h) { return lt::aux::to_hex({h.data(), static_cast<std::ptrdiff_t>(h.size())}); }

/// Torrentia's stable torrent identifier: v1 hex when present, otherwise v2 hex.
inline std::string idFor(lt::info_hash_t const &ih) {
    if (ih.has_v1()) return hex(ih.v1);
    if (ih.has_v2()) return hex(ih.v2);
    return std::string();
}

inline NSString *v1Hex(lt::info_hash_t const &ih) { return ih.has_v1() ? str(hex(ih.v1)) : nil; }
inline NSString *v2Hex(lt::info_hash_t const &ih) { return ih.has_v2() ? str(hex(ih.v2)) : nil; }

inline NSError *makeError(TEBErrorCode code, NSString *message, NSDictionary *extra = nil) {
    NSMutableDictionary *info = [NSMutableDictionary dictionaryWithObject:message ?: @"Unknown error"
                                                                   forKey:NSLocalizedDescriptionKey];
    if (extra) [info addEntriesFromDictionary:extra];
    return [NSError errorWithDomain:TEBErrorDomain code:code userInfo:info];
}

inline NSError *makeError(TEBErrorCode code, lt::error_code const &ec) {
    return makeError(code, str(ec.message()), @{ @"libtorrentCategory": str(ec.category().name()),
                                                 @"libtorrentValue": @(ec.value()) });
}

inline TEBFileFlags fileFlags(lt::file_flags_t f) {
    TEBFileFlags r = 0;
    if (f & lt::file_storage::flag_pad_file) r |= TEBFileFlagPad;
    if (f & lt::file_storage::flag_hidden) r |= TEBFileFlagHidden;
    if (f & lt::file_storage::flag_executable) r |= TEBFileFlagExecutable;
    if (f & lt::file_storage::flag_symlink) r |= TEBFileFlagSymlink;
    return r;
}

/// Seconds since a libtorrent steady-clock timestamp, or -1 when it was never set.
inline double secondsSince(lt::time_point tp) {
    if (tp.time_since_epoch().count() == 0) return -1;
    auto d = lt::clock_type::now() - tp;
    return std::chrono::duration<double>(d).count();
}

TEBTorrentStatus *makeStatus(lt::torrent_status const &st, std::string const &torrentID);

/// Extracts the file paths exactly as written in an info dictionary (before libtorrent's
/// sanitising), in libtorrent's file order. Returns an empty vector if the structure is
/// unexpected; callers then fall back to the sanitised paths.
std::vector<std::string> rawPathsFromInfo(lt::bdecode_node const &info);

TEBTorrentMetadata *makeMetadata(lt::torrent_info const &ti, std::vector<std::string> const &rawPaths,
                                 lt::renamed_files const *renamed, NSData *torrentData);

TEBPeer *makePeer(lt::peer_info const &p);
TEBTracker *makeTracker(lt::announce_entry const &ae);

} // namespace teb
