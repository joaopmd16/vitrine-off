// The photos an artist's page has, out of a reply with each artist's SGMetadataArtist (SGExtendedMetadata.h).
// Foundation only, like SGShowCover.h.
#import <Foundation/Foundation.h>

// By artist URI, the pictures' ids at i.scdn.co (40 hex digits), each photo once at its largest: the portrait, then the
// ones beside the biography. An artist without a photo is left out.
NSDictionary<NSString *, NSArray<NSString *> *> *SGArtistPhotosIn(NSData *reply);
