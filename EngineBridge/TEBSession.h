//  TEBSession.h — a narrow, thread-safe Objective-C façade over one libtorrent session.
//
//  Lifetime and threading rules
//  ----------------------------
//  * Every method may be called from any thread. libtorrent's session and torrent handles
//    are internally synchronised; the bridge's own tables are guarded by a mutex.
//  * Torrents are addressed by their stable ID string (v1 info hash hex, or v2 hex for
//    v2-only torrents). Handles never leave the bridge.
//  * Operations on a torrent that has been removed fail with TEBErrorCodeTorrentNotFound
//    (or are silently ignored for fire-and-forget commands). They never crash.
//  * Events are delivered on the bridge's private alert thread. The handler must not block;
//    Swift forwards them into an AsyncStream.
//  * -stop must be called before the last reference is released. It stops event delivery
//    (the handler is released and never called again once -stop returns), then tears the
//    session down, waiting at most `timeout` seconds for trackers to be told we're leaving.
//    After -stop every call is a harmless no-op returning an error or empty value.

#import <Foundation/Foundation.h>
#import <TorrentEngineBridge/TEBTypes.h>

NS_ASSUME_NONNULL_BEGIN

typedef void (^ NS_SWIFT_SENDABLE TEBEventHandler)(NSArray<TEBEvent *> *events);

NS_SWIFT_SENDABLE
@interface TEBSession : NSObject

/// Creates and starts a session. `settings` maps libtorrent setting names (e.g.
/// "listen_interfaces", "enable_dht") to NSNumber/NSString values. `sessionState` is data
/// previously returned by -sessionStateData (restores the DHT routing table).
- (nullable instancetype)initWithSettings:(NSDictionary<NSString *, id> *)settings
                             sessionState:(nullable NSData *)sessionState
                              diskBackend:(TEBDiskBackend)diskBackend
                                    error:(NSError **)error NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

/// Starts the alert thread. Calling it twice replaces nothing and is ignored.
- (void)startEventDeliveryWithHandler:(TEBEventHandler)handler;

/// Applies (a subset of) settings. Unknown names are ignored and returned.
- (NSArray<NSString *> *)applySettings:(NSDictionary<NSString *, id> *)settings;

/// Stops event delivery and destroys the session. Idempotent.
- (void)stopWithTimeout:(NSTimeInterval)timeout;
@property (nonatomic, readonly) BOOL isStopped;

// MARK: Torrents

/// Adds a torrent synchronously and returns its ID. Duplicate additions fail with
/// TEBErrorCodeDuplicateTorrent and put the existing ID in userInfo[@"torrentID"].
- (nullable NSString *)addTorrent:(TEBAddTorrentParams *)params error:(NSError **)error;
- (BOOL)removeTorrent:(NSString *)torrentID deleteFiles:(BOOL)deleteFiles error:(NSError **)error;
- (BOOL)containsTorrent:(NSString *)torrentID;
- (NSArray<NSString *> *)torrentIDs;

- (NSArray<TEBTorrentStatus *> *)allStatuses;
- (nullable TEBTorrentStatus *)statusForTorrent:(NSString *)torrentID;
/// Asks libtorrent to post a StateUpdate event with torrents that changed since last time.
- (void)postTorrentUpdates;
- (void)postSessionStats;

- (void)pauseTorrent:(NSString *)torrentID;
/// Resumes under queue management (the torrent may stay queued).
- (void)resumeTorrent:(NSString *)torrentID;
/// Resumes immediately, bypassing the queue.
- (void)forceStartTorrent:(NSString *)torrentID;
- (void)setAutoManaged:(BOOL)autoManaged torrent:(NSString *)torrentID;
- (void)forceRecheck:(NSString *)torrentID;
- (void)forceReannounce:(NSString *)torrentID;
- (void)scrapeTracker:(NSString *)torrentID;
- (void)setSequential:(BOOL)sequential torrent:(NSString *)torrentID;
- (void)setDownloadLimit:(int)bytesPerSecond uploadLimit:(int)uploadBytesPerSecond torrent:(NSString *)torrentID;
- (void)setMaxConnections:(int)connections maxUploads:(int)uploads torrent:(NSString *)torrentID;
- (void)moveStorage:(NSString *)torrentID toPath:(NSString *)path;
/// Points the torrent at a folder without moving anything, then checks the data found there.
- (void)locateStorage:(NSString *)torrentID atPath:(NSString *)path;
/// The torrent as a .torrent file, with its current trackers and web seeds; nil without metadata.
/// `resumeData` (saved with the info dictionary) supplies v2 piece layers when there are any.
- (nullable NSData *)torrentFileForTorrent:(NSString *)torrentID resumeData:(nullable NSData *)resumeData;
- (void)clearError:(NSString *)torrentID;
- (void)setPeerExchangeEnabled:(BOOL)enabled torrent:(NSString *)torrentID;

// Queue
- (void)queuePositionUp:(NSString *)torrentID;
- (void)queuePositionDown:(NSString *)torrentID;
- (void)queuePositionTop:(NSString *)torrentID;
- (void)queuePositionBottom:(NSString *)torrentID;
- (void)setQueuePosition:(int)position torrent:(NSString *)torrentID;

// Files
- (nullable NSArray<TEBFileStatus *> *)fileStatusesForTorrent:(NSString *)torrentID;
/// One file's current path relative to the save path, or nil when there is no such file.
- (nullable NSString *)pathOfFile:(NSInteger)fileIndex torrent:(NSString *)torrentID;
- (void)setFilePriorities:(NSArray<NSNumber *> *)priorities torrent:(NSString *)torrentID;
- (void)setPriority:(int)priority forFileIndexes:(NSIndexSet *)indexes torrent:(NSString *)torrentID;
- (void)renameFile:(NSInteger)fileIndex to:(NSString *)newRelativePath torrent:(NSString *)torrentID;
- (nullable TEBTorrentMetadata *)metadataForTorrent:(NSString *)torrentID;

// Pieces (one byte per piece: 0 missing, 1 downloading, 2 have)
- (nullable NSData *)pieceStatesForTorrent:(NSString *)torrentID;
/// One byte per piece: number of connected peers having it, clipped to 255.
- (nullable NSData *)pieceAvailabilityForTorrent:(NSString *)torrentID;
- (BOOL)havePiecesFrom:(int)firstPiece through:(int)lastPiece torrent:(NSString *)torrentID;
/// Piece range covering bytes [offset, offset+length) of a file; returns NO if unknown.
- (BOOL)pieceRangeForFile:(NSInteger)fileIndex offset:(int64_t)offset length:(int64_t)length
                  torrent:(NSString *)torrentID first:(int *)first last:(int *)last;
- (void)setPieceDeadlines:(NSArray<NSNumber *> *)pieces startingMilliseconds:(int)milliseconds
                     step:(int)stepMilliseconds torrent:(NSString *)torrentID;
- (void)clearPieceDeadlines:(NSString *)torrentID;
- (void)setPiecePriority:(int)priority pieces:(NSArray<NSNumber *> *)pieces torrent:(NSString *)torrentID;

// Peers and trackers
- (nullable NSArray<TEBPeer *> *)peersForTorrent:(NSString *)torrentID;
- (void)connectPeer:(NSString *)address port:(int)port torrent:(NSString *)torrentID;
- (nullable NSArray<TEBTracker *> *)trackersForTorrent:(NSString *)torrentID;
- (void)replaceTrackers:(NSArray<TEBTrackerEntry *> *)trackers torrent:(NSString *)torrentID;
- (void)addTracker:(TEBTrackerEntry *)tracker torrent:(NSString *)torrentID;
- (nullable NSArray<NSString *> *)webSeedsForTorrent:(NSString *)torrentID;
- (void)addWebSeed:(NSString *)url torrent:(NSString *)torrentID;
- (void)removeWebSeed:(NSString *)url torrent:(NSString *)torrentID;

// Resume data
/// Requests resume data; it arrives as a ResumeDataSaved or ResumeDataFailed event.
/// Returns NO if the torrent is unknown. `onlyIfModified` skips unchanged torrents.
- (BOOL)requestResumeData:(NSString *)torrentID onlyIfModified:(BOOL)onlyIfModified;
/// Requests resume data for every torrent that needs saving; returns how many requests were made.
- (NSInteger)requestResumeDataForAllOnlyIfModified:(BOOL)onlyIfModified;

// Session
- (nullable NSData *)sessionStateData;
- (void)pauseSession;
- (void)resumeSession;
@property (nonatomic, readonly) BOOL isSessionPaused;
@property (nonatomic, readonly) int listenPort;
@property (nonatomic, readonly) BOOL isListening;
/// Replaces the IP filter. Ranges are packed big-endian: IPv4 8 bytes/range, IPv6 32 bytes/range.
- (void)setIPFilterIPv4:(NSData *)v4Ranges IPv6:(NSData *)v6Ranges;
/// When YES, peers on the local network (and loopback) count against the global speed
/// limits. libtorrent's default exempts them.
- (void)setRateLimitsApplyToLocalPeers:(BOOL)apply;
/// Counter names the SessionStats event reports.
+ (NSArray<NSString *> *)reportedCounterNames;

@end

/// Stateless helpers that don't need a session.
NS_SWIFT_SENDABLE
@interface TEBTorrentFactory : NSObject
+ (NSString *)libtorrentVersion;
+ (nullable TEBTorrentMetadata *)parseTorrentData:(NSData *)data error:(NSError **)error;
+ (nullable TEBMagnetInfo *)parseMagnetURI:(NSString *)uri error:(NSError **)error;
/// Hashes the source and returns a validated .torrent. Runs on the calling thread; call it
/// off the main thread. `progress` receives (piecesHashed, totalPieces); returning YES from
/// `isCancelled` aborts with TEBErrorCodeCancelled.
+ (nullable TEBCreateTorrentResult *)createTorrent:(TEBCreateTorrentOptions *)options
                                          progress:(nullable void (^ NS_SWIFT_SENDABLE)(int done, int total))progress
                                       isCancelled:(nullable BOOL (^ NS_SWIFT_SENDABLE)(void))isCancelled
                                             error:(NSError **)error;
/// Decodes resume data and returns its torrent ID (used to validate stored resume files).
+ (nullable NSString *)torrentIDForResumeData:(NSData *)data error:(NSError **)error;
- (instancetype)init NS_UNAVAILABLE;
@end

/// Generates a self-signed TLS identity for Remote Access with OpenSSL.
NS_SWIFT_SENDABLE
@interface TEBCertificateFactory : NSObject
/// Returns PKCS#12 data (EC P-256 key + certificate) protected by `password`.
+ (nullable NSData *)selfSignedPKCS12WithCommonName:(NSString *)commonName
                                           dnsNames:(NSArray<NSString *> *)dnsNames
                                        ipAddresses:(NSArray<NSString *> *)ipAddresses
                                           validDays:(int)validDays
                                           password:(NSString *)password
                                    sha256Fingerprint:(NSString * _Nullable * _Nullable)fingerprint
                                              error:(NSError **)error;
- (instancetype)init NS_UNAVAILABLE;
@end

NS_ASSUME_NONNULL_END
