// Runs the real Motion tweak on the Mac (Mac Catalyst, so real UIKit and Core
// Animation) against stand-ins for SpringBoard's Home Screen classes.
// RemoteCall is replaced by direct calls in this process. Run ./run.sh
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <dlfcn.h>
#import <math.h>
#import <stdio.h>
#import <stdlib.h>
#import <string.h>
#import "../../Cyanide/tweaks/motion.h"

static int gCalls, gFailures;
#define CHECK(ok, ...) do { if (!(ok)) { gFailures++; printf("FAIL: "); } else printf("ok:   "); printf(__VA_ARGS__); puts(""); } while (0)

#pragma mark - In-process RemoteCall

typedef uint64_t (*Fn8)(uint64_t, uint64_t, uint64_t, uint64_t, uint64_t, uint64_t, uint64_t, uint64_t);
uint64_t r_dlsym_call(int t, const char *fn, uint64_t a, uint64_t b, uint64_t c, uint64_t d, uint64_t e, uint64_t f, uint64_t g, uint64_t h)
{ gCalls++; return ((Fn8)dlsym(RTLD_DEFAULT, fn))(a, b, c, d, e, f, g, h); }
bool r_is_objc_ptr(uint64_t p) { return p >= 0x100000000ULL; }
bool r_last_call_ok(void) { return true; }
bool r_last_main_ok(void) { return true; }
uint64_t r_sel(const char *n) { return (uint64_t)(void *)sel_registerName(n); }
uint64_t r_class(const char *n) { return (uint64_t)(__bridge void *)objc_getClass(n); }
uint64_t r_alloc_str(const char *s) { return (uint64_t)strdup(s); }
void r_free(uint64_t p) { free((void *)p); }
bool remote_write(uint64_t d, const void *s, uint64_t n) { gCalls++; memcpy((void *)d, s, n); return true; }
bool remote_write64(uint64_t d, uint64_t v) { return remote_write(d, &v, 8); }
bool remote_read(uint64_t s, void *d, uint64_t n) { memcpy(d, (void *)s, n); return true; }
uint64_t r_msg2(uint64_t o, const char *s, uint64_t a, uint64_t b, uint64_t c, uint64_t d)
{ gCalls++; return o ? ((uint64_t (*)(uint64_t, SEL, uint64_t, uint64_t, uint64_t, uint64_t))objc_msgSend)(o, sel_registerName(s), a, b, c, d) : 0; }
uint64_t r_msg2_main(uint64_t o, const char *s, uint64_t a, uint64_t b, uint64_t c, uint64_t d) { return r_msg2(o, s, a, b, c, d); }
bool r_msg2_main_struct_ret(uint64_t o, const char *s, void *out, size_t n, const void *a, size_t an, const void *b, size_t bn, const void *c, size_t cn, const void *d, size_t dn)
{
    id obj = (__bridge id)(void *)o; SEL sel = sel_registerName(s);
    NSInvocation *i = [NSInvocation invocationWithMethodSignature:[obj methodSignatureForSelector:sel]];
    i.target = obj; i.selector = sel; [i invoke]; [i getReturnValue:out];
    return true;
}
uint64_t r_msg2_main_retained(uint64_t o, const char *s) { uint64_t v = r_msg2(o, s, 0, 0, 0, 0); if (v) r_msg2(v, "retain", 0, 0, 0, 0); return v; }
bool r_responds(uint64_t o, const char *s) { return r_msg2(o, "respondsToSelector:", r_sel(s), 0, 0, 0) & 0xff; }
void r_release(uint64_t o) { r_msg2(o, "release", 0, 0, 0, 0); }
uint64_t r_nsstr_retained(const char *s) { return (uint64_t)CFBridgingRetain([[NSString alloc] initWithUTF8String:s]); }
bool r_read_nsstring(uint64_t s, char *out, size_t n) { return s && [(__bridge NSString *)(void *)s getCString:out maxLength:n encoding:NSUTF8StringEncoding]; }
int r_array_items_of_class(uint64_t array, uint64_t cls, uint64_t *out, int cap)
{ int n = 0; for (id o in (__bridge NSArray *)(void *)array) if (n < cap && [o isKindOfClass:(__bridge Class)(void *)cls]) out[n++] = (uint64_t)(__bridge void *)o; return n; }
void log_user(const char *fmt, ...) { va_list ap; va_start(ap, fmt); vprintf(fmt, ap); va_end(ap); }
void log_write(const char *fmt, ...) { }

#pragma mark - SpringBoard stand-ins

@interface SBIconView : UIView @end
@implementation SBIconView @end

@interface SBIconListView : UIView @end
@implementation SBIconListView
- (void)layoutIconsIfNeeded {}
@end

@interface SBDockView : UIView @end
@implementation SBDockView @end

@interface SBFolderView : UIView
@property (nonatomic) UIScrollView *scrollView;
@property (nonatomic) NSArray *iconListViews;
@property (nonatomic) long long iconVisibilityHandling;
@end
@implementation SBFolderView @end

@interface Root : UIViewController
@property (nonatomic) SBFolderView *folderView;
@end
@implementation Root @end

@interface Manager : NSObject
@property (nonatomic) Root *rootFolderController;
@property (nonatomic) UIView *dockListView;
@end
@implementation Manager @end

@interface SBIconController : NSObject
@property (nonatomic) Manager *iconManager;
@property (nonatomic) UIView *dockListView;
+ (instancetype)sharedInstance;
@end
@implementation SBIconController
+ (instancetype)sharedInstance { static id c; if (!c) c = [self new]; return c; }
@end

static UIWindow *gWindow;
static SBFolderView *gFolder;
static UIScrollView *gScroll;
static SBDockView *gDock;
static CGFloat W, H;

static SBIconView *make_icon(CGFloat x, CGFloat y, UIColor *color)
{
    SBIconView *v = [[SBIconView alloc] initWithFrame:CGRectMake(x, y, 56, 56)];
    v.backgroundColor = color;
    return v;
}

// Page p sits at x = p * W, so its centre is p * W + W/2 and the tweak's
// superlayer.position.x / W gives back p. Five columns and six rows.
static SBIconListView *make_page(int p, int icons)
{
    SBIconListView *page = [[SBIconListView alloc] initWithFrame:CGRectMake(p * W, 0, W, H)];
    for (int i = 0; i < icons; i++) {
        const CGFloat x = W / 5.0 * (i % 5) + (W / 5.0 - 56) / 2.0;
        const CGFloat y = 30 + (i / 5) * 86.0 + 1.0 / 3.0;
        [page addSubview:make_icon(x, y, [UIColor colorWithHue:fmod(i * 0.035 + p * 0.33, 1) saturation:.7 brightness:.95 alpha:1])];
    }
    [gScroll addSubview:page];
    return page;
}

static SBDockView *make_dock(void)
{
    SBDockView *dock = [[SBDockView alloc] initWithFrame:CGRectMake(0, H - 100, W, 100)];
    for (int i = 0; i < 4; i++)
        [dock addSubview:make_icon(40 + i * 90, 22, [UIColor colorWithHue:i * 0.2 saturation:.7 brightness:.9 alpha:1])];
    return dock;
}

static void post(NSString *n, id o) { [NSNotificationCenter.defaultCenter postNotificationName:n object:o]; }
// Like SpringBoard's run loop, the pool drains after each event.
static void begin(void)
{
    @autoreleasepool { post(@"_UIScrollViewWillBeginDraggingNotification", gScroll); }
    @autoreleasepool { post(@"SBFolderControllerWillBeginScrollingNotification", nil); }
}
static void end(void) { @autoreleasepool { post(@"_UIScrollViewDidEndDeceleratingNotification", gScroll); } }
static void active(void) { @autoreleasepool { post(UIApplicationDidBecomeActiveNotification, nil); } }
static void spin(double s) { [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:s]]; }

#pragma mark - What Motion should have made

enum { E_ROT, E_SCAL, E_SKEW, E_FLIP, E_JUMP, E_TRANS };

typedef struct {
    MotionConfig cfg;
    int count;
    int selected[6];
} Expected;

static Expected expect_config(MotionConfig c)
{
    Expected e;
    memset(&e, 0, sizeof(e));
    e.cfg = c;
    if (c.rotation) e.selected[e.count++] = E_ROT;
    if (c.scaling) e.selected[e.count++] = E_SCAL;
    if (c.skew) e.selected[e.count++] = E_SKEW;
    if (c.flip) e.selected[e.count++] = E_FLIP;
    if (c.jump) e.selected[e.count++] = E_JUMP;
    if (c.transparency) e.selected[e.count++] = E_TRANS;
    return e;
}

static BOOL wants(Expected e, int effect, int slot)
{
    if (e.cfg.simultaneous) {
        for (int i = 0; i < e.count; i++) if (e.selected[i] == effect) return YES;
        return NO;
    }
    if (e.count <= 0) return NO;
    return e.selected[slot] == effect;
}

static CATransform3D expected_transform(Expected e, int slot, int colPhase, int rowPhase, double u)
{
    const double a = 2.0 * M_PI * u;
    CATransform3D t = CATransform3DIdentity;
    if (wants(e, E_ROT, slot))
        t = CATransform3DRotate(t, a, 0.0, 0.0, 1.0);
    if (wants(e, E_SCAL, slot)) {
        const CGFloat s = 1.0 + 0.30 * (0.5 - 0.5 * cos(a));
        t = CATransform3DScale(t, s, s, 1.0);
    }
    if (wants(e, E_SKEW, slot)) {
        CATransform3D skew = CATransform3DIdentity;
        skew.m21 = 0.38 * sin(a);
        t = CATransform3DConcat(t, skew);
    }
    if (wants(e, E_FLIP, slot)) {
        t.m34 = -1.0 / 600.0;
        t = CATransform3DRotate(t, a, 1.0, 0.0, 0.0);
    }
    CGFloat dx = 0.0, dy = 0.0;
    if (wants(e, E_JUMP, slot)) dy += -30.0 * (0.5 - 0.5 * cos(a));
    if (e.cfg.verticalWave) dy += 9.0 * sin(a + colPhase * M_PI_2);
    if (e.cfg.horizontalWave) dx = 9.0 * sin(a + rowPhase * M_PI_2);
    if (dx != 0.0 || dy != 0.0) t = CATransform3DTranslate(t, dx, dy, 0.0);
    return t;
}

static double transform_diff(CATransform3D a, CATransform3D b)
{
    const double *x = (const double *)&a, *y = (const double *)&b;
    double m = 0;
    for (int i = 0; i < 16; i++) m = fmax(m, fabs(x[i] - y[i]));
    return m;
}

static double key_for(CGPoint center, long page)
{
    return floor(center.x + 0.25) + 4096.0 * floor(center.y + 0.25) + 16777216.0 * (double)page;
}

static NSDictionary *motion_table(void) { return [gScroll.layer valueForKey:@"motionTable"]; }

static CALayer *icon_layer(int page, int icon)
{
    SBIconListView *p = gFolder.iconListViews[page];
    return ((UIView *)p.subviews[icon]).layer;
}

static CAKeyframeAnimation *keyframe_for(CALayer *layer, NSString *path)
{
    CAAnimationGroup *g = (CAAnimationGroup *)[layer animationForKey:@"cyanideMotion"];
    for (CAAnimation *a in g.animations) {
        if (![a isKindOfClass:CAKeyframeAnimation.class]) continue;
        CAKeyframeAnimation *k = (CAKeyframeAnimation *)a;
        if ([k.keyPath isEqualToString:path]) return k;
    }
    return nil;
}

static CATransform3D transform_at(CALayer *layer, int i)
{
    CAKeyframeAnimation *k = keyframe_for(layer, @"transform");
    if (!k || i >= (int)k.values.count) return CATransform3DIdentity;
    return [k.values[i] CATransform3DValue];
}

static double opacity_at(CALayer *layer, int i)
{
    CAKeyframeAnimation *k = keyframe_for(layer, @"opacity");
    if (!k || i >= (int)k.values.count) return -1;
    return [k.values[i] doubleValue];
}

// The installed animation against the expected keyframes: 17 values over 4 s,
// looping forever, endpoint copied from the first, shared phase and slot.
static double layer_error(CALayer *layer, Expected e, int row, int col, int cols, int *shape)
{
    *shape = 0;
    CAAnimationGroup *group = (CAAnimationGroup *)[layer animationForKey:@"cyanideMotion"];
    if (![group isKindOfClass:CAAnimationGroup.class]) { *shape = 1; return 99; }
    if (fabs(group.duration - 4.0) > 1e-6 || !isinf(group.repeatCount) || group.removedOnCompletion) { *shape = 2; return 99; }
    const int count = e.count;
    const int slot = (!e.cfg.simultaneous && count > 0) ? ((row * cols + col) % count) : 0;
    const double phase = (!e.cfg.simultaneous && count > 0) ? (double)slot / (double)count : 0.0;
    const int colPhase = e.cfg.verticalWave ? (col % 4) : 0;
    const int rowPhase = e.cfg.horizontalWave ? (row % 4) : 0;
    const BOOL showOpacity = wants(e, E_TRANS, slot);
    CAKeyframeAnimation *tr = nil, *op = nil;
    for (CAAnimation *a in group.animations) {
        if (![a isKindOfClass:CAKeyframeAnimation.class]) { *shape = 3; return 99; }
        CAKeyframeAnimation *k = (CAKeyframeAnimation *)a;
        if ([k.keyPath isEqualToString:@"transform"]) tr = k;
        else if ([k.keyPath isEqualToString:@"opacity"]) op = k;
    }
    if (tr == nil || group.animations.count != (showOpacity ? (NSUInteger)2 : (NSUInteger)1)) { *shape = 4; return 99; }
    if (showOpacity != (op != nil)) { *shape = 5; return 99; }
    if (tr.values.count != 17 || tr.keyTimes.count != 17 || fabs(tr.duration - 4.0) > 1e-6) { *shape = 6; return 99; }
    for (CAAnimation *a in group.animations) if (a.repeatCount != 0.0) { *shape = 7; return 99; }
    double worst = 0;
    for (int i = 0; i < 17; i++) {
        if (fabs([tr.keyTimes[i] doubleValue] - (double)i / 16.0) > 1e-6) { *shape = 8; return 99; }
        id value = tr.values[i];
        if (![value isKindOfClass:NSValue.class]) { *shape = 9; return 99; }
        const double base = i < 16 ? (double)i / 16.0 : 0.0;
        double u = fmod(base + phase, 1.0);
        if (u < 0.0) u += 1.0;
        CATransform3D want = expected_transform(e, slot, colPhase, rowPhase, u);
        CATransform3D got = [value CATransform3DValue];
        worst = fmax(worst, transform_diff(got, want));
        if (op != nil) {
            if (![op.values[i] isKindOfClass:NSNumber.class]) { *shape = 10; return 99; }
            const double alpha = 0.65 + 0.35 * cos(2.0 * M_PI * u);
            worst = fmax(worst, fabs([op.values[i] doubleValue] - alpha));
        }
    }
    // The last keyframe copies the first, and opacity loops with it.
    worst = fmax(worst, transform_diff([tr.values[0] CATransform3DValue], [tr.values[16] CATransform3DValue]));
    if (op != nil) {
        if (op.values.count != 17 || op.keyTimes.count != 17 || fabs(op.duration - 4.0) > 1e-6) { *shape = 11; return 99; }
        for (int i = 0; i < 17; i++)
            if (fabs([op.keyTimes[i] doubleValue] - (double)i / 16.0) > 1e-6) { *shape = 12; return 99; }
        if (fabs([op.values[0] doubleValue] - [op.values[16] doubleValue]) > 1e-9) { *shape = 13; return 99; }
    }
    return worst;
}

static int unique_groups(NSDictionary *table)
{
    NSMutableSet<NSValue *> *seen = [NSMutableSet set];
    for (id value in table.allValues) [seen addObject:[NSValue valueWithPointer:(__bridge const void *)value]];
    return (int)seen.count;
}

static int verify_icon(CALayer *layer, Expected e, int row, int col, int cols, double key, double *worst)
{
    id bound = [layer valueForKey:@"motionKey"];
    if (![bound isKindOfClass:NSNumber.class] || fabs([bound doubleValue] - key) > 0.5) return 1;
    NSDictionary *table = motion_table();
    if (![table isKindOfClass:NSDictionary.class] || table[@(key)] == nil) return 2;
    int shape = 0;
    double err = layer_error(layer, e, row, col, cols, &shape);
    if (shape != 0) return 10 + shape;
    if (err > *worst) *worst = err;
    if (err > 1e-5) return 30;
    return 0;
}

static int verify_all(Expected e, BOOL withDock, long dockPage, double *worst)
{
    int bad = 0, n = 0;
    NSArray *pages = gFolder.iconListViews;
    for (NSUInteger p = 0; p < pages.count; p++) {
        SBIconListView *page = pages[p];
        const long pageNumber = (long)floor(page.center.x / W);
        NSArray *icons = page.subviews;
        for (NSUInteger i = 0; i < icons.count; i++) {
            UIView *v = icons[i];
            bad += verify_icon(v.layer, e, (int)(i / 5), (int)(i % 5), 5, key_for(v.center, pageNumber), worst) != 0;
            n++;
        }
    }
    if (withDock) {
        NSArray *icons = gDock.subviews;
        for (NSUInteger i = 0; i < icons.count; i++) {
            UIView *v = icons[i];
            bad += verify_icon(v.layer, e, 0, (int)i, 4, key_for(v.center, dockPage), worst) != 0;
            n++;
        }
    }
    return n > 0 ? bad : -1;
}

static void check_case(const char *name, Expected e, BOOL withDock, int groups, int entries)
{
    double worst = 0;
    int bad = verify_all(e, withDock, 6, &worst);
    NSDictionary *table = motion_table();
    BOOL shape = [table isKindOfClass:NSDictionary.class] && (int)table.count == entries && unique_groups(table) == groups;
    CHECK(bad == 0 && worst < 1e-5 && shape,
          "%s: %d bad, %lu entries (want %d), %d shared group(s) (want %d), worst %.2g",
          name, bad, (unsigned long)table.count, entries, unique_groups(table), groups, worst);
}

static int leftovers(void)
{
    int left = 0;
    for (SBIconListView *page in gFolder.iconListViews) {
        left += (int)page.layer.animationKeys.count;
        for (UIView *v in page.subviews)
            left += (int)v.layer.animationKeys.count + ([v.layer valueForKey:@"motionKey"] != nil);
    }
    for (UIView *v in gDock.subviews)
        left += (int)v.layer.animationKeys.count + ([v.layer valueForKey:@"motionKey"] != nil);
    for (NSString *k in @[@"motionTable", @"motionNone", @"motionDock", @"motionPages", @"motionPagesTodo",
                          @"motionDockTodo", @"motionPagesLoop", @"motionDockLoop", @"motionState"])
        left += [gScroll.layer valueForKey:k] != nil;
    return left;
}

static void check_transform(const char *name, CATransform3D got, CATransform3D want)
{
    CHECK(transform_diff(got, want) < 1e-6, "%s", name);
}

#pragma mark - Tests

static void test_lifecycle(void)
{
    printf("--- apply, replace, stop\n");
    MotionConfig none = {0};
    CHECK(!motion_apply_in_session(none), "no effect selected changes nothing");
    CHECK(gFolder.iconVisibilityHandling == 1 && leftovers() == 0 && motion_table() == nil,
          "and leaves the Home Screen alone");

    MotionConfig cfg = { .rotation = true, .scaling = true, .jump = true };
    Expected e = expect_config(cfg);
    CHECK(motion_apply_in_session(cfg), "rotation + scaling + jump applies");
    CHECK(gFolder.iconVisibilityHandling == 2, "asks for every page's icons");
    check_case("cycling", e, YES, 3, 184);
    motion_forget_remote_state();
    CHECK([gScroll.layer valueForKey:@"motionState"] != nil, "forget leaves SpringBoard's animations running");

    MotionConfig one = { .rotation = true, .simultaneous = true };
    Expected e1 = expect_config(one);
    CHECK(motion_apply_in_session(one), "applying again replaces the running animations");
    check_case("rotation only", e1, YES, 1, 184);
    int extra = 0;
    for (UIView *v in [gFolder.iconListViews[0] subviews]) extra += v.layer.animationKeys.count != 1;
    CHECK(extra == 0, "one animation per icon after replacing");

    CHECK(motion_stop_in_session(), "turns off");
    CHECK(gFolder.iconVisibilityHandling == 1 && leftovers() == 0,
          "restores handling and removes every animation and layer key");
    CHECK(motion_stop_in_session(), "turning off again is harmless");
    CHECK(gFolder.iconVisibilityHandling == 1 && leftovers() == 0, "and still changes nothing");

    // A handling value SpringBoard didn't expect comes back as the default.
    gFolder.iconVisibilityHandling = 5;
    CHECK(motion_apply_in_session(cfg) && gFolder.iconVisibilityHandling == 2, "applies from an unexpected handling value");
    CHECK(motion_stop_in_session() && gFolder.iconVisibilityHandling == 1 && leftovers() == 0,
          "restores the usable default instead of the bad value");
}

static void test_effects(void)
{
    printf("--- each effect on its own\n");
    struct { const char *name; MotionConfig cfg; int groups; } cases[] = {
        { "rotation",      { .rotation = true, .simultaneous = true }, 1 },
        { "scaling",       { .scaling = true, .simultaneous = true }, 1 },
        { "skew",          { .skew = true, .simultaneous = true }, 1 },
        { "flip",          { .flip = true, .simultaneous = true }, 1 },
        { "jump",          { .jump = true, .simultaneous = true }, 1 },
        { "transparency",  { .transparency = true, .simultaneous = true }, 1 },
        { "vertical wave", { .verticalWave = true }, 4 },
        { "horizontal wave", { .horizontalWave = true }, 4 },
    };
    for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); i++) {
        Expected e = expect_config(cases[i].cfg);
        CHECK(motion_apply_in_session(cases[i].cfg), "%s applies", cases[i].name);
        check_case(cases[i].name, e, YES, cases[i].groups, 184);

        CALayer *l0 = icon_layer(0, 0);
        if (i == 0) {
            check_transform("  rotation: a quarter turn at u = 1/4", transform_at(l0, 4),
                            CATransform3DRotate(CATransform3DIdentity, M_PI_2, 0, 0, 1));
        } else if (i == 1) {
            check_transform("  scaling: 1.30 at the peak", transform_at(l0, 8),
                            CATransform3DScale(CATransform3DIdentity, 1.3, 1.3, 1.0));
        } else if (i == 2) {
            CATransform3D want = CATransform3DIdentity;
            want.m21 = 0.38;
            check_transform("  skew: leans 0.38 at a quarter turn", transform_at(l0, 4), want);
        } else if (i == 3) {
            CATransform3D want = CATransform3DIdentity;
            want.m34 = -1.0 / 600.0;
            want = CATransform3DRotate(want, M_PI_2, 1.0, 0.0, 0.0);
            check_transform("  flip: half turn around X with perspective", transform_at(l0, 4), want);
        } else if (i == 4) {
            check_transform("  jump: 30 points up at the peak", transform_at(l0, 8),
                            CATransform3DTranslate(CATransform3DIdentity, 0, -30, 0));
        } else if (i == 5) {
            CHECK(fabs(opacity_at(l0, 0) - 1.0) < 1e-6 && fabs(opacity_at(l0, 8) - 0.30) < 1e-6 &&
                  fabs(opacity_at(l0, 12) - 0.65) < 1e-6 && opacity_at(l0, 16) == opacity_at(l0, 0),
                  "  transparency: 1.0 -> 0.30 -> 0.65 -> 1.0");
        } else if (i == 6) {
            check_transform("  vertical wave: column 0 is 9 points up at a quarter turn", transform_at(l0, 4),
                            CATransform3DTranslate(CATransform3DIdentity, 0, 9, 0));
            check_transform("  vertical wave: column 1 is in step with column 0 a quarter turn later", transform_at(icon_layer(0, 1), 0),
                            CATransform3DTranslate(CATransform3DIdentity, 0, 9, 0));
        } else if (i == 7) {
            check_transform("  horizontal wave: row 0 is 9 points right at a quarter turn", transform_at(l0, 4),
                            CATransform3DTranslate(CATransform3DIdentity, 9, 0, 0));
            check_transform("  horizontal wave: row 1 is in step with row 0 a quarter turn later", transform_at(icon_layer(0, 5), 0),
                            CATransform3DTranslate(CATransform3DIdentity, 9, 0, 0));
        }
    }
}

static void test_simultaneous_all(void)
{
    printf("--- everything at once\n");
    MotionConfig all = { .rotation = true, .scaling = true, .skew = true, .flip = true, .jump = true,
                         .transparency = true, .verticalWave = true, .horizontalWave = true, .simultaneous = true };
    Expected e = expect_config(all);
    CHECK(motion_apply_in_session(all), "all effects together applies");
    check_case("all effects", e, YES, 16, 184);
}

static void test_cycling(void)
{
    printf("--- taking turns, Simultaneous off\n");
    MotionConfig cfg = { .rotation = true, .scaling = true, .jump = true };
    Expected e = expect_config(cfg);
    CHECK(motion_apply_in_session(cfg), "turns cycle applies");
    check_case("grid cycling", e, YES, 3, 184);

    for (NSUInteger i = 0; i < gDock.subviews.count; i++) {
        UIView *v = gDock.subviews[i];
        int shape = 0;
        double err = layer_error(v.layer, e, 0, (int)i, 4, &shape);
        CHECK(shape == 0 && err < 1e-5 && fabs([[v.layer valueForKey:@"motionKey"] doubleValue] - key_for(v.center, 6)) < 0.5,
              "dock icon %lu takes slot %d", (unsigned long)i, (int)(i % 3));
    }
    // Page 2, icon 8 is row 1, column 3: grid index 1*5 + 3 = 8, slot 2.
    int shape = 0;
    double err = layer_error(icon_layer(2, 8), e, 1, 3, 5, &shape);
    CHECK(shape == 0 && err < 1e-5, "page 2 icon 8 takes grid index 8 %% 3 = 2");

    printf("--- a wave adds its column/row phase on top\n");
    MotionConfig wave = { .rotation = true, .scaling = true, .verticalWave = true };
    Expected ew = expect_config(wave);
    CHECK(motion_apply_in_session(wave), "cycling with a vertical wave applies");
    check_case("cycling + wave", ew, YES, 8, 184);
    shape = 0;
    err = layer_error(icon_layer(0, 1), ew, 0, 1, 5, &shape);
    CHECK(shape == 0 && err < 1e-5, "row 0 column 1 combines slot 1's phase with column 1's wave phase");
}

static void test_dock(void)
{
    printf("--- dock and no dock\n");
    Manager *manager = SBIconController.sharedInstance.iconManager;
    UIView *saved = manager.dockListView;
    MotionConfig cfg = { .rotation = true, .simultaneous = true };
    Expected e = expect_config(cfg);

    manager.dockListView = nil;
    SBIconController.sharedInstance.dockListView = nil;
    CHECK(motion_apply_in_session(cfg), "applies without a dock");
    check_case("no dock", e, NO, 1, 180);
    NSArray *dock = [gScroll.layer valueForKey:@"motionDock"];
    CHECK([dock isKindOfClass:NSArray.class] && dock.count == 0, "the dock list is the empty sentinel");
    CHECK(motion_stop_in_session() && gFolder.iconVisibilityHandling == 1 && leftovers() == 0, "turns off without a dock");

    SBIconController.sharedInstance.dockListView = gDock;
    CHECK(motion_apply_in_session(cfg), "falls back to the controller's dock view");
    check_case("controller dock", e, YES, 1, 184);
    NSArray *animDock = [gScroll.layer valueForKey:@"motionDock"];
    CHECK([animDock isKindOfClass:NSArray.class] && animDock.count == 1 && animDock[0] == gDock.layer,
          "the dock list holds the dock layer");
    CHECK(motion_stop_in_session(), "stops again");
    SBIconController.sharedInstance.dockListView = nil;
    manager.dockListView = saved;
}

static void test_changes(void)
{
    printf("--- changes while it runs\n");
    MotionConfig cfg = { .rotation = true, .scaling = true, .jump = true };
    Expected e = expect_config(cfg);
    CHECK(motion_apply_in_session(cfg), "changes: applies");
    SBIconListView *p0 = gFolder.iconListViews[0];
    SBIconListView *p3 = gFolder.iconListViews[3];

    // An icon added to the empty last page at row 0, column 2.
    SBIconView *added = make_icon(W / 5.0 * 2 + (W / 5.0 - 56) / 2.0, 30 + 1.0 / 3.0, [UIColor blueColor]);
    [p3 addSubview:added];

    // A page added after the tweak was applied: spare pages were ready for it.
    SBIconListView *newPage = make_page(4, 30);
    gFolder.iconListViews = [gFolder.iconListViews arrayByAddingObject:newPage];

    // One icon moved to another grid slot, one that lost its animation.
    UIView *moved = p0.subviews[0];
    const CGPoint home = moved.center;
    moved.center = p0.subviews[29].center;
    UIView *wiped = p0.subviews[3];
    [wiped.layer removeAllAnimations];
    gFolder.iconVisibilityHandling = 1;
    [gWindow layoutIfNeeded];

    begin();
    CHECK(gFolder.iconVisibilityHandling == 2, "a refresh asks for every page's icons again");
    int shape = 0;
    double err = layer_error(added.layer, e, 0, 2, 5, &shape);
    CHECK(shape == 0 && err < 1e-5 && fabs([[added.layer valueForKey:@"motionKey"] doubleValue] - key_for(added.center, 3)) < 0.5,
          "an added icon gets the effect for its place");
    int pageOK = 1;
    for (NSUInteger i = 0; i < newPage.subviews.count; i++) {
        UIView *v = newPage.subviews[i];
        int s = 0;
        double e2 = layer_error(v.layer, e, (int)(i / 5), (int)(i % 5), 5, &s);
        if (s != 0 || e2 >= 1e-5 ||
            fabs([[v.layer valueForKey:@"motionKey"] doubleValue] - key_for(v.center, 4)) >= 0.5) pageOK = 0;
    }
    CHECK(pageOK == 1, "an added page gets the effect");
    CHECK([wiped.layer animationForKey:@"cyanideMotion"] != nil &&
          fabs([[wiped.layer valueForKey:@"motionKey"] doubleValue] - key_for(wiped.center, 0)) < 0.5,
          "an icon that lost its animation gets it back");
    CHECK([moved.layer animationForKey:@"cyanideMotion"] != nil &&
          fabs([[moved.layer valueForKey:@"motionKey"] doubleValue] - [[p0.subviews[29].layer valueForKey:@"motionKey"] doubleValue]) < 0.5,
          "a moved icon gets the one for its new place");

    // Becoming active is one of the notifications too.
    [p0.subviews[5].layer removeAllAnimations];
    [gWindow layoutIfNeeded];
    active();
    CHECK([p0.subviews[5].layer animationForKey:@"cyanideMotion"] != nil, "becoming active brings back a lost animation");

    moved.center = home;
    [gWindow layoutIfNeeded];
    begin();
    CHECK(fabs([[moved.layer valueForKey:@"motionKey"] doubleValue] - key_for(moved.center, 0)) < 0.5,
          "moved back, it gets its old animation again");
    end();

    CHECK(motion_stop_in_session() && gFolder.iconVisibilityHandling == 1 && leftovers() == 0,
          "changes: turns off and leaves nothing behind");

    // Once off, a notification must not bring anything back.
    SBIconView *late = make_icon(W / 5.0 * 1 + (W / 5.0 - 56) / 2.0, 30 + 86 + 1.0 / 3.0, [UIColor greenColor]);
    [p3 addSubview:late];
    [gWindow layoutIfNeeded];
    begin();
    active();
    CHECK(gFolder.iconVisibilityHandling == 1 && [late.layer animationForKey:@"cyanideMotion"] == nil && leftovers() == 0,
          "no notification brings it back after turning off");
    [late removeFromSuperview];
}

static void test(void)
{
    W = gWindow.bounds.size.width; H = gWindow.bounds.size.height;
    gWindow.backgroundColor = [UIColor colorWithRed:.08 green:.1 blue:.2 alpha:1];
    Root *root = (Root *)gWindow.rootViewController;
    gFolder = [[SBFolderView alloc] initWithFrame:gWindow.bounds];
    gFolder.iconVisibilityHandling = 1;
    gScroll = [[UIScrollView alloc] initWithFrame:gWindow.bounds];
    gScroll.contentSize = CGSizeMake(6 * W, H);
    gScroll.pagingEnabled = YES;
    gScroll.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    gScroll.showsHorizontalScrollIndicator = NO;
    [root.view addSubview:gFolder];
    [gFolder addSubview:gScroll];
    gFolder.scrollView = gScroll;
    gFolder.iconListViews = @[make_page(0, 30), make_page(1, 30), make_page(2, 7), make_page(3, 0)];
    gDock = make_dock();
    [root.view addSubview:gDock];
    root.folderView = gFolder;
    SBIconController *shared = SBIconController.sharedInstance;
    shared.iconManager = [Manager new];
    shared.iconManager.rootFolderController = root;
    shared.iconManager.dockListView = gDock;
    shared.dockListView = nil;
    [gWindow layoutIfNeeded];
    spin(.2);

    test_lifecycle();
    test_effects();
    test_simultaneous_all();
    test_cycling();
    test_dock();
    test_changes();
    printf(gFailures ? "%d FAILED\n" : "all passed\n", gFailures);
    exit(gFailures != 0);
}

@interface Scene : UIResponder <UIWindowSceneDelegate> @end
@implementation Scene
- (void)scene:(UIScene *)s willConnectToSession:(id)a options:(id)o
{
    UIWindowScene *w = (id)s; w.sizeRestrictions.minimumSize = w.sizeRestrictions.maximumSize = CGSizeMake(440, 640);
    gWindow = [[UIWindow alloc] initWithWindowScene:w];
    gWindow.rootViewController = [Root new];
    [gWindow makeKeyAndVisible];
    [NSTimer scheduledTimerWithTimeInterval:.7 repeats:NO block:^(NSTimer *t) { test(); }];
}
@end
@interface App : UIResponder <UIApplicationDelegate> @end
@implementation App
- (UISceneConfiguration *)application:(id)a configurationForConnectingSceneSession:(UISceneSession *)s options:(id)o
{ UISceneConfiguration *c = [[UISceneConfiguration alloc] initWithName:nil sessionRole:s.role]; c.delegateClass = Scene.class; return c; }
@end
int main(int argc, char **argv) { setvbuf(stdout, 0, _IONBF, 0); @autoreleasepool { return UIApplicationMain(argc, argv, nil, @"App"); } }
