// The page shows the story as it will look: the background, filling a 9:16 frame, and the card in the middle of it.
// Each has its own choice of a color, a photo or its song's Canvas, which plays; one strip under the frame
// changes whichever of the two is picked over it.
//
// The card is dragged and pinched in the frame, and a double tap puts it back; a picture or a video made here has it there.
// With the video in the card and behind it, both show the same moment, or, with Sync videos off, moments half a pass apart.
//
// Stories hands Instagram the card as a sticker over its background, the way Spotify's own lyrics card goes there;
// More hands both to the system share sheet as one picture or video. Spotify opens Spotify's own share sheet for the
// song, friends and all, with the lines Spotify picks: it takes none from here. Its Edit lyrics opens Spotify's line
// picker, which Player/PlayerField.x turns on.
#import <AVFoundation/AVFoundation.h>
#import "Core/SGCore.h"
#import "Settings/SGPageStyle.h"
#import "Shared/Lyrics/Lyrics.h"
#import "Shared/LyricsTranslation/LyricsTranslation.h"
#import "Shared/Player/PlayerState.h"
#import "Redesigned/Kit/SGRAccent.h"
#import "Redesigned/Kit/SGRGlass.h"
#import "Redesigned/Kit/SGRPhotoPick.h"
#import "Redesigned/Kit/SGRTokens.h"
#import "Redesigned/Player/Player.h"
#import "ShareBackgrounds.h"
#import "ShareCanvas.h"
#import "ShareCard.h"

static const CGFloat kCardWidth = 360, kCardPadding = 28, kLineGap = 8, kCover = 52, kCardCorner = 20, kLogoHeight = 24, kLogoGap = 22;
static const CGFloat kSizeMin = 18, kSizeMax = 44, kSwatch = 34;
// A translation is this much of its line's size, never under the least, and this far under it; the next line is then
// further off, so each pair reads as one.
static const CGFloat kTranslationShare = 0.78, kTranslationMin = 15, kTranslationGap = 3, kPairGap = 16;
// White text on a white photo under this much black keeps 5.7:1.
static const CGFloat kVeil = 0.6;
// A story in pixels, and the most of its width and height the card takes.
static const CGFloat kStoryWidth = 1080, kStoryHeight = 1920, kCardShare = 0.84, kCardTallest = 0.8;
static const CGFloat kThumbWidth = 36, kThumbHeight = 50, kSide = 16, kGap = 12, kTargetHeight = 62;
// Room above and below the controls inside their scroll view, which would cut off the glass's shadow.
static const CGFloat kShadowPad = 6;
static const CGFloat kPickedSide = 1440;   // a photo from the library, at most, in pixels

// The look last picked, kept until Spotify closes.
static CGFloat sg_size = 28;
static NSInteger sg_weight = 2, sg_alignment = 0;
static BOOL sg_translated;
static BOOL sg_apart;   // Sync videos off
static BOOL sg_loose;   // a card with the video goes to Instagram as a still sticker, which can be moved there
// The card's size in the frame, as a share of the size it comes with.
static const CGFloat kScaleLeast = 0.4, kScaleMost = 1.6;

@implementation SGRShareCard
@end

// The cover's hue at one brightness: nil gives a gray.
static UIColor *surface(UIColor *color, CGFloat brightness) {
    CGFloat hue = 0, saturation = 0, value = 0, alpha = 0;
    if (![color getHue:&hue saturation:&saturation brightness:&value alpha:&alpha]) saturation = 0;
    return [UIColor colorWithHue:hue saturation:MIN(saturation, 0.5) brightness:brightness alpha:1];
}

// What the card lies on in a story: a step darker than it, or lighter than a card that is nearly black.
static UIColor *fieldUnder(UIColor *paper) {
    CGFloat hue = 0, saturation = 0, value = 0, alpha = 0;
    [paper getHue:&hue saturation:&saturation brightness:&value alpha:&alpha];
    return [UIColor colorWithHue:hue saturation:saturation brightness:value < 0.15 ? value + 0.14 : value * 0.88 alpha:1];
}

// Black or white, whichever contrasts more: the two are even at a luminance of 0.18.
static UIColor *inkOn(UIColor *color) {
    CGFloat c[3] = {0, 0, 0}, alpha = 0;
    [color getRed:&c[0] green:&c[1] blue:&c[2] alpha:&alpha];
    for (int i = 0; i < 3; i++) c[i] = c[i] <= 0.04045 ? c[i] / 12.92 : pow((c[i] + 0.055) / 1.055, 2.4);
    return 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2] > 0.18 ? UIColor.blackColor : UIColor.whiteColor;
}

static NSString *hex(UIColor *color) {
    CGFloat r = 0, g = 0, b = 0, alpha = 0;
    [color getRed:&r green:&g blue:&b alpha:&alpha];
    int (^byte)(CGFloat) = ^int(CGFloat v) { return (int)lround(MIN(MAX(v, 0), 1) * 255); };
    return [NSString stringWithFormat:@"#%02X%02X%02X", byte(r), byte(g), byte(b)];
}

// Spotify's Facebook app id, which Instagram asks of an app that sends it a story: from the Info.plist, or
// the fb<id> scheme there. The last resort is the id Spotify is known by, not checked against 9.2.10.
static NSString *facebookAppID(void) {
    NSDictionary *info = NSBundle.mainBundle.infoDictionary;
    id known = info[@"FacebookAppID"];
    if ([known isKindOfClass:NSString.class] && [known length]) return known;
    if ([known isKindOfClass:NSNumber.class]) return [known stringValue];
    for (NSDictionary *type in info[@"CFBundleURLTypes"]) {
        for (NSString *scheme in type[@"CFBundleURLSchemes"]) {
            NSString *digits = [scheme hasPrefix:@"fb"] ? [scheme substringFromIndex:2] : @"";
            if (digits.length > 7 && ![digits stringByTrimmingCharactersInSet:NSCharacterSet.decimalDigitCharacterSet].length) return digits;
        }
    }
    return @"174829003346";
}

// Where a picture of `size` goes to fill `box`, its middle kept.
static CGRect filling(CGSize size, CGRect box) {
    if (size.width <= 0 || size.height <= 0) return box;
    CGFloat scale = MAX(box.size.width / size.width, box.size.height / size.height);
    CGFloat width = size.width * scale, height = size.height * scale;
    return CGRectMake(CGRectGetMidX(box) - width / 2, CGRectGetMidY(box) - height / 2, width, height);
}

// The photo under its veil, drawn once for each pick: the card is drawn again at every step of the size slider.
static UIImage *veiled(UIImage *photo) {
    CGRect whole = {CGPointZero, photo.size};
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat new];
    format.scale = photo.scale;
    format.opaque = YES;
    return [[[UIGraphicsImageRenderer alloc] initWithSize:whole.size format:format] imageWithActions:^(UIGraphicsImageRendererContext *context) {
        [photo drawInRect:whole];
        [[UIColor colorWithWhite:0 alpha:kVeil] setFill];
        UIRectFillUsingBlendMode(whole, kCGBlendModeNormal);
    }];
}

// The photo cut to a strip's thumbnail, so the strip holds no full picture.
static UIImage *thumbnail(UIImage *photo) {
    CGRect whole = CGRectMake(0, 0, kThumbWidth, kThumbHeight);
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat new];
    format.scale = 3;
    format.opaque = YES;
    return [[[UIGraphicsImageRenderer alloc] initWithSize:whole.size format:format] imageWithActions:^(UIGraphicsImageRendererContext *context) {
        [photo drawInRect:filling(photo.size, whole)];
    }];
}

// Where a card of `size` is in a story, `moved` by shares of its width and height off the middle.
static CGRect cardPlace(CGSize size, CGFloat scale, CGPoint moved) {
    if (size.width <= 0 || size.height <= 0) return CGRectZero;
    CGFloat fit = MIN(kStoryWidth * kCardShare / size.width, kStoryHeight * kCardTallest / size.height) * scale;
    CGFloat width = size.width * fit, height = size.height * fit;
    return CGRectMake((kStoryWidth - width) / 2 + moved.x * kStoryWidth, (kStoryHeight - height) / 2 + moved.y * kStoryHeight, width, height);
}

// A whole story: `photo`, or `color` without one, with `card` at `place`; nil leaves the background bare. Any thread.
static UIImage *storyPicture(UIColor *color, UIImage *photo, UIImage *card, CGRect place) {
    CGRect whole = CGRectMake(0, 0, kStoryWidth, kStoryHeight);
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat new];
    format.scale = 1;
    format.opaque = YES;
    return [[[UIGraphicsImageRenderer alloc] initWithSize:whole.size format:format] imageWithActions:^(UIGraphicsImageRendererContext *context) {
        [color setFill];
        [context fillRect:whole];
        [photo drawInRect:filling(photo.size, whole)];
        [card drawInRect:place];
    }];
}

// The Canvas's first frame, for its thumbnail and for the still that stands in for a video that could not be written.
// nil to `done` when it has none. On the main queue.
static void firstFrame(NSURL *file, void (^done)(UIImage *frame)) {
    AVAssetImageGenerator *generator = [AVAssetImageGenerator assetImageGeneratorWithAsset:[AVURLAsset URLAssetWithURL:file options:nil]];
    generator.appliesPreferredTrackTransform = YES;
    generator.maximumSize = CGSizeMake(kStoryWidth, kStoryHeight);
    [generator generateCGImageAsynchronouslyForTime:kCMTimeZero completionHandler:^(CGImageRef image, CMTime actual, NSError *error) {
        UIImage *frame = image ? [UIImage imageWithCGImage:image] : nil;
        if (!frame) SGLog(@"lyrics: no frame of the Canvas for the card: %@", SGErrorCode(error));
        dispatch_async(dispatch_get_main_queue(), ^{ done(frame); });
    }];
}

// `photo`, already veiled, takes the paper's place, and with `overVideo` the veil alone does, for the Canvas playing
// under it. `sticker` rounds the corners off to clear; without it the card is
// square and opaque, since an app that flattens the picture would paint clear corners black.
static UIImage *draw(SGRShareCard *card, UIColor *paper, UIImage *photo, CGFloat size, UIFontWeight weight, NSTextAlignment alignment,
                     BOOL translated, BOOL overVideo, BOOL sticker, CGFloat scale) {
    UIImage *artwork = card.artwork;
    UIColor *ink = photo || overVideo ? UIColor.whiteColor : inkOn(paper);
    NSMutableParagraphStyle *paragraph = [NSMutableParagraphStyle new];
    paragraph.alignment = alignment;
    NSDictionary *head = @{NSFontAttributeName: [UIFont systemFontOfSize:17 weight:UIFontWeightSemibold], NSForegroundColorAttributeName: ink};
    NSDictionary *sub = @{NSFontAttributeName: [UIFont systemFontOfSize:15], NSForegroundColorAttributeName: [ink colorWithAlphaComponent:photo || overVideo ? 0.9 : 0.8]};
    NSDictionary *body = @{NSFontAttributeName: [UIFont systemFontOfSize:size weight:weight], NSForegroundColorAttributeName: ink,
                           NSParagraphStyleAttributeName: paragraph};
    NSDictionary *under = @{NSFontAttributeName: [UIFont systemFontOfSize:MAX(round(size * kTranslationShare), kTranslationMin)],
                            NSForegroundColorAttributeName: ink, NSParagraphStyleAttributeName: paragraph};
    CGFloat width = kCardWidth - 2 * kCardPadding;
    // The cover, the names and the logo stay at the left: the alignment is the lines' alone.
    CGFloat headX = artwork ? kCardPadding + kCover + 12 : kCardPadding;
    CGFloat headWidth = kCardWidth - kCardPadding - headX;
    // Each text with where it goes, measured once.
    NSMutableArray<NSAttributedString *> *texts = [NSMutableArray array];
    NSMutableArray<NSValue *> *places = [NSMutableArray array];
    __block CGFloat y = kCardPadding + kCover + 20;
    void (^place)(NSString *, NSDictionary *) = ^(NSString *string, NSDictionary *attributes) {
        NSAttributedString *text = [[NSAttributedString alloc] initWithString:string attributes:attributes];
        CGFloat height = ceil([text boundingRectWithSize:CGSizeMake(width, CGFLOAT_MAX) options:NSStringDrawingUsesLineFragmentOrigin
                                                 context:nil].size.height);
        [texts addObject:text];
        [places addObject:[NSValue valueWithCGRect:CGRectMake(kCardPadding, y, width, height)]];
        y += height;
    };
    BOOL paired = NO;
    for (SGKaraokeLine *line in card.lines) {
        NSString *translation = translated ? line.translation : nil;
        if (texts.count) y += paired || translation.length ? kPairGap : kLineGap;
        place(SGKaraokeLineText(line) ?: @"", body);
        paired = translation.length > 0;
        if (!paired) continue;
        y += kTranslationGap;
        place(translation, under);
    }
    // Spotify's own logo, out of its asset catalog (130 x 41 on 9.2.10), in the ink; left out should a version have none.
    UIImage *logo = [[UIImage imageNamed:@"Spotify-Logo"] imageWithTintColor:ink renderingMode:UIImageRenderingModeAlwaysOriginal];
    if (logo.size.height <= 0) logo = nil;
    CGFloat total = y + (logo ? kLogoGap + kLogoHeight : 0) + kCardPadding;
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat new];
    format.scale = scale;
    format.opaque = !sticker;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(kCardWidth, total) format:format];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        CGRect whole = CGRectMake(0, 0, kCardWidth, total);
        CGContextSaveGState(context.CGContext);
        if (sticker) [[UIBezierPath bezierPathWithRoundedRect:whole cornerRadius:kCardCorner] addClip];
        if (overVideo) {
            [[UIColor colorWithWhite:0 alpha:kVeil] setFill];
            UIRectFillUsingBlendMode(whole, kCGBlendModeNormal);
        } else if (photo) {
            [photo drawInRect:filling(photo.size, whole)];
        } else {
            [paper setFill];
            [context fillRect:whole];
        }
        CGContextRestoreGState(context.CGContext);
        CGRect art = CGRectMake(kCardPadding, kCardPadding, kCover, kCover);
        if (artwork) {
            CGContextSaveGState(context.CGContext);
            [[UIBezierPath bezierPathWithRoundedRect:art cornerRadius:8] addClip];
            [artwork drawInRect:art];
            CGContextRestoreGState(context.CGContext);
        }
        NSStringDrawingOptions one = NSStringDrawingUsesLineFragmentOrigin | NSStringDrawingTruncatesLastVisibleLine;
        [card.title drawWithRect:CGRectMake(headX, kCardPadding + 6, headWidth, 22) options:one attributes:head context:nil];
        [card.artist drawWithRect:CGRectMake(headX, kCardPadding + 28, headWidth, 20) options:one attributes:sub context:nil];
        [texts enumerateObjectsUsingBlock:^(NSAttributedString *text, NSUInteger i, BOOL *stop) {
            [text drawWithRect:places[i].CGRectValue options:NSStringDrawingUsesLineFragmentOrigin context:nil];
        }];
        [logo drawInRect:CGRectMake(kCardPadding, total - kCardPadding - kLogoHeight, logo.size.width * kLogoHeight / logo.size.height, kLogoHeight)];
    }];
}

static UIFontWeight weightAt(NSInteger index) {
    const UIFontWeight weights[] = {UIFontWeightRegular, UIFontWeightSemibold, UIFontWeightBold, UIFontWeightBlack};
    return weights[MIN(MAX(index, 0), 3)];
}

static NSTextAlignment alignmentAt(NSInteger index) {
    return index == 1 ? NSTextAlignmentCenter : index == 2 ? NSTextAlignmentRight : NSTextAlignmentLeft;
}

// "Aa" in a weight, for the segment that picks it.
static UIImage *weightSample(NSInteger index) {
    NSDictionary *look = @{NSFontAttributeName: [UIFont systemFontOfSize:17 weight:weightAt(index)]};
    CGSize size = [@"Aa" sizeWithAttributes:look];
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(ceil(size.width), ceil(size.height))];
    UIImage *image = [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        [@"Aa" drawAtPoint:CGPointZero withAttributes:look];
    }];
    return [image imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

// One choice in the strip: a round color, a thumbnail, or a glyph.
typedef NS_ENUM(NSInteger, SGRShareTileKind) {
    SGRShareTileAutomatic = 0,   // the story's: a step off the card's color
    SGRShareTileColor,
    SGRShareTilePick,            // a photo from the library
    SGRShareTileCanvas,          // the song's video
    SGRShareTilePhoto,
};

@interface SGRShareTile : UIButton
@property (nonatomic) SGRShareTileKind kind;
@property (nonatomic, strong) UIColor *color;             // a color's
@property (nonatomic, strong) SGRShareBackground *photo;  // a photo's
@property (nonatomic) BOOL chosen;
+ (instancetype)tile:(SGRShareTileKind)kind label:(NSString *)label;
- (void)showPicture:(UIImage *)picture;
- (void)showGlyph:(NSString *)symbol;
@end

@implementation SGRShareTile {
    UIImageView *_picture, *_glyph;
}

+ (instancetype)tile:(SGRShareTileKind)kind label:(NSString *)label {
    SGRShareTile *tile = [self buttonWithType:UIButtonTypeCustom];
    BOOL round = kind == SGRShareTileAutomatic || kind == SGRShareTileColor;
    tile.kind = kind;
    tile.accessibilityLabel = label;
    tile.clipsToBounds = YES;
    tile.layer.cornerRadius = round ? kSwatch / 2 : 9;
    [tile.widthAnchor constraintEqualToConstant:round ? kSwatch : kThumbWidth].active = YES;
    [tile.heightAnchor constraintEqualToConstant:round ? kSwatch : kThumbHeight].active = YES;
    tile.backgroundColor = [UIColor colorWithWhite:1 alpha:0.12];
    tile.tintColor = UIColor.whiteColor;
    tile.chosen = NO;
    return tile;
}

- (UIImageView *)filled:(UIViewContentMode)mode {
    UIImageView *view = [[UIImageView alloc] initWithFrame:self.bounds];
    view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    view.contentMode = mode;   // a glyph takes the tile's tint
    [self addSubview:view];
    return view;
}

- (void)showPicture:(UIImage *)picture {
    if (!_picture) _picture = [self filled:UIViewContentModeScaleAspectFill];
    _picture.image = picture;
    if (_glyph) [self bringSubviewToFront:_glyph];
}

- (void)showGlyph:(NSString *)symbol {
    if (!_glyph) _glyph = [self filled:UIViewContentModeCenter];
    _glyph.image = [UIImage systemImageNamed:symbol withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:15 weight:UIImageSymbolWeightSemibold]];
}

- (void)setChosen:(BOOL)chosen {
    _chosen = chosen;
    self.layer.borderWidth = chosen ? 3 : 1;
    self.layer.borderColor = (chosen ? SGRAccent() : [UIColor colorWithWhite:1 alpha:0.3]).CGColor;
    self.accessibilityTraits = UIAccessibilityTraitButton | (chosen ? UIAccessibilityTraitSelected : 0);
}
@end

// A target: a plain button over the Kit's glass, as the lyrics page has its corner button (SGRKaraokeView.m). The box holds
// the glass, so the button is free to order its own subviews.
@interface SGRShareTarget : UIView
- (instancetype)initWithButton:(UIButton *)button;
@end

@implementation SGRShareTarget {
    UIView *_button;
}
static char kTargetGlassKey;

- (instancetype)initWithButton:(UIButton *)button {
    if (!(self = [super initWithFrame:CGRectZero])) return nil;
    _button = button;
    [self addSubview:button];
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    _button.frame = self.bounds;
    SGRGlassRoundedInside(self, &kTargetGlassKey, self.bounds.size, SGRRadiusCard);
}
@end

// A glass chip, tinted with the accent while on: the Lyrics page's presets (LyricsLookSettings.m).
static UIButtonConfiguration *chip(NSString *title, NSString *symbol, BOOL on) {
    UIButtonConfiguration *look;
    if (@available(iOS 26.0, *)) {
        look = on ? [UIButtonConfiguration prominentGlassButtonConfiguration] : [UIButtonConfiguration glassButtonConfiguration];
    } else {
        look = on ? [UIButtonConfiguration filledButtonConfiguration] : [UIButtonConfiguration grayButtonConfiguration];
    }
    look.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    if (on) look.baseBackgroundColor = SGRAccent();
    look.baseForegroundColor = on ? SGRInkOnAccent(SGRAccent()) : UIColor.whiteColor;
    look.contentInsets = NSDirectionalEdgeInsetsMake(0, 14, 0, 14);
    look.attributedTitle = [[NSAttributedString alloc] initWithString:title attributes:@{
        NSFontAttributeName: [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold]}];
    look.titleLineBreakMode = NSLineBreakByTruncatingTail;
    look.image = [UIImage systemImageNamed:symbol];
    look.preferredSymbolConfigurationForImage = [UIImageSymbolConfiguration configurationWithPointSize:13 weight:UIImageSymbolWeightSemibold];
    look.imagePadding = 6;
    return look;
}

@interface SGRShareCardPage () <UIGestureRecognizerDelegate>
@end

@implementation SGRShareCardPage {
    SGRShareCard *_card;
    // The card's background: the photo, or the paper without one.
    UIColor *_paper;
    SGRShareBackground *_cardPhoto;
    UIImage *_cardVeiled;   // _cardPhoto under its veil, or the Canvas's still while the card has the video
    BOOL _cardMoves;        // the Canvas plays in the card
    // The story's. Color and photo are read for their own kind alone.
    SGRShareTileKind _story;
    UIColor *_storyColor;
    SGRShareBackground *_storyPhoto;
    NSURL *_canvas;         // nil until found
    UIImage *_canvasStill;  // its first frame, nil until read

    UIView *_frame, *_holder;   // _holder has the card, and is what a drag and a pinch move
    CGFloat _scale, _pinchedFrom;
    CGPoint _moved, _draggedFrom;   // shares of the frame's width and height
    UIStackView *_videoRow;
    UIButton *_sync, *_loose;
    UIImageView *_photoView, *_preview;
    SGRShareCanvasView *_canvasView, *_cardVideo;   // the story's, and the card's under _preview
    UISegmentedControl *_part, *_weight, *_alignment;
    UIButton *_translation;
    UIMenu *_translators;   // nil when there is none to ask
    BOOL _askedTranslators, _translating;
    UIScrollView *_strip;
    UIStackView *_choices;
    NSMutableArray<SGRShareTile *> *_tiles;
    SGRShareTile *_automatic, *_canvasTile;
    UIColorWell *_well;
    UISlider *_size;
    NSArray<UIButton *> *_targets;
    UIButton *_stories, *_copy, *_more;
}

- (instancetype)initWithCard:(SGRShareCard *)card {
    if (!(self = [super initWithNibName:nil bundle:nil])) return nil;
    _card = card;
    _paper = surface(card.color, 0.70);
    _scale = 1;
    self.title = SGL(@"Share Lyrics");
    return self;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self.navigationController setNavigationBarHidden:NO animated:animated];
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

#pragma mark - the page

- (void)viewDidLoad {
    [super viewDidLoad];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemClose target:self action:@selector(close)];

    UIView *stage = [self makeStage];
    UIStackView *controls = [[UIStackView alloc] initWithArrangedSubviews:@[[self makePartRow], [self makeStrip], [self makeVideoRow], [self makeSizeRow], [self makeTextRow]]];
    controls.axis = UILayoutConstraintAxisVertical;
    controls.spacing = kGap;
    controls.translatesAutoresizingMaskIntoConstraints = NO;
    UIScrollView *scroll = [UIScrollView new];
    scroll.showsVerticalScrollIndicator = NO;
    [scroll addSubview:controls];
    UIView *targets = [self makeTargets];
    for (UIView *view in @[stage, scroll, targets]) {
        view.translatesAutoresizingMaskIntoConstraints = NO;
        [self.view addSubview:view];
    }

    // The story takes the height the controls leave. On a screen with too little for both, it keeps 240 pt and the
    // controls scroll; the targets always stay in sight.
    NSLayoutConstraint *whole = [scroll.heightAnchor constraintEqualToAnchor:controls.heightAnchor constant:2 * kShadowPad];
    NSLayoutConstraint *readable = [stage.heightAnchor constraintGreaterThanOrEqualToConstant:240];
    NSLayoutConstraint *reachable = [scroll.heightAnchor constraintGreaterThanOrEqualToConstant:kThumbHeight + 40];
    whole.priority = 800;
    readable.priority = 900;
    reachable.priority = 950;
    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        whole, readable, reachable,
        [stage.topAnchor constraintEqualToAnchor:safe.topAnchor constant:8],
        [stage.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:kSide],
        [stage.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-kSide],
        [scroll.topAnchor constraintEqualToAnchor:stage.bottomAnchor constant:kGap - kShadowPad],
        [scroll.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor],
        [controls.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor constant:kShadowPad],
        [controls.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-kShadowPad],
        [controls.leadingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.leadingAnchor],
        [controls.trailingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.trailingAnchor],
        [controls.widthAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.widthAnchor],
        [targets.topAnchor constraintEqualToAnchor:scroll.bottomAnchor constant:kGap - kShadowPad],
        [targets.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:kSide],
        [targets.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-kSide],
        [targets.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-8],
    ]];

    [self offerTranslation];
    [self offerPart];
    [self redraw];
    [self findBackgrounds];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(cameBack) name:UIApplicationDidBecomeActiveNotification object:nil];
}

// The room for the story, and the story in the middle of it.
- (UIView *)makeStage {
    UIView *stage = [UIView new];
    _frame = [UIView new];
    _frame.clipsToBounds = YES;
    _frame.layer.cornerRadius = 20;
    _frame.layer.cornerCurve = kCACornerCurveContinuous;
    _frame.layer.borderWidth = 1;   // a black story on the sheet's dark glass
    _frame.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.14].CGColor;
    _photoView = [UIImageView new];
    _photoView.contentMode = UIViewContentModeScaleAspectFill;
    _photoView.clipsToBounds = YES;
    _preview = [UIImageView new];
    _preview.contentMode = UIViewContentModeScaleAspectFit;
    [stage addSubview:_frame];
    _holder = [UIView new];
    for (UIView *view in @[_photoView, _holder, _preview]) {
        // Placed by the frame alone, whatever the size of the picture.
        for (NSNumber *axis in @[@(UILayoutConstraintAxisHorizontal), @(UILayoutConstraintAxisVertical)]) {
            [view setContentCompressionResistancePriority:1 forAxis:axis.integerValue];
            [view setContentHuggingPriority:1 forAxis:axis.integerValue];
        }
        view.translatesAutoresizingMaskIntoConstraints = NO;
        [(view == _preview ? _holder : _frame) addSubview:view];
    }
    UIPanGestureRecognizer *drag = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(dragged:)];
    UIPinchGestureRecognizer *pinch = [[UIPinchGestureRecognizer alloc] initWithTarget:self action:@selector(pinched:)];
    UITapGestureRecognizer *back = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(putBack)];
    back.numberOfTapsRequired = 2;
    for (UIGestureRecognizer *recognizer in @[drag, pinch, back]) {
        recognizer.delegate = self;
        [_frame addGestureRecognizer:recognizer];
    }
    _frame.translatesAutoresizingMaskIntoConstraints = NO;
    NSLayoutConstraint *tall = [_frame.heightAnchor constraintEqualToAnchor:stage.heightAnchor];
    tall.priority = 700;   // under the controls' own height: a stage too wide or narrow for 9:16 is not a reason to scroll them
    [NSLayoutConstraint activateConstraints:@[
        tall,
        [_frame.heightAnchor constraintLessThanOrEqualToAnchor:stage.heightAnchor],
        [_frame.widthAnchor constraintLessThanOrEqualToAnchor:stage.widthAnchor],
        [_frame.widthAnchor constraintEqualToAnchor:_frame.heightAnchor multiplier:kStoryWidth / kStoryHeight],
        [_frame.centerXAnchor constraintEqualToAnchor:stage.centerXAnchor],
        [_frame.centerYAnchor constraintEqualToAnchor:stage.centerYAnchor],
        [_photoView.topAnchor constraintEqualToAnchor:_frame.topAnchor],
        [_photoView.bottomAnchor constraintEqualToAnchor:_frame.bottomAnchor],
        [_photoView.leadingAnchor constraintEqualToAnchor:_frame.leadingAnchor],
        [_photoView.trailingAnchor constraintEqualToAnchor:_frame.trailingAnchor],
        [_holder.centerXAnchor constraintEqualToAnchor:_frame.centerXAnchor],
        [_holder.centerYAnchor constraintEqualToAnchor:_frame.centerYAnchor],
        [_holder.widthAnchor constraintEqualToAnchor:_frame.widthAnchor multiplier:kCardShare],
        [_holder.heightAnchor constraintEqualToAnchor:_frame.heightAnchor multiplier:kCardTallest],
        [_preview.topAnchor constraintEqualToAnchor:_holder.topAnchor],
        [_preview.bottomAnchor constraintEqualToAnchor:_holder.bottomAnchor],
        [_preview.leadingAnchor constraintEqualToAnchor:_holder.leadingAnchor],
        [_preview.trailingAnchor constraintEqualToAnchor:_holder.trailingAnchor],
    ]];
    return stage;
}

#pragma mark moving the card

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)recognizer shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other {
    return recognizer.view == _frame && other.view == _frame;
}

// The sheet's own pan would take a drag down for closing it.
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)recognizer shouldBeRequiredToFailByGestureRecognizer:(UIGestureRecognizer *)other {
    return [recognizer isKindOfClass:UIPanGestureRecognizer.class] && [other isKindOfClass:UIPanGestureRecognizer.class] && other.view != _frame;
}

- (void)moveHolder {
    CGSize size = _frame.bounds.size;
    _holder.transform = CGAffineTransformConcat(CGAffineTransformMakeScale(_scale, _scale),
                                                CGAffineTransformMakeTranslation(_moved.x * size.width, _moved.y * size.height));
}

- (void)dragged:(UIPanGestureRecognizer *)drag {
    CGSize size = _frame.bounds.size;
    if (size.width < 1 || size.height < 1) return;
    if (drag.state == UIGestureRecognizerStateBegan) _draggedFrom = _moved;
    CGPoint by = [drag translationInView:_frame];
    // The card's middle stays in the frame, so there is always some of it to take hold of.
    _moved = CGPointMake(MAX(-0.5, MIN(_draggedFrom.x + by.x / size.width, 0.5)), MAX(-0.5, MIN(_draggedFrom.y + by.y / size.height, 0.5)));
    // Near the middle it holds there.
    if (fabs(_moved.x) < 0.02) _moved.x = 0;
    if (fabs(_moved.y) < 0.012) _moved.y = 0;
    [self moveHolder];
}

- (void)pinched:(UIPinchGestureRecognizer *)pinch {
    if (pinch.state == UIGestureRecognizerStateBegan) _pinchedFrom = _scale;
    _scale = MAX(kScaleLeast, MIN(_pinchedFrom * pinch.scale, kScaleMost));
    [self moveHolder];
}

- (void)putBack {
    _scale = 1;
    _moved = CGPointZero;
    SGRAnimate(SGRMotionLayout, ^{ [self moveHolder]; }, nil);
}

// A row of controls, in from the page's sides: the strip alone runs out to them.
- (UIStackView *)row:(NSArray<UIView *> *)views {
    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:views];
    row.spacing = kGap;
    row.alignment = UIStackViewAlignmentCenter;
    row.layoutMarginsRelativeArrangement = YES;
    row.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(0, kSide, 0, kSide);
    return row;
}

// Which of the two the strip changes, and the translation.
- (UIView *)makePartRow {
    _part = [[UISegmentedControl alloc] initWithItems:@[SGL(@"Card"), SGL(@"Background")]];
    _part.selectedSegmentIndex = 0;
    [_part addTarget:self action:@selector(offerPart) forControlEvents:UIControlEventValueChanged];
    [_part.widthAnchor constraintGreaterThanOrEqualToConstant:170].active = YES;
    [_part setContentHuggingPriority:1 forAxis:UILayoutConstraintAxisHorizontal];

    // Its look is offerTranslation's.
    _translation = [UIButton buttonWithType:UIButtonTypeSystem];
    [_translation setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [_translation.heightAnchor constraintEqualToConstant:36].active = YES;
    [_translation addTarget:self action:@selector(translationTapped) forControlEvents:UIControlEventTouchUpInside];
    return [self row:@[_part, _translation]];
}

// What there is to choose once the Canvas plays in the card: offerVideo shows the row and its two buttons.
- (UIView *)makeVideoRow {
    _sync = [UIButton buttonWithType:UIButtonTypeSystem];
    [_sync addTarget:self action:@selector(syncTapped) forControlEvents:UIControlEventTouchUpInside];
    _loose = [UIButton buttonWithType:UIButtonTypeSystem];
    [_loose addTarget:self action:@selector(looseTapped) forControlEvents:UIControlEventTouchUpInside];
    for (UIButton *button in @[_sync, _loose]) [button.heightAnchor constraintEqualToConstant:36].active = YES;
    _videoRow = [self row:@[_sync, _loose]];
    _videoRow.distribution = UIStackViewDistributionFillProportionally;
    _videoRow.hidden = YES;
    return _videoRow;
}

- (void)offerVideo {
    BOOL both = _cardMoves && _story == SGRShareTileCanvas;
    _videoRow.hidden = !_cardMoves;
    _sync.hidden = !both;
    _sync.configuration = chip(SGL(@"Sync videos"), @"link", !sg_apart);
    _loose.configuration = chip(SGL(@"Move in Instagram"), @"hand.draw", sg_loose);
    _sync.accessibilityTraits = UIAccessibilityTraitButton | (sg_apart ? 0 : UIAccessibilityTraitSelected);
    _loose.accessibilityTraits = UIAccessibilityTraitButton | (sg_loose ? UIAccessibilityTraitSelected : 0);
    _loose.accessibilityHint = SGL(@"The card goes as a still picture you can move and resize there.");
    if (both) SGRShareCanvasSync(_canvasView, _cardVideo, sg_apart ? 0.5 : 0);
}

- (void)syncTapped {
    sg_apart = !sg_apart;
    [self offerVideo];
}

- (void)looseTapped {
    sg_loose = !sg_loose;
    [self offerVideo];
}

// The two videos start again as Spotify comes back, each by itself.
- (void)cameBack {
    [self offerVideo];
}

- (UIView *)makeStrip {
    _tiles = [NSMutableArray array];
    _choices = [UIStackView new];
    _choices.spacing = kGap;
    _choices.alignment = UIStackViewAlignmentCenter;
    _choices.translatesAutoresizingMaskIntoConstraints = NO;
    _automatic = [SGRShareTile tile:SGRShareTileAutomatic label:SGL(@"Automatic")];
    [_automatic showGlyph:@"wand.and.stars"];
    [self addTile:_automatic at:0];
    for (UIColor *color in @[_paper, surface(_card.color, 0.30), [UIColor colorWithWhite:0.4 alpha:1], UIColor.blackColor, UIColor.whiteColor]) {
        SGRShareTile *swatch = [SGRShareTile tile:SGRShareTileColor label:SGL(@"Color")];
        swatch.color = color;
        swatch.backgroundColor = color;
        [self addTile:swatch at:_choices.arrangedSubviews.count];
    }
    _well = [UIColorWell new];
    _well.supportsAlpha = NO;
    _well.title = SGL(@"Color");
    [_well addTarget:self action:@selector(picked) forControlEvents:UIControlEventValueChanged];
    [_choices addArrangedSubview:_well];
    SGRShareTile *pick = [SGRShareTile tile:SGRShareTilePick label:SGL(@"Choose photo")];
    [pick showGlyph:@"photo.on.rectangle"];
    [self addTile:pick at:_choices.arrangedSubviews.count];

    _strip = [UIScrollView new];
    _strip.showsHorizontalScrollIndicator = NO;
    _strip.alwaysBounceHorizontal = YES;
    [_strip addSubview:_choices];
    [NSLayoutConstraint activateConstraints:@[
        [_choices.topAnchor constraintEqualToAnchor:_strip.contentLayoutGuide.topAnchor],
        [_choices.bottomAnchor constraintEqualToAnchor:_strip.contentLayoutGuide.bottomAnchor],
        [_choices.leadingAnchor constraintEqualToAnchor:_strip.contentLayoutGuide.leadingAnchor constant:kSide],
        [_choices.trailingAnchor constraintEqualToAnchor:_strip.contentLayoutGuide.trailingAnchor constant:-kSide],
        [_choices.heightAnchor constraintEqualToAnchor:_strip.frameLayoutGuide.heightAnchor],
        [_strip.heightAnchor constraintEqualToConstant:kThumbHeight],
    ]];
    return _strip;
}

- (void)addTile:(SGRShareTile *)tile at:(NSUInteger)index {
    [tile addTarget:self action:@selector(tapped:) forControlEvents:UIControlEventTouchUpInside];
    [_tiles addObject:tile];
    [_choices insertArrangedSubview:tile atIndex:index];
}

- (UIView *)makeSizeRow {
    _size = [UISlider new];
    _size.minimumValue = kSizeMin;
    _size.maximumValue = kSizeMax;
    _size.value = sg_size;
    _size.minimumValueImage = [UIImage systemImageNamed:@"textformat.size.smaller"];
    _size.maximumValueImage = [UIImage systemImageNamed:@"textformat.size.larger"];
    _size.tintColor = UIColor.whiteColor;
    _size.accessibilityLabel = SGL(@"Text size");
    [_size addTarget:self action:@selector(sized) forControlEvents:UIControlEventValueChanged];
    return [self row:@[_size]];
}

- (UIView *)makeTextRow {
    _weight = [[UISegmentedControl alloc] initWithItems:@[weightSample(0), weightSample(1), weightSample(2), weightSample(3)]];
    _weight.selectedSegmentIndex = sg_weight;
    [_weight addTarget:self action:@selector(styled) forControlEvents:UIControlEventValueChanged];
    _alignment = [[UISegmentedControl alloc] initWithItems:@[[UIImage systemImageNamed:@"text.alignleft"], [UIImage systemImageNamed:@"text.aligncenter"],
                                                              [UIImage systemImageNamed:@"text.alignright"]]];
    _alignment.selectedSegmentIndex = sg_alignment;
    [_alignment addTarget:self action:@selector(styled) forControlEvents:UIControlEventValueChanged];
    [_alignment.widthAnchor constraintEqualToConstant:132].active = YES;
    return [self row:@[_weight, _alignment]];
}

- (UIView *)makeTargets {
    _stories = [self target:@"Stories" symbol:@"camera.fill" action:@selector(story)];
    _copy = [self target:SGL(@"Copy") symbol:@"doc.on.doc.fill" action:@selector(copyCard)];
    _more = [self target:SGL(@"More") symbol:@"square.and.arrow.up" action:@selector(share)];
    NSMutableArray<UIButton *> *places = [NSMutableArray arrayWithObjects:_stories, _copy, nil];
    if (SGRPlayerCanShare()) [places addObject:[self target:@"Spotify" symbol:@"person.2.fill" action:@selector(original)]];
    [places addObject:_more];
    _targets = places;
    UIStackView *targets = [UIStackView new];
    for (UIButton *place in places) {
        SGRShareTarget *target = [[SGRShareTarget alloc] initWithButton:place];
        [target.heightAnchor constraintEqualToConstant:kTargetHeight].active = YES;
        [targets addArrangedSubview:target];
    }
    targets.distribution = UIStackViewDistributionFillEqually;
    targets.spacing = 8;
    return targets;
}

- (UIButton *)target:(NSString *)title symbol:(NSString *)symbol action:(SEL)action {
    UIButtonConfiguration *look = [UIButtonConfiguration plainButtonConfiguration];
    look.title = title;
    look.image = [UIImage systemImageNamed:symbol];
    look.imagePlacement = NSDirectionalRectEdgeTop;
    look.imagePadding = 5;
    look.titleLineBreakMode = NSLineBreakByTruncatingTail;
    look.contentInsets = NSDirectionalEdgeInsetsMake(6, 4, 6, 4);
    look.titleTextAttributesTransformer = ^NSDictionary<NSAttributedStringKey, id> *(NSDictionary<NSAttributedStringKey, id> *attributes) {
        NSMutableDictionary<NSAttributedStringKey, id> *smaller = [attributes mutableCopy];
        smaller[NSFontAttributeName] = [UIFont systemFontOfSize:14 weight:UIFontWeightMedium];
        return smaller;
    };
    look.baseForegroundColor = UIColor.whiteColor;
    UIButton *button = [UIButton buttonWithConfiguration:look primaryAction:nil];
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return button;
}

#pragma mark - the backgrounds

- (void)findBackgrounds {
    SPTPlayerTrack *track = _card.track;
    if (!track) return;
    __weak SGRShareCardPage *weakSelf = self;
    SGRShareBackgroundsFor(track, _card.cover, ^BOOL { return weakSelf != nil; }, ^(SGRShareBackground *background) {
        SGRShareCardPage *page = weakSelf;
        if (page) [page addPhoto:background at:page->_choices.arrangedSubviews.count];
    });
    SGRShareCanvasFor(track, ^(NSURL *file) {
        if (file) [weakSelf foundCanvas:file];
    });
}

- (SGRShareTile *)addPhoto:(SGRShareBackground *)background at:(NSUInteger)index {
    SGRShareTile *tile = [SGRShareTile tile:SGRShareTilePhoto label:background.name];
    tile.photo = background;
    [tile showPicture:thumbnail(background.image)];
    tile.hidden = [self hides:tile];
    [self addTile:tile at:index];
    return tile;
}

// Right after the button that picks a photo, where new photos do not push it.
- (NSUInteger)afterPick {
    for (SGRShareTile *tile in _tiles) {
        if (tile.kind == SGRShareTilePick) return [_choices.arrangedSubviews indexOfObjectIdenticalTo:tile] + 1;
    }
    return _choices.arrangedSubviews.count;
}

- (void)foundCanvas:(NSURL *)file {
    _canvas = file;
    _canvasTile = [SGRShareTile tile:SGRShareTileCanvas label:SGL(@"Canvas")];
    [_canvasTile showGlyph:@"play.fill"];
    _canvasTile.hidden = [self hides:_canvasTile];
    [self addTile:_canvasTile at:[self afterPick]];
    __weak SGRShareCardPage *weakSelf = self;
    firstFrame(file, ^(UIImage *frame) {
        SGRShareCardPage *page = weakSelf;
        if (!page || !frame) return;
        page->_canvasStill = frame;
        if (page->_cardMoves) page->_cardVeiled = veiled(frame);
        [page->_canvasTile showPicture:thumbnail(frame)];
    });
}

// Automatic is the story's alone. The Canvas's still is offered to the card, and to a story only while the video itself
// is not.
- (BOOL)hides:(SGRShareTile *)tile {
    if (_part.selectedSegmentIndex == 1) return tile.photo.ofCanvas && _canvas;
    return tile.kind == SGRShareTileAutomatic;
}

// The strip for the part picked: what only a story can have goes, and the choice made for the part is ringed.
- (void)offerPart {
    BOOL story = _part.selectedSegmentIndex == 1;
    for (SGRShareTile *tile in _tiles) tile.hidden = [self hides:tile];
    _well.selectedColor = story ? _storyColor : _paper;
    _strip.contentOffset = CGPointZero;
    [self ring];
}

- (void)ring {
    BOOL story = _part.selectedSegmentIndex == 1;
    for (SGRShareTile *tile in _tiles) {
        BOOL chosen = NO;
        switch (tile.kind) {
            case SGRShareTileAutomatic: chosen = _story == SGRShareTileAutomatic; break;
            case SGRShareTileCanvas: chosen = story ? _story == SGRShareTileCanvas : _cardMoves; break;
            case SGRShareTileColor:
                chosen = story ? _story == SGRShareTileColor && tile.color == _storyColor : !_cardPhoto && !_cardMoves && tile.color == _paper;
                break;
            case SGRShareTilePhoto: chosen = tile.photo == (story ? (_story == SGRShareTilePhoto ? _storyPhoto : nil) : _cardPhoto); break;
            case SGRShareTilePick: break;
        }
        tile.chosen = chosen;
    }
}

- (void)tapped:(SGRShareTile *)tile {
    switch (tile.kind) {
        case SGRShareTilePick: [self pickPhoto]; return;
        case SGRShareTileColor: [self takeColor:tile.color]; return;
        case SGRShareTilePhoto: [self takePhoto:tile.photo]; return;
        case SGRShareTileAutomatic:
        case SGRShareTileCanvas:
            if (_part.selectedSegmentIndex == 0) {
                [self moveCard];
                return;
            }
            _story = tile.kind;
            [self showStory];
            [self ring];
            [self offerVideo];
            return;
    }
}

- (void)picked {
    if (_well.selectedColor) [self takeColor:_well.selectedColor];
}

// The Canvas plays in the card, its first frame standing in where only a picture can go.
- (void)moveCard {
    if (_cardMoves || !_canvas) return;
    _cardMoves = YES;
    _cardPhoto = nil;
    _cardVeiled = _canvasStill ? veiled(_canvasStill) : nil;
    [self redraw];
}

- (void)takeColor:(UIColor *)color {
    if (_part.selectedSegmentIndex == 1) {
        _story = SGRShareTileColor;
        _storyColor = color;
        [self showStory];
        [self ring];
        [self offerVideo];
        return;
    }
    _paper = color;
    _cardMoves = NO;
    _cardPhoto = nil;
    _cardVeiled = nil;
    [self redraw];
}

- (void)takePhoto:(SGRShareBackground *)photo {
    if (_part.selectedSegmentIndex == 1) {
        _story = SGRShareTilePhoto;
        _storyPhoto = photo;
        [self showStory];
        [self ring];
        [self offerVideo];
        return;
    }
    if (photo == _cardPhoto) return;
    _cardMoves = NO;
    _cardPhoto = photo;
    _cardVeiled = veiled(photo.image);
    [self redraw];
}

- (void)pickPhoto {
    NSURL *file = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:@"VitrineShare/background.jpg"]];
    __weak SGRShareCardPage *weakSelf = self;
    SGRPickPhoto(file, kPickedSide, self.view, ^(UIImage *image) {
        SGRRemovePhoto(file);   // the picture is in hand
        SGRShareCardPage *page = weakSelf;
        if (!page || !image) return;
        SGRShareTile *tile = [page addPhoto:[SGRShareBackground named:SGL(@"Photo") image:image] at:[page afterPick]];
        [page takePhoto:tile.photo];
    });
}

#pragma mark - the translation

- (BOOL)hasTranslation {
    for (SGKaraokeLine *line in _card.lines) if (line.translation.length) return YES;
    return NO;
}

// A switch when a picked line has a translation, a menu of the translators when none has and one can be asked, else
// nothing. The translators are looked for once: an AI translator's key is a Keychain read.
- (void)offerTranslation {
    BOOL has = [self hasTranslation], on = has && sg_translated;
    if (!has && !_askedTranslators) {
        _askedTranslators = YES;
        _translators = [self findTranslators];
    }
    _translation.hidden = !has && !_translators;
    _translation.menu = has ? nil : _translators;
    _translation.showsMenuAsPrimaryAction = !has;
    _translation.enabled = !_translating;
    UIButtonConfiguration *look = chip(SGL(@"Translation"), @"character.bubble", on);
    look.showsActivityIndicator = _translating;
    _translation.configuration = look;
    _translation.accessibilityTraits = UIAccessibilityTraitButton | (on ? UIAccessibilityTraitSelected : 0);
}

- (void)translationTapped {
    if (![self hasTranslation]) return;
    sg_translated = !sg_translated;
    [self offerTranslation];
    [self redraw];
}

// The lyrics page's own translators under the same conditions (SGRKaraokeView.m's offerExtras).
- (UIMenu *)findTranslators {
    NSString *language = SGLyricsTranslationTarget();
    if (!SGHidden(SGKeyLyricsTranslateEverySong) && !SGKaraokeInAnotherLanguage(_card.song, language)) return nil;
    NSMutableArray<UIMenuElement *> *items = [NSMutableArray array];
    __weak SGRShareCardPage *weakSelf = self;
    void (^offer)(NSString *, NSString *, NSString *, SGTranslationSource *(^)(void)) =
        ^(NSString *title, NSString *symbol, NSString *subtitle, SGTranslationSource *(^source)(void)) {
        UIAction *item = [UIAction actionWithTitle:title image:[UIImage systemImageNamed:symbol] identifier:nil
                                           handler:^(__unused UIAction *action) { [weakSelf translateBy:source()]; }];
        item.subtitle = subtitle;
        [items addObject:item];
    };
    if (SGFlag(SGKeyLyricsTranslateOnDevice, YES) && SGOnDeviceTranslation.translationAvailable) {
        offer(SGL(@"Translate on iPhone"), @"translate", nil, ^SGTranslationSource *{ return [SGTranslationSource by:SGTranslatedOnDevice model:nil made:nil]; });
    }
    if (SGFlag(SGKeyLyricsAppleIntelligence, YES) && [SGOnDeviceTranslation appleIntelligenceAvailable:language]) {
        // symbol: only where Apple Intelligence is there to translate, iOS 26 and later
        offer([NSString stringWithFormat:SGL(@"Translate with %@"), @"Apple Intelligence"], @"apple.intelligence", SGL(@"On this iPhone"),
              ^SGTranslationSource *{ return [SGTranslationSource by:SGTranslatedByAppleIntelligence model:nil made:nil]; });
    }
    if (SGAITranslatorReady()) {
        offer([NSString stringWithFormat:SGL(@"Translate with %@"), SGAITranslatorName()], @"sparkles",
              [NSString stringWithFormat:SGL(@"Sends the lyrics to %@"), SGAITranslatorRecipient()], ^SGTranslationSource *{ return SGAITranslatorSource(); });
    }
    return items.count ? [UIMenu menuWithChildren:items] : nil;
}

// The whole song goes, for the sense, and is saved as the lyrics page saves it, also when this page has closed meanwhile.
- (void)translateBy:(SGTranslationSource *)source {
    if (_translating) return;
    _translating = YES;
    [self offerTranslation];
    NSArray<SGKaraokeLine *> *song = _card.song;
    NSString *track = _card.trackID, *language = SGLyricsTranslationTarget();
    __weak SGRShareCardPage *weakSelf = self;
    void (^take)(NSArray<NSString *> *) = ^(NSArray<NSString *> *translations) {
        [song enumerateObjectsUsingBlock:^(SGKaraokeLine *line, NSUInteger i, BOOL *stop) {
            if (i >= translations.count || !translations[i].length || line.translation.length) return;
            line.translation = translations[i];
            line.translationMade = YES;
        }];
        if (translations) SGLyricsSaveTranslation(track, language, song, source, nil);
    };
    void (^done)(NSArray<NSString *> *, NSString *) = ^(NSArray<NSString *> *translations, NSString *error) {
        take(translations);
        [weakSelf translated:error by:source];
    };
    if (![source.by isEqualToString:SGTranslatedOnDevice] && ![source.by isEqualToString:SGTranslatedByAppleIntelligence]) {
        SGLyricsTranslateWithAI(track, song, language, done);
        return;
    }
    NSMutableArray<NSString *> *texts = [NSMutableArray arrayWithCapacity:song.count];
    for (SGKaraokeLine *line in song) [texts addObject:line.translation.length ? @"" : SGKaraokeLineText(line) ?: @""];
    if ([source.by isEqualToString:SGTranslatedOnDevice]) {
        [SGOnDeviceTranslation translate:texts to:language from:self.view done:done];
    } else {
        [SGOnDeviceTranslation translateWithAppleIntelligence:texts to:language song:SGLyricsSongName(track) progress:take done:done];
    }
}

- (void)translated:(NSString *)error by:(SGTranslationSource *)source {
    _translating = NO;
    if ([self hasTranslation]) sg_translated = YES;
    [self offerTranslation];
    [self redraw];
    if (!error || !self.viewIfLoaded.window) return;
    if (![source.by isEqualToString:SGTranslatedOnDevice] || ![error hasPrefix:@"Download "]) {
        SGShowNotice(self, SGLyricsErrorTitle(error), error);
        return;
    }
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:SGLyricsErrorTitle(error) message:error preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:SGL(@"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:SGL(@"Open Settings") style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *action) { [SGOnDeviceTranslation openTranslateSettings]; }]];
    SGPresentDark(alert);
    [self presentViewController:alert animated:YES completion:nil];
}

#pragma mark - the look

- (UIImage *)cardAsSticker:(BOOL)sticker scale:(CGFloat)scale {
    return draw(_card, _paper, _cardVeiled, sg_size, weightAt(sg_weight), alignmentAt(sg_alignment), sg_translated, NO, sticker, scale);
}

// The card with nothing but its veil behind the lyrics, for the video to show through.
- (UIImage *)cardOverVideo:(CGFloat)scale {
    return draw(_card, _paper, nil, sg_size, weightAt(sg_weight), alignmentAt(sg_alignment), sg_translated, YES, YES, scale);
}

// At 2x: the card is about half its size here, so it is still sharper than the screen.
- (void)showCard {
    _preview.image = _cardMoves ? [self cardOverVideo:2] : [self cardAsSticker:YES scale:2];
    if (!_cardMoves) {
        [_cardVideo removeFromSuperview];
        _cardVideo = nil;
        return;
    }
    if (!_cardVideo) {
        _cardVideo = [[SGRShareCanvasView alloc] initWithFile:_canvas];
        [_holder insertSubview:_cardVideo belowSubview:_preview];
    }
    [self placeCardVideo];
}

// Right under the card, which its own view fits into a box.
- (void)placeCardVideo {
    CGSize card = _preview.image.size;
    if (!_cardVideo || card.width <= 0 || card.height <= 0) return;
    [_frame layoutIfNeeded];
    [_holder layoutIfNeeded];
    CGRect box = _preview.frame;
    CGFloat fit = MIN(box.size.width / card.width, box.size.height / card.height);
    CGFloat width = card.width * fit, height = card.height * fit;
    _cardVideo.frame = CGRectMake(CGRectGetMidX(box) - width / 2, CGRectGetMidY(box) - height / 2, width, height);
    _cardVideo.layer.cornerRadius = kCardCorner * fit;
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [self placeCardVideo];
    [self moveHolder];
}

// The story's color: the one picked, or a step off the card's.
- (UIColor *)field {
    return _story == SGRShareTileColor ? _storyColor : fieldUnder(_paper);
}

- (void)redraw {
    [self showCard];
    _automatic.backgroundColor = fieldUnder(_paper);
    _automatic.tintColor = inkOn(_automatic.backgroundColor);
    [self showStory];
    [self ring];
    [self offerVideo];
}

- (void)showStory {
    _frame.backgroundColor = [self field];
    _photoView.image = _story == SGRShareTilePhoto ? _storyPhoto.image : nil;
    if (_story == SGRShareTileCanvas && _canvas) {
        if (_canvasView) return;
        _canvasView = [[SGRShareCanvasView alloc] initWithFile:_canvas];
        _canvasView.frame = _frame.bounds;
        _canvasView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [_frame insertSubview:_canvasView belowSubview:_holder];
    } else {
        [_canvasView removeFromSuperview];
        _canvasView = nil;
    }
}

// Whole points only, so a drag draws the card once for each size.
- (void)sized {
    CGFloat size = round(_size.value);
    if (size == sg_size) return;
    sg_size = size;
    [self showCard];
}

- (void)styled {
    sg_weight = _weight.selectedSegmentIndex;
    sg_alignment = _alignment.selectedSegmentIndex;
    [self showCard];
}

#pragma mark - where it goes

- (void)close {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)copyCard {
    UIPasteboard.generalPasteboard.image = [self cardAsSticker:YES scale:3];
    [self title:SGL(@"Copied") symbol:@"checkmark"];
    __weak SGRShareCardPage *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 1.5 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        [weakSelf title:SGL(@"Copy") symbol:@"doc.on.doc.fill"];
    });
}

- (void)title:(NSString *)title symbol:(NSString *)symbol {
    UIButtonConfiguration *look = _copy.configuration;
    look.title = title;
    look.image = [UIImage systemImageNamed:symbol];
    _copy.configuration = look;
}

// This sheet goes first: Spotify's comes up from the player, which can present nothing while it is up.
- (void)original {
    [self.presentingViewController dismissViewControllerAnimated:YES completion:^{ SGRPlayerShare(); }];
}

// A spinner on `button` and the page taking no tap, until it is called with nil: a picker opened meanwhile would keep
// the sheet at the end from coming up. Close, in the bar, still works.
- (void)busy:(UIButton *)button {
    self.view.userInteractionEnabled = button == nil;
    for (UIButton *target in _targets) {
        UIButtonConfiguration *look = target.configuration;
        look.showsActivityIndicator = target == button;
        target.configuration = look;
        target.enabled = button == nil;
    }
}

// The page is still there to send from: it can be closed while a video is written.
- (BOOL)inSight {
    return self.viewIfLoaded.window != nil;
}

- (void)sayStill:(void (^)(void))next {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:SGL(@"Could not make the video") message:SGL(@"A still picture is used instead.")
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:SGL(@"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:SGL(@"OK") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) { next(); }]];
    SGPresentDark(alert);
    [self presentViewController:alert animated:YES completion:nil];
}

// The whole story as a video, with the card in it: the Canvas is the card's background, the story's, or both's.
- (void)writeWhole:(void (^)(NSURL *video))done {
    UIImage *photo = _story == SGRShareTilePhoto ? _storyPhoto.image : nil;
    UIImage *backdrop = _story == SGRShareTileCanvas ? nil : storyPicture([self field], photo, nil, CGRectZero);
    UIImage *card = _cardMoves ? [self cardOverVideo:3] : [self cardAsSticker:YES scale:3];
    SGRShareCanvasWrite(_canvas, backdrop, card, cardPlace(card.size, _scale, _moved), _cardMoves ? kCardCorner / kCardWidth : -1,
                        !backdrop && sg_apart ? 0.5 : 0, done);
}

// The picture behind the card, where the video could not be made or is not wanted.
- (UIImage *)storyStill {
    return _story == SGRShareTilePhoto ? _storyPhoto.image : _story == SGRShareTileCanvas ? _canvasStill : nil;
}

// The card alone over a background no one picked and in a place no one moved it from; else the whole story.
- (void)share {
    if (_story == SGRShareTileAutomatic && !_cardMoves && _scale == 1 && CGPointEqualToPoint(_moved, CGPointZero)) {
        [self hand:[self cardAsSticker:NO scale:3] file:nil];
        return;
    }
    UIImage *card = [self cardAsSticker:YES scale:3];
    CGRect place = cardPlace(card.size, _scale, _moved);
    UIColor *field = [self field];
    if (_story != SGRShareTileCanvas && !_cardMoves) {
        [self hand:storyPicture(field, _story == SGRShareTilePhoto ? _storyPhoto.image : nil, card, place) file:nil];
        return;
    }
    [self busy:_more];
    __weak SGRShareCardPage *weakSelf = self;
    [self writeWhole:^(NSURL *video) {
        SGRShareCardPage *page = weakSelf;
        [page busy:nil];
        if (![page inSight]) {
            if (video) [NSFileManager.defaultManager removeItemAtURL:video error:nil];
            return;
        }
        if (video) {
            [page hand:video file:video];
            return;
        }
        UIImage *still = [page storyStill];
        [page sayStill:^{ [weakSelf hand:storyPicture(field, still, card, place) file:nil]; }];
    }];
}

// The system share sheet with `item`; `file`, when it is one, is deleted if the sheet is closed without a pick. Whatever
// took it may read it later (Copy leaves its address on the pasteboard), so ShareCanvas.m clears it away then.
- (void)hand:(id)item file:(NSURL *)file {
    UIActivityViewController *sheet = [[UIActivityViewController alloc] initWithActivityItems:@[item] applicationActivities:nil];
    if (file) {
        sheet.completionWithItemsHandler = ^(UIActivityType type, BOOL completed, NSArray *returned, NSError *error) {
            if (!type && !completed) [NSFileManager.defaultManager removeItemAtURL:file error:nil];
        };
    }
    sheet.popoverPresentationController.sourceView = _more;
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)story {
    UIImage *card = [self cardAsSticker:YES scale:3];
    UIColor *field = [self field];
    BOOL whole = _cardMoves && !sg_loose;
    if (_story != SGRShareTileCanvas && !whole) {
        [self send:card photo:_story == SGRShareTilePhoto ? _storyPhoto.image : nil video:nil field:field];
        return;
    }
    [self busy:_stories];
    __weak SGRShareCardPage *weakSelf = self;
    void (^written)(NSURL *) = ^(NSURL *video) {
        SGRShareCardPage *page = weakSelf;
        [page busy:nil];
        if (![page inSight]) {
            if (video) [NSFileManager.defaultManager removeItemAtURL:video error:nil];
            return;
        }
        if (video) {
            [page send:whole ? nil : card photo:nil video:video field:field];
            return;
        }
        UIImage *still = [page storyStill];
        [page sayStill:^{ [weakSelf send:card photo:still video:nil field:field]; }];
    };
    // A sticker is a still picture, so a card with a video in it goes as part of the story, unless Move in Instagram has
    // it go still. Else the Canvas goes bare, and
    // Instagram gets the card beside it, as a sticker that can be moved.
    if (whole) [self writeWhole:written];
    else SGRShareCanvasWrite(_canvas, nil, nil, CGRectZero, -1, 0, written);
}

// Instagram takes the sticker and what is behind it from the pasteboard as its story editor opens: a video, a
// picture, or two colors. No sticker with a nil `card`, which the video has in it. Without Instagram the system sheet comes up instead.
- (void)send:(UIImage *)card photo:(UIImage *)photo video:(NSURL *)video field:(UIColor *)field {
    [self busy:_stories];
    // Where a tap on the story's "Listen on Spotify" goes; without it Spotify opens at Home.
    NSString *uri = SGURIString(_card.track.URI), *kind = @"spotify:track:";
    NSString *link = [uri hasPrefix:kind] ? [@"https://open.spotify.com/track/" stringByAppendingString:[uri substringFromIndex:kind.length]] : nil;
    __weak SGRShareCardPage *weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSMutableDictionary<NSString *, id> *item = [NSMutableDictionary dictionary];
        if (card) item[@"com.instagram.sharedSticker.stickerImage"] = UIImagePNGRepresentation(card);
        if (link) item[@"com.instagram.sharedSticker.contentURL"] = link;
        if (video) {
            item[@"com.instagram.sharedSticker.backgroundVideo"] = [NSData dataWithContentsOfURL:video];
            [NSFileManager.defaultManager removeItemAtURL:video error:nil];
        } else if (photo) {
            item[@"com.instagram.sharedSticker.backgroundImage"] = UIImageJPEGRepresentation(storyPicture(field, photo, nil, CGRectZero), 0.9);
        }
        if (!item[@"com.instagram.sharedSticker.backgroundVideo"] && !item[@"com.instagram.sharedSticker.backgroundImage"]) {
            item[@"com.instagram.sharedSticker.backgroundTopColor"] = hex(field);
            item[@"com.instagram.sharedSticker.backgroundBottomColor"] = hex(field);
        }
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf openStory:item]; });
    });
}

- (void)openStory:(NSDictionary<NSString *, id> *)item {
    [self busy:nil];
    if (![self inSight]) return;
    if (!item[@"com.instagram.sharedSticker.stickerImage"] && !item[@"com.instagram.sharedSticker.backgroundVideo"]) return;
    NSURL *url = [NSURL URLWithString:[@"instagram-stories://share?source_application=" stringByAppendingString:facebookAppID()]];
    [UIPasteboard.generalPasteboard setItems:@[item] options:@{UIPasteboardOptionExpirationDate: [NSDate dateWithTimeIntervalSinceNow:300]}];
    __weak SGRShareCardPage *weakSelf = self;
    [UIApplication.sharedApplication openURL:url options:@{} completionHandler:^(BOOL opened) {
        SGLog(@"lyrics: Instagram story, opened %d", opened);
        if (!opened) [weakSelf share];
    }];
}

@end
