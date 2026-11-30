// Params.h
// Parameter table shared by the VST wrapper, the editor and the preset store.
//
// The 165A's front panel first, left to right (THRESHOLD, COMPRESSION, ATTACK,
// RELEASE, AUTO, STOP LEVEL, OUTPUT GAIN, METER), then the sidechain unit under it
// (SIDECHAIN OFF / INTERNAL, LOW, MID, HIGH, DRY / WET, MODE), then SYSTEM BYPASS
// (this plugin only, not the host's bypass; presets leave it alone). New parameters
// go on the end, so saved sessions and presets keep working.

#ifndef TB165_PARAMS_H
#define TB165_PARAMS_H

namespace tb165
{

enum Param
{
    kThreshold = 0, kRatio, kAttack, kRelease, kAuto, kStopLevel, kOutput, kMeterSel,
    kScIn, kScLow, kScMid, kScHigh, kMix, kModeSel,
    kBypass,
    kNumParams
};

enum Kind { kThrKind, kRatioKind, kAtkKind, kRelKind, kAutoKind, kStopKind, kOutKind, kMeterKind,
            kScKind, kBandKind, kMixKind, kModeKind, kBypassKind };

const char* const kParamNames[kNumParams] = {
    "Thresh", "Comp", "Attack", "Release", "Auto", "StopLvl", "Output", "Meter",
    "SC", "SC Low", "SC Mid", "SC High", "Mix", "Mode", "Bypass"
};

const int kParamKind[kNumParams] = {
    kThrKind, kRatioKind, kAtkKind, kRelKind, kAutoKind, kStopKind, kOutKind, kMeterKind,
    kScKind, kBandKind, kBandKind, kBandKind, kMixKind, kModeKind, kBypassKind
};

const float kDefaults[kNumParams] = {
    0.6f,           // THRESHOLD -10 dB
    0.5f,           // COMPRESSION 4:1
    0.5f,           // ATTACK 40 dB/ms
    0.5f,           // RELEASE 400 dB/s
    1.0f,           // AUTO in (the 165A's usual setting)
    1.0f,           // STOP LEVEL +24: PeakStop out
    0.5f,           // OUTPUT GAIN 0 dB
    1.0f,           // METER: GAIN CHANGE
    0.0f,           // SIDECHAIN OFF
    0.5f, 0.5f, 0.5f,   // LOW / MID / HIGH 50 (flat)
    1.0f,           // DRY / WET fully wet
    0.5f,           // MODE STEREO
    0.0f            // BYPASS off
};

// Stepped choices stored as 0..1
enum MeterMode { kMeterIn = 0, kMeterOut, kMeterGain, kNumMeterModes };

inline int stepIndex (float v, int count)
{
    const int r = (int) (v * (float) (count - 1) + 0.5f);
    return r < 0 ? 0 : (r > count - 1 ? count - 1 : r);
}
inline float stepValue (int i, int count) { return (float) i / (float) (count - 1); }

const int kMeterCount = 3, kModeCount = 3;

inline bool isOn (float v) { return v >= 0.5f; }

} // namespace tb165

#endif
