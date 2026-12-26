// The stem mode's own player (PlayerMix.h), over the cover and the controls with no sheet: the song that plays is a disc alone in the
// middle, its name under it, five glyphs, its bar (PlayerStemBar.m) and the three buttons that play it. Spotify's own controls are
// faded meanwhile (SGRPlayerStemsFade in PlayerLyrics.x) and still do the work; what has no place here is in the ⋯.
//
//     Two songs         as the next comes in its disc grows at the first one's side, each as large as how much of what is heard is
//                       its own, the one running into the other; the one left at the end takes the middle
//     The middle        the arrows that go round: a mix of this song and the next now, and then another mix of the two
//     A finger that     on one of two discs: that song alone and whole, the other small, until it lifts
//     rests
//     The four parts    in place of the discs, each wearing the cover of the song it comes from: the vocals above, the drums below,
//                       the bass at the left, the melody at the right. With two songs a tap gives a part to the other one; with one
//                       it takes the part out. A finger that rests on one hears it alone
//
// A disc is a picture already round and soft at its edge, and round it lies its cover blurred, already fading out: nothing is
// masked but the drop both run together in. The discs are moved by springs of their own on a display link that runs only while
// they move. Threading: main thread only, but for the pictures made on a queue.
#import <CoreImage/CoreImage.h>
#import "Core/SGCore.h"
#import "Core/SGGlass.h"
#import "Core/SGLanguage.h"
#import "Redesigned/ContextMenu/ContextMenu.h"
#import "Redesigned/Kit/SGRAccent.h"
#import "Redesigned/Kit/SGRKit.h"
#import "Redesigned/Kit/SGRPalette.h"
#import "Redesigned/Theme/PlayerSkin.h"
#import "Settings/SGMarquee.h"
#import "Settings/SGPageStyle.h"
#import "Shared/Lyrics/Lyrics.h"
#import "Shared/Navigation/Links.h"
#import "Shared/Player/PlayerState.h"
#import "Shared/Sing/Sing.h"
#import "Shared/Sing/SGSingMix.h"
#import "Player.h"
#import "PlayerMix.h"

static const CGFloat kLabel = 16, kDim = 0.4, kMiddle = 46, kButton = 44;
static const NSTimeInterval kHold = 0.22, kLook = 0.1;
static const NSUInteger kMostComing = 4;
// The discs' radii as shares of the stage: alone, one of two at least and how much its share adds, held, and the third's.
static const CGFloat kAlone = 0.225, kLeast = 0.152, kGrows = 0.05, kHeld = 0.24, kLet = 0.09, kThird = 0.105;
// Where the rows are, as shares of the player's height.
static const CGFloat kNameRow = 0.660, kGlyphRow = 0.746, kBarRow = 0.806, kPlayRow = 0.925;
static char kDeckKey, kMiddleGlassKey, kMoreGlassKey, kMoreDimKey, kAddKey, kQueueKey, kSpotifyMoreKey;
static __weak UIView *sg_host;

#pragma mark - the songs

@interface SGRStemSong : NSObject
@property (nonatomic, copy) NSString *uri, *title, *artist;
@property (nonatomic, strong) UIImage *cover;           // as Spotify has it
@property (nonatomic, strong) UIImage *disc, *haze, *rays;   // round and soft at the edge, blurred and fading out, and the light round it
@property (nonatomic, strong) UIColor *tint;
@end
@implementation SGRStemSong {
    UIImage *_made;   // the cover the two are of
}

// The picture times a circle that fades out from `solid` of its radius on.
static UIImage *faded(UIImage *image, CGFloat side, CGFloat solid) {
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
    format.scale = 1;
    format.opaque = NO;
    return [[[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(side, side) format:format] imageWithActions:^(UIGraphicsImageRendererContext *context) {
        CGContextRef into = context.CGContext;
        CGContextSetInterpolationQuality(into, kCGInterpolationHigh);
        CGFloat least = MAX(1, MIN(image.size.width, image.size.height)), scale = side / least;
        CGSize size = CGSizeMake(image.size.width * scale, image.size.height * scale);
        [image drawInRect:CGRectMake((side - size.width) / 2, (side - size.height) / 2, size.width, size.height)];
        // Eased, so neither end of the fade shows as a ring.
        NSArray *colors = @[(id)[UIColor colorWithWhite:0 alpha:1].CGColor, (id)[UIColor colorWithWhite:0 alpha:0.85].CGColor, (id)[UIColor colorWithWhite:0 alpha:0.5].CGColor,
                            (id)[UIColor colorWithWhite:0 alpha:0.15].CGColor, (id)[UIColor colorWithWhite:0 alpha:0].CGColor];
        CGFloat rest = 1 - solid, at[] = {solid, solid + rest * 0.25, solid + rest * 0.5, solid + rest * 0.75, 1};
        CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
        CGGradientRef gradient = CGGradientCreateWithColors(space, (__bridge CFArrayRef)colors, at);
        CGContextSetBlendMode(into, kCGBlendModeDestinationIn);
        CGContextDrawRadialGradient(into, gradient, CGPointMake(side / 2, side / 2), 0, CGPointMake(side / 2, side / 2), side / 2,
                                    kCGGradientDrawsBeforeStartLocation | kCGGradientDrawsAfterEndLocation);
        CGGradientRelease(gradient);
        CGColorSpaceRelease(space);
    }];
}

static UIImage *blurred(UIImage *image) {
    const CGFloat side = 160;
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
    format.scale = 1;
    format.opaque = YES;
    UIImage *small = [[[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(side, side) format:format] imageWithActions:^(UIGraphicsImageRendererContext *context) {
        [image drawInRect:CGRectMake(0, 0, side, side)];
    }];
    static CIContext *context;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ context = [CIContext contextWithOptions:nil]; });
    CIImage *from = small.CGImage ? [CIImage imageWithCGImage:small.CGImage] : nil;
    if (!from) return small;
    CIImage *soft = [[from imageByClampingToExtent] imageByApplyingGaussianBlurWithSigma:22];
    CGImageRef made = [context createCGImage:soft fromRect:from.extent];
    if (!made) return small;
    UIImage *haze = [UIImage imageWithCGImage:made];
    CGImageRelease(made);
    return haze;
}

// The light round a disc: what the cover has at its edge runs on outward in rays, the longer the lighter it is, and fades. The disc is
// the middle of it, one part in kReach of its side.
static const CGFloat kReach = 1.6;

static UIImage *raysOf(UIImage *image) {
    enum { kFrom = 256, kSide = 560 };
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    uint8_t *cover = calloc(kFrom * kFrom, 4), *rays = calloc(kSide * kSide, 4);
    CGContextRef in = cover ? CGBitmapContextCreate(cover, kFrom, kFrom, 8, kFrom * 4, space, kCGImageAlphaNoneSkipLast | (uint32_t)kCGBitmapByteOrder32Big) : NULL;
    UIImage *made = nil;
    if (in && rays && image.CGImage) {
        CGContextSetInterpolationQuality(in, kCGInterpolationHigh);
        CGContextDrawImage(in, CGRectMake(0, 0, kFrom, kFrom), image.CGImage);
        // The edge's color all the way round, each from a short way in.
        enum { kRound = 1440 };
        static const int kIn = 6;
        float (*edge)[4] = calloc(kRound, sizeof *edge);
        for (int a = 0; edge && a < kRound; a++) {
            float angle = a * 2 * (float)M_PI / kRound, c = cosf(angle), d = sinf(angle);
            for (int k = 0; k < kIn; k++) {
                float at = (0.99f - 0.018f * k) * kFrom / 2;
                const uint8_t *pixel = cover + 4 * ((int)fminf(kFrom - 1, kFrom / 2 + d * at) * kFrom + (int)fminf(kFrom - 1, kFrom / 2 + c * at));
                for (int i = 0; i < 3; i++) edge[a][i] += pixel[i] / 255.0f / kIn;
            }
            edge[a][3] = 0.3f * edge[a][0] + 0.59f * edge[a][1] + 0.11f * edge[a][2];
        }
        for (int y = 0; edge && y < kSide; y++) {
            for (int x = 0; x < kSide; x++) {
                float dx = x + 0.5f - kSide / 2, dy = y + 0.5f - kSide / 2, far = hypotf(dx, dy) / (kSide / 2 / (float)kReach);
                if (far >= (float)kReach || far < 0.9f) continue;
                float angle = atan2f(dy, dx), place = (angle < 0 ? angle + 2 * (float)M_PI : angle) * kRound / (2 * (float)M_PI), part = place - floorf(place);
                const float *one = edge[(int)place % kRound], *two = edge[((int)place + 1) % kRound];
                float light = one[3] * (1 - part) + two[3] * part, out = fmaxf(0, far - 1) / (0.12f + 0.42f * light);
                float shows = out >= 1 ? 0 : (1 - out) * (1 - out) * (0.35f + 0.65f * light);
                uint8_t *pixel = rays + 4 * (y * kSide + x);
                for (int i = 0; i < 3; i++) pixel[i] = (uint8_t)(255 * shows * (one[i] * (1 - part) + two[i] * part));
                pixel[3] = (uint8_t)(255 * shows);
            }
        }
        free(edge);
        CGContextRef out = CGBitmapContextCreate(rays, kSide, kSide, 8, kSide * 4, space, kCGImageAlphaPremultipliedLast | (uint32_t)kCGBitmapByteOrder32Big);
        CGImageRef picture = out ? CGBitmapContextCreateImage(out) : NULL;
        if (picture) made = [UIImage imageWithCGImage:picture];
        CGImageRelease(picture);
        CGContextRelease(out);
    }
    CGContextRelease(in);
    CGColorSpaceRelease(space);
    free(cover);
    free(rays);
    return made;
}

- (void)setCover:(UIImage *)cover {
    // One already here is not given up for a smaller one.
    if (cover == _cover || !cover || cover.size.width * cover.scale < _cover.size.width * _cover.scale) return;
    _cover = cover;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        UIImage *disc = faded(cover, 720, 0.97), *haze = faded(blurred(cover), 256, 0), *rays = raysOf(cover);
        dispatch_async(dispatch_get_main_queue(), ^{
            SGRStemSong *song = weakSelf;
            if (!song || song->_cover != cover) return;
            song.disc = disc;
            song.haze = haze;
            song.rays = rays;
            SGRPlayerStemsRefresh();
        });
    });
    [SGRPalette tintForImage:cover surface:SGRNeutralField() strong:YES completion:^(UIColor *tint) {
        SGRStemSong *song = weakSelf;
        if (!song || !tint) return;
        song.tint = SGRBrightTint(tint) ?: tint;
        SGRPlayerStemsRefresh();
    }];
}

@end

static NSMutableDictionary<NSString *, SGRStemSong *> *sg_songs;   // the ones shown lately

static SGRStemSong *songOf(SPTPlayerTrack *track) {
    if (![track isKindOfClass:objc_getClass("SPTPlayerTrack")]) return nil;
    NSString *uri = SGURIString(track.URI);
    if (!uri) return nil;
    if (!sg_songs) sg_songs = [NSMutableDictionary dictionary];
    SGRStemSong *song = sg_songs[uri];
    if (!song) {
        if (sg_songs.count > 12) [sg_songs removeAllObjects];   // the discs keep the ones they show
        song = [SGRStemSong new];
        song.uri = uri;
        sg_songs[uri] = song;
        SGRTrackArtwork(track, ^(UIImage *image) { song.cover = image; });
    }
    if (track.trackTitle.length) song.title = track.trackTitle;
    if (track.artistName.length) {
        // Every credited artist, as Spotify names them under a title.
        NSMutableArray<NSString *> *names = [NSMutableArray arrayWithObject:track.artistName];
        NSDictionary *metadata = track.metadata;
        for (int i = 1; i < 6 && [metadata isKindOfClass:NSDictionary.class]; i++) {
            NSString *name = metadata[[NSString stringWithFormat:@"artist_name:%d", i]];
            if (![name isKindOfClass:NSString.class] || !name.length) break;
            [names addObject:name];
        }
        NSString *all = [names componentsJoinedByString:@", "];
        if (![song.artist isEqualToString:all]) song.artist = all;
    }
    return song;
}

// The queue's songs, nearest first: not its dividers, and not podcasts.
static NSArray<SPTPlayerTrack *> *coming(void) {
    SPTPlayerState *state = SGPlayerState();
    id future = [state respondsToSelector:@selector(future)] ? state.future : nil;
    NSMutableArray *tracks = [NSMutableArray array];
    if (![future isKindOfClass:NSArray.class]) return tracks;
    for (id item in (NSArray *)future) {
        if (tracks.count >= kMostComing) break;
        if (![item isKindOfClass:objc_getClass("SPTPlayerTrack")]) continue;
        NSString *uri = SGURIString([(SPTPlayerTrack *)item URI]);
        if ([uri hasPrefix:@"spotify:track:"] || [uri hasPrefix:@"spotify:local:"]) [tracks addObject:item];
    }
    return tracks;
}

#pragma mark - what is drawn out between two discs

// After Paper.js's metaballs; nil where they are too far apart, or one is in the other.
static UIBezierPath *neckOf(CGPoint a, CGFloat ra, CGPoint b, CGFloat rb) {
    CGFloat apart = hypot(b.x - a.x, b.y - a.y);
    if (ra < 4 || rb < 4 || apart <= fabs(ra - rb) || apart > (ra + rb) * 1.35) return nil;
    const CGFloat spread = 0.5, reach = 2.4;
    CGFloat ua = 0, ub = 0;
    if (apart < ra + rb) {
        ua = acos((ra * ra + apart * apart - rb * rb) / (2 * ra * apart));
        ub = acos((rb * rb + apart * apart - ra * ra) / (2 * rb * apart));
    }
    CGFloat along = atan2(b.y - a.y, b.x - a.x), most = acos(MAX(-1, MIN((ra - rb) / apart, 1)));
    CGFloat a1 = along + ua + (most - ua) * spread, a2 = along - ua - (most - ua) * spread;
    CGFloat b1 = along + M_PI - ub - (M_PI - ub - most) * spread, b2 = along - M_PI + ub + (M_PI - ub - most) * spread;
    CGPoint pa1 = CGPointMake(a.x + ra * cos(a1), a.y + ra * sin(a1)), pa2 = CGPointMake(a.x + ra * cos(a2), a.y + ra * sin(a2));
    CGPoint pb1 = CGPointMake(b.x + rb * cos(b1), b.y + rb * sin(b1)), pb2 = CGPointMake(b.x + rb * cos(b2), b.y + rb * sin(b2));
    CGFloat total = ra + rb, pull = MIN(spread * reach, hypot(pa1.x - pb1.x, pa1.y - pb1.y) / total) * MIN(1, apart * 2 / total);
    CGFloat ha = ra * pull, hb = rb * pull;
    UIBezierPath *neck = [UIBezierPath bezierPath];
    [neck moveToPoint:pa1];
    [neck addCurveToPoint:pb1 controlPoint1:CGPointMake(pa1.x + ha * cos(a1 - M_PI_2), pa1.y + ha * sin(a1 - M_PI_2))
            controlPoint2:CGPointMake(pb1.x + hb * cos(b1 + M_PI_2), pb1.y + hb * sin(b1 + M_PI_2))];
    [neck addLineToPoint:pb2];
    [neck addCurveToPoint:pa2 controlPoint1:CGPointMake(pb2.x + hb * cos(b2 - M_PI_2), pb2.y + hb * sin(b2 - M_PI_2))
            controlPoint2:CGPointMake(pa2.x + ha * cos(a2 + M_PI_2), pa2.y + ha * sin(a2 + M_PI_2))];
    [neck closePath];
    return neck;
}

#pragma mark - a disc

@interface SGRStemDisc : UIImageView
@property (nonatomic, strong) SGRStemSong *song;
@end

@implementation SGRStemDisc

- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.contentMode = UIViewContentModeScaleAspectFill;
    self.userInteractionEnabled = YES;
    self.isAccessibilityElement = YES;
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat round = self.image ? 0 : self.bounds.size.width / 2;
    if (fabs(self.layer.cornerRadius - round) > 0.1) self.layer.cornerRadius = round;
}

- (void)setSong:(SGRStemSong *)song {
    BOOL another = song != _song;
    _song = song;
    UIImage *image = song.disc;
    if (image == self.image && (image || !another)) return;
    self.image = image;
    self.backgroundColor = image || !song ? UIColor.clearColor : SGRSolidGlassFill();
    [self setNeedsLayout];
}

@end

// One of the four: a disc with a rim, the part's symbol and its name, and touches of its own.
@interface SGRStemPart : UIView
@property (nonatomic, readonly) SGRStemDisc *disc;
@property (nonatomic, copy) void (^tapped)(void);
@property (nonatomic, copy) void (^holds)(BOOL down);
- (instancetype)initWithPart:(SGSingMixPart)part;
- (void)setRim:(UIColor *)color settled:(BOOL)settled;
// One song's cover goes over into the other's, in `seconds`, as the part itself does.
- (void)showSong:(SGRStemSong *)song in:(NSTimeInterval)seconds;
@end

@implementation SGRStemPart {
    UIView *_badge, *_rim;
    UIImageView *_glyph;
    UILabel *_name;
    BOOL _held;
}

- (instancetype)initWithPart:(SGSingMixPart)part {
    if (!(self = [super initWithFrame:CGRectZero])) return nil;
    _disc = [SGRStemDisc new];
    _disc.userInteractionEnabled = NO;
    [self addSubview:_disc];
    _rim = [UIView new];
    _rim.userInteractionEnabled = NO;
    _rim.layer.borderWidth = 2.5;
    [self addSubview:_rim];
    _badge = [UIView new];
    _badge.userInteractionEnabled = NO;
    _badge.backgroundColor = [UIColor colorWithWhite:0 alpha:0.62];
    [self addSubview:_badge];
    _glyph = SGSymbolView(SGSingMixPartSymbol(part), 13, UIImageSymbolWeightSemibold, 18);
    _glyph.tintColor = UIColor.whiteColor;
    [_badge addSubview:_glyph];
    _name = [UILabel new];
    _name.text = SGSingMixPartName(part);
    _name.font = SGRFont(UIFontTextStyleCaption1, UIFontWeightSemibold, UIContentSizeCategoryExtraExtraLarge);
    _name.textColor = SGRSecondary();
    _name.textAlignment = NSTextAlignmentCenter;
    [self addSubview:_name];
    UILongPressGestureRecognizer *hold = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(held:)];
    hold.minimumPressDuration = kHold;
    [self addGestureRecognizer:hold];
    [self addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(wasTapped)]];
    self.isAccessibilityElement = YES;
    self.accessibilityLabel = _name.text;
    self.accessibilityTraits = UIAccessibilityTraitButton;
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat side = self.bounds.size.width;
    _disc.frame = CGRectMake(0, 0, side, side);
    _rim.frame = _disc.frame;
    _rim.layer.cornerRadius = side / 2;
    _badge.frame = CGRectMake((side - 28) / 2, side - 20, 28, 28);
    _badge.layer.cornerRadius = 14;
    _glyph.center = CGPointMake(14, 14);
    _name.frame = CGRectMake(-20, side + 9, side + 40, kLabel);
}

- (void)showSong:(SGRStemSong *)song in:(NSTimeInterval)seconds {
    if (song == _disc.song || !_disc.image || !self.window || self.hidden || self.alpha < 0.01) {
        _disc.song = song;
        return;
    }
    [UIView transitionWithView:_disc duration:seconds options:UIViewAnimationOptionTransitionCrossDissolve | UIViewAnimationOptionAllowUserInteraction animations:^{ self->_disc.song = song; } completion:nil];
    if (SGRReduceMotion()) return;
    // And a small beat of it, for the eye to see which one went.
    CASpringAnimation *beat = [CASpringAnimation animationWithKeyPath:@"transform.scale"];
    beat.fromValue = @1.07;
    beat.toValue = @1;
    beat.damping = 12;
    beat.stiffness = 180;
    beat.duration = beat.settlingDuration;
    for (UIView *view in @[_disc, _rim]) [view.layer addAnimation:beat forKey:@"turned"];
}

- (void)setRim:(UIColor *)color settled:(BOOL)settled {
    UIColor *rim = [color colorWithAlphaComponent:settled ? 0.95 : 0.3];
    if (!CGColorEqualToColor(_rim.layer.borderColor, rim.CGColor)) _rim.layer.borderColor = rim.CGColor;
}

- (void)wasTapped {
    if (self.tapped) self.tapped();
}

- (void)held:(UILongPressGestureRecognizer *)hold {
    BOOL down = hold.state == UIGestureRecognizerStateBegan || hold.state == UIGestureRecognizerStateChanged;
    if (down == _held) return;
    _held = down;
    SGRAnimate(SGRMotionPress, ^{ self.transform = down ? CGAffineTransformMakeScale(1.08, 1.08) : CGAffineTransformIdentity; }, nil);
    if (self.holds) self.holds(down);
}

- (BOOL)accessibilityActivate {
    [self wasTapped];
    return YES;
}

@end

#pragma mark - the deck

typedef struct { double at, speed, to; } Spring;

// On its way for `seconds`, a little short of bouncing. Whether it still moves.
static BOOL springOn(Spring *s, double seconds) {
    const double stiffness = 130, damping = 19;
    for (double left = seconds; left > 0; left -= 1 / 240.0) {
        double step = MIN(left, 1 / 240.0);
        s->speed += ((s->to - s->at) * stiffness - s->speed * damping) * step;
        s->at += s->speed * step;
    }
    if (fabs(s->to - s->at) > 0.15 || fabs(s->speed) > 2) return YES;
    s->at = s->to;
    s->speed = 0;
    return NO;
}

// A name over its artists, beside a disc.
@interface SGRStemNames : UIView
@property (nonatomic, readonly) SGMarqueeLabel *title, *artist;
@property (nonatomic) BOOL trailing;   // against the right edge
@end

@implementation SGRStemNames

- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.userInteractionEnabled = NO;
    _title = [SGMarqueeLabel new];
    _title.font = SGRFont(UIFontTextStyleSubheadline, UIFontWeightSemibold, UIContentSizeCategoryExtraExtraLarge);
    _title.textColor = SGRPrimary();
    _artist = [SGMarqueeLabel new];
    _artist.font = SGRFont(UIFontTextStyleFootnote, UIFontWeightRegular, UIContentSizeCategoryExtraExtraLarge);
    _artist.textColor = SGRSecondary();
    [self addSubview:_title];
    [self addSubview:_artist];
    return self;
}

- (void)showSong:(SGRStemSong *)song {
    NSString *title = song.title ?: @"", *artist = song.artist ?: @"";
    if ([_title.text isEqualToString:title] && [_artist.text isEqualToString:artist]) return;
    _title.text = title;
    _artist.text = artist;
    [self setNeedsLayout];
}

- (CGFloat)height { return ceil(_title.font.lineHeight) + ceil(_artist.font.lineHeight) + 1; }

// As wide as its words, so that against the right edge they end there.
- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat width = self.bounds.size.width, y = 0;
    for (SGMarqueeLabel *label in @[_title, _artist]) {
        CGFloat height = ceil(label.font.lineHeight), words = ceil([label.text ?: @"" sizeWithAttributes:@{NSFontAttributeName: label.font}].width) + 1;
        CGFloat takes = MIN(width, words);
        CGRect frame = CGRectMake(_trailing ? width - takes : 0, y, takes, height);
        if (!CGRectEqualToRect(label.frame, frame)) label.frame = frame;
        y += height + 1;
    }
}

@end

@interface SGRStemDeck : UIView <UIGestureRecognizerDelegate>
@property (nonatomic) CGFloat top;      // where the header's row ends
@property (nonatomic) CGRect header;    // that row
- (void)refresh;
- (void)setBare:(BOOL)bare;
- (void)toggleParts;
- (CGRect)mainFrame;
- (void)setMainHidden:(BOOL)hidden;
- (void)comeFrom:(CGRect)cover;
@end

static BOOL shown(void);

// A hold on next: the ring fills; full, the way over is asked for as soon as there is enough of the song ahead; and it is on its way.
typedef NS_ENUM(NSInteger, Force) { ForceNone, ForceFills, ForceWaits, ForceSent };
static const NSTimeInterval kFills = 0.7, kForceMost = 14;

@implementation SGRStemDeck {
    UIView *_drop;                      // the two discs and what is between them, masked to their outline
    CAShapeLayer *_shapes[3];
    UIImageView *_glow[2], *_wash[2];
    SGRStemDisc *_discs[2], *_third;
    struct { Spring x, y, r; } _where[3];   // the third disc's is the last
    NSInteger _main;                    // which of the two is the song that plays alone, or the one gone over from
    BOOL _two;                          // both are shown
    NSInteger _heldSong;                // 0 the first, 1 the second, -1 for none
    NSArray<SGRStemPart *> *_parts;     // in SGSingMixPart's order
    SGRStemNames *_names[2];
    UILabel *_title, *_artist, *_note;  // _note: what the models still keep it from, for as long as they do
    SGRGlyphButton *_middle, *_fold, *_add, *_share, *_queue, *_previous, *_play, *_next, *_more;
    UIButton *_type;
    SGRStemBar *_bar;
    CADisplayLink *_link;
    NSTimer *_look;
    UISelectionFeedbackGenerator *_feedback;
    CGFloat _stage;                     // what the discs' measures are shares of
    CGPoint _center;
    BOOL _open, _bare, _placed, _away;   // _away: a stand-in flies in the discs' place
    unsigned _soloed;                   // the parts under a finger, a bit each
    SGSingStemPhase _phase;
    CAShapeLayer *_ring;                // round next, while a hold on it asks for the way over
    Force _force;
    NSUInteger _pick;                   // which of the songs to come the mashup is with
    NSString *_over;                    // that one's URI while it is asked for or heard
    CAShapeLayer *_load;                // round the button in the middle until it is
    SGSingLeave _forcedAs;              // what the hold, or a tap on the disc's button, asked for
    CFAbsoluteTime _forcedAt;
    NSUInteger _holds, _looks;
    CFTimeInterval _pulsed;             // the beat the glow last swelled on, or is to
    CFAbsoluteTime _tappedPlay;
}

- (SGRGlyphButton *)button:(NSString *)symbol size:(CGFloat)size title:(NSString *)title tap:(void (^)(SGRStemDeck *deck))tap {
    SGRGlyphButton *button = [SGRGlyphButton buttonWithSymbol:symbol pointSize:size title:title];
    button.glyph.tintColor = SGRPrimary();
    __weak typeof(self) weakSelf = self;
    button.onTap = ^{ if (weakSelf) tap(weakSelf); };
    [self addSubview:button];
    return button;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    _heldSong = -1;
    _feedback = [UISelectionFeedbackGenerator new];
    for (int i = 0; i < 2; i++) {
        _glow[i] = [UIImageView new];
        [self addSubview:_glow[i]];
    }
    _drop = [UIView new];
    CALayer *mask = [CALayer layer];
    for (int i = 0; i < 3; i++) {
        _shapes[i] = [CAShapeLayer layer];
        // Its shadow is the soft edge.
        _shapes[i].fillColor = UIColor.blackColor.CGColor;
        _shapes[i].shadowColor = UIColor.blackColor.CGColor;
        _shapes[i].shadowOffset = CGSizeZero;
        _shapes[i].shadowOpacity = 1;
        _shapes[i].shadowRadius = 2.5;
        [mask addSublayer:_shapes[i]];
    }
    _drop.layer.mask = mask;
    [self addSubview:_drop];
    for (int i = 0; i < 2; i++) {
        _wash[i] = [UIImageView new];
        [_drop addSubview:_wash[i]];
    }
    for (int i = 0; i < 2; i++) {
        _discs[i] = [SGRStemDisc new];
        [_drop addSubview:_discs[i]];
        UILongPressGestureRecognizer *hold = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(discHeld:)];
        hold.minimumPressDuration = kHold;
        [_discs[i] addGestureRecognizer:hold];
    }
    _third = [SGRStemDisc new];
    _third.userInteractionEnabled = NO;
    _third.isAccessibilityElement = NO;
    _third.alpha = 0;
    [self addSubview:_third];

    __weak typeof(self) weakSelf = self;
    NSMutableArray<SGRStemPart *> *parts = [NSMutableArray array];
    for (NSInteger i = 0; i < kSGSingMixParts; i++) {
        SGSingMixPart part = (SGSingMixPart)i;
        SGRStemPart *view = [[SGRStemPart alloc] initWithPart:part];
        view.tapped = ^{ [weakSelf turn:part]; };
        view.holds = ^(BOOL down) { [weakSelf solo:part down:down]; };
        view.alpha = 0;
        view.hidden = YES;
        [self addSubview:view];
        [parts addObject:view];
    }
    _parts = parts;
    for (int i = 0; i < 2; i++) {
        _names[i] = [SGRStemNames new];
        _names[i].trailing = i == 1;
        _names[i].alpha = 0;
        [self addSubview:_names[i]];
    }
    _title = [UILabel new];
    _title.font = SGRPlayerTitleFont(UIContentSizeCategoryExtraExtraLarge);
    _title.textColor = SGRPrimary();
    _artist = [UILabel new];
    _artist.font = SGRFont(UIFontTextStyleSubheadline, UIFontWeightRegular, UIContentSizeCategoryExtraExtraLarge);
    _artist.textColor = SGRSecondary();
    _note = [UILabel new];
    _note.font = SGRFont(UIFontTextStyleCaption1, UIFontWeightMedium, UIContentSizeCategoryLarge);
    _note.textColor = SGRSecondary();
    _note.adjustsFontSizeToFitWidth = YES;
    _note.minimumScaleFactor = 0.7;
    for (UILabel *label in @[_title, _artist, _note]) {
        label.textAlignment = NSTextAlignmentCenter;
        [self addSubview:label];
    }

    _middle = [self button:@"arrow.triangle.2.circlepath" size:17 title:SGL(@"Mix with the next song") tap:^(SGRStemDeck *deck) { [deck mix]; }];
    _fold = [self button:@"circle.grid.cross.fill" size:20 title:SGL(@"Parts") tap:^(SGRStemDeck *deck) { [deck toggleParts]; }];
    _type = [UIButton buttonWithType:UIButtonTypeSystem];
    [_type setImage:[UIImage systemImageNamed:@"slider.horizontal.3" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:19 weight:UIImageSymbolWeightSemibold]]
           forState:UIControlStateNormal];
    _type.tintColor = SGRPrimary();
    _type.showsMenuAsPrimaryAction = YES;
    _type.accessibilityLabel = SGL(@"Mix type");
    // Made as it opens, with the tempo and the key of the song that plays by then.
    _type.menu = [UIMenu menuWithTitle:@"" children:@[[UIDeferredMenuElement elementWithUncachedProvider:^(void (^completion)(NSArray<UIMenuElement *> *)) {
        completion([weakSelf typeItems] ?: @[]);
    }]]];
    [self addSubview:_type];
    _add = [self button:@"plus.circle" size:20 title:SGL(@"Add to playlist") tap:^(SGRStemDeck *deck) { [deck save]; }];
    _share = [self button:@"square.and.arrow.up" size:19 title:SGL(@"Share") tap:^(SGRStemDeck *deck) { SGRPlayerShare(); }];
    _queue = [self button:@"list.bullet" size:19 title:SGL(@"Queue") tap:^(SGRStemDeck *deck) {
        UIView *queue = SGRFindByIdentifier(SGRPlayerSpotifyView(), @"QueueButtonNowPlaying", &kQueueKey);
        if (queue) SGRActivate(queue);
        else SGOpenSpotifyURI([NSURL URLWithString:@"spotify:now-playing:queue"]);
    }];
    _bar = [SGRStemBar new];
    [self addSubview:_bar];
    _previous = [self button:@"backward.fill" size:26 title:SGL(@"Previous track") tap:^(SGRStemDeck *deck) { [deck skip:-1]; }];
    _play = [self button:@"pause.fill" size:38 title:SGL(@"Pause") tap:^(SGRStemDeck *deck) { [deck togglePlay]; }];
    _next = [self button:@"forward.fill" size:26 title:SGL(@"Next track") tap:^(SGRStemDeck *deck) { [deck skip:1]; }];
    UILongPressGestureRecognizer *force = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(nextHeld:)];
    force.minimumPressDuration = 0.2;
    [_next addGestureRecognizer:force];
    _next.accessibilityCustomActions = @[[[UIAccessibilityCustomAction alloc] initWithName:SGL(@"Go over with a transition") actionHandler:^BOOL(UIAccessibilityCustomAction *action) {
        [weakSelf force:ForceWaits];
        return YES;
    }]];
    _load = [CAShapeLayer layer];
    _load.fillColor = nil;
    _load.strokeColor = UIColor.whiteColor.CGColor;
    _load.lineWidth = 2.5;
    _load.lineCap = kCALineCapRound;
    _load.opacity = 0;
    _load.path = [UIBezierPath bezierPathWithArcCenter:CGPointMake(kMiddle / 2, kMiddle / 2) radius:kMiddle / 2 + 3 startAngle:-M_PI_2 endAngle:1.5 * M_PI clockwise:YES].CGPath;
    [_middle.layer addSublayer:_load];
    [_third addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(nextPick)]];
    for (int i = 0; i < 2; i++) {
        for (int way = 0; way < 2; way++) {
            UISwipeGestureRecognizer *swipe = [[UISwipeGestureRecognizer alloc] initWithTarget:self action:@selector(swiped:)];
            swipe.direction = way ? UISwipeGestureRecognizerDirectionRight : UISwipeGestureRecognizerDirectionLeft;
            [_discs[i] addGestureRecognizer:swipe];
        }
    }
    _forcedAs = SGSingLeaveSkip;
    _ring = [CAShapeLayer layer];
    _ring.fillColor = nil;
    _ring.strokeColor = UIColor.whiteColor.CGColor;
    _ring.lineWidth = 3;
    _ring.lineCap = kCALineCapRound;
    _ring.opacity = 0;
    [_next.layer addSublayer:_ring];
    // Spotify's own ⋯, which is faded with the title row it is in.
    _more = [self button:@"ellipsis" size:20 title:SGL(@"More") tap:^(SGRStemDeck *deck) {
        SGRActivate(SGRFindByIdentifier(sg_host, @"Context menu", &kSpotifyMoreKey));
    }];

    for (NSNotificationName name in @[SGSingMashupDidChangeNotification, SGRNowPlayingArtworkDidChangeNotification]) {
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(changed) name:name object:nil];
    }
    return self;
}

- (void)dealloc {
    [_look invalidate];
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (self.window) {
        [self refresh];
        [self lookOn:YES];
        return;
    }
    // They went from under the finger.
    [self soloNone];
    [self hearSong:-1];
    [_link invalidate];
    _link = nil;
    [self lookOn:NO];
}

// Where the song is, and how much of what is heard is whose, is told by the sound alone.
- (void)lookOn:(BOOL)on {
    on = on && self.window;
    if (on == (_look != nil)) return;
    [_look invalidate];
    _look = nil;
    if (!on) return;
    __weak typeof(self) weakSelf = self;
    // repeats: the bar follows the sound, which tells nobody how far it is; ends when the deck leaves its window
    _look = [NSTimer timerWithTimeInterval:kLook repeats:YES block:^(NSTimer *timer) {
        if (UIApplication.sharedApplication.applicationState != UIApplicationStateBackground) [weakSelf look];
    }];
    _look.tolerance = kLook / 10;
    [NSRunLoop.mainRunLoop addTimer:_look forMode:NSRunLoopCommonModes];
}

- (void)look {
    SPTPlayerState *state = SGPlayerState();
    SGSingStemBar bar = SGSingMashupBar();
    [_bar showBar:bar paused:state.isPaused];
    [self showPlay:state];
    [self showAdd];
    // The next song is at the mark: its disc comes in with its sound.
    BOOL two = [self wantsTwo:bar];
    if (two != _two) [self refresh];
    else if (_two) [self aim:YES];
    BOOL can = _phase == SGSingStemMixed || _phase == SGSingStemOver || (_phase == SGSingStemAlone && _bar.nextName);
    CGFloat alpha = _bare ? 0 : can ? 1 : 0.45;
    if (fabs(_middle.alpha - alpha) > 0.01) _middle.alpha = alpha;
    if (_force > ForceFills) [self pushOn];
    [self showLoad];
    // Spotify adds views of its own with a song, a while after it began (Switch to video): faded as the rest, looked for once a second.
    if (++_looks % 10 == 0 && self.superview && shown()) SGRPlayerStemsFade(YES);
    if (_looks % 10 == 1) [self showNote];
    [self showRims];
    if (!state.isPaused) [self pulse];
}

- (void)showNote {
    NSString *note = _two || _open || _bare ? nil : SGSingMashupNote();
    if (note == _note.text || [note isEqualToString:_note.text]) return;
    _note.text = note;
}

// The light behind the discs swells on each beat and sinks until the next: one animation a beat, which the render server plays.
- (void)pulse {
    double period = 0, next = 0;
    if (_open || _bare || SGRReduceMotion() || !SGSingMashupBeat(&period, &next) || next > 0.16) return;
    CFTimeInterval at = CACurrentMediaTime() + next;
    if (at - _pulsed < period * 0.6) return;
    _pulsed = at;
    for (int i = 0; i < 2; i++) {
        CALayer *layer = _glow[i].layer;
        CFTimeInterval begins = [layer convertTime:at fromLayer:nil];
        CABasicAnimation *swells = [CABasicAnimation animationWithKeyPath:@"transform.scale"], *lights = [CABasicAnimation animationWithKeyPath:@"opacity"];
        swells.fromValue = @1.05, swells.toValue = @1;
        lights.fromValue = @1, lights.toValue = @0.82;
        for (CABasicAnimation *animation in @[swells, lights]) {
            animation.beginTime = begins;
            animation.duration = fmin(period, 0.7);
            animation.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
            [layer addAnimation:animation forKey:animation.keyPath];
        }
    }
}

- (BOOL)wantsTwo:(SGSingStemBar)bar {
    return _over || _phase == SGSingStemOver || _phase == SGSingStemMixed || (_phase == SGSingStemCrossing && bar.known && bar.mark >= 0 && bar.at >= bar.mark - 0.05);
}

// What is between the discs and the buttons is the player's: a pull there still closes it.
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    return hit == self || hit == _drop ? nil : hit;
}

#pragma mark where everything is

- (void)layoutSubviews {
    [super layoutSubviews];
    CGSize size = self.bounds.size;
    CGFloat width = MIN(size.width, 460), left = round((size.width - width) / 2), margin = 28, tall = size.height;
    BOOL mirrored = self.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
    void (^put)(UIView *, CGFloat, CGFloat, CGFloat) = ^(UIView *button, CGFloat x, CGFloat y, CGFloat side) {
        button.bounds = CGRectMake(0, 0, side, side);
        button.center = CGPointMake(round(x), round(y));
    };
    CGFloat titleHeight = ceil(_title.font.lineHeight), artistHeight = ceil(_artist.font.lineHeight), nameTop = round(tall * kNameRow - titleHeight / 2);
    CGFloat stage = MIN(width, (nameTop - _top) * 0.95);
    CGPoint center = CGPointMake(size.width / 2, round((_top + nameTop) / 2));
    BOOL moved = fabs(stage - _stage) > 0.5 || fabs(center.y - _center.y) > 0.5 || fabs(center.x - _center.x) > 0.5;
    _stage = stage;
    _center = center;
    _drop.frame = self.bounds;
    _drop.layer.mask.frame = _drop.bounds;
    _title.frame = CGRectMake(left + margin, nameTop, width - 2 * margin, titleHeight);
    _artist.frame = CGRectMake(left + margin, nameTop + titleHeight + 2, width - 2 * margin, artistHeight);
    _note.frame = CGRectMake(left + margin, CGRectGetMaxY(_artist.frame) + 1, width - 2 * margin, ceil(_note.font.lineHeight));

    NSArray<UIView *> *row = @[_fold, _type, _add, _share, _queue];
    CGFloat step = MIN(62, (width - 2 * margin) / row.count), first = size.width / 2 - step * (row.count - 1) / 2;
    [row enumerateObjectsUsingBlock:^(UIView *button, NSUInteger i, BOOL *stop) {
        put(button, first + step * (mirrored ? row.count - 1 - i : i), tall * kGlyphRow, kButton);
    }];
    _bar.frame = CGRectMake(left + margin, round(tall * kBarRow) - 22, width - 2 * margin, 92);
    CGFloat play = MIN(tall * kPlayRow, tall - self.safeAreaInsets.bottom - 36);
    put(_previous, size.width / 2 - width * 0.24, play, 64);
    put(_play, size.width / 2, play, 72);
    put(_next, size.width / 2 + width * 0.24, play, 64);
    if (!_ring.path) [self ringOn:_next as:_forcedAs];

    // Over against the stem mode's own button (PlayerHeader.x).
    CGFloat side = SGRGlassCircleSize;
    put(_more, mirrored ? SGRSideMargin + side / 2 : size.width - SGRSideMargin - side / 2, CGRectGetMidY(_header), side);
    SGRDarkenGlass(SGRGlassInside(_more, &kMoreGlassKey, side), &kMoreDimKey, side / 2, SGRBarDim);
    SGRPlayerMenuWatch(_more);
    SGRGlassInside(_middle, &kMiddleGlassKey, kMiddle);

    CGFloat part = round(stage * 0.27), off = stage * 0.315;
    static const CGPoint kSide[kSGSingMixParts] = {{0, -1}, {0, 1}, {-1, 0}, {1, 0}};
    for (NSInteger i = 0; i < kSGSingMixParts; i++) {
        CGAffineTransform held = _parts[i].transform;
        _parts[i].transform = CGAffineTransformIdentity;
        _parts[i].bounds = CGRectMake(0, 0, part, part);
        _parts[i].center = CGPointMake(center.x + kSide[i].x * off, center.y + kSide[i].y * off);
        _parts[i].transform = held;
    }
    if (moved) [self aim:_placed];
    _placed = YES;
}

static BOOL sg_reading;

// Where each disc goes for what plays now.
- (void)aim:(BOOL)moving {
    if (_stage < 1) return;
    NSInteger other = 1 - _main;
    double s = _stage, x[3] = {0}, y[3] = {0}, r[3] = {0};
    x[2] = 0.60, y[2] = 0.09, r[2] = _two && _third.song ? kThird : 0;
    if (!_two) {
        r[_main] = kAlone;
        // The one that goes leaves toward where it stood.
        x[other] = _where[other].r.at > 0.5 ? -0.2 : 0.24, y[other] = _where[other].r.at > 0.5 ? -0.2 : 0.24;
    } else {
        double share = _over || _phase == SGSingStemOver ? 0.5 : _phase == SGSingStemMixed || _phase == SGSingStemCrossing ? 0.5 : 1;
        r[_main] = kLeast + kGrows * share;
        r[other] = kLeast + kGrows * (1 - share);
        if (_heldSong >= 0) {
            r[_heldSong ? other : _main] = kHeld;
            r[_heldSong ? _main : other] = kLet;
        }
        // On the diagonal, just touching, the two together in the middle.
        double apart = (r[_main] + r[other]) * 1.03 / M_SQRT2, before = -apart / 2 - (r[other] - r[_main]) * 0.3;
        x[_main] = y[_main] = before;
        x[other] = y[other] = before + apart;
    }
    BOOL jumps = !moving || SGRReduceMotion() || !self.window, moves = NO;
    for (int i = 0; i < 3; i++) {
        double to[3] = {_center.x + x[i] * s, _center.y + y[i] * s, r[i] * s};
        Spring *springs[3] = {&_where[i].x, &_where[i].y, &_where[i].r};
        for (int k = 0; k < 3; k++) {
            moves |= fabs(springs[k]->to - to[k]) > 0.05 || springs[k]->at != springs[k]->to;
            springs[k]->to = to[k];
            if (jumps) springs[k]->at = to[k], springs[k]->speed = 0;
        }
    }
    if (jumps) [self draw];
    if (jumps || _link || !moves) return;
    // repeats: the discs are drawn by hand from their springs; ends when they are at rest, or the deck leaves its window
    _link = [CADisplayLink displayLinkWithTarget:self selector:@selector(step:)];
    [_link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
}

- (void)step:(CADisplayLink *)link {
    double seconds = MIN(0.05, MAX(0.001, link.targetTimestamp - link.timestamp));
    BOOL moves = NO;
    for (int i = 0; i < 3; i++) {
        moves = springOn(&_where[i].x, seconds) || moves;
        moves = springOn(&_where[i].y, seconds) || moves;
        moves = springOn(&_where[i].r, seconds) || moves;
    }
    [self draw];
    if (moves) return;
    [_link invalidate];
    _link = nil;
}

- (void)draw {
    CGPoint at[3];
    CGFloat r[3];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    for (int i = 0; i < 3; i++) {
        at[i] = CGPointMake(_where[i].x.at, _where[i].y.at);
        r[i] = MAX(0, _where[i].r.at);
        SGRStemDisc *disc = i < 2 ? _discs[i] : _third;
        disc.bounds = CGRectMake(0, 0, r[i] * 2, r[i] * 2);
        disc.center = at[i];
        if (i == 2) break;
        // The picture ends a little inside its circle, and its own colors go on from there.
        _wash[i].bounds = CGRectMake(0, 0, r[i] * 3.6, r[i] * 3.6);
        _glow[i].bounds = CGRectMake(0, 0, r[i] * 2 * kReach, r[i] * 2 * kReach);
        _wash[i].center = _glow[i].center = at[i];
        CGPathRef circle = CGPathCreateWithEllipseInRect(CGRectMake(at[i].x - r[i], at[i].y - r[i], 2 * r[i], 2 * r[i]), NULL);
        _shapes[i].path = _shapes[i].shadowPath = circle;
        CGPathRelease(circle);
    }
    UIBezierPath *neck = neckOf(at[0], r[0], at[1], r[1]);
    _shapes[2].path = neck.CGPath;
    _shapes[2].shadowPath = neck.CGPath;
    [CATransaction commit];

    // The arrows on the one disc, between two, in the middle of the four.
    NSInteger other = 1 - _main;
    CGPoint cross = _center;
    if (!_open && r[0] + r[1] > 1) {
        CGFloat share = r[other] < 1 ? 0 : r[_main] / (r[0] + r[1]), in = MIN(1, r[other] / (_stage * kLeast));
        cross = CGPointMake(at[_main].x + (at[other].x - at[_main].x) * share * in, at[_main].y + (at[other].y - at[_main].y) * share * in);
    }
    _middle.bounds = CGRectMake(0, 0, kMiddle, kMiddle);
    _middle.center = cross;

    // The first song's name at the right of its disc, the second's at the left of its own.
    CGFloat edge = SGRSideMargin, width = self.bounds.size.width, gap = 12;
    CGFloat height = [_names[0] height], from = at[_main].x + r[_main] + gap, to = at[other].x - r[other] - gap;
    _names[0].frame = CGRectMake(from, round(at[_main].y - r[_main] * 0.35 - height / 2), MAX(0, width - edge - from), height);
    _names[1].frame = CGRectMake(edge, round(at[other].y + r[other] * 0.35 - height / 2), MAX(0, to - edge), height);
}

- (CGRect)mainFrame {
    // Where it is on its way to: the player opens on it.
    CGFloat r = _where[_main].r.to;
    return r < 1 ? CGRectNull : CGRectMake(_where[_main].x.to - r, _where[_main].y.to - r, 2 * r, 2 * r);
}

- (void)setMainHidden:(BOOL)hidden {
    // The player opens and closes on the one disc.
    if (hidden) [self openParts:NO];
    _away = hidden;
    _drop.alpha = hidden || _open ? 0 : 1;
    for (int i = 0; i < 2; i++) _glow[i].alpha = _drop.alpha;
}

// The cover becomes the disc: it starts where that was.
- (void)comeFrom:(CGRect)cover {
    if (CGRectIsNull(cover) || cover.size.width < 1 || _stage < 1) return;
    _where[_main].x.at = CGRectGetMidX(cover);
    _where[_main].y.at = CGRectGetMidY(cover);
    _where[_main].r.at = cover.size.width / 2;
    _where[1 - _main].r.at = _where[2].r.at = 0;
    [self aim:YES];
    [self draw];
}

#pragma mark what it shows

// The sound's news come on main, the covers' too; put off a turn, so nothing here runs inside whoever posts them.
- (void)changed {
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf refresh]; });
}

- (void)refresh {
    if (SGSingMashupNow() == SGSingMashupOff || sg_reading) return;
    sg_reading = YES;
    SGRStemSong *playing = songOf(SGPlayerState().track);
    NSString *artOf = nil;
    UIImage *art = SGRNowPlayingArtwork(&artOf, NULL);
    if (art && !playing.cover && [artOf isEqualToString:playing.uri]) playing.cover = art;
    SGSingStemPhase was = _phase;
    _phase = SGSingMashupPhase();
    NSString *base = SGSingMashupBaseTrack();
    NSArray<SPTPlayerTrack *> *queue = coming();
    if (_phase == SGSingStemAlone ? was == SGSingStemOver : _phase != SGSingStemOver) _over = nil;
    // One song is the one that plays, alone or with another's music under its voice.
    BOOL one = _phase == SGSingStemAlone || _phase == SGSingStemOver, before = _two;
    if (!_over && one) _pick = 0;
    if (_over) {
        // Where the queue has it now; one that left it (it plays, or was taken out) takes the mashup with it.
        NSUInteger at = [queue indexOfObjectPassingTest:^BOOL(SPTPlayerTrack *track, NSUInteger i, BOOL *stop) { return [SGURIString(track.URI) isEqualToString:self->_over]; }];
        if (at == NSNotFound) _over = nil, SGSingMashupOver(nil);
        else _pick = at;
    }
    if (_pick >= queue.count) _pick = 0;
    if (one) {
        NSMutableArray<NSString *> *likely = [NSMutableArray array];
        for (NSUInteger i = _pick; i < MIN(queue.count, _pick + 2); i++) [likely addObject:SGURIString(queue[i].URI)];
        SGSingMashupClips(likely);
    }
    _two = [self wantsTwo:SGSingMashupBar()];
    // Spotify is at the next song already as this one goes on to the mark (Sing.h): what is heard is what is shown.
    SGRStemSong *first = one ? playing : (base ? sg_songs[base] : nil) ?: _discs[_main].song ?: playing;
    SGRStemSong *coming1 = songOf(queue.firstObject), *next = !one ? (base && [playing.uri isEqualToString:base] ? coming1 : playing) : _over ? songOf(queue.count ? queue[_pick] : nil) : (_phase == SGSingStemOver && base ? sg_songs[base] : nil) ?: coming1;
    SGRStemSong *after = !one ? coming1 : _over && queue.count > 1 ? songOf(queue[(_pick + 1) % queue.count]) : nil;

    if (_discs[_main].song != first && _discs[_main].song) {
        // Skipped to, forward or back, it starts as one disc, not as the parts of the last one.
        if (was == SGSingStemAlone && _phase == SGSingStemAlone) [self openParts:NO], [self force:ForceNone];
        // Another song is the first now: its disc takes over, from where it is as the second, or grown from nothing.
        NSInteger other = 1 - _main;
        if (_discs[other].song != first) {
            _discs[other].song = first;
            _where[other].r.at = 0;
            _where[other].x.at = _center.x + 0.24 * _stage;
            _where[other].y.at = _center.y + 0.24 * _stage;
        }
        _main = other;
    } else {
        _discs[_main].song = first;
    }
    NSInteger other = 1 - _main;
    if (_two && _discs[other].song != next) {
        _discs[other].song = next;
        if (!before) {
            _where[other].r.at = 0;
            _where[other].x.at = _center.x + 0.24 * _stage;
            _where[other].y.at = _center.y + 0.24 * _stage;
        }
    }
    if (_two) _third.song = after;
    if (_heldSong >= 0 && !_two) _heldSong = -1;
    for (int i = 0; i < 2; i++) {
        SGRStemDisc *disc = _discs[i];
        disc.song = disc.song;   // its picture may be made by now
        if (_wash[i].image != disc.song.haze) _wash[i].image = disc.song.haze;
        if (_glow[i].image != disc.song.rays) _glow[i].image = disc.song.rays;
        disc.accessibilityLabel = disc.song.title;
        disc.isAccessibilityElement = i == _main || _two;
        disc.accessibilityHint = _two ? SGL(@"Hold to hear only this song") : nil;
    }
    _third.song = _third.song;
    _third.userInteractionEnabled = _over != nil;
    // The second over the first.
    if ([_drop.subviews indexOfObject:_discs[_main]] > [_drop.subviews indexOfObject:_discs[other]]) [_drop bringSubviewToFront:_discs[other]];

    if (![_title.text isEqualToString:first.title ?: @""]) _title.text = first.title ?: @"";
    if (![_artist.text isEqualToString:first.artist ?: @""]) _artist.text = first.artist ?: @"";
    if (_two) [_names[0] showSong:first];   // on their way out they stay what they were
    if (_two) [_names[1] showSong:next];
    // The way the bar shows is to the queue's next song, whichever the mashup is with.
    SGRStemSong *due = one ? coming1 : next;
    _bar.nextCover = due.cover;
    _bar.nextName = due.title;
    _bar.nextColor = due.tint;
    [_parts enumerateObjectsUsingBlock:^(SGRStemPart *view, NSUInteger i, BOOL *stop) {
        // On the way over each part's cover goes as the part does: the drums, the bass, the melody, and the voice last.
        [view showSong:SGSingMashupIsNext((SGSingMixPart)i) ? next : first in:i == SGSingMixMelody ? 1.6 : 0.5];
        view.accessibilityValue = view.disc.song.title;
    }];
    // The field behind is of the song that is heard, which Spotify's own news run ahead of.
    if (first.cover) SGRPlayerFieldHoldArtwork(first.cover, first.uri);
    _middle.accessibilityLabel = _phase == SGSingStemMixed ? SGL(@"Another mix") : SGL(@"Mix with the next song");
    [self showControls];
    [self showRims];
    [self lookOn:YES];
    [self aim:YES];
    sg_reading = NO;
}

- (void)showControls {
    BOOL bare = _bare, two = _two, open = _open;
    SGRAnimate(SGRMotionFade, ^{
        for (UIView *view in @[self->_fold, self->_type, self->_add, self->_share, self->_queue, self->_bar, self->_previous, self->_play, self->_next, self->_more]) view.alpha = bare ? 0 : 1;
        if (bare) self->_middle.alpha = 0;
        self->_title.alpha = self->_artist.alpha = two && (!open || !self->_over) ? 0 : 1;   // in between two songs it is neither's
        self->_names[0].alpha = self->_names[1].alpha = two && !open ? 1 : 0;
        self->_third.alpha = two && !open && !bare && self->_phase == SGSingStemOver && self->_over ? 1 : 0;
        self->_drop.alpha = open || self->_away ? 0 : 1;
        for (int i = 0; i < 2; i++) self->_glow[i].alpha = open || self->_away ? 0 : 1;
    }, nil);
}

- (void)setBare:(BOOL)bare {
    if (bare == _bare) return;
    _bare = bare;
    [self showControls];
}

- (void)showPlay:(SPTPlayerState *)state {
    // A tap is answered at once, and Spotify's word taken again a moment later.
    if (CFAbsoluteTimeGetCurrent() - _tappedPlay < 0.8) return;
    BOOL paused = state.isPaused || !state.isPlaying;
    [_play.glyph setSymbol:paused ? @"play.fill" : @"pause.fill" animated:YES];
    _play.accessibilityLabel = paused ? SGL(@"Play") : SGL(@"Pause");
}

static UIControl *addControl(void) {
    UIView *view = SGRFindByIdentifier(SGRPlayerSpotifyView(), @"Components.UI.AddToButton", &kAddKey);
    return [view isKindOfClass:UIControl.class] ? (UIControl *)view : nil;
}

// As Spotify's own button shows it, which says nothing as it changes. It is of the song Spotify is at.
- (void)showAdd {
    UIControl *add = addControl();
    BOOL saved = add.selected, plain = SGRPlainCheckOn();
    NSString *symbol = saved ? (plain ? @"checkmark" : @"checkmark.circle.fill") : plain ? @"plus" : @"plus.circle";
    if (![_add.glyph.symbol isEqualToString:symbol]) [_add.glyph setSymbol:symbol animated:YES];
    UIColor *tint = saved ? SGRPlayerLitColor() : SGRPrimary();
    if (![_add.glyph.tintColor isEqual:tint]) _add.glyph.tintColor = tint;
    if (add.accessibilityLabel.length && ![add.accessibilityLabel isEqualToString:_add.accessibilityLabel]) _add.accessibilityLabel = add.accessibilityLabel;
    if (_add.enabled != (add != nil)) _add.enabled = add != nil;
}

- (void)showRims {
    if (!_open) return;
    UIColor *lit = SGRPlayerLitColor();
    BOOL mixed = _phase != SGSingStemAlone;
    for (NSInteger i = 0; i < kSGSingMixParts; i++) {
        SGSingMixPart part = (SGSingMixPart)i;
        BOOL on = mixed || SGSingMashupPartOn(part);
        [_parts[i] setRim:mixed && (_phase == SGSingStemMixed ? SGSingMashupFromBase(part) : SGSingMashupIsNext(part)) ? UIColor.whiteColor : lit settled:on && SGSingMashupSettled(part)];
        CGFloat alpha = !SGSingMashupHasPart(part) || !on || (_soloed && !(_soloed >> i & 1)) ? kDim : 1;
        if (fabs(_parts[i].alpha - alpha) > 0.01) _parts[i].alpha = alpha;
    }
}

- (void)toggleParts {
    [_feedback selectionChanged];
    [self openParts:!_open];
}

- (void)openParts:(BOOL)open {
    if (open == _open) return;
    _open = open;
    if (!open) [self soloNone];
    _fold.glyph.tintColor = open ? SGRPlayerLitColor() : SGRPrimary();
    for (SGRStemPart *part in _parts) {
        part.hidden = NO;
        if (open && !SGRReduceMotion()) part.transform = CGAffineTransformMakeScale(0.6, 0.6);
    }
    SGRAnimateLayout(self, ^{
        for (SGRStemPart *part in self->_parts) part.transform = CGAffineTransformIdentity;
        [self draw];
    }, nil);
    SGRAnimate(SGRMotionFade, ^{
        for (SGRStemPart *part in self->_parts) part.alpha = open ? 1 : 0;
    }, ^(BOOL finished) {
        if (self->_open) return;
        for (SGRStemPart *part in self->_parts) part.hidden = YES;
    });
    [self showControls];
    [self showRims];
}

#pragma mark what it does

static id<SPTPlayer> player(void) {
    id player = SGKaraokePlayer();
    return [player respondsToSelector:@selector(pause:)] ? player : nil;
}

- (void)togglePlay {
    BOOL paused = SGPlayerState().isPaused;
    if (paused) [player() resume:nil];
    else [player() pause:nil];
    _tappedPlay = CFAbsoluteTimeGetCurrent();
    [_play.glyph setSymbol:paused ? @"pause.fill" : @"play.fill" animated:YES];
    [_feedback selectionChanged];
}

// A tap goes there at once. With both songs there, on is to the one that came in, at its next bar; on the way to it Spotify is at
// that song already, and it begins.
- (void)skip:(int)by {
    [_feedback selectionChanged];
    [self force:ForceNone];
    [self openParts:NO];
    if (_over) _over = nil, SGSingMashupOver(nil);
    if (by > 0 && _phase == SGSingStemMixed) SGSingMashupFinish();
    else if (by > 0 && _phase == SGSingStemCrossing) SGKaraokeSeek(0);
    else if (by > 0) SGSingMashupGo(nil, SGSingLeaveNow);
    else [player() skipToPreviousTrackWithOptions:nil];
}

- (void)nextHeld:(UILongPressGestureRecognizer *)hold {
    if (hold.state == UIGestureRecognizerStateBegan) {
        if (_phase != SGSingStemAlone || !_bar.nextName || _force != ForceNone) return;
        [self ringOn:_next as:SGSingLeaveSkip];
        [self force:ForceFills];
        NSUInteger holds = ++_holds;
        __weak typeof(self) weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kFills * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            SGRStemDeck *deck = weakSelf;
            if (deck && deck->_force == ForceFills && deck->_holds == holds) [deck force:ForceWaits];
        });
    } else if (hold.state != UIGestureRecognizerStateChanged && _force == ForceFills) {
        [self force:ForceNone];   // let go too soon
    }
}

// Round next or the button on the disc, whichever asked.
- (void)ringOn:(UIView *)button as:(SGSingLeave)how {
    _forcedAs = how;
    CGFloat side = button.bounds.size.width;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (_ring.superlayer != button.layer) [button.layer addSublayer:_ring];
    _ring.path = [UIBezierPath bezierPathWithArcCenter:CGPointMake(side / 2, side / 2) radius:side / 2 - 2 startAngle:-M_PI_2 endAngle:1.5 * M_PI clockwise:YES].CGPath;
    [CATransaction commit];
}

- (void)force:(Force)force {
    if (force == _force) return;
    if (force == ForceWaits && _phase != SGSingStemAlone) force = ForceNone;
    if ((force == ForceWaits) != (_force == ForceWaits)) SGSingMashupHurry(force == ForceWaits);
    _force = force;
    _forcedAt = CFAbsoluteTimeGetCurrent();
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (force != ForceSent) [_ring removeAllAnimations];
    _ring.opacity = force == ForceNone ? 0 : 1;
    _ring.strokeEnd = force == ForceWaits ? MAX(0.04, SGSingMashupNear()) : 1;
    [CATransaction commit];
    if (force == ForceFills) {
        CABasicAnimation *fills = [CABasicAnimation animationWithKeyPath:@"strokeEnd"];
        fills.fromValue = @0;
        fills.duration = kFills;
        [_ring addAnimation:fills forKey:@"fills"];
    } else if (force == ForceWaits) {
        [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium] impactOccurred];
        CABasicAnimation *waits = [CABasicAnimation animationWithKeyPath:@"opacity"];
        waits.toValue = @0.3;
        waits.duration = 0.5;
        waits.autoreverses = YES;
        waits.repeatCount = HUGE_VALF;
        if (!SGRReduceMotion()) [_ring addAnimation:waits forKey:@"waits"];
        [self pushOn];
    }
}

// Asked by the look ten times a second while a way over is wanted: it goes out once it can, and the ring goes as the next song is in.
- (void)pushOn {
    double since = CFAbsoluteTimeGetCurrent() - _forcedAt;
    // The mix begins by itself, on the bar after the next song's music is in hand (SGSingMashupHurry), and the ring is how near that is.
    // A song with none anywhere is gone over to as this one's own sound ahead allows.
    double near = _force == ForceWaits ? SGSingMashupOverNear(SGURIString(coming().firstObject.URI)) : 0;
    if (_force == ForceWaits) _ring.strokeEnd = MAX(0.04, near < 0 ? SGSingMashupNear() : near);
    if (_force == ForceWaits && _phase == SGSingStemAlone && near < 0 && SGSingMashupCanCross()) {
        [self force:ForceSent];
        SGSingMashupGo(nil, _forcedAs);
    } else if (_force == ForceWaits && _phase == SGSingStemAlone && since > kForceMost) {
        // Asked for, it goes there: with this one's own sound for the way, or as a tap does.
        SGLog(@"stems: next was held for %.0f s with no music of the next song to go over with (%.0f%% of it)", since, near * 100);
        [self force:ForceSent];
        SGSingMashupGo(nil, SGSingMashupCanCross() ? _forcedAs : SGSingLeaveNow);
    } else if (_force == ForceSent ? since > 1.5 && _phase != SGSingStemCrossing : _phase != SGSingStemAlone) {
        [self force:ForceNone];
    }
}

- (void)save {
    UIControl *add = addControl();
    if (add) SGRActivate(add);
}

- (void)mix {
    if (_phase == SGSingStemMixed) {
        [_feedback selectionChanged];
        SGSingMashupShuffle();
        [self refresh];
        return;
    }
    if (_phase == SGSingStemCrossing) return;
    if (_over || _phase == SGSingStemOver) {
        // The one that plays whole again.
        [_feedback selectionChanged];
        _over = nil;
        SGSingMashupOver(nil);
        [self refresh];
        return;
    }
    NSArray<SPTPlayerTrack *> *queue = coming();
    if (!queue.count) return;
    [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium] impactOccurred];
    if (!SGRReduceMotion()) {
        // Once round, as an answer.
        CABasicAnimation *turn = [CABasicAnimation animationWithKeyPath:@"transform.rotation.z"];
        turn.byValue = @(M_PI);
        turn.duration = 0.45;
        turn.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
        [_middle.glyph.layer addAnimation:turn forKey:@"turn"];
    }
    [self force:ForceNone];
    [self overWith:0];
}

// The mashup with another of the songs to come; the one heard goes on until that one's music is ready.
- (void)overWith:(NSInteger)pick {
    NSArray<SPTPlayerTrack *> *queue = coming();
    if (!queue.count) return;
    NSInteger count = (NSInteger)queue.count;
    _pick = (NSUInteger)(((pick % count) + count) % count);
    _over = SGURIString(queue[_pick].URI);
    [self refresh];   // which says whose clips are wanted
    SGSingMashupOver(_over);
    [self showLoad];
}

- (void)nextPick {
    if (!_over) return;
    [_feedback selectionChanged];
    [self overWith:(NSInteger)_pick + 1];
}

- (void)swiped:(UISwipeGestureRecognizer *)swipe {
    if (!_over) return;
    [_feedback selectionChanged];
    [self overWith:(NSInteger)_pick + (swipe.direction == UISwipeGestureRecognizerDirectionLeft ? 1 : -1)];
}

- (void)showLoad {
    BOOL loads = _over && !(_phase == SGSingStemOver && [SGSingMashupBaseTrack() isEqualToString:_over]);
    double near = loads ? SGSingMashupOverNear(_over) : 0;
    if (near < 0) {
        // No clip of that one anywhere: back to the song as it is.
        SGLog(@"stems: the song chosen has no clip for a mashup");
        [_feedback selectionChanged];
        [[UINotificationFeedbackGenerator new] notificationOccurred:UINotificationFeedbackTypeError];
        _over = nil;
        SGSingMashupOver(nil);
        [self changed];
        loads = NO;
    }
    if (loads) SGSingMashupOver(_over);   // a seek meanwhile forgot it
    if (!loads && _load.opacity == 0) return;
    [CATransaction begin];
    [CATransaction setAnimationDuration:0.2];
    _load.opacity = loads ? 1 : 0;
    if (loads) _load.strokeEnd = MAX(0.05, near);
    [CATransaction commit];
}

- (void)hearSong:(NSInteger)which {
    if (which == _heldSong) return;
    _heldSong = which;
    SGSingMashupHearSong(_phase == SGSingStemOver && which >= 0 ? 1 - which : which);
    if (self.window) [self aim:YES];
}

- (void)discHeld:(UILongPressGestureRecognizer *)hold {
    BOOL down = hold.state == UIGestureRecognizerStateBegan || hold.state == UIGestureRecognizerStateChanged;
    BOOL both = _phase == SGSingStemMixed || _phase == SGSingStemOver;
    if (hold.state == UIGestureRecognizerStateBegan && both) [_feedback selectionChanged];
    if (!both) down = NO;
    [self hearSong:down ? (hold.view == _discs[_main] ? 0 : 1) : -1];
}

- (void)turn:(SGSingMixPart)part {
    if (_soloed) return;   // a finger that came and went too soon beside one that holds: not a part turned off
    if (!SGSingMashupHasPart(part) && SGSingMashupPartOn(part)) {
        // Chosen but not told apart yet: their model loads after the vocals', for a while after each install. Which is where, is said.
        NSString *where = SGSingMixBeta() ? SGSingWhereText() : nil;
        if (where) SGShowNotice(SGTopController(), SGL(@"Runs on"), where);
        else [self offerParts];
        return;
    }
    // On its way over by itself, a part goes at its own bar.
    if (_phase == SGSingStemCrossing || (_phase == SGSingStemOver && SGSingMashupFromBase(part) != SGSingMashupIsNext(part))) return;
    [_feedback selectionChanged];
    if (_phase == SGSingStemAlone) SGSingMashupSetPartOn(part, !SGSingMashupPartOn(part));
    else SGSingMashupSetFromBase(part, !SGSingMashupFromBase(part));
    [self refresh];
}

// Only the parts with a finger on them are heard, however many, and all again as the last one lifts.
- (void)solo:(SGSingMixPart)part down:(BOOL)down {
    unsigned parts = down ? _soloed | 1u << part : _soloed & ~(1u << part);
    if (parts == _soloed || (down && !SGSingMashupHasPart(part))) return;
    _soloed = parts;
    if (down) [_feedback selectionChanged];
    SGSingMashupSolo(parts);
    [self showRims];
}

- (void)soloNone {
    if (!_soloed) return;
    _soloed = 0;
    SGSingMashupSolo(0);
    [self showRims];
}

// The voice model alone tells no drums from the bass: the four parts are Feature Beta's, whose card has its download.
- (void)offerParts {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:SGL(@"Feature Beta")
        message:SGL(@"Drums and bass on their own need Feature Beta. It is turned on in the mix, and the stem mode starts over.") preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:SGL(@"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:SGL(@"Turn on") style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        UIView *under = weakSelf.superview;
        SGRPlayerStemsTurn(NO);
        SGSingMixSetBeta(YES);
        if (under) SGRPlayerMixPresent(under);
    }]];
    SGPresentDark(alert);
    [SGTopController() presentViewController:alert animated:YES completion:nil];
}

#pragma mark the kind of mix

static NSString *factsText(NSString *uri) {
    SGSingSongFacts facts = SGSingFactsOf(uri);
    if (facts.bpm <= 0) return nil;
    NSString *key = SGSingKeyText(facts.key), *bpm = [NSString stringWithFormat:@"%.0f BPM", facts.bpm];
    return key ? [NSString stringWithFormat:@"%@ · %@", bpm, key] : bpm;
}

- (NSArray<UIMenuElement *> *)typeItems {
    __weak typeof(self) weakSelf = self;
    UIAction *(^pick)(NSString *, NSString *, NSString *, NSString *, NSInteger) = ^UIAction *(NSString *title, NSString *subtitle, NSString *glyph, NSString *key, NSInteger value) {
        UIAction *action = [UIAction actionWithTitle:title image:glyph ? [UIImage systemImageNamed:glyph] : nil identifier:nil handler:^(UIAction *chosen) {
            if (SGInt(key, 0) != value) SGSetInt(key, value);
            [weakSelf look];
        }];
        action.subtitle = subtitle;
        action.state = SGInt(key, 0) == value ? UIMenuElementStateOn : UIMenuElementStateOff;
        return action;
    };
    // SGKeyStemCross's values, in the order they are read in.
    UIMenu *types = [UIMenu menuWithTitle:SGL(@"Mix type") image:nil identifier:nil options:UIMenuOptionsDisplayInline | UIMenuOptionsSingleSelection children:@[
        pick(SGL(@"Short"), SGL(@"The next song after about half a minute"), @"hare", SGKeyStemCross, 1),
        pick(SGL(@"Balanced"), SGL(@"The next song after about a minute"), @"scalemass", SGKeyStemCross, 0),
        pick(SGL(@"Full song"), SGL(@"The next song near the end of this one"), @"music.note", SGKeyStemCross, 2),
        pick(SGL(@"No transition"), SGL(@"Each song plays to its end"), @"xmark", SGKeyStemCross, 3),
    ]];
    NSArray<NSString *> *keys = @[SGL(@"Compatible"), SGL(@"The same"), SGL(@"Original")];
    NSMutableArray<UIMenuElement *> *tunings = [NSMutableArray array];
    for (NSUInteger i = 0; i < keys.count; i++) [tunings addObject:pick(keys[i], nil, nil, SGKeyStemKey, (NSInteger)i)];
    UIMenu *key = [UIMenu menuWithTitle:SGL(@"Key") image:[UIImage systemImageNamed:@"tuningfork"] identifier:nil options:UIMenuOptionsSingleSelection children:tunings];
    NSInteger tuned = SGInt(SGKeyStemKey, 0);
    if (tuned >= 0 && tuned < (NSInteger)keys.count) key.subtitle = keys[(NSUInteger)tuned];
    NSMutableArray<UIMenuElement *> *items = [NSMutableArray arrayWithObjects:types, key, nil];
    NSString *facts = factsText(_discs[_main].song.uri);
    if (facts) {
        UIAction *told = [UIAction actionWithTitle:facts image:[UIImage systemImageNamed:@"metronome"] identifier:nil handler:^(UIAction *action) {}];
        told.attributes = UIMenuElementAttributesDisabled;
        [items addObject:[UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:@[told]]];
    }
    NSArray<NSString *> *report = [SGSingMashupReport() componentsSeparatedByString:@"\n"];
    if (report) {
        UIAction *does = [UIAction actionWithTitle:report.firstObject image:[UIImage systemImageNamed:@"waveform.path.ecg"] identifier:nil handler:^(UIAction *action) {}];
        does.subtitle = report.count > 1 ? [[report subarrayWithRange:NSMakeRange(1, report.count - 1)] componentsJoinedByString:@"\n"] : nil;
        does.attributes = UIMenuElementAttributesDisabled;
        [items addObject:[UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:@[does]]];
    }
    return items;
}

@end

#pragma mark - in the player

static SGRStemDeck *deckIn(UIView *host) {
    return host ? objc_getAssociatedObject(host, &kDeckKey) : nil;
}

static BOOL shown(void) {
    return SGSingMashupNow() != SGSingMashupOff && !SGRPlayerLyricsOpen() && !SGRPlayerSkinShowing();
}

// The list of covers under the discs, gone while they are there. One that was hidden comes back whatever the list is by then.
static __weak UIView *sg_hidden;

static void hideCovers(BOOL hide) {
    UIView *list = hide ? SGRPlayerCoverList() : nil;
    if (sg_hidden && sg_hidden != list) sg_hidden.alpha = 1;
    if (hide && !list) return;
    sg_hidden = list;
    if (list && list.alpha != 0) list.alpha = 0;
}

// The colors behind, dark enough that the discs are all there is to see; under the header, which it leaves as it is.
static UIView *sg_shade;

static void shade(BOOL on) {
    if (!on) {
        [sg_shade removeFromSuperview];
        return;
    }
    if (!sg_shade) {
        sg_shade = [UIView new];
        sg_shade.backgroundColor = [UIColor colorWithWhite:0.05 alpha:0.62];
        sg_shade.userInteractionEnabled = NO;
    }
    if (sg_shade.superview != sg_host) [sg_host insertSubview:sg_shade atIndex:0];
    CGRect all = CGRectInset(sg_host.bounds, 0, -200);
    if (!CGRectEqualToRect(sg_shade.frame, all)) sg_shade.frame = all;
}

void SGRPlayerStemsLayout(UIView *host) {
    if (host) sg_host = host;
    if (!sg_host) return;
    SGRStemDeck *deck = deckIn(sg_host);
    if (!shown()) {
        if (deck.superview) {
            hideCovers(NO);
            [deck removeFromSuperview];
            shade(NO);
            SGRPlayerStemsFade(NO);
        }
        if (SGSingMashupNow() == SGSingMashupOff) SGRPlayerFieldHoldArtwork(nil, nil);
        return;
    }
    if (sg_host.bounds.size.height < 480) return;
    if (!deck) {
        deck = [[SGRStemDeck alloc] initWithFrame:CGRectZero];
        objc_setAssociatedObject(sg_host, &kDeckKey, deck, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    BOOL enters = deck.superview != sg_host;
    CGRect cover = enters ? SGRPlayerCoverFrameIn(sg_host) : CGRectNull, header = SGRPlayerStemsFade(YES);
    if (CGRectIsNull(header)) header = CGRectMake(0, sg_host.safeAreaInsets.top, sg_host.bounds.size.width, 48);
    if (!CGRectEqualToRect(deck.header, header)) {
        deck.header = header;
        deck.top = CGRectGetMaxY(header);
        [deck setNeedsLayout];
    }
    CGRect frame = sg_host.bounds;
    if (enters) {
        [UIView performWithoutAnimation:^{
            deck.frame = frame;
            [sg_host addSubview:deck];
            [deck layoutIfNeeded];
        }];
        if (!SGRPlayerIsTransitioning()) [deck comeFrom:cover];
    } else {
        if (!CGRectEqualToRect(deck.frame, frame)) deck.frame = frame;
        // Spotify adds its own later, a video's chip among them; the clean screen's shield stays over all.
        if (!SGRPlayerClean() && sg_host.subviews.lastObject != deck) [sg_host bringSubviewToFront:deck];
    }
    hideCovers(YES);
    shade(YES);
    [deck setBare:SGRPlayerClean()];
}

void SGRPlayerStemsRefresh(void) {
    SGRStemDeck *deck = deckIn(sg_host);
    if (deck.window) [deck refresh];
}

CGRect SGRPlayerStemsDiscIn(UIView *view) {
    SGRStemDeck *deck = deckIn(sg_host);
    CGRect disc = shown() && deck.superview ? [deck mainFrame] : CGRectNull;
    return CGRectIsNull(disc) ? disc : [view convertRect:disc fromView:deck];
}

void SGRPlayerStemsSetDiscHidden(BOOL hidden) {
    [deckIn(sg_host) setMainHidden:hidden];
}

void SGRPlayerStemsToggleParts(void) {
    SGRStemDeck *deck = deckIn(sg_host);
    if (deck.window) [deck toggleParts];
}

void SGRPlayerStemsTurn(BOOL on) {
    if (on == (SGSingMashupNow() != SGSingMashupOff)) return;
    SGSingMashupTurn(on);
    if (!on) SGSingMixSetBeta(NO);
    // The background is the cover's colors, drifting, while the discs are there, and the one chosen before and after.
    SGRPlayerMotionFollowBackground();
    SGRPlayerVisualiserUpdate();
    SGRPlayerFieldApplyBackground();
    SGRPlayerLandscapeBackgroundChanged();
    SGRPlayerLyricLineUpdate();
    SGRPlayerStemsLayout(nil);
    [sg_host setNeedsLayout];   // the slider in the title row comes and goes with it
}
