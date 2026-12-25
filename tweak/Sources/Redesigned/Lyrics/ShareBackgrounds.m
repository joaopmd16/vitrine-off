// Three searches run at once, for the cover, the artists' photos and the Canvas, and whatever ends before the cover
// waits for it. Pictures are fetched from i.scdn.co, where Spotify's images live, and scaled down off the main thread.
#import <ImageIO/ImageIO.h>
#import "Core/SGCore.h"
#import "Headers/SPTPlayer.h"
#import "Shared/AnimatedArtwork/AnimatedArtwork.h"
#import "Shared/ArtistBlock/ArtistBlock.h"
#import "Shared/LocalFiles/LocalFiles.h"
#import "Shared/Player/PlayerState.h"
#import "Shared/SpotifyMetadata/SGArtistPhotos.h"
#import "Shared/SpotifyMetadata/SpotifyMetadata.h"
#import "ShareBackgrounds.h"

static const CGFloat kLongSide = 1440;
// The width of the largest cover Spotify's metadata names.
static const CGFloat kLargestCover = 640;
static const NSUInteger kArtistPhotos = 4;
// Short, as the cover holds back the photos after it.
static const NSTimeInterval kTimeout = 10;

@interface SGRShareBackground ()
@property (nonatomic, copy, readwrite) NSString *name;
@property (nonatomic, strong, readwrite) UIImage *image;
@property (nonatomic, readwrite) BOOL ofCanvas;
@end

@implementation SGRShareBackground
+ (instancetype)named:(NSString *)name image:(UIImage *)image {
    SGRShareBackground *background = [self new];
    background.name = name;
    background.image = image;
    return background;
}
@end

#pragma mark - pictures

static CGFloat longSide(UIImage *image) {
    return MAX(image.size.width, image.size.height) * image.scale;
}

// Off the main thread. A picture still encoded is decoded at the size it is wanted at, never whole.
static UIImage *decoded(NSData *data) {
    CGImageSourceRef source = data.length ? CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL) : NULL;
    if (!source) return nil;
    NSDictionary *options = @{
        (id)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
        (id)kCGImageSourceCreateThumbnailWithTransform: @YES,
        (id)kCGImageSourceShouldCacheImmediately: @YES,
        (id)kCGImageSourceThumbnailMaxPixelSize: @(kLongSide),
    };
    CGImageRef scaled = CGImageSourceCreateThumbnailAtIndex(source, 0, (__bridge CFDictionaryRef)options);
    CFRelease(source);
    if (!scaled) return nil;
    UIImage *image = [UIImage imageWithCGImage:scaled];
    CGImageRelease(scaled);
    return image;
}

// Off the main thread. A picture already decoded, which ImageIO does not take, drawn smaller when it is too large.
static UIImage *fitted(UIImage *image) {
    CGFloat side = longSide(image);
    if (side <= kLongSide) return image;
    CGFloat ratio = image.scale * kLongSide / side;
    CGSize size = CGSizeMake(MAX(1, floor(image.size.width * ratio)), MAX(1, floor(image.size.height * ratio)));
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat new];
    format.scale = 1;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:size format:format];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        [image drawInRect:CGRectMake(0, 0, size.width, size.height)];
    }];
}

// `done` runs on the main queue, with nil when the picture cannot be had. `what` names it in the log.
static void fetch(NSURL *url, NSString *what, void (^done)(UIImage *image)) {
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    request.timeoutInterval = kTimeout;
    [[NSURLSession.sharedSession dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)response).statusCode : 0;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            // A local file's cover is a file on the phone, whose answer has no status.
            UIImage *image = status == 200 || url.isFileURL ? decoded(data) : nil;
            if (!image) SGLog(@"share backgrounds: no %@, status %ld, %@ %ld", what, (long)status, error.domain, (long)error.code);
            dispatch_async(dispatch_get_main_queue(), ^{ done(image); });
        });
    }] resume];
}

static NSURL *pictureURL(NSString *identifier) {
    return [NSURL URLWithString:[@"https://i.scdn.co/image/" stringByAppendingString:identifier]];
}

// Where the largest cover the metadata names can be read, or nil.
static NSURL *coverIn(NSDictionary *metadata) {
    for (NSString *field in @[@"image_xlarge_url", @"image_large_url", @"image_url"]) {
        id value = metadata[field];
        if (![value isKindOfClass:NSString.class] || ![value length]) continue;
        NSString *local = SGLocalFileCoverInURL(value);
        if (local) return [NSURL fileURLWithPath:local];
        if ([value hasPrefix:@"https://"]) return [NSURL URLWithString:value];
        if ([value hasPrefix:@"spotify:image:"]) return pictureURL([value substringFromIndex:@"spotify:image:".length]);
    }
    return nil;
}

#pragma mark - one asking

// Main queue. The requests in flight hold it, and it goes with the last of them.
@interface SGRBackgroundSearch : NSObject
- (instancetype)initWithWanted:(BOOL (^)(void))wanted found:(void (^)(SGRShareBackground *background))found;
// NO for good once `wanted` has answered NO.
- (BOOL)goesOn;
// The cover, nil for none, then what waited for it.
- (void)giveCover:(UIImage *)image;
- (void)give:(SGRShareBackground *)background;
@end

@implementation SGRBackgroundSearch {
    BOOL (^_wanted)(void);
    void (^_found)(SGRShareBackground *);
    NSMutableArray<SGRShareBackground *> *_waiting;   // nil once the cover is settled
}

- (instancetype)initWithWanted:(BOOL (^)(void))wanted found:(void (^)(SGRShareBackground *background))found {
    if ((self = [super init])) {
        _wanted = [wanted copy];
        _found = [found copy];
        _waiting = [NSMutableArray array];
    }
    return self;
}

- (BOOL)goesOn {
    if (_found && _wanted && !_wanted()) _found = nil;
    return _found != nil;
}

- (void)hand:(SGRShareBackground *)background {
    if (![self goesOn]) return;
    // Held here, as `found` may lead to a call that lets go of it.
    void (^found)(SGRShareBackground *) = _found;
    found(background);
}

- (void)giveCover:(UIImage *)image {
    NSArray<SGRShareBackground *> *waiting = _waiting;
    _waiting = nil;
    if (image) [self hand:[SGRShareBackground named:SGL(@"Album cover") image:image]];
    for (SGRShareBackground *background in waiting) [self hand:background];
}

- (void)give:(SGRShareBackground *)background {
    if (_waiting) [_waiting addObject:background];
    else [self hand:background];
}

@end

#pragma mark - the three sources

static void findCover(SGRBackgroundSearch *search, NSDictionary *metadata, UIImage *cover) {
    void (^settle)(UIImage *) = ^(UIImage *larger) {
        UIImage *best = larger && longSide(larger) >= longSide(cover) ? larger : cover;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            UIImage *image = best ? fitted(best) : nil;
            dispatch_async(dispatch_get_main_queue(), ^{ [search giveCover:image]; });
        });
    };
    NSURL *url = coverIn(metadata);
    // Spotify has none larger than the one the player usually has, so that one is not fetched again. A local file's can be.
    if (!url || (!url.isFileURL && longSide(cover) >= kLargestCover)) settle(nil);
    else fetch(url, @"large cover", settle);
}

// The photos to fetch: each artist's first in the order credited, then each one's second, and on.
static NSArray<NSString *> *pick(NSArray<NSString *> *artists, NSDictionary<NSString *, NSArray<NSString *> *> *photos) {
    NSMutableArray<NSString *> *picked = [NSMutableArray array];
    NSMutableSet<NSString *> *pictures = [NSMutableSet set];
    BOOL more = YES;
    for (NSUInteger turn = 0; more; turn++) {
        more = NO;
        for (NSString *artist in artists) {
            NSArray<NSString *> *own = photos[artist];
            if (turn >= own.count) continue;
            more = YES;
            // Two artists of one band can share a photo. Every size of one picture shares its last 24 digits.
            NSString *picture = [own[turn] substringFromIndex:16];
            if ([pictures containsObject:picture]) continue;
            [pictures addObject:picture];
            [picked addObject:own[turn]];
            if (picked.count == kArtistPhotos) return picked;
        }
    }
    return picked;
}

static void findArtists(SGRBackgroundSearch *search, SPTPlayerTrack *track) {
    NSMutableArray<NSString *> *artists = [NSMutableArray array];
    for (NSDictionary *artist in SGArtistsOfTrack(track)) [artists addObject:artist[SGArtistURI]];
    if (!artists.count) return;
    SGSpotifyMetadata(SGMetadataRequest(artists, @[@(SGMetadataArtist)]), ^(NSData *data, NSInteger status, NSError *error) {
        NSArray<NSString *> *picked = status == 200 ? pick(artists, SGArtistPhotosIn(data)) : @[];
        if (!picked.count) {
            SGLog(@"share backgrounds: no artist photos, status %ld, %@ %ld", (long)status, error.domain, (long)error.code);
            return;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (![search goesOn]) return;
            for (NSString *photo in picked) {
                fetch(pictureURL(photo), @"artist photo", ^(UIImage *image) {
                    if (image) [search give:[SGRShareBackground named:SGL(@"Artist photo") image:image]];
                });
            }
        });
    });
}

static void findCanvas(SGRBackgroundSearch *search, NSDictionary *metadata, NSString *uri) {
    void (^use)(NSURL *) = ^(NSURL *canvas) {
        // Most songs have none, which is no failure; the Canvas service logs its own.
        if (!canvas || ![search goesOn]) return;
        SGMotionFile(canvas, NO, ^(NSURL *file) {
            // SGMotionFile has logged why there is no file.
            if (!file || ![search goesOn]) return;
            SGMotionPoster(file, ^(UIImage *poster) {
                if (!poster) {
                    SGLog(@"share backgrounds: no frame of the Canvas");
                    return;
                }
                dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                    SGRShareBackground *still = [SGRShareBackground named:SGL(@"Canvas") image:fitted(poster)];
                    still.ofCanvas = YES;
                    dispatch_async(dispatch_get_main_queue(), ^{ [search give:still]; });
                });
            });
        });
    };
    NSURL *named = SGMotionCanvasIn(metadata);
    if (named) use(named);
    else if (uri.length) SGMotionServiceCanvas(uri, use);
}

void SGRShareBackgroundsFor(SPTPlayerTrack *track, UIImage *cover, BOOL (^wanted)(void), void (^found)(SGRShareBackground *background)) {
    SGRBackgroundSearch *search = [[SGRBackgroundSearch alloc] initWithWanted:wanted found:found];
    NSDictionary *metadata = [track respondsToSelector:@selector(metadata)] ? track.metadata : nil;
    if (![metadata isKindOfClass:NSDictionary.class]) metadata = nil;
    findCover(search, metadata, cover);
    findArtists(search, track);
    findCanvas(search, metadata, SGURIString(track.URI));
}
