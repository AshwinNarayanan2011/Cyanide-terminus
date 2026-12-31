#!/usr/bin/env python3
"""iOS 27 betas get kernel access and file tools, never a session in another app."""
import pathlib, subprocess, tempfile
ROOT = pathlib.Path(__file__).resolve().parents[2]
CY = ROOT / "Cyanide"
CASES = [("iPhone18,3", "24A5390f", 1), ("iPhone14,6", "24A5390f", 1),
         ("iPhone19,3", "24B5099f", 1), ("iPhone12,8", "24A5355q", 1),
         ("iPhone18,3", "24C5037i", 0), ("iPhone18,3", "24A446", 0), ("iPhone19,4", "24A94425", 0),
         ("iPhone19,4", "24B91034", 0), ("iPhone19,2", "24A8428", 0), ("iPhone19,7", "24A427", 0),
         ("iPhone11,8", "24A5390f", 0), ("iPhone20,1", "24A5390f", 0), ("iPad16,1", "24A5390f", 0),
         ("iPhone18,3", "24A5390", 0), ("iPhone18,3", "24A5390ff", 0), ("iPhone18,3", "23A5390f", 0),
         ("iPhone", "24A5390f", 0), ("iPhone18", "24A5390f", 0), ("", "", 0)]
with tempfile.TemporaryDirectory() as tmp:
    src = pathlib.Path(tmp, "t.c")
    src.write_text('#include <stdio.h>\n#include "terminus_beta_build.h"\nint main(int c, char **v)'
                   '{ printf("%d", TerminusIsBetaBuild(v[1], v[2])); return 0; }')
    subprocess.run(["clang", "-Wall", "-Werror", "-I", str(CY / "kexploit"), str(src), "-o", f"{tmp}/t"], check=True)
    for machine, build, want in CASES:
        got = subprocess.run([f"{tmp}/t", machine, build], check=True, capture_output=True, text=True).stdout
        assert got == str(want), (machine, build, got)


def body(path, head):
    s = (CY / path).read_text()
    return s[s.index(head):s.index("\n}\n", s.index(head))]


ONLY = "terminus_backend_file_tools_only()"
backend = "kexploit/terminus_backend.m"
# An exact record always wins; only builds without one can be a beta.
assert "!TerminusCyanideOffsetsSupported(machine, build) &&" in body(backend, "bool terminus_backend_file_tools_only(void)\n{")
# Both kinds of session, and the start every caller goes through.
assert "!" + ONLY in body(backend, "bool terminus_backend_springboard_session_supported(void)\n{")
assert "!" + ONLY in body("kexploit/terminus_a13_legacy.m", "bool TerminusA13LegacyDevice(void) {")
start = body("TaskRop/RemoteCall.m", "int init_remote_call(const char* process, bool useMigFilterBypass) {")
assert start.index(ONLY) < start.index("TerminusA13LegacyDevice()") < start.index("remote_call_inflight_begin")
HOME = "installer/HomeViewController.m"   # after What's New, or right away without it
assert "if ([self showBetaNoticeIfNeeded]) return;" in body(HOME, "- (void)makeOffers\n{")
assert "if (![self showWhatsNewIfNeeded]) [self makeOffers];" in body(HOME, "- (void)viewDidAppear:(BOOL)animated")
assert "whatsNew.onClose = ^{ [weakSelf makeOffers]; };" in body(HOME, "- (BOOL)showWhatsNewIfNeeded\n{")
backend_all = (CY / "kexploit/terminus_backend.m").read_text()
assert "if (terminus_backend_file_tools_only())\n        return TerminusSupportBetaFilesOnly;" in backend_all
assert "beta: files only" in (CY / "kexploit/terminus_prober.m").read_text()
assert "This iOS beta gives kernel access" in (CY / "SystemInfoViewController.m").read_text()
# iPhone SE 3 on 24A5390f is the beta exception with an exact A15 RemoteCall target
# and exact kernelcache globals from Ping-2o/ios-offsets-db.
assert ('if ([build isEqualToString:@"24A5390f"] &&\n'
        '        [machine isEqualToString:@"iPhone14,6"]) {\n'
        '        return true;') in backend_all
for anchor in ("0xfffffff00adc8780", "0xfffffff007c51ff0"):
    assert anchor in body(backend, "static uint64_t TerminusAllprocStatic(const char *identifier)\n{") + \
                     body(backend, "static uint64_t TerminusKernprocGlobalStatic(const char *identifier)\n{")
offsets = (CY / "terminus/sources/krw/offsets_24a94425.h").read_text()
for needle in ("KRWDuoRemoteCallTarget24A5390fA15",
               'KRWDuoSystemValueEquals("hw.machine", "iPhone14,6") &&\n'
               '                   KRWDuoSystemValueEquals("kern.osversion", "24A5390f")',
               "offsets.allproc = UINT64_C(0xfffffff00adc8780);",
               "offsets.pid_hash_descriptor = UINT64_C(0xfffffff00ae0a448);",
               "offsets.proc_name = 0x55c;"):
    assert needle in offsets, needle
assert "iphone14,6-24A5390f" in (ROOT / "tools/terminus/device_profiles/allproc-anchors.json").read_text()
# The 24A5390f ANE helper starts with PACIBSP; BTI-only scanning crossed into
# the previous function and made its caller ambiguous.
kaslr = (CY / "terminus/sources/kaslr/kernel_layout.c").read_text()
assert "instruction == 0xd503245fu || instruction == 0xd503237fu" in kaslr
assert "KRWIsFunctionStartWord(KRWCodeWord(code, offset))" in kaslr
assert "KRWCodeWord(code, offset) == 0xd503245fu) break" not in kaslr
# iPhone SE 3 on 24A5390f rejects the two-map zero_h18 carrier (ANE code 6,
# 0x10004). Use the generic one-map carrier with completed-load acceptance,
# settling, zero-load retries/drain, and exact pre-prime restore (PR #357
# behavior adapted to subtype 5).
target = (CY / "terminus/sources/krw/target.m").read_text()
assert "static BOOL KRWIsIPhone14_6Beta(void) {" in target
assert 'strcmp(machine, "iPhone14,6") == 0 &&\n        strcmp(build, "24A5390f") == 0' in target
assert "if (redirectGeometry && KRWIsIPhone14_6Beta()) {" in target
assert "configured.zeroMapCount = 1;\n                configured.acceptsCompletedLoad = YES;\n                zero = &kZeroGeneric;" in target
write = (CY / "terminus/sources/krw/krw_ane_write.m").read_text()
assert "(_target.zeroMapCount == 2 ||\n        _target.acceptsCompletedLoad)" in write
assert write.count("if (_target.zeroMapCount == 2 || _target.acceptsCompletedLoad) {") == 2
bulk = (CY / "terminus/sources/krw/krw_bulk.m").read_text()
assert "[self write64ExactAtAddress:control + 0x18" in bulk
assert "[self write64ExactAtAddress:ackControl + 0x18" in bulk
assert "ackRestored && (_target.zeroMapCount == 2 ||\n                _target.acceptsCompletedLoad)" in bulk
transport = (CY / "terminus/sources/krw/transport.m").read_text()
assert transport.count("operation == KRWModelOperationZero\n        ? KRWLoadRetryLimit * 4 : KRWLoadRetryLimit") == 1
assert transport.count("operation == KRWModelOperationZero\n                    ? KRWLoadRetryLimit * 4 : KRWLoadRetryLimit") == 1
assert "stopAfterObservedRead ||\n            operation == KRWModelOperationZero" in transport
assert "error:stopAfterObservedRead\n                                             ? error : nil" in transport
profile = (ROOT / "tools/terminus/device_profiles/iphone14,6-24a5390f.json").read_text()
assert '"runtime_validated": false' in profile
print("ios beta builds ok")
