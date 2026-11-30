// Comp165.h
// dbx 165A Over Easy Compressor/Limiter, from the user's 165A schematic (Docs/), the
// 165/165A operating manual's specifications and the PeakStop memo, with the
// SKnote C165a's modern extras (a side-chain high-pass and a dry/wet MIX).
//
// The 165A is a feed-forward design: the signal goes straight through the VCA,
// and a separate true-RMS detector, fed from the input (the rear DETECTOR input is
// strapped to the signal input at the factory), works out how much to turn it down.
//
//   input amp OA3 (NE5534, balanced) -> dbx 202 VCA (R1 "202M") -> output amp OA12
//   (NE5534, OUTPUT GAIN pot R135 sets its gain, -20 .. +20 dB) -> PeakStop clamp
//   (the Q14-Q22 transistor array with the LM339 comparators: a soft, rounded,
//   instant clipper, -2 .. +24 dBm, +24 = out) -> output
//
//   Side chain: detector input -> RMS detectors BA1-BA3 (log of the mean square)
//   -> THRESHOLD (-40 .. +10 dB, set as the point of 6 dB gain reduction at
//   infinite compression) -> the Over Easy curve (a gentle, wide knee) -> RATIO
//   (1:1 .. infinity:1, a slope 1 - 1/ratio on the dB above threshold) -> the
//   control voltage into the VCA, in dB.
//
//   Timing: AUTO (S3 in): the RMS averaging alone, program dependent (15 ms for a
//   10 dB rise, 5 ms for 20 dB, 3 ms for 30 dB, release 120 dB/s). AUTO out: the
//   REV LOG ATTACK (400 .. 1 dB/ms) and RELEASE (4000 .. 10 dB/s) pots set the
//   rates (in dB per unit time, as marked) at which the detector's log output may
//   rise and fall, over a short RMS average.
//
// Plugin extras, laid out like the SKnote's sidechain processing unit: SIDECHAIN
// OFF / INTERNAL, and with INTERNAL in, LOW / MID / HIGH weight the detector's three
// bands (0 .. 100, 50 = flat; the bands are complementary, so all three at 50 is
// exactly the plain detector); DRY / WET (parallel compression; PeakStop stays the
// last thing on the output); MODE (MONO: both inputs summed into one unit; STEREO: the two
// detectors' powers summed, like the 165A's master / slave coupling, so both sides
// get the same gain; DUAL MONO: two independent units).
//
// Volts in and out, double precision, plain C++98, no allocation after construction.

#ifndef TB165_COMP165_H
#define TB165_COMP165_H

#include "Filters.h"
#include "Oversampler4x.h"

namespace tb165
{

enum Mode { kModeMono = 0, kModeStereo, kModeDual, kNumModes };
enum Knee { kKneeBelow = 0, kKneeOverEasy, kKneeAbove };

struct Channel
{
    Biquad scLow, scHigh;   // sidechain band split (detector path)
    FirstOrder inLp, outLp; // the op-amp stages' bandwidth
    FirstOrder dcBlock;     // output coupling
    double ms;              // detector mean square (volts squared)
    double lev;             // detector level (dB): AUTO the mean square's, manual slewed at the rates
    double grDb;            // gain reduction now (dB, >= 0)
    double over;            // detector level above threshold (dB), for the LEDs
    double inSq, outSq;     // VU-style RMS of the input and output (meter)
    double peakHold;        // PeakStop LED: seconds left lit
    Oversampler4x up, down;
    void reset();
};

class Comp165
{
public:
    Comp165();

    void prepare (double sampleRate);
    void reset();

    // Front panel (0..1 rotation), left to right
    void setThreshold (double v);       // -40 .. +10 dB
    void setRatio (double v);           // 1:1 .. infinity:1
    void setAttack (double v);          // 400 .. 1 dB/ms (clockwise slower)
    void setRelease (double v);         // 4000 .. 10 dB/s (clockwise slower)
    void setAuto (bool on);
    void setOutput (double v);          // -20 .. +20 dB
    void setPeakStop (double v);        // -2 .. +24 dBm (top = out)
    // Plugin strip
    void setSidechain (bool internal);  // OFF = the plain detector
    void setScLow (double v);           // 0 .. 1 (0.5 flat)
    void setScMid (double v);
    void setScHigh (double v);
    void setMix (double v);             // 0 dry .. 1 wet
    void setMode (int m);

    void process (const float* inL, const float* inR, float* outL, float* outR, int n);

    static int latencySamples() { return Oversampler4x::latencySamples(); }

    // Control laws (panel, wrapper, tests)
    static double thresholdDb (double v);
    static double ratioOf (double v);         // 1 .. 1e9 (infinity)
    static double slopeOf (double v);         // 1 - 1/ratio
    static double attackDbPerMs (double v);
    static double releaseDbPerS (double v);
    static double outputDb (double v);
    static double peakStopDbm (double v);
    static bool   peakStopOff (double v) { return v >= kPeakStopOffAt; }
    static double bandGain (double v) { return v <= 0.0 ? 0.0 : (v >= 1.0 ? 2.0 : 2.0 * v); }
    static double overEasyGr (double overDb, double slope);   // the gain computer, dB

    // Meters
    double grDb (int ch) const;
    double inDbu (int ch) const;
    double outDbu (int ch) const;
    int    knee (int ch) const;               // kKneeBelow / kKneeOverEasy / kKneeAbove
    bool   peakLit (int ch) const;

    static const double kVoltsPerUnit;        // 1.0 in the host = this many volts peak
    static const double kPeakStopOffAt;

private:
    inline double tickChannel (Channel& c, double x, double gr, double& det);
    inline double detect (double ms, double x2) const;
    void updateTiming();

    double fs, fs4;
    int mode;
    bool autoOn, scOn, peakOn;
    double gLowT, gMidT, gHighT, gLow, gMid, gHigh;

    double thrDb, slope;
    double atkRate, relRate;              // manual rates (dB/s)
    double outT, outG, mixT, mixG, smK;
    double kAutoA, kAutoR, kManA, kManR;  // detector coefficients
    double atkStep, relStep;              // manual rates per oversampled sample (dB)
    double peakV, vuK, holdDec;
    Channel ch[2];
};

} // namespace tb165

#endif
