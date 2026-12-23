// Share Lyrics, from the redesigned player's ⋯: the song's lines in a list, any number of them ticked,
// drawn as one card and handed to the system share sheet. Spotify's own line picker is on its lyrics
// page, which the redesign covers.
#import "Core/SGCore.h"
#import "Shared/Lyrics/Lyrics.h"
#import "Shared/Player/PlayerState.h"
#import "Player.h"

static const CGFloat kCardWidth = 360, kCardPadding = 28, kLineGap = 8;

static UIImage *card(NSString *title, NSString *artist, NSArray<NSString *> *lines) {
    NSDictionary *head = @{NSFontAttributeName: [UIFont systemFontOfSize:17 weight:UIFontWeightSemibold], NSForegroundColorAttributeName: UIColor.whiteColor};
    NSDictionary *sub = @{NSFontAttributeName: [UIFont systemFontOfSize:15], NSForegroundColorAttributeName: [UIColor colorWithWhite:1 alpha:0.6]};
    NSDictionary *body = @{NSFontAttributeName: [UIFont systemFontOfSize:24 weight:UIFontWeightBold], NSForegroundColorAttributeName: UIColor.whiteColor};
    CGFloat width = kCardWidth - 2 * kCardPadding;
    CGFloat (^height)(NSString *, NSDictionary *) = ^CGFloat(NSString *text, NSDictionary *attributes) {
        return ceil([text boundingRectWithSize:CGSizeMake(width, CGFLOAT_MAX) options:NSStringDrawingUsesLineFragmentOrigin
                                    attributes:attributes context:nil].size.height);
    };
    CGFloat total = 2 * kCardPadding + height(title, head) + height(artist, sub) + 20;
    for (NSString *line in lines) total += height(line, body) + kLineGap;
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat new];
    format.scale = 3;
    format.opaque = YES;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(kCardWidth, total) format:format];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        [[UIColor colorWithWhite:0.11 alpha:1] setFill];
        [context fillRect:context.format.bounds];
        __block CGFloat y = kCardPadding;
        void (^draw)(NSString *, NSDictionary *, CGFloat) = ^(NSString *text, NSDictionary *attributes, CGFloat gap) {
            CGFloat h = height(text, attributes);
            [text drawWithRect:CGRectMake(kCardPadding, y, width, h) options:NSStringDrawingUsesLineFragmentOrigin attributes:attributes context:nil];
            y += h + gap;
        };
        draw(title, head, 0);
        draw(artist, sub, 20);
        for (NSString *line in lines) draw(line, body, kLineGap);
    }];
}

@interface SGRShareLyricsList : UITableViewController
@property (nonatomic, copy) NSString *songTitle, *artist;
@property (nonatomic, copy) NSArray<NSString *> *lines;
@end

@implementation SGRShareLyricsList

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = SGL(@"Share Lyrics");
    self.tableView.allowsMultipleSelection = YES;
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemCancel target:self action:@selector(cancel)];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemAction target:self action:@selector(share)];
    self.navigationItem.rightBarButtonItem.enabled = NO;
}

- (void)cancel {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)share {
    NSArray<NSIndexPath *> *picked = [self.tableView.indexPathsForSelectedRows sortedArrayUsingSelector:@selector(compare:)];
    if (!picked.count) return;
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    for (NSIndexPath *path in picked) [lines addObject:_lines[path.row]];
    UIActivityViewController *sheet = [[UIActivityViewController alloc] initWithActivityItems:@[card(_songTitle, _artist, lines)] applicationActivities:nil];
    sheet.popoverPresentationController.barButtonItem = self.navigationItem.rightBarButtonItem;
    [self presentViewController:sheet animated:YES completion:nil];
}

- (NSInteger)tableView:(UITableView *)table numberOfRowsInSection:(NSInteger)section {
    return _lines.count;
}

- (UITableViewCell *)tableView:(UITableView *)table cellForRowAtIndexPath:(NSIndexPath *)path {
    UITableViewCell *cell = [table dequeueReusableCellWithIdentifier:@"line"] ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"line"];
    cell.textLabel.text = _lines[path.row];
    cell.textLabel.numberOfLines = 0;
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    cell.accessoryType = [table.indexPathsForSelectedRows containsObject:path] ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
    return cell;
}

- (void)tableView:(UITableView *)table didSelectRowAtIndexPath:(NSIndexPath *)path {
    [table cellForRowAtIndexPath:path].accessoryType = UITableViewCellAccessoryCheckmark;
    self.navigationItem.rightBarButtonItem.enabled = YES;
}

- (void)tableView:(UITableView *)table didDeselectRowAtIndexPath:(NSIndexPath *)path {
    [table cellForRowAtIndexPath:path].accessoryType = UITableViewCellAccessoryNone;
    self.navigationItem.rightBarButtonItem.enabled = table.indexPathsForSelectedRows.count > 0;
}

@end

static NSArray<NSString *> *lineTexts(NSString *trackID) {
    NSMutableArray<NSString *> *texts = [NSMutableArray array];
    for (SGKaraokeLine *line in SGKaraokeLinesForTrack(trackID)) {
        NSString *text = SGKaraokeLineText(line);
        // A break between verses is kept as an empty line or a note, which is nothing to share.
        if (text.length && ![text isEqualToString:@"♪"]) [texts addObject:text];
    }
    return texts;
}

BOOL SGRShareLyricsAvailable(void) {
    return lineTexts(SGKaraokePlayingTrack()).count > 0;
}

void SGRShareLyricsPresent(UIView *anchor) {
    NSArray<NSString *> *lines = lineTexts(SGKaraokePlayingTrack());
    UIViewController *from = anchor.window.rootViewController;
    while (from.presentedViewController && !from.presentedViewController.isBeingDismissed) from = from.presentedViewController;
    if (!lines.count || !from) return;
    SGRShareLyricsList *list = [[SGRShareLyricsList alloc] initWithStyle:UITableViewStylePlain];
    list.songTitle = SGPlayerState().track.trackTitle ?: @"";
    list.artist = SGPlayerState().track.artistName ?: @"";
    list.lines = lines;
    UINavigationController *navigation = [[UINavigationController alloc] initWithRootViewController:list];
    SGPresentDark(navigation);
    [from presentViewController:navigation animated:YES completion:nil];
}
