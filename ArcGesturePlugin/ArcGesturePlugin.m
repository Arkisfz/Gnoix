// ArcGesturePlugin.m
// Gesture-only sidebar plugin for Gnoix (replaces built-in LCSwitcher).
// No floating bead: left-edge swipe (lower 1/4 default, left-handed) opens an
// arc menu of running apps; slide to an icon and release to switch,
// slide beyond the yellow arc and release to go desktop/home,
// release inside the arc to cancel.
// Talks to Gnoix only through runtime lookup of GnoixMultitaskBridge /
// MultitaskWindowManager — no link-time dependency on host symbols.

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <math.h>

#pragma mark - Bridge (runtime lookup)

static id AGBridge(void) {
    Class cls = NSClassFromString(@"GnoixMultitaskBridge");
    if (!cls) return nil;
    SEL sel = NSSelectorFromString(@"shared");
    if ([cls respondsToSelector:sel]) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
        return [cls performSelector:sel];
#pragma clang diagnostic pop
    }
    return nil;
}

// Running tasks as dictionaries: token/bundle/container/running/active.
// Falls back to bridge runningSessionUUIDs when orbit API is absent.
static NSArray<NSDictionary *> *AGRunningTasks(void) {
    Class mgr = NSClassFromString(@"MultitaskWindowManager");
    SEL sel = NSSelectorFromString(@"orbitRunningTasks");
    if (mgr && [mgr respondsToSelector:sel]) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
        id tasks = [mgr performSelector:sel];
#pragma clang diagnostic pop
        if ([tasks isKindOfClass:[NSArray class]] && [tasks count] > 0) return tasks;
    }
    id bridge = AGBridge();
    SEL uuidSel = NSSelectorFromString(@"runningSessionUUIDs");
    if (bridge && [bridge respondsToSelector:uuidSel]) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
        NSArray *uuids = [bridge performSelector:uuidSel];
#pragma clang diagnostic pop
        NSMutableArray *out = [NSMutableArray array];
        for (NSString *uuid in uuids) {
            [out addObject:@{@"token": uuid ?: @"", @"bundle": @"", @"container": uuid ?: @""}];
        }
        return out;
    }
    return @[];
}

static UIImage *AGSnapshot(NSString *uuid) {
    id bridge = AGBridge();
    SEL sel = NSSelectorFromString(@"snapshotSessionWithDataUUID:");
    if (!bridge || !uuid.length || ![bridge respondsToSelector:sel]) return nil;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
    id img = [bridge performSelector:sel withObject:uuid];
#pragma clang diagnostic pop
    return [img isKindOfClass:[UIImage class]] ? img : nil;
}

// Real app icon, not a scene snapshot (a light page snapshots as a
// white circle). LC/Gnoix export LCAppIconLight.png into the app
// folder; fall back to the bundle icon named in Info.plist.
static UIImage *AGAppIcon(NSDictionary *task) {
    NSString *folder = task[@"folder"];
    if (![folder isKindOfClass:[NSString class]] || !folder.length) return nil;
    UIImage *img = [UIImage imageWithContentsOfFile:
        [folder stringByAppendingPathComponent:@"LCAppIconLight.png"]];
    if (img) return img;
    img = [UIImage imageWithContentsOfFile:
        [folder stringByAppendingPathComponent:@"LCAppIconDark.png"]];
    if (img) return img;
    NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:
        [folder stringByAppendingPathComponent:@"Info.plist"]];
    NSDictionary *icons = info[@"CFBundleIcons"] ?: info[@"CFBundleIcons~ipad"];
    NSDictionary *primary = [icons isKindOfClass:[NSDictionary class]]
        ? icons[@"CFBundlePrimaryIcon"] : nil;
    NSMutableArray *names = [NSMutableArray array];
    if ([primary[@"CFBundleIconName"] isKindOfClass:[NSString class]])
        [names addObject:primary[@"CFBundleIconName"]];
    if ([primary[@"CFBundleIconFiles"] isKindOfClass:[NSArray class]])
        [names addObjectsFromArray:[primary[@"CFBundleIconFiles"] reverseObjectEnumerator].allObjects];
    [names addObjectsFromArray:@[@"AppIcon60x60", @"AppIcon", @"Icon"]];
    NSBundle *bundle = [NSBundle bundleWithPath:folder];
    for (NSString *name in names) {
        if (![name isKindOfClass:[NSString class]] || !name.length) continue;
        @try {
            img = [UIImage imageNamed:name inBundle:bundle compatibleWithTraitCollection:nil];
        } @catch (NSException *ex) { img = nil; }
        if (img) return img;
        for (NSString *suffix in @[@"@3x.png", @"@2x.png", @".png"]) {
            img = [UIImage imageWithContentsOfFile:[folder stringByAppendingPathComponent:
                [name.stringByDeletingPathExtension stringByAppendingString:suffix]]];
            if (img) return img;
        }
    }
    return nil;
}

static void AGSwitchToTask(NSDictionary *task) {
    id bridge = AGBridge();
    if (!bridge) return;
    NSString *folder = task[@"bundle"] ?: @"";
    NSString *uuid = task[@"container"] ?: task[@"token"] ?: @"";
    SEL sel = NSSelectorFromString(@"launchOrToggleAppWithFolderName:dataUUID:");
    if ([bridge respondsToSelector:sel]) {
        void (*fn)(id, SEL, id, id) = (void (*)(id, SEL, id, id))objc_msgSend;
        fn(bridge, sel, folder, uuid);
        return;
    }
    // Fallback: orbit activate.
    Class mgr = NSClassFromString(@"MultitaskWindowManager");
    SEL osel = NSSelectorFromString(@"orbitActivateTaskWithBundleId:dataUUID:");
    if (mgr && [mgr respondsToSelector:osel]) {
        BOOL (*fn)(id, SEL, id, id) = (BOOL (*)(id, SEL, id, id))objc_msgSend;
        fn(mgr, osel, folder, uuid);
    }
}

static void AGGoDesktop(void) {
    id bridge = AGBridge();
    SEL sel = NSSelectorFromString(@"minimizeAllSessions");
    if (bridge && [bridge respondsToSelector:sel]) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
        [bridge performSelector:sel];
#pragma clang diagnostic pop
    }
}

static void AGTerminateTask(NSDictionary *task) {
    id bridge = AGBridge();
    SEL sel = NSSelectorFromString(@"terminateSessionWithDataUUID:");
    NSString *uuid = task[@"container"] ?: task[@"token"] ?: @"";
    if (bridge && uuid.length && [bridge respondsToSelector:sel]) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
        [bridge performSelector:sel withObject:uuid];
#pragma clang diagnostic pop
    }
}

static void AGTerminateAll(void) {
    id bridge = AGBridge();
    SEL sel = NSSelectorFromString(@"terminateAllSessions");
    if (bridge && [bridge respondsToSelector:sel]) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
        [bridge performSelector:sel];
#pragma clang diagnostic pop
        return;
    }
    for (NSDictionary *task in AGRunningTasks()) AGTerminateTask(task);
}

// Settings (persisted): edge 0=left 1=right, zone 0=lower third 1=lower quarter, radius.
static BOOL AGRightEdge(void) { return [[NSUserDefaults standardUserDefaults] boolForKey:@"ArcGestureRightEdge"]; }
static BOOL AGQuarterZone(void) {
    // Zoe: default trigger zone is lower 1/4 (left edge); only an
    // explicit settings change to lower-third turns this off.
    id v = [[NSUserDefaults standardUserDefaults] objectForKey:@"ArcGestureQuarterZone"];
    return v == nil ? YES : [v boolValue];
}
static BOOL AGShowNames(void) { return [[NSUserDefaults standardUserDefaults] boolForKey:@"ArcGestureShowNames"]; }
// Original LCOrbitWheel parameters (read from Zoe's LCFloatingMenu
// dylib, 2026-12-20): radius = min(screenWidth * 0.27, 118).
static CGFloat AGRadius(void) {
    return MIN(UIScreen.mainScreen.bounds.size.width * 0.27, 118.0);
}
static CGFloat AGIconSizeForCount(NSInteger count) {
    if (count > 8) return 30.0;
    if (count == 8) return 32.0;
    if (count > 5) return 40.0;
    return 44.0;
}

// Diagnostic log (Zoe asked for it 2026-12-20): Documents/ArcGesture.log,
// bounded, so a failed swipe can be read back instead of guessed from video.
static void AGLog(NSString *fmt, ...) {
    va_list args; va_start(args, fmt);
    NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:args];
    va_end(args);
    NSString *dir = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    NSString *path = [dir stringByAppendingPathComponent:@"ArcGesture.log"];
    NSFileManager *fm = NSFileManager.defaultManager;
    NSDictionary *attrs = [fm attributesOfItemAtPath:path error:nil];
    if ([attrs fileSize] > 65536) [fm removeItemAtPath:path error:nil];
    NSString *line = [NSString stringWithFormat:@"%@ %@\n",
        [NSDate date], msg];
    NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:path];
    if (!fh) { [line writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil]; return; }
    [fh seekToEndOfFile];
    [fh writeData:[line dataUsingEncoding:NSUTF8StringEncoding]];
    [fh closeFile];
}

#pragma mark - Arc overlay

static CGFloat AGArcRadiusValue(void) { return AGRadius(); }
static const CGFloat AGDesktopExtra = 40.0; // beyond radius+this = desktop

@interface AGArcOverlayView : UIView
@property (nonatomic, assign) CGPoint centerPoint;
@property (nonatomic, assign) BOOL desktopHighlighted;
@property (nonatomic, strong) NSTimer *holdTimer;
@property (nonatomic, strong) NSTimer *stillTimer;
@property (nonatomic, assign) BOOL holdArmed; // held icon 0.8s: release closes
@property (nonatomic, assign) CGPoint lastPoint;
@property (nonatomic, strong) UIView *panel;
@end

@implementation AGArcOverlayView
- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.backgroundColor = [UIColor colorWithWhite:0 alpha:0.35];
        self.userInteractionEnabled = NO;
        self.opaque = NO;
    }
    return self;
}
- (void)drawRect:(CGRect)rect {
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    // Zoe chose B: no arc line, only faint dots marking the desktop
    // boundary, outside the icons so nothing cuts through them.
    // No "desktop" text.
    CGFloat dir = AGRightEdge() ? -1 : 1;
    CGFloat rr = AGArcRadiusValue() + 38.0;
    CGFloat alpha = self.desktopHighlighted ? 0.35 : 0.08;
    CGFloat dotR = self.desktopHighlighted ? 2.5 : 1.5;
    CGContextSetFillColorWithColor(ctx,
        [[UIColor systemYellowColor] colorWithAlphaComponent:alpha].CGColor);
    for (CGFloat a = -1.15; a <= 1.151; a += 0.16) {
        CGFloat x = self.centerPoint.x + dir * rr * cos(a);
        CGFloat y = self.centerPoint.y + rr * sin(a);
        CGContextFillEllipseInRect(ctx, CGRectMake(x - dotR, y - dotR, dotR * 2, dotR * 2));
    }
}
@end

// Capture window: touches on a fully transparent layer are routed by
// BackBoard straight to the guest process and the host never sees them
// (documented in Gnoix's own edge-capture code). A nearly invisible
// strip (alpha 0.004) above the guest makes the host receive the edge
// touch. Everything outside the strip / arc / panel passes through.
@interface AGCaptureWindow : UIWindow
@end
@implementation AGCaptureWindow
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    for (UIView *sub in self.subviews.reverseObjectEnumerator) {
        if (sub.tag >= 99902 && !sub.hidden && CGRectContainsPoint(sub.frame, point)) {
            return [super hitTest:point withEvent:event];
        }
    }
    for (UIView *sub in self.subviews) {
        if (sub.tag == 99901 && !sub.hidden && CGRectContainsPoint(sub.frame, point)) {
            return sub;
        }
    }
    return nil;
}
- (BOOL)canBecomeKeyWindow { return NO; }
@end

#pragma mark - Plugin core (class name must be LCSwitcher for Gnoix)

@interface LCSwitcher : NSObject <UIGestureRecognizerDelegate>
+ (instancetype)sharedManager;
+ (void)setupIfNeeded;
@end

@interface LCSwitcher ()
@property (nonatomic, weak) UIWindow *installedWindow;
@property (nonatomic, strong) UIPanGestureRecognizer *pan;
@property (nonatomic, strong) AGArcOverlayView *overlay;
@property (nonatomic, strong) NSMutableArray<UIView *> *iconViews;
@property (nonatomic, strong) NSArray<NSDictionary *> *tasks;
@property (nonatomic, assign) CGPoint startPoint;
@property (nonatomic, assign) NSInteger highlightedIndex;
@property (nonatomic, assign) BOOL desktopHighlighted;
@property (nonatomic, strong) NSTimer *holdTimer;
@property (nonatomic, strong) NSTimer *stillTimer;
@property (nonatomic, assign) BOOL holdArmed; // held icon 0.8s: release closes
@property (nonatomic, assign) CGPoint lastPoint;
@property (nonatomic, strong) UIView *panel;
@property (nonatomic, strong) AGCaptureWindow *captureWindow;
@property (nonatomic, strong) UIView *captureStrip;
- (void)updateCaptureStrip;
@end

@implementation LCSwitcher

+ (instancetype)sharedManager {
    static LCSwitcher *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ shared = [[LCSwitcher alloc] init]; });
    return shared;
}

+ (void)setupIfNeeded {
    [[LCSwitcher sharedManager] installWithRetry:0];
}

- (instancetype)init {
    if ((self = [super init])) {
        _highlightedIndex = -1;
        _iconViews = [NSMutableArray array];
        [[NSNotificationCenter defaultCenter] addObserver:self
            selector:@selector(windowDidBecomeKey:)
            name:UIWindowDidBecomeKeyNotification object:nil];
    }
    return self;
}

- (UIWindow *)keyWindow {
    if (self.captureWindow) return self.captureWindow;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        for (UIWindow *w in [(UIWindowScene *)scene windows]) {
            if (w.isKeyWindow) return w;
        }
    }
    return UIApplication.sharedApplication.windows.firstObject;
}

- (void)windowDidBecomeKey:(NSNotification *)note {
    [self installWithRetry:0];
}

- (void)installWithRetry:(NSInteger)attempt {
    if (self.captureWindow) { [self updateCaptureStrip]; return; }
    UIWindowScene *scene = nil;
    for (UIScene *sc in UIApplication.sharedApplication.connectedScenes) {
        if ([sc isKindOfClass:[UIWindowScene class]] &&
            sc.activationState == UISceneActivationStateForegroundActive) {
            scene = (UIWindowScene *)sc; break;
        }
    }
    if (!scene) {
        if (attempt < 40) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{ [self installWithRetry:attempt + 1]; });
        }
        return;
    }
    AGCaptureWindow *win = [[AGCaptureWindow alloc] initWithWindowScene:scene];
    win.frame = scene.coordinateSpace.bounds;
    win.windowLevel = UIWindowLevelNormal + 2;
    win.backgroundColor = UIColor.clearColor;
    UIView *strip = [[UIView alloc] init];
    strip.tag = 99901;
    strip.backgroundColor = [UIColor colorWithWhite:0.5 alpha:0.004];
    strip.userInteractionEnabled = YES;
    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc]
        initWithTarget:self action:@selector(handlePan:)];
    pan.delegate = self;
    pan.cancelsTouchesInView = NO;
    pan.delaysTouchesBegan = NO;
    pan.maximumNumberOfTouches = 1;
    [strip addGestureRecognizer:pan];
    [win addSubview:strip];
    win.hidden = NO;
    self.captureWindow = win;
    self.captureStrip = strip;
    [self updateCaptureStrip];
    AGLog(@"capture window installed frame=%@ radius=%.0f",
          NSStringFromCGRect(win.frame), AGRadius());
}

- (void)updateCaptureStrip {
    if (!self.captureWindow || !self.captureStrip) return;
    CGRect b = self.captureWindow.bounds;
    CGFloat frac = AGQuarterZone() ? 0.75 : (2.0 / 3.0);
    CGFloat w = 18.0;
    CGFloat x = AGRightEdge() ? b.size.width - w : 0;
    self.captureStrip.frame = CGRectMake(x, b.size.height * frac, w,
                                         b.size.height * (1.0 - frac));
    [self.captureWindow bringSubviewToFront:self.captureStrip];
    if (self.overlay) [self.captureWindow bringSubviewToFront:self.overlay];
    if (self.panel) [self.captureWindow bringSubviewToFront:self.panel];
}

#pragma mark Gesture gating: left physical edge, lower 1/4 default (left-handed)

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gr shouldReceiveTouch:(UITouch *)touch {
    UIWindow *window = gr.view.window ?: [self keyWindow];
    if (!window) return NO;
    if (self.panel) return NO;
    CGPoint p = [touch locationInView:window];
    if (AGRightEdge()) { if (p.x < window.bounds.size.width - 24.0) return NO; }
    else if (p.x > 24.0) return NO;
    CGFloat frac = AGQuarterZone() ? 0.75 : (2.0 / 3.0);
    if (p.y < window.bounds.size.height * frac) return NO;
    return YES;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gr
    shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other {
    return YES;
}

#pragma mark Arc menu

- (CGPoint)iconCenterForIndex:(NSInteger)i count:(NSInteger)count {
    // Original angleForOrdinal:count: — arc spacing (iconSize+26),
    // half-angle capped by room above/below the centre.
    CGFloat angle = 0;
    if (count > 1) {
        CGFloat room = MIN(self.startPoint.y,
            UIScreen.mainScreen.bounds.size.height - self.startPoint.y);
        CGFloat halfAngle;
        if (room >= 240) halfAngle = 1.33;
        else {
            halfAngle = MIN((room - 44.0) / MAX(room, 1.0), 0.55);
            halfAngle = MIN(halfAngle * 1.33, 0.55);
        }
        CGFloat step = (AGIconSizeForCount(count) + 26.0) / MAX(AGArcRadiusValue(), 1.0);
        CGFloat half = MIN(halfAngle, step * (count - 1) / 2);
        angle = -half + 2 * half * i / (count - 1);
    }
    CGFloat dir = AGRightEdge() ? -1 : 1;
    return CGPointMake(self.startPoint.x + dir * AGArcRadiusValue() * cos(angle),
                       self.startPoint.y + AGArcRadiusValue() * sin(angle));
}

- (void)showArcInWindow:(UIWindow *)window {
    [self hideArc];
    self.tasks = AGRunningTasks();
    AGArcOverlayView *overlay = [[AGArcOverlayView alloc] initWithFrame:window.bounds];
    overlay.tag = 99902;
    overlay.centerPoint = self.startPoint;
    [window addSubview:overlay];
    self.overlay = overlay;
    self.iconViews = [NSMutableArray array];
    NSInteger count = self.tasks.count;
    for (NSInteger i = 0; i < count; i++) {
        NSDictionary *task = self.tasks[i];
        CGPoint c = [self iconCenterForIndex:i count:count];
        CGFloat size = AGIconSizeForCount(count);
        UIView *icon = [[UIView alloc] initWithFrame:CGRectMake(
            c.x - size / 2, c.y - size / 2, size, size)];
        icon.layer.cornerRadius = size * 0.24;
        icon.layer.cornerCurve = kCACornerCurveContinuous;
        icon.clipsToBounds = YES;
        icon.backgroundColor = [UIColor colorWithWhite:0.18 alpha:0.92];
        icon.alpha = 0;
        icon.transform = CGAffineTransformMakeScale(0.6, 0.6);
        UIImage *snap = AGAppIcon(task);
        if (snap) {
            UIImageView *iv = [[UIImageView alloc] initWithImage:snap];
            iv.frame = icon.bounds;
            iv.contentMode = UIViewContentModeScaleAspectFill;
            [icon addSubview:iv];
        } else {
            NSString *name = task[@"bundle"] ?: @"?";
            NSString *letter = name.length ? [name substringToIndex:1].uppercaseString : @"?";
            UILabel *label = [[UILabel alloc] initWithFrame:icon.bounds];
            label.text = letter;
            label.textAlignment = NSTextAlignmentCenter;
            label.textColor = UIColor.whiteColor;
            label.font = [UIFont boldSystemFontOfSize:20];
            [icon addSubview:label];
        }
        [overlay addSubview:icon];
        [self.iconViews addObject:icon];
        if (AGShowNames()) {
            UILabel *nameLabel = [[UILabel alloc] initWithFrame:CGRectMake(
                c.x - 44, c.y + size / 2 + 2, 88, 16)];
            nameLabel.text = task[@"bundle"] ?: @"";
            nameLabel.textAlignment = NSTextAlignmentCenter;
            nameLabel.textColor = [UIColor colorWithWhite:1 alpha:0.85];
            nameLabel.font = [UIFont systemFontOfSize:11];
            [overlay addSubview:nameLabel];
        }
    }
    // Original animateIn: each icon springs from 0.6 scale, staggered.
    [self.iconViews enumerateObjectsUsingBlock:^(UIView *icon, NSUInteger idx, BOOL *stop) {
        [UIView animateWithDuration:0.34 delay:idx * 0.018
             usingSpringWithDamping:0.62 initialSpringVelocity:0.3
                            options:UIViewAnimationOptionAllowUserInteraction
                         animations:^{
            icon.transform = CGAffineTransformIdentity;
            icon.alpha = 1;
        } completion:nil];
    }];
}

- (void)hideArc {
    [self.holdTimer invalidate]; self.holdTimer = nil;
    [self.stillTimer invalidate]; self.stillTimer = nil;
    self.holdArmed = NO;
    [self.overlay removeFromSuperview];
    self.overlay = nil;
    self.iconViews = [NSMutableArray array];
    self.highlightedIndex = -1;
    self.desktopHighlighted = NO;
}

- (void)updateHighlightForPoint:(CGPoint)p {
    CGFloat dist = hypot(p.x - self.startPoint.x, p.y - self.startPoint.y);
    BOOL desktop = dist > AGArcRadiusValue() + AGDesktopExtra;
    NSInteger best = -1;
    CGFloat bestDist = 52.0;
    if (!desktop) {
        for (NSInteger i = 0; i < (NSInteger)self.iconViews.count; i++) {
            CGPoint c = self.iconViews[i].center;
            CGFloat d = hypot(p.x - c.x, p.y - c.y);
            if (d < bestDist) { bestDist = d; best = i; }
        }
    }
    if (best != self.highlightedIndex || desktop != self.desktopHighlighted) {
        self.highlightedIndex = best;
        self.desktopHighlighted = desktop;
        self.overlay.desktopHighlighted = desktop;
        [self.overlay setNeedsDisplay];
        for (NSInteger i = 0; i < (NSInteger)self.iconViews.count; i++) {
            UIView *icon = self.iconViews[i];
            BOOL on = (i == best);
            // Original reflectHover: 1.5x over 0.16s with shadow.
            icon.layer.shadowColor = UIColor.blackColor.CGColor;
            icon.layer.shadowOffset = CGSizeMake(0, 5);
            [UIView animateWithDuration:0.16 animations:^{
                icon.transform = on ? CGAffineTransformMakeScale(1.5, 1.5)
                                    : CGAffineTransformIdentity;
                icon.layer.shadowOpacity = on ? 0.32 : 0;
                icon.layer.shadowRadius = on ? 10 : 0;
            }];
        }
        if (best >= 0 || desktop) {
            UIImpactFeedbackGenerator *haptic = [[UIImpactFeedbackGenerator alloc]
                initWithStyle:UIImpactFeedbackStyleLight];
            [haptic impactOccurred];
        }
        // Moving off an icon cancels hold-to-close; landing arms it.
        for (UIView *icon in self.iconViews) [[icon viewWithTag:99] removeFromSuperview];
        [self armHoldTimer];
    }
}

#pragma mark Hold-to-close / still-to-expand

- (void)armHoldTimer {
    [self.holdTimer invalidate];
    self.holdArmed = NO;
    if (self.highlightedIndex < 0) return;
    self.holdTimer = [NSTimer scheduledTimerWithTimeInterval:0.8 target:self
        selector:@selector(holdTimerFired) userInfo:nil repeats:NO];
}
- (void)holdTimerFired {
    if (self.highlightedIndex < 0) return;
    self.holdArmed = YES;
    UIView *icon = self.iconViews[self.highlightedIndex];
    icon.layer.borderColor = [UIColor systemRedColor].CGColor;
    icon.backgroundColor = [[UIColor systemRedColor] colorWithAlphaComponent:0.85];
    UILabel *x = [[UILabel alloc] initWithFrame:icon.bounds];
    x.text = @"✕"; x.textAlignment = NSTextAlignmentCenter;
    x.textColor = UIColor.whiteColor; x.font = [UIFont boldSystemFontOfSize:28];
    x.tag = 99;
    [icon addSubview:x];
    [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium] impactOccurred];
}
- (void)armStillTimer {
    [self.stillTimer invalidate];
    self.stillTimer = [NSTimer scheduledTimerWithTimeInterval:0.6 target:self
        selector:@selector(stillTimerFired) userInfo:nil repeats:NO];
}
- (void)stillTimerFired {
    // Finger stopped inside arc, not on an icon: expand to list panel.
    if (self.highlightedIndex >= 0 || self.desktopHighlighted || self.panel) return;
    CGFloat dist = hypot(self.lastPoint.x - self.startPoint.x, self.lastPoint.y - self.startPoint.y);
    if (dist < 40) return;
    [self showPanel];
}

#pragma mark List / settings panel

- (UIButton *)panelButton:(NSString *)title tag:(NSInteger)tag {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    [b setTitle:title forState:UIControlStateNormal];
    [b setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont systemFontOfSize:16];
    b.backgroundColor = [UIColor colorWithWhite:1 alpha:0.12];
    b.layer.cornerRadius = 12;
    b.tag = tag;
    return b;
}
- (void)showPanel {
    UIWindow *window = [self keyWindow];
    if (!window || self.panel) return;
    [self.holdTimer invalidate]; [self.stillTimer invalidate];
    UIView *dim = [[UIView alloc] initWithFrame:window.bounds];
    dim.tag = 99903;
    dim.backgroundColor = [UIColor colorWithWhite:0 alpha:0.45];
    [dim addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(panelDimTapped:)]];
    CGFloat w = MIN(320, window.bounds.size.width - 48);
    UIView *card = [[UIView alloc] initWithFrame:CGRectMake(
        (window.bounds.size.width - w) / 2, window.bounds.size.height * 0.22, w, 10)];
    card.backgroundColor = [UIColor colorWithWhite:0.14 alpha:0.97];
    card.layer.cornerRadius = 20;
    [dim addSubview:card];
    CGFloat y = 14;
    for (NSInteger i = 0; i < (NSInteger)self.tasks.count; i++) {
        NSDictionary *task = self.tasks[i];
        NSString *name = task[@"bundle"] ?: task[@"container"] ?: @"应用";
        UIButton *row = [self panelButton:name tag:i];
        row.frame = CGRectMake(14, y, w - 28, 48);
        row.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
        row.titleEdgeInsets = UIEdgeInsetsMake(0, 14, 0, 0);
        [row addTarget:self action:@selector(panelRowTapped:) forControlEvents:UIControlEventTouchUpInside];
        UILongPressGestureRecognizer *lp = [[UILongPressGestureRecognizer alloc]
            initWithTarget:self action:@selector(panelRowLongPressed:)];
        [row addGestureRecognizer:lp];
        [card addSubview:row];
        y += 56;
    }
    if (self.tasks.count == 0) {
        UILabel *empty = [[UILabel alloc] initWithFrame:CGRectMake(14, y, w - 28, 40)];
        empty.text = @"没有已打开的应用"; empty.textColor = UIColor.lightGrayColor;
        empty.textAlignment = NSTextAlignmentCenter;
        [card addSubview:empty]; y += 48;
    }
    y += 6;
    NSArray *titles = @[@"主页", @"关闭全部", @"设置"];
    CGFloat bw = (w - 28 - 16) / 3;
    for (NSInteger i = 0; i < 3; i++) {
        UIButton *b = [self panelButton:titles[i] tag:100 + i];
        b.frame = CGRectMake(14 + i * (bw + 8), y, bw, 46);
        [b addTarget:self action:@selector(panelBottomTapped:) forControlEvents:UIControlEventTouchUpInside];
        [card addSubview:b];
    }
    y += 60;
    CGRect f = card.frame; f.size.height = y; card.frame = f;
    [window addSubview:dim];
    self.panel = dim;
}
- (void)panelDimTapped:(UITapGestureRecognizer *)gr {
    UIView *card = gr.view.subviews.firstObject;
    if (!CGRectContainsPoint(card.frame, [gr locationInView:gr.view])) [self dismissPanel];
}
- (void)dismissPanel {
    [self.panel removeFromSuperview];
    self.panel = nil;
    [self hideArc];
}
- (void)panelRowTapped:(UIButton *)sender {
    NSDictionary *task = self.tasks[sender.tag];
    [self dismissPanel];
    AGSwitchToTask(task);
}
- (void)panelRowLongPressed:(UILongPressGestureRecognizer *)gr {
    if (gr.state != UIGestureRecognizerStateBegan) return;
    NSDictionary *task = self.tasks[gr.view.tag];
    AGTerminateTask(task);
    [self dismissPanel];
}
- (void)panelBottomTapped:(UIButton *)sender {
    if (sender.tag == 100) { [self dismissPanel]; AGGoDesktop(); }
    else if (sender.tag == 101) { [self dismissPanel]; AGTerminateAll(); }
    else [self showSettings];
}
- (void)showSettings {
    UIWindow *window = [self keyWindow];
    [self.panel removeFromSuperview]; self.panel = nil;
    UIView *dim = [[UIView alloc] initWithFrame:window.bounds];
    dim.tag = 99903;
    dim.backgroundColor = [UIColor colorWithWhite:0 alpha:0.45];
    [dim addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(panelDimTapped:)]];
    CGFloat w = MIN(320, window.bounds.size.width - 48);
    UIView *card = [[UIView alloc] initWithFrame:CGRectMake(
        (window.bounds.size.width - w) / 2, window.bounds.size.height * 0.3, w, 246)];
    card.backgroundColor = [UIColor colorWithWhite:0.14 alpha:0.97];
    card.layer.cornerRadius = 20;
    [dim addSubview:card];
    NSArray *labels = @[@"右边缘手势（关=左手）", @"下 1/4 区域（关=下 1/3）", @"显示应用名"];
    NSArray *keys = @[@"ArcGestureRightEdge", @"ArcGestureQuarterZone", @"ArcGestureShowNames"];
    for (NSInteger i = 0; i < 3; i++) {
        UILabel *l = [[UILabel alloc] initWithFrame:CGRectMake(18, 22 + i * 56, w - 90, 32)];
        l.text = labels[i]; l.textColor = UIColor.whiteColor; l.font = [UIFont systemFontOfSize:15];
        [card addSubview:l];
        UISwitch *sw = [[UISwitch alloc] initWithFrame:CGRectMake(w - 70, 20 + i * 56, 52, 32)];
        sw.on = (i == 1) ? AGQuarterZone()
                         : [[NSUserDefaults standardUserDefaults] boolForKey:keys[i]];
        sw.tag = i;
        [sw addTarget:self action:@selector(settingSwitchChanged:) forControlEvents:UIControlEventValueChanged];
        [card addSubview:sw];
    }
    UIButton *done = [self panelButton:@"完成" tag:0];
    done.frame = CGRectMake(14, 196, w - 28, 36);
    [done addTarget:self action:@selector(dismissPanel) forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:done];
    [window addSubview:dim];
    self.panel = dim;
}
- (void)settingSwitchChanged:(UISwitch *)sw {
    NSString *key = @[@"ArcGestureRightEdge", @"ArcGestureQuarterZone", @"ArcGestureShowNames"][sw.tag];
    [[NSUserDefaults standardUserDefaults] setBool:sw.on forKey:key];
    [self updateCaptureStrip];
}


- (void)handlePan:(UIPanGestureRecognizer *)pan {
    UIWindow *window = pan.view.window ?: [self keyWindow];
    if (!window) return;
    CGPoint p = [pan locationInView:window];
    switch (pan.state) {
        case UIGestureRecognizerStateBegan: {
            CGFloat reach = AGArcRadiusValue() * sin(1.05) + 40;
            CGFloat cy = MIN(MAX(p.y, reach), window.bounds.size.height - reach);
            self.startPoint = CGPointMake(AGRightEdge() ? window.bounds.size.width : 0, cy);
            AGLog(@"pan began p=(%.0f,%.0f) centreY=%.0f", p.x, p.y, cy);
            self.lastPoint = p;
            [self showArcInWindow:window];
            [self updateHighlightForPoint:p];
            [self armStillTimer];
            break;
        }
        case UIGestureRecognizerStateChanged:
            if (hypot(p.x - self.lastPoint.x, p.y - self.lastPoint.y) > 8) {
                self.lastPoint = p;
                [self armStillTimer];
            }
            [self updateHighlightForPoint:p];
            break;
        case UIGestureRecognizerStateEnded: {
            AGLog(@"pan ended p=(%.0f,%.0f) idx=%ld desktop=%d",
                  p.x, p.y, (long)self.highlightedIndex, self.desktopHighlighted);
            if (self.panel) break; // expanded list stays for tapping
            BOOL desktop = self.desktopHighlighted;
            BOOL close = self.holdArmed;
            NSInteger idx = self.highlightedIndex;
            NSDictionary *task = (idx >= 0 && idx < (NSInteger)self.tasks.count)
                ? self.tasks[idx] : nil;
            [self hideArc];
            if (desktop) {
                AGGoDesktop();
            } else if (task && close) {
                AGTerminateTask(task);
            } else if (task) {
                AGSwitchToTask(task);
            }
            break;
        }
        default:
            if (!self.panel) [self hideArc];
            break;
    }
}

@end

#pragma mark - Constructor

__attribute__((constructor))
static void AGPluginInit(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        [LCSwitcher setupIfNeeded];
    });
}
