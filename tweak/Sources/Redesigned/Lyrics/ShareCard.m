// The card is drawn again on each change. Stories hands Instagram the card as a sticker over a field of its
// color, the way Spotify's own lyrics card goes there; More hands it to the system share sheet. Spotify opens
// Spotify's own share sheet for the song, friends and all, with the lines Spotify picks: it takes none from here. Its Edit lyrics
// opens Spotify's line picker, which Player/PlayerField.x turns on.
#import "Core/SGCore.h"
#import "Redesigned/Player/Player.h"
#import "ShareCard.h"

static const CGFloat kCardWidth = 360, kCardPadding = 28, kLineGap = 8, kCover = 52, kCardCorner = 20, kLogoHeight = 24, kLogoGap = 22;
static const CGFloat kSizeMin = 18, kSizeMax = 44, kSwatch = 34;

// The look last picked, kept until Spotify closes.
static CGFloat sg_size = 28;
static NSInteger sg_weight = 2, sg_alignment = 0;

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

// `sticker` rounds the corners off to clear; without it the card is square and opaque, since an app that
// flattens the picture would paint clear corners black.
static UIImage *draw(SGRShareCard *card, UIColor *paper, CGFloat size, UIFontWeight weight, NSTextAlignment alignment, BOOL sticker) {
    UIImage *artwork = card.artwork;
    UIColor *ink = inkOn(paper);
    NSMutableParagraphStyle *paragraph = [NSMutableParagraphStyle new];
    paragraph.alignment = alignment;
    NSDictionary *head = @{NSFontAttributeName: [UIFont systemFontOfSize:17 weight:UIFontWeightSemibold], NSForegroundColorAttributeName: ink};
    NSDictionary *sub = @{NSFontAttributeName: [UIFont systemFontOfSize:15], NSForegroundColorAttributeName: [ink colorWithAlphaComponent:0.8]};
    NSDictionary *body = @{NSFontAttributeName: [UIFont systemFontOfSize:size weight:weight], NSForegroundColorAttributeName: ink,
                           NSParagraphStyleAttributeName: paragraph};
    CGFloat width = kCardWidth - 2 * kCardPadding;
    // The cover, the names and the logo stay at the left: the alignment is the lines' alone.
    CGFloat headX = artwork ? kCardPadding + kCover + 12 : kCardPadding;
    CGFloat headWidth = kCardWidth - kCardPadding - headX;
    CGFloat (^height)(NSString *, NSDictionary *) = ^CGFloat(NSString *text, NSDictionary *attributes) {
        return ceil([text boundingRectWithSize:CGSizeMake(width, CGFLOAT_MAX) options:NSStringDrawingUsesLineFragmentOrigin
                                    attributes:attributes context:nil].size.height);
    };
    // Spotify's own logo, out of its asset catalog (130 x 41 on 9.2.10), in the ink; left out should a version have none.
    UIImage *logo = [[UIImage imageNamed:@"Spotify-Logo"] imageWithTintColor:ink renderingMode:UIImageRenderingModeAlwaysOriginal];
    if (logo.size.height <= 0) logo = nil;
    CGFloat total = 2 * kCardPadding + kCover + 20 - kLineGap + (logo ? kLogoGap + kLogoHeight : 0);
    for (NSString *line in card.lines) total += height(line, body) + kLineGap;
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat new];
    format.scale = 3;
    format.opaque = !sticker;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(kCardWidth, total) format:format];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        CGRect whole = CGRectMake(0, 0, kCardWidth, total);
        [paper setFill];
        if (sticker) [[UIBezierPath bezierPathWithRoundedRect:whole cornerRadius:kCardCorner] fill];
        else [context fillRect:whole];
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
        CGFloat y = kCardPadding + kCover + 20;
        for (NSString *line in card.lines) {
            CGFloat h = height(line, body);
            [line drawWithRect:CGRectMake(kCardPadding, y, width, h) options:NSStringDrawingUsesLineFragmentOrigin attributes:body context:nil];
            y += h + kLineGap;
        }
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

@implementation SGRShareCardPage {
    SGRShareCard *_card;
    UIColor *_paper;
    UIImageView *_preview;
    UISlider *_size;
    UISegmentedControl *_weight, *_alignment;
    NSArray<UIColor *> *_colors;
    NSArray<UIButton *> *_swatches;
    UIColorWell *_well;
    UIButton *_copy, *_more;
}

- (instancetype)initWithCard:(SGRShareCard *)card {
    if (!(self = [super initWithNibName:nil bundle:nil])) return nil;
    _card = card;
    _colors = @[surface(card.color, 0.70), surface(card.color, 0.30), [UIColor colorWithWhite:0.4 alpha:1], UIColor.blackColor, UIColor.whiteColor];
    _paper = _colors.firstObject;
    self.title = SGL(@"Share Lyrics");
    return self;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self.navigationController setNavigationBarHidden:NO animated:animated];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor colorWithWhite:0.09 alpha:1];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemClose target:self action:@selector(close)];

    _preview = [UIImageView new];
    _preview.contentMode = UIViewContentModeScaleAspectFit;
    for (NSNumber *axis in @[@(UILayoutConstraintAxisHorizontal), @(UILayoutConstraintAxisVertical)]) {
        // The controls take their height first and the card fits what is left.
        [_preview setContentCompressionResistancePriority:1 forAxis:axis.integerValue];
        [_preview setContentHuggingPriority:1 forAxis:axis.integerValue];
    }

    _size = [UISlider new];
    _size.minimumValue = kSizeMin;
    _size.maximumValue = kSizeMax;
    _size.value = sg_size;
    _size.minimumValueImage = [UIImage systemImageNamed:@"textformat.size.smaller"];
    _size.maximumValueImage = [UIImage systemImageNamed:@"textformat.size.larger"];
    _size.tintColor = UIColor.whiteColor;
    _size.accessibilityLabel = SGL(@"Text size");
    [_size addTarget:self action:@selector(sized) forControlEvents:UIControlEventValueChanged];

    _weight = [[UISegmentedControl alloc] initWithItems:@[weightSample(0), weightSample(1), weightSample(2), weightSample(3)]];
    _weight.selectedSegmentIndex = sg_weight;
    [_weight addTarget:self action:@selector(styled) forControlEvents:UIControlEventValueChanged];
    _alignment = [[UISegmentedControl alloc] initWithItems:@[[UIImage systemImageNamed:@"text.alignleft"], [UIImage systemImageNamed:@"text.aligncenter"],
                                                              [UIImage systemImageNamed:@"text.alignright"]]];
    _alignment.selectedSegmentIndex = sg_alignment;
    [_alignment addTarget:self action:@selector(styled) forControlEvents:UIControlEventValueChanged];
    [_alignment.widthAnchor constraintEqualToConstant:132].active = YES;
    UIStackView *text = [[UIStackView alloc] initWithArrangedSubviews:@[_weight, _alignment]];
    text.spacing = 12;

    NSMutableArray<UIButton *> *swatches = [NSMutableArray array];
    for (UIColor *color in _colors) {
        UIButton *swatch = [UIButton buttonWithType:UIButtonTypeCustom];
        swatch.backgroundColor = color;
        swatch.layer.cornerRadius = kSwatch / 2;
        swatch.accessibilityLabel = SGL(@"Color");
        [swatch.widthAnchor constraintEqualToConstant:kSwatch].active = YES;
        [swatch.heightAnchor constraintEqualToConstant:kSwatch].active = YES;
        [swatch addTarget:self action:@selector(swatched:) forControlEvents:UIControlEventTouchUpInside];
        [swatches addObject:swatch];
    }
    _swatches = swatches;
    _well = [UIColorWell new];
    _well.supportsAlpha = NO;
    _well.title = SGL(@"Color");
    [_well addTarget:self action:@selector(picked) forControlEvents:UIControlEventValueChanged];
    UIStackView *colors = [[UIStackView alloc] initWithArrangedSubviews:[swatches arrayByAddingObject:(id)_well]];
    colors.distribution = UIStackViewDistributionEqualSpacing;
    colors.alignment = UIStackViewAlignmentCenter;

    UIButton *story = [self target:@"Stories" symbol:@"camera.fill" action:@selector(story)];
    _copy = [self target:SGL(@"Copy") symbol:@"doc.on.doc.fill" action:@selector(copyCard)];
    _more = [self target:SGL(@"More") symbol:@"square.and.arrow.up" action:@selector(share)];
    NSMutableArray<UIButton *> *places = [NSMutableArray arrayWithObjects:story, _copy, nil];
    if (SGRPlayerCanShare()) [places addObject:[self target:@"Spotify" symbol:@"person.2.fill" action:@selector(original)]];
    [places addObject:_more];
    UIStackView *targets = [[UIStackView alloc] initWithArrangedSubviews:places];
    targets.distribution = UIStackViewDistributionFillEqually;
    targets.spacing = 8;

    UIStackView *all = [[UIStackView alloc] initWithArrangedSubviews:@[_preview, _size, text, colors, targets]];
    all.axis = UILayoutConstraintAxisVertical;
    all.spacing = 18;
    all.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:all];
    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [all.topAnchor constraintEqualToAnchor:safe.topAnchor constant:12],
        [all.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:20],
        [all.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-20],
        [all.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-10],
    ]];
    [self redraw];
}

- (UIButton *)target:(NSString *)title symbol:(NSString *)symbol action:(SEL)action {
    UIButtonConfiguration *look = [UIButtonConfiguration filledButtonConfiguration];
    look.title = title;
    look.image = [UIImage systemImageNamed:symbol];
    look.imagePlacement = NSDirectionalRectEdgeTop;
    look.imagePadding = 6;
    look.titleLineBreakMode = NSLineBreakByTruncatingTail;
    look.contentInsets = NSDirectionalEdgeInsetsMake(8, 4, 8, 4);
    look.titleTextAttributesTransformer = ^NSDictionary<NSAttributedStringKey, id> *(NSDictionary<NSAttributedStringKey, id> *attributes) {
        NSMutableDictionary *smaller = [attributes mutableCopy];
        smaller[NSFontAttributeName] = [UIFont systemFontOfSize:14 weight:UIFontWeightMedium];
        return smaller;
    };
    look.background.cornerRadius = 18;
    look.cornerStyle = UIButtonConfigurationCornerStyleFixed;
    look.baseBackgroundColor = [UIColor colorWithWhite:1 alpha:0.12];
    look.baseForegroundColor = UIColor.whiteColor;
    UIButton *button = [UIButton buttonWithConfiguration:look primaryAction:nil];
    [button.heightAnchor constraintEqualToConstant:70].active = YES;
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return button;
}

#pragma mark - the look

- (UIImage *)imageAsSticker:(BOOL)sticker {
    return draw(_card, _paper, sg_size, weightAt(sg_weight), alignmentAt(sg_alignment), sticker);
}

- (void)redraw {
    _preview.image = [self imageAsSticker:YES];
    [_swatches enumerateObjectsUsingBlock:^(UIButton *swatch, NSUInteger i, BOOL *stop) {
        BOOL on = self->_colors[i] == self->_paper;
        swatch.layer.borderWidth = on ? 3 : 1;
        swatch.layer.borderColor = (on ? UIColor.systemBlueColor : [UIColor colorWithWhite:1 alpha:0.3]).CGColor;
    }];
}

// Whole points only, so a drag draws the card once for each size.
- (void)sized {
    CGFloat size = round(_size.value);
    if (size == sg_size) return;
    sg_size = size;
    [self redraw];
}

- (void)styled {
    sg_weight = _weight.selectedSegmentIndex;
    sg_alignment = _alignment.selectedSegmentIndex;
    [self redraw];
}

- (void)swatched:(UIButton *)swatch {
    _paper = _colors[[_swatches indexOfObjectIdenticalTo:swatch]];
    [self redraw];
}

- (void)picked {
    if (!_well.selectedColor) return;
    _paper = _well.selectedColor;
    [self redraw];
}

#pragma mark - where it goes

- (void)close {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)copyCard {
    UIPasteboard.generalPasteboard.image = [self imageAsSticker:YES];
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

- (void)share {
    UIActivityViewController *sheet = [[UIActivityViewController alloc] initWithActivityItems:@[[self imageAsSticker:NO]] applicationActivities:nil];
    sheet.popoverPresentationController.sourceView = _more;
    [self presentViewController:sheet animated:YES completion:nil];
}

// Instagram takes the sticker and the two colors behind it from the pasteboard as its story editor opens.
// Without Instagram the system sheet comes up instead.
- (void)story {
    NSData *sticker = UIImagePNGRepresentation([self imageAsSticker:YES]);
    if (!sticker) return;
    NSURL *url = [NSURL URLWithString:[@"instagram-stories://share?source_application=" stringByAppendingString:facebookAppID()]];
    NSString *field = hex(fieldUnder(_paper));
    [UIPasteboard.generalPasteboard setItems:@[@{
        @"com.instagram.sharedSticker.stickerImage": sticker,
        @"com.instagram.sharedSticker.backgroundTopColor": field,
        @"com.instagram.sharedSticker.backgroundBottomColor": field,
    }] options:@{UIPasteboardOptionExpirationDate: [NSDate dateWithTimeIntervalSinceNow:300]}];
    [UIApplication.sharedApplication openURL:url options:@{} completionHandler:^(BOOL opened) {
        SGLog(@"lyrics: Instagram story, opened %d", opened);
        if (!opened) [self share];
    }];
}

@end
