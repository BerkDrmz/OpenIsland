// OpenIsland MediaBridge: sistem geneli "Şimdi Çalıyor" bilgisini satır başına bir JSON olarak yazar.
//
// Yoklama ve zamanlayıcı yoktur: yalnız MediaRemote bildirimi gelince çalışır, bildirim yağmurunu tek okumada birleştirir
// ve değişen alanları yazar. Kapak yalnız değiştiğinde gönderilir. OpenIsland kapanınca bu süreç de kapanır.
//   {"type":"data","diff":false,"payload":{…}}   ilk durum
//   {"type":"data","diff":true,"payload":{…}}    değişen alanlar (null: alan kalktı)
//   {"type":"data","diff":false,"payload":null}  çalan yok
#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <sys/event.h>
#import <unistd.h>

static void *mediaRemote;

static void *symbol(const char *name) { return mediaRemote ? dlsym(mediaRemote, name) : NULL; }

static NSString *infoKey(NSString *name) { return [@"kMRMediaRemoteNowPlayingInfo" stringByAppendingString:name]; }

@interface MediaBridge : NSObject
@end

@implementation MediaBridge {
    dispatch_queue_t _queue;
    dispatch_source_t _parent;
    NSDictionary *_last;
    NSData *_lastArtwork;
    BOOL _hasWritten;
    BOOL _isScheduled;
    void (*_getInfo)(dispatch_queue_t, void (^)(CFDictionaryRef));
    void (*_getPlaying)(dispatch_queue_t, void (^)(Boolean));
    void (*_getClient)(dispatch_queue_t, void (^)(id));
    CFStringRef (*_bundleID)(id);
    CFStringRef (*_parentBundleID)(id);
}

- (BOOL)start {
    _queue = dispatch_queue_create("io.github.openisland.media-bridge", dispatch_queue_attr_make_with_qos_class(NULL, QOS_CLASS_UTILITY, 0));
    _getInfo = symbol("MRMediaRemoteGetNowPlayingInfo");
    _getPlaying = symbol("MRMediaRemoteGetNowPlayingApplicationIsPlaying");
    _getClient = symbol("MRMediaRemoteGetNowPlayingClient");
    _bundleID = symbol("MRNowPlayingClientGetBundleIdentifier");
    _parentBundleID = symbol("MRNowPlayingClientGetParentAppBundleIdentifier");
    void (*registerForNotifications)(dispatch_queue_t) = symbol("MRMediaRemoteRegisterForNowPlayingNotifications");
    if (!_getInfo || !_getPlaying || !registerForNotifications) return NO;

    pid_t parent = getppid();
    _parent = dispatch_source_create(DISPATCH_SOURCE_TYPE_PROC, (uintptr_t)parent, DISPATCH_PROC_EXIT, _queue);
    dispatch_source_set_event_handler(_parent, ^{ _exit(0); });
    dispatch_resume(_parent);
    if (parent <= 1) return NO;

    for (NSString *name in @[@"kMRMediaRemoteNowPlayingInfoDidChangeNotification",
                             @"kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification",
                             @"kMRMediaRemoteNowPlayingApplicationDidChangeNotification"]) {
        [NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:nil usingBlock:^(NSNotification *note) {
            dispatch_async(self->_queue, ^{ [self schedule]; });
        }];
    }
    registerForNotifications(_queue);
    dispatch_async(_queue, ^{ [self read]; });
    return YES;
}

/// Parça değişiminde art arda gelen bildirimler tek okumaya iner.
- (void)schedule {
    if (_isScheduled) return;
    _isScheduled = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 80 * NSEC_PER_MSEC), _queue, ^{
        self->_isScheduled = NO;
        [self read];
    });
}

- (void)read {
    _getInfo(_queue, ^(CFDictionaryRef raw) {
        NSDictionary *info = [(__bridge NSDictionary *)raw copy];
        self->_getPlaying(self->_queue, ^(Boolean playing) {
            if (!self->_getClient) { [self publish:info playing:playing client:nil]; return; }
            self->_getClient(self->_queue, ^(id client) { [self publish:info playing:playing client:client]; });
        });
    });
}

- (void)publish:(NSDictionary *)info playing:(BOOL)playing client:(id)client {
    NSString *title = info[infoKey(@"Title")];
    if (![title isKindOfClass:NSString.class] || title.length == 0) {
        if (_hasWritten && !_last) return;
        _last = nil;
        _lastArtwork = nil;
        [self write:@{@"type": @"data", @"diff": @NO, @"payload": NSNull.null}];
        return;
    }
    NSMutableDictionary *payload = [NSMutableDictionary dictionaryWithObject:title forKey:@"title"];
    payload[@"playing"] = playing ? @YES : @NO;
    for (NSArray *pair in @[@[@"artist", @"Artist"], @[@"album", @"Album"]]) {
        id value = info[infoKey(pair[1])];
        if ([value isKindOfClass:NSString.class]) payload[pair[0]] = value;
    }
    for (NSArray *pair in @[@[@"duration", @"Duration"], @[@"elapsedTime", @"ElapsedTime"], @[@"playbackRate", @"PlaybackRate"]]) {
        id value = info[infoKey(pair[1])];
        // Canlı yayının süresi sonsuzdur; JSON sonlu sayı ister.
        if ([value isKindOfClass:NSNumber.class] && isfinite([value doubleValue])) payload[pair[0]] = value;
    }
    NSDate *timestamp = info[infoKey(@"Timestamp")];
    if ([timestamp isKindOfClass:NSDate.class]) payload[@"timestamp"] = @(timestamp.timeIntervalSince1970);
    if (client) {
        NSString *bundle = _bundleID ? (__bridge NSString *)_bundleID(client) : nil;
        NSString *parent = _parentBundleID ? (__bridge NSString *)_parentBundleID(client) : nil;
        if (bundle.length) payload[@"bundleIdentifier"] = [bundle copy];
        if (parent.length) payload[@"parentApplicationBundleIdentifier"] = [parent copy];
    }
    NSData *artwork = info[infoKey(@"ArtworkData")];
    if (![artwork isKindOfClass:NSData.class] || artwork.length == 0) artwork = nil;

    NSMutableDictionary *changes = _last ? [NSMutableDictionary dictionary] : [payload mutableCopy];
    if (_last) {
        for (NSString *key in payload) if (![payload[key] isEqual:_last[key]]) changes[key] = payload[key];
        for (NSString *key in _last) if (!payload[key]) changes[key] = NSNull.null;
    }
    if (artwork != _lastArtwork && ![artwork isEqual:_lastArtwork]) {
        changes[@"artworkData"] = artwork ? [artwork base64EncodedStringWithOptions:0] : (id)NSNull.null;
    }
    BOOL isDiff = _last != nil;
    _last = payload;
    _lastArtwork = artwork;
    if (changes.count == 0) return;
    [self write:@{@"type": @"data", @"diff": isDiff ? @YES : @NO, @"payload": changes}];
}

- (void)write:(NSDictionary *)object {
    NSMutableData *line = [[NSJSONSerialization dataWithJSONObject:object options:0 error:nil] mutableCopy];
    if (!line) return;
    [line appendBytes:"\n" length:1];
    _hasWritten = YES;
    const char *bytes = line.bytes;
    size_t left = line.length;
    while (left > 0) {
        ssize_t count = write(STDOUT_FILENO, bytes, left);
        if (count < 0 && errno == EINTR) continue;
        if (count <= 0) _exit(0); // okuyan yok
        bytes += count;
        left -= (size_t)count;
    }
}
@end

/// perl'ün XS çağrısı; geri dönmez, süreci çıkış koduyla bitirir.
__attribute__((visibility("default"))) void openisland_media_bridge(void *interpreter, void *cv) {
    @autoreleasepool {
        mediaRemote = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_LAZY);
        NSString *command = @(getenv("OPENISLAND_MEDIA_COMMAND") ?: "");
        long long value = atoll(getenv("OPENISLAND_MEDIA_VALUE") ?: "0");
        if ([command isEqual:@"stream"]) {
            static MediaBridge *bridge;
            bridge = [MediaBridge new];
            if (![bridge start]) _exit(1);
        } else if ([command isEqual:@"send"]) {
            Boolean (*send)(int, id) = symbol("MRMediaRemoteSendCommand");
            Boolean accepted = send && send((int)value, nil);
            CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.1, false); // komut XPC ile gider
            _exit(accepted ? 0 : 1);
        } else if ([command isEqual:@"seek"]) {
            void (*seek)(double) = symbol("MRMediaRemoteSetElapsedTime");
            if (!seek || value < 0) _exit(1);
            seek((double)value / 1e6);
            CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.1, false);
            _exit(0);
        } else {
            _exit(64);
        }
    }
    CFRunLoopRun();
    _exit(1);
}
