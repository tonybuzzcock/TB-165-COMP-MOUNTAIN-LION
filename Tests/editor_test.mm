// editor_test.mm  (macOS only)
// Loads the built plugin, opens its panel in an offscreen window the way a host
// does, renders screenshots, drives the controls with synthetic mouse events,
// checks host automation messages, and closes it again.
//
//   editor_test <plugin binary> <output dir for PNGs>

#import <Cocoa/Cocoa.h>

#include "../Source/VST2/vst2_abi.h"
#include "../Source/VST2/Params.h"
#include "../Source/VST2/Editor.h"

#include <dlfcn.h>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <string>
#include <algorithm>
#include <vector>

static int failures = 0;
static void check (bool ok, const char* what)
{
    std::printf ("  %s  %s\n", ok ? "ok  " : "FAIL", what);
    if (! ok) ++failures;
}

static int automateCalls = 0, beginCalls = 0, endCalls = 0;
static VstIntPtr VST_CALL hostCallback (AEffect*, VstInt32 opcode, VstInt32, VstIntPtr, void*, float)
{
    switch (opcode)
    {
        case audioMasterVersion:   return 2400;
        case audioMasterAutomate:  ++automateCalls; return 0;
        case audioMasterBeginEdit: ++beginCalls; return 1;
        case audioMasterEndEdit:   ++endCalls; return 1;
        default:                   return 0;
    }
}

typedef AEffect* (*EntryProc) (audioMasterCallback);

static VstIntPtr call (AEffect* e, VstInt32 op, VstInt32 idx = 0, VstIntPtr val = 0, void* ptr = 0, float opt = 0.0f)
{
    return e->dispatcher (e, op, idx, val, ptr, opt);
}

static NSData* renderPNG (NSView* v, const std::string& path)
{
    const NSRect b = [v bounds];
    NSBitmapImageRep* rep = [v bitmapImageRepForCachingDisplayInRect: b];
    [v cacheDisplayInRect: b toBitmapImageRep: rep];
    NSData* png = [rep representationUsingType: NSPNGFileType properties: [NSDictionary dictionary]];
    [png writeToFile: [NSString stringWithUTF8String: path.c_str()] atomically: YES];
    std::printf ("  wrote %s (%lu bytes)\n", path.c_str(), (unsigned long) [png length]);
    return png;
}

// Send a mouse event at a point in the panel's (flipped) coordinates.
static void mouse (NSWindow* w, NSView* v, NSEventType type, NSPoint panelPt, int clicks = 1, NSUInteger mods = 0)
{
    const NSPoint wp = [v convertPoint: panelPt toView: nil];
    NSEvent* e = [NSEvent mouseEventWithType: type location: wp modifierFlags: mods timestamp: 0
                                windowNumber: [w windowNumber] context: nil eventNumber: 0
                                  clickCount: clicks pressure: 1.0f];
    if (type == NSLeftMouseDown) [v mouseDown: e];
    else if (type == NSLeftMouseDragged) [v mouseDragged: e];
    else [v mouseUp: e];
}

static void pump (double secs)
{
    [[NSRunLoop currentRunLoop] runUntilDate: [NSDate dateWithTimeIntervalSinceNow: secs]];
}

static void click (NSWindow* w, NSView* v, CGFloat x, CGFloat y, NSUInteger mods = 0)
{
    mouse (w, v, NSLeftMouseDown, NSMakePoint (x, y), 1, mods);
    mouse (w, v, NSLeftMouseUp,   NSMakePoint (x, y), 1, mods);
}

// Play a block through the plugin (stereo)
static void play (AEffect* e, double amp, double hz, int n)
{
    std::vector<float> a (n), b (n), oa (n), ob (n);
    for (int i = 0; i < n; ++i) a[i] = b[i] = (float) (amp * std::sin (2.0 * 3.14159265358979 * hz * i / 44100.0));
    float* in[2] = { &a[0], &b[0] };
    float* out[2] = { &oa[0], &ob[0] };
    for (int i = 0; i < n; i += 512)
    {
        float* ii[2] = { in[0] + i, in[1] + i };
        float* oo[2] = { out[0] + i, out[1] + i };
        e->processReplacing (e, ii, oo, std::min (512, n - i));
    }
}

int main (int argc, char** argv)
{
    if (argc < 3) { std::printf ("usage: %s <plugin binary> <png dir>\n", argv[0]); return 2; }
    setvbuf (stdout, 0, _IONBF, 0);   // unbuffered, so a crash still shows how far it got
    NSAutoreleasePool* pool = [[NSAutoreleasePool alloc] init];
    [NSApplication sharedApplication];
    const std::string dir = argv[2];

    // Keep the test's presets away from any real ones
    const std::string presetFile = dir + "/test_presets/Presets.txt";
    setenv ("TB165_PRESET_FILE", presetFile.c_str(), 1);
    std::remove (presetFile.c_str());

    void* lib = dlopen (argv[1], RTLD_NOW | RTLD_LOCAL);
    if (! lib) { std::printf ("dlopen failed: %s\n", dlerror()); return 1; }
    EntryProc entry = (EntryProc) dlsym (lib, "VSTPluginMain");
    if (! entry) { std::printf ("no entry point\n"); return 1; }
    AEffect* e = entry (hostCallback);
    call (e, effOpen);
    call (e, effSetSampleRate, 0, 0, 0, 44100.0f);
    call (e, effMainsChanged, 0, 1);

    using namespace tb165;
    std::printf ("Editor\n");
    check ((e->flags & effFlagsHasEditor) != 0, "plugin reports a custom editor");
    ERect* r = 0;
    call (e, effEditGetRect, 0, 0, &r);
    check (r && r->right - r->left == kEditorWidth && r->bottom - r->top == kEditorHeight,
           "editor size as declared");

    NSWindow* win = [[NSWindow alloc] initWithContentRect: NSMakeRect (0, 0, kEditorWidth, kEditorHeight)
                                                styleMask: NSBorderlessWindowMask
                                                  backing: NSBackingStoreBuffered defer: NO];
    NSView* parent = [win contentView];
    check (call (e, effEditOpen, 0, 0, parent) == 1, "effEditOpen succeeds");
    check ([[parent subviews] count] == 1, "panel view added to the host's view");
    NSView* panel = [[parent subviews] count] ? [[parent subviews] objectAtIndex: 0] : nil;
    if (! panel) return 1;
    check (NSEqualSizes ([panel frame].size, NSMakeSize (kEditorWidth, kEditorHeight)), "panel has the declared size");

    NSData* pngDefault = renderPNG (panel, dir + "/panel_default.png");
    check ([pngDefault length] > 10000, "panel renders");

    std::printf ("\nControls\n");
    // Drag the OUTPUT GAIN knob down 50 px: -0.25
    e->setParameter (e, kOutput, 0.5f);
    const float g0 = e->getParameter (e, kOutput);
    automateCalls = beginCalls = endCalls = 0;
    mouse (win, panel, NSLeftMouseDown,    NSMakePoint (930, 82));
    mouse (win, panel, NSLeftMouseDragged, NSMakePoint (930, 107));
    mouse (win, panel, NSLeftMouseDragged, NSMakePoint (930, 132));
    mouse (win, panel, NSLeftMouseUp,      NSMakePoint (930, 132));
    const float g1 = e->getParameter (e, kOutput);
    std::printf ("  Output %.2f -> %.2f\n", g0, g1);
    check (std::fabs (g1 - (g0 - 0.25f)) < 0.02f, "dragging a knob down turns it down");
    check (automateCalls > 0 && beginCalls == 1 && endCalls == 1, "host gets begin / automate / end");

    mouse (win, panel, NSLeftMouseDown, NSMakePoint (930, 82), 2);
    mouse (win, panel, NSLeftMouseUp,   NSMakePoint (930, 82), 2);
    check (std::fabs (e->getParameter (e, kOutput) - kDefaults[kOutput]) < 1e-6f, "double-click resets a knob");

    // Each knob answers where it is drawn
    {
        const int knobs[11] = { kThreshold, kRatio, kAttack, kRelease, kStopLevel, kOutput, kScLow, kScMid, kScHigh, kMix, -1 };
        const CGFloat kx[10] = { 201, 352, 492, 642, 800, 930, 300, 450, 600, 930 };
        const CGFloat ky[10] = { 140, 132, 140, 140,  82,  82, 280, 280, 280, 280 };
        bool all = true;
        for (int k = 0; k < 10; ++k)
        {
            for (int j = 0; j < 10; ++j) e->setParameter (e, knobs[j], 0.5f);
            mouse (win, panel, NSLeftMouseDown,    NSMakePoint (kx[k], ky[k]));
            mouse (win, panel, NSLeftMouseDragged, NSMakePoint (kx[k], ky[k] - 20));
            mouse (win, panel, NSLeftMouseUp,      NSMakePoint (kx[k], ky[k] - 20));
            bool others = true;
            for (int j = 0; j < 10; ++j) if (j != k && e->getParameter (e, knobs[j]) != 0.5f) others = false;
            if (! (e->getParameter (e, knobs[k]) > 0.55f) || ! others) { all = false; std::printf ("  knob %d did not turn alone\n", knobs[k]); }
        }
        for (int j = 0; j < 10; ++j) e->setParameter (e, knobs[j], kDefaults[knobs[j]]);
        check (all, "all ten knobs turn on their own");
    }

    // AUTO and the METER buttons
    {
        click (win, panel, 567, 176);
        check (e->getParameter (e, kAuto) < 0.5f, "AUTO button: out (manual attack / release)");
        click (win, panel, 567, 176);
        check (e->getParameter (e, kAuto) >= 0.5f, "and in again");
        const CGFloat xs[3] = { 745, 800, 855 };
        bool ok = true;
        for (int k = 0; k < 3; ++k)
        {
            click (win, panel, xs[k], 190);
            if (stepIndex (e->getParameter (e, kMeterSel), kMeterCount) != k) ok = false;
        }
        check (ok, "METER INPUT / OUTPUT / GAIN CHANGE latch in");
    }
    // SIDECHAIN OFF / INTERNAL and MODE
    {
        click (win, panel, 122, 282);
        check (e->getParameter (e, kScIn) >= 0.5f, "SIDECHAIN INTERNAL");
        pump (0.1);
        renderPNG (panel, dir + "/panel_sidechain_internal.png");
        click (win, panel, 62, 282);
        check (e->getParameter (e, kScIn) < 0.5f, "SIDECHAIN OFF");
        const CGFloat mx[3] = { 712, 766, 820 };
        bool ok = true;
        for (int k = 0; k < 3; ++k)
        {
            click (win, panel, mx[k], 282);
            if (stepIndex (e->getParameter (e, kModeSel), kModeCount) != k) ok = false;
        }
        check (ok, "MODE MONO / STEREO / DUAL MONO latch in");
        e->setParameter (e, kModeSel, kDefaults[kModeSel]);
    }

    // SYSTEM BYPASS: this plugin only. Fades to the dry input, then passes it bit for bit (delayed by the latency).
    {
        click (win, panel, 930, 190);
        check (e->getParameter (e, kBypass) >= 0.5f, "SYSTEM BYPASS button latches in");
        const int n = 22050, lat = e->initialDelay;
        std::vector<float> a (n), b (n), oa (n), ob (n);
        for (int i = 0; i < n; ++i) { a[i] = (float) (0.3 * std::sin (0.031 * i)); b[i] = (float) (0.2 * std::sin (0.017 * i)); }
        float* in[2] = { &a[0], &b[0] };
        float* out[2] = { &oa[0], &ob[0] };
        e->processReplacing (e, in, out, n);
        bool exact = true;
        for (int i = n / 2; i < n; ++i) if (oa[i] != a[i - lat] || ob[i] != b[i - lat]) exact = false;
        check (exact, "bypassed: the input comes out bit for bit");
        pump (0.1);
        renderPNG (panel, dir + "/panel_bypassed.png");
        click (win, panel, 930, 190);
        check (e->getParameter (e, kBypass) < 0.5f, "and out again");
    }

    // RELEASE turned shows in the readout
    mouse (win, panel, NSLeftMouseDown,    NSMakePoint (642, 140));
    mouse (win, panel, NSLeftMouseDragged, NSMakePoint (642, 130));
    mouse (win, panel, NSLeftMouseUp,      NSMakePoint (642, 130));
    renderPNG (panel, dir + "/panel_readout.png");
    e->setParameter (e, kRelease, kDefaults[kRelease]);

    std::printf ("\nPresets\n");
    #define SLOT(k) NSMakePoint (112.0 + (k) * 44.0 + 19.0, 406.0)
    e->setParameter (e, kThreshold, 0.3f);
    e->setParameter (e, kRatio, 1.0f);
    pump (0.1);
    mouse (win, panel, NSLeftMouseDown, NSMakePoint (70, 406));     // SAVE
    mouse (win, panel, NSLeftMouseUp,   NSMakePoint (70, 406));
    mouse (win, panel, NSLeftMouseDown, SLOT (2));                   // slot 3
    mouse (win, panel, NSLeftMouseUp,   SLOT (2));
    FILE* pf = std::fopen (presetFile.c_str(), "r");
    check (pf != 0, "SAVE then a slot writes the preset file");
    if (pf) std::fclose (pf);

    NSTextField* field = nil;
    for (NSView* sv in [panel subviews])
        if ([sv isKindOfClass: [NSTextField class]]) field = (NSTextField*) sv;
    check (field != nil, "saving opens a box to name the preset");
    renderPNG (panel, dir + "/panel_naming.png");
    if (field)
    {
        [field setStringValue: @"Bass DI, infinity, slow release, 40 chars"];
        [field sendAction: [field action] to: [field target]];       // Return
        pump (0.2);
    }
    bool named = false;
    pf = std::fopen (presetFile.c_str(), "r");
    if (pf)
    {
        char ln[256];
        while (std::fgets (ln, sizeof (ln), pf)) if (std::strstr (ln, "name 3: Bass DI, infinity, slow release, 40 char")) named = true;
        std::fclose (pf);
    }
    check (named, "Return saves the name with the preset");
    bool gone = true;
    for (NSView* sv in [panel subviews]) if ([sv isKindOfClass: [NSTextField class]]) gone = false;
    check (gone, "and the name box goes away");
    renderPNG (panel, dir + "/panel_preset_saved.png");

    e->setParameter (e, kThreshold, 0.9f);
    e->setParameter (e, kRatio, 0.0f);
    e->setParameter (e, kBypass, 1.0f);
    pump (0.1);
    automateCalls = 0;
    mouse (win, panel, NSLeftMouseDown, SLOT (2));
    mouse (win, panel, NSLeftMouseUp,   SLOT (2));
    check (std::fabs (e->getParameter (e, kThreshold) - 0.3f) < 1e-5f
           && e->getParameter (e, kRatio) == 1.0f, "clicking the slot recalls the saved settings");
    check (e->getParameter (e, kBypass) >= 0.5f, "recalling a preset leaves BYPASS alone");
    e->setParameter (e, kBypass, 0.0f);
    check (automateCalls >= kNumParams - 1, "recall tells the host about every parameter");
    renderPNG (panel, dir + "/panel_preset_loaded.png");

    // Clicking the readout while the preset is in use renames it; Esc keeps the old name
    mouse (win, panel, NSLeftMouseDown, NSMakePoint (850, 406));
    mouse (win, panel, NSLeftMouseUp,   NSMakePoint (850, 406));
    field = nil;
    for (NSView* sv in [panel subviews]) if ([sv isKindOfClass: [NSTextField class]]) field = (NSTextField*) sv;
    check (field != nil, "clicking the readout opens the name to edit");
    if (field)
    {
        [field setStringValue: @"Something else"];
        [(id) panel control: field textView: nil doCommandBySelector: @selector (cancelOperation:)];   // Esc
        pump (0.2);
    }
    named = false;
    pf = std::fopen (presetFile.c_str(), "r");
    if (pf)
    {
        char ln[256];
        while (std::fgets (ln, sizeof (ln), pf)) if (std::strstr (ln, "name 3: Bass DI, infinity, slow release")) named = true;
        std::fclose (pf);
    }
    check (named, "Esc keeps the old name");

    const float before = e->getParameter (e, kThreshold);
    mouse (win, panel, NSLeftMouseDown, SLOT (5));                   // empty slot 6
    mouse (win, panel, NSLeftMouseUp,   SLOT (5));
    check (e->getParameter (e, kThreshold) == before, "an empty slot changes nothing");
    e->setParameter (e, kRatio, kDefaults[kRatio]);
    e->setParameter (e, kThreshold, kDefaults[kThreshold]);

    std::printf ("\nHost automation shows on the panel\n");
    NSData* pngBefore = renderPNG (panel, dir + "/panel_before_host.png");
    e->setParameter (e, kAttack, 1.0f);
    e->setParameter (e, kAuto, 0.0f);
    pump (0.3);
    NSData* pngAfter = renderPNG (panel, dir + "/panel_changed.png");
    check (! [pngAfter isEqualToData: pngBefore], "panel redraws after host changes");
    e->setParameter (e, kAttack, kDefaults[kAttack]);
    e->setParameter (e, kAuto, kDefaults[kAuto]);

    std::printf ("\nMeter and lights follow the circuit\n");
    {
        e->setParameter (e, kThreshold, 0.4f);           // -20 dB
        e->setParameter (e, kMeterSel, stepValue (kMeterGain, kMeterCount));
        play (e, 0.0, 1000.0, 4096);
        pump (0.6);
        NSData* rest = renderPNG (panel, dir + "/panel_meter_rest.png");
        play (e, 0.3, 1000.0, 44100);
        pump (0.6);
        play (e, 0.3, 1000.0, 4096);
        NSData* gr = renderPNG (panel, dir + "/panel_meter_gain_change.png");
        check (! [gr isEqualToData: rest], "GAIN CHANGE: the needle drops, the ABOVE light comes on");
        e->setParameter (e, kStopLevel, 0.0f);           // -2 dBm: PeakStop working
        e->setParameter (e, kOutput, 1.0f);
        play (e, 0.3, 1000.0, 4096);
        pump (0.05);
        play (e, 0.3, 1000.0, 2048);
        renderPNG (panel, dir + "/panel_peakstop.png");
        e->setParameter (e, kStopLevel, kDefaults[kStopLevel]);
        e->setParameter (e, kOutput, kDefaults[kOutput]);
        e->setParameter (e, kMeterSel, stepValue (kMeterOut, kMeterCount));
        play (e, 0.3, 1000.0, 4096);
        pump (0.6);
        play (e, 0.3, 1000.0, 4096);
        click (win, panel, 352, 132);                                 // readout shows COMPRESSION
        renderPNG (panel, dir + "/panel_showcase.png");
        e->setParameter (e, kThreshold, kDefaults[kThreshold]);
    }
    std::printf ("\nClose\n");
    call (e, effEditClose);
    check ([[parent subviews] count] == 0, "effEditClose removes the panel");
    check (call (e, effEditOpen, 0, 0, parent) == 1 && [[parent subviews] count] == 1, "reopens");
    call (e, effEditClose);
    call (e, effMainsChanged, 0, 0);
    call (e, effClose);
    [win release];
    [pool release];      // drain before unloading the plugin's code
    dlclose (lib);

    std::printf ("\n%s (%d failure%s)\n", failures ? "FAILED" : "ALL EDITOR CHECKS PASSED", failures, failures == 1 ? "" : "s");
    return failures ? 1 : 0;
}
