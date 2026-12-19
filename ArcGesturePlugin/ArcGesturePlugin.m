// ArcGesturePlugin.m
// Gesture-only sidebar plugin for Gnoix (replaces built-in LCSwitcher).
// No floating bead: left-edge swipe (lower 1/3, left-handed) opens an
// arc menu of running apps; slide to an icon and release to switch,
// slide beyond the yellow arc and release to go desktop/home,
// release inside the arc to cancel.
// Talks to Gnoix only through runtime lookup of GnoixMultitaskBridge /
// MultitaskWindowManager — no link-time dependency on host symbols.

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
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

#pragma mark - Arc overlay

static const CGFloat AGArcRadius = 190.0;
static const CGFloat AGDesktopExtra = 52.0; // beyond radius+this = desktop
static const CGFloat AGIconSize = 56.0;

@interface AGArcOverlayView : UIView
@property (nonatomic, assign) CGPoint centerPoint;
@property (nonatomic, assign) BOOL desktopHighlighted;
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
    // Yellow arc line (the desktop threshold boundary).
    UIColor *color = self.desktopHighlighted
        ? [UIColor systemYellowColor]
        : [[UIColor systemYellowColor] colorWithAlphaComponent:0.75];
    CGContextSetStrokeColorWithColor(ctx, color.CGColor);
    CGContextSetLineWidth(ctx, self.desktopHighlighted ? 4.0 : 2.5);
    CGFloat a0 = -1.25, a1 = 1.25; // radians around +x axis
    CGContextAddArc(ctx, self.centerPoint.x, self.centerPoint.y,
                    AGArcRadius + AGDesktopExtra * 0.5, a0, a1, 0);
    CGContextStrokePath(ctx);
    if (self.desktopHighlighted) {
        NSString *label = @"桌面";
        NSDictionary *attrs = @{NSFontAttributeName: [UIFont boldSystemFontOfSize:17],
                                NSForegroundColorAttributeName: [UIColor systemYellowColor]};
        CGSize size = [label sizeWithAttributes:attrs];
        [label drawAtPoint:CGPointMake(self.centerPoint.x + AGArcRadius + AGDesktopExtra - size.width,
                                       self.centerPoint.y - size.height / 2)
            withAttributes:attrs];
    }
}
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
    UIWindow *window = [self keyWindow];
    if (!window) {
        if (attempt < 40) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{ [self installWithRetry:attempt + 1]; });
        }
        return;
    }
    if (self.installedWindow == window && self.pan) return;
    if (self.pan && self.installedWindow) {
        [self.installedWindow removeGestureRecognizer:self.pan];
    }
    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc]
        initWithTarget:self action:@selector(handlePan:)];
    pan.delegate = self;
    pan.cancelsTouchesInView = NO;
    pan.delaysTouchesBegan = NO;
    pan.maximumNumberOfTouches = 1;
    [window addGestureRecognizer:pan];
    self.pan = pan;
    self.installedWindow = window;
    NSLog(@"[ArcGesture] installed on key window %@", window);
}

#pragma mark Gesture gating: left physical edge, lower 1/3 (left-handed)

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gr shouldReceiveTouch:(UITouch *)touch {
    UIWindow *window = gr.view.window ?: [self keyWindow];
    if (!window) return NO;
    CGPoint p = [touch locationInView:window];
    if (p.x > 24.0) return NO;
    if (p.y < window.bounds.size.height * (2.0 / 3.0)) return NO;
    return YES;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gr
    shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other {
    return YES;
}

#pragma mark Arc menu

- (CGPoint)iconCenterForIndex:(NSInteger)i count:(NSInteger)count {
    CGFloat spread = count > 1 ? 2.1 : 0.0; // total radians
    CGFloat angle = count > 1 ? (-spread / 2 + spread * i / (count - 1)) : 0;
    return CGPointMake(self.startPoint.x + AGArcRadius * cos(angle),
                       self.startPoint.y + AGArcRadius * sin(angle));
}

- (void)showArcInWindow:(UIWindow *)window {
    [self hideArc];
    self.tasks = AGRunningTasks();
    AGArcOverlayView *overlay = [[AGArcOverlayView alloc] initWithFrame:window.bounds];
    overlay.centerPoint = self.startPoint;
    [window addSubview:overlay];
    self.overlay = overlay;
    self.iconViews = [NSMutableArray array];
    NSInteger count = self.tasks.count;
    for (NSInteger i = 0; i < count; i++) {
        NSDictionary *task = self.tasks[i];
        CGPoint c = [self iconCenterForIndex:i count:count];
        UIView *icon = [[UIView alloc] initWithFrame:CGRectMake(
            c.x - AGIconSize / 2, c.y - AGIconSize / 2, AGIconSize, AGIconSize)];
        icon.layer.cornerRadius = AGIconSize / 2;
        icon.clipsToBounds = YES;
        icon.backgroundColor = [UIColor colorWithWhite:0.18 alpha:0.92];
        icon.layer.borderWidth = 1.0;
        icon.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.35].CGColor;
        UIImage *snap = AGSnapshot(task[@"container"] ?: task[@"token"]);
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
            label.font = [UIFont boldSystemFontOfSize:24];
            [icon addSubview:label];
        }
        [overlay addSubview:icon];
        [self.iconViews addObject:icon];
    }
    overlay.alpha = 0;
    [UIView animateWithDuration:0.15 animations:^{ overlay.alpha = 1; }];
}

- (void)hideArc {
    [self.overlay removeFromSuperview];
    self.overlay = nil;
    self.iconViews = [NSMutableArray array];
    self.highlightedIndex = -1;
    self.desktopHighlighted = NO;
}

- (void)updateHighlightForPoint:(CGPoint)p {
    CGFloat dist = hypot(p.x - self.startPoint.x, p.y - self.startPoint.y);
    BOOL desktop = dist > AGArcRadius + AGDesktopExtra;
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
            icon.transform = on ? CGAffineTransformMakeScale(1.25, 1.25) : CGAffineTransformIdentity;
            icon.layer.borderColor = on ? [UIColor systemYellowColor].CGColor
                                        : [UIColor colorWithWhite:1 alpha:0.35].CGColor;
            icon.layer.borderWidth = on ? 2.5 : 1.0;
        }
        if (best >= 0 || desktop) {
            UIImpactFeedbackGenerator *haptic = [[UIImpactFeedbackGenerator alloc]
                initWithStyle:UIImpactFeedbackStyleLight];
            [haptic impactOccurred];
        }
    }
}

- (void)handlePan:(UIPanGestureRecognizer *)pan {
    UIWindow *window = pan.view.window ?: [self keyWindow];
    if (!window) return;
    CGPoint p = [pan locationInView:window];
    switch (pan.state) {
        case UIGestureRecognizerStateBegan: {
            self.startPoint = CGPointMake(0, p.y);
            [self showArcInWindow:window];
            [self updateHighlightForPoint:p];
            break;
        }
        case UIGestureRecognizerStateChanged:
            [self updateHighlightForPoint:p];
            break;
        case UIGestureRecognizerStateEnded: {
            BOOL desktop = self.desktopHighlighted;
            NSInteger idx = self.highlightedIndex;
            NSDictionary *task = (idx >= 0 && idx < (NSInteger)self.tasks.count)
                ? self.tasks[idx] : nil;
            [self hideArc];
            if (desktop) {
                AGGoDesktop();
            } else if (task) {
                AGSwitchToTask(task);
            }
            break;
        }
        default:
            [self hideArc];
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
