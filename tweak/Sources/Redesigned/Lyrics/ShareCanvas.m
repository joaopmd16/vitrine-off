// ShareCanvas.h says what these are. The writing loop is SGLyricsClip.m's again, drawn on the CPU for the same reason:
// Spotify may go to the background halfway, where GPU work gets it killed. The sound is never read.
#import <AVFoundation/AVFoundation.h>
#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRKit.h"
#import "Shared/AnimatedArtwork/AnimatedArtwork.h"
#import "Shared/Player/PlayerState.h"
#import "ShareCanvas.h"

const NSTimeInterval SGRShareCanvasSeconds = 8;

static const size_t kWidth = 1080, kHeight = 1920;
// The longest video written, for a Canvas longer than any seen; it is cut there.
static const double kMostSeconds = 20;
// A shorter video is a still or a broken file, and looping it would open a reader for every few frames.
static const double kLeastLoop = 0.1;
// A 60 fps Canvas keeps every other frame.
static const double kFPS = 30;
// A pass more is not added for less than this short of SGRShareCanvasSeconds: a 7.9 s Canvas stays 7.9 s, not 15.8 s.
static const double kSlack = 1;
// A tick that 24, 25, 30 and 60 fps all land on.
static const int32_t kScale = 600;
// The card's most height, as a share of the frame's.
static const CGFloat kCardTallest = 0.8;
// About 8 Mbit/s at this size.
static const double kBitsPerPixel = 4;
// How long a written video is kept: an app it was shared to may still be reading it.
static const NSTimeInterval kKept = 60 * 60;

void SGRShareCanvasFor(SPTPlayerTrack *track, void (^done)(NSURL *file)) {
    NSURL *canvas = SGMotionCanvasIn(track.metadata);
    if (canvas) {
        SGMotionFile(canvas, done);
        return;
    }
    SGMotionServiceCanvas(SGURIString(track.URI), ^(NSURL *found) { SGMotionFile(found, done); });
}

// The video track of `file`, nil when it has none worth playing, with the asset it lives in. `done` runs on a queue of
// AVFoundation's.
static void loadVideo(NSURL *file, void (^done)(AVURLAsset *asset, AVAssetTrack *track)) {
    AVURLAsset *asset = [AVURLAsset URLAssetWithURL:file options:nil];
    [asset loadTracksWithMediaType:AVMediaTypeVideo completionHandler:^(NSArray<AVAssetTrack *> *tracks, NSError *error) {
        AVAssetTrack *track = tracks.firstObject;
        CGSize size = track ? track.naturalSize : CGSizeZero;
        BOOL usable = size.width >= 1 && size.height >= 1 && CMTimeGetSeconds(track.timeRange.duration) >= kLeastLoop;
        if (!usable) SGLog(@"share canvas: no video in %@ (%@)", file.lastPathComponent, error.localizedDescription);
        done(asset, usable ? track : nil);
    }];
}

#pragma mark - Preview

@implementation SGRShareCanvasView {
    CALayer *_still;   // the first frame, until the video has drawn one
    AVPlayerLayer *_clip;
    AVQueuePlayer *_player;
    AVPlayerLooper *_looper;
}

- (instancetype)initWithFile:(NSURL *)file {
    if (!(self = [super initWithFrame:CGRectZero])) return nil;
    self.userInteractionEnabled = NO;
    self.accessibilityElementsHidden = YES;
    self.clipsToBounds = YES;
    _still = [CALayer layer];
    _still.contentsGravity = kCAGravityResizeAspectFill;
    _still.masksToBounds = YES;
    [self.layer addSublayer:_still];
    _clip = [AVPlayerLayer layer];
    _clip.videoGravity = AVLayerVideoGravityResizeAspectFill;
    [self.layer addSublayer:_clip];

    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    for (NSNotificationName name in @[UIApplicationDidEnterBackgroundNotification, UIApplicationDidBecomeActiveNotification,
                                      UIAccessibilityReduceMotionStatusDidChangeNotification]) {
        [center addObserver:self selector:@selector(updateMotion) name:name object:nil];
    }

    if (!file) return self;
    __weak SGRShareCanvasView *weakSelf = self;
    SGMotionPoster(file, ^(UIImage *poster) {
        SGRShareCanvasView *view = weakSelf;
        if (!view) return;
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        view->_still.contents = (__bridge id)poster.CGImage;
        [CATransaction commit];
    });
    // Played from a composition of the video track alone. A muted player of a file with sound still has an audio
    // track to start the audio session for, which would stop another app's music while Spotify is paused.
    loadVideo(file, ^(AVURLAsset *asset, AVAssetTrack *track) {
        if (!track) return;
        AVMutableComposition *silent = [AVMutableComposition composition];
        AVMutableCompositionTrack *only = [silent addMutableTrackWithMediaType:AVMediaTypeVideo preferredTrackID:kCMPersistentTrackID_Invalid];
        if (![only insertTimeRange:track.timeRange ofTrack:track atTime:kCMTimeZero error:nil]) return;
        only.preferredTransform = track.preferredTransform;
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf playAsset:silent]; });
    });
    return self;
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
    [_looper disableLooping];
    [_player pause];
    _clip.player = nil;
}

- (void)playAsset:(AVAsset *)asset {
    _player = [AVQueuePlayer new];
    _player.muted = YES;
    _player.allowsExternalPlayback = NO;
    _player.preventsDisplaySleepDuringVideoPlayback = NO;
    _looper = [AVPlayerLooper playerLooperWithPlayer:_player templateItem:[AVPlayerItem playerItemWithAsset:asset]];
    _clip.player = _player;
    [self updateMotion];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _still.frame = self.bounds;
    _clip.frame = self.bounds;
    [CATransaction commit];
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    [self updateMotion];
}

// Under Reduce Motion the first frame stays, as in the player.
- (void)updateMotion {
    BOOL away = UIApplication.sharedApplication.applicationState == UIApplicationStateBackground;
    if (self.window && !away && !SGRReduceMotion()) [_player play];
    else [_player pause];
}

@end

#pragma mark - Writing

// A new address for a video, in a folder of its own, cleared of videos older than kKept on the way.
static NSURL *newVideoFile(void) {
    NSFileManager *files = NSFileManager.defaultManager;
    NSURL *folder = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:@"VitrineShareCanvas"] isDirectory:YES];
    [files createDirectoryAtURL:folder withIntermediateDirectories:YES attributes:nil error:nil];
    for (NSURL *old in [files contentsOfDirectoryAtURL:folder includingPropertiesForKeys:@[NSURLContentModificationDateKey] options:0 error:nil]) {
        NSDate *date = nil;
        [old getResourceValue:&date forKey:NSURLContentModificationDateKey error:nil];
        if (date && -date.timeIntervalSinceNow > kKept) [files removeItemAtURL:old error:nil];
    }
    return [folder URLByAppendingPathComponent:[NSString stringWithFormat:@"Lyrics-%@.mp4", NSUUID.UUID.UUIDString]];
}

// BGRA as the decoder and the encoder take it, over `data` or, with NULL, memory of its own.
static CGContextRef newContext(size_t width, size_t height, void *data, size_t bytesPerRow) {
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef context = CGBitmapContextCreate(data, width, height, 8, bytesPerRow, space,
                                                 kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
    CGColorSpaceRelease(space);
    return context;
}

// The card at the size it has in the video, on whole pixels, and its place there. Drawn once, so a frame only lays it
// on: the card itself can be larger and in a wide color format.
static CGImageRef newCard(UIImage *card, CGFloat share, CGRect *place) CF_RETURNS_RETAINED {
    CGImageRef picture = card.CGImage;
    if (!picture || !CGImageGetWidth(picture)) return NULL;
    CGFloat aspect = (CGFloat)CGImageGetHeight(picture) / CGImageGetWidth(picture);
    CGFloat width = kWidth * MIN(MAX(share, 0.05), 1);
    width = MIN(width, kHeight * kCardTallest / aspect);
    CGFloat w = MAX(round(width), 1), h = MAX(round(width * aspect), 1);
    *place = CGRectMake(floor((kWidth - w) / 2), floor((kHeight - h) / 2), w, h);
    CGContextRef context = newContext((size_t)w, (size_t)h, NULL, 0);
    if (!context) return NULL;
    CGContextSetInterpolationQuality(context, kCGInterpolationHigh);
    CGContextDrawImage(context, CGRectMake(0, 0, w, h), picture);
    CGImageRef drawn = CGBitmapContextCreateImage(context);
    CGContextRelease(context);
    return drawn;
}

// The backdrop as the frame's own pixels, drawn once.
static CGImageRef newBackdrop(UIImage *backdrop) CF_RETURNS_RETAINED {
    CGContextRef context = backdrop.CGImage ? newContext(kWidth, kHeight, NULL, 0) : NULL;
    if (!context) return NULL;
    CGContextSetInterpolationQuality(context, kCGInterpolationHigh);
    CGContextDrawImage(context, CGRectMake(0, 0, kWidth, kHeight), backdrop.CGImage);
    CGImageRef drawn = CGBitmapContextCreateImage(context);
    CGContextRelease(context);
    return drawn;
}

// From the stored picture, `size` large, to `box` of the frame, which it fills, both counted up from the bottom as Core Graphics does.
// The track's transform counts down from the top, so it goes between two flips.
static CGAffineTransform fillBox(CGSize size, CGAffineTransform turn, CGRect box) {
    CGRect shown = CGRectApplyAffineTransform((CGRect){CGPointZero, size}, turn);
    CGFloat scale = MAX(box.size.width / shown.size.width, box.size.height / shown.size.height);
    CGAffineTransform place = CGAffineTransformMake(scale, 0, 0, scale, CGRectGetMidX(box) - CGRectGetMidX(shown) * scale,
                                                    kHeight - CGRectGetMidY(box) - CGRectGetMidY(shown) * scale);
    CGAffineTransform down = CGAffineTransformMake(1, 0, 0, -1, 0, size.height), up = CGAffineTransformMake(1, 0, 0, -1, 0, kHeight);
    return CGAffineTransformConcat(CGAffineTransformConcat(CGAffineTransformConcat(down, turn), place), up);
}

// What every frame is drawn with.
typedef struct {
    CGSize size;              // the stored picture's, as the track states it
    CGAffineTransform fill;
    CGImageRef backdrop;      // NULL for the Canvas filling the frame
    CGImageRef card;          // NULL for none
    CGRect place;
    CGPathRef inside;         // the card's outline, where the Canvas plays in it; NULL where it does not
    CGAffineTransform fillCard;
} Parts;

// `from`, a decoded frame, and the card into `into`, a frame of the video.
static BOOL drawFrame(CVPixelBufferRef from, CVPixelBufferRef into, Parts parts) {
    if (CVPixelBufferLockBaseAddress(from, kCVPixelBufferLock_ReadOnly) != kCVReturnSuccess) return NO;
    // The buffer's own size, which can differ from the track's; it is drawn to the track's.
    CGContextRef source = newContext(CVPixelBufferGetWidth(from), CVPixelBufferGetHeight(from),
                                     CVPixelBufferGetBaseAddress(from), CVPixelBufferGetBytesPerRow(from));
    CGImageRef picture = source ? CGBitmapContextCreateImage(source) : NULL;
    CGContextRelease(source);
    BOOL drawn = NO;
    if (picture && CVPixelBufferLockBaseAddress(into, 0) == kCVReturnSuccess) {
        CGContextRef context = newContext(kWidth, kHeight, CVPixelBufferGetBaseAddress(into), CVPixelBufferGetBytesPerRow(into));
        if (context) {
            // The buffer comes from a pool with an earlier frame in it.
            CGContextSetRGBFillColor(context, 0, 0, 0, 1);
            CGContextFillRect(context, CGRectMake(0, 0, kWidth, kHeight));
            CGContextSetInterpolationQuality(context, kCGInterpolationMedium);
            if (parts.backdrop) {
                CGContextDrawImage(context, CGRectMake(0, 0, kWidth, kHeight), parts.backdrop);
            } else {
                CGContextSaveGState(context);
                CGContextConcatCTM(context, parts.fill);
                CGContextDrawImage(context, (CGRect){CGPointZero, parts.size}, picture);
                CGContextRestoreGState(context);
            }
            if (parts.inside) {
                CGContextSaveGState(context);
                CGContextAddPath(context, parts.inside);
                CGContextClip(context);
                CGContextConcatCTM(context, parts.fillCard);
                CGContextDrawImage(context, (CGRect){CGPointZero, parts.size}, picture);
                CGContextRestoreGState(context);
            }
            if (parts.card) CGContextDrawImage(context, parts.place, parts.card);
            CGContextRelease(context);
            drawn = YES;
        }
        CVPixelBufferUnlockBaseAddress(into, 0);
    }
    CGImageRelease(picture);
    CVPixelBufferUnlockBaseAddress(from, kCVPixelBufferLock_ReadOnly);
    // The colors are the Canvas's own values, so they are named as its video names them and nothing converts them.
    CVBufferSetAttachment(into, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, kCVAttachmentMode_ShouldPropagate);
    CVBufferSetAttachment(into, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, kCVAttachmentMode_ShouldPropagate);
    CVBufferSetAttachment(into, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, kCVAttachmentMode_ShouldPropagate);
    return drawn;
}

// The Canvas once through, its first `length` seconds, timed from `start`. NO when a read or a write failed.
static BOOL writePass(AVAsset *asset, AVAssetTrack *track, Parts parts, double start, double length,
                      AVAssetWriter *writer, AVAssetWriterInput *input, AVAssetWriterInputPixelBufferAdaptor *adaptor) {
    AVAssetReader *reader = [AVAssetReader assetReaderWithAsset:asset error:nil];
    AVAssetReaderTrackOutput *output = [AVAssetReaderTrackOutput assetReaderTrackOutputWithTrack:track outputSettings:@{
        (id)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_32BGRA),
    }];
    output.alwaysCopiesSampleData = NO;   // only read from
    if (!reader || ![reader canAddOutput:output]) return NO;
    [reader addOutput:output];
    if (![reader startReading]) return NO;
    double begins = CMTimeGetSeconds(track.timeRange.start);
    double due = 0;   // when the next frame is, on kFPS's schedule
    BOOL ok = YES, any = NO, more = YES;
    while (ok && more) {
        @autoreleasepool {
            CMSampleBufferRef sample = [output copyNextSampleBuffer];
            if (!sample) break;
            CVPixelBufferRef from = CMSampleBufferGetImageBuffer(sample);
            double at = MAX(CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sample)) - begins, 0);
            // Short of the end by more than a tick, so the next pass's first frame always comes later.
            more = !(at > length - 0.005);
            if (from && more && (!any || at >= due - 0.002)) {
                // The first frame shows from the start, whenever the video has it.
                if (!any) at = 0;
                // Past a gap the schedule starts again, rather than keeping a burst of frames to catch up.
                due = due + 1 / kFPS < at ? at + 0.5 / kFPS : due + 1 / kFPS;
                while (!input.readyForMoreMediaData && writer.status == AVAssetWriterStatusWriting) [NSThread sleepForTimeInterval:0.002];
                CVPixelBufferRef into = NULL;
                ok = writer.status == AVAssetWriterStatusWriting && adaptor.pixelBufferPool
                    && CVPixelBufferPoolCreatePixelBuffer(NULL, adaptor.pixelBufferPool, &into) == kCVReturnSuccess
                    && drawFrame(from, into, parts)
                    && [adaptor appendPixelBuffer:into withPresentationTime:CMTimeMakeWithSeconds(start + at, kScale)];
                CVPixelBufferRelease(into);
                any = YES;
            }
            CFRelease(sample);
        }
    }
    BOOL whole = !more || reader.status == AVAssetReaderStatusCompleted;
    if (ok && !whole) SGLog(@"share canvas: reading stopped: %@", reader.error.localizedDescription);
    [reader cancelReading];
    return ok && any && whole;
}

// Off the main thread, which it holds for the whole write. `done` runs on any thread.
static void writeVideo(AVAsset *asset, AVAssetTrack *track, UIImage *backdrop, UIImage *card, CGFloat width, CGFloat corner, NSURL *file, void (^done)(BOOL ok)) {
    AVAssetWriter *writer = [AVAssetWriter assetWriterWithURL:file fileType:AVFileTypeMPEG4 error:nil];
    AVAssetWriterInput *input = [AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeVideo outputSettings:@{
        AVVideoCodecKey: AVVideoCodecTypeH264,
        AVVideoWidthKey: @(kWidth),
        AVVideoHeightKey: @(kHeight),
        AVVideoColorPropertiesKey: @{
            AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
            AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
        },
        AVVideoCompressionPropertiesKey: @{AVVideoAverageBitRateKey: @(kWidth * kHeight * kBitsPerPixel)},
    }];
    AVAssetWriterInputPixelBufferAdaptor *adaptor = [AVAssetWriterInputPixelBufferAdaptor assetWriterInputPixelBufferAdaptorWithAssetWriterInput:input
        sourcePixelBufferAttributes:@{
            (id)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_32BGRA),
            (id)kCVPixelBufferWidthKey: @(kWidth),
            (id)kCVPixelBufferHeightKey: @(kHeight),
        }];
    if (!writer || ![writer canAddInput:input]) {
        done(NO);
        return;
    }
    [writer addInput:input];
    writer.shouldOptimizeForNetworkUse = YES;
    Parts parts = {.size = track.naturalSize};
    parts.fill = fillBox(parts.size, track.preferredTransform, CGRectMake(0, 0, kWidth, kHeight));
    if (backdrop) parts.backdrop = newBackdrop(backdrop);
    if (card) parts.card = newCard(card, width, &parts.place);
    if (parts.card && corner >= 0) {
        CGFloat radius = MIN(corner * parts.place.size.width, MIN(parts.place.size.width, parts.place.size.height) / 2);
        parts.inside = CGPathCreateWithRoundedRect(parts.place, radius, radius, NULL);
        parts.fillCard = fillBox(parts.size, track.preferredTransform, parts.place);
    }
    // A card or a backdrop that cannot be drawn fails the video, rather than have it go out without it.
    BOOL ok = (!card || parts.card) && (!backdrop || parts.backdrop) && [writer startWriting];
    // Whole passes only, so the video ends where it began.
    double length = MIN(CMTimeGetSeconds(track.timeRange.duration), kMostSeconds);
    int passes = MAX((int)ceil((SGRShareCanvasSeconds - kSlack) / length), 1);
    if (ok) [writer startSessionAtSourceTime:kCMTimeZero];
    for (int i = 0; ok && i < passes; i++) ok = writePass(asset, track, parts, i * length, length, writer, input, adaptor);
    CGImageRelease(parts.card);
    CGImageRelease(parts.backdrop);
    CGPathRelease(parts.inside);
    if (!ok) {
        SGLog(@"share canvas: not written: %@", writer.error.localizedDescription);
        if (writer.status == AVAssetWriterStatusWriting) [writer cancelWriting];
        done(NO);
        return;
    }
    [input markAsFinished];
    [writer endSessionAtSourceTime:CMTimeMakeWithSeconds(passes * length, kScale)];
    [writer finishWritingWithCompletionHandler:^{
        BOOL written = writer.status == AVAssetWriterStatusCompleted;
        if (!written) SGLog(@"share canvas: not finished: %@", writer.error.localizedDescription);
        done(written);
    }];
}

void SGRShareCanvasWrite(NSURL *file, UIImage *backdrop, UIImage *card, CGFloat width, CGFloat corner, void (^done)(NSURL *video)) {
    if (!file) {
        dispatch_async(dispatch_get_main_queue(), ^{ done(nil); });
        return;
    }
    loadVideo(file, ^(AVURLAsset *asset, AVAssetTrack *track) {
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSURL *video = track ? newVideoFile() : nil;
            void (^finish)(BOOL) = ^(BOOL ok) {
                if (video && !ok) [NSFileManager.defaultManager removeItemAtURL:video error:nil];
                dispatch_async(dispatch_get_main_queue(), ^{ done(ok ? video : nil); });
            };
            if (track) writeVideo(asset, track, backdrop, card, width, corner, video, finish);
            else finish(NO);
        });
    });
}
