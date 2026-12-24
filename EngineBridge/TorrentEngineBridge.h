//  TorrentEngineBridge — Objective-C++ bridge between libtorrent-rasterbar 2.1.3 and Swift.
//
//  Public headers contain only Foundation types. libtorrent, Boost and OpenSSL headers are
//  included exclusively from .mm files inside this framework.

#import <Foundation/Foundation.h>

FOUNDATION_EXPORT double TorrentEngineBridgeVersionNumber;
FOUNDATION_EXPORT const unsigned char TorrentEngineBridgeVersionString[];

#import <TorrentEngineBridge/TEBTypes.h>
#import <TorrentEngineBridge/TEBSession.h>
