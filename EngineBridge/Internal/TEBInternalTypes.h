// Internal: readwrite redeclarations and C++ conversion helpers. Never exported.
#pragma once
#import <Foundation/Foundation.h>
#import "../TEBTypes.h"

NS_ASSUME_NONNULL_BEGIN

@interface TEBTorrentStatus ()
@property (nonatomic, copy) NSString *torrentID;
@property (nonatomic, copy, nullable) NSString *infoHashV1;
@property (nonatomic, copy, nullable) NSString *infoHashV2;
@property (nonatomic, copy) NSString *name;
@property (nonatomic) TEBTorrentState state;
@property (nonatomic) BOOL paused;
@property (nonatomic) BOOL autoManaged;
@property (nonatomic) BOOL sequential;
@property (nonatomic) BOOL hasMetadata;
@property (nonatomic) BOOL isPrivate;
@property (nonatomic) BOOL hasIncoming;
@property (nonatomic) BOOL movingStorage;
@property (nonatomic) BOOL isSeeding;
@property (nonatomic) BOOL isFinished;
@property (nonatomic, copy, nullable) NSString *errorMessage;
@property (nonatomic) double progress;
@property (nonatomic) int64_t totalWanted;
@property (nonatomic) int64_t totalWantedDone;
@property (nonatomic) int64_t totalSize;
@property (nonatomic) int64_t totalDone;
@property (nonatomic) int64_t downloadRate;
@property (nonatomic) int64_t uploadRate;
@property (nonatomic) int64_t allTimeDownload;
@property (nonatomic) int64_t allTimeUpload;
@property (nonatomic) int64_t sessionPayloadDownload;
@property (nonatomic) int64_t sessionPayloadUpload;
@property (nonatomic) int64_t failedBytes;
@property (nonatomic) int64_t redundantBytes;
@property (nonatomic) int numPeers;
@property (nonatomic) int numSeeds;
@property (nonatomic) int swarmComplete;     // -1 unknown
@property (nonatomic) int swarmIncomplete;   // -1 unknown
@property (nonatomic) double distributedCopies; // < 0 unknown
@property (nonatomic) int64_t addedTime;     // unix seconds
@property (nonatomic) int64_t completedTime; // unix seconds, 0 = never
@property (nonatomic) double secondsSinceDownload; // < 0 = never
@property (nonatomic) double secondsSinceUpload;   // < 0 = never
@property (nonatomic) int64_t activeSeconds;
@property (nonatomic) int64_t seedingSeconds;
@property (nonatomic) int64_t finishedSeconds;
@property (nonatomic, copy) NSString *savePath;
@property (nonatomic) int queuePosition;
@property (nonatomic) int downloadLimit;
@property (nonatomic) int uploadLimit;
@property (nonatomic) int connectionsLimit;
@property (nonatomic) int uploadsLimit;
@property (nonatomic, copy, nullable) NSString *currentTracker;
@property (nonatomic) int numPieces;
@property (nonatomic) int pieceLength;
@property (nonatomic) BOOL needsSaveResumeData;
- (instancetype)initInternal;
@end

@interface TEBFileEntry ()
@property (nonatomic) NSInteger index;
@property (nonatomic, copy) NSString *path;        // as libtorrent will write it
@property (nonatomic, copy) NSString *rawPath;     // exactly as in the metadata
@property (nonatomic) int64_t size;
@property (nonatomic) int64_t offset;
@property (nonatomic) TEBFileFlags flags;
@property (nonatomic, copy, nullable) NSString *symlinkTarget;
@end

@interface TEBTrackerEntry ()
@property (nonatomic, copy) NSString *url;
@property (nonatomic) int tier;
@end

@interface TEBTorrentMetadata ()
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy, nullable) NSString *infoHashV1;
@property (nonatomic, copy, nullable) NSString *infoHashV2;
@property (nonatomic, copy) NSArray<TEBFileEntry *> *files;
@property (nonatomic) int64_t totalSize;
@property (nonatomic) int pieceLength;
@property (nonatomic) int numPieces;
@property (nonatomic, copy, nullable) NSString *comment;
@property (nonatomic, copy, nullable) NSString *creator;
@property (nonatomic) int64_t creationDate;   // unix seconds, 0 = absent
@property (nonatomic) BOOL isPrivate;
@property (nonatomic, copy) NSArray<TEBTrackerEntry *> *trackers;
@property (nonatomic, copy) NSArray<NSString *> *webSeeds;
@property (nonatomic, copy, nullable) NSData *torrentData;
- (instancetype)initInternal;
@end

@interface TEBMagnetInfo ()
@property (nonatomic, copy, nullable) NSString *infoHashV1;
@property (nonatomic, copy, nullable) NSString *infoHashV2;
@property (nonatomic, copy, nullable) NSString *name;
@property (nonatomic, copy) NSArray<NSString *> *trackers;
- (instancetype)initInternal;
@end

@interface TEBFileStatus ()
@property (nonatomic) NSInteger index;
@property (nonatomic, copy) NSString *path;
@property (nonatomic) int64_t size;
@property (nonatomic) int64_t downloaded;
@property (nonatomic) int priority;
@property (nonatomic) TEBFileFlags flags;
@property (nonatomic) int firstPiece;
@property (nonatomic) int lastPiece;
@property (nonatomic) double availability;   // < 0 unknown
- (instancetype)initInternal;
@end

@interface TEBPeer ()
@property (nonatomic, copy) NSString *address;
@property (nonatomic) int port;
@property (nonatomic, copy) NSString *client;
@property (nonatomic) BOOL isUTP;
@property (nonatomic) BOOL isEncrypted;
@property (nonatomic) BOOL isIncoming;
@property (nonatomic) BOOL isSeed;
@property (nonatomic) BOOL isWebSeed;
@property (nonatomic) BOOL interesting;
@property (nonatomic) BOOL choked;
@property (nonatomic) BOOL remoteInterested;
@property (nonatomic) BOOL remoteChoked;
@property (nonatomic) BOOL snubbed;
@property (nonatomic) BOOL optimisticUnchoke;
@property (nonatomic) BOOL onParole;
@property (nonatomic) BOOL isConnecting;
@property (nonatomic) TEBPeerSource sources;
@property (nonatomic) double progress;
@property (nonatomic) int64_t downloadRate;
@property (nonatomic) int64_t uploadRate;
@property (nonatomic) int64_t totalDownload;
@property (nonatomic) int64_t totalUpload;
- (instancetype)initInternal;
@end

@interface TEBTracker ()
@property (nonatomic, copy) NSString *url;
@property (nonatomic) int tier;
@property (nonatomic) int source;          // libtorrent tracker_source bits
@property (nonatomic) BOOL verified;
@property (nonatomic) BOOL updating;
@property (nonatomic) BOOL enabled;
@property (nonatomic) int fails;
@property (nonatomic, copy, nullable) NSString *message;
@property (nonatomic, copy, nullable) NSString *lastError;
@property (nonatomic) double secondsUntilNextAnnounce;  // < 0 unknown
@property (nonatomic) BOOL announced;
@property (nonatomic) int scrapeComplete;
@property (nonatomic) int scrapeIncomplete;
@property (nonatomic) int scrapeDownloaded;
- (instancetype)initInternal;
@end

@interface TEBEvent ()
@property (nonatomic) TEBEventType type;
@property (nonatomic, copy, nullable) NSString *torrentID;
@property (nonatomic, copy, nullable) NSString *message;
@property (nonatomic, copy, nullable) NSString *detail;
@property (nonatomic) int64_t number;        // file/piece index, port, error code…
@property (nonatomic, copy, nullable) NSData *data;     // resume data
@property (nonatomic, copy, nullable) NSArray<TEBTorrentStatus *> *statuses;
@property (nonatomic, copy, nullable) NSDictionary<NSString *, NSNumber *> *counters;
- (instancetype)initInternal;
@end

@interface TEBCreateTorrentResult ()
@property (nonatomic, copy) NSData *torrentData;
@property (nonatomic, strong) TEBTorrentMetadata *metadata;
- (instancetype)initInternal;
@end

NS_ASSUME_NONNULL_END
