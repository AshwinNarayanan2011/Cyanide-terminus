#!/usr/bin/env python3
"""Motion: the 2012 Home Screen icon tweak is a native 64-bit, in-memory
SpringBoard tweak wired through Settings, the installer, and the language pack.

The source checks here run anywhere. tests/motion/run.sh (macOS) builds the
tweak against a stand-in Home Screen and checks the animations themselves.
"""
import pathlib
import plistlib
import re

ROOT = pathlib.Path(__file__).resolve().parents[2]
CY = ROOT / "Cyanide"
H = (CY / "tweaks/motion.h").read_text(encoding="utf-8")
M = (CY / "tweaks/motion.m").read_text(encoding="utf-8")
S = (CY / "SettingsViewController.m").read_text(encoding="utf-8")
SH = (CY / "SettingsViewController.h").read_text(encoding="utf-8")
P = (CY / "installer/PackageCatalog.m").read_text(encoding="utf-8")
README = (ROOT / "README.md").read_text(encoding="utf-8")
ZH = plistlib.loads((CY / "Localization-zh-Hans.plist").read_bytes())["strings"]
ZH_TEST = (ROOT / "tests/localization-zh/test_chinese.py").read_text(encoding="utf-8")


def body(src, name):
    """The brace-delimited body of the definition of `name`."""
    match = re.search(r"\b" + re.escape(name) + r"\s*\([^;{}]*\)\s*\n\{", src, re.S)
    assert match, f"{name} definition not found"
    start = match.end() - 1
    depth = 0
    for i in range(start, len(src)):
        if src[i] == "{":
            depth += 1
        elif src[i] == "}":
            depth -= 1
            if depth == 0:
                return src[start:i + 1]
    raise AssertionError(f"{name} is not closed")


def method(name):
    start = S.index(f"- (NSArray<NSDictionary *> *){name}\n")
    return S[start:S.index("\n}\n", start) + 3]


# --- motion.h: the shared config and the three entry points -----------------
fields = ["rotation", "scaling", "skew", "flip", "jump",
          "transparency", "verticalWave", "horizontalWave", "simultaneous"]
config = re.search(r"typedef struct \{(.*?)\} MotionConfig;", H, re.S)
assert config, "MotionConfig is missing"
declared = [line.strip().split()[-1].rstrip(";")
            for line in config.group(1).strip().splitlines()]
assert declared == fields and all(line.strip().startswith("bool ") for line in config.group(1).strip().splitlines())
assert "bool motion_apply_in_session(MotionConfig config);" in H
assert "bool motion_stop_in_session(void);" in H
assert "void motion_forget_remote_state(void);" in H
header_prose = re.sub(r"\s+", " ", re.sub(r"^\s*//\s?", "", H, flags=re.M))
assert "64-bit" in header_prose and "Johnny Corbett" in header_prose and "Joel Einbinder" in header_prose
assert "Johnny Corbett" in M and "Joel Einbinder" in M

# --- Settings: keys, cleanup, defaults, live apply, run chain ---------------
KEYS = {
    "kSettingsMotionEnabled": "MotionEnabled",
    "kSettingsMotionRotation": "MotionRotation",
    "kSettingsMotionScaling": "MotionScaling",
    "kSettingsMotionSkew": "MotionSkew",
    "kSettingsMotionFlip": "MotionFlip",
    "kSettingsMotionJump": "MotionJump",
    "kSettingsMotionTransparency": "MotionTransparency",
    "kSettingsMotionVerticalWave": "MotionVerticalWave",
    "kSettingsMotionHorizontalWave": "MotionHorizontalWave",
    "kSettingsMotionSimultaneous": "MotionSimultaneous",
}
assert '#import "tweaks/motion.h"' in S
for key, raw in KEYS.items():
    assert f'NSString * const {key} = @"{raw}";' in S, key
    assert f"extern NSString * const {key};" in SH, key

section_enum = re.search(r"typedef NS_ENUM\(NSInteger, SettingsSection\) \{(.*?)\};", SH, re.S).group(1)
sections = re.findall(r"\bSection\w+", section_enum)
assert sections.index("SectionMotion") == sections.index("SectionCount") - 1
assert "case SectionMotion: return self.motionRows;" in S
assert "SectionMotion" not in (CY / "ios27_availability.m").read_text(encoding="utf-8")

# A one-shot SpringBoard tweak, like Cylinder: registered in the cleanup
# registry, the one-shot key list, and the run chain.
assert '{ kSettingsMotionEnabled, "Motion", NULL, settings_stop_motion_registered, motion_forget_remote_state, NULL, NO, NO }' in S
stop = body(S, "settings_stop_motion_registered")
assert "if (springboardWillDie)" in stop and "motion_forget_remote_state();" in stop
assert "return motion_stop_in_session();" in stop
oneshot = body(S, "settings_springboard_oneshot_keys")
assert "kSettingsMotionEnabled," in oneshot

keys_fn = body(S, "settings_key_is_motion")
for key in KEYS:
    assert f"[key isEqualToString:{key}]" in keys_fn, key

config_fn = body(S, "settings_motion_config")
effect_keys = [
    ("rotation", "kSettingsMotionRotation"),
    ("scaling", "kSettingsMotionScaling"),
    ("skew", "kSettingsMotionSkew"),
    ("flip", "kSettingsMotionFlip"),
    ("jump", "kSettingsMotionJump"),
    ("transparency", "kSettingsMotionTransparency"),
    ("verticalWave", "kSettingsMotionVerticalWave"),
    ("horizontalWave", "kSettingsMotionHorizontalWave"),
    ("simultaneous", "kSettingsMotionSimultaneous"),
]
for field, key in effect_keys:
    assert f"config.{field} = [d boolForKey:{key}];" in config_fn, field

apply_fn = body(S, "settings_apply_motion")
assert "motion_apply_in_session(settings_motion_config(d));" in apply_fn
assert "settings_mark_tweak_applied(kSettingsMotionEnabled, ok && [d boolForKey:kSettingsMotionEnabled]);" in apply_fn

defaults_start = S.index("[defaults registerDefaults:@{")
defaults = S[defaults_start:S.index("}];", defaults_start)]
for key, value in {
    "kSettingsMotionEnabled": "NO",
    "kSettingsMotionRotation": "YES",
    "kSettingsMotionScaling": "YES",
    "kSettingsMotionSkew": "NO",
    "kSettingsMotionFlip": "NO",
    "kSettingsMotionJump": "YES",
    "kSettingsMotionTransparency": "NO",
    "kSettingsMotionVerticalWave": "NO",
    "kSettingsMotionHorizontalWave": "NO",
    "kSettingsMotionSimultaneous": "NO",
}.items():
    assert f"{key}: @{value}," in defaults, key

live = body(S, "settings_schedule_live_apply_for_key")
start = live.index("if (settings_key_is_motion(key))")
end = live.index("if (settings_key_is_carrieralias(key))", start)
live_motion = live[start:end]
assert "settings_mark_tweak_applied(kSettingsMotionEnabled, NO);" in live_motion
assert "settings_notify_package_queue_changed_async();" in live_motion
assert "if (!g_springboard_rc_ready) return;" in live_motion
assert "const BOOL on = [d boolForKey:kSettingsMotionEnabled];" in live_motion
assert "bool ok = on ? settings_apply_motion(d) : motion_stop_in_session();" in live_motion

assert "BOOL runMotion = settings_enabled_tweak_should_run(d, kSettingsMotionEnabled, springBoardPendingOnly);" in S
assert "runCylinder || runMotion || runCarrierAlias" in S
assert "if (runMotion) total++;" in S
assert 'if (runMotion) [enabledTweaks addObject:@"motion"];' in S
assert 'settings_progress(&step, total, "Animating home screen icons");' in S
assert "bool ok = settings_apply_motion(d);" in S
assert 'printf("[SETTINGS] Motion result=%d\\n", ok);' in S
assert 'if (!ok) [runWarnings addObject:@"Motion"];' in S

# The Motion page: nine toggles, a bundle row, and an explanation.
rows = method("motionRows")
expected_rows = [
    ("Rotation", "kSettingsMotionRotation"),
    ("Scaling", "kSettingsMotionScaling"),
    ("Skew", "kSettingsMotionSkew"),
    ("Flip", "kSettingsMotionFlip"),
    ("Jump", "kSettingsMotionJump"),
    ("Transparency", "kSettingsMotionTransparency"),
    ("Vertical Wave", "kSettingsMotionVerticalWave"),
    ("Horizontal Wave", "kSettingsMotionHorizontalWave"),
    ("Simultaneous", "kSettingsMotionSimultaneous"),
]
assert rows.count('@"kind": @"toggle"') == len(expected_rows)
found_rows = re.findall(r'@"title": @"([^"]+)",\s*@"key": (kSettingsMotion\w+)', rows)
assert found_rows == expected_rows, found_rows
bundle_row = re.search(r'@\{ @"title": @"Motion",\s*@"icon": @"waveform\.path\.ecg",\s*@"color": \[UIColor \w+\],\s*@"section": @\(SectionMotion\) \}', S)
assert bundle_row, "Motion bundle row is missing"
explanation = S[S.index("if (s == SectionMotion)"):]
explanation = explanation[:explanation.index("\n    }")]
for phrase in ("rotation, scaling, skew, flip, jump, transparency", "Simultaneous", "waves", "respring"):
    assert phrase in explanation, phrase

# --- Installer catalog and README -------------------------------------------
assert re.search(r"kSecMotion\s*=\s*SectionMotion;", P)
package = P[P.index("Package *motion ="):P.index("motion.settingsSection = kSecMotion;") + len("motion.settingsSection = kSecMotion;")]
for piece in (
    'initWithIdentifier:@"com.darksword.motion"',
    'name:@"Motion"',
    'shortDescription:@"Continuous animated Home Screen icons"',
    "kind:PackageInstallKindToggle",
    "enabledKey:kSettingsMotionEnabled",
    'author:@"vishalvinjapuri"',
    'category:@"SpringBoard"',
    'symbolName:@"waveform.path.ecg"',
    "isNew:YES",
    "Johnny Corbett",
    "Joel Einbinder",
    "respring",
):
    assert piece in package, piece
assert "motion.settingsSection = kSecMotion;" in P
assert re.search(r"cylinder,\s*motion,\s*autoClose,", P)
assert re.search(r"\|\s*\*\*Motion\*\*\s*\|[^\n]*rotation[^\n]*scaling[^\n]*skew[^\n]*flip[^\n]*jump[^\n]*transparency[^\n]*waves", README)

# --- Chinese localization ---------------------------------------------------
for string in ("Rotation", "Scaling", "Skew", "Flip", "Jump", "Transparency",
               "Vertical Wave", "Horizontal Wave", "Simultaneous", "Motion"):
    assert string in ZH and ZH[string], string
assert ZH["Motion"] == "Motion"
assert '"Motion"' in ZH_TEST  # proper name kept in English

# --- motion.m: baked keyframes and the remote animation ---------------------
for define, value in (
    ("MTN_SPARE_PAGES", "2"),
    ("MTN_LOOP_DOUBLINGS", "7"),
    ("MTN_ALL_PAGES_VISIBLE", "2"),
    ("MTN_MAX_ANIMATIONS", "4096"),
    ("MTN_CHUNK", "16384"),
    ("MTN_PERIOD", "4.0"),
    ("MTN_INTERVALS", "16"),
):
    assert re.search(rf"#define {define}\s+{re.escape(value)}\b", M), define
for define, value in (
    ("MTN_ANIM", '"cyanideMotion"'),
    ("MTN_STATE", '"motionState"'),
    ("MTN_KEY", '"motionKey"'),
):
    assert re.search(rf"#define {define}\s+{re.escape(value)}", M), define
assert "enum { C_RUN, C_PAGES, C_ENUM, C_LAYER, C_KEY, C_ANIM, C_TODO, C_COUNT };" in M
assert "enum { M_KEEP, M_BIND, M_HANDLING, M_COUNT };" in M
assert "MTN_TRANSPARENCY, MTN_NONWAVE_COUNT" in M

selected = body(M, "mtn_nonwave_selected")
for effect, field in (("MTN_ROTATION", "rotation"), ("MTN_SCALING", "scaling"),
                      ("MTN_SKEW", "skew"), ("MTN_FLIP", "flip"),
                      ("MTN_JUMP", "jump"), ("MTN_TRANSPARENCY", "transparency")):
    assert re.search(rf"case {effect}:\s+return c\.{field};", selected), effect
any_selected = body(M, "mtn_any_selected")
assert "c.rotation || c.scaling || c.skew || c.flip || c.jump ||" in any_selected
assert "c.transparency || c.verticalWave || c.horizontalWave" in any_selected
assert "simultaneous" not in any_selected

at_slot = body(M, "mtn_nonwave_at_slot")
assert "if (c.simultaneous) return mtn_nonwave_selected(c, effect);" in at_slot
assert "if (count <= 0) return false;" in at_slot
assert "if (seen == slot) return i == effect;" in at_slot

# The baked transforms: rotation, scaling, skew, flip, jump, waves.
transform = body(M, "mtn_transform")
for piece in (
    "const double a = 2.0 * M_PI * u;",
    "mtn_nonwave_at_slot(c, MTN_ROTATION, slot, count)",
    "CATransform3DRotate(t, a, 0.0, 0.0, 1.0)",
    "mtn_nonwave_at_slot(c, MTN_SCALING, slot, count)",
    "const CGFloat s = 1.0 + 0.30 * (0.5 - 0.5 * cos(a));",
    "t = CATransform3DScale(t, s, s, 1.0);",
    "mtn_nonwave_at_slot(c, MTN_SKEW, slot, count)",
    "skew.m21 = 0.38 * sin(a);",
    "t = CATransform3DConcat(t, skew);",
    "mtn_nonwave_at_slot(c, MTN_FLIP, slot, count)",
    "t.m34 = -1.0 / 600.0;",
    "t = CATransform3DRotate(t, a, 1.0, 0.0, 0.0);",
    "if (mtn_nonwave_at_slot(c, MTN_JUMP, slot, count))",
    "dy += -30.0 * (0.5 - 0.5 * cos(a));",
    "if (c.verticalWave) dy += 9.0 * sin(a + colPhase * M_PI_2);",
    "if (c.horizontalWave) dx = 9.0 * sin(a + rowPhase * M_PI_2);",
    "if (dx != 0.0 || dy != 0.0) t = CATransform3DTranslate(t, dx, dy, 0.0);",
):
    assert piece in transform, piece

# The animation group: 17 keyframes over 4 seconds, looping forever.
group = body(M, "mtn_group_for")
for piece in (
    'NSString *cacheKey = [NSString stringWithFormat:@"%d:%d:%d", slot, colPhase, rowPhase];',
    "CAAnimationGroup *cached = cache[cacheKey];",
    "if (cached) return cached;",
    "const double phase = (!c.simultaneous && count > 0) ? (double)slot / (double)count : 0.0;",
    "mtn_nonwave_at_slot(c, MTN_TRANSPARENCY, slot, count)",
    "for (int i = 0; i <= MTN_INTERVALS; i++)",
    "u = fmod((double)i / (double)MTN_INTERVALS + phase, 1.0);",
    "if (u < 0.0) u += 1.0;",
    "CGFloat f = (CGFloat)i / (CGFloat)MTN_INTERVALS;",
    "[times addObject:@(f)];",
    "if (i == MTN_INTERVALS)",
    "[transforms addObject:transforms.firstObject];",
    "if (showOpacity) [opacity addObject:opacity.firstObject];",
    "CATransform3D t = mtn_transform(c, slot, count, colPhase, rowPhase, u);",
    "const double alpha = 0.65 + 0.35 * cos(2.0 * M_PI * u);",
    "[times insertObject:@(0.0) atIndex:0];",
    'CAKeyframeAnimation *transform = [CAKeyframeAnimation animationWithKeyPath:@"transform"];',
    "transform.values = transforms;",
    "transform.keyTimes = times;",
    "transform.duration = MTN_PERIOD;",
    'CAKeyframeAnimation *fade = [CAKeyframeAnimation animationWithKeyPath:@"opacity"];',
    "fade.values = opacity;",
    "fade.keyTimes = times;",
    "fade.duration = MTN_PERIOD;",
    "CAAnimationGroup *group = [CAAnimationGroup animation];",
    "group.animations = parts;",
    "group.duration = MTN_PERIOD;",
    "group.repeatCount = HUGE_VALF;",
    "group.removedOnCompletion = NO;",
    "cache[cacheKey] = group;",
):
    assert piece in group, piece

# Shared table keys: floor(x+.25) + 4096*floor(y+.25) + 16777216*page.
key_fn = body(M, "mtn_key_number")
assert "return @(xKey + 4096.0 * yKey + 16777216.0 * (double)page);" in key_fn
page_key = body(M, "mtn_page_key_format")
assert '(floor:(%@position.x + 0.25) + 4096.0 * floor:(%@position.y + 0.25) + 16777216.0 * floor:(%@superlayer.position.x / %.6f))' in page_key
dock_key = body(M, "mtn_dock_key_format")
assert '(floor:(%@position.x + 0.25) + 4096.0 * floor:(%@position.y + 0.25) + 16777216.0 * %ld.0)' in dock_key

bake = body(M, "mtn_bake")
assert "for (long page = firstPage; page <= lastPage + MTN_SPARE_PAGES; page++)" in bake
assert "const unsigned long gridIndex = (unsigned long)r * (unsigned long)cols + (unsigned long)col;" in bake
assert "gridIndex % (unsigned long)count" in bake
assert "const int colPhase = c.verticalWave ? (int)(col % 4) : 0;" in bake
assert "const int rowPhase = c.horizontalWave ? (int)(r % 4) : 0;" in bake
assert "table[mtn_key_number(x, y, page)] = group;" in bake
assert "const unsigned long gridIndex = (unsigned long)r * (unsigned long)dockCols + (unsigned long)col;" in bake
assert "table[mtn_key_number(x, y, dockPage)] = group;" in bake
assert bake.count("mtn_group_for(c, cache, slot, count, colPhase, rowPhase)") == 2

# Finding and reading the Home Screen, including the dock.
find_home = body(M, "mtn_find_home")
for piece in (
    'r_responds(manager, "dockListView")',
    'mtn_main(manager, "dockListView", 0, 0)',
    'r_responds(controller, "dockListView")',
    'mtn_main(controller, "dockListView", 0, 0)',
    "home->dockView = dockView;",
    'mtn_main(dockView, "layer", 0, 0)',
    '"scrollView", "iconListViews", "iconVisibilityHandling", "setIconVisibilityHandling:"',
):
    assert piece in find_home, piece

layout = body(M, "mtn_read_layout")
for piece in (
    '"iconListViews.layer.position"',
    '"iconListViews.layer.sublayers.position"',
    '"iconListViews.layer.sublayers.delegate.class.description"',
    "floor([read[0][p] CGPointValue].x / width)",
    'containsString:@"IconView"',
    # An empty page has no sublayers; KVC reports that as NSNull, not a
    # failure, so its icons are simply skipped.
    "if (![centers isKindOfClass:NSArray.class] || ![names isKindOfClass:NSArray.class]) continue;",
    "floor(c.x + 0.25)",
    "floor(c.y + 0.25)",
    "layout->dockPage = layout->lastPage + 3;",
    '"sublayers.position"',
    '"sublayers.delegate.class.description"',
    "layout->lastPage - layout->firstPage >= 64",
):
    assert piece in layout, piece

# The archive sent to SpringBoard.
send_table = body(M, "mtn_send_table")
for piece in (
    "archivedDataWithRootObject:table requiringSecureCoding:NO error:nil",
    "compressedDataUsingAlgorithm:NSDataCompressionAlgorithmZlib error:nil",
    "mtn_calloc(MTN_CHUNK)",
    "at < packed.length; at += MTN_CHUNK",
    "remote_write(buffer, (const uint8_t *)packed.bytes + at, n)",
    "appendBytes:length:",
    "decompressedDataUsingAlgorithm:error:",
    "unarchiveObjectWithData:",
    "mtn_send(remote, \"count\", 0, 0) != table.count",
):
    assert piece in send_table, piece

# Bind loops, the bind list, and the state/cleanup round trip.
build_loop = body(M, "mtn_build_loop")
for piece in (
    'mtn_inv(b, 0, "nextObject", "@@:", 0, 0)',
    "TERNARY(SELF != nil, %@, 'motionNone')",
    'table, "objectForKey:", "@@:@"',
    'mtn_inv(b, 0, "addAnimation:forKey:", "v@:@@", 0, animName)',
    'mtn_inv(b, 0, "setValue:forKey:", "v@:@@", 0, boundKey)',
    "for (int i = 0; i < MTN_LOOP_DOUBLINGS && !b->failed; i++)",
    "arrayByAddingObjectsFromArray:",
    'mtn_inv(b, 0, "objectEnumerator", "@@:", 0, 0)',
    "mtn_run(b, many)",
):
    assert piece in build_loop, piece

build_lists = body(M, "mtn_build_lists")
for piece in (
    "mtn_page_key_format(@\"\", width)",
    "mtn_dock_key_format(@\"\", dockPage)",
    '"setIconVisibilityHandling:"',
    "MTN_ALL_PAGES_VISIBLE",
    '"iconListViews.layer"',
    '"motionPages"',
    '"motionPagesTodo"',
    '"motionPagesLoop"',
    '"motionDockTodo"',
    '"motionDockLoop"',
    'mtn_add_if(b, bindList, layer, @"motionPagesTodo != motionNone", "motionPagesLoop");',
    'mtn_add_if(b, bindList, layer, @"motionDockTodo != motionNone", "motionDockLoop");',
    "SUBQUERY(motionPages, $p, $p.sublayers != nil).@unionOfArrays.sublayers",
    "SUBQUERY(motionDock, $p, $p.sublayers != nil).@unionOfArrays.sublayers",
    "($l.%@ != %@ OR FUNCTION($l, 'animationForKey:', '%s') == nil) AND FUNCTION(motionTable, 'objectForKey:', %@) != nil",
    "allPages, MTN_KEY, pageKeyForL, MTN_ANIM, pageKeyForL], layer);",
    "allDock, MTN_KEY, dockKeyForL, MTN_ANIM, dockKeyForL], layer);",
    '{ "motionNone", b->none }',
    '{ "motionTable", table }',
    '{ "motionDock", dockArray }',
    '{ "motionPagesLoop", pagesLoop }',
    '{ "motionDockLoop", dockLoop }',
):
    assert piece in build_lists, piece
add_if = body(M, "mtn_add_if")
assert 'TERNARY(%@, %s, motionNone)' in add_if
assert "mtn_eval(b, [NSString stringWithFormat:@\"TERNARY(%@, %s, motionNone)\", condition, key], layer)" in add_if
# The dock list holds the dock layer, or is the empty sentinel when there is none.
assert "uint64_t dockArray = b->none;" in build_lists
assert 'mtn_send(arr, "addObject:", home->dockLayer, 0);' in build_lists

remove = body(M, "mtn_remove")
for piece in (
    'mtn_get(home->layer, MTN_STATE)',
    'mtn_main(center, "removeObserver:", item[M_BIND], 0)',
    'mtn_get(home->layer, "motionPages")',
    '"@unionOfArrays.sublayers"',
    'mtn_get(home->layer, "motionDock")',
    'mtn_main(home->folderView, "setIconVisibilityHandling:", mtn_send(item[M_HANDLING], "integerValue", 0, 0), 0);',
    '"motionTable", "motionNone", "motionDock", "motionPages", "motionPagesTodo"',
    '"motionDockTodo", "motionPagesLoop", "motionDockLoop", MTN_STATE',
):
    assert piece in remove, piece
assert remove.count("makeObjectsPerformSelector:withObject:") == 4
assert remove.count("MTN_KEY, 0") == 4

install = body(M, "mtn_install")
for piece in (
    "mtn_send_table(b, table)",
    "mtn_invoke(bind)",
    "for (int i = 0; ok && i < 8; i++)",
    'mtn_get(home->layer, "motionPagesTodo")',
    'mtn_get(home->layer, "motionDockTodo")',
    '"_UIScrollViewWillBeginDraggingNotification"',
    '"SBFolderControllerWillBeginScrollingNotification"',
    '"SBFolderControllerDidEndScrollingNotification"',
    '"_UIScrollViewDidEndDraggingNotification"',
    '"_UIScrollViewDidEndDeceleratingNotification"',
    '"_UIScrollViewAnimationEndedNotification"',
    '"UIApplicationDidBecomeActiveNotification"',
    'home->scrollView },',
    '0 },',
    'r_msg2_main(center, "addObserver:selector:name:object:", bind, b->invoke, name, events[i].object);',
    "if (!ok) mtn_remove(home);",
    "mtn_clear_layer_keys(home->layer);",
):
    assert piece in install, piece

apply = body(M, "motion_apply_in_session")
for piece in (
    "if (!mtn_any_selected(config))",
    "if (!mtn_remove(&home))",
    'mtn_main(home.folderView, "iconVisibilityHandling", 0, 0) & 0xff',
    "if (handling > MTN_ALL_PAGES_VISIBLE) handling = 1;",
    "mtn_main(home.folderView, \"setIconVisibilityHandling:\", MTN_ALL_PAGES_VISIBLE, 0);",
    'mtn_main(lists, "makeObjectsPerformSelector:", r_sel("layoutIconsIfNeeded"), 0);',
    "mtn_read_layout(&home, &layout, &columns, &rows, &dockColumns, &dockRows)",
    "mtn_bake(config, layout.firstPage, layout.lastPage,",
    "table.count == 0 || table.count > MTN_MAX_ANIMATIONS",
    "mtn_install(&home, table, layout.width, layout.dockPage, handling)",
    'mtn_main(home.folderView, "setIconVisibilityHandling:", handling, 0);',
):
    assert piece in apply, piece
assert apply.count('mtn_main(home.folderView, "setIconVisibilityHandling:", handling, 0);') == 3
assert "Home screen icons are moving." in apply

stop_fn = body(M, "motion_stop_in_session")
assert "if (!mtn_find_home(&home)) return false;" in stop_fn
assert "bool had = mtn_get(home.layer, MTN_STATE) != 0;" in stop_fn
assert "bool ok = mtn_remove(&home);" in stop_fn
assert "return ok;" in stop_fn
forget = body(M, "motion_forget_remote_state")
assert re.sub(r"\s+", "", re.sub(r"//[^\n]*", "", forget)) == "{}"

print("PASS: Motion wiring, catalog, localization, and animation source")
