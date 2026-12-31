//
//  motion.m
//  Cyanide
//
//  See motion.h.
//
//  A native 64-bit reimplementation of Motion by Johnny Corbett (J. Corbett)
//  and Joel Einbinder (J. Einbinder), 2012: the Home Screen icons move
//  continuously, with rotation, scaling, skew, flip, jump, transparency and
//  vertical/horizontal waves. The animations are worked out here, once, and
//  sent to SpringBoard as ordinary Core Animation keyframes. SpringBoard then
//  plays them by itself until they are turned off or SpringBoard restarts.
//
//  Everything hangs off the Home Screen scroll view's layer (CALayer keeps any
//  key), so it is found again after Cyanide restarts and goes away with
//  SpringBoard. The keyframes are shared between grid slots where possible, so
//  the archive sent over stays small.
//

#import "motion.h"
#import "remote_objc.h"
#import "../LogTextView.h"
#import "../TaskRop/RemoteCall.h"

#import <QuartzCore/QuartzCore.h>
#import <UIKit/UIKit.h>
#import <limits.h>
#import <math.h>
#import <stdio.h>
#import <string.h>

// Pages with animations ready beyond the last one, for pages added later.
#define MTN_SPARE_PAGES 2
// Layers one bind pass can handle; more are done by the next pass.
#define MTN_LOOP_DOUBLINGS 7
// -[SBFolderView iconVisibilityHandling]: 2 keeps the icons of every page
// built. The default, 1, only builds the columns that are on screen.
#define MTN_ALL_PAGES_VISIBLE 2
#define MTN_MAX_ANIMATIONS 4096
#define MTN_CHUNK 16384

#define MTN_PERIOD 4.0
#define MTN_INTERVALS 16

// Animation key, and the keys on the scroll view's layer and icon layers.
#define MTN_ANIM   "cyanideMotion"
#define MTN_STATE  "motionState"
#define MTN_KEY    "motionKey"    // on a bound layer: which animation it has

// Cell numbers.
enum { C_RUN, C_PAGES, C_ENUM, C_LAYER, C_KEY, C_ANIM, C_TODO, C_COUNT };
// Places in the state array.
enum { M_KEEP, M_BIND, M_HANDLING, M_COUNT };

// The six effects that can play one at a time or together. The last three are
// the waves; they always play in addition to the first six.
enum { MTN_ROTATION, MTN_SCALING, MTN_SKEW, MTN_FLIP, MTN_JUMP, MTN_TRANSPARENCY, MTN_NONWAVE_COUNT };

static bool mtn_nonwave_selected(MotionConfig c, int effect)
{
    switch (effect) {
        case MTN_ROTATION:     return c.rotation;
        case MTN_SCALING:      return c.scaling;
        case MTN_SKEW:         return c.skew;
        case MTN_FLIP:         return c.flip;
        case MTN_JUMP:         return c.jump;
        case MTN_TRANSPARENCY: return c.transparency;
        default:               return false;
    }
}

static int mtn_nonwave_count(MotionConfig c)
{
    int count = 0;
    for (int i = 0; i < MTN_NONWAVE_COUNT; i++) if (mtn_nonwave_selected(c, i)) count++;
    return count;
}

// With Simultaneous off, only the selected effect for this slot plays.
static bool mtn_nonwave_at_slot(MotionConfig c, int effect, int slot, int count)
{
    if (c.simultaneous) return mtn_nonwave_selected(c, effect);
    if (count <= 0) return false;
    int seen = 0;
    for (int i = 0; i < MTN_NONWAVE_COUNT; i++) {
        if (!mtn_nonwave_selected(c, i)) continue;
        if (seen == slot) return i == effect;
        seen++;
    }
    return false;
}

static bool mtn_any_selected(MotionConfig c)
{
    return c.rotation || c.scaling || c.skew || c.flip || c.jump ||
           c.transparency || c.verticalWave || c.horizontalWave;
}

#pragma mark - Baking

static CATransform3D mtn_transform(MotionConfig c, int slot, int count, int colPhase, int rowPhase, double u)
{
    const double a = 2.0 * M_PI * u;
    CATransform3D t = CATransform3DIdentity;

    if (mtn_nonwave_at_slot(c, MTN_ROTATION, slot, count))
        t = CATransform3DRotate(t, a, 0.0, 0.0, 1.0);

    if (mtn_nonwave_at_slot(c, MTN_SCALING, slot, count)) {
        const CGFloat s = 1.0 + 0.30 * (0.5 - 0.5 * cos(a));
        t = CATransform3DScale(t, s, s, 1.0);
    }

    if (mtn_nonwave_at_slot(c, MTN_SKEW, slot, count)) {
        CATransform3D skew = CATransform3DIdentity;
        skew.m21 = 0.38 * sin(a);
        t = CATransform3DConcat(t, skew);
    }

    if (mtn_nonwave_at_slot(c, MTN_FLIP, slot, count)) {
        t.m34 = -1.0 / 600.0;
        t = CATransform3DRotate(t, a, 1.0, 0.0, 0.0);
    }

    CGFloat dx = 0.0, dy = 0.0;
    if (mtn_nonwave_at_slot(c, MTN_JUMP, slot, count))
        dy += -30.0 * (0.5 - 0.5 * cos(a));
    if (c.verticalWave) dy += 9.0 * sin(a + colPhase * M_PI_2);
    if (c.horizontalWave) dx = 9.0 * sin(a + rowPhase * M_PI_2);
    if (dx != 0.0 || dy != 0.0) t = CATransform3DTranslate(t, dx, dy, 0.0);

    return t;
}

static CAAnimationGroup *mtn_group_for(MotionConfig c, NSMutableDictionary<NSString *, CAAnimationGroup *> *cache,
                                       int slot, int count, int colPhase, int rowPhase)
{
    NSString *cacheKey = [NSString stringWithFormat:@"%d:%d:%d", slot, colPhase, rowPhase];
    CAAnimationGroup *cached = cache[cacheKey];
    if (cached) return cached;

    // With Simultaneous off, the slot also offsets the phase so icons using
    // different effects do not all move in lockstep.
    const double phase = (!c.simultaneous && count > 0) ? (double)slot / (double)count : 0.0;
    NSMutableArray<NSValue *> *transforms = [NSMutableArray arrayWithCapacity:MTN_INTERVALS + 1];
    NSMutableArray<NSNumber *> *opacity = [NSMutableArray arrayWithCapacity:MTN_INTERVALS + 1];
    NSMutableArray<NSNumber *> *times = [NSMutableArray arrayWithCapacity:MTN_INTERVALS + 1];
    const bool showOpacity = mtn_nonwave_at_slot(c, MTN_TRANSPARENCY, slot, count);

    for (int i = 0; i <= MTN_INTERVALS; i++) {
        double u = 0.0;
        if (i < MTN_INTERVALS) {
            u = fmod((double)i / (double)MTN_INTERVALS + phase, 1.0);
            if (u < 0.0) u += 1.0;
        }
        if (i > 0) {
            CGFloat f = (CGFloat)i / (CGFloat)MTN_INTERVALS;
            [times addObject:@(f)];
        }
        if (i == MTN_INTERVALS) {
            // Copy the first keyframe so the loop is seamless.
            [transforms addObject:transforms.firstObject];
            if (showOpacity) [opacity addObject:opacity.firstObject];
            continue;
        }
        CATransform3D t = mtn_transform(c, slot, count, colPhase, rowPhase, u);
        [transforms addObject:[NSValue valueWithCATransform3D:t]];
        if (showOpacity) {
            const double alpha = 0.65 + 0.35 * cos(2.0 * M_PI * u);
            [opacity addObject:@(alpha)];
        }
    }
    // keyTimes starts at 0; prepend it after filling the rest.
    [times insertObject:@(0.0) atIndex:0];

    NSMutableArray<CAAnimation *> *parts = [NSMutableArray array];
    CAKeyframeAnimation *transform = [CAKeyframeAnimation animationWithKeyPath:@"transform"];
    transform.values = transforms;
    transform.keyTimes = times;
    transform.duration = MTN_PERIOD;
    [parts addObject:transform];

    if (showOpacity) {
        CAKeyframeAnimation *fade = [CAKeyframeAnimation animationWithKeyPath:@"opacity"];
        fade.values = opacity;
        fade.keyTimes = times;
        fade.duration = MTN_PERIOD;
        [parts addObject:fade];
    }

    CAAnimationGroup *group = [CAAnimationGroup animation];
    group.animations = parts;
    group.duration = MTN_PERIOD;
    group.repeatCount = HUGE_VALF;
    group.removedOnCompletion = NO;
    cache[cacheKey] = group;
    return group;
}

static NSNumber *mtn_key_number(double xKey, double yKey, long page)
{
    return @(xKey + 4096.0 * yKey + 16777216.0 * (double)page);
}

// {key: animation} for every grid slot on every page, plus the dock. The same
// group object is reused for as many slots as possible so NSKeyedArchiver
// stores each keyframe list once.
static NSDictionary<NSNumber *, CAAnimation *> *mtn_bake(MotionConfig c, long firstPage, long lastPage,
                                                         long dockPage, NSArray<NSNumber *> *columns,
                                                         NSArray<NSNumber *> *rows,
                                                         NSArray<NSNumber *> *dockColumns,
                                                         NSArray<NSNumber *> *dockRows)
{
    const int count = mtn_nonwave_count(c);
    NSMutableDictionary<NSString *, CAAnimationGroup *> *cache = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSNumber *, CAAnimation *> *table = [NSMutableDictionary dictionary];
    const NSUInteger cols = columns.count, rowCount = rows.count;

    for (long page = firstPage; page <= lastPage + MTN_SPARE_PAGES; page++) {
        for (NSUInteger r = 0; r < rowCount; r++) {
            for (NSUInteger col = 0; col < cols; col++) {
                const double x = columns[col].doubleValue, y = rows[r].doubleValue;
                const unsigned long gridIndex = (unsigned long)r * (unsigned long)cols + (unsigned long)col;
                const int slot = (!c.simultaneous && count > 0) ? (int)(gridIndex % (unsigned long)count) : 0;
                // A phase only matters to an enabled wave, so leave it out
                // otherwise and let every slot share one group.
                const int colPhase = c.verticalWave ? (int)(col % 4) : 0;
                const int rowPhase = c.horizontalWave ? (int)(r % 4) : 0;
                CAAnimationGroup *group = mtn_group_for(c, cache, slot, count, colPhase, rowPhase);
                if (!group) return nil;
                table[mtn_key_number(x, y, page)] = group;
            }
        }
    }

    const NSUInteger dockCols = dockColumns.count, dockRowCount = dockRows.count;
    if (dockCols > 0 && dockRowCount > 0) {
        for (NSUInteger r = 0; r < dockRowCount; r++) {
            for (NSUInteger col = 0; col < dockCols; col++) {
                const double x = dockColumns[col].doubleValue, y = dockRows[r].doubleValue;
                const unsigned long gridIndex = (unsigned long)r * (unsigned long)dockCols + (unsigned long)col;
                const int slot = (!c.simultaneous && count > 0) ? (int)(gridIndex % (unsigned long)count) : 0;
                const int colPhase = c.verticalWave ? (int)(col % 4) : 0;
                const int rowPhase = c.horizontalWave ? (int)(r % 4) : 0;
                CAAnimationGroup *group = mtn_group_for(c, cache, slot, count, colPhase, rowPhase);
                if (!group) return nil;
                table[mtn_key_number(x, y, dockPage)] = group;
            }
        }
    }
    return table;
}

// Where a layer belongs in the table. Icon centres are whole thirds of a point;
// the quarter keeps them away from the rounding edge. Must match the key
// expressions built below.
static NSString *mtn_page_key_format(NSString *prefix, double width)
{
    return [NSString stringWithFormat:
        @"(floor:(%@position.x + 0.25) + 4096.0 * floor:(%@position.y + 0.25) + 16777216.0 * floor:(%@superlayer.position.x / %.6f))",
        prefix, prefix, prefix, width];
}

static NSString *mtn_dock_key_format(NSString *prefix, long dockPage)
{
    return [NSString stringWithFormat:
        @"(floor:(%@position.x + 0.25) + 4096.0 * floor:(%@position.y + 0.25) + 16777216.0 * %ld.0)",
        prefix, prefix, (long)dockPage];
}

#pragma mark - Remote basics

static uint64_t mtn_send(uint64_t obj, const char *sel, uint64_t a0, uint64_t a1)
{
    return r_is_objc_ptr(obj) ? r_msg2(obj, sel, a0, a1, 0, 0) : 0;
}

static uint64_t mtn_main(uint64_t obj, const char *sel, uint64_t a0, uint64_t a1)
{
    return r_is_objc_ptr(obj) ? r_msg2_main(obj, sel, a0, a1, 0, 0) : 0;
}

static uint64_t mtn_calloc(size_t size)
{
    return r_dlsym_call(R_TIMEOUT, "calloc", 1, size, 0, 0, 0, 0, 0, 0);
}

// [obj sel:@"key"] or [obj sel:value forKey:@"key"], on the main thread.
static uint64_t mtn_get(uint64_t obj, const char *key)
{
    uint64_t k = r_nsstr_retained(key);
    uint64_t v = r_is_objc_ptr(k) ? mtn_main(obj, "valueForKey:", k, 0) : 0;
    if (r_is_objc_ptr(k)) r_release(k);
    return r_is_objc_ptr(v) ? v : 0;
}

static bool mtn_set(uint64_t obj, const char *key, uint64_t value)
{
    uint64_t k = r_nsstr_retained(key);
    if (!r_is_objc_ptr(k)) return false;
    mtn_main(obj, "setValue:forKey:", value, k);
    bool ok = r_last_main_ok();
    r_release(k);
    return ok;
}

static uint64_t mtn_number(double value)
{
    // Strings avoid a floating point argument.
    char text[40];
    snprintf(text, sizeof(text), "%.17g", value);
    uint64_t s = r_nsstr_retained(text);
    uint64_t cls = r_class("NSDecimalNumber");
    uint64_t n = r_is_objc_ptr(s) ? mtn_send(cls, "decimalNumberWithString:", s, 0) : 0;
    if (r_is_objc_ptr(s)) r_release(s);
    return n;
}

#pragma mark - The home screen

typedef struct {
    uint64_t folderView, scrollView, layer;
    uint64_t dockView, dockLayer;
} MtnHome;

static bool mtn_find_home(MtnHome *home)
{
    memset(home, 0, sizeof(*home));
    uint64_t controller = mtn_main(r_class("SBIconController"), "sharedInstance", 0, 0);
    uint64_t manager = r_responds(controller, "iconManager") ? mtn_main(controller, "iconManager", 0, 0) : 0;
    uint64_t root = r_responds(manager, "rootFolderController") ? mtn_main(manager, "rootFolderController", 0, 0) : 0;
    if (!r_responds(root, "folderView")) return false;
    uint64_t folderView = mtn_main(root, "folderView", 0, 0);
    static const char *const needed[] = {
        "scrollView", "iconListViews", "iconVisibilityHandling", "setIconVisibilityHandling:",
    };
    for (size_t i = 0; i < sizeof(needed) / sizeof(needed[0]); i++)
        if (!r_responds(folderView, needed[i])) return false;
    home->folderView = folderView;
    home->scrollView = mtn_main(folderView, "scrollView", 0, 0);
    home->layer = mtn_main(home->scrollView, "layer", 0, 0);

    uint64_t dockView = 0;
    if (r_responds(manager, "dockListView")) dockView = mtn_main(manager, "dockListView", 0, 0);
    if (!r_is_objc_ptr(dockView) && r_responds(controller, "dockListView"))
        dockView = mtn_main(controller, "dockListView", 0, 0);
    if (r_is_objc_ptr(dockView)) {
        home->dockView = dockView;
        home->dockLayer = mtn_main(dockView, "layer", 0, 0);
    }
    return r_is_objc_ptr(home->scrollView) && r_is_objc_ptr(home->layer);
}

// SpringBoard archives what is asked for, so nothing has to be read one by one.
static id mtn_read_archived(uint64_t object, NSSet<Class> *classes)
{
    uint64_t data = mtn_main(r_class("NSKeyedArchiver"), "archivedDataWithRootObject:", object, 0);
    if (!r_is_objc_ptr(data)) return nil;
    mtn_send(data, "retain", 0, 0);
    uint64_t length = mtn_send(data, "length", 0, 0), bytes = mtn_send(data, "bytes", 0, 0);
    NSMutableData *local = nil;
    if (bytes && length && length < (4u << 20)) {
        local = [NSMutableData dataWithLength:length];
        if (!remote_read(bytes, local.mutableBytes, length)) local = nil;
    }
    r_release(data);
    return local ? [NSKeyedUnarchiver unarchivedObjectOfClasses:classes fromData:local error:nil] : nil;
}

typedef struct {
    long firstPage, lastPage, dockPage;
    double width;
} MtnLayout;

// Where the pages and icons are. `columns` and `rows` are the sorted, floored
// x/y keys of page icons; the dock ones are for their own layer.
static bool mtn_read_layout(const MtnHome *home, MtnLayout *layout,
                            NSArray<NSNumber *> **outColumns, NSArray<NSNumber *> **outRows,
                            NSArray<NSNumber *> **outDockColumns, NSArray<NSNumber *> **outDockRows)
{
    memset(layout, 0, sizeof(*layout));
    *outColumns = @[];
    *outRows = @[];
    *outDockColumns = @[];
    *outDockRows = @[];

    CGRect scroll = CGRectZero;
    if (!r_msg2_main_struct_ret(home->layer, "bounds", &scroll, sizeof(scroll),
                                NULL, 0, NULL, 0, NULL, 0, NULL, 0) || scroll.size.width < 100) return false;
    const double width = scroll.size.width;
    layout->width = width;

    static const char *const paths[] = {
        "iconListViews.layer.position",
        "iconListViews.layer.sublayers.position",
        "iconListViews.layer.sublayers.delegate.class.description",
    };
    NSArray *read[3] = {0};
    NSSet<Class> *classes = [NSSet setWithObjects:NSArray.class, NSValue.class, NSString.class,
                                                      NSNull.class, NSNumber.class, nil];
    for (int i = 0; i < 3; i++) {
        uint64_t path = r_nsstr_retained(paths[i]);
        uint64_t value = r_is_objc_ptr(path) ? mtn_main(home->folderView, "valueForKeyPath:", path, 0) : 0;
        if (r_is_objc_ptr(path)) r_release(path);
        if (r_is_objc_ptr(value)) read[i] = mtn_read_archived(value, classes);
        if (![read[i] isKindOfClass:NSArray.class] || read[i].count == 0 || read[i].count != read[0].count) {
            printf("[MOTION] could not read %s\n", paths[i]);
            return false;
        }
    }

    layout->firstPage = LONG_MAX;
    layout->lastPage = LONG_MIN;
    NSMutableSet<NSNumber *> *columnSet = [NSMutableSet set], *rowSet = [NSMutableSet set];
    NSUInteger icons = 0;
    for (NSUInteger p = 0; p < read[0].count; p++) {
        if (![read[0][p] isKindOfClass:NSValue.class]) return false;
        const long page = (long)floor([read[0][p] CGPointValue].x / width);
        layout->firstPage = MIN(layout->firstPage, page);
        layout->lastPage = MAX(layout->lastPage, page);
        // A page with no icons has no sublayers, which KVC reports as NSNull.
        NSArray *centers = read[1][p], *names = read[2][p];
        if (![centers isKindOfClass:NSArray.class] || ![names isKindOfClass:NSArray.class]) continue;
        for (NSUInteger i = 0; i < centers.count && i < names.count; i++) {
            if (![names[i] isKindOfClass:NSString.class] || ![names[i] containsString:@"IconView"]) continue;
            if (![centers[i] isKindOfClass:NSValue.class]) continue;
            const CGPoint c = [centers[i] CGPointValue];
            [columnSet addObject:@(floor(c.x + 0.25))];
            [rowSet addObject:@(floor(c.y + 0.25))];
            icons++;
        }
    }
    if (icons == 0 || columnSet.count == 0 || rowSet.count == 0) return false;
    *outColumns = [[columnSet allObjects] sortedArrayUsingSelector:@selector(compare:)];
    *outRows = [[rowSet allObjects] sortedArrayUsingSelector:@selector(compare:)];
    if (layout->lastPage - layout->firstPage >= 64) return false;
    layout->dockPage = layout->lastPage + 3;

    if (r_is_objc_ptr(home->dockLayer)) {
        static const char *const dockPaths[] = {
            "sublayers.position",
            "sublayers.delegate.class.description",
        };
        NSArray *dockRead[2] = {0};
        bool dockOK = true;
        for (int i = 0; i < 2; i++) {
            uint64_t path = r_nsstr_retained(dockPaths[i]);
            uint64_t value = r_is_objc_ptr(path) ? mtn_main(home->dockLayer, "valueForKeyPath:", path, 0) : 0;
            if (r_is_objc_ptr(path)) r_release(path);
            if (r_is_objc_ptr(value)) dockRead[i] = mtn_read_archived(value, classes);
            if (![dockRead[i] isKindOfClass:NSArray.class] || dockRead[i].count == 0 ||
                dockRead[i].count != dockRead[0].count) {
                printf("[MOTION] could not read dock %s\n", dockPaths[i]);
                dockOK = false;
            }
        }
        if (dockOK) {
            NSMutableSet<NSNumber *> *dockColumns = [NSMutableSet set], *dockRows = [NSMutableSet set];
            NSUInteger dockIcons = 0;
            NSArray *centers = dockRead[0], *names = dockRead[1];
            for (NSUInteger i = 0; i < centers.count && i < names.count; i++) {
                if (![names[i] isKindOfClass:NSString.class] || ![names[i] containsString:@"IconView"]) continue;
                if (![centers[i] isKindOfClass:NSValue.class]) continue;
                const CGPoint c = [centers[i] CGPointValue];
                [dockColumns addObject:@(floor(c.x + 0.25))];
                [dockRows addObject:@(floor(c.y + 0.25))];
                dockIcons++;
            }
            if (dockIcons > 0) {
                *outDockColumns = [[dockColumns allObjects] sortedArrayUsingSelector:@selector(compare:)];
                *outDockRows = [[dockRows allObjects] sortedArrayUsingSelector:@selector(compare:)];
            }
        }
    }
    return true;
}

#pragma mark - Building in SpringBoard

typedef struct {
    uint64_t keep;       // NSMutableArray that owns everything built
    uint64_t cells;      // C_COUNT cells of 8 bytes, then one for arguments
    uint64_t none;       // an empty array
    uint64_t invoke;     // @selector(invoke)
    bool failed;
} MtnBuild;

static uint64_t mtn_keep(MtnBuild *b, uint64_t obj)
{
    if (b->failed || !r_is_objc_ptr(obj)) { b->failed = true; return 0; }
    mtn_send(b->keep, "addObject:", obj, 0);
    if (!r_last_call_ok()) b->failed = true;
    return obj;
}

static uint64_t mtn_string(MtnBuild *b, const char *text)
{
    uint64_t s = r_nsstr_retained(text);
    mtn_keep(b, s);
    if (r_is_objc_ptr(s)) r_release(s);   // `keep` has it
    return s;
}

static uint64_t mtn_cell(const MtnBuild *b, int cell) { return b->cells + 8 * (uint64_t)cell; }

static void mtn_argument(MtnBuild *b, uint64_t inv, int index, uint64_t value)
{
    if (b->failed) return;
    uint64_t scratch = mtn_cell(b, C_COUNT);
    if (!remote_write64(scratch, value)) { b->failed = true; return; }
    mtn_send(inv, "setArgument:atIndex:", scratch, (uint64_t)index);
    if (!r_last_call_ok()) b->failed = true;
}

// [target sel:a0 ...:a1]. `types` is the method's type encoding. A 0 target is
// filled in from a cell when it runs.
static uint64_t mtn_inv(MtnBuild *b, uint64_t target, const char *sel, const char *types, uint64_t a0, uint64_t a1)
{
    if (b->failed) return 0;
    uint64_t ctypes = r_alloc_str(types);
    uint64_t sig = ctypes ? mtn_send(r_class("NSMethodSignature"), "signatureWithObjCTypes:", ctypes, 0) : 0;
    uint64_t inv = r_is_objc_ptr(sig) ? mtn_send(r_class("NSInvocation"), "invocationWithMethodSignature:", sig, 0) : 0;
    if (ctypes) r_free(ctypes);
    if (!mtn_keep(b, inv)) return 0;
    mtn_argument(b, inv, 1, r_sel(sel));
    if (target) mtn_argument(b, inv, 0, target);
    size_t arguments = 0;
    for (const char *c = strchr(types, ':') + 1; *c; c++) arguments += *c != '^';
    if (arguments > 0 && a0) mtn_argument(b, inv, 2, a0);
    if (arguments > 1 && a1) mtn_argument(b, inv, 3, a1);
    return inv;
}

static uint64_t mtn_list(MtnBuild *b)
{
    return mtn_keep(b, mtn_send(r_class("NSMutableArray"), "array", 0, 0));
}

static void mtn_add(MtnBuild *b, uint64_t list, uint64_t inv)
{
    if (b->failed || !list || !inv) { b->failed = true; return; }
    mtn_send(list, "addObject:", inv, 0);
    if (!r_last_call_ok()) b->failed = true;
}

// Adds `inv` and then a step that copies its result into a cell.
static void mtn_add_result(MtnBuild *b, uint64_t list, uint64_t inv, int cell)
{
    mtn_add(b, list, inv);
    mtn_add(b, list, mtn_inv(b, inv, "getReturnValue:", "v@:^v", mtn_cell(b, cell), 0));
}

// Adds a step that sets argument `index` of `inv` from a cell (0 = target).
static void mtn_add_load(MtnBuild *b, uint64_t list, uint64_t inv, int index, int cell)
{
    mtn_add(b, list, mtn_inv(b, inv, "setArgument:atIndex:", "v@:^vq", mtn_cell(b, cell), (uint64_t)index));
}

// One invocation that runs a whole list. A 0 list comes from a cell.
static uint64_t mtn_run(MtnBuild *b, uint64_t list)
{
    return mtn_inv(b, list, "makeObjectsPerformSelector:", "v@::", b->invoke, 0);
}

static uint64_t mtn_eval(MtnBuild *b, NSString *format, uint64_t object)
{
    if (b->failed) return 0;
    uint64_t text = mtn_string(b, format.UTF8String);
    uint64_t expr = mtn_keep(b, mtn_send(r_class("NSExpression"), "expressionWithFormat:argumentArray:", text, b->none));
    return mtn_inv(b, expr, "expressionValueWithObject:context:", "@@:@@", object, 0);
}

// Runs the list the scroll layer keeps under `key`, if `condition` holds there.
static void mtn_add_if(MtnBuild *b, uint64_t list, uint64_t layer, NSString *condition, const char *key)
{
    mtn_add_result(b, list, mtn_eval(b, [NSString stringWithFormat:@"TERNARY(%@, %s, motionNone)", condition, key], layer), C_RUN);
    uint64_t run = mtn_run(b, 0);
    mtn_add_load(b, list, run, 0, C_RUN);
    mtn_add(b, list, run);
}

// The baked table, read by SpringBoard from one archive.
static uint64_t mtn_send_table(MtnBuild *b, NSDictionary *table)
{
    NSData *plain = [NSKeyedArchiver archivedDataWithRootObject:table requiringSecureCoding:NO error:nil];
    NSData *packed = [plain compressedDataUsingAlgorithm:NSDataCompressionAlgorithmZlib error:nil];
    uint64_t data = packed.length ? mtn_keep(b, mtn_send(r_class("NSMutableData"), "data", 0, 0)) : 0;
    uint64_t buffer = data ? mtn_calloc(MTN_CHUNK) : 0;
    bool ok = buffer != 0;
    for (NSUInteger at = 0; ok && at < packed.length; at += MTN_CHUNK) {
        NSUInteger n = MIN((NSUInteger)MTN_CHUNK, packed.length - at);
        ok = remote_write(buffer, (const uint8_t *)packed.bytes + at, n);
        if (ok) { mtn_send(data, "appendBytes:length:", buffer, n); ok = r_last_call_ok(); }
    }
    if (buffer) r_free(buffer);
    if (!ok) { b->failed = true; return 0; }
    uint64_t raw = mtn_send(data, "decompressedDataUsingAlgorithm:error:", NSDataCompressionAlgorithmZlib, 0);
    if (!r_is_objc_ptr(raw) || mtn_send(raw, "length", 0, 0) != plain.length) { b->failed = true; return 0; }
    uint64_t remote = mtn_keep(b, mtn_send(r_class("NSKeyedUnarchiver"), "unarchiveObjectWithData:", raw, 0));
    if (!remote || mtn_send(remote, "count", 0, 0) != table.count) { b->failed = true; return 0; }
    printf("[MOTION] sent %lu animation(s), %lu KB (%lu KB unpacked)\n", (unsigned long)table.count,
           (unsigned long)packed.length / 1024, (unsigned long)plain.length / 1024);
    return remote;
}

// One 128-invocation bind loop for a list of layers. `keyFormat` is evaluated
// with SELF set to each layer and used to look the animation up in `table`.
static uint64_t mtn_build_loop(MtnBuild *b, uint64_t table, NSString *keyFormat,
                               uint64_t animName, uint64_t boundKey)
{
    uint64_t step = mtn_list(b);
    uint64_t next = mtn_inv(b, 0, "nextObject", "@@:", 0, 0);
    mtn_add_result(b, step, next, C_LAYER);
    uint64_t key = mtn_eval(b, [NSString stringWithFormat:@"TERNARY(SELF != nil, %@, 'motionNone')", keyFormat], 0);
    mtn_add_load(b, step, key, 2, C_LAYER);
    mtn_add_result(b, step, key, C_KEY);
    uint64_t lookup = mtn_inv(b, table, "objectForKey:", "@@:@", 0, 0);
    mtn_add_load(b, step, lookup, 2, C_KEY);
    mtn_add_result(b, step, lookup, C_ANIM);
    uint64_t add = mtn_inv(b, 0, "addAnimation:forKey:", "v@:@@", 0, animName);
    mtn_add_load(b, step, add, 0, C_LAYER);
    mtn_add_load(b, step, add, 2, C_ANIM);
    mtn_add(b, step, add);
    uint64_t mark = mtn_inv(b, 0, "setValue:forKey:", "v@:@@", 0, boundKey);
    mtn_add_load(b, step, mark, 0, C_LAYER);
    mtn_add_load(b, step, mark, 2, C_KEY);
    mtn_add(b, step, mark);
    uint64_t many = step;
    for (int i = 0; i < MTN_LOOP_DOUBLINGS && !b->failed; i++)
        many = mtn_keep(b, mtn_send(many, "arrayByAddingObjectsFromArray:", many, 0));
    uint64_t loop = mtn_list(b);
    uint64_t enumerate = mtn_inv(b, 0, "objectEnumerator", "@@:", 0, 0);
    mtn_add_load(b, loop, enumerate, 0, C_TODO);
    mtn_add_result(b, loop, enumerate, C_ENUM);
    mtn_add_load(b, loop, next, 0, C_ENUM);
    mtn_add(b, loop, mtn_run(b, many));
    return loop;
}

// Builds the two bind loops, the bind list (which refreshes the pages, re-asks
// for all pages to stay built, and binds any new or moved layers), and stores
// everything on the scroll view's layer.
static uint64_t mtn_build_lists(MtnBuild *b, const MtnHome *home, uint64_t table, double width, long dockPage)
{
    const uint64_t layer = home->layer;
    uint64_t boundKey = mtn_string(b, MTN_KEY), animName = mtn_string(b, MTN_ANIM);

    uint64_t pagesLoop = mtn_build_loop(b, table, mtn_page_key_format(@"", width), animName, boundKey);
    uint64_t dockLoop = mtn_build_loop(b, table, mtn_dock_key_format(@"", dockPage), animName, boundKey);

    uint64_t dockArray = b->none;
    if (r_is_objc_ptr(home->dockLayer)) {
        uint64_t arr = mtn_send(r_class("NSMutableArray"), "array", 0, 0);
        if (!mtn_keep(b, arr)) return 0;
        mtn_send(arr, "addObject:", home->dockLayer, 0);
        if (!r_last_call_ok()) b->failed = true;
        dockArray = arr;
    }

    uint64_t bindList = mtn_list(b);
    // SpringBoard owns this setting and may put it back; asking again is free.
    mtn_add(b, bindList, mtn_inv(b, home->folderView, "setIconVisibilityHandling:", "v@:q", MTN_ALL_PAGES_VISIBLE, 0));
    uint64_t pagesInv = mtn_inv(b, home->folderView, "valueForKeyPath:", "@@:@",
                                mtn_string(b, "iconListViews.layer"), 0);
    mtn_add_result(b, bindList, pagesInv, C_PAGES);
    uint64_t keepPages = mtn_inv(b, layer, "setValue:forKey:", "v@:@@", 0, mtn_string(b, "motionPages"));
    mtn_add_load(b, bindList, keepPages, 2, C_PAGES);
    mtn_add(b, bindList, keepPages);

    NSString *allPages = @"SUBQUERY(motionPages, $p, $p.sublayers != nil).@unionOfArrays.sublayers";
    NSString *pageKeyForL = mtn_page_key_format(@"$l.", width);
    uint64_t findPages = mtn_eval(b, [NSString stringWithFormat:
        @"SUBQUERY(%@, $l, ($l.%@ != %@ OR FUNCTION($l, 'animationForKey:', '%s') == nil) AND FUNCTION(motionTable, 'objectForKey:', %@) != nil)",
        allPages, MTN_KEY, pageKeyForL, MTN_ANIM, pageKeyForL], layer);
    mtn_add_result(b, bindList, findPages, C_TODO);
    uint64_t keepPagesTodo = mtn_inv(b, layer, "setValue:forKey:", "v@:@@", 0, mtn_string(b, "motionPagesTodo"));
    mtn_add_load(b, bindList, keepPagesTodo, 2, C_TODO);
    mtn_add(b, bindList, keepPagesTodo);
    mtn_add_if(b, bindList, layer, @"motionPagesTodo != motionNone", "motionPagesLoop");

    NSString *allDock = @"SUBQUERY(motionDock, $p, $p.sublayers != nil).@unionOfArrays.sublayers";
    NSString *dockKeyForL = mtn_dock_key_format(@"$l.", dockPage);
    uint64_t findDock = mtn_eval(b, [NSString stringWithFormat:
        @"SUBQUERY(%@, $l, ($l.%@ != %@ OR FUNCTION($l, 'animationForKey:', '%s') == nil) AND FUNCTION(motionTable, 'objectForKey:', %@) != nil)",
        allDock, MTN_KEY, dockKeyForL, MTN_ANIM, dockKeyForL], layer);
    mtn_add_result(b, bindList, findDock, C_TODO);
    uint64_t keepDockTodo = mtn_inv(b, layer, "setValue:forKey:", "v@:@@", 0, mtn_string(b, "motionDockTodo"));
    mtn_add_load(b, bindList, keepDockTodo, 2, C_TODO);
    mtn_add(b, bindList, keepDockTodo);
    mtn_add_if(b, bindList, layer, @"motionDockTodo != motionNone", "motionDockLoop");

    uint64_t bind = mtn_run(b, bindList);

    const struct { const char *key; uint64_t value; } kept[] = {
        { "motionNone", b->none },
        { "motionTable", table },
        { "motionDock", dockArray },
        { "motionPagesLoop", pagesLoop },
        { "motionDockLoop", dockLoop },
    };
    for (size_t i = 0; i < sizeof(kept) / sizeof(kept[0]) && !b->failed; i++)
        if (!mtn_set(layer, kept[i].key, kept[i].value)) b->failed = true;
    return bind;
}

static void mtn_clear_layer_keys(uint64_t layer)
{
    static const char *const keys[] = {
        "motionTable", "motionNone", "motionDock", "motionPages", "motionPagesTodo",
        "motionDockTodo", "motionPagesLoop", "motionDockLoop", MTN_STATE,
    };
    for (size_t i = 0; i < sizeof(keys) / sizeof(keys[0]); i++) mtn_set(layer, keys[i], 0);
}

static bool mtn_remove(const MtnHome *home)
{
    uint64_t state = mtn_get(home->layer, MTN_STATE);
    if (!state) return true;
    uint64_t item[M_COUNT];
    for (int i = 0; i < M_COUNT; i++) item[i] = mtn_send(state, "objectAtIndex:", (uint64_t)i, 0);

    // First stop the notification observer that could still run.
    uint64_t center = mtn_send(r_class("NSNotificationCenter"), "defaultCenter", 0, 0);
    mtn_main(center, "removeObserver:", item[M_BIND], 0);
    if (!r_last_main_ok()) return false;

    uint64_t name = r_nsstr_retained(MTN_ANIM);
    uint64_t remove = r_sel("removeAnimationForKey:");
    uint64_t pages = mtn_get(home->layer, "motionPages");
    if (pages) {
        mtn_main(pages, "makeObjectsPerformSelector:withObject:", remove, name);
        mtn_set(pages, MTN_KEY, 0);
        uint64_t path = r_nsstr_retained("@unionOfArrays.sublayers");
        uint64_t icons = mtn_main(pages, "valueForKeyPath:", path, 0);
        if (r_is_objc_ptr(icons)) {
            mtn_main(icons, "makeObjectsPerformSelector:withObject:", remove, name);
            mtn_set(icons, MTN_KEY, 0);
        }
        if (r_is_objc_ptr(path)) r_release(path);
    }
    uint64_t dock = mtn_get(home->layer, "motionDock");
    if (dock) {
        mtn_main(dock, "makeObjectsPerformSelector:withObject:", remove, name);
        mtn_set(dock, MTN_KEY, 0);
        uint64_t path = r_nsstr_retained("@unionOfArrays.sublayers");
        uint64_t icons = mtn_main(dock, "valueForKeyPath:", path, 0);
        if (r_is_objc_ptr(icons)) {
            mtn_main(icons, "makeObjectsPerformSelector:withObject:", remove, name);
            mtn_set(icons, MTN_KEY, 0);
        }
        if (r_is_objc_ptr(path)) r_release(path);
    }
    if (r_is_objc_ptr(name)) r_release(name);
    mtn_main(home->folderView, "setIconVisibilityHandling:", mtn_send(item[M_HANDLING], "integerValue", 0, 0), 0);

    bool ok = true;
    static const char *const keys[] = {
        "motionTable", "motionNone", "motionDock", "motionPages", "motionPagesTodo",
        "motionDockTodo", "motionPagesLoop", "motionDockLoop", MTN_STATE,
    };
    for (size_t i = 0; i < sizeof(keys) / sizeof(keys[0]); i++) ok = mtn_set(home->layer, keys[i], 0) && ok;
    return ok;
}

static bool mtn_invoke(uint64_t inv)
{
    mtn_main(inv, "invoke", 0, 0);
    return r_last_main_ok();
}

static bool mtn_install(const MtnHome *home, NSDictionary *table, double width, long dockPage, uint64_t handling)
{
    MtnBuild build = {0}, *b = &build;
    b->keep = mtn_send(r_class("NSMutableArray"), "new", 0, 0);
    b->cells = mtn_calloc(8 * (C_COUNT + 1));
    b->invoke = r_sel("invoke");
    if (!r_is_objc_ptr(b->keep) || !b->cells || !b->invoke) {
        if (r_is_objc_ptr(b->keep)) r_release(b->keep);
        return false;
    }
    b->none = mtn_keep(b, mtn_send(r_class("NSArray"), "array", 0, 0));
    uint64_t remoteTable = mtn_send_table(b, table);
    uint64_t bind = mtn_build_lists(b, home, remoteTable, width, dockPage);

    uint64_t state = b->failed ? 0 : mtn_send(r_class("NSMutableArray"), "new", 0, 0);
    if (!r_is_objc_ptr(state)) b->failed = true;
    const uint64_t items[M_COUNT] = {
        [M_KEEP] = b->keep,
        [M_BIND] = bind,
        [M_HANDLING] = b->failed ? 0 : mtn_number((double)handling),
    };
    for (int i = 0; i < M_COUNT && !b->failed; i++) {
        if (!r_is_objc_ptr(items[i])) { b->failed = true; break; }
        mtn_send(state, "addObject:", items[i], 0);
        if (!r_last_call_ok()) b->failed = true;
    }
    if (!b->failed && mtn_send(state, "count", 0, 0) != M_COUNT) b->failed = true;
    bool ok = !b->failed && mtn_set(home->layer, MTN_STATE, state);
    if (r_is_objc_ptr(state)) r_release(state);   // the scroll layer has it
    r_release(b->keep);                          // the state has it
    if (!ok) {
        log_user("[MOTION] SpringBoard didn't accept the animations. Nothing changed.\n");
        mtn_clear_layer_keys(home->layer);
        return false;
    }

    // Bind everything now, so there is nothing left to do on the first refresh.
    ok = mtn_invoke(bind);
    for (int i = 0; ok && i < 8; i++) {
        uint64_t todoPages = mtn_get(home->layer, "motionPagesTodo");
        uint64_t todoDock = mtn_get(home->layer, "motionDockTodo");
        uint64_t leftPages = todoPages ? mtn_send(todoPages, "count", 0, 0) : 0;
        uint64_t leftDock = todoDock ? mtn_send(todoDock, "count", 0, 0) : 0;
        if (leftPages == 0 && leftDock == 0) break;
        ok = mtn_invoke(bind);
    }

    const struct { const char *name; uint64_t object; } events[] = {
        { "_UIScrollViewWillBeginDraggingNotification",          home->scrollView },
        { "SBFolderControllerWillBeginScrollingNotification",   0 },
        { "SBFolderControllerDidEndScrollingNotification",      0 },
        { "_UIScrollViewDidEndDraggingNotification",             home->scrollView },
        { "_UIScrollViewDidEndDeceleratingNotification",         home->scrollView },
        { "_UIScrollViewAnimationEndedNotification",             home->scrollView },
        { "UIApplicationDidBecomeActiveNotification",           0 },
    };
    uint64_t center = mtn_send(r_class("NSNotificationCenter"), "defaultCenter", 0, 0);
    for (size_t i = 0; ok && i < sizeof(events) / sizeof(events[0]); i++) {
        uint64_t name = r_nsstr_retained(events[i].name);
        r_msg2_main(center, "addObserver:selector:name:object:", bind, b->invoke, name, events[i].object);
        ok = r_last_main_ok();
        if (r_is_objc_ptr(name)) r_release(name);
    }
    if (!ok) mtn_remove(home);
    return ok;
}

bool motion_apply_in_session(MotionConfig config)
{
    if (!mtn_any_selected(config)) {
        log_user("[MOTION] Choose at least one animation first. Nothing changed.\n");
        return false;
    }

    MtnHome home;
    if (!mtn_find_home(&home)) {
        log_user("[MOTION] The home screen could not be found on this iOS build. Nothing changed.\n");
        return false;
    }
    if (!mtn_remove(&home)) {
        log_user("[MOTION] The previous animations couldn't be removed. Respring, then run again.\n");
        return false;
    }

    // Build the icons of every page before their places are read.
    uint64_t handling = mtn_main(home.folderView, "iconVisibilityHandling", 0, 0) & 0xff;
    if (!r_last_main_ok()) return false;
    if (handling > MTN_ALL_PAGES_VISIBLE) handling = 1;
    mtn_main(home.folderView, "setIconVisibilityHandling:", MTN_ALL_PAGES_VISIBLE, 0);
    uint64_t lists = mtn_main(home.folderView, "iconListViews", 0, 0);
    bool ok = r_last_main_ok();
    if (ok) mtn_main(lists, "makeObjectsPerformSelector:", r_sel("layoutIconsIfNeeded"), 0);
    if (ok) ok = r_last_main_ok();

    MtnLayout layout;
    NSArray<NSNumber *> *columns = nil, *rows = nil, *dockColumns = nil, *dockRows = nil;
    if (ok) ok = mtn_read_layout(&home, &layout, &columns, &rows, &dockColumns, &dockRows);
    if (!ok) {
        log_user("[MOTION] The home screen's icons could not be read. Nothing changed.\n");
        mtn_main(home.folderView, "setIconVisibilityHandling:", handling, 0);
        return false;
    }

    printf("[MOTION] pages %ld-%ld, grid %lu x %lu, dock %lu x %lu\n",
           layout.firstPage, layout.lastPage,
           (unsigned long)columns.count, (unsigned long)rows.count,
           (unsigned long)dockColumns.count, (unsigned long)dockRows.count);
    NSDictionary<NSNumber *, CAAnimation *> *table = mtn_bake(config, layout.firstPage, layout.lastPage,
        layout.dockPage, columns, rows, dockColumns, dockRows);
    if (table.count == 0 || table.count > MTN_MAX_ANIMATIONS) {
        log_user("[MOTION] %s\n", table.count
            ? "Too many icons for these animations; try again with fewer home screen pages."
            : "No home screen icons could be animated here.");
        mtn_main(home.folderView, "setIconVisibilityHandling:", handling, 0);
        return false;
    }

    ok = mtn_install(&home, table, layout.width, layout.dockPage, handling);
    if (!ok) {
        mtn_main(home.folderView, "setIconVisibilityHandling:", handling, 0);
        return false;
    }
    log_user("[MOTION] Home screen icons are moving.\n");
    return true;
}

bool motion_stop_in_session(void)
{
    MtnHome home;
    if (!mtn_find_home(&home)) return false;
    bool had = mtn_get(home.layer, MTN_STATE) != 0;
    bool ok = mtn_remove(&home);
    if (!ok) log_user("[MOTION] The animations couldn't be removed cleanly; a respring clears them.\n");
    else if (had) log_user("[MOTION] Home screen icons are still again.\n");
    return ok;
}

void motion_forget_remote_state(void)
{
    // Nothing is cached in Cyanide; the state lives on SpringBoard's own layer.
}
