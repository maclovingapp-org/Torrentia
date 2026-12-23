#import "TEBTypes.h"
#import "Internal/TEBInternalTypes.h"

NSErrorDomain const TEBErrorDomain = @"com.macloving.torrentia.TorrentEngineBridge";

#define TEB_INTERNAL_INIT \
    - (instancetype)initInternal { return [super init]; }

@implementation TEBTorrentStatus
TEB_INTERNAL_INIT
- (NSString *)description {
    return [NSString stringWithFormat:@"<TEBTorrentStatus %@ state=%ld progress=%.3f paused=%d>",
            self.torrentID, (long)self.state, self.progress, self.paused];
}
@end

@implementation TEBFileEntry
- (instancetype)initWithIndex:(NSInteger)index path:(NSString *)path rawPath:(NSString *)rawPath size:(int64_t)size
                       offset:(int64_t)offset flags:(TEBFileFlags)flags symlinkTarget:(NSString *)symlinkTarget {
    if ((self = [super init])) {
        _index = index; _path = [path copy]; _rawPath = [rawPath copy]; _size = size; _offset = offset;
        _flags = flags; _symlinkTarget = [symlinkTarget copy];
    }
    return self;
}
@end

@implementation TEBTrackerEntry
- (instancetype)initWithURL:(NSString *)url tier:(int)tier {
    if ((self = [super init])) { _url = [url copy]; _tier = tier; }
    return self;
}
@end

@implementation TEBTorrentMetadata
TEB_INTERNAL_INIT
@end

@implementation TEBMagnetInfo
TEB_INTERNAL_INIT
@end

@implementation TEBFileStatus
TEB_INTERNAL_INIT
@end

@implementation TEBPeer
TEB_INTERNAL_INIT
@end

@implementation TEBTracker
TEB_INTERNAL_INIT
@end

@implementation TEBEvent
TEB_INTERNAL_INIT
- (NSString *)description {
    return [NSString stringWithFormat:@"<TEBEvent type=%ld torrent=%@ message=%@>", (long)self.type, self.torrentID, self.message];
}
@end

@implementation TEBCreateTorrentResult
TEB_INTERNAL_INIT
@end

@implementation TEBAddTorrentParams
- (instancetype)init {
    if ((self = [super init])) {
        _savePath = @"";
        _extraTrackers = @[];
        _autoManaged = YES;
        _downloadLimit = 0;
        _uploadLimit = 0;
        _maxConnections = -1;
        _maxUploads = -1;
    }
    return self;
}
@end

@implementation TEBCreateTorrentOptions
- (instancetype)init {
    if ((self = [super init])) {
        _sourcePath = @"";
        _trackers = @[];
        _webSeeds = @[];
        _excludePatterns = @[];
        _includeCreationDate = YES;
        _version = TEBTorrentVersionHybrid;
    }
    return self;
}
@end
