// The sheet laid out as the Music app's: the cover and the count of lines picked at the top, each line
// a rounded row that lights when picked, and Next at the foot, which opens the card made of them (ShareCard.m).
// Both pages are clear over the sheet's own glass, which stays glass as the sheet stops short of full height.
#import <MediaPlayer/MediaPlayer.h>
#import "Core/SGCore.h"
#import "Shared/Lyrics/Lyrics.h"
#import "Shared/LyricsTranslation/LyricsTranslation.h"
#import "Shared/Player/PlayerState.h"
#import "Redesigned/Kit/SGRAccent.h"
#import "Redesigned/Kit/SGRGlass.h"
#import "Redesigned/Kit/SGRPalette.h"
#import "Redesigned/Kit/SGRTokens.h"
#import "ShareCard.h"
#import "ShareLyrics.h"

static const CGFloat kCover = 52;
// The sheet's height as a share of the most it can have: at the large detent the system draws a sheet opaque.
static const CGFloat kSheetShare = 0.92;
// UIKit moves the page under a push aside by the other 0.3 of its width.
static const CGFloat kAsideShare = 0.7;
static char kSheetGlassKey, kCloseGlassKey;

static UIImage *cover(CGFloat side) {
    MPMediaItemArtwork *artwork = MPNowPlayingInfoCenter.defaultCenter.nowPlayingInfo[MPMediaItemPropertyArtwork];
    return [artwork imageWithSize:CGSizeMake(side, side)];
}

// A line as a rounded row, brighter while it is picked.
@interface SGRShareLineCell : UITableViewCell
@property (nonatomic, readonly) UILabel *line;
@end

@implementation SGRShareLineCell {
    UIView *_pill;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)identifier {
    if (!(self = [super initWithStyle:style reuseIdentifier:identifier])) return nil;
    self.backgroundColor = UIColor.clearColor;
    self.selectionStyle = UITableViewCellSelectionStyleNone;
    _pill = [UIView new];
    _pill.layer.cornerRadius = SGRRadiusCard;
    _pill.layer.cornerCurve = kCACornerCurveContinuous;
    _pill.translatesAutoresizingMaskIntoConstraints = NO;
    _line = [UILabel new];
    _line.numberOfLines = 0;
    _line.font = [UIFont systemFontOfSize:19 weight:UIFontWeightBold];
    _line.translatesAutoresizingMaskIntoConstraints = NO;
    [self.contentView addSubview:_pill];
    [_pill addSubview:_line];
    [NSLayoutConstraint activateConstraints:@[
        [_pill.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:16],
        [_pill.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-16],
        [_pill.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:4],
        [_pill.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-4],
        [_line.leadingAnchor constraintEqualToAnchor:_pill.leadingAnchor constant:14],
        [_line.trailingAnchor constraintEqualToAnchor:_pill.trailingAnchor constant:-14],
        [_line.topAnchor constraintEqualToAnchor:_pill.topAnchor constant:12],
        [_line.bottomAnchor constraintEqualToAnchor:_pill.bottomAnchor constant:-12],
    ]];
    return self;
}

- (void)setSelected:(BOOL)selected animated:(BOOL)animated {
    [super setSelected:selected animated:animated];
    _pill.backgroundColor = [UIColor colorWithWhite:1 alpha:selected ? 0.22 : 0.08];
    _line.textColor = selected ? SGRPrimary() : SGRSecondary();
    self.accessibilityTraits = UIAccessibilityTraitButton | (selected ? UIAccessibilityTraitSelected : 0);
}
@end

@interface SGRShareLyricsSheet : UIViewController <UITableViewDataSource, UITableViewDelegate>
@property (nonatomic, copy) NSString *songTitle, *artist;
@property (nonatomic, strong) UIImage *artwork;
@property (nonatomic, strong) UIImage *cover;   // the same, larger
@property (nonatomic, strong) UIColor *color;   // the cover's, nil until it is read
@property (nonatomic, copy) NSArray<SGKaraokeLine *> *lines;
@property (nonatomic, strong) SPTPlayerTrack *track;
@property (nonatomic, copy) NSString *trackID;
@property (nonatomic) NSInteger held;   // the row to open ticked, -1 for none
@end

@implementation SGRShareLyricsSheet {
    UIView *_content;   // all the page draws, moved as one in slideAside:
    UITableView *_table;
    UILabel *_count;
    UIButton *_next;
    BOOL _placed;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self.navigationController setNavigationBarHidden:YES animated:animated];
    UIViewController *from = [self.transitionCoordinator viewControllerForKey:UITransitionContextFromViewControllerKey];
    if ([from isKindOfClass:SGRShareCardPage.class]) [self slideAside:NO];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    UIViewController *to = [self.transitionCoordinator viewControllerForKey:UITransitionContextToViewControllerKey];
    if ([to isKindOfClass:SGRShareCardPage.class]) [self slideAside:YES];
}

// With both pages clear, the card's page would be read over this one, which UIKit moves only part of the way aside: this
// one goes the rest, edge to edge with the other, also under a swipe back.
- (void)slideAside:(BOOL)away {
    if (UIAccessibilityPrefersCrossFadeTransitions()) return;
    BOOL mirrored = self.view.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
    CGFloat distance = self.view.bounds.size.width * kAsideShare;
    CGAffineTransform aside = CGAffineTransformMakeTranslation(mirrored ? distance : -distance, 0);
    UIView *content = _content;
    content.transform = away ? CGAffineTransformIdentity : aside;
    BOOL moving = [self.transitionCoordinator animateAlongsideTransition:^(id<UIViewControllerTransitionCoordinatorContext> context) {
        content.transform = away ? aside : CGAffineTransformIdentity;
    } completion:^(id<UIViewControllerTransitionCoordinatorContext> context) {
        content.transform = CGAffineTransformIdentity;
    }];
    if (!moving) content.transform = CGAffineTransformIdentity;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    _content = [[UIView alloc] initWithFrame:self.view.bounds];
    _content.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self.view addSubview:_content];

    UIImageView *art = [[UIImageView alloc] initWithImage:_artwork];
    art.layer.cornerRadius = SGRRadiusThumb;
    art.clipsToBounds = YES;
    art.hidden = !_artwork;
    [art.widthAnchor constraintEqualToConstant:kCover].active = YES;
    [art.heightAnchor constraintEqualToConstant:kCover].active = YES;
    _count = [UILabel new];
    _count.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    _count.textColor = SGRPrimary();
    UILabel *song = [UILabel new];
    song.text = [NSString stringWithFormat:@"%@ — %@", _songTitle, _artist];
    song.font = [UIFont systemFontOfSize:13];
    song.textColor = SGRSecondary();
    UIStackView *names = [[UIStackView alloc] initWithArrangedSubviews:@[_count, song]];
    names.axis = UILayoutConstraintAxisVertical;
    names.spacing = 3;
    // The Kit's glass circle with a plain button over it, as the lyrics page has its corner button (SGRKaraokeView.m).
    UIView *closeBox = [[UIView alloc] initWithFrame:CGRectMake(0, 0, SGRGlassCircleSize, SGRGlassCircleSize)];
    SGRGlassInside(closeBox, &kCloseGlassKey, SGRGlassCircleSize);
    UIButtonConfiguration *cross = [UIButtonConfiguration plainButtonConfiguration];
    cross.image = [UIImage systemImageNamed:@"xmark"];
    cross.preferredSymbolConfigurationForImage = [UIImageSymbolConfiguration configurationWithPointSize:17 weight:UIImageSymbolWeightSemibold];
    cross.baseForegroundColor = UIColor.whiteColor;
    UIButton *close = [UIButton buttonWithConfiguration:cross primaryAction:nil];
    close.frame = closeBox.bounds;
    close.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    close.accessibilityLabel = SGL(@"Close");
    [close addTarget:self action:@selector(close) forControlEvents:UIControlEventTouchUpInside];
    [closeBox addSubview:close];
    [closeBox.widthAnchor constraintEqualToConstant:SGRGlassCircleSize].active = YES;
    [closeBox.heightAnchor constraintEqualToConstant:SGRGlassCircleSize].active = YES;
    UIStackView *header = [[UIStackView alloc] initWithArrangedSubviews:@[art, names, closeBox]];
    header.alignment = UIStackViewAlignmentCenter;
    header.spacing = 12;

    _table = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
    _table.backgroundColor = UIColor.clearColor;
    _table.separatorStyle = UITableViewCellSeparatorStyleNone;
    _table.allowsMultipleSelection = YES;
    _table.dataSource = self;
    _table.delegate = self;
    [_table registerClass:SGRShareLineCell.class forCellReuseIdentifier:@"line"];

    UIButtonConfiguration *look;
    if (@available(iOS 26.0, *)) look = [UIButtonConfiguration prominentGlassButtonConfiguration];
    else look = [UIButtonConfiguration filledButtonConfiguration];
    look.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    look.baseBackgroundColor = SGRAccent();
    look.baseForegroundColor = SGRInkOnAccent(SGRAccent());
    look.attributedTitle = [[NSAttributedString alloc] initWithString:SGL(@"Next") attributes:@{
        NSFontAttributeName: [UIFont systemFontOfSize:17 weight:UIFontWeightSemibold]}];
    _next = [UIButton buttonWithConfiguration:look primaryAction:nil];
    [_next addTarget:self action:@selector(next) forControlEvents:UIControlEventTouchUpInside];

    for (UIView *view in @[header, _table, _next]) {
        view.translatesAutoresizingMaskIntoConstraints = NO;
        [_content addSubview:view];
    }
    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [header.topAnchor constraintEqualToAnchor:safe.topAnchor constant:18],
        [header.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:SGRSideMargin],
        [header.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-SGRSideMargin],
        [_table.topAnchor constraintEqualToAnchor:header.bottomAnchor constant:12],
        [_table.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_table.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [_table.bottomAnchor constraintEqualToAnchor:_next.topAnchor constant:-10],
        [_next.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:SGRSideMargin],
        [_next.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-SGRSideMargin],
        [_next.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-8],
        [_next.heightAnchor constraintEqualToConstant:50],
    ]];
    if (_held >= 0) [_table selectRowAtIndexPath:[NSIndexPath indexPathForRow:_held inSection:0] animated:NO scrollPosition:UITableViewScrollPositionNone];
    [self counted];
}

// Scrolled to the held line once the table has a size to be scrolled in.
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    if (_placed || _held < 0 || !_table.bounds.size.height) return;
    _placed = YES;
    [_table scrollToRowAtIndexPath:[NSIndexPath indexPathForRow:_held inSection:0] atScrollPosition:UITableViewScrollPositionMiddle animated:NO];
}

- (void)counted {
    NSUInteger picked = _table.indexPathsForSelectedRows.count;
    _count.text = [NSString stringWithFormat:SGL(@"Lines selected: %lu"), (unsigned long)picked];
    _next.enabled = picked > 0;
}

- (void)close {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)next {
    NSMutableArray<SGKaraokeLine *> *lines = [NSMutableArray array];
    for (NSIndexPath *path in [_table.indexPathsForSelectedRows sortedArrayUsingSelector:@selector(compare:)]) [lines addObject:_lines[path.row]];
    if (!lines.count) return;
    SGRShareCard *card = [SGRShareCard new];
    card.title = _songTitle;
    card.artist = _artist;
    card.artwork = _artwork;
    card.color = _color;
    card.cover = _cover;
    card.lines = lines;
    card.song = _lines;
    card.track = _track;
    card.trackID = _trackID;
    [self.navigationController pushViewController:[[SGRShareCardPage alloc] initWithCard:card] animated:YES];
}

- (NSInteger)tableView:(UITableView *)table numberOfRowsInSection:(NSInteger)section {
    return _lines.count;
}

- (UITableViewCell *)tableView:(UITableView *)table cellForRowAtIndexPath:(NSIndexPath *)path {
    SGRShareLineCell *cell = [table dequeueReusableCellWithIdentifier:@"line" forIndexPath:path];
    cell.line.text = SGKaraokeLineText(_lines[path.row]);
    [cell setSelected:[table.indexPathsForSelectedRows containsObject:path] animated:NO];
    return cell;
}

- (void)tableView:(UITableView *)table didSelectRowAtIndexPath:(NSIndexPath *)path {
    [self counted];
}

- (void)tableView:(UITableView *)table didDeselectRowAtIndexPath:(NSIndexPath *)path {
    [self counted];
}

@end

// The song's lines with something to share: a break between verses is an empty line or a note.
static NSArray<SGKaraokeLine *> *sharedLines(void) {
    NSMutableArray<SGKaraokeLine *> *kept = [NSMutableArray array];
    for (SGKaraokeLine *line in SGKaraokeLinesForTrack(SGKaraokePlayingTrack())) {
        NSString *text = SGKaraokeLineText(line);
        if (text.length && ![text isEqualToString:@"♪"]) [kept addObject:line];
    }
    return kept;
}

BOOL SGRShareLyricsAvailable(void) {
    return sharedLines().count > 0;
}

void SGRShareLyricsPresent(UIView *anchor, NSArray<SGKaraokeLine *> *lines, SGKaraokeLine *held) {
    if (!lines) lines = sharedLines();
    UIViewController *from = anchor.window.rootViewController;
    while (from.presentedViewController && !from.presentedViewController.isBeingDismissed) from = from.presentedViewController;
    if (!lines.count || !from) return;
    SGRShareLyricsSheet *sheet = [SGRShareLyricsSheet new];
    sheet.track = SGPlayerState().track;
    sheet.trackID = SGKaraokePlayingTrack();
    sheet.songTitle = sheet.track.trackTitle ?: @"";
    sheet.artist = sheet.track.artistName ?: @"";
    sheet.artwork = cover(300);
    sheet.cover = cover(1000) ?: sheet.artwork;
    // Copies, so a translation asked on the card does not change lines the lyrics page has already measured. The saved
    // translation goes on them here: the lines kept for the song may never have been synced, nor since the last save.
    NSArray<SGKaraokeLine *> *copies = [[NSArray alloc] initWithArray:lines copyItems:YES];
    SGLyricsSyncSavedTranslation(sheet.trackID, SGLyricsTranslationTarget(), copies);
    sheet.lines = copies;
    sheet.held = -1;
    [copies enumerateObjectsUsingBlock:^(SGKaraokeLine *line, NSUInteger i, BOOL *stop) {
        // By its time: the view's line can be a copy of the kept one, with a translation on it.
        if (held && line.start == held.start && [SGKaraokeLineText(line) isEqualToString:SGKaraokeLineText(held)]) {
            sheet.held = (NSInteger)i;
            *stop = YES;
        }
    }];
    if (sheet.artwork) {
        [SGRPalette paletteForImage:sheet.artwork request:(SGRPaletteRequest){.flow = YES} completion:^(SGRPalette *palette) {
            sheet.color = palette.flowColors.lastObject;
        }];
    }
    UINavigationController *pages = [[UINavigationController alloc] initWithRootViewController:sheet];
    pages.view.backgroundColor = UIColor.clearColor;
    // From iOS 26 the system draws a sheet's glass itself; below, the sheet gets legacy glass, one pane under both pages.
    if (SGBelowiOS26()) SGRGlassPaneIn(pages.view, &kSheetGlassKey, SGRSheetCornerRadius());
    SGPresentDark(pages);
    UISheetPresentationController *presentation = pages.sheetPresentationController;
    presentation.detents = @[[UISheetPresentationControllerDetent customDetentWithIdentifier:@"tall" resolver:^CGFloat(id<UISheetPresentationControllerDetentResolutionContext> context) {
        return context.maximumDetentValue * kSheetShare;
    }]];
    presentation.prefersGrabberVisible = YES;
    if (SGBelowiOS26()) presentation.preferredCornerRadius = SGRSheetCornerRadius();
    // Over the landscape lyrics it stays a card on the bottom edge that can be pulled down, as a meaning's sheet does.
    presentation.prefersEdgeAttachedInCompactHeight = YES;
    [from presentViewController:pages animated:YES completion:nil];
}
