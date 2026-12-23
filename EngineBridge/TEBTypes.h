//  TEBTypes.h — value objects exchanged between libtorrent (C++) and Swift.
//
//  Every class here is immutable after construction and therefore safe to share across
//  threads; they are annotated NS_SWIFT_SENDABLE. No C++ type appears in any public header.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSErrorDomain const TEBErrorDomain;

typedef NS_ENUM(NSInteger, TEBErrorCode) {
    TEBErrorCodeGeneric = 1,
    TEBErrorCodeInvalidTorrent = 2,
    TEBErrorCodeInvalidMagnet = 3,
    TEBErrorCodeDuplicateTorrent = 4,
    TEBErrorCodeTorrentNotFound = 5,
    TEBErrorCodeSessionStopped = 6,
    TEBErrorCodeCancelled = 7,
    TEBErrorCodeIO = 8,
    TEBErrorCodeInvalidArgument = 9,
};

typedef NS_ENUM(NSInteger, TEBTorrentState) {
    TEBTorrentStateCheckingFiles = 1,
    TEBTorrentStateDownloadingMetadata = 2,
    TEBTorrentStateDownloading = 3,
    TEBTorrentStateFinished = 4,
    TEBTorrentStateSeeding = 5,
    TEBTorrentStateCheckingResumeData = 7,
};

typedef NS_ENUM(NSInteger, TEBDiskBackend) {
    TEBDiskBackendPread = 0,
    TEBDiskBackendMmap = 1,
    TEBDiskBackendPosix = 2,
};

typedef NS_OPTIONS(uint32_t, TEBFileFlags) {
    TEBFileFlagPad = 1u << 0,
    TEBFileFlagHidden = 1u << 1,
    TEBFileFlagExecutable = 1u << 2,
    TEBFileFlagSymlink = 1u << 3,
};

// MARK: - Torrent status

NS_SWIFT_SENDABLE
@interface TEBTorrentStatus : NSObject
@property (nonatomic, readonly, copy) NSString *torrentID;
@property (nonatomic, readonly, copy, nullable) NSString *infoHashV1;
@property (nonatomic, readonly, copy, nullable) NSString *infoHashV2;
@property (nonatomic, readonly, copy) NSString *name;
@property (nonatomic, readonly) TEBTorrentState state;
@property (nonatomic, readonly) BOOL paused;
@property (nonatomic, readonly) BOOL autoManaged;
@property (nonatomic, readonly) BOOL sequential;
@property (nonatomic, readonly) BOOL hasMetadata;
@property (nonatomic, readonly) BOOL isPrivate;
@property (nonatomic, readonly) BOOL hasIncoming;
@property (nonatomic, readonly) BOOL movingStorage;
@property (nonatomic, readonly) BOOL isSeeding;
@property (nonatomic, readonly) BOOL isFinished;
@property (nonatomic, readonly, copy, nullable) NSString *errorMessage;
@property (nonatomic, readonly) double progress;
@property (nonatomic, readonly) int64_t totalWanted;
@property (nonatomic, readonly) int64_t totalWantedDone;
@property (nonatomic, readonly) int64_t totalSize;
@property (nonatomic, readonly) int64_t totalDone;
@property (nonatomic, readonly) int64_t downloadRate;
@property (nonatomic, readonly) int64_t uploadRate;
@property (nonatomic, readonly) int64_t allTimeDownload;
@property (nonatomic, readonly) int64_t allTimeUpload;
@property (nonatomic, readonly) int64_t sessionPayloadDownload;
@property (nonatomic, readonly) int64_t sessionPayloadUpload;
@property (nonatomic, readonly) int64_t failedBytes;
@property (nonatomic, readonly) int64_t redundantBytes;
@property (nonatomic, readonly) int numPeers;
@property (nonatomic, readonly) int numSeeds;
@property (nonatomic, readonly) int swarmComplete;     // -1 unknown
@property (nonatomic, readonly) int swarmIncomplete;   // -1 unknown
@property (nonatomic, readonly) double distributedCopies; // < 0 unknown
@property (nonatomic, readonly) int64_t addedTime;     // unix seconds
@property (nonatomic, readonly) int64_t completedTime; // unix seconds, 0 = never
@property (nonatomic, readonly) double secondsSinceDownload; // < 0 = never
@property (nonatomic, readonly) double secondsSinceUpload;   // < 0 = never
@property (nonatomic, readonly) int64_t activeSeconds;
@property (nonatomic, readonly) int64_t seedingSeconds;
@property (nonatomic, readonly) int64_t finishedSeconds;
@property (nonatomic, readonly, copy) NSString *savePath;
@property (nonatomic, readonly) int queuePosition;
@property (nonatomic, readonly) int downloadLimit;
@property (nonatomic, readonly) int uploadLimit;
@property (nonatomic, readonly) int connectionsLimit;
@property (nonatomic, readonly) int uploadsLimit;
@property (nonatomic, readonly, copy, nullable) NSString *currentTracker;
@property (nonatomic, readonly) int numPieces;
@property (nonatomic, readonly) int pieceLength;
@property (nonatomic, readonly) BOOL needsSaveResumeData;
- (instancetype)init NS_UNAVAILABLE;
@end

// MARK: - Metadata

NS_SWIFT_SENDABLE
@interface TEBFileEntry : NSObject
@property (nonatomic, readonly) NSInteger index;
@property (nonatomic, readonly, copy) NSString *path;        // as libtorrent will write it
@property (nonatomic, readonly, copy) NSString *rawPath;     // exactly as in the metadata
@property (nonatomic, readonly) int64_t size;
@property (nonatomic, readonly) int64_t offset;
@property (nonatomic, readonly) TEBFileFlags flags;
@property (nonatomic, readonly, copy, nullable) NSString *symlinkTarget;
- (instancetype)initWithIndex:(NSInteger)index path:(NSString *)path rawPath:(NSString *)rawPath size:(int64_t)size
                       offset:(int64_t)offset flags:(TEBFileFlags)flags symlinkTarget:(nullable NSString *)symlinkTarget NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
@end

NS_SWIFT_SENDABLE
@interface TEBTrackerEntry : NSObject
@property (nonatomic, readonly, copy) NSString *url;
@property (nonatomic, readonly) int tier;
- (instancetype)initWithURL:(NSString *)url tier:(int)tier NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
@end

NS_SWIFT_SENDABLE
@interface TEBTorrentMetadata : NSObject
@property (nonatomic, readonly, copy) NSString *name;
@property (nonatomic, readonly, copy, nullable) NSString *infoHashV1;
@property (nonatomic, readonly, copy, nullable) NSString *infoHashV2;
@property (nonatomic, readonly, copy) NSArray<TEBFileEntry *> *files;
@property (nonatomic, readonly) int64_t totalSize;
@property (nonatomic, readonly) int pieceLength;
@property (nonatomic, readonly) int numPieces;
@property (nonatomic, readonly, copy, nullable) NSString *comment;
@property (nonatomic, readonly, copy, nullable) NSString *creator;
@property (nonatomic, readonly) int64_t creationDate;   // unix seconds, 0 = absent
@property (nonatomic, readonly) BOOL isPrivate;
@property (nonatomic, readonly, copy) NSArray<TEBTrackerEntry *> *trackers;
@property (nonatomic, readonly, copy) NSArray<NSString *> *webSeeds;
@property (nonatomic, readonly, copy, nullable) NSData *torrentData;
- (instancetype)init NS_UNAVAILABLE;
@end

NS_SWIFT_SENDABLE
@interface TEBMagnetInfo : NSObject
@property (nonatomic, readonly, copy, nullable) NSString *infoHashV1;
@property (nonatomic, readonly, copy, nullable) NSString *infoHashV2;
@property (nonatomic, readonly, copy, nullable) NSString *name;
@property (nonatomic, readonly, copy) NSArray<NSString *> *trackers;
- (instancetype)init NS_UNAVAILABLE;
@end

// MARK: - Live detail

NS_SWIFT_SENDABLE
@interface TEBFileStatus : NSObject
@property (nonatomic, readonly) NSInteger index;
@property (nonatomic, readonly, copy) NSString *path;
@property (nonatomic, readonly) int64_t size;
@property (nonatomic, readonly) int64_t downloaded;
@property (nonatomic, readonly) int priority;
@property (nonatomic, readonly) TEBFileFlags flags;
@property (nonatomic, readonly) int firstPiece;
@property (nonatomic, readonly) int lastPiece;
@property (nonatomic, readonly) double availability;   // < 0 unknown
- (instancetype)init NS_UNAVAILABLE;
@end

typedef NS_OPTIONS(uint32_t, TEBPeerSource) {
    TEBPeerSourceTracker = 1u << 0,
    TEBPeerSourceDHT = 1u << 1,
    TEBPeerSourcePEX = 1u << 2,
    TEBPeerSourceLSD = 1u << 3,
    TEBPeerSourceResumeData = 1u << 4,
    TEBPeerSourceIncoming = 1u << 5,
};

NS_SWIFT_SENDABLE
@interface TEBPeer : NSObject
@property (nonatomic, readonly, copy) NSString *address;
@property (nonatomic, readonly) int port;
@property (nonatomic, readonly, copy) NSString *client;
@property (nonatomic, readonly) BOOL isUTP;
@property (nonatomic, readonly) BOOL isEncrypted;
@property (nonatomic, readonly) BOOL isIncoming;
@property (nonatomic, readonly) BOOL isSeed;
@property (nonatomic, readonly) BOOL isWebSeed;
@property (nonatomic, readonly) BOOL interesting;
@property (nonatomic, readonly) BOOL choked;
@property (nonatomic, readonly) BOOL remoteInterested;
@property (nonatomic, readonly) BOOL remoteChoked;
@property (nonatomic, readonly) BOOL snubbed;
@property (nonatomic, readonly) BOOL optimisticUnchoke;
@property (nonatomic, readonly) BOOL onParole;
@property (nonatomic, readonly) BOOL isConnecting;
@property (nonatomic, readonly) TEBPeerSource sources;
@property (nonatomic, readonly) double progress;
@property (nonatomic, readonly) int64_t downloadRate;
@property (nonatomic, readonly) int64_t uploadRate;
@property (nonatomic, readonly) int64_t totalDownload;
@property (nonatomic, readonly) int64_t totalUpload;
- (instancetype)init NS_UNAVAILABLE;
@end

NS_SWIFT_SENDABLE
@interface TEBTracker : NSObject
@property (nonatomic, readonly, copy) NSString *url;
@property (nonatomic, readonly) int tier;
@property (nonatomic, readonly) int source;          // libtorrent tracker_source bits
@property (nonatomic, readonly) BOOL verified;
@property (nonatomic, readonly) BOOL updating;
@property (nonatomic, readonly) BOOL enabled;
@property (nonatomic, readonly) int fails;
@property (nonatomic, readonly, copy, nullable) NSString *message;
@property (nonatomic, readonly, copy, nullable) NSString *lastError;
@property (nonatomic, readonly) double secondsUntilNextAnnounce;  // < 0 unknown
@property (nonatomic, readonly) BOOL announced;
@property (nonatomic, readonly) int scrapeComplete;
@property (nonatomic, readonly) int scrapeIncomplete;
@property (nonatomic, readonly) int scrapeDownloaded;
- (instancetype)init NS_UNAVAILABLE;
@end

// MARK: - Events

typedef NS_ENUM(NSInteger, TEBEventType) {
    TEBEventTypeTorrentAdded,
    TEBEventTypeTorrentRemoved,
    TEBEventTypeTorrentDeleted,
    TEBEventTypeTorrentDeleteFailed,
    TEBEventTypeStateUpdate,
    TEBEventTypeTorrentFinished,
    TEBEventTypeMetadataReceived,
    TEBEventTypeMetadataFailed,
    TEBEventTypeResumeDataSaved,
    TEBEventTypeResumeDataFailed,
    TEBEventTypeTorrentPaused,
    TEBEventTypeTorrentResumed,
    TEBEventTypeTorrentChecked,
    TEBEventTypeStorageMoved,
    TEBEventTypeStorageMoveFailed,
    TEBEventTypeFileRenamed,
    TEBEventTypeFileRenameFailed,
    TEBEventTypeFileCompleted,
    TEBEventTypeFileError,
    TEBEventTypeTorrentError,
    TEBEventTypeFastResumeRejected,
    TEBEventTypeTrackerError,
    TEBEventTypeTrackerWarning,
    TEBEventTypeTrackerReply,
    TEBEventTypeHashFailed,
    TEBEventTypeListenSucceeded,
    TEBEventTypeListenFailed,
    TEBEventTypePortMapped,
    TEBEventTypePortMapFailed,
    TEBEventTypeExternalAddress,
    TEBEventTypeSessionStats,
    TEBEventTypePerformanceWarning,
    TEBEventTypeSessionError,
    TEBEventTypeAlertsDropped,
};

NS_SWIFT_SENDABLE
@interface TEBEvent : NSObject
@property (nonatomic, readonly) TEBEventType type;
@property (nonatomic, readonly, copy, nullable) NSString *torrentID;
@property (nonatomic, readonly, copy, nullable) NSString *message;
/// Secondary text: a tracker URL, file path, new save path, listen address, or transport name.
@property (nonatomic, readonly, copy, nullable) NSString *detail;
@property (nonatomic, readonly) int64_t number;        // file/piece index, port, error code…
@property (nonatomic, readonly, copy, nullable) NSData *data;     // resume data
@property (nonatomic, readonly, copy, nullable) NSArray<TEBTorrentStatus *> *statuses;
@property (nonatomic, readonly, copy, nullable) NSDictionary<NSString *, NSNumber *> *counters;
- (instancetype)init NS_UNAVAILABLE;
@end

// MARK: - Add / create parameters

/// Mutable builder; create, fill and pass it on one thread.
@interface TEBAddTorrentParams : NSObject
@property (nonatomic, copy, nullable) NSData *torrentData;
@property (nonatomic, copy, nullable) NSString *magnetURI;
@property (nonatomic, copy, nullable) NSData *resumeData;
@property (nonatomic, copy) NSString *savePath;
@property (nonatomic, copy, nullable) NSArray<NSNumber *> *filePriorities;
@property (nonatomic, copy) NSArray<NSString *> *extraTrackers;
@property (nonatomic) BOOL paused;
@property (nonatomic) BOOL autoManaged;
@property (nonatomic) BOOL sequential;
@property (nonatomic) BOOL seedMode;
@property (nonatomic) BOOL disableDHT;
@property (nonatomic) BOOL disablePEX;
@property (nonatomic) BOOL disableLSD;
@property (nonatomic) int downloadLimit;
@property (nonatomic) int uploadLimit;
@property (nonatomic) int maxConnections;
@property (nonatomic) int maxUploads;
@property (nonatomic) BOOL preallocate;
@end

typedef NS_ENUM(NSInteger, TEBTorrentVersion) {
    TEBTorrentVersionHybrid = 0,
    TEBTorrentVersionV1 = 1,
    TEBTorrentVersionV2 = 2,
};

/// Mutable builder; create, fill and pass it on one thread.
@interface TEBCreateTorrentOptions : NSObject
@property (nonatomic, copy) NSString *sourcePath;
@property (nonatomic) int pieceSize;               // 0 = automatic
@property (nonatomic) TEBTorrentVersion version;
@property (nonatomic) BOOL isPrivate;
@property (nonatomic, copy) NSArray<TEBTrackerEntry *> *trackers;
@property (nonatomic, copy) NSArray<NSString *> *webSeeds;
@property (nonatomic, copy, nullable) NSString *comment;
@property (nonatomic, copy, nullable) NSString *source;
@property (nonatomic, copy, nullable) NSString *creator;
@property (nonatomic) BOOL includeCreationDate;
@property (nonatomic) BOOL includeHiddenFiles;
/// fnmatch(3) patterns matched against each path relative to the source and its file name.
@property (nonatomic, copy) NSArray<NSString *> *excludePatterns;
@end

NS_SWIFT_SENDABLE
@interface TEBCreateTorrentResult : NSObject
@property (nonatomic, readonly, copy) NSData *torrentData;
@property (nonatomic, readonly, strong) TEBTorrentMetadata *metadata;
- (instancetype)init NS_UNAVAILABLE;
@end

NS_ASSUME_NONNULL_END
