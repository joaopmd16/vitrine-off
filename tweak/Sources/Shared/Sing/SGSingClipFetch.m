#import "SGSingClip.h"
#import <AVFoundation/AVFoundation.h>
#import "Core/SGLog.h"
#import "Shared/Haptics/SGHapticTrack.h"
#import "Shared/SpotifyMetadata/SpotifyMetadata.h"

// spotify.metadata.Track: its previews, and other releases of it with previews of their own; AudioFile's id.
enum { kPreview = 15, kAlternative = 13, kFileID = 1 };

static NSString *previewIn(NSArray<SGPBField *> *track) {
    for (SGPBField *field in track) {
        if (field.number != kPreview || !field.payload) continue;
        NSData *file = SGPBFirst(SGPBParse(field.payload), kFileID).payload;
        if (file.length != 20) continue;
        NSMutableString *hex = [NSMutableString stringWithString:@"https://p.scdn.co/mp3-preview/"];
        const uint8_t *bytes = file.bytes;
        for (NSUInteger i = 0; i < file.length; i++) [hex appendFormat:@"%02x", bytes[i]];
        return hex;
    }
    for (SGPBField *field in track) {
        NSString *other = field.number == kAlternative && field.payload ? previewIn(SGPBParse(field.payload)) : nil;
        if (other) return other;
    }
    return nil;
}

static void getData(NSString *address, void (^done)(NSData *data)) {
    NSURL *url = address ? [NSURL URLWithString:address] : nil;
    if (!url) {
        done(nil);
        return;
    }
    NSURLRequest *request = [NSURLRequest requestWithURL:url cachePolicy:NSURLRequestUseProtocolCachePolicy timeoutInterval:15];
    [[NSURLSession.sharedSession dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)response).statusCode : 0;
        done(status == 200 && data.length ? data : nil);
    }] resume];
}

// Stereo at kSGSingRate, whatever it came as.
static SGSingClip *decoded(NSData *data) {
    NSURL *file = [[NSURL fileURLWithPath:NSTemporaryDirectory()] URLByAppendingPathComponent:[NSUUID.UUID.UUIDString stringByAppendingPathExtension:@"mp3"]];
    if (![data writeToURL:file atomically:NO]) return nil;
    SGSingClip *clip = nil;
    AVAudioFile *audio = [[AVAudioFile alloc] initForReading:file error:nil];
    AVAudioFormat *to = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:kSGSingRate channels:2];
    AVAudioPCMBuffer *from = audio.length > 0 ? [[AVAudioPCMBuffer alloc] initWithPCMFormat:audio.processingFormat frameCapacity:(AVAudioFrameCount)audio.length] : nil;
    if (from && [audio readIntoBuffer:from error:nil] && from.frameLength) {
        AVAudioPCMBuffer *into = from;
        if (![audio.processingFormat isEqual:to]) {
            AVAudioConverter *converter = [[AVAudioConverter alloc] initFromFormat:audio.processingFormat toFormat:to];
            into = [[AVAudioPCMBuffer alloc] initWithPCMFormat:to frameCapacity:(AVAudioFrameCount)(from.frameLength * to.sampleRate / audio.processingFormat.sampleRate) + 4096];
            __block BOOL given = NO;
            AVAudioConverterOutputStatus status = [converter convertToBuffer:into error:nil withInputFromBlock:^AVAudioBuffer *(AVAudioPacketCount count, AVAudioConverterInputStatus *input) {
                *input = given ? AVAudioConverterInputStatus_EndOfStream : AVAudioConverterInputStatus_HaveData;
                AVAudioBuffer *buffer = given ? nil : from;
                given = YES;
                return buffer;
            }];
            if (status == AVAudioConverterOutputStatus_Error) into = nil;
        }
        if (into.frameLength) clip = [[SGSingClip alloc] initWithLeft:into.floatChannelData[0] right:into.floatChannelData[1] frames:into.frameLength];
    }
    [NSFileManager.defaultManager removeItemAtURL:file error:nil];
    return clip;
}

void SGSingFetchClip(NSString *trackURI, void (^done)(SGSingClip *clip)) {
    if (![trackURI hasPrefix:@"spotify:track:"]) {
        done(nil);
        return;
    }
    void (^use)(NSData *, NSString *) = ^(NSData *data, NSString *whose) {
        SGSingClip *clip = data ? decoded(data) : nil;
        clip.uri = trackURI;
        SGLog(@"stems: %@", clip ? [NSString stringWithFormat:@"%.0f s of the next song in hand, %@", (double)clip->frames / kSGSingRate, whose] : @"no clip of the next song");
        done(clip);
    };
    SGSpotifyMetadata(SGMetadataRequest(@[trackURI], @[@(SGMetadataTrack)]), ^(NSData *reply, NSInteger status, NSError *error) {
        __block NSString *address = nil;
        if (reply) SGMetadataEach(reply, ^(NSString *uri, uint64_t kind, NSArray<SGPBField *> *message) { if (!address) address = previewIn(message); });
        getData(address, ^(NSData *data) {
            if (data) {
                use(data, @"Spotify's own clip");
                return;
            }
            // The same recording's at Deezer, by its ISRC code.
            BOOL answered = NO;
            NSString *isrc = reply ? SGHapticISRCInReply(reply, trackURI, &answered) : nil;
            getData(isrc ? [@"https://api.deezer.com/track/isrc:" stringByAppendingString:isrc] : nil, ^(NSData *json) {
                id track = json ? [NSJSONSerialization JSONObjectWithData:json options:0 error:nil] : nil;
                id preview = [track isKindOfClass:NSDictionary.class] ? track[@"preview"] : nil;
                getData([preview isKindOfClass:NSString.class] && [preview length] ? preview : nil, ^(NSData *other) { use(other, @"Deezer's clip"); });
            });
        });
    });
}
