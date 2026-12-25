// About > Storage: what the mod keeps on this iPhone and what Spotify does, and the button that gives back what comes again by
// itself: videos, lock screen clips, stories made for sharing and the copies of the voice models iOS makes for its chips,
// which it leaves behind at every new install. Saved lyrics and translations are small and have rows of their own to
// delete them; the songs downloaded in Spotify are never touched.
//
// Sizes are read off the main thread as the page opens and after something was deleted. Threading: main, but for that.
#import "Core/SGCore.h"
#import "Core/SGGlass.h"
#import "Settings/SGPageStyle.h"
#import "Shared/ModelDownload/SGModelStore.h"
#import "Shared/Sing/Sing.h"
#import "About.h"

typedef struct { long long models, videos, words, copies, spotify; } Sizes;
static Sizes sg_sizes;
static BOOL sg_measured;
static NSUInteger sg_asked;

static NSURL *folderIn(NSSearchPathDirectory directory) {
    return [NSFileManager.defaultManager URLsForDirectory:directory inDomains:NSUserDomainMask].firstObject;
}

static long long sizeOf(NSURL *url) {
    long long total = 0;
    NSArray<NSURLResourceKey> *keys = @[NSURLTotalFileAllocatedSizeKey];
    NSDictionary<NSURLResourceKey, id> *own = [url resourceValuesForKeys:keys error:nil];
    total += [own[NSURLTotalFileAllocatedSizeKey] longLongValue];
    for (NSURL *file in [NSFileManager.defaultManager enumeratorAtURL:url includingPropertiesForKeys:keys options:0 errorHandler:nil]) {
        @autoreleasepool {
            NSNumber *size = nil;
            [file getResourceValue:&size forKey:NSURLTotalFileAllocatedSizeKey error:nil];
            total += size.longLongValue;
        }
    }
    return total;
}

static long long sizeOfAll(NSArray<NSURL *> *urls) {
    long long total = 0;
    for (NSURL *url in urls) total += sizeOf(url);
    return total;
}

// What comes again by itself when it is next wanted. The catalog's answers beside the covers' videos stay: they are small.
static NSArray<NSURL *> *videos(void) {
    NSFileManager *files = NSFileManager.defaultManager;
    NSURL *caches = folderIn(NSCachesDirectory), *temporary = [NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES];
    NSMutableArray<NSURL *> *found = [NSMutableArray array];
    for (NSURL *file in [files contentsOfDirectoryAtURL:[caches URLByAppendingPathComponent:@"Vitrine/Motion"] includingPropertiesForKeys:nil options:0 error:nil]) {
        if (![file.pathExtension isEqualToString:@"plist"]) [found addObject:file];
    }
    [found addObjectsFromArray:[files contentsOfDirectoryAtURL:[caches URLByAppendingPathComponent:@"Vitrine/LyricsClips"] includingPropertiesForKeys:nil options:0 error:nil] ?: @[]];
    for (NSURL *file in [files contentsOfDirectoryAtURL:temporary includingPropertiesForKeys:nil options:0 error:nil]) {
        if ([file.lastPathComponent hasPrefix:@"VitrineShare"]) [found addObject:file];
    }
    return found;
}

// The compiled copies Core ML keeps of a model for the Neural Engine (com.apple.e5rt.e5bundlecache), in Caches or in the
// app's own folder there. A model in memory runs on without them, and they are made again at the next load.
static NSArray<NSURL *> *modelCopies(void) {
    NSFileManager *files = NSFileManager.defaultManager;
    NSURL *caches = folderIn(NSCachesDirectory);
    NSMutableArray<NSURL *> *found = [NSMutableArray array];
    NSArray<NSURL *> *places = @[caches, [caches URLByAppendingPathComponent:NSBundle.mainBundle.bundleIdentifier ?: @"" isDirectory:YES]];
    for (NSURL *place in places) {
        for (NSURL *file in [files contentsOfDirectoryAtURL:place includingPropertiesForKeys:nil options:0 error:nil]) {
            if ([file.lastPathComponent hasPrefix:@"com.apple.e5rt"]) [found addObject:file];
        }
    }
    return found;
}

static void measure(void) {
    NSUInteger asked = ++sg_asked;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSURL *caches = folderIn(NSCachesDirectory), *support = folderIn(NSApplicationSupportDirectory);
        Sizes sizes = {0};
        sizes.models = sizeOf([support URLByAppendingPathComponent:@"Vitrine/Sing"]);
        sizes.videos = sizeOfAll(videos());
        sizes.words = sizeOf([caches URLByAppendingPathComponent:@"Vitrine/Lyrics"]) + sizeOf([caches URLByAppendingPathComponent:@"Vitrine/Translations"]);
        sizes.copies = sizeOfAll(modelCopies());
        long long whole = 0;
        for (NSString *folder in @[@"Documents", @"Library", @"tmp"]) whole += sizeOf([NSURL fileURLWithPath:[NSHomeDirectory() stringByAppendingPathComponent:folder]]);
        sizes.spotify = MAX(0, whole - sizes.models - sizes.videos - sizes.words - sizes.copies);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (asked != sg_asked) return;
            sg_sizes = sizes;
            sg_measured = YES;
            SGLog(@"storage: models %lld, copies of them %lld, videos %lld, lyrics %lld, Spotify's %lld bytes",
                  sizes.models, sizes.copies, sizes.videos, sizes.words, sizes.spotify);
        });
    });
}

static NSString *bytes(long long count) {
    return sg_measured ? [NSByteCountFormatter stringFromByteCount:count countStyle:NSByteCountFormatterCountStyleFile] : @"…";
}

static void ask(NSString *title, NSString *message, NSString *action, void (^then)(void)) {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:action style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) { then(); }]];
    [alert addAction:[UIAlertAction actionWithTitle:SGL(@"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    SGPresentDark(alert);
    [SGTopController() presentViewController:alert animated:YES completion:nil];
}

static void optimize(void) {
    ask(SGL(@"Optimize storage?"),
        [NSString stringWithFormat:SGL(@"%@ of videos and model copies are deleted. They come back as you use them, and Karaoke takes longer to start once. Your downloaded songs, voice models and lyrics stay."),
         bytes(sg_sizes.videos + sg_sizes.copies)],
        SGL(@"Optimize"), ^{
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            for (NSURL *url in [videos() arrayByAddingObjectsFromArray:modelCopies()]) [NSFileManager.defaultManager removeItemAtURL:url error:nil];
            SGLog(@"storage: optimized");
            dispatch_async(dispatch_get_main_queue(), ^{ measure(); });
        });
    });
}

static void deleteModels(void) {
    ask(SGL(@"Delete the voice models?"), SGL(@"Karaoke and the mix stop until you download one again."), SGL(@"Delete"), ^{
        SGSetSingOn(NO);
        SGSetStageOn(NO);
        [SGSingModels() removeOthers];
        [SGSingModels() remove];
        measure();
    });
}

UIViewController *SGStoragePage(void) {
    measure();
    SGModRow *optimizeRow = SGActionRow(@"Optimize storage", @"Deletes what comes back by itself", ^{ optimize(); });
    optimizeRow.symbol = @"sparkles";
    SGModRow *delete = SGActionRow(@"Delete voice models", nil, ^{ deleteModels(); });
    delete.symbol = @"trash";
    delete.color = SGRed();
    return [[SGModPage alloc] initWithTitle:@"Storage" intro:nil sections:@[
        SGSection(@"On this iPhone", @[
            SGStatRow(@"Voice models", ^NSString *{ return bytes(sg_sizes.models); }),
            SGStatRow(@"Copies iOS makes of them", ^NSString *{ return bytes(sg_sizes.copies); }),
            SGStatRow(@"Videos and clips", ^NSString *{ return bytes(sg_sizes.videos); }),
            SGStatRow(@"Lyrics and translations", ^NSString *{ return bytes(sg_sizes.words); }),
            SGStatRow(@"Spotify's songs and cache", ^NSString *{ return bytes(sg_sizes.spotify); }),
        ]),
        SGSection(nil, @[optimizeRow, delete]),
    ] footer:@"What Karaoke separates is kept in memory for the song that plays and never saved. Spotify's own cache is cleared in Spotify's settings."];
}
