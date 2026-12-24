#import "SGArtistPhotos.h"
#import "SGExtendedMetadata.h"

// spotify.metadata.Artist.portrait, .biography, .is_portrait_album_cover and .portrait_group; Biography.portrait_group;
// ImageGroup.image; Image.file_id, .size and .width (librespot's metadata.proto, extracted from Spotify 1.2.52).
enum { kArtistPortrait = 11, kArtistBiography = 12, kArtistPortraitIsCover = 16, kArtistPortraitGroup = 17 };
enum { kBiographyPortraitGroup = 3, kGroupImage = 1, kImageFile = 1, kImageSize = 2, kImageWidth = 3 };

// How wide an Image is. Without a width its size stands in, whose numbers (default, small, large, xlarge) are not in
// order of size.
static uint64_t widthOf(NSArray<SGPBField *> *image) {
    SGPBField *width = SGPBFirst(image, kImageWidth);
    // A sint32: a width, never negative, is on the wire as twice itself.
    if (width.varint) return width.varint >> 1;
    static const uint64_t widths[] = {300, 64, 640, 1000};
    uint64_t size = SGPBFirst(image, kImageSize).varint;
    return size < 4 ? widths[size] : 0;
}

// The id of the widest of the Images that are field `number` of `fields`, all sizes of one photo, or nil.
static NSString *widestIn(NSArray<SGPBField *> *fields, uint32_t number) {
    NSData *file = nil;
    uint64_t widest = 0;
    for (SGPBField *field in fields) {
        if (field.number != number || field.wire != 2) continue;
        NSArray<SGPBField *> *image = SGPBParse(field.payload);
        NSData *candidate = SGPBFirst(image, kImageFile).payload;
        uint64_t width = widthOf(image);
        if (candidate.length != 20 || (file && width <= widest)) continue;
        file = candidate;
        widest = width;
    }
    if (!file) return nil;
    NSMutableString *digits = [NSMutableString string];
    const uint8_t *bytes = file.bytes;
    for (NSUInteger i = 0; i < file.length; i++) [digits appendFormat:@"%02x", bytes[i]];
    return digits;
}

NSDictionary<NSString *, NSArray<NSString *> *> *SGArtistPhotosIn(NSData *reply) {
    NSMutableDictionary<NSString *, NSArray<NSString *> *> *photos = [NSMutableDictionary dictionary];
    SGMetadataEach(reply, ^(NSString *uri, uint64_t kind, NSArray<SGPBField *> *message) {
        if (kind != SGMetadataArtist) return;
        NSMutableArray<NSString *> *found = [NSMutableArray array];
        NSMutableSet<NSString *> *pictures = [NSMutableSet set];
        void (^add)(NSString *) = ^(NSString *photo) {
            // Every size of one picture shares its last 24 digits.
            NSString *picture = [photo substringFromIndex:16];
            if (!picture || [pictures containsObject:picture]) return;
            [pictures addObject:picture];
            [found addObject:photo];
        };
        // An artist without a photo of their own can have an album's cover for a portrait.
        if (!SGPBFirst(message, kArtistPortraitIsCover).varint) {
            NSString *portrait = widestIn(SGPBParse(SGPBFirst(message, kArtistPortraitGroup).payload), kGroupImage);
            add(portrait ?: widestIn(message, kArtistPortrait));
        }
        for (SGPBField *biography in message) {
            if (biography.number != kArtistBiography || biography.wire != 2) continue;
            for (SGPBField *group in SGPBParse(biography.payload)) {
                if (group.number == kBiographyPortraitGroup && group.wire == 2) add(widestIn(SGPBParse(group.payload), kGroupImage));
            }
        }
        if (found.count) photos[uri] = found;
    });
    return photos;
}
