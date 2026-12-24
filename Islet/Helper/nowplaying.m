// Loaded into /usr/bin/perl, which macOS allows to use MediaRemote (third-party apps have been locked out
// since macOS 15.4). The technique comes from https://github.com/ungive/mediaremote-adapter (BSD-3).
//
// Writes one line per change:  playing \t elapsed \t duration \t rate \t bundle \t tint \t artBytes \t title \t artist \t album \n
// followed by artBytes of raw premultiplied RGBA, square. artBytes is -1 when the artwork is unchanged.
// Scaling and tinting happen here so the app never decodes an image.
// Reads commands from stdin: "c <MRCommand>", "s <seconds>", "a" (send the artwork again). Exits on EOF.

#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>
#import <ImageIO/ImageIO.h>
#import <dlfcn.h>
#import <malloc/malloc.h>
#import <unistd.h>

#define SIDE 208

static dispatch_queue_t q;
static void (*getInfo)(dispatch_queue_t, void (^)(NSDictionary *));
static void (*getPlaying)(dispatch_queue_t, void (^)(bool));
static void (*getClient)(dispatch_queue_t, void (^)(id));
static bool (*sendCommand)(int, id);
static void (*setElapsed)(double);
static void (*registerNotes)(dispatch_queue_t);

static NSUInteger lastArt;  // a fingerprint; the encoded image itself can be megabytes
static NSUInteger fingerprint(NSData *d) {
    if (!d.length) return 0;
    const unsigned char *b = d.bytes; NSUInteger h = 1469598103934665603u;
    for (NSUInteger i = 0, step = MAX(d.length / 4096, 1); i < d.length; i += step) h = (h ^ b[i]) * 1099511628211u;
    return h ^ d.length;
}
static NSString *lastLine;
static BOOL pending;

static void emit(const void *b, size_t n) {
    while (n) { ssize_t w = write(1, b, n); if (w <= 0) _exit(0); b = (const char *)b + w; n -= w; }
}

static NSData *scale(NSData *src, unsigned *tint) {
    CGImageSourceRef s = CGImageSourceCreateWithData((__bridge CFDataRef)src, NULL);
    if (!s) return nil;
    NSDictionary *o = @{ (id)kCGImageSourceCreateThumbnailFromImageAlways: @YES, (id)kCGImageSourceThumbnailMaxPixelSize: @(SIDE * 2),
                         (id)kCGImageSourceShouldCache: @NO };
    CGImageRef i = CGImageSourceCreateThumbnailAtIndex(s, 0, (__bridge CFDictionaryRef)o);
    CFRelease(s);
    if (!i) return nil;
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    double w = CGImageGetWidth(i), h = CGImageGetHeight(i), k = SIDE / MIN(w, h);
    NSMutableData *d = [NSMutableData dataWithLength:SIDE * SIDE * 4];
    CGContextRef c = CGBitmapContextCreate(d.mutableBytes, SIDE, SIDE, 8, SIDE * 4, cs, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGContextSetInterpolationQuality(c, kCGInterpolationHigh);
    CGContextDrawImage(c, CGRectMake((SIDE - w * k) / 2, (SIDE - h * k) / 2, w * k, h * k), i);
    CGContextRelease(c);
    // Tint: the most colourful of 8x8 averages, lifted so it reads on black.
    unsigned char t[8 * 8 * 4] = {0};
    c = CGBitmapContextCreate(t, 8, 8, 8, 32, cs, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGContextSetInterpolationQuality(c, kCGInterpolationHigh);
    CGContextDrawImage(c, CGRectMake(0, 0, 8, 8), i);
    CGContextRelease(c); CGColorSpaceRelease(cs); CGImageRelease(i);
    double best = -1, r = 255, g = 255, b = 255;
    for (int p = 0; p < 64; p++) {
        double R = t[p*4], G = t[p*4+1], B = t[p*4+2], hi = MAX(R, MAX(G, B)), lo = MIN(R, MIN(G, B));
        double score = hi ? (hi - lo) / hi * sqrt(hi) : 0;
        if (score > best) { best = score; r = R; g = G; b = B; }
    }
    double hi = MAX(r, MAX(g, b));
    if (hi < 1) r = g = b = hi = 255;
    k = 235 / hi; r *= k; g *= k; b *= k;
    double lift = 60;  // pulls very saturated colours towards white
    r = lift + r * (255 - lift) / 255; g = lift + g * (255 - lift) / 255; b = lift + b * (255 - lift) / 255;
    *tint = ((unsigned)r << 16) | ((unsigned)g << 8) | (unsigned)b;
    return d;
}

static NSString *clean(id s) {
    if (![s isKindOfClass:NSString.class]) return @"";
    return [[s componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"\t\n\r"]] componentsJoinedByString:@" "];
}

static void refresh(void);

static void publish(NSDictionary *info, bool playing, NSString *bundle) {
    static unsigned tint = 0xffffff;
    static NSString *lastTrack, *waitingFor;
    #define K(x) info[@"kMRMediaRemoteNowPlayingInfo" x]
    NSString *title = clean(K("Title"));
    if (!title.length) { info = nil; playing = false; bundle = @""; }
    NSData *art = K("ArtworkData");
    NSString *track = [NSString stringWithFormat:@"%@\t%@\t%@", title, clean(K("Artist")), clean(K("Album"))];
    long bytes = -1;
    NSData *pixels = nil;
    if (art.length && fingerprint(art) != lastArt) {
        pixels = scale(art, &tint);
        bytes = pixels.length;
        lastArt = fingerprint(art);
    } else if (!art.length && ![track isEqual:lastTrack]) {
        // Artwork usually trails the title. Keep the old cover for a moment instead of flashing an empty one.
        if ([track isEqual:waitingFor] || !title.length) { bytes = 0; lastArt = 0; tint = 0xffffff; waitingFor = nil; }
        else {
            waitingFor = track;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 900 * NSEC_PER_MSEC), q, ^{ refresh(); });
        }
    }
    if (bytes != -1 || art.length) { lastTrack = track; waitingFor = nil; }
    double rate = [K("PlaybackRate") doubleValue], elapsed = [K("ElapsedTime") doubleValue];
    NSDate *stamp = K("Timestamp");
    if (playing && rate == 0) rate = 1;
    if (playing && stamp) elapsed += -stamp.timeIntervalSinceNow * rate;
    NSString *line = [NSString stringWithFormat:@"%d\t%.2f\t%.2f\t%.2f\t%@\t%06x\t%ld\t%@\n", playing, MAX(elapsed, 0),
                      [K("Duration") doubleValue], playing ? rate : 0, bundle, tint, bytes, track];
    if (bytes == -1 && [line isEqual:lastLine]) return;
    lastLine = line;
    NSMutableData *out = [[line dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];
    if (pixels) [out appendData:pixels];
    emit(out.bytes, out.length);
    if (pixels) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), q, ^{ malloc_zone_pressure_relief(NULL, 0); });
}

static void refresh(void) {
    getInfo(q, ^(NSDictionary *info) { getPlaying(q, ^(bool playing) { getClient(q, ^(id client) {
        @autoreleasepool {
            NSString *b = nil;
            if ([client respondsToSelector:@selector(parentApplicationBundleIdentifier)]) b = [client performSelector:@selector(parentApplicationBundleIdentifier)];
            if (!b.length && [client respondsToSelector:@selector(bundleIdentifier)]) b = [client performSelector:@selector(bundleIdentifier)];
            publish(info, playing, clean(b));
        }
    }); }); });
}

static void changed(void) {
    if (pending) return;  // players send bursts; answer once
    pending = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 80 * NSEC_PER_MSEC), q, ^{ pending = NO; refresh(); });
}

void islet_nowplaying(void) {
    void *h = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_LAZY);
    if (!h) _exit(4);
    getInfo = dlsym(h, "MRMediaRemoteGetNowPlayingInfo");
    getPlaying = dlsym(h, "MRMediaRemoteGetNowPlayingApplicationIsPlaying");
    getClient = dlsym(h, "MRMediaRemoteGetNowPlayingClient");
    sendCommand = dlsym(h, "MRMediaRemoteSendCommand");
    setElapsed = dlsym(h, "MRMediaRemoteSetElapsedTime");
    registerNotes = dlsym(h, "MRMediaRemoteRegisterForNowPlayingNotifications");
    if (!getInfo || !getPlaying || !getClient || !registerNotes) _exit(5);
    q = dispatch_queue_create("islet", DISPATCH_QUEUE_SERIAL);
    for (NSString *n in @[@"kMRMediaRemoteNowPlayingInfoDidChangeNotification", @"kMRMediaRemoteNowPlayingApplicationDidChangeNotification",
                          @"kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification"])
        [NSNotificationCenter.defaultCenter addObserverForName:n object:nil queue:nil usingBlock:^(NSNotification *x) { dispatch_async(q, ^{ changed(); }); }];
    registerNotes(q);
    dispatch_async(q, ^{ refresh(); });

    dispatch_source_t in = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, 0, 0, q);
    dispatch_source_set_event_handler(in, ^{
        char buf[256];
        ssize_t n = read(0, buf, sizeof buf - 1);
        if (n <= 0) _exit(0);
        buf[n] = 0;
        for (char *l = strtok(buf, "\n"); l; l = strtok(NULL, "\n")) {
            if (l[0] == 'c' && sendCommand) sendCommand(atoi(l + 1), nil);
            if (l[0] == 'a') { lastArt = 0; lastLine = nil; refresh(); }
            if (l[0] == 's' && setElapsed) setElapsed(atof(l + 1));
        }
    });
    dispatch_resume(in);
    CFRunLoopRun();
}
