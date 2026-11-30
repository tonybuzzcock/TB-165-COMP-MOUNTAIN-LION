// PanelView.mm
// The custom panel for TB 165 Comp: an original drawing with the dbx 165A's
// controls and markings, given the roomier layout of the SKnote C165a (the user's
// choice), in two units:
//
//  - The 165A, black face: BELOW / OVER EASY / ABOVE lights, THRESHOLD (-40 .. +10),
//    the big COMPRESSION dial (1 1.5 2 3 4 6 10 20 infinity), ATTACK (400 .. 1
//    dB/msec) and RELEASE (4K .. 10 dB/sec) with the AUTO light and button between
//    them, the PEAKSTOP light, STOP LEVEL (-2 .. +24), OUTPUT GAIN (-20 .. +20), the
//    METER buttons (INPUT / OUTPUT / GAIN CHANGE), SYSTEM BYPASS (this plugin only,
//    never the host) and the VU meter. No maker's logo: the user's TB electronic logo
//    sits where it would be, "165 COMP" under it.
//  - The sidechain unit under it: SIDECHAIN OFF / INTERNAL, LOW / MID / HIGH, MODE
//    (MONO / STEREO / DUAL MONO) and DRY / WET.
//  - The plugin strip: PRESETS (SAVE and eight named slots) and the lime-green readout.
//
// Every button lights up when it is in. Cocoa, manual retain/release, and only APIs
// that exist in Mac OS X 10.8.5. Everything is drawn in code; no image files.

#import <Cocoa/Cocoa.h>

#include "Editor.h"
#include "Params.h"
#include "Presets.h"
#include "TBLogo.h"
#include "../DSP/Comp165.h"

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstring>

using namespace tb165;

namespace
{

enum CtlType { kCtlKnob, kCtlBigKnob, kCtlButton, kCtlToggle };

struct Ctl
{
    int param;
    int type;
    CGFloat cx, cy, r;
    int which;             // buttons: the position this button selects
    const char* label;
};

const CGFloat kTopH = 236.0;           // the 165A unit
const CGFloat kSideBottom = 352.0;     // the sidechain unit below it, then the strip
const CGFloat kKnobR = 23.0, kBigR = 40.0, kBtnR = 13.0;
const CGFloat kSideY = 282.0;          // sidechain unit: controls' centre line

const Ctl kCtls[] = {
    { kThreshold, kCtlKnob,    201, 140, kKnobR, 0, "THRESHOLD" },
    { kRatio,     kCtlBigKnob, 352, 132, kBigR,  0, "COMPRESSION" },
    { kAttack,    kCtlKnob,    492, 140, kKnobR, 0, "ATTACK" },
    { kAuto,      kCtlToggle,  567, 176, kBtnR,  0, "AUTO" },
    { kRelease,   kCtlKnob,    642, 140, kKnobR, 0, "RELEASE" },
    { kStopLevel, kCtlKnob,    800,  82, kKnobR, 0, "STOP LEVEL" },
    { kOutput,    kCtlKnob,    930,  82, kKnobR, 0, "OUTPUT GAIN" },
    { kMeterSel,  kCtlButton,  745, 190, kBtnR,  kMeterIn,   "INPUT" },
    { kMeterSel,  kCtlButton,  800, 190, kBtnR,  kMeterOut,  "OUTPUT" },
    { kMeterSel,  kCtlButton,  855, 190, kBtnR,  kMeterGain, "GAIN" },
    { kBypass,    kCtlToggle,  930, 190, kBtnR,  0, "BYPASS" },
    // Sidechain unit
    { kScIn,      kCtlButton,   62, kSideY, kBtnR, 0, "OFF" },
    { kScIn,      kCtlButton,  122, kSideY, kBtnR, 1, "INTERNAL" },
    { kScLow,     kCtlKnob,    300, kSideY - 2, kKnobR, 0, "LOW" },
    { kScMid,     kCtlKnob,    450, kSideY - 2, kKnobR, 0, "MID" },
    { kScHigh,    kCtlKnob,    600, kSideY - 2, kKnobR, 0, "HIGH" },
    { kModeSel,   kCtlButton,  712, kSideY, kBtnR, kModeMono,   "MONO" },
    { kModeSel,   kCtlButton,  766, kSideY, kBtnR, kModeStereo, "STEREO" },
    { kModeSel,   kCtlButton,  820, kSideY, kBtnR, kModeDual,   "DUAL" },
    { kMix,       kCtlKnob,    930, kSideY - 2, kKnobR, 0, "DRY / WET" },
};
const int kNumCtls = (int) (sizeof (kCtls) / sizeof (kCtls[0]));

const NSRect kMeterRect = { { 1012.0, 46.0 }, { 194.0, 132.0 } };
const NSRect kLogoBox   = { { 34.0, 26.0 }, { 112.0, 56.0 } };
const NSPoint kKneeLed[3] = { { 180, 46 }, { 201, 46 }, { 222, 46 } };
const NSPoint kAutoLed = { 567, 104 };
const NSPoint kPeakLed = { 712, 62 };

// Strip: preset section, then the readout
const CGFloat kStripLabelY = 370.0;
const NSRect kSaveRect = { { 40.0, 386.0 }, { 60.0, 40.0 } };
const CGFloat kSlotX0 = 112.0, kSlotPitch = 44.0, kSlotW = 38.0, kSlotY = 386.0, kSlotH = 40.0;
const NSRect kReadoutRect = { { 500.0, 386.0 }, { 700.0, 40.0 } };

inline NSRect slotRect (int k) { return NSMakeRect (kSlotX0 + k * kSlotPitch, kSlotY, kSlotW, kSlotH); }

// Pointer angle (radians, 0 = up, clockwise positive): 300 degrees of travel
inline CGFloat knobAngle (CGFloat v) { return (CGFloat) ((-150.0 + 300.0 * v) * M_PI / 180.0); }

inline NSPoint polar (CGFloat cx, CGFloat cy, CGFloat r, CGFloat a)
{
    return NSMakePoint (cx + r * std::sin (a), cy - r * std::cos (a));
}

NSColor* rgb (int r, int g, int b) { return [NSColor colorWithCalibratedRed: r / 255.0 green: g / 255.0 blue: b / 255.0 alpha: 1.0]; }
NSColor* ink()   { return rgb (236, 236, 232); }       // white lettering on the black faces
NSColor* stripInk() { return rgb (20, 20, 22); }       // black lettering on the silver strip

NSFont* boldFont (CGFloat size)
{
    NSFont* f = [NSFont fontWithName: @"Helvetica-Bold" size: size];
    return f ? f : [NSFont boldSystemFontOfSize: size];
}
NSFont* plainFont (CGFloat size)
{
    NSFont* f = [NSFont fontWithName: @"Helvetica" size: size];
    return f ? f : [NSFont systemFontOfSize: size];
}
NSFont* lightFont (CGFloat size)
{
    NSFont* f = [NSFont fontWithName: @"Helvetica-Light" size: size];
    return f ? f : plainFont (size);
}

NSDictionary* textAttrs (NSFont* font, NSColor* color, CGFloat kern)
{
    return [NSDictionary dictionaryWithObjectsAndKeys:
              font, NSFontAttributeName, color, NSForegroundColorAttributeName,
              [NSNumber numberWithDouble: kern], NSKernAttributeName, nil];
}

NSSize textSize (const char* s, NSFont* font, CGFloat kern = 0.0)
{
    return [[NSString stringWithUTF8String: s] sizeWithAttributes: textAttrs (font, ink(), kern)];
}

void drawText (const char* s, NSFont* font, NSColor* color, CGFloat cx, CGFloat cy, CGFloat kern = 0.0)
{
    NSString* str = [NSString stringWithUTF8String: s];
    NSDictionary* attrs = textAttrs (font, color, kern);
    const NSSize sz = [str sizeWithAttributes: attrs];
    [str drawAtPoint: NSMakePoint (cx - (sz.width - kern) * 0.5, cy - sz.height * 0.5) withAttributes: attrs];
}

void line (CGFloat x0, CGFloat y0, CGFloat x1, CGFloat y1, CGFloat w)
{
    NSBezierPath* p = [NSBezierPath bezierPath];
    [p moveToPoint: NSMakePoint (x0, y0)];
    [p lineToPoint: NSMakePoint (x1, y1)];
    [p setLineWidth: w];
    [p setLineCapStyle: NSRoundLineCapStyle];
    [p stroke];
}

void dot (NSPoint c, CGFloat r)
{
    [[NSBezierPath bezierPathWithOvalInRect: NSMakeRect (c.x - r, c.y - r, 2 * r, 2 * r)] fill];
}

// The 165A's meter: -20 .. +10 dB, evenly spaced
CGFloat vuAngleDeg (double db)
{
    if (db < -22.0) db = -22.0;
    if (db > 12.0) db = 12.0;
    return (CGFloat) (-45.0 + 90.0 * (db + 20.0) / 30.0);
}

// Scale markings, evenly spaced around each knob (the control laws follow them)
struct Scale { int n; const char* marks[9]; };
const Scale kThrScale   = { 6, { "-40", "-30", "-20", "-10", "0", "+10" } };
const Scale kRatioScale = { 9, { "1", "1.5", "2", "3", "4", "6", "10", "20", "\xE2\x88\x9E" } };
const Scale kAtkScale   = { 5, { "400", "100", "40", "10", "1" } };
const Scale kRelScale   = { 5, { "4K", "1K", "400", "100", "10" } };
const Scale kStopScale  = { 7, { "-2", "0", "+5", "+10", "+15", "+20", "+24" } };
const Scale kOutScale   = { 5, { "-20", "-10", "0", "+10", "+20" } };

} // namespace

//==============================================================================
@interface TB165PanelView : NSView <NSTextFieldDelegate>
{
    EditorHost* host;
    float shown[kNumParams];
    float meter[kNumMeters];
    double needle;          // VU needle position, dB on the meter's scale
    NSTimer* timer;
    int dragCtl;
    CGFloat dragStartY, dragStartValue;
    int readoutParam;
    bool saveMode;
    int activePreset;
    bool presetUsed[kNumPresetSlots];
    char status[96];
    NSImage* backdrop;      // faces, strip and fixed lettering, made once
    NSTextField* nameField; // naming a preset, over the readout
    NSTextField* retiredField;
    int namingSlot;
}
- (id) initWithFrame: (NSRect) frame host: (EditorHost*) h;
- (void) shutdown;
@end

@implementation TB165PanelView

- (id) initWithFrame: (NSRect) frame host: (EditorHost*) h
{
    self = [super initWithFrame: frame];
    if (self)
    {
        host = h;
        for (int i = 0; i < kNumParams; ++i) shown[i] = host->getParam (i);
        for (int i = 0; i < kNumMeters; ++i) meter[i] = host->getMeter (i);
        needle = -20.0;
        dragCtl = -1;
        readoutParam = -1;
        saveMode = false;
        activePreset = -1;
        status[0] = 0;
        backdrop = nil;
        nameField = nil;
        retiredField = nil;
        namingSlot = -1;
        host->refreshPresets();
        for (int k = 0; k < kNumPresetSlots; ++k) presetUsed[k] = host->presetExists (k);
        timer = [[NSTimer timerWithTimeInterval: 1.0 / 20.0 target: self selector: @selector (tick:)
                                       userInfo: nil repeats: YES] retain];
        [[NSRunLoop currentRunLoop] addTimer: timer forMode: NSDefaultRunLoopMode];
        [[NSRunLoop currentRunLoop] addTimer: timer forMode: NSEventTrackingRunLoopMode];
    }
    return self;
}

- (void) shutdown
{
    [NSObject cancelPreviousPerformRequestsWithTarget: self];
    namingSlot = -1;
    [self dropRetired];
    if (nameField)
    {
        [nameField setDelegate: nil];
        [nameField setTarget: nil];
        [nameField removeFromSuperview];
        [nameField release];
        nameField = nil;
    }
    if (timer) { [timer invalidate]; [timer release]; timer = nil; }
    if (backdrop) { [backdrop release]; backdrop = nil; }
    host = 0;
}

- (void) dealloc
{
    [self shutdown];
    [super dealloc];
}

- (BOOL) isFlipped { return YES; }
- (BOOL) isOpaque { return YES; }
- (BOOL) acceptsFirstMouse: (NSEvent*) e { (void) e; return YES; }

// What the needle should read now (dB on the -20 .. +10 scale; 0 = +4 dBu)
- (double) meterTarget
{
    const int m = stepIndex (shown[kMeterSel], kMeterCount);
    if (m == kMeterIn)  return meter[kMeterInDbu] - 4.0;
    if (m == kMeterOut) return meter[kMeterOutDbu] - 4.0;
    return -meter[kMeterGrDb];                               // GAIN CHANGE reads down from 0
}

// Host-side changes (automation, presets) redraw the panel; the needle swings like a VU.
- (void) tick: (NSTimer*) t
{
    (void) t;
    if (! host) return;
    bool changed = false;
    for (int i = 0; i < kNumParams; ++i)
    {
        const float v = host->getParam (i);
        if (v != shown[i]) { shown[i] = v; changed = true; }
    }
    const float oldKnee = meter[kMeterKnee], oldPeak = meter[kMeterPeak];
    for (int i = 0; i < kNumMeters; ++i) meter[i] = host->getMeter (i);
    if (meter[kMeterKnee] != oldKnee || meter[kMeterPeak] != oldPeak) changed = true;
    const double target = [self meterTarget];
    const double old = needle;
    needle += (target - needle) * 0.42;                     // ~300 ms to 99 % at 20 Hz
    if (changed) [self setNeedsDisplay: YES];
    else if (std::fabs (needle - old) > 0.01) [self setNeedsDisplayInRect: NSInsetRect (kMeterRect, -4.0, -4.0)];
}

//------------------------------------------------------------------------------
// Drawing

- (void) drawScrewAt: (NSPoint) c radius: (CGFloat) r
{
    NSBezierPath* head = [NSBezierPath bezierPathWithOvalInRect: NSMakeRect (c.x - r, c.y - r, 2 * r, 2 * r)];
    NSGradient* g = [[[NSGradient alloc] initWithStartingColor: rgb (200, 200, 196) endingColor: rgb (90, 90, 88)] autorelease];
    [g drawInBezierPath: head relativeCenterPosition: NSMakePoint (-0.35, 0.4)];
    [rgb (20, 20, 20) set];
    [head setLineWidth: 0.8];
    [head stroke];
    const CGFloat k = r * 0.6;
    [rgb (40, 40, 40) set];
    line (c.x - k, c.y, c.x + k, c.y, r * 0.25);
    line (c.x, c.y - k, c.x, c.y + k, r * 0.25);
}

// A black anodised face with fine brushing
- (void) drawFace: (NSRect) face seed: (unsigned) seed
{
    NSGradient* fg = [[[NSGradient alloc] initWithColorsAndLocations:
                         rgb (38, 38, 40), 0.0, rgb (24, 24, 26), 0.45, rgb (15, 15, 16), 1.0, nil] autorelease];
    [fg drawInRect: face angle: 90.0];
    for (int k = 0; k < 700; ++k)
    {
        seed = seed * 1664525u + 1013904223u; const CGFloat y = NSMinY (face) + (seed >> 8) / 16777216.0 * face.size.height;
        seed = seed * 1664525u + 1013904223u; const CGFloat x = (seed >> 8) / 16777216.0 * face.size.width;
        seed = seed * 1664525u + 1013904223u; const double q = (seed >> 8) / 16777216.0;
        [[NSColor colorWithCalibratedWhite: 1.0 alpha: 0.015 + 0.03 * q] set];
        NSRectFillUsingOperation (NSMakeRect (x, y, 40.0 + 200.0 * q, 0.7), NSCompositeSourceOver);
    }
    [[NSColor colorWithCalibratedWhite: 1.0 alpha: 0.10] set];
    NSRectFillUsingOperation (NSMakeRect (NSMinX (face), NSMinY (face), face.size.width, 1.0), NSCompositeSourceOver);
    [[NSColor colorWithCalibratedWhite: 0.0 alpha: 0.8] set];
    NSRectFillUsingOperation (NSMakeRect (NSMinX (face), NSMaxY (face) - 1.0, face.size.width, 1.0), NSCompositeSourceOver);
}

// A chrome rail between the units (as on the SKnote's rack)
- (void) drawRailAt: (CGFloat) y
{
    const CGFloat w = [self bounds].size.width;
    NSGradient* g = [[[NSGradient alloc] initWithColorsAndLocations:
                        rgb (120, 122, 126), 0.0, rgb (236, 238, 240), 0.35, rgb (168, 170, 174), 0.7, rgb (80, 82, 86), 1.0, nil] autorelease];
    [g drawInRect: NSMakeRect (0, y - 4.0, w, 8.0) angle: 90.0];
}

// Knob scale: a dot at every marking, the figure outside it
- (void) drawScale: (const Scale&) s at: (NSPoint) c radius: (CGFloat) r font: (NSFont*) font
{
    [ink() set];
    for (int k = 0; k < s.n; ++k)
    {
        const CGFloat a = knobAngle ((CGFloat) k / (s.n - 1));
        dot (polar (c.x, c.y, r + 7.0, a), 1.6);
        const NSPoint p = polar (c.x, c.y, r + 19.0 + (std::strlen (s.marks[k]) > 2 ? 4.0 : 0.0), a);
        drawText (s.marks[k], font, ink(), p.x, p.y);
    }
}

// 0 .. 100 knobs (and DRY / WET): figures at the ends, a tick at the top
- (void) drawEndsAt: (NSPoint) c left: (const char*) l right: (const char*) rgt
{
    [ink() set];
    for (int k = 0; k <= 10; ++k)
        dot (polar (c.x, c.y, kKnobR + 7.0, knobAngle (k / 10.0)), k % 5 == 0 ? 1.7 : 1.0);
    const NSPoint pl = polar (c.x, c.y, kKnobR + 18.0, knobAngle (0.0));
    const NSPoint pr = polar (c.x, c.y, kKnobR + 18.0, knobAngle (1.0));
    drawText (l, boldFont (10.5), ink(), pl.x - 8.0, pl.y + 2.0);
    drawText (rgt, boldFont (10.5), ink(), pr.x + 8.0, pr.y + 2.0);
}

// Faces, strip and everything printed on them, drawn once
- (NSImage*) backdropImage
{
    if (backdrop) return backdrop;
    const CGFloat w = [self bounds].size.width;
    const CGFloat h = [self bounds].size.height;
    backdrop = [[NSImage alloc] initWithSize: NSMakeSize (w, h)];
    [backdrop lockFocusFlipped: YES];

    [self drawFace: NSMakeRect (0, 0, w, kTopH) seed: 165u];
    [self drawFace: NSMakeRect (0, kTopH, w, kSideBottom - kTopH) seed: 1650u];
    [self drawRailAt: 2.0];
    [self drawRailAt: kTopH];
    [self drawRailAt: kSideBottom - 2.0];

    NSColor* white = ink();

    // ---- The 165A
    tblogo::drawTBLogo (kLogoBox, ink());                     // "electronic" in white on the black face
    drawText ("165 COMP", boldFont (21.0), white, NSMidX (kLogoBox), 100, 1.0);
    drawText ("BELOW", boldFont (9.5), white, kKneeLed[0].x, 28, 0.3);
    drawText ("ABOVE", boldFont (9.5), white, kKneeLed[2].x, 28, 0.3);
    drawText ("OVER EASY COMPRESSOR / LIMITER", lightFont (15.0), white, 492, 30, 1.5);
    drawText ("AUTO", boldFont (9.5), white, kAutoLed.x, 72, 0.3);
    drawText ("ATTACK/RELEASE", boldFont (9.5), white, kAutoLed.x, 86, 0.3);
    drawText ("PEAKSTOP", boldFont (9.5), white, kPeakLed.x, 82, 0.3);

    for (int i = 0; i < kNumCtls; ++i)
    {
        const Ctl& c = kCtls[i];
        const NSPoint p = NSMakePoint (c.cx, c.cy);
        switch (c.param)
        {
            case kThreshold: [self drawScale: kThrScale at: p radius: c.r font: boldFont (11.0)]; break;
            case kRatio:     [self drawScale: kRatioScale at: p radius: c.r font: boldFont (13.0)]; break;
            case kAttack:    [self drawScale: kAtkScale at: p radius: c.r font: boldFont (11.0)];
                             drawText ("dB/MSEC", boldFont (9.0), white, c.cx, 190, 0.3); break;
            case kRelease:   [self drawScale: kRelScale at: p radius: c.r font: boldFont (11.0)];
                             drawText ("dB/SEC", boldFont (9.0), white, c.cx, 190, 0.3); break;
            case kStopLevel: [self drawScale: kStopScale at: p radius: c.r font: boldFont (11.0)]; break;
            case kOutput:    [self drawScale: kOutScale at: p radius: c.r font: boldFont (11.0)]; break;
            case kScLow: case kScMid: case kScHigh: [self drawEndsAt: p left: "0" right: "100"]; break;
            case kMix:       [self drawEndsAt: p left: "DRY" right: "WET"]; break;
            default: break;
        }
    }
    // Titles under the knobs
    drawText ("THRESHOLD", boldFont (11.0), white, 201, 212, 0.8);
    drawText ("COMPRESSION", boldFont (11.0), white, 352, 212, 0.8);
    drawText ("ATTACK", boldFont (11.0), white, 492, 212, 0.8);
    drawText ("AUTO", boldFont (11.0), white, 567, 212, 0.8);
    drawText ("RELEASE", boldFont (11.0), white, 642, 212, 0.8);
    drawText ("STOP LEVEL", boldFont (11.0), white, 800, 136, 0.8);
    drawText ("OUTPUT GAIN", boldFont (11.0), white, 930, 136, 0.8);
    // METER bracket
    [white set];
    line (735, 166, 865, 166, 1.2);
    line (735, 166, 735, 172, 1.2);
    line (865, 166, 865, 172, 1.2);
    {
        const NSSize sz = textSize ("METER", boldFont (10.5), 0.8);
        [rgb (24, 24, 26) set];
        NSRectFill (NSMakeRect (800 - sz.width * 0.5 - 5, 160, sz.width + 10, 12));
        drawText ("METER", boldFont (10.5), white, 800, 165, 0.8);
    }
    drawText ("INPUT", boldFont (10.0), white, 745, 214, 0.5);
    drawText ("OUTPUT", boldFont (10.0), white, 800, 214, 0.5);
    drawText ("GAIN", boldFont (10.0), white, 855, 214, 0.5);
    drawText ("CHANGE", boldFont (10.0), white, 855, 226, 0.5);
    drawText ("SYSTEM", boldFont (10.0), white, 930, 214, 0.5);
    drawText ("BYPASS", boldFont (10.0), white, 930, 226, 0.5);

    // The meter's bezel
    {
        const NSRect bz = NSInsetRect (kMeterRect, -8.0, -8.0);
        NSGradient* bg = [[[NSGradient alloc] initWithStartingColor: rgb (70, 70, 72) endingColor: rgb (8, 8, 8)] autorelease];
        [bg drawInRect: bz angle: 90.0];
        [rgb (0, 0, 0) set];
        NSFrameRectWithWidth (bz, 1.0);
    }
    [self drawScrewAt: NSMakePoint (1109, 206) radius: 6.0];

    // ---- The sidechain unit
    {
        const CGFloat by = 254.0;
        [white set];
        line (44, by, 140, by, 1.2); line (44, by, 44, by + 6, 1.2); line (140, by, 140, by + 6, 1.2);
        line (694, by, 838, by, 1.2); line (694, by, 694, by + 6, 1.2); line (838, by, 838, by + 6, 1.2);
        const char* const t[2] = { "SIDECHAIN", "MODE" };
        const CGFloat tx[2] = { 92, 766 };
        for (int k = 0; k < 2; ++k)
        {
            const NSSize sz = textSize (t[k], boldFont (10.5), 0.8);
            [rgb (28, 28, 30) set];
            NSRectFill (NSMakeRect (tx[k] - sz.width * 0.5 - 5, by - 6, sz.width + 10, 12));
            drawText (t[k], boldFont (10.5), white, tx[k], by - 1, 0.8);
        }
    }
    drawText ("OFF", boldFont (10.0), white, 62, 312, 0.5);
    drawText ("INTERNAL", boldFont (10.0), white, 122, 312, 0.5);
    drawText ("LOW", boldFont (11.0), white, 300, 330, 0.8);
    drawText ("MID", boldFont (11.0), white, 450, 330, 0.8);
    drawText ("HIGH", boldFont (11.0), white, 600, 330, 0.8);
    drawText ("MONO", boldFont (10.0), white, 712, 312, 0.5);
    drawText ("STEREO", boldFont (10.0), white, 766, 312, 0.5);
    drawText ("DUAL", boldFont (10.0), white, 820, 312, 0.5);
    drawText ("MONO", boldFont (10.0), white, 820, 324, 0.5);
    drawText ("SIDECHAIN PROCESSING UNIT", lightFont (12.5), white, 1110, 300, 1.2);

    // ---- Plugin strip: brushed silver, black lettering
    const NSRect strip = NSMakeRect (0, kSideBottom, w, h - kSideBottom);
    NSGradient* sg = [[[NSGradient alloc] initWithColorsAndLocations:
                         rgb (214, 215, 217), 0.0, rgb (188, 190, 193), 0.6, rgb (164, 166, 170), 1.0, nil] autorelease];
    [sg drawInRect: strip angle: 90.0];
    unsigned seed = 165165u;
    for (int k = 0; k < 500; ++k)
    {
        seed = seed * 1664525u + 1013904223u; const CGFloat y = kSideBottom + (seed >> 8) / 16777216.0 * (h - kSideBottom);
        seed = seed * 1664525u + 1013904223u; const CGFloat x = (seed >> 8) / 16777216.0 * w;
        seed = seed * 1664525u + 1013904223u; const double q = (seed >> 8) / 16777216.0;
        [[NSColor colorWithCalibratedWhite: q < 0.5 ? 1.0 : 0.0 alpha: 0.05] set];
        NSRectFillUsingOperation (NSMakeRect (x, y, 30.0 + 160.0 * q, 0.7), NSCompositeSourceOver);
    }
    [rgb (40, 40, 42) set];
    NSFrameRectWithWidth (strip, 1.0);
    drawText ("PRESETS", boldFont (12.0), stripInk(), (NSMinX (kSaveRect) + NSMaxX (slotRect (kNumPresetSlots - 1))) * 0.5, kStripLabelY, 0.8);

    [backdrop unlockFocus];
    return backdrop;
}

- (void) drawBackground
{
    const NSRect b = [self bounds];
    [[self backdropImage] drawInRect: b fromRect: NSZeroRect
                           operation: NSCompositeSourceOver fraction: 1.0 respectFlipped: YES hints: nil];
}

// Chrome knob over a grey knurled skirt, red pointer line
- (void) drawKnobAt: (NSPoint) c radius: (CGFloat) r angle: (CGFloat) a
{
    NSBezierPath* skirt = [NSBezierPath bezierPath];
    const int ridges = r > 30.0 ? 48 : 30;
    for (int k = 0; k <= ridges * 4; ++k)
    {
        const CGFloat t = (CGFloat) (2.0 * M_PI * k / (ridges * 4));
        const CGFloat rr = r * (1.0 - 0.035 * (0.5 - 0.5 * std::cos (ridges * t)));
        const NSPoint p = polar (c.x, c.y, rr, t + a);
        if (k == 0) [skirt moveToPoint: p]; else [skirt lineToPoint: p];
    }
    [skirt closePath];
    [NSGraphicsContext saveGraphicsState];
    NSShadow* sh = [[[NSShadow alloc] init] autorelease];
    [sh setShadowOffset: NSMakeSize (2.0, -4.0)];
    [sh setShadowBlurRadius: 6.0];
    [sh setShadowColor: [NSColor colorWithCalibratedWhite: 0.0 alpha: 0.9]];
    [sh set];
    [rgb (60, 60, 62) set];
    [skirt fill];
    [NSGraphicsContext restoreGraphicsState];
    NSGradient* sk = [[[NSGradient alloc] initWithColorsAndLocations:
                         rgb (176, 178, 182), 0.0, rgb (110, 112, 116), 0.5, rgb (52, 54, 56), 1.0, nil] autorelease];
    [sk drawInBezierPath: skirt relativeCenterPosition: NSMakePoint (-0.4, 0.5)];
    for (int k = 0; k < ridges; ++k)
    {
        const CGFloat t = (CGFloat) (2.0 * M_PI * k / ridges) + a;
        const double lit = 0.5 + 0.5 * std::cos (t + M_PI * 0.25);
        [[NSColor colorWithCalibratedWhite: 0.3 + 0.4 * lit alpha: 0.6] set];
        line (polar (c.x, c.y, r * 0.84, t).x, polar (c.x, c.y, r * 0.84, t).y,
              polar (c.x, c.y, r * 0.97, t).x, polar (c.x, c.y, r * 0.97, t).y, 0.8);
    }

    const CGFloat rc = r * 0.76;
    NSBezierPath* cap = [NSBezierPath bezierPathWithOvalInRect: NSMakeRect (c.x - rc, c.y - rc, 2 * rc, 2 * rc)];
    NSGradient* cg = [[[NSGradient alloc] initWithColorsAndLocations: rgb (255, 255, 255), 0.0, rgb (214, 216, 220), 0.35,
                                                                      rgb (150, 152, 156), 0.8, rgb (96, 98, 102), 1.0, nil] autorelease];
    [cg drawInBezierPath: cap relativeCenterPosition: NSMakePoint (-0.35, 0.45)];
    // turned rings on the cap
    [[NSColor colorWithCalibratedWhite: 0.0 alpha: 0.10] set];
    for (int k = 1; k <= 3; ++k)
    {
        const CGFloat ri = rc * (0.3 + 0.2 * k);
        NSBezierPath* ring = [NSBezierPath bezierPathWithOvalInRect: NSMakeRect (c.x - ri, c.y - ri, 2 * ri, 2 * ri)];
        [ring setLineWidth: 0.6];
        [ring stroke];
    }
    [[NSColor colorWithCalibratedWhite: 0.0 alpha: 0.6] set];
    [cap setLineWidth: 0.8];
    [cap stroke];

    // red pointer
    [rgb (214, 28, 22) set];
    line (polar (c.x, c.y, rc * 0.2, a).x, polar (c.x, c.y, rc * 0.2, a).y,
          polar (c.x, c.y, r * 0.95, a).x, polar (c.x, c.y, r * 0.95, a).y, r > 30.0 ? 3.4 : 2.6);
}

// Round chrome push button: glows amber when it is in
- (void) drawButtonAt: (NSPoint) c in: (bool) in
{
    const CGFloat r = kBtnR;
    // the bezel ring
    NSBezierPath* bez = [NSBezierPath bezierPathWithOvalInRect: NSMakeRect (c.x - r - 3, c.y - r - 3, 2 * r + 6, 2 * r + 6)];
    NSGradient* bg = [[[NSGradient alloc] initWithStartingColor: rgb (8, 8, 8) endingColor: rgb (70, 70, 72)] autorelease];
    [bg drawInBezierPath: bez angle: 90.0];
    if (in)
    {
        NSGradient* halo = [[[NSGradient alloc] initWithColorsAndLocations:
                               [NSColor colorWithCalibratedRed: 1.0 green: 0.7 blue: 0.2 alpha: 0.75], 0.0,
                               [NSColor colorWithCalibratedRed: 1.0 green: 0.6 blue: 0.1 alpha: 0.0], 1.0, nil] autorelease];
        [halo drawInBezierPath: [NSBezierPath bezierPathWithOvalInRect: NSMakeRect (c.x - r - 11, c.y - r - 11, 2 * r + 22, 2 * r + 22)]
              relativeCenterPosition: NSMakePoint (0.0, 0.0)];
    }
    const CGFloat sink = in ? 1.0 : 0.0;
    NSBezierPath* cap = [NSBezierPath bezierPathWithOvalInRect: NSMakeRect (c.x - r + sink, c.y - r + sink, 2 * (r - sink), 2 * (r - sink))];
    NSGradient* cg = in
        ? [[[NSGradient alloc] initWithColorsAndLocations: rgb (255, 246, 214), 0.0, rgb (255, 206, 110), 0.5, rgb (232, 150, 40), 1.0, nil] autorelease]
        : [[[NSGradient alloc] initWithColorsAndLocations: rgb (250, 250, 250), 0.0, rgb (196, 198, 202), 0.45, rgb (110, 112, 116), 1.0, nil] autorelease];
    [cg drawInBezierPath: cap relativeCenterPosition: NSMakePoint (-0.3, 0.45)];
    [[NSColor colorWithCalibratedWhite: 0.0 alpha: 0.7] set];
    [cap setLineWidth: 0.8];
    [cap stroke];
}

// Indicator LED: colour 0 green, 1 amber, 2 red, 3 yellow
- (void) drawLedAt: (NSPoint) c colour: (int) colour lit: (bool) lit
{
    static const int cols[4][3] = { { 60, 230, 80 }, { 255, 170, 30 }, { 255, 40, 30 }, { 255, 220, 40 } };
    const int* k = cols[colour];
    const CGFloat r = 5.0;
    if (lit)
    {
        NSGradient* halo = [[[NSGradient alloc] initWithColorsAndLocations:
                               [NSColor colorWithCalibratedRed: k[0] / 255.0 green: k[1] / 255.0 blue: k[2] / 255.0 alpha: 0.7], 0.0,
                               [NSColor colorWithCalibratedRed: k[0] / 255.0 green: k[1] / 255.0 blue: k[2] / 255.0 alpha: 0.0], 1.0, nil] autorelease];
        [halo drawInBezierPath: [NSBezierPath bezierPathWithOvalInRect: NSMakeRect (c.x - 13, c.y - 13, 26, 26)]
              relativeCenterPosition: NSMakePoint (0.0, 0.0)];
    }
    [rgb (6, 6, 6) set];
    dot (c, r + 1.5);
    NSBezierPath* lens = [NSBezierPath bezierPathWithOvalInRect: NSMakeRect (c.x - r, c.y - r, 2 * r, 2 * r)];
    NSGradient* lg = lit
        ? [[[NSGradient alloc] initWithStartingColor: rgb (255, 255, 230) endingColor: rgb (k[0], k[1], k[2])] autorelease]
        : [[[NSGradient alloc] initWithStartingColor: rgb (k[0] / 3 + 20, k[1] / 3 + 20, k[2] / 3 + 20) endingColor: rgb (k[0] / 6, k[1] / 6, k[2] / 6)] autorelease];
    [lg drawInBezierPath: lens relativeCenterPosition: NSMakePoint (-0.3, 0.4)];
}

// Red push key (SAVE): 1 unlit, 2 lit
- (void) drawRedKey: (NSRect) r state: (int) state
{
    NSBezierPath* bp = [NSBezierPath bezierPathWithRoundedRect: r xRadius: 2.0 yRadius: 2.0];
    if (state == 2)
    {
        [NSGraphicsContext saveGraphicsState];
        NSShadow* glow = [[[NSShadow alloc] init] autorelease];
        [glow setShadowOffset: NSMakeSize (0.0, 0.0)];
        [glow setShadowBlurRadius: 9.0];
        [glow setShadowColor: [NSColor colorWithCalibratedRed: 1.0 green: 0.1 blue: 0.05 alpha: 1.0]];
        [glow set];
        [rgb (255, 40, 24) set];
        [bp fill];
        [bp fill];
        [NSGraphicsContext restoreGraphicsState];
        NSGradient* g = [[[NSGradient alloc] initWithColorsAndLocations:
                            rgb (255, 150, 128), 0.0, rgb (240, 60, 40), 0.5, rgb (232, 34, 22), 1.0, nil] autorelease];
        [g drawInBezierPath: bp relativeCenterPosition: NSMakePoint (0.0, 0.0)];
    }
    else
    {
        NSGradient* g = [[[NSGradient alloc] initWithStartingColor: rgb (128, 24, 20) endingColor: rgb (66, 8, 6)] autorelease];
        [g drawInBezierPath: bp angle: -90.0];
    }
    [rgb (20, 12, 12) set];
    [bp setLineWidth: 1.0];
    [bp stroke];
}

// Preset slot: 0 empty (silver), 1 saved (charcoal), 2 in use (orange)
- (void) drawSlot: (NSRect) r state: (int) state
{
    NSBezierPath* bp = [NSBezierPath bezierPathWithRoundedRect: r xRadius: 2.0 yRadius: 2.0];
    if (state == 2)
    {
        [NSGraphicsContext saveGraphicsState];
        NSShadow* glow = [[[NSShadow alloc] init] autorelease];
        [glow setShadowOffset: NSMakeSize (0.0, 0.0)];
        [glow setShadowBlurRadius: 9.0];
        [glow setShadowColor: rgb (255, 150, 40)];
        [glow set];
        [rgb (255, 150, 40) set];
        [bp fill];
        [NSGraphicsContext restoreGraphicsState];
        NSGradient* g = [[[NSGradient alloc] initWithStartingColor: rgb (255, 196, 110) endingColor: rgb (240, 130, 24)] autorelease];
        [g drawInBezierPath: bp relativeCenterPosition: NSMakePoint (0.0, 0.0)];
    }
    else
    {
        NSGradient* g = state == 1
            ? [[[NSGradient alloc] initWithStartingColor: rgb (84, 86, 90) endingColor: rgb (40, 42, 44)] autorelease]
            : [[[NSGradient alloc] initWithStartingColor: rgb (238, 239, 241) endingColor: rgb (196, 198, 202)] autorelease];
        [g drawInBezierPath: bp angle: -90.0];
    }
    [rgb (40, 40, 42) set];
    [bp setLineWidth: 1.0];
    [bp stroke];
}

- (void) drawMeter
{
    const NSRect r = kMeterRect;
    NSGradient* face = [[[NSGradient alloc] initWithColorsAndLocations: rgb (250, 246, 232), 0.0, rgb (232, 226, 206), 0.7, rgb (206, 198, 174), 1.0, nil] autorelease];
    [face drawInBezierPath: [NSBezierPath bezierPathWithRect: r] relativeCenterPosition: NSMakePoint (0.0, 0.6)];

    const NSPoint pivot = NSMakePoint (NSMidX (r), NSMaxY (r) + 36.0);
    const CGFloat arcR = 128.0;
    NSColor* blk = rgb (24, 22, 20);
    NSColor* red = rgb (200, 30, 24);
    {
        NSBezierPath* arc = [NSBezierPath bezierPath];
        NSBezierPath* redArc = [NSBezierPath bezierPath];
        const CGFloat a0 = vuAngleDeg (-20.0), a1 = vuAngleDeg (0.0), a2 = vuAngleDeg (10.0);
        for (int k = 0; k <= 60; ++k)
        {
            const CGFloat a = (CGFloat) ((a0 + (a1 - a0) * k / 60.0) * M_PI / 180.0);
            const NSPoint q = polar (pivot.x, pivot.y, arcR, a);
            if (k == 0) [arc moveToPoint: q]; else [arc lineToPoint: q];
        }
        for (int k = 0; k <= 30; ++k)
        {
            const CGFloat a = (CGFloat) ((a1 + (a2 - a1) * k / 30.0) * M_PI / 180.0);
            const NSPoint q = polar (pivot.x, pivot.y, arcR + 2.0, a);
            if (k == 0) [redArc moveToPoint: q]; else [redArc lineToPoint: q];
        }
        [blk set];
        [arc setLineWidth: 1.4];
        [arc stroke];
        [red set];
        [redArc setLineWidth: 4.0];
        [redArc stroke];
    }
    for (int db = -20; db <= 10; ++db)
    {
        const CGFloat a = (CGFloat) (vuAngleDeg (db) * M_PI / 180.0);
        const bool major = db % 5 == 0;
        [(db > 0 ? red : blk) set];
        line (polar (pivot.x, pivot.y, arcR, a).x, polar (pivot.x, pivot.y, arcR, a).y,
              polar (pivot.x, pivot.y, arcR + (major ? 8.0 : 4.0), a).x, polar (pivot.x, pivot.y, arcR + (major ? 8.0 : 4.0), a).y, major ? 1.4 : 0.8);
        if (! major) continue;
        char s[8];
        if (db > 0) std::snprintf (s, sizeof (s), "+%d", db);
        else std::snprintf (s, sizeof (s), "%d", db < 0 ? -db : 0);
        const NSPoint p = polar (pivot.x, pivot.y, arcR + 17.0, a);
        drawText (s, boldFont (10.0), db > 0 ? red : blk, p.x, p.y);
    }
    drawText ("DECIBELS", boldFont (9.5), blk, NSMidX (r), NSMinY (r) + 62.0, 1.0);
    const int m = stepIndex (shown[kMeterSel], kMeterCount);
    drawText (m == kMeterGain ? "GAIN CHANGE" : (m == kMeterIn ? "INPUT" : "OUTPUT"), plainFont (8.5), blk, NSMidX (r), NSMinY (r) + 76.0, 0.6);

    // needle
    [NSGraphicsContext saveGraphicsState];
    NSRectClip (NSInsetRect (r, 1.0, 1.0));
    const CGFloat na = (CGFloat) (vuAngleDeg (needle) * M_PI / 180.0);
    [NSGraphicsContext saveGraphicsState];
    NSShadow* sh = [[[NSShadow alloc] init] autorelease];
    [sh setShadowOffset: NSMakeSize (2.0, -2.0)];
    [sh setShadowBlurRadius: 2.0];
    [sh setShadowColor: [NSColor colorWithCalibratedWhite: 0.0 alpha: 0.35]];
    [sh set];
    [rgb (16, 14, 12) set];
    line (pivot.x, pivot.y, polar (pivot.x, pivot.y, arcR + 6.0, na).x, polar (pivot.x, pivot.y, arcR + 6.0, na).y, 1.5);
    [NSGraphicsContext restoreGraphicsState];
    NSGradient* cover = [[[NSGradient alloc] initWithStartingColor: rgb (40, 36, 32) endingColor: rgb (14, 12, 10)] autorelease];
    [cover drawInRect: NSMakeRect (NSMinX (r), NSMaxY (r) - 14.0, r.size.width, 14.0) angle: 90.0];
    [NSGraphicsContext restoreGraphicsState];

    [[NSColor colorWithCalibratedWhite: 1.0 alpha: 0.10] set];
    NSRectFillUsingOperation (NSMakeRect (NSMinX (r), NSMinY (r), r.size.width, r.size.height * 0.35), NSCompositeSourceOver);
    [rgb (0, 0, 0) set];
    NSFrameRectWithWidth (r, 1.0);
}

- (void) readoutText: (char*) text size: (size_t) size
{
    char disp[16] = { 0 };
    host->getParamDisplay (readoutParam, disp);
    const float v = shown[readoutParam];
    const bool manual = ! isOn (shown[kAuto]);
    const bool scIn = isOn (shown[kScIn]);
    switch (readoutParam)
    {
        case kThreshold: std::snprintf (text, size, "THRESHOLD   %s dB", disp); break;
        case kRatio:
            if (Comp165::ratioOf (v) > 1e6) std::snprintf (text, size, "COMPRESSION   INFINITY : 1");
            else std::snprintf (text, size, "COMPRESSION   %s", disp);
            break;
        case kAttack:  std::snprintf (text, size, "ATTACK   %s dB/MSEC%s", disp, manual ? "" : "   (AUTO IS IN)"); break;
        case kRelease: std::snprintf (text, size, "RELEASE   %s dB/SEC%s", disp, manual ? "" : "   (AUTO IS IN)"); break;
        case kAuto:    std::snprintf (text, size, "%s", manual ? "MANUAL ATTACK / RELEASE" : "AUTO ATTACK / RELEASE"); break;
        case kStopLevel:
            if (Comp165::peakStopOff (v)) std::snprintf (text, size, "STOP LEVEL   +24   PEAKSTOP OUT");
            else std::snprintf (text, size, "STOP LEVEL   %s dBm", disp);
            break;
        case kOutput:  std::snprintf (text, size, "OUTPUT GAIN   %s dB", disp); break;
        case kMeterSel:
        {
            static const char* const names[kMeterCount] = { "INPUT   (0 = +4 dBu)", "OUTPUT   (0 = +4 dBu)", "GAIN CHANGE" };
            std::snprintf (text, size, "METER   %s", names[stepIndex (v, kMeterCount)]);
            break;
        }
        case kScIn:    std::snprintf (text, size, "%s", scIn ? "SIDECHAIN INTERNAL   LOW / MID / HIGH IN" : "SIDECHAIN OFF   PLAIN DETECTOR"); break;
        case kScLow: case kScMid: case kScHigh:
        {
            const char* band = readoutParam == kScLow ? "LOW" : (readoutParam == kScMid ? "MID" : "HIGH");
            std::snprintf (text, size, "SIDECHAIN %s   %s%s", band, disp, scIn ? "" : "   (SIDECHAIN OFF)");
            break;
        }
        case kMix:     std::snprintf (text, size, "DRY / WET   %s%% WET", disp); break;
        case kModeSel:
        {
            static const char* const names[kModeCount] = { "MODE   MONO", "MODE   STEREO (COUPLED)", "MODE   DUAL MONO" };
            std::snprintf (text, size, "%s", names[stepIndex (v, kModeCount)]);
            break;
        }
        case kBypass:  std::snprintf (text, size, "%s", isOn (v) ? "SYSTEM BYPASS" : "COMPRESSOR IN"); break;
        default: text[0] = 0; break;
    }
}

- (void) drawReadout
{
    const NSRect box = kReadoutRect;
    NSBezierPath* p = [NSBezierPath bezierPathWithRect: box];
    NSGradient* glow = [[[NSGradient alloc] initWithStartingColor: rgb (214, 255, 120)
                                                      endingColor: rgb (176, 236, 62)] autorelease];
    [glow drawInBezierPath: p relativeCenterPosition: NSMakePoint (0.0, 0.0)];
    [rgb (50, 54, 40) set];
    [p setLineWidth: 1.0];
    [p stroke];

    char text[128] = { 0 };
    if (status[0]) std::snprintf (text, sizeof (text), "%s", status);
    else if (readoutParam >= 0 && host) [self readoutText: text size: sizeof (text)];
    else std::snprintf (text, sizeof (text), "TB 165 COMP");

    CGFloat size = 18.0;
    while (size > 9.0 && textSize (text, boldFont (size)).width > box.size.width - 12.0) size -= 0.5;
    drawText (text, boldFont (size), [NSColor blackColor], NSMidX (box), NSMidY (box));
}

- (void) drawPresets
{
    [self drawRedKey: kSaveRect state: saveMode ? 2 : 1];
    drawText ("SAVE", boldFont (14.5), saveMode ? rgb (60, 10, 6) : [NSColor whiteColor], NSMidX (kSaveRect), NSMidY (kSaveRect));
    for (int k = 0; k < kNumPresetSlots; ++k)
    {
        const NSRect r = slotRect (k);
        const int state = (k == activePreset) ? 2 : (presetUsed[k] ? 1 : 0);
        [self drawSlot: r state: state];
        NSColor* text = state == 1 ? [NSColor whiteColor] : rgb (24, 24, 26);
        char num[4];
        std::snprintf (num, sizeof (num), "%d", k + 1);
        drawText (num, boldFont (16.0), text, NSMidX (r), NSMidY (r));
    }
}

- (bool) buttonIn: (const Ctl&) c
{
    switch (c.param)
    {
        case kMeterSel: return stepIndex (shown[kMeterSel], kMeterCount) == c.which;
        case kModeSel:  return stepIndex (shown[kModeSel], kModeCount) == c.which;
        case kScIn:     return (isOn (shown[kScIn]) ? 1 : 0) == c.which;
        default:        return isOn (shown[c.param]);
    }
}

- (void) drawRect: (NSRect) dirty
{
    (void) dirty;
    [self drawBackground];

    const int knee = (int) (meter[kMeterKnee] + 0.5f);
    const bool bypassed = isOn (shown[kBypass]);
    for (int k = 0; k < 3; ++k) [self drawLedAt: kKneeLed[k] colour: k lit: ! bypassed && knee == k];
    [self drawLedAt: kAutoLed colour: 3 lit: isOn (shown[kAuto])];
    [self drawLedAt: kPeakLed colour: 2 lit: ! bypassed && meter[kMeterPeak] > 0.5f];

    for (int i = 0; i < kNumCtls; ++i)
    {
        const Ctl& c = kCtls[i];
        const NSPoint p = NSMakePoint (c.cx, c.cy);
        switch (c.type)
        {
            case kCtlKnob: case kCtlBigKnob: [self drawKnobAt: p radius: c.r angle: knobAngle (shown[c.param])]; break;
            case kCtlButton: case kCtlToggle: [self drawButtonAt: p in: [self buttonIn: c]]; break;
            default: break;
        }
    }
    [self drawMeter];
    [self drawPresets];
    [self drawReadout];
}

//------------------------------------------------------------------------------
// Mouse

- (int) ctlAtPoint: (NSPoint) p
{
    for (int i = 0; i < kNumCtls; ++i)
    {
        const Ctl& c = kCtls[i];
        const CGFloat dx = p.x - c.cx, dy = p.y - c.cy;
        const CGFloat reach = (c.type == kCtlButton || c.type == kCtlToggle) ? c.r + 5.0 : c.r + 8.0;
        if (dx * dx + dy * dy < reach * reach) return i;
    }
    return -1;
}

- (void) setParam: (int) param value: (float) v
{
    if (! host) return;
    if (v < 0.0f) v = 0.0f;
    if (v > 1.0f) v = 1.0f;
    host->guiSetParam (param, v);
    shown[param] = host->getParam (param);
    readoutParam = param;
    [self setNeedsDisplay: YES];
}

- (void) clickParam: (int) param value: (float) v
{
    host->guiBeginEdit (param);
    [self setParam: param value: v];
    host->guiEndEdit (param);
}

//------------------------------------------------------------------------------
// Preset names: after a save, or a click on the readout while a preset is in
// use, the readout becomes a text box. Return keeps the name, Esc leaves the
// old one, a click elsewhere keeps what was typed.

- (void) showPreset: (int) slot verb: (const char*) verb
{
    char name[kMaxPresetName + 8] = { 0 };
    if (host) host->presetName (slot, name, (int) sizeof (name));
    if (name[0]) std::snprintf (status, sizeof (status), "%d   %s", slot + 1, name);
    else         std::snprintf (status, sizeof (status), "PRESET %d %s", slot + 1, verb);
    [self setNeedsDisplay: YES];
}

- (void) dropRetired
{
    if (! retiredField) return;
    [retiredField setDelegate: nil];
    [retiredField setTarget: nil];
    [retiredField removeFromSuperview];
    [retiredField release];
    retiredField = nil;
    if (! nameField && [self window]) [[self window] makeFirstResponder: self];
    [self setNeedsDisplay: YES];
}

- (void) startNaming: (int) slot
{
    if (! host || slot < 0) return;
    if (nameField) [self finishNaming: YES];
    namingSlot = slot;
    char name[kMaxPresetName + 8] = { 0 };
    host->presetName (slot, name, (int) sizeof (name));

    nameField = [[NSTextField alloc] initWithFrame: NSInsetRect (kReadoutRect, 5.0, 9.0)];
    [nameField setBezeled: NO];
    [nameField setBordered: NO];
    [nameField setDrawsBackground: YES];
    [nameField setBackgroundColor: rgb (200, 248, 100)];
    [nameField setTextColor: [NSColor blackColor]];
    [nameField setFont: boldFont (14.0)];
    [nameField setAlignment: NSCenterTextAlignment];
    [nameField setFocusRingType: NSFocusRingTypeNone];
    [nameField setStringValue: [NSString stringWithUTF8String: name]];
    char hint[64];
    std::snprintf (hint, sizeof (hint), "NAME PRESET %d, THEN RETURN", slot + 1);
    [[nameField cell] setPlaceholderString: [NSString stringWithUTF8String: hint]];
    [[nameField cell] setScrollable: YES];
    [nameField setTarget: self];
    [nameField setAction: @selector (nameEntered:)];
    [nameField setDelegate: self];
    [self addSubview: nameField];
    status[0] = 0;
    readoutParam = -1;
    [[self window] makeFirstResponder: nameField];
    [self setNeedsDisplay: YES];
}

- (void) finishNaming: (BOOL) keep
{
    const int slot = namingSlot;
    if (slot < 0) return;
    namingSlot = -1;                       // only once (Return, then end of editing)
    if (keep && host && nameField)
    {
        const char* utf8 = [[nameField stringValue] UTF8String];
        host->renamePreset (slot, utf8 ? utf8 : "");
    }
    [self showPreset: slot verb: "SAVED"];
    [self dropRetired];
    retiredField = nameField;
    nameField = nil;
    [retiredField setDelegate: nil];
    [retiredField setTarget: nil];
    [self performSelector: @selector (dropRetired) withObject: nil afterDelay: 0.0];
}

- (void) nameEntered: (id) sender
{
    (void) sender;
    [self finishNaming: YES];
}

- (void) controlTextDidEndEditing: (NSNotification*) n
{
    (void) n;
    [self finishNaming: YES];
}

- (BOOL) control: (NSControl*) c textView: (NSTextView*) tv doCommandBySelector: (SEL) sel
{
    (void) c; (void) tv;
    if (sel == @selector (cancelOperation:)) { [self finishNaming: NO]; return YES; }
    return NO;
}

// SAVE button and preset slots. Returns YES if the click was handled here.
- (BOOL) presetClick: (NSPoint) p
{
    if (NSPointInRect (p, kSaveRect))
    {
        saveMode = ! saveMode;
        std::snprintf (status, sizeof (status), "%s", saveMode ? "SAVE: CLICK A SLOT" : "");
        [self setNeedsDisplay: YES];
        return YES;
    }
    for (int k = 0; k < kNumPresetSlots; ++k)
    {
        if (! NSPointInRect (p, slotRect (k))) continue;
        if (saveMode)
        {
            const bool ok = host->savePreset (k);
            saveMode = false;
            host->refreshPresets();
            for (int j = 0; j < kNumPresetSlots; ++j) presetUsed[j] = host->presetExists (j);
            if (ok)
            {
                activePreset = k;
                std::snprintf (status, sizeof (status), "PRESET %d SAVED", k + 1);
                [self setNeedsDisplay: YES];
                [self startNaming: k];
                return YES;
            }
            std::snprintf (status, sizeof (status), "COULD NOT SAVE PRESET %d", k + 1);
        }
        else
        {
            host->refreshPresets();
            for (int j = 0; j < kNumPresetSlots; ++j) presetUsed[j] = host->presetExists (j);
            if (presetUsed[k] && host->loadPreset (k))
            {
                for (int j = 0; j < kNumParams; ++j) shown[j] = host->getParam (j);
                activePreset = k;
                [self showPreset: k verb: "LOADED"];
            }
            else
                std::snprintf (status, sizeof (status), "PRESET %d IS EMPTY", k + 1);
        }
        [self setNeedsDisplay: YES];
        return YES;
    }
    return NO;
}

- (void) mouseDown: (NSEvent*) e
{
    const NSPoint p = [self convertPoint: [e locationInWindow] fromView: nil];
    if (! host) return;
    if (nameField) [self finishNaming: YES];
    if (NSPointInRect (p, kReadoutRect) && activePreset >= 0)
    {
        [self startNaming: activePreset];
        return;
    }
    if ([self presetClick: p]) return;
    const int i = [self ctlAtPoint: p];
    if (i < 0) return;
    const Ctl& c = kCtls[i];
    shown[c.param] = host->getParam (c.param);   // the live value, even between timer ticks
    readoutParam = c.param;
    status[0] = 0;
    if (c.param != kMeterSel && c.param != kBypass)
        activePreset = -1;     // settings are being changed away from the preset

    switch (c.type)
    {
        case kCtlButton:
        {
            const int count = c.param == kMeterSel ? kMeterCount : (c.param == kModeSel ? kModeCount : 2);
            [self clickParam: c.param value: stepValue (c.which, count)];
            return;
        }
        case kCtlToggle:
            [self clickParam: c.param value: isOn (shown[c.param]) ? 0.0f : 1.0f];
            return;
        default: break;
    }

    host->guiBeginEdit (c.param);
    if ([e clickCount] == 2)
        [self setParam: c.param value: kDefaults[c.param]];   // double-click: back to default
    dragCtl = i;
    dragStartY = p.y;
    dragStartValue = shown[c.param];
    [self setNeedsDisplay: YES];
}

- (void) mouseDragged: (NSEvent*) e
{
    if (dragCtl < 0 || ! host) return;
    const Ctl& c = kCtls[dragCtl];
    const NSPoint p = [self convertPoint: [e locationInWindow] fromView: nil];
    const bool fine = ([e modifierFlags] & NSShiftKeyMask) != 0;
    const CGFloat perPixel = fine ? 1.0 / 1000.0 : 1.0 / 200.0;
    [self setParam: c.param value: (float) (dragStartValue + (dragStartY - p.y) * perPixel)];
}

- (void) mouseUp: (NSEvent*) e
{
    (void) e;
    if (dragCtl >= 0 && host) host->guiEndEdit (kCtls[dragCtl].param);
    dragCtl = -1;
}

- (void) scrollWheel: (NSEvent*) e
{
    const NSPoint p = [self convertPoint: [e locationInWindow] fromView: nil];
    const int i = [self ctlAtPoint: p];
    if (i < 0 || ! host) return;
    const Ctl& c = kCtls[i];
    if (c.type != kCtlKnob && c.type != kCtlBigKnob) return;
    const CGFloat d = [e deltaY];
    if (d == 0.0) return;
    status[0] = 0;
    activePreset = -1;
    [self clickParam: c.param value: (float) (shown[c.param] + d * 0.01)];
}

@end

//==============================================================================
namespace tb165
{

// Both calls use their own autorelease pool, so nothing of this plugin's is
// left waiting in the host's pool when the editor closes or the plugin unloads.
void* editorOpen (void* parentView, EditorHost* host)
{
    NSView* parent = (NSView*) parentView;
    if (! parent || ! host) return 0;
    NSAutoreleasePool* pool = [[NSAutoreleasePool alloc] init];
    TB165PanelView* v = [[TB165PanelView alloc]
                            initWithFrame: NSMakeRect (0, 0, kEditorWidth, kEditorHeight) host: host];
    if (v) [parent addSubview: v];
    [pool release];
    return (void*) v;    // retained until editorClose
}

void editorClose (void* handle)
{
    TB165PanelView* v = (TB165PanelView*) handle;
    if (! v) return;
    NSAutoreleasePool* pool = [[NSAutoreleasePool alloc] init];
    [v shutdown];
    [v removeFromSuperview];
    [v release];
    [pool release];
}

} // namespace tb165
