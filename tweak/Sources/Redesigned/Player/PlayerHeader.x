// Player redesign: glass circles behind the header's close and more buttons.
//
// Glass is the control layer floating over the field, so it goes behind the round buttons only: the
// playlist name between them stays a label, and the row of playback controls stays bare glyphs
// (PlayerControls.x). Each circle is a subview of the button it sits behind (SGRGlassInside), below
// what the button draws and taking no touches, so the buttons stay Spotify's, with their actions, state
// and accessibility, and the circle follows the button wherever Spotify's row puts it. Circles placed
// from the unit's layout pass instead (a backing across the unit's view) were read before the row had
// laid the buttons out and sat 24pt up and to the side until a tap laid the unit out again
// (trees/continuous/1.txt, 2026-09-17: shapes at {-10, -22} and {320, -22}; the close button is at {12, 0}
// in the unit's view, so its circle belonged at {14, 2}).
//
// Beside each of the two the mod adds a circle of its own: the mashup by the down arrow (PlayerMashup.m), and the eye that
// clears the player for a screenshot by the ⋯.
//
// The add button keeps no circle: its glyph is a circle of its own, green and filled once the track is
// saved, and on glass it read as a disc on a disc (device test, 2026-09-17).
//
// Tree (trees/clean/player/01.txt): HeaderElementsUnit's view is a 402x48 row holding
// id=now-playing-minimize-button 48x48 (:103) and id=Context menu 48x48 (:122), the playlist name
// between them. The down arrow and the ⋯ are a pair, as the Music app's are: the same circle, size and glass.
// 9.1.78 also carries mobile-nowplaying-close-button (strings in the binary), so the down arrow is looked for
// under either name; which view each circle went into is logged once, so a phone where the arrow has none
// says why.
//
// The circle presses in itself (scale, the Kit's press spring), from the control that takes the touches: the
// arrow's own, and for the ⋯ the mod's button over it (ContextMenu.x). Spotify draws a button's pressed look
// under its subviews, where the circle covers it (phone, 2026-10-06: the arrow closed the player but showed
// no ripple), and the ⋯'s touches no longer reach Spotify's button at all.
#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRKit.h"
#import "Redesigned/ContextMenu/ContextMenu.h"
#import "Player.h"
#import "PlayerMix.h"

static char kGlassKey, kDimKey, kCloseKey, kMoreKey, kPressKey;
static const CGFloat kPressScale = 0.92;

@interface SGRHeaderPress : NSObject
@end
@implementation SGRHeaderPress
// The circle of the control pressed, or of the button under it (the ⋯'s front).
static UIView *circleOf(UIControl *control) {
    return objc_getAssociatedObject(control, &kGlassKey) ?: objc_getAssociatedObject(control.superview, &kGlassKey);
}
- (void)down:(UIControl *)control {
    if (SGUseLegacyGlass()) return;    // the glass answers the press itself (SGGlassInteractiveVia)
    UIView *circle = circleOf(control);
    SGRAnimate(SGRMotionPress, ^{ circle.transform = CGAffineTransformMakeScale(kPressScale, kPressScale); }, nil);
}
- (void)up:(UIControl *)control {
    UIView *circle = circleOf(control);
    SGRAnimate(SGRMotionPress, ^{ circle.transform = CGAffineTransformIdentity; }, nil);
}
@end

// `throughMenu`: the mod's ⋯, whose touch UIKit cancels as the menu comes up on it; the press holds until the
// menu ends, which the button reports as a touch up outside (ContextMenu.x), so its cancel is not listened to.
static void pressFrom(UIControl *control, BOOL throughMenu) {
    if (![control isKindOfClass:UIControl.class] || objc_getAssociatedObject(control, &kPressKey)) return;
    objc_setAssociatedObject(control, &kPressKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    static SGRHeaderPress *press;
    if (!press) press = [SGRHeaderPress new];
    [control addTarget:press action:@selector(down:) forControlEvents:UIControlEventTouchDown | UIControlEventTouchDragEnter];
    UIControlEvents up = UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchDragExit;
    [control addTarget:press action:@selector(up:) forControlEvents:throughMenu ? up : up | UIControlEventTouchCancel];
}

// `identifiers` holds, for each button, the identifiers it may carry, the first found winning. `watchMenu` hands the ⋯
// to PlayerMenu.m, which opens the system menu from it: the ordinary player's, or the AI DJ's under a kind of its own.
static void glassInside(UIViewController *unit, NSArray<NSArray<NSString *> *> *identifiers, const void **findKeys, void (*watchMenu)(UIView *)) {
    UIView *host = unit.viewIfLoaded;
    if (!host) return;
    NSUInteger found = 0;
    for (NSUInteger i = 0; i < identifiers.count; i++) {
        UIView *button = nil;
        for (NSString *identifier in identifiers[i]) {
            if ((button = SGRFindByIdentifier(host, identifier, findKeys[i]))) break;
        }
        NSString *name = identifiers[i].firstObject;
        static NSMutableSet<NSString *> *said;
        if (!said) said = [NSMutableSet set];
        if (!button) {
            if (![said containsObject:name]) {
                [said addObject:name];
                SGLog(@"redesign player: %@ not found in %@, left as Spotify's", [identifiers[i] componentsJoinedByString:@" or "], NSStringFromClass(host.class));
            }
            continue;
        }
        UIView *circle = SGRGlassInside(button, &kGlassKey, SGRGlassCircleSize);
        // The down arrow and the ⋯ dimmed as the tab bar's glass is, below iOS 26.
        SGRDarkenGlass(circle, &kDimKey, SGRGlassCircleSize / 2, SGRBarDim);
        if (![said containsObject:name] && button.bounds.size.width > 0) {
            [said addObject:name];
            SGLog(@"redesign player: a %.0fpt glass circle in %@ (id %@, %.0fx%.0f, %@)", circle.bounds.size.width, NSStringFromClass(button.class),
                  button.accessibilityIdentifier, button.bounds.size.width, button.bounds.size.height,
                  button.hidden || button.alpha < 0.01 ? @"hidden" : @"shown");
        }
        if ([name isEqualToString:@"Context menu"]) {
            watchMenu(button);
        }
        UIControl *front = SGRSystemMenuFront(button);
        pressFrom(front ?: (UIControl *)button, front != nil);
        // The mod's button over the ⋯ takes its touches, so the press is watched there and moves the ⋯.
        if (front) SGGlassInteractiveVia(front, button, circle);
        found++;
    }

    // By class, so a pass builds the name only for its log line.
    static NSMutableSet<Class> *logged;
    if (!logged) logged = [NSMutableSet set];
    if (![logged containsObject:unit.class]) {
        [logged addObject:unit.class];
        SGLog(@"redesign player: glass inside %lu of %lu buttons in %@", (unsigned long)found, (unsigned long)identifiers.count, NSStringFromClass(unit.class));
    }
}

// The eye beside the ⋯, a circle as its two neighbors are: it clears the player for a screenshot (SGRPlayerSetClean). It
// lies on the unit's view, in no stack of Spotify's, and the playlist's name fades out before it.
static char kEyeKey, kEyeGlassKey;
static const CGFloat kEyeGap = 6, kNameFade = 16;

// The name shown from `from` to `to` of its own width, faded out at an end that is cut.
static void clipName(UIView *name, CGFloat from, CGFloat to) {
    CGRect bounds = name.bounds;
    from = MAX(0, from);
    to = MIN(bounds.size.width, to);
    if (bounds.size.width < 1 || (from <= 0 && to >= bounds.size.width) || to - from < 2 * kNameFade) {
        if (name.layer.mask) name.layer.mask = nil;
        return;
    }
    CAGradientLayer *mask = [name.layer.mask isKindOfClass:CAGradientLayer.class] ? (CAGradientLayer *)name.layer.mask : nil;
    if (!mask) {
        mask = [CAGradientLayer layer];
        mask.colors = @[(id)UIColor.clearColor.CGColor, (id)UIColor.whiteColor.CGColor, (id)UIColor.whiteColor.CGColor, (id)UIColor.clearColor.CGColor];
        mask.startPoint = CGPointMake(0, 0.5);
        mask.endPoint = CGPointMake(1, 0.5);
        name.layer.mask = mask;
    }
    CGRect frame = CGRectMake(from, 0, to - from, bounds.size.height);
    if (CGRectEqualToRect(frame, mask.frame)) return;
    CGFloat fade = kNameFade / frame.size.width;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    mask.frame = frame;
    mask.locations = @[@0, @(from > 0 ? fade : 0), @(to < bounds.size.width ? 1 - fade : 1), @1];
    [CATransaction commit];
}

// Beside the down arrow, as the eye is beside the ⋯: the mashup. Its left end of the name's room, or 0 with no button.
static char kMashupKey;
static CGFloat placeMashup(UIView *host) {
    UIView *close = SGRFindByIdentifier(host, @"now-playing-minimize-button", &kCloseKey) ?: SGRFindByIdentifier(host, @"mobile-nowplaying-close-button", &kCloseKey);
    if (!close || close.bounds.size.width < 1 || !SGRPlayerMixShown()) {
        ((UIView *)objc_getAssociatedObject(host, &kMashupKey)).hidden = YES;
        return 0;
    }
    SGRGlyphButton *button = objc_getAssociatedObject(host, &kMashupKey);
    if (!button) {
        button = SGRPlayerMakeMashupButton();
        objc_setAssociatedObject(host, &kMashupKey, button, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [host addSubview:button];
        pressFrom(button, NO);
    }
    button.hidden = NO;
    CGRect frame = CGRectOffset(SGFrameIn(close, host), SGRGlassCircleSize + kEyeGap, 0);
    if (!CGRectEqualToRect(button.frame, frame)) button.frame = frame;
    UIView *circle = SGRGlassInside(button, &kGlassKey, SGRGlassCircleSize);
    SGRDarkenGlass(circle, &kEyeGlassKey, SGRGlassCircleSize / 2, SGRBarDim);
    return CGRectGetMaxX(frame) - (frame.size.width - SGRGlassCircleSize) / 2 + SGRGrid;
}

static void placeEye(UIView *host) {
    UIView *more = SGRFindByIdentifier(host, @"Context menu", &kMoreKey);
    if (!more || more.bounds.size.width < 1) return;
    CGRect beside = SGFrameIn(more, host);
    // Not in a row too narrow for a third button, nor in one laid out from right to left, where the ⋯ is at the other end.
    if (host.bounds.size.width < 300 || CGRectGetMidX(beside) < CGRectGetMidX(host.bounds)) return;
    SGRGlyphButton *eye = objc_getAssociatedObject(host, &kEyeKey);
    if (!eye) {
        eye = [SGRGlyphButton buttonWithSymbol:@"eye" pointSize:17 title:SGL(@"Hide the controls")];
        eye.glyph.tintColor = UIColor.whiteColor;
        eye.onTap = ^{ SGRPlayerSetClean(YES, YES); };
        objc_setAssociatedObject(host, &kEyeKey, eye, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [host addSubview:eye];
        pressFrom(eye, NO);
    }
    CGRect frame = CGRectOffset(beside, -(SGRGlassCircleSize + kEyeGap), 0);
    if (!CGRectEqualToRect(eye.frame, frame)) eye.frame = frame;
    UIView *circle = SGRGlassInside(eye, &kGlassKey, SGRGlassCircleSize);
    SGRDarkenGlass(circle, &kEyeGlassKey, SGRGlassCircleSize / 2, SGRBarDim);
    // What the row has between its two buttons is the name: the view that holds it and not the ⋯.
    UIView *between = nil;
    for (UIView *row = more; row && row != host && !between; row = row.superview) {
        for (UIView *view in row.superview.subviews) {
            if (view == row || view == eye || view == objc_getAssociatedObject(host, &kMashupKey) || view.hidden || view.bounds.size.width < 1) continue;
            CGRect at = SGFrameIn(view, host);
            if (CGRectContainsPoint(at, CGPointMake(CGRectGetMidX(host.bounds), CGRectGetMidY(beside)))) between = view;
        }
    }
    CGFloat from = placeMashup(host);
    if (!between || [more isDescendantOfView:between]) return;
    CGFloat left = CGRectGetMinX(SGFrameIn(between, host));
    clipName(between, from - left, CGRectGetMinX(frame) + (frame.size.width - SGRGlassCircleSize) / 2 - SGRGrid - left);
}

static void glassHeader(UIViewController *unit, void (*watchMenu)(UIView *)) {
    static const void *keys[] = {&kCloseKey, &kMoreKey};
    glassInside(unit, @[@[@"now-playing-minimize-button", @"mobile-nowplaying-close-button"], @[@"Context menu"]], keys, watchMenu);
    if (unit.viewIfLoaded) placeEye(unit.viewIfLoaded);
}

%hook _TtC20NowPlaying_ModesImpl18HeaderElementsUnit
- (void)viewDidLayoutSubviews {
    %orig;
    glassHeader((UIViewController *)self, SGRPlayerMenuWatch);
}
%end

// The AI DJ's player has a header unit of its own with the same two buttons, which the circles never reached.
%group SGRDJHeaderHooks
%hook SGRDJHeaderUnit
- (void)viewDidLayoutSubviews {
    %orig;
    glassHeader((UIViewController *)self, SGRDJPlayerMenuWatch);
}
%end
%end

%ctor {
    if (!SGRedesignedUI()) return;
    %init;
    Class djHeader = SGRDJClass(@"DJMHeaderElementsUnitViewController");
    if (djHeader) { %init(SGRDJHeaderHooks, SGRDJHeaderUnit = djHeader); }
    SGRequireClasses(@[@"_TtC20NowPlaying_ModesImpl18HeaderElementsUnit"]);
}
