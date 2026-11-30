// Comp165.cpp
// See Comp165.h for the circuit. Values from the 165A manual / PeakStop memo are
// marked (manual); everything else is a named estimate, listed in the README, to be
// tuned by ear.

#include "Comp165.h"

#include <cmath>
#include <cstring>

namespace tb165
{

const double Comp165::kVoltsPerUnit  = 8.72;   // 0 dBFS sine = +18 dBu (6.16 V RMS)
const double Comp165::kPeakStopOffAt = 0.995;  // STOP LEVEL at +24: PeakStop out (manual)

namespace
{
    const double kRef2       = 0.7746 * 0.7746;   // 0 dB = 0.775 V RMS (manual)

    // ---- Detector (RMS, mean square in volts squared)
    const double kAutoTau    = 0.034;    // AUTO: 15 / 5 / 3 ms to 63 % of a 10 / 20 / 30 dB rise,
                                         // 128 dB/s release (manual: 15 / 5 / 3 ms, 120 dB/s)
    const double kManTau     = 0.001;    // manual mode: the RMS averaging under the attack / release rates (estimate)

    // ---- Over Easy gain computer
    const double kKneeW      = 6.0;      // knee width (dB): the transition spreads over about 25 dB
    const double kKneeB      = 3.25;     // offset so infinity:1 gives 6 dB of reduction at threshold (manual)
    const double kMaxGr      = 60.0;     // the VCA's useful range

    // ---- VCA (dbx 202) and amplifiers
    const double kVcaH2      = 0.0004;   // 202 VCA even-order residue (per volt): ~0.02 % at 0 dBu (manual: 0.05 % h2)
    const double kInRail     = 13.5;     // OA3 input amp: > +24 dB in (manual)
    const double kOutRail    = 15.5;     // OA12 into 600 ohms: > +23 dBm out (manual)
    const double kAmpLpHz    = 90000.0;  // NE5534 stages' bandwidth (estimate)

    // ---- PeakStop: soft, rounded, instant clipper (manual memo)
    const double kStopKnee   = 0.8;      // rounding starts at 80 % of the stop level (-2 dB)

    // ---- Sidechain band split (plugin extra)
    const double kLowHz      = 250.0;
    const double kHighHz     = 3500.0;

    // ---- Meters
    const double kVuTau      = 0.065;    // VU integration (the panel adds the needle's swing)
    const double kPeakHold   = 0.12;     // PeakStop LED stays lit (s)

    inline double clampd (double v, double lo, double hi) { return v < lo ? lo : (v > hi ? hi : v); }
    inline double softplus (double u)
    {
        if (u > 30.0) return u;
        if (u < -30.0) return std::exp (u);
        return std::log (1.0 + std::exp (u));
    }

    // Value at position v of a knob whose markings sit evenly around the scale
    double marked (double v, const double* marks, int n, bool logInterp)
    {
        v = clampd (v, 0.0, 1.0) * (n - 1);
        int i = (int) v;
        if (i >= n - 1) return marks[n - 1];
        const double f = v - i;
        if (logInterp) return marks[i] * std::pow (marks[i + 1] / marks[i], f);
        return marks[i] + (marks[i + 1] - marks[i]) * f;
    }
}

//==============================================================================
// Control laws, from the markings on the 165A's front panel
double Comp165::thresholdDb (double v) { return -40.0 + 50.0 * clampd (v, 0.0, 1.0); }
double Comp165::slopeOf (double v)
{
    // COMPRESSION: 1 1.5 2 3 4 6 10 20 infinity, evenly around the dial; interpolated in slope
    static const double s[9] = { 0.0, 1.0 / 3.0, 0.5, 2.0 / 3.0, 0.75, 5.0 / 6.0, 0.9, 0.95, 1.0 };
    return marked (v, s, 9, false);
}
double Comp165::ratioOf (double v)
{
    const double s = slopeOf (v);
    return s >= 1.0 - 1e-9 ? 1e9 : 1.0 / (1.0 - s);
}
double Comp165::attackDbPerMs (double v)
{
    static const double m[5] = { 400.0, 100.0, 40.0, 10.0, 1.0 };       // dB/msec
    return marked (v, m, 5, true);
}
double Comp165::releaseDbPerS (double v)
{
    static const double m[5] = { 4000.0, 1000.0, 400.0, 100.0, 10.0 };  // dB/sec
    return marked (v, m, 5, true);
}
double Comp165::outputDb (double v) { return -20.0 + 40.0 * clampd (v, 0.0, 1.0); }
double Comp165::peakStopDbm (double v)
{
    static const double m[7] = { -2.0, 0.0, 5.0, 10.0, 15.0, 20.0, 24.0 };
    return marked (v, m, 7, false);
}

double Comp165::overEasyGr (double over, double s)
{
    const double gr = s * kKneeW * softplus ((over + kKneeB) / kKneeW);
    return gr > kMaxGr ? kMaxGr : gr;
}

//==============================================================================
void Channel::reset()
{
    scLow.reset(); scHigh.reset(); inLp.reset(); outLp.reset(); dcBlock.reset();
    ms = 0.0; lev = -200.0; grDb = 0.0; over = -100.0; inSq = outSq = 0.0; peakHold = 0.0;
    up.reset(); down.reset();
}

Comp165::Comp165()
    : fs (44100.0), fs4 (176400.0), mode (kModeStereo), autoOn (true), scOn (false), peakOn (false),
      gLowT (1.0), gMidT (1.0), gHighT (1.0), gLow (1.0), gMid (1.0), gHigh (1.0),
      thrDb (-10.0), slope (0.75), atkRate (40000.0), relRate (400.0),
      outT (1.0), outG (1.0), mixT (1.0), mixG (1.0), smK (0.001),
      kAutoA (0.0), kAutoR (0.0), kManA (0.0), kManR (0.0), atkStep (1.0), relStep (1.0), peakV (100.0), vuK (0.001), holdDec (0.0)
{
    setThreshold (0.6); setRatio (0.5); setAttack (0.5); setRelease (0.5);
    setOutput (0.5); setPeakStop (1.0);
    prepare (44100.0);
}

void Comp165::prepare (double sampleRate)
{
    fs = sampleRate > 1000.0 ? sampleRate : 1000.0;
    fs4 = fs * 4.0;
    smK = 1.0 - std::exp (-1.0 / (0.02 * fs));         // knobs settle in ~20 ms
    vuK = 1.0 - std::exp (-1.0 / (kVuTau * fs));
    holdDec = 1.0 / fs;
    kAutoA = kAutoR = 1.0 - std::exp (-1.0 / (kAutoTau * fs4));
    for (int c = 0; c < 2; ++c)
    {
        Channel& h = ch[c];
        const double wl = 2.0 * kPi * clampd (kLowHz, 1.0, 0.45 * fs4);
        const double wh = 2.0 * kPi * clampd (kHighHz, 1.0, 0.45 * fs4);
        // Two Butterworth low-passes: LOW = below kLowHz, MID = between, HIGH = the rest
        // (x minus the upper low-pass), so the three always add back up to x exactly
        h.scLow.setAnalog (0.0, 0.0, 1.0, 1.0 / (wl * wl), std::sqrt (2.0) / wl, 1.0, fs4);
        h.scHigh.setAnalog (0.0, 0.0, 1.0, 1.0 / (wh * wh), std::sqrt (2.0) / wh, 1.0, fs4);
        h.inLp.lowpass (clampd (kAmpLpHz, 1.0, 0.45 * fs4), fs4);
        h.outLp.lowpass (clampd (kAmpLpHz, 1.0, 0.45 * fs4), fs4);
        h.dcBlock.highpass (2.0, fs4);
    }
    updateTiming();
    reset();
}

void Comp165::reset()
{
    for (int c = 0; c < 2; ++c) ch[c].reset();
    outG = outT; mixG = mixT;
    gLow = gLowT; gMid = gMidT; gHigh = gHighT;
}

void Comp165::updateTiming()
{
    kManA = 1.0 - std::exp (-1.0 / (kManTau * fs4));   // the short RMS averaging
    kManR = 0.0;
    atkStep = atkRate / fs4;                             // dB per oversampled sample
    relStep = relRate / fs4;
}

void Comp165::setThreshold (double v) { thrDb = thresholdDb (v); }
void Comp165::setRatio (double v)     { slope = slopeOf (v); }
void Comp165::setAttack (double v)    { atkRate = attackDbPerMs (v) * 1000.0; updateTiming(); }
void Comp165::setRelease (double v)   { relRate = releaseDbPerS (v); updateTiming(); }
void Comp165::setAuto (bool on)       { autoOn = on; }
void Comp165::setOutput (double v)    { outT = std::pow (10.0, outputDb (v) / 20.0); }
void Comp165::setPeakStop (double v)
{
    peakOn = ! peakStopOff (v);
    peakV = 0.7746 * std::sqrt (2.0) * std::pow (10.0, peakStopDbm (v) / 20.0);
}
void Comp165::setSidechain (bool internal) { scOn = internal; }
void Comp165::setScLow (double v)  { gLowT = bandGain (v); }
void Comp165::setScMid (double v)  { gMidT = bandGain (v); }
void Comp165::setScHigh (double v) { gHighT = bandGain (v); }
void Comp165::setMix (double v)    { mixT = clampd (v, 0.0, 1.0); }
void Comp165::setMode (int m)
{
    m = m < 0 ? 0 : (m >= kNumModes ? kNumModes - 1 : m);
    if (m == mode) return;
    if (m == kModeMono || mode == kModeMono) ch[1] = ch[0];
    if (m == kModeStereo) ch[0].lev = ch[1].lev = (ch[0].lev > ch[1].lev ? ch[0].lev : ch[1].lev);
    mode = m;
}

double Comp165::grDb (int c) const  { return ch[c & 1].grDb; }
double Comp165::inDbu (int c) const
{
    const double r = std::sqrt (ch[c & 1].inSq);
    return r > 1e-9 ? 20.0 * std::log10 (r / 0.7746) : -180.0;
}
double Comp165::outDbu (int c) const
{
    const double r = std::sqrt (ch[c & 1].outSq);
    return r > 1e-9 ? 20.0 * std::log10 (r / 0.7746) : -180.0;
}
int Comp165::knee (int c) const
{
    const double f = 1.0 / (1.0 + std::exp (-(ch[c & 1].over + kKneeB) / kKneeW));
    return f < 0.25 ? kKneeBelow : (f > 0.75 ? kKneeAbove : kKneeOverEasy);
}
bool Comp165::peakLit (int c) const { return peakOn && ch[c & 1].peakHold > 0.0; }

//==============================================================================
// Detector: the mean square follows the squared input, rising and falling at the
// AUTO time constant, or at the ATTACK / RELEASE rates.
inline double Comp165::detect (double ms, double x2) const
{
    return ms + (x2 - ms) * (autoOn ? (x2 > ms ? kAutoA : kAutoR) : kManA);
}

// Signal path for one oversampled sample. det returns the detector input.
inline double Comp165::tickChannel (Channel& c, double x, double gr, double& det)
{
    const double in = c.inLp.tick (railClip (x, kInRail));

    // Detector input (the rear DETECTOR input strapped to the signal input), with
    // the sidechain unit's band weighting when INTERNAL is in
    if (scOn)
    {
        const double lo = c.scLow.tick (in), lu = c.scHigh.tick (in);
        det = gLow * lo + gMid * (lu - lo) + gHigh * (in - lu);
    }
    else
    {
        c.scLow.tick (in); c.scHigh.tick (in);      // keep the filters running: no click when switched
        det = in;
    }

    // VCA: gain in dB = -control voltage
    double y = in * std::pow (10.0, -gr / 20.0);
    y += kVcaH2 * y * y;
    // OUTPUT GAIN, output amp
    y = c.outLp.tick (railClip (y * outG, kOutRail));
    y = c.dcBlock.tick (y);
    // DRY / WET (dry from the same input amp, so the two line up)
    y = in + (y - in) * mixG;
    // PeakStop: the last thing before the output
    if (peakOn)
    {
        const double a = std::fabs (y), k = kStopKnee * peakV;
        if (a > k)
        {
            const double s = k + (peakV - k) * std::tanh ((a - k) / (peakV - k));
            y = y < 0.0 ? -s : s;
            c.peakHold = kPeakHold;
        }
    }
    return y;
}

//==============================================================================
void Comp165::process (const float* inL, const float* inR, float* outL, float* outR, int n)
{
    const double toV = kVoltsPerUnit, fromV = 1.0 / kVoltsPerUnit;
    const bool two = mode != kModeMono;
    const int nc = two ? 2 : 1;
    for (int i = 0; i < n; ++i)
    {
        outG += (outT - outG) * smK;
        mixG += (mixT - mixG) * smK;
        gLow += (gLowT - gLow) * smK;
        gMid += (gMidT - gMid) * smK;
        gHigh += (gHighT - gHigh) * smK;

        double x[2] = { inL[i] * toV, inR[i] * toV };
        if (! two) x[0] = 0.5 * (x[0] + x[1]);
        double u[2][4], y[2][4];
        for (int c = 0; c < nc; ++c)
        {
            ch[c].up.upsample (x[c], u[c]);
            ch[c].inSq += (x[c] * x[c] - ch[c].inSq) * vuK;   // instantaneous square, VU smoothed
        }

        for (int k = 0; k < 4; ++k)
        {
            double det[2] = { 0.0, 0.0 };
            for (int c = 0; c < nc; ++c)
                y[c][k] = tickChannel (ch[c], u[c][k], ch[c].grDb, det[c]);

            // Detectors, then the gain computer (feed-forward: used from the next sample)
            for (int c = 0; c < nc; ++c)
                ch[c].ms = detect (ch[c].ms, det[c] * det[c]);
            double ms[2] = { ch[0].ms, ch[1].ms };
            if (mode == kModeStereo) ms[0] = ms[1] = 0.5 * (ch[0].ms + ch[1].ms);   // power summing
            for (int c = 0; c < nc; ++c)
            {
                const double target = 10.0 * std::log10 (ms[c] / kRef2 + 1e-20);
                double& lev = ch[c].lev;
                if (autoOn) lev = target;                      // AUTO: the RMS averaging alone
                else if (target > lev) lev = target - lev > atkStep ? lev + atkStep : target;
                else                   lev = lev - target > relStep ? lev - relStep : target;
                ch[c].over = lev - thrDb;
                ch[c].grDb = overEasyGr (ch[c].over, slope);
            }
        }

        for (int c = 0; c < nc; ++c)
        {
            const double o = ch[c].down.downsample (y[c]);
            ch[c].outSq += (o * o - ch[c].outSq) * vuK;
            if (ch[c].peakHold > 0.0) ch[c].peakHold -= holdDec;
            (c ? outR : outL)[i] = (float) (o * fromV);
        }
        if (! two)
        {
            outR[i] = outL[i];
            ch[1].grDb = ch[0].grDb; ch[1].over = ch[0].over;
            ch[1].inSq = ch[0].inSq; ch[1].outSq = ch[0].outSq; ch[1].peakHold = ch[0].peakHold;
        }
    }
}

} // namespace tb165
