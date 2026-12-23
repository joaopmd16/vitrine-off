// The sheet laid out as the Music app's: the cover and the count of lines picked at the top, each line
// a rounded row that lights when picked, and Share at the foot, which draws the card and hands it to
// the system share sheet.
#import <MediaPlayer/MediaPlayer.h>
#import "Core/SGCore.h"
#import "Shared/Lyrics/Lyrics.h"
#import "Shared/Player/PlayerState.h"
#import "ShareLyrics.h"

static const CGFloat kCardWidth = 360, kCardPadding = 28, kLineGap = 8, kCover = 52;

static UIImage *cover(void) {
    MPMediaItemArtwork *artwork = MPNowPlayingInfoCenter.defaultCenter.nowPlayingInfo[MPMediaItemPropertyArtwork];
    return [artwork imageWithSize:CGSizeMake(300, 300)];
}

static UIImage *card(UIImage *artwork, NSString *title, NSString *artist, NSArray<NSString *> *lines) {
    NSDictionary *head = @{NSFontAttributeName: [UIFont systemFontOfSize:17 weight:UIFontWeightSemibold], NSForegroundColorAttributeName: UIColor.whiteColor};
    NSDictionary *sub = @{NSFontAttributeName: [UIFont systemFontOfSize:15], NSForegroundColorAttributeName: [UIColor colorWithWhite:1 alpha:0.6]};
    NSDictionary *body = @{NSFontAttributeName: [UIFont systemFontOfSize:24 weight:UIFontWeightBold], NSForegroundColorAttributeName: UIColor.whiteColor};
    CGFloat width = kCardWidth - 2 * kCardPadding;
    CGFloat headX = artwork ? kCardPadding + kCover + 12 : kCardPadding;
    CGFloat headWidth = kCardWidth - kCardPadding - headX;
    CGFloat (^height)(NSString *, NSDictionary *) = ^CGFloat(NSString *text, NSDictionary *attributes) {
        return ceil([text boundingRectWithSize:CGSizeMake(width, CGFLOAT_MAX) options:NSStringDrawingUsesLineFragmentOrigin
                                    attributes:attributes context:nil].size.height);
    };
    CGFloat total = 2 * kCardPadding + kCover + 20;
    for (NSString *line in lines) total += height(line, body) + kLineGap;
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat new];
    format.scale = 3;
    format.opaque = YES;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(kCardWidth, total) format:format];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        [[UIColor colorWithWhite:0.11 alpha:1] setFill];
        [context fillRect:context.format.bounds];
        CGRect art = CGRectMake(kCardPadding, kCardPadding, kCover, kCover);
        if (artwork) {
            CGContextSaveGState(context.CGContext);
            [[UIBezierPath bezierPathWithRoundedRect:art cornerRadius:8] addClip];
            [artwork drawInRect:art];
            CGContextRestoreGState(context.CGContext);
        }
        NSStringDrawingOptions one = NSStringDrawingUsesLineFragmentOrigin | NSStringDrawingTruncatesLastVisibleLine;
        [title drawWithRect:CGRectMake(headX, kCardPadding + 6, headWidth, 22) options:one attributes:head context:nil];
        [artist drawWithRect:CGRectMake(headX, kCardPadding + 28, headWidth, 20) options:one attributes:sub context:nil];
        CGFloat y = kCardPadding + kCover + 20;
        for (NSString *line in lines) {
            CGFloat h = height(line, body);
            [line drawWithRect:CGRectMake(kCardPadding, y, width, h) options:NSStringDrawingUsesLineFragmentOrigin attributes:body context:nil];
            y += h + kLineGap;
        }
    }];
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
    _pill.layer.cornerRadius = 14;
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
    _pill.backgroundColor = [UIColor colorWithWhite:1 alpha:selected ? 0.22 : 0.06];
    _line.textColor = [UIColor colorWithWhite:1 alpha:selected ? 1 : 0.6];
    self.accessibilityTraits = UIAccessibilityTraitButton | (selected ? UIAccessibilityTraitSelected : 0);
}
@end

@interface SGRShareLyricsSheet : UIViewController <UITableViewDataSource, UITableViewDelegate>
@property (nonatomic, copy) NSString *songTitle, *artist;
@property (nonatomic, strong) UIImage *artwork;
@property (nonatomic, copy) NSArray<NSString *> *lines;
@property (nonatomic) NSInteger held;   // the row to open ticked, -1 for none
@end

@implementation SGRShareLyricsSheet {
    UITableView *_table;
    UILabel *_count;
    UIButton *_share;
    BOOL _placed;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor colorWithWhite:0.09 alpha:1];

    UIImageView *art = [[UIImageView alloc] initWithImage:_artwork];
    art.layer.cornerRadius = 8;
    art.clipsToBounds = YES;
    art.hidden = !_artwork;
    [art.widthAnchor constraintEqualToConstant:kCover].active = YES;
    [art.heightAnchor constraintEqualToConstant:kCover].active = YES;
    _count = [UILabel new];
    _count.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    _count.textColor = UIColor.whiteColor;
    UILabel *song = [UILabel new];
    song.text = [NSString stringWithFormat:@"%@ — %@", _songTitle, _artist];
    song.font = [UIFont systemFontOfSize:13];
    song.textColor = [UIColor colorWithWhite:1 alpha:0.6];
    UIStackView *names = [[UIStackView alloc] initWithArrangedSubviews:@[_count, song]];
    names.axis = UILayoutConstraintAxisVertical;
    names.spacing = 3;
    UIButton *close = [UIButton buttonWithType:UIButtonTypeSystem];
    [close setImage:[UIImage systemImageNamed:@"xmark.circle.fill"] forState:UIControlStateNormal];
    close.tintColor = [UIColor colorWithWhite:1 alpha:0.5];
    close.accessibilityLabel = SGL(@"Close");
    [close addTarget:self action:@selector(close) forControlEvents:UIControlEventTouchUpInside];
    [close.widthAnchor constraintEqualToConstant:44].active = YES;
    UIStackView *header = [[UIStackView alloc] initWithArrangedSubviews:@[art, names, close]];
    header.alignment = UIStackViewAlignmentCenter;
    header.spacing = 12;

    _table = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
    _table.backgroundColor = UIColor.clearColor;
    _table.separatorStyle = UITableViewCellSeparatorStyleNone;
    _table.allowsMultipleSelection = YES;
    _table.dataSource = self;
    _table.delegate = self;
    [_table registerClass:SGRShareLineCell.class forCellReuseIdentifier:@"line"];

    UIButtonConfiguration *filled = [UIButtonConfiguration filledButtonConfiguration];
    filled.title = SGL(@"Share");
    filled.image = [UIImage systemImageNamed:@"square.and.arrow.up"];
    filled.imagePadding = 8;
    filled.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    filled.baseBackgroundColor = UIColor.whiteColor;
    filled.baseForegroundColor = UIColor.blackColor;
    _share = [UIButton buttonWithConfiguration:filled primaryAction:nil];
    [_share addTarget:self action:@selector(share) forControlEvents:UIControlEventTouchUpInside];

    for (UIView *view in @[header, _table, _share]) {
        view.translatesAutoresizingMaskIntoConstraints = NO;
        [self.view addSubview:view];
    }
    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [header.topAnchor constraintEqualToAnchor:safe.topAnchor constant:18],
        [header.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:20],
        [header.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-12],
        [_table.topAnchor constraintEqualToAnchor:header.bottomAnchor constant:12],
        [_table.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_table.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [_table.bottomAnchor constraintEqualToAnchor:_share.topAnchor constant:-10],
        [_share.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:20],
        [_share.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-20],
        [_share.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-8],
        [_share.heightAnchor constraintEqualToConstant:50],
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
    _share.enabled = picked > 0;
}

- (void)close {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)share {
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    for (NSIndexPath *path in [_table.indexPathsForSelectedRows sortedArrayUsingSelector:@selector(compare:)]) [lines addObject:_lines[path.row]];
    if (!lines.count) return;
    UIActivityViewController *sheet = [[UIActivityViewController alloc] initWithActivityItems:@[card(_artwork, _songTitle, _artist, lines)] applicationActivities:nil];
    sheet.popoverPresentationController.sourceView = _share;
    [self presentViewController:sheet animated:YES completion:nil];
}

- (NSInteger)tableView:(UITableView *)table numberOfRowsInSection:(NSInteger)section {
    return _lines.count;
}

- (UITableViewCell *)tableView:(UITableView *)table cellForRowAtIndexPath:(NSIndexPath *)path {
    SGRShareLineCell *cell = [table dequeueReusableCellWithIdentifier:@"line" forIndexPath:path];
    cell.line.text = _lines[path.row];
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

void SGRShareLyricsPresent(UIView *anchor, SGKaraokeLine *held) {
    NSArray<SGKaraokeLine *> *lines = sharedLines();
    UIViewController *from = anchor.window.rootViewController;
    while (from.presentedViewController && !from.presentedViewController.isBeingDismissed) from = from.presentedViewController;
    if (!lines.count || !from) return;
    SGRShareLyricsSheet *sheet = [SGRShareLyricsSheet new];
    sheet.songTitle = SGPlayerState().track.trackTitle ?: @"";
    sheet.artist = SGPlayerState().track.artistName ?: @"";
    sheet.artwork = cover();
    NSMutableArray<NSString *> *texts = [NSMutableArray array];
    sheet.held = -1;
    for (SGKaraokeLine *line in lines) {
        // By its time: the view's line can be a copy of the kept one, with a translation on it.
        if (held && sheet.held < 0 && line.start == held.start && [SGKaraokeLineText(line) isEqualToString:SGKaraokeLineText(held)]) {
            sheet.held = (NSInteger)texts.count;
        }
        [texts addObject:SGKaraokeLineText(line)];
    }
    sheet.lines = texts;
    SGPresentDark(sheet);
    [from presentViewController:sheet animated:YES completion:nil];
}
