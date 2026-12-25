// The mashup's sheet (PlayerMix.h): the base's cover and the song's in two discs, one over the other, with the mashup's own
// sign where they cross. A tap there opens them into four, the vocals above, the drums below, the bass at the left and the
// melody at the right, each wearing the cover of the song it comes from. A tap or a swipe turns a disc over to the other
// song, which is heard as the next bar begins and until then its rim is dim; a finger that rests on one hears it alone.
//
// It is presented and glassed as the mix card is (PlayerMixSheet.m). Threading: main thread only.
#import "Core/SGCore.h"
#import "Core/SGGlass.h"
#import "Redesigned/Kit/SGRKit.h"
#import "Settings/SGPageStyle.h"
#import "Shared/Player/PlayerState.h"
#import "Shared/Sing/Sing.h"
#import "Shared/Sing/SGSingMix.h"
#import "Player.h"
#import "PlayerMix.h"

static const CGFloat kStage = 320, kPair = 158, kPairOff = 46, kDisc = 94, kDiscOff = 104, kMiddle = 60, kLabel = 18;
static const CGFloat kTop = 28, kGap = 14, kButton = 44, kSheet = 520;
static const NSTimeInterval kHold = 0.22, kLook = 0.1;
static const CGFloat kSwipe = 22, kLocked = 0.4;
static char kGlassKey;

// The base's cover and name, taken as it was asked for: by the time it plays another song is on.
static UIImage *sg_baseCover;
static NSString *sg_baseName;

static NSString *songName(void) {
    SPTPlayerTrack *track = SGPlayerState().track;
    return track.trackTitle;
}

void SGRPlayerMashupBegin(void) {
    sg_baseCover = SGRNowPlayingArtwork(NULL, NULL);
    sg_baseName = [songName() copy];
    SGSingMashupTurn(YES);
}

#pragma mark - a disc

@interface SGRMashupDisc : UIView <UIGestureRecognizerDelegate>
@property (nonatomic, strong) UIImage *cover;
@property (nonatomic, copy) void (^turned)(BOOL onward);
@property (nonatomic, copy) void (^holds)(BOOL down);
- (instancetype)initWithSymbol:(NSString *)symbol name:(NSString *)name;
- (void)setCover:(UIImage *)cover turning:(BOOL)turning onward:(BOOL)onward;
- (void)setRim:(UIColor *)color settled:(BOOL)settled;
@end

@implementation SGRMashupDisc {
    UIView *_face;
    UIImageView *_picture, *_glyph;
    UIView *_badge;
    UILabel *_name;
    BOOL _held;
}

// A name and a symbol make it a part's, with touches of its own; without them it is a cover alone.
- (instancetype)initWithSymbol:(NSString *)symbol name:(NSString *)name {
    if (!(self = [super initWithFrame:CGRectZero])) return nil;
    _face = [UIView new];
    _face.clipsToBounds = YES;
    _face.backgroundColor = SGRSolidGlassFill();
    _face.layer.borderWidth = 2.5;
    [self addSubview:_face];
    _picture = [UIImageView new];
    _picture.contentMode = UIViewContentModeScaleAspectFill;
    _picture.clipsToBounds = YES;
    [_face addSubview:_picture];
    if (!name) {
        self.userInteractionEnabled = NO;
        return self;
    }
    _badge = [UIView new];
    _badge.backgroundColor = [UIColor colorWithWhite:0 alpha:0.62];
    [self addSubview:_badge];
    _glyph = SGSymbolView(symbol, 14, UIImageSymbolWeightSemibold, 20);
    _glyph.tintColor = UIColor.whiteColor;
    [_badge addSubview:_glyph];
    _name = [UILabel new];
    _name.text = name;
    _name.font = SGRFont(UIFontTextStyleFootnote, UIFontWeightSemibold, UIContentSizeCategoryExtraExtraLarge);
    _name.textColor = SGRSecondary();
    _name.textAlignment = NSTextAlignmentCenter;
    [self addSubview:_name];
    UILongPressGestureRecognizer *hold = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(held:)];
    hold.minimumPressDuration = kHold;
    hold.allowableMovement = CGFLOAT_MAX;
    UIPanGestureRecognizer *swipe = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(swiped:)];
    swipe.delegate = self;
    [self addGestureRecognizer:hold];
    [self addGestureRecognizer:swipe];
    [self addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(tapped)]];
    self.isAccessibilityElement = YES;
    self.accessibilityLabel = name;
    self.accessibilityTraits = UIAccessibilityTraitButton;
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat side = self.bounds.size.width;
    _face.frame = CGRectMake(0, 0, side, side);
    _face.layer.cornerRadius = side / 2;
    _picture.frame = _face.bounds;
    _badge.frame = CGRectMake((side - 30) / 2, side - 24, 30, 30);
    _badge.layer.cornerRadius = 15;
    _glyph.center = CGPointMake(15, 15);
    _name.frame = CGRectMake(-20, side + 7, side + 40, kLabel);
}

- (void)setCover:(UIImage *)cover {
    [self setCover:cover turning:NO onward:YES];
}

- (void)setCover:(UIImage *)cover turning:(BOOL)turning onward:(BOOL)onward {
    if (cover == _cover) return;
    _cover = cover;
    if (!turning || !self.window) {
        _picture.image = cover;
        return;
    }
    UIViewAnimationOptions how = SGRReduceMotion() ? UIViewAnimationOptionTransitionCrossDissolve
        : onward ? UIViewAnimationOptionTransitionFlipFromRight : UIViewAnimationOptionTransitionFlipFromLeft;
    [UIView transitionWithView:_face duration:0.35 options:how | UIViewAnimationOptionAllowUserInteraction animations:^{ self->_picture.image = cover; } completion:nil];
}

- (void)setRim:(UIColor *)color settled:(BOOL)settled {
    UIColor *rim = [color colorWithAlphaComponent:settled ? 0.95 : 0.3];
    if (!CGColorEqualToColor(_face.layer.borderColor, rim.CGColor)) _face.layer.borderColor = rim.CGColor;
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)recognizer {
    if (![recognizer isKindOfClass:UIPanGestureRecognizer.class]) return YES;
    CGPoint by = [(UIPanGestureRecognizer *)recognizer translationInView:self];
    return !_held && fabs(by.x) > fabs(by.y);
}

// The sheet's own pan waits to hear whether a finger here goes sideways.
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)recognizer shouldBeRequiredToFailByGestureRecognizer:(UIGestureRecognizer *)other {
    return [recognizer isKindOfClass:UIPanGestureRecognizer.class] && [other isKindOfClass:UIPanGestureRecognizer.class] && other.view != self;
}

- (void)tapped {
    if (self.turned) self.turned(YES);
}

- (void)swiped:(UIPanGestureRecognizer *)swipe {
    CGFloat by = [swipe translationInView:self].x;
    if (swipe.state != UIGestureRecognizerStateEnded || fabs(by) < kSwipe) return;
    if (self.turned) self.turned(by < 0);
}

- (void)held:(UILongPressGestureRecognizer *)hold {
    BOOL down = hold.state == UIGestureRecognizerStateBegan || hold.state == UIGestureRecognizerStateChanged;
    if (down == _held) return;
    _held = down;
    SGRAnimate(SGRMotionPress, ^{ self->_face.transform = down ? CGAffineTransformMakeScale(1.08, 1.08) : CGAffineTransformIdentity; }, nil);
    if (self.holds) self.holds(down);
}

- (BOOL)accessibilityActivate {
    [self tapped];
    return YES;
}

@end

#pragma mark - the sheet

@interface SGRPlayerMashupSheet : UIViewController
@end

@implementation SGRPlayerMashupSheet {
    UILabel *_heading, *_state;
    UIView *_stage;
    SGRMashupDisc *_base, *_song;
    NSArray<SGRMashupDisc *> *_parts;   // in SGSingMixPart's order
    SGRGlyphButton *_middle;
    CAShapeLayer *_ring;
    UIButton *_again, *_stop;
    UISelectionFeedbackGenerator *_feedback;
    NSTimer *_look;
    UIColor *_lit;
    BOOL _open;
    NSInteger _soloed;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    if (SGBelowiOS26()) SGRGlassPaneIn(self.view, &kGlassKey, SGRSheetCornerRadius());
    _soloed = -1;
    _lit = SGRPlayerLitColor();
    _feedback = [UISelectionFeedbackGenerator new];
    _heading = [UILabel new];
    _heading.text = SGL(@"Mashup (beta)");
    _heading.font = SGRFont(UIFontTextStyleTitle3, UIFontWeightBold, UIContentSizeCategoryAccessibilityMedium);
    _heading.textColor = SGRPrimary();
    _heading.accessibilityTraits = UIAccessibilityTraitHeader;
    _state = [UILabel new];
    _state.font = SGRMonospacedDigitsFont(SGRFont(UIFontTextStyleFootnote, UIFontWeightRegular, UIContentSizeCategoryExtraExtraLarge));
    _state.textColor = SGRSecondary();
    _state.numberOfLines = 2;
    for (UILabel *label in @[_heading, _state]) {
        label.textAlignment = NSTextAlignmentCenter;
        [self.view addSubview:label];
    }
    _stage = [UIView new];
    [self.view addSubview:_stage];
    _song = [[SGRMashupDisc alloc] initWithSymbol:nil name:nil];
    _base = [[SGRMashupDisc alloc] initWithSymbol:nil name:nil];
    [_stage addSubview:_song];
    [_stage addSubview:_base];
    __weak typeof(self) weakSelf = self;
    NSMutableArray<SGRMashupDisc *> *parts = [NSMutableArray array];
    for (NSInteger i = 0; i < kSGSingMixParts; i++) {
        SGSingMixPart part = (SGSingMixPart)i;
        SGRMashupDisc *disc = [[SGRMashupDisc alloc] initWithSymbol:SGSingMixPartSymbol(part) name:SGSingMixPartName(part)];
        disc.turned = ^(BOOL onward) { [weakSelf turn:part onward:onward]; };
        disc.holds = ^(BOOL down) { [weakSelf solo:down ? part : -1]; };
        disc.alpha = 0;
        [_stage addSubview:disc];
        [parts addObject:disc];
    }
    _parts = parts;

    _middle = [SGRGlyphButton buttonWithSymbol:@"circle" pointSize:20 title:SGL(@"Parts")];
    _middle.glyph.image = SGRMashupSign();
    [_middle.glyph sizeToFit];
    _middle.glyph.tintColor = UIColor.whiteColor;
    _middle.backgroundColor = [UIColor colorWithWhite:0.08 alpha:0.92];
    _middle.layer.cornerRadius = kMiddle / 2;
    _middle.layer.borderWidth = 1;
    _middle.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.2].CGColor;
    _middle.onTap = ^{ [weakSelf open]; };
    [_stage addSubview:_middle];
    _ring = [CAShapeLayer layer];
    _ring.fillColor = UIColor.clearColor.CGColor;
    _ring.lineWidth = 3;
    _ring.lineCap = kCALineCapRound;
    _ring.path = [UIBezierPath bezierPathWithArcCenter:CGPointMake(kMiddle / 2, kMiddle / 2) radius:kMiddle / 2 - 1.5
                                            startAngle:-M_PI_2 endAngle:3 * M_PI_2 clockwise:YES].CGPath;
    [_middle.layer addSublayer:_ring];

    _again = [UIButton buttonWithType:UIButtonTypeSystem];
    [_again addTarget:self action:@selector(again) forControlEvents:UIControlEventTouchUpInside];
    _stop = [UIButton buttonWithType:UIButtonTypeSystem];
    [_stop addTarget:self action:@selector(stop) forControlEvents:UIControlEventTouchUpInside];
    for (UIButton *button in @[_again, _stop]) [self.view addSubview:button];
    [self refresh];
}

- (void)dealloc {
    [_look invalidate];
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    if (_look) return;
    for (NSNotificationName name in @[SGSingMashupDidChangeNotification, SGRNowPlayingArtworkDidChangeNotification]) {
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(changed) name:name object:nil];
    }
    // Which parts have been taken up is told by the sound alone, so it is looked at.
    __weak typeof(self) weakSelf = self;
    _look = [NSTimer timerWithTimeInterval:kLook repeats:YES block:^(NSTimer *timer) { [weakSelf showRims]; }];
    _look.tolerance = kLook / 10;
    [NSRunLoop.mainRunLoop addTimer:_look forMode:NSRunLoopCommonModes];
    [self refresh];
}

- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
    [self solo:-1];   // the sheet went from under the finger
    [_look invalidate];
    _look = nil;
    for (NSNotificationName name in @[SGSingMashupDidChangeNotification, SGRNowPlayingArtworkDidChangeNotification])
        [NSNotificationCenter.defaultCenter removeObserver:self name:name object:nil];
}

- (BOOL)accessibilityPerformEscape {
    [self dismissViewControllerAnimated:YES completion:nil];
    return YES;
}

#pragma mark its look

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGSize size = self.view.bounds.size;
    CGFloat inner = size.width - 2 * SGRSideMargin, y = kTop, foot = MAX(self.view.safeAreaInsets.bottom, 16);
    CGFloat heading = ceil(_heading.font.lineHeight), state = ceil(_state.font.lineHeight * 2);
    _heading.frame = CGRectMake(SGRSideMargin, y, inner, heading);
    _state.frame = CGRectMake(SGRSideMargin, y + heading + 4, inner, state);
    y += heading + 4 + state + kGap;
    CGFloat buttons = size.height - foot - kButton, room = MAX(120, buttons - kGap - y), scale = MIN(1, MIN(room, inner) / kStage);
    _stage.bounds = CGRectMake(0, 0, kStage, kStage);
    _stage.center = CGPointMake(size.width / 2, y + room / 2);
    _stage.transform = CGAffineTransformMakeScale(scale, scale);
    CGFloat each = (inner - 10) / 2;
    _again.frame = CGRectMake(SGRSideMargin, buttons, each, kButton);
    _stop.frame = CGRectMake(SGRSideMargin + each + 10, buttons, each, kButton);
    _middle.bounds = CGRectMake(0, 0, kMiddle, kMiddle);
    _middle.center = CGPointMake(kStage / 2, kStage / 2);
    [self placeDiscs];
}

- (void)placeDiscs {
    CGFloat middle = kStage / 2;
    for (SGRMashupDisc *disc in @[_base, _song]) disc.bounds = CGRectMake(0, 0, kPair, kPair);
    CGFloat off = _open ? 0 : kPairOff;
    _base.center = CGPointMake(middle - off, middle - off);
    _song.center = CGPointMake(middle + off, middle + off);
    static const CGPoint kWhere[kSGSingMixParts] = {{0, -1}, {0, 1}, {-1, 0}, {1, 0}};
    for (NSInteger i = 0; i < kSGSingMixParts; i++) {
        _parts[i].bounds = CGRectMake(0, 0, kDisc, kDisc);
        CGFloat reach = _open ? kDiscOff : 0;
        _parts[i].center = CGPointMake(middle + kWhere[i].x * reach, middle + kWhere[i].y * reach - (_open ? 8 : 0));
    }
}

static UIButtonConfiguration *look(NSString *title, UIColor *ink) {
    UIButtonConfiguration *config = [UIButtonConfiguration filledButtonConfiguration];
    config.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    config.baseBackgroundColor = SGRReduceTransparency() ? SGRSolidGlassFill() : [UIColor colorWithWhite:1 alpha:0.10];
    config.baseForegroundColor = ink;
    config.attributedTitle = [[NSAttributedString alloc] initWithString:title attributes:@{
        NSFontAttributeName: SGRFont(UIFontTextStyleSubheadline, UIFontWeightSemibold, UIContentSizeCategoryExtraExtraLarge)}];
    return config;
}

- (UIImage *)coverOf:(SGSingMixPart)part {
    return SGSingMashupFromBase(part) ? sg_baseCover : SGRNowPlayingArtwork(NULL, NULL);
}

// The sound's news come on main, the covers' too; put off a turn, so nothing here runs inside whoever posts them.
- (void)changed {
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf refresh]; });
}

- (void)refresh {
    SGSingMashupState state = SGSingMashupNow();
    BOOL on = state == SGSingMashupOn, off = state == SGSingMashupOff;
    _lit = SGRPlayerLitColor();
    // Until the next song is on, both would be the same one: its place is kept empty.
    UIImage *cover = SGRNowPlayingArtwork(NULL, NULL);
    _base.cover = off ? cover : sg_baseCover;
    BOOL another = on && ![songName() isEqualToString:sg_baseName];
    _song.cover = another ? cover : nil;
    for (NSInteger i = 0; i < kSGSingMixParts; i++) {
        SGSingMixPart part = (SGSingMixPart)i;
        _parts[i].cover = [self coverOf:part];
        _parts[i].accessibilityValue = SGSingMashupFromBase(part) ? sg_baseName : songName();
    }
    if (!on && _open) [self setOpen:NO];
    _ring.strokeColor = _lit.CGColor;
    _ring.strokeEnd = state == SGSingMashupGathering ? SGSingMashupProgress() : 0;
    _ring.opacity = state == SGSingMashupGathering ? 1 : 0;
    NSString *text;
    if (off) text = SGL(@"Takes this song as the base.");
    else if (!on) text = [NSString stringWithFormat:SGL(@"Taking the base from %@ · %.0f%%"), sg_baseName ?: @"", SGSingMashupProgress() * 100];
    else if (!another) text = SGL(@"The base is ready. Play another song.");
    else if (_open) text = SGL(@"Tap or swipe to change the song, hold to hear one alone.");
    else text = [NSString stringWithFormat:@"%@ × %@", sg_baseName ?: @"", songName() ?: @""];
    if (![_state.text isEqualToString:text]) _state.text = text;
    _again.configuration = look(off ? SGL(@"Start") : SGL(@"New base"), SGRPrimary());
    _again.enabled = state != SGSingMashupGathering;
    _stop.configuration = look(SGL(@"Stop"), off ? SGRTertiary() : UIColor.systemRedColor);
    _stop.enabled = !off;
    [self showRims];
}

- (void)showRims {
    [_base setRim:UIColor.whiteColor settled:YES];
    [_song setRim:_lit settled:_song.cover != nil];
    for (NSInteger i = 0; i < kSGSingMixParts; i++) {
        SGSingMixPart part = (SGSingMixPart)i;
        [_parts[i] setRim:SGSingMashupFromBase(part) ? UIColor.whiteColor : _lit settled:SGSingMashupSettled(part)];
        if (!_open) continue;
        CGFloat alpha = !SGSingMashupHasPart(part) || (_soloed >= 0 && _soloed != i) ? kLocked : 1;
        if (fabs(_parts[i].alpha - alpha) > 0.01) _parts[i].alpha = alpha;
    }
}

- (void)open {
    if (SGSingMashupNow() != SGSingMashupOn) return;
    [_feedback selectionChanged];
    [self setOpen:!_open];
    [self refresh];
}

- (void)setOpen:(BOOL)open {
    if (open == _open) return;
    _open = open;
    SGRAnimateLayout(_stage, ^{ [self placeDiscs]; }, nil);
    SGRAnimate(SGRMotionFade, ^{
        self->_base.alpha = self->_song.alpha = open ? 0 : 1;
        for (SGRMashupDisc *disc in self->_parts) disc.alpha = open ? 1 : 0;
    }, nil);
}

#pragma mark what it does

- (void)turn:(SGSingMixPart)part onward:(BOOL)onward {
    if (!SGSingMashupHasPart(part)) {
        [self offerParts];
        return;
    }
    [_feedback selectionChanged];
    SGSingMashupSetFromBase(part, !SGSingMashupFromBase(part));
    [_parts[part] setCover:[self coverOf:part] turning:YES onward:onward];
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
        message:SGL(@"Drums and bass on their own need Feature Beta. It is turned on in the mix, and the mashup starts over.") preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:SGL(@"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:SGL(@"Turn on") style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        SGSingMashupTurn(NO);
        SGSingMixSetBeta(YES);
        UIView *under = weakSelf.presentingViewController.view;
        [weakSelf dismissViewControllerAnimated:YES completion:^{ if (under) SGRPlayerMixPresent(under); }];
    }]];
    SGPresentDark(alert);
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)again {
    if (!SGRPlayerMixReady()) return;
    [self setOpen:NO];
    SGRPlayerMashupBegin();
    [self refresh];
}

- (void)stop {
    SGSingMashupTurn(NO);
    [self dismissViewControllerAnimated:YES completion:nil];
}

@end

void SGRPlayerMashupPresent(UIView *anchor) {
    static __weak SGRPlayerMashupSheet *up;
    if (up.presentingViewController || !anchor.window) return;
    UIViewController *top = anchor.window.rootViewController;
    while (top.presentedViewController) top = top.presentedViewController;
    if (!top || top.isBeingDismissed) return;
    SGRPlayerMixPutSliderAway();
    SGRPlayerMashupSheet *page = [SGRPlayerMashupSheet new];
    up = page;
    page.modalPresentationStyle = UIModalPresentationPageSheet;
    SGPresentDark(page);
    UISheetPresentationController *sheet = page.sheetPresentationController;
    sheet.detents = @[[UISheetPresentationControllerDetent customDetentWithIdentifier:@"mashup" resolver:^CGFloat(id<UISheetPresentationControllerDetentResolutionContext> context) {
        return MIN(kSheet, context.maximumDetentValue);
    }]];
    sheet.prefersGrabberVisible = YES;
    sheet.prefersEdgeAttachedInCompactHeight = YES;
    if (SGBelowiOS26()) sheet.preferredCornerRadius = SGRSheetCornerRadius();
    [top presentViewController:page animated:YES completion:nil];
}
