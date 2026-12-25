// The stem mode in the player (PlayerMix.h), in the cover's own place with no sheet over it: the song that plays is a disc, and
// the queue's next a small one that hangs on it. As the one goes over into the other (Sing.h) the two run into each other, each
// the larger the more of the parts are its own, and the one left at the end takes the middle. A drop's outline goes round both,
// drawn out between them like one of water.
//
//     The small disc    a tap goes over to it now, a finger across it chooses another of the queue
//     The middle        another mix of the two
//     The four parts    in place of the two, each wearing the cover of the song it comes from: the vocals above, the drums below,
//                       the bass at the left, the melody at the right. A tap gives a part to the other song, a finger that
//                       rests on one hears it alone
//
// PlayerLyrics.x lays it out with the player and says when the lyrics take its place. The discs are moved by springs of their
// own on a display link that runs only while they move, as the outline is drawn anew from where they are.
// Threading: main thread only.
#import "Core/SGCore.h"
#import "Core/SGGlass.h"
#import "Redesigned/Kit/SGRKit.h"
#import "Settings/SGPageStyle.h"
#import "Shared/Player/PlayerState.h"
#import "Shared/Sing/Sing.h"
#import "Shared/Sing/SGSingMix.h"
#import "Player.h"
#import "PlayerMix.h"

static const CGFloat kFoot = 54, kFootLeast = 44, kRim = 3, kMiddle = 48, kDiscShare = 0.29, kPartOff = 0.335, kLabel = 16;
static const NSTimeInterval kHold = 0.22, kLook = 0.1;
static const CGFloat kChoose = 56, kDim = 0.4;   // a finger's way from one song of the queue to the next
static const NSUInteger kMostChoices = 15;
static char kDeckKey, kGlassKey;
static __weak UIView *sg_host;

#pragma mark - the songs

@interface SGRStemSong : NSObject
@property (nonatomic, copy) NSString *uri, *title;
@property (nonatomic, strong) UIImage *cover;
@end
@implementation SGRStemSong
@end

static NSMutableDictionary<NSString *, SGRStemSong *> *sg_songs;   // the ones shown lately

static SGRStemSong *songOf(SPTPlayerTrack *track) {
    if (![track isKindOfClass:objc_getClass("SPTPlayerTrack")]) return nil;
    NSString *uri = SGURIString(track.URI);
    if (!uri) return nil;
    if (!sg_songs) sg_songs = [NSMutableDictionary dictionary];
    SGRStemSong *song = sg_songs[uri];
    if (!song) {
        if (sg_songs.count > 40) [sg_songs removeAllObjects];
        song = [SGRStemSong new];
        song.uri = uri;
        sg_songs[uri] = song;
        SGRTrackArtwork(track, ^(UIImage *image) {
            if (!image) return;
            song.cover = image;
            SGRPlayerStemsRefresh();
        });
    }
    if (track.trackTitle.length) song.title = track.trackTitle;
    return song;
}

// The queue's songs, nearest first: not its dividers, and not podcasts.
static NSArray<SPTPlayerTrack *> *coming(void) {
    SPTPlayerState *state = SGPlayerState();
    id future = [state respondsToSelector:@selector(future)] ? state.future : nil;
    NSMutableArray *tracks = [NSMutableArray array];
    if (![future isKindOfClass:NSArray.class]) return tracks;
    for (id item in (NSArray *)future) {
        if (tracks.count >= kMostChoices) break;
        if (![item isKindOfClass:objc_getClass("SPTPlayerTrack")]) continue;
        NSString *uri = SGURIString([(SPTPlayerTrack *)item URI]);
        if ([uri hasPrefix:@"spotify:track:"] || [uri hasPrefix:@"spotify:local:"]) [tracks addObject:item];
    }
    return tracks;
}

#pragma mark - a drop round two circles

// The outline of two circles and, near enough, of what is drawn out between them (after Paper.js's metaballs).
static void joinCircles(UIBezierPath *path, CGPoint a, CGFloat ra, CGPoint b, CGFloat rb) {
    if (ra > 0.5) [path appendPath:[UIBezierPath bezierPathWithArcCenter:a radius:ra startAngle:0 endAngle:2 * M_PI clockwise:YES]];
    if (rb > 0.5) [path appendPath:[UIBezierPath bezierPathWithArcCenter:b radius:rb startAngle:0 endAngle:2 * M_PI clockwise:YES]];
    CGFloat apart = hypot(b.x - a.x, b.y - a.y);
    if (ra < 1 || rb < 1 || apart <= fabs(ra - rb) || apart > (ra + rb) * 1.35) return;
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
    [path appendPath:neck];
}

#pragma mark - a disc

@interface SGRStemDisc : UIView
@property (nonatomic, strong) SGRStemSong *song;
- (void)setSong:(SGRStemSong *)song onward:(BOOL)onward;
- (void)showCover;
@end

@implementation SGRStemDisc {
    UIImageView *_picture;
    UIImage *_shown;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.clipsToBounds = YES;
    self.backgroundColor = SGRSolidGlassFill();
    _picture = [UIImageView new];
    _picture.contentMode = UIViewContentModeScaleAspectFill;
    _picture.clipsToBounds = YES;
    [self addSubview:_picture];
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    self.layer.cornerRadius = self.bounds.size.width / 2;
    _picture.frame = self.bounds;
}

- (void)setSong:(SGRStemSong *)song {
    _song = song;
    [self showCover];
}

- (void)showCover {
    if (_shown == _song.cover) return;
    _shown = _song.cover;
    _picture.image = _shown;
}

- (void)setSong:(SGRStemSong *)song onward:(BOOL)onward {
    if (song == _song) return;
    if (!self.window) {
        self.song = song;
        return;
    }
    UIViewAnimationOptions how = SGRReduceMotion() ? UIViewAnimationOptionTransitionCrossDissolve
        : onward ? UIViewAnimationOptionTransitionFlipFromRight : UIViewAnimationOptionTransitionFlipFromLeft;
    _song = song;
    _shown = song.cover;
    [UIView transitionWithView:self duration:0.32 options:how | UIViewAnimationOptionAllowUserInteraction animations:^{ self->_picture.image = song.cover; } completion:nil];
}

@end

// One of the four: a disc with a rim, the part's symbol and its name, and touches of its own.
@interface SGRStemPart : UIView
@property (nonatomic, readonly) SGRStemDisc *disc;
@property (nonatomic, copy) void (^tapped)(void);
@property (nonatomic, copy) void (^holds)(BOOL down);
- (instancetype)initWithPart:(SGSingMixPart)part;
- (void)setRim:(UIColor *)color settled:(BOOL)settled;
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

@interface SGRStemDeck : UIView <UIGestureRecognizerDelegate>
- (void)refresh;
- (void)setBare:(BOOL)bare;
@end

@implementation SGRStemDeck {
    CAShapeLayer *_rim, *_body, *_ring;
    SGRStemDisc *_discs[2];
    struct { Spring x, y, r; } _where[2];
    NSInteger _main;                    // which of the two is the song that plays alone, or the one gone over from
    NSArray<SGRStemPart *> *_parts;     // in SGSingMixPart's order
    SGRGlyphButton *_middle, *_fold, *_go;
    UIButton *_set;
    UILabel *_title, *_facts;
    CADisplayLink *_link;
    NSTimer *_look;
    UISelectionFeedbackGenerator *_feedback;
    UIPanGestureRecognizer *_choose;
    NSInteger _chosen, _choiceFrom;
    CGFloat _stage;                     // the side of the square the discs are in
    CGPoint _center;
    BOOL _open, _bare, _placed;
    NSInteger _soloed;
    SGSingStemPhase _phase;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    _soloed = -1;
    _feedback = [UISelectionFeedbackGenerator new];
    _rim = [CAShapeLayer layer];
    _body = [CAShapeLayer layer];
    _body.fillColor = [UIColor colorWithWhite:0.06 alpha:1].CGColor;
    _ring = [CAShapeLayer layer];
    _ring.fillColor = UIColor.clearColor.CGColor;
    _ring.lineWidth = 3;
    _ring.lineCap = kCALineCapRound;
    _ring.strokeEnd = 0;
    [self.layer addSublayer:_rim];
    [self.layer addSublayer:_body];
    for (int i = 0; i < 2; i++) {
        _discs[i] = [SGRStemDisc new];
        [self addSubview:_discs[i]];
        _discs[i].tag = i;
        [_discs[i] addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(discTapped:)]];
        _discs[i].isAccessibilityElement = YES;
        _discs[i].accessibilityTraits = UIAccessibilityTraitButton;
    }
    [self.layer addSublayer:_ring];
    __weak typeof(self) weakSelf = self;
    NSMutableArray<SGRStemPart *> *parts = [NSMutableArray array];
    for (NSInteger i = 0; i < kSGSingMixParts; i++) {
        SGSingMixPart part = (SGSingMixPart)i;
        SGRStemPart *view = [[SGRStemPart alloc] initWithPart:part];
        view.tapped = ^{ [weakSelf turn:part]; };
        view.holds = ^(BOOL down) { [weakSelf solo:down ? part : -1]; };
        view.alpha = 0;
        view.hidden = YES;
        [self addSubview:view];
        [parts addObject:view];
    }
    _parts = parts;
    _middle = [SGRGlyphButton buttonWithSymbol:@"shuffle" pointSize:17 title:SGL(@"Another mix")];
    _middle.onTap = ^{ [weakSelf shuffle]; };
    _fold = [SGRGlyphButton buttonWithSymbol:@"circle.grid.cross" pointSize:18 title:SGL(@"Parts")];
    _fold.onTap = ^{ [weakSelf fold]; };
    _go = [SGRGlyphButton buttonWithSymbol:@"forward.end.fill" pointSize:16 title:SGL(@"Go over now")];
    _go.onTap = ^{ [weakSelf goOver]; };
    for (SGRGlyphButton *button in @[_middle, _fold, _go]) {
        button.glyph.tintColor = UIColor.whiteColor;
        [self addSubview:button];
    }
    _set = [UIButton buttonWithType:UIButtonTypeSystem];
    [_set setImage:[UIImage systemImageNamed:@"slider.horizontal.3" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:16 weight:UIImageSymbolWeightSemibold]]
          forState:UIControlStateNormal];
    _set.tintColor = UIColor.whiteColor;
    _set.showsMenuAsPrimaryAction = YES;
    _set.accessibilityLabel = SGL(@"Stem mode settings");
    [self addSubview:_set];
    [self makeMenu];
    _title = [UILabel new];
    _title.font = SGRFont(UIFontTextStyleSubheadline, UIFontWeightSemibold, UIContentSizeCategoryExtraExtraLarge);
    _title.textColor = SGRPrimary();
    _facts = [UILabel new];
    _facts.font = SGRMonospacedDigitsFont(SGRFont(UIFontTextStyleCaption1, UIFontWeightMedium, UIContentSizeCategoryExtraExtraLarge));
    _facts.textColor = SGRSecondary();
    for (UILabel *label in @[_title, _facts]) {
        label.textAlignment = NSTextAlignmentCenter;
        label.adjustsFontSizeToFitWidth = YES;
        label.minimumScaleFactor = 0.8;
        [self addSubview:label];
    }
    // Across the small disc: the queue's songs one after another.
    _choose = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(choosing:)];
    _choose.delegate = self;
    [self addGestureRecognizer:_choose];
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
    [self solo:-1];   // it went from under the finger
    [_link invalidate];
    _link = nil;
    [self lookOn:NO];
}

// Which parts have been taken up is told by the sound alone, so it is looked at while there are two songs.
- (void)lookOn:(BOOL)on {
    on = on && self.window && _phase == SGSingStemMixed;
    if (on == (_look != nil)) return;
    [_look invalidate];
    _look = nil;
    if (!on) return;
    __weak typeof(self) weakSelf = self;
    _look = [NSTimer timerWithTimeInterval:kLook repeats:YES block:^(NSTimer *timer) {
        if (UIApplication.sharedApplication.applicationState != UIApplicationStateBackground) [weakSelf showRims];
    }];
    _look.tolerance = kLook / 10;
    [NSRunLoop.mainRunLoop addTimer:_look forMode:NSRunLoopCommonModes];
}

// What is between the discs and the buttons is the player's: a pull there still closes it.
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    return hit == self ? nil : hit;
}

#pragma mark where everything is

- (void)layoutSubviews {
    [super layoutSubviews];
    CGSize size = self.bounds.size;
    CGFloat foot = size.height - kFoot, stage = MIN(size.width, foot - 6);
    CGPoint center = CGPointMake(size.width / 2, foot / 2);
    BOOL moved = fabs(stage - _stage) > 0.5 || fabs(center.y - _center.y) > 0.5 || fabs(center.x - _center.x) > 0.5;
    _stage = stage;
    _center = center;
    CGFloat y = foot + (kFoot - kFootLeast) / 2;
    _set.frame = CGRectMake(0, y, kFootLeast, kFootLeast);
    _go.frame = CGRectMake(size.width - kFootLeast, y, kFootLeast, kFootLeast);
    _fold.frame = CGRectMake(size.width - 2 * kFootLeast - 6, y, kFootLeast, kFootLeast);
    // As much room at one side of the names as at the other, so they stay in the middle.
    CGFloat side = 2 * kFootLeast + 12;
    _title.frame = CGRectMake(side, y + 3, MAX(0, size.width - 2 * side), 20);
    _facts.frame = CGRectMake(side, y + 23, MAX(0, size.width - 2 * side), 17);
    for (UIView *button in @[_set, _go, _fold]) SGRGlassInside(button, &kGlassKey, 40);
    SGRGlassInside(_middle, &kGlassKey, kMiddle);
    CGFloat part = round(stage * kDiscShare), off = stage * kPartOff;
    static const CGPoint kSide[kSGSingMixParts] = {{0, -1}, {0, 1}, {-1, 0}, {1, 0}};
    for (NSInteger i = 0; i < kSGSingMixParts; i++) {
        CGAffineTransform held = _parts[i].transform;
        _parts[i].transform = CGAffineTransformIdentity;
        _parts[i].bounds = CGRectMake(0, 0, part, part);
        _parts[i].center = CGPointMake(center.x + kSide[i].x * off, center.y + kSide[i].y * off - 8);
        _parts[i].transform = held;
    }
    if (moved) [self aim:_placed];
    _placed = YES;
}

static BOOL sg_reading;

// Where each of the two goes for what plays now.
- (void)aim:(BOOL)moving {
    if (_stage < 1) return;
    NSInteger other = 1 - _main;
    CGFloat s = _stage;
    double x[2] = {0}, y[2] = {0}, r[2] = {0};
    switch (_phase) {
        case SGSingStemAlone:
            // The large one a little off the middle, so the small one hangs on its corner within the square.
            x[_main] = y[_main] = _discs[other].song ? -0.045 : 0;
            r[_main] = _discs[other].song ? 0.415 : 0.46;
            x[other] = y[other] = 0.335;
            r[other] = _discs[other].song ? 0.135 : 0;
            break;
        case SGSingStemCrossing:
            x[_main] = y[_main] = -0.13;
            r[_main] = 0.31;
            x[other] = y[other] = 0.235;
            r[other] = 0.195;
            break;
        case SGSingStemMixed: {
            // The more of the parts are its own, the larger.
            int old = 0;
            for (NSInteger p = 0; p < kSGSingMixParts; p++) old += SGSingMashupFromBase((SGSingMixPart)p);
            double share = old / 4.0;
            r[_main] = 0.17 + 0.13 * share;
            r[other] = 0.17 + 0.13 * (1 - share);
            // On the diagonal, their edges a little into each other whatever their sizes.
            double apart = (r[_main] + r[other]) * 0.90 / M_SQRT2;
            double before = -(apart / 2) - (r[other] - r[_main]) * 0.25;
            x[_main] = y[_main] = before;
            x[other] = y[other] = before + apart;
            break;
        }
    }
    for (int i = 0; i < 2; i++) {
        _where[i].x.to = _center.x + x[i] * s;
        _where[i].y.to = _center.y + y[i] * s;
        _where[i].r.to = r[i] * s;
        if (moving && !SGRReduceMotion() && self.window) continue;
        _where[i].x.at = _where[i].x.to, _where[i].y.at = _where[i].y.to, _where[i].r.at = _where[i].r.to;
        _where[i].x.speed = _where[i].y.speed = _where[i].r.speed = 0;
    }
    [self draw];
    if (!moving || SGRReduceMotion() || !self.window || _link) return;
    _link = [CADisplayLink displayLinkWithTarget:self selector:@selector(step:)];
    [_link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
}

- (void)step:(CADisplayLink *)link {
    double seconds = MIN(0.05, MAX(0.001, link.targetTimestamp - link.timestamp));
    BOOL moves = NO;
    for (int i = 0; i < 2; i++) {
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
    CGPoint at[2];
    CGFloat r[2];
    for (int i = 0; i < 2; i++) {
        at[i] = CGPointMake(_where[i].x.at, _where[i].y.at);
        r[i] = MAX(0, _where[i].r.at);
        CGFloat side = r[i] * 2;
        _discs[i].bounds = CGRectMake(0, 0, side, side);
        _discs[i].center = at[i];
        [_discs[i] layoutIfNeeded];
    }
    UIBezierPath *rim = [UIBezierPath bezierPath], *body = [UIBezierPath bezierPath];
    joinCircles(rim, at[0], r[0] > 0.5 ? r[0] + 2 * kRim : 0, at[1], r[1] > 0.5 ? r[1] + 2 * kRim : 0);
    joinCircles(body, at[0], r[0] > 0.5 ? r[0] + kRim : 0, at[1], r[1] > 0.5 ? r[1] + kRim : 0);
    NSInteger other = 1 - _main;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _rim.path = rim.CGPath;
    _body.path = body.CGPath;
    _ring.path = r[other] > 4 ? [UIBezierPath bezierPathWithArcCenter:at[other] radius:r[other] + 1.5 * kRim startAngle:-M_PI_2 endAngle:3 * M_PI_2 clockwise:YES].CGPath : nil;
    [CATransaction commit];
    // The shuffle where the two cross; in the middle of the four.
    CGPoint cross = _center;
    if (!_open && r[0] + r[1] > 1) {
        CGFloat share = r[_main] / (r[0] + r[1]);
        cross = CGPointMake(at[_main].x + (at[other].x - at[_main].x) * share, at[_main].y + (at[other].y - at[_main].y) * share);
    } else if (_open) {
        cross.y -= 8;
    }
    _middle.bounds = CGRectMake(0, 0, kMiddle, kMiddle);
    _middle.center = cross;
}

#pragma mark what it shows

// The sound's news come on main, the covers' too; put off a turn, so nothing here runs inside whoever posts them.
- (void)changed {
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf refresh]; });
}

static NSString *factsText(NSString *uri) {
    SGSingSongFacts facts = SGSingFactsOf(uri);
    if (facts.bpm <= 0) return nil;
    NSString *key = SGSingKeyText(facts.key), *bpm = [NSString stringWithFormat:@"%.0f BPM", facts.bpm];
    return key ? [NSString stringWithFormat:@"%@ · %@", bpm, key] : bpm;
}

- (void)refresh {
    if (SGSingMashupNow() == SGSingMashupOff || sg_reading) return;
    sg_reading = YES;
    SGRStemSong *playing = songOf(SGPlayerState().track);
    NSString *artOf = nil;
    UIImage *art = SGRNowPlayingArtwork(&artOf, NULL);
    if (art && [artOf isEqualToString:playing.uri]) playing.cover = art;
    SGSingStemPhase phase = SGSingMashupPhase();
    NSString *base = SGSingMashupBaseTrack();
    NSArray<SPTPlayerTrack *> *queue = coming();
    NSString *picked = SGSingMashupPicked();
    NSUInteger index = 0;
    for (NSUInteger i = 0; picked && i < queue.count; i++) if ([SGURIString(queue[i].URI) isEqualToString:picked]) index = i;
    _chosen = (NSInteger)index;
    SGRStemSong *next = index < queue.count ? songOf(queue[index]) : nil;
    SGRStemSong *first, *second;
    if (phase == SGSingStemAlone) {
        first = playing;
        second = next;
        // The one that came in is the one that plays: it takes the middle from where it is.
        if (playing && _discs[1 - _main].song == playing) {
            _main = 1 - _main;
            _where[1 - _main].r.at = 0;
            _where[1 - _main].x.at = _where[1 - _main].x.to = _center.x + 0.335 * _stage;
            _where[1 - _main].y.at = _where[1 - _main].y.to = _center.y + 0.335 * _stage;
        }
    } else {
        first = (base ? sg_songs[base] : nil) ?: _discs[_main].song;
        second = playing != first ? playing : _discs[1 - _main].song ?: next;
    }
    BOOL changes = phase != _phase || (_discs[1 - _main].song == nil) != (second == nil);
    _phase = phase;
    _discs[_main].song = first;
    if (_choose.state != UIGestureRecognizerStateBegan && _choose.state != UIGestureRecognizerStateChanged) _discs[1 - _main].song = second;
    if (phase == SGSingStemMixed) [_parts enumerateObjectsUsingBlock:^(SGRStemPart *view, NSUInteger i, BOOL *stop) {
        view.disc.song = SGSingMashupFromBase((SGSingMixPart)i) ? first : second;
        view.accessibilityValue = view.disc.song.title;
    }];
    [self insertBelow];
    if (phase != SGSingStemMixed && _open) [self setOpen:NO];

    UIColor *lit = SGRPlayerLitColor();
    _rim.fillColor = [UIColor colorWithWhite:1 alpha:0.92].CGColor;
    // How far the next song has come, or how much of this one is still to be heard before there is a way over.
    BOOL waits = phase == SGSingStemCrossing || (phase == SGSingStemAlone && SGSingMashupNow() == SGSingMashupGathering);
    _ring.strokeColor = lit.CGColor;
    _ring.strokeEnd = waits ? MAX(0.03, SGSingMashupProgress()) : 0;
    _ring.opacity = waits && !_open ? 1 : 0;

    NSString *title, *facts;
    if (phase == SGSingStemMixed && second) title = [NSString stringWithFormat:@"%@ × %@", first.title ?: @"", second.title ?: @""];
    else if (phase == SGSingStemCrossing) title = second.title ?: @"";
    else title = next.title ? [NSString stringWithFormat:SGL(@"Next: %@"), next.title] : SGL(@"Nothing next in the queue");
    if (phase == SGSingStemAlone && SGSingMashupNow() == SGSingMashupGathering) {
        facts = SGL(@"Finding the beat…");
    } else if (phase == SGSingStemCrossing) {
        facts = SGL(@"Coming in on the beat…");
    } else {
        NSString *one = factsText(first.uri), *two = factsText(second.uri);
        facts = one && two ? [NSString stringWithFormat:@"%@ → %@%@", one, two, SGSingFactsAgree(SGSingFactsOf(first.uri), SGSingFactsOf(second.uri)) ? @" ✓" : @""] : one ?: two ?: @"";
    }
    if (![_title.text isEqualToString:title]) _title.text = title;
    if (![_facts.text isEqualToString:facts]) _facts.text = facts;
    _discs[_main].accessibilityLabel = first.title;
    _discs[1 - _main].accessibilityLabel = second.title;
    _discs[1 - _main].accessibilityHint = phase == SGSingStemAlone ? SGL(@"Go over now") : nil;

    BOOL mixed = phase == SGSingStemMixed;
    _go.accessibilityLabel = mixed ? SGL(@"Only the new song") : SGL(@"Go over now");
    _go.enabled = mixed || (phase == SGSingStemAlone && next && SGSingMashupCanCross());
    [self showControls];
    [self showRims];
    [self lookOn:YES];
    if (changes || mixed) [self aim:YES];
    sg_reading = NO;
}

// The small one over the large, and the ring over both.
- (void)insertBelow {
    UIView *below = _discs[_main], *above = _discs[1 - _main];
    if ([self.subviews indexOfObject:below] > [self.subviews indexOfObject:above]) [self insertSubview:above aboveSubview:below];
    if (_ring.superlayer.sublayers.lastObject != _ring) {
        [_ring removeFromSuperlayer];
        [self.layer insertSublayer:_ring above:above.layer];
    }
}

- (void)showControls {
    BOOL mixed = _phase == SGSingStemMixed;
    SGRAnimate(SGRMotionFade, ^{
        self->_middle.alpha = mixed && !self->_bare ? 1 : 0;
        self->_fold.alpha = mixed && !self->_bare ? 1 : 0;
        self->_go.alpha = self->_bare ? 0 : self->_go.enabled ? 1 : kDim;
        self->_set.alpha = self->_bare ? 0 : 1;
        self->_title.alpha = self->_facts.alpha = self->_bare ? 0 : 1;
    }, nil);
    _middle.userInteractionEnabled = _fold.userInteractionEnabled = mixed && !_bare;
}

- (void)setBare:(BOOL)bare {
    if (bare == _bare) return;
    _bare = bare;
    [self showControls];
}

- (void)showRims {
    if (!_open) return;
    UIColor *lit = SGRPlayerLitColor();
    for (NSInteger i = 0; i < kSGSingMixParts; i++) {
        SGSingMixPart part = (SGSingMixPart)i;
        [_parts[i] setRim:SGSingMashupFromBase(part) ? UIColor.whiteColor : lit settled:SGSingMashupSettled(part)];
        CGFloat alpha = !SGSingMashupHasPart(part) || (_soloed >= 0 && _soloed != i) ? kDim : 1;
        if (fabs(_parts[i].alpha - alpha) > 0.01) _parts[i].alpha = alpha;
    }
}

- (void)setOpen:(BOOL)open {
    if (open == _open) return;
    _open = open;
    if (!open) [self solo:-1];
    _fold.glyph.tintColor = open ? SGRPlayerLitColor() : UIColor.whiteColor;
    for (SGRStemPart *part in _parts) {
        part.hidden = NO;
        if (open && !SGRReduceMotion()) part.transform = CGAffineTransformMakeScale(0.6, 0.6);
    }
    SGRAnimateLayout(self, ^{
        for (SGRStemPart *part in self->_parts) part.transform = CGAffineTransformIdentity;
        [self draw];
    }, nil);
    SGRAnimate(SGRMotionFade, ^{
        self->_discs[0].alpha = self->_discs[1].alpha = open ? 0 : 1;
        for (SGRStemPart *part in self->_parts) part.alpha = open ? 1 : 0;
    }, ^(BOOL finished) {
        if (self->_open) return;
        for (SGRStemPart *part in self->_parts) part.hidden = YES;
    });
    _rim.opacity = _body.opacity = open ? 0 : 1;
    [self showRims];
}

#pragma mark what it does

- (void)discTapped:(UITapGestureRecognizer *)tap {
    if (_bare) return;
    if (_phase == SGSingStemMixed) [self fold];
    else if (_phase == SGSingStemAlone && tap.view == _discs[1 - _main]) [self goOver];
}

- (void)goOver {
    if (_phase == SGSingStemMixed) {
        [_feedback selectionChanged];
        SGSingMashupFinish();
        return;
    }
    if (_phase != SGSingStemAlone || !SGSingMashupCanCross()) return;
    [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium] impactOccurred];
    SGSingMashupGo(nil);
}

- (void)fold {
    if (_phase != SGSingStemMixed) return;
    [_feedback selectionChanged];
    [self setOpen:!_open];
}

- (void)shuffle {
    [_feedback selectionChanged];
    SGSingMashupShuffle();
    [self refresh];
}

- (void)turn:(SGSingMixPart)part {
    if (!SGSingMashupHasPart(part)) {
        [self offerParts];
        return;
    }
    [_feedback selectionChanged];
    BOOL toOld = !SGSingMashupFromBase(part);
    SGSingMashupSetFromBase(part, toOld);
    [_parts[part].disc setSong:_discs[toOld ? _main : 1 - _main].song onward:!toOld];
    [self refresh];
}

- (void)solo:(NSInteger)part {
    if (part == _soloed || (part >= 0 && !SGSingMashupHasPart((SGSingMixPart)part))) return;
    _soloed = part;
    if (part >= 0) [_feedback selectionChanged];
    SGSingMashupSolo(part);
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

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)recognizer {
    if (recognizer != _choose) return YES;
    CGPoint by = [_choose translationInView:self], at = [_choose locationInView:self];
    CGPoint from = CGPointMake(at.x - by.x, at.y - by.y);
    return _phase == SGSingStemAlone && !_bare && fabs(by.x) > fabs(by.y) && CGRectContainsPoint(CGRectInset(_discs[1 - _main].frame, -10, -10), from);
}

// The player's own pans wait to hear whether a finger here goes across.
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)recognizer shouldBeRequiredToFailByGestureRecognizer:(UIGestureRecognizer *)other {
    return recognizer == _choose && [other isKindOfClass:UIPanGestureRecognizer.class]
           && CGRectContainsPoint(CGRectInset(_discs[1 - _main].frame, -10, -10), [recognizer locationInView:self]);
}

- (void)choosing:(UIPanGestureRecognizer *)pan {
    if (pan.state == UIGestureRecognizerStateBegan) {
        _choiceFrom = _chosen;
        [_feedback prepare];
    }
    NSArray<SPTPlayerTrack *> *queue = coming();
    if (!queue.count) return;
    NSInteger to = MAX(0, MIN((NSInteger)queue.count - 1, _choiceFrom - (NSInteger)round([pan translationInView:self].x / kChoose)));
    if (to != _chosen) {
        [_feedback selectionChanged];
        [_discs[1 - _main] setSong:songOf(queue[(NSUInteger)to]) onward:to > _chosen];
        _chosen = to;
        SGSingMashupPick(to ? SGURIString(queue[(NSUInteger)to].URI) : nil);
    }
}

#pragma mark its settings

- (void)makeMenu {
    __weak typeof(self) weakSelf = self;
    UIMenu *(^choice)(NSString *, NSString *, NSString *, NSArray<NSString *> *) = ^UIMenu *(NSString *title, NSString *glyph, NSString *key, NSArray<NSString *> *names) {
        NSInteger now = SGInt(key, 0);
        NSMutableArray<UIAction *> *actions = [NSMutableArray array];
        [names enumerateObjectsUsingBlock:^(NSString *name, NSUInteger i, BOOL *stop) {
            UIAction *action = [UIAction actionWithTitle:name image:nil identifier:nil handler:^(UIAction *chosen) {
                if (SGInt(key, 0) != (NSInteger)i) SGSetInt(key, (NSInteger)i);
                [weakSelf makeMenu];
            }];
            action.state = (NSInteger)i == now ? UIMenuElementStateOn : UIMenuElementStateOff;
            [actions addObject:action];
        }];
        UIMenu *menu = [UIMenu menuWithTitle:title image:[UIImage systemImageNamed:glyph] identifier:nil options:UIMenuOptionsSingleSelection children:actions];
        menu.subtitle = now >= 0 && now < (NSInteger)names.count ? names[(NSUInteger)now] : nil;
        return menu;
    };
    UIAction *self_ = [UIAction actionWithTitle:SGL(@"Go over by itself") image:[UIImage systemImageNamed:@"infinity"] identifier:nil handler:^(UIAction *action) {
        SGSetEnabled(SGKeyStemAuto, !SGEnabled(SGKeyStemAuto));
        [weakSelf makeMenu];
    }];
    self_.state = SGEnabled(SGKeyStemAuto) ? UIMenuElementStateOn : UIMenuElementStateOff;
    self_.subtitle = SGL(@"Near the end of each song");
    _set.menu = [UIMenu menuWithTitle:SGL(@"Stem mode") children:@[
        choice(SGL(@"Transition"), @"arrow.left.arrow.right", SGKeyStemCross, @[SGL(@"Medium"), SGL(@"Short"), SGL(@"Long")]),
        choice(SGL(@"Change a part"), @"metronome", SGKeyStemSwap, @[SGL(@"On the bar"), SGL(@"On the beat"), SGL(@"At once")]),
        choice(SGL(@"Key"), @"tuningfork", SGKeyStemKey, @[SGL(@"Compatible"), SGL(@"The same"), SGL(@"Original")]),
        self_,
    ]];
}

@end

#pragma mark - in the player

static SGRStemDeck *deckIn(UIView *host) {
    return host ? objc_getAssociatedObject(host, &kDeckKey) : nil;
}

static BOOL shown(void) {
    return SGSingMashupNow() != SGSingMashupOff && !SGRPlayerLyricsOpen();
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

void SGRPlayerStemsLayout(UIView *host) {
    if (host) sg_host = host;
    SGRStemDeck *deck = deckIn(sg_host);
    if (!shown()) {
        if (deck.superview) {
            hideCovers(NO);
            [deck removeFromSuperview];
        }
        return;
    }
    CGRect area = SGRPlayerArtworkAreaIn(sg_host);
    if (CGRectIsNull(area) || area.size.height < 160) return;
    if (!deck) {
        deck = [[SGRStemDeck alloc] initWithFrame:CGRectZero];
        objc_setAssociatedObject(sg_host, &kDeckKey, deck, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    CGRect frame = CGRectInset(area, SGRSideMargin, 4);
    BOOL enters = deck.superview != sg_host;
    if (enters) {
        [UIView performWithoutAnimation:^{
            deck.frame = frame;
            [sg_host addSubview:deck];
            [deck layoutIfNeeded];
        }];
        deck.alpha = 0;
        if (!SGRReduceMotion()) deck.transform = CGAffineTransformMakeScale(0.96, 0.96);
        SGRAnimateLayout(sg_host, ^{ deck.transform = CGAffineTransformIdentity; }, nil);
        SGRAnimate(SGRMotionFade, ^{ deck.alpha = 1; }, nil);
    } else if (!CGRectEqualToRect(deck.frame, frame) && CGAffineTransformIsIdentity(deck.transform)) {
        deck.frame = frame;
    }
    hideCovers(YES);
    [deck setBare:SGRPlayerClean()];
}

void SGRPlayerStemsRefresh(void) {
    SGRStemDeck *deck = deckIn(sg_host);
    if (deck.window) [deck refresh];
}

void SGRPlayerStemsTurn(BOOL on) {
    if (on == (SGSingMashupNow() != SGSingMashupOff)) return;
    SGSingMashupTurn(on);
    SGRPlayerStemsLayout(nil);
    [sg_host setNeedsLayout];   // the slider in the title row comes and goes with it
}
