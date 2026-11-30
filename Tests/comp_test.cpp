// comp_test.cpp
// DSP tests for TB 165 Comp with numeric pass/fail. Usage: comp_test [render-dir]
// Levels in dBu (0 dBu = 0.7746 V RMS); the plugin's 1.0 is Comp165::kVoltsPerUnit volts peak.
// The 165A's figures come from its manual (see the README).

#include "../Source/DSP/Comp165.h"

#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <ctime>
#include <vector>
#include <string>

using namespace tb165;

namespace
{
int failures = 0, checks = 0;
void check (bool ok, const char* what, double value)
{
    ++checks;
    std::printf ("%s  %-66s %.4g\n", ok ? "ok  " : "FAIL", what, value);
    if (! ok) ++failures;
}

const double kFs = 48000.0;
const double kPi2 = 6.283185307179586;

double dbuToUnit (double dbu) { return 0.7746 * std::sqrt (2.0) * std::pow (10.0, dbu / 20.0) / Comp165::kVoltsPerUnit; }
double unitRmsToDbu (double rms) { return 20.0 * std::log10 (rms * Comp165::kVoltsPerUnit / 0.7746 + 1e-30); }

// Knob positions for a wanted value
double thrPos (double db)   { return (db + 40.0) / 50.0; }
const double kRatio1 = 0.0, kRatio2 = 0.25, kRatio4 = 0.5, kRatio10 = 0.75, kRatioInf = 1.0;

struct Setup
{
    double thr, ratio, atk, rel, out, stop, low, mid, high, mix;
    bool autoOn, sc;
    int mode;
    Setup() : thr (thrPos (-10.0)), ratio (kRatio4), atk (0.5), rel (0.5), out (0.5), stop (1.0),
              low (0.5), mid (0.5), high (0.5), mix (1.0), autoOn (true), sc (false), mode (kModeDual) {}
};

Comp165* make (const Setup& s, double fs = kFs)
{
    Comp165* C = new Comp165();
    C->setThreshold (s.thr); C->setRatio (s.ratio); C->setAttack (s.atk); C->setRelease (s.rel);
    C->setAuto (s.autoOn); C->setOutput (s.out); C->setPeakStop (s.stop);
    C->setSidechain (s.sc); C->setScLow (s.low); C->setScMid (s.mid); C->setScHigh (s.high);
    C->setMix (s.mix); C->setMode (s.mode);
    C->prepare (fs);
    return C;
}

void run (Comp165& C, std::vector<float>& l, std::vector<float>& r, std::vector<float>& ol, std::vector<float>& orr)
{
    const int n = (int) l.size();
    ol.assign (n, 0.0f); orr.assign (n, 0.0f);
    for (int i = 0; i < n; i += 256)
    {
        const int k = (n - i) < 256 ? (n - i) : 256;
        C.process (&l[i], &r[i], &ol[i], &orr[i], k);
    }
}

double rms (const std::vector<float>& v, int a, int b)
{
    double s = 0.0;
    for (int i = a; i < b; ++i) s += (double) v[i] * v[i];
    return std::sqrt (s / (b - a));
}

// Steady output (dBu) of a sine at inDbu
double steady (const Setup& s, double inDbu, double hz = 1000.0, double* grOut = 0, std::vector<float>* keep = 0, Comp165** keepC = 0)
{
    Comp165* C = make (s);
    const int n = (int) (kFs * 1.5);
    std::vector<float> a (n), ol, orr;
    const double A = dbuToUnit (inDbu);
    for (int i = 0; i < n; ++i) a[i] = (float) (A * std::sin (kPi2 * hz * i / kFs));
    run (*C, a, a, ol, orr);
    if (grOut) *grOut = C->grDb (0);
    if (keep) *keep = ol;
    if (keepC) *keepC = C; else delete C;
    return unitRmsToDbu (rms (ol, n / 2, n));
}

double harmonic (const std::vector<float>& v, int a, int b, double hz, int h)
{
    double c = 0.0, s = 0.0, c1 = 0.0, s1 = 0.0;
    for (int i = a; i < b; ++i)
    {
        const double ph = kPi2 * hz * i / kFs;
        c += v[i] * std::cos (h * ph); s += v[i] * std::sin (h * ph);
        c1 += v[i] * std::cos (ph);    s1 += v[i] * std::sin (ph);
    }
    return std::sqrt (c * c + s * s) / std::sqrt (c1 * c1 + s1 * s1);
}
double thd (const std::vector<float>& v, double hz)
{
    const int a = (int) v.size() / 2, b = a + (int) (kFs / hz) * (int) (hz / 2);
    double s = 0.0;
    for (int h = 2; h <= 7; ++h) { const double x = harmonic (v, a, b, hz, h); s += x * x; }
    return std::sqrt (s);
}

void writeWav (const std::string& path, const std::vector<float>& l, const std::vector<float>& r)
{
    FILE* f = std::fopen (path.c_str(), "wb");
    if (! f) return;
    const unsigned n = (unsigned) l.size(), bytes = n * 4;
    const unsigned hdr[] = { 0x46464952u, 36 + bytes, 0x45564157u, 0x20746d66u, 16, 0x00020001u, (unsigned) kFs, (unsigned) kFs * 4, 0x00100004u, 0x61746164u, bytes };
    std::fwrite (hdr, 4, 11, f);
    for (unsigned i = 0; i < n; ++i)
    {
        short s[2];
        for (int c = 0; c < 2; ++c)
        {
            double x = (c ? r[i] : l[i]) * 32767.0;
            x = x > 32767.0 ? 32767.0 : (x < -32768.0 ? -32768.0 : x);
            s[c] = (short) x;
        }
        std::fwrite (s, 2, 2, f);
    }
    std::fclose (f);
}

// Gain reduction trace: tone at lowDbu, highDbu from t0 to t1
std::vector<double> stepTrace (const Setup& s, double lowDbu, double highDbu, double t0, double t1, double total, double hz = 1000.0)
{
    Comp165* C = make (s);
    std::vector<double> gr;
    const int n = (int) (kFs * total);
    const double lo = dbuToUnit (lowDbu), hi = dbuToUnit (highDbu);
    float a, b, o1, o2;
    for (int i = 0; i < n; ++i)
    {
        const double t = i / kFs;
        const double A = (t >= t0 && t < t1) ? hi : lo;
        a = b = (float) (A * std::sin (kPi2 * hz * t));
        C->process (&a, &b, &o1, &o2, 1);
        gr.push_back (C->grDb (0));
    }
    delete C;
    return gr;
}

// Time (ms) from t0 until the reduction has covered 63 % of its change
double riseMs (const std::vector<double>& gr, double t0)
{
    const int i0 = (int) (t0 * kFs);
    const double g0 = gr[i0 - 1];
    double g1 = 0.0;
    for (int i = i0 + (int) (0.25 * kFs); i < i0 + (int) (0.3 * kFs); ++i) g1 += gr[i];
    g1 /= (int) (0.05 * kFs);
    const double target = g0 + 0.63 * (g1 - g0);
    for (int i = i0; i < (int) gr.size(); ++i) if (gr[i] >= target) return 1000.0 * (i - i0) / kFs;
    return 1e9;
}
// Release slope (dB/s) over a window after the level drops
double fallRate (const std::vector<double>& gr, double tA, double tB)
{
    return (gr[(int) (tA * kFs)] - gr[(int) (tB * kFs)]) / (tB - tA);
}
} // namespace

int main (int argc, char** argv)
{
    const std::string dir = argc > 1 ? argv[1] : "";
    std::printf ("TB 165 Comp DSP tests\n\n");

    // 1. Control laws from the panel markings
    std::printf ("1. Knob laws\n");
    check (std::fabs (Comp165::thresholdDb (0.0) + 40.0) < 1e-9 && std::fabs (Comp165::thresholdDb (1.0) - 10.0) < 1e-9, "THRESHOLD -40 .. +10 dB", Comp165::thresholdDb (0.6));
    check (std::fabs (Comp165::ratioOf (kRatio4) - 4.0) < 1e-6 && std::fabs (Comp165::ratioOf (kRatio2) - 2.0) < 1e-6
           && std::fabs (Comp165::ratioOf (kRatio10) - 10.0) < 1e-6 && Comp165::ratioOf (1.0) > 1e8 && std::fabs (Comp165::ratioOf (0.0) - 1.0) < 1e-9,
           "COMPRESSION marks 1 2 4 10 infinity in place", Comp165::ratioOf (0.5));
    check (std::fabs (Comp165::attackDbPerMs (0.0) - 400.0) < 1e-6 && std::fabs (Comp165::attackDbPerMs (0.5) - 40.0) < 1e-6
           && std::fabs (Comp165::attackDbPerMs (1.0) - 1.0) < 1e-9, "ATTACK 400 .. 40 .. 1 dB/ms", Comp165::attackDbPerMs (0.5));
    check (std::fabs (Comp165::releaseDbPerS (0.0) - 4000.0) < 1e-6 && std::fabs (Comp165::releaseDbPerS (0.5) - 400.0) < 1e-6
           && std::fabs (Comp165::releaseDbPerS (1.0) - 10.0) < 1e-9, "RELEASE 4K .. 400 .. 10 dB/s", Comp165::releaseDbPerS (0.5));
    check (std::fabs (Comp165::peakStopDbm (0.0) + 2.0) < 1e-9 && std::fabs (Comp165::peakStopDbm (0.5) - 10.0) < 1e-9
           && Comp165::peakStopOff (1.0) && ! Comp165::peakStopOff (0.9), "STOP LEVEL -2 .. +10 .. +24 (= out)", Comp165::peakStopDbm (0.5));

    // 2. Unity and the output gain
    std::printf ("\n2. Gain\n");
    {
        Setup s; s.ratio = kRatio1;
        const double o = steady (s, 0.0);
        check (std::fabs (o) < 0.15, "1:1, OUTPUT 0: 0 dBu in, 0 dBu out", o);
        s.out = 1.0;
        const double o2 = steady (s, -10.0);
        check (std::fabs (o2 - 10.0) < 0.2, "OUTPUT GAIN +20: -10 dBu in, +10 dBu out", o2);
        s.out = 0.0;
        const double o3 = steady (s, 0.0);
        check (std::fabs (o3 + 20.0) < 0.2, "OUTPUT GAIN -20", o3);
    }

    // 3. Threshold and ratio (static)
    std::printf ("\n3. Static curve\n");
    {
        Setup s; s.ratio = kRatioInf; s.thr = thrPos (-10.0);
        double gr = 0.0;
        steady (s, -10.0, 1000.0, &gr);
        check (std::fabs (gr - 6.0) < 0.6, "threshold = 6 dB of reduction at infinity:1 (manual)", gr);
        s.thr = thrPos (-30.0);
        steady (s, -30.0, 1000.0, &gr);
        check (std::fabs (gr - 6.0) < 0.6, "  and at -30 dB", gr);

        s.thr = thrPos (-20.0);
        const int rs[4] = { 2, 4, 10, 1000 };
        const double pos[4] = { kRatio2, kRatio4, kRatio10, kRatioInf };
        for (int k = 0; k < 4; ++k)
        {
            s.ratio = pos[k];
            const double a = steady (s, 10.0), b = steady (s, 20.0);
            const double want = rs[k] >= 1000 ? 0.0 : 10.0 / rs[k];
            char what[96];
            std::snprintf (what, sizeof (what), "%s: 10 dB more in, %.1f dB more out (30-40 dB over)", rs[k] >= 1000 ? "infinity:1" : (rs[k] == 2 ? "2:1" : (rs[k] == 4 ? "4:1" : "10:1")), want);
            check (std::fabs ((b - a) - want) < 0.35, what, b - a);
        }

        // Over Easy: a wide, smooth knee
        s.ratio = kRatio4;
        double g1, g2, g3;
        steady (s, -35.0, 1000.0, &g1);
        steady (s, -20.0, 1000.0, &g2);
        steady (s, -5.0, 1000.0, &g3);
        std::printf ("      4:1, threshold -20: GR %.2f / %.2f / %.2f dB at -35 / -20 / -5 dBu\n", g1, g2, g3);
        check (g1 < 1.0, "15 dB below threshold: under 1 dB (the knee's tail)", g1);
        check (std::fabs (g2 - 4.5) < 0.5, "at threshold: 3/4 of the 6 dB at infinity:1", g2);
        check (g3 > 12.0 && g3 < 15.0, "15 dB over: on the 4:1 line (11.25 dB + the knee's 3/4 x 3.25)", g3);
    }

    // 4. Threshold LEDs
    std::printf ("\n4. BELOW / OVER EASY / ABOVE\n");
    {
        Setup s; s.thr = thrPos (-20.0);
        Comp165* C = 0;
        steady (s, -40.0, 1000.0, 0, 0, &C); const int k1 = C->knee (0); delete C;
        steady (s, -21.0, 1000.0, 0, 0, &C); const int k2 = C->knee (0); delete C;
        steady (s, 0.0, 1000.0, 0, 0, &C);   const int k3 = C->knee (0); delete C;
        check (k1 == kKneeBelow && k2 == kKneeOverEasy && k3 == kKneeAbove, "green below, amber in the knee, red above", k1 * 100 + k2 * 10 + k3);
    }

    // 5. Timing
    std::printf ("\n5. Attack and release\n");
    {
        Setup s; s.ratio = kRatioInf; s.thr = thrPos (-30.0);
        const double t0 = 0.5;
        double r10 = riseMs (stepTrace (s, -10.0, 0.0, t0, 9.0, 1.0), t0);
        double r20 = riseMs (stepTrace (s, -10.0, 10.0, t0, 9.0, 1.0), t0);
        double r30 = riseMs (stepTrace (s, -20.0, 10.0, t0, 9.0, 1.0), t0);
        std::printf ("      AUTO attack to 63%%: %.1f / %.1f / %.1f ms for 10 / 20 / 30 dB (manual: 15 / 5 / 3)\n", r10, r20, r30);
        check (r10 > 10.0 && r10 < 20.0, "AUTO: 10 dB rise in about 15 ms", r10);
        check (r20 > 3.0 && r20 < 8.0, "AUTO: 20 dB rise in about 5 ms", r20);
        check (r30 > 1.5 && r30 < 5.0, "AUTO: 30 dB rise in about 3 ms", r30);

        std::vector<double> g = stepTrace (s, -30.0, 10.0, 0.2, 0.7, 1.4);
        const double rate = fallRate (g, 0.75, 0.9);
        check (rate > 100.0 && rate < 150.0, "AUTO release about 120 dB/s (manual)", rate);

        s.autoOn = false;
        s.rel = 0.75;                                        // 100 dB/s
        g = stepTrace (s, -40.0, 10.0, 0.2, 0.7, 1.4);
        const double m100 = fallRate (g, 0.72, 0.9);
        check (m100 > 85.0 && m100 < 115.0, "manual RELEASE at 100: 100 dB/s", m100);
        s.rel = 1.0;                                         // 10 dB/s
        g = stepTrace (s, -40.0, 10.0, 0.2, 0.7, 2.5);
        const double m10 = fallRate (g, 0.9, 2.4);
        check (m10 > 8.5 && m10 < 11.5, "manual RELEASE at 10: 10 dB/s", m10);
        s.rel = 0.5;
        s.atk = 1.0;                                         // 1 dB/ms
        const double slow = riseMs (stepTrace (s, -20.0, 10.0, t0, 9.0, 1.0), t0);
        s.atk = 0.0;                                         // 400 dB/ms
        const double fast = riseMs (stepTrace (s, -20.0, 10.0, t0, 9.0, 1.0), t0);
        std::printf ("      manual attack, 30 dB step to 63%%: 1 dB/ms %.2f ms, 400 dB/ms %.3f ms\n", slow, fast);
        check (fast < 1.0, "ATTACK 400 dB/ms: within a cycle of the 1 kHz tone", fast);
        check (slow > 15.0 && slow < 23.0, "ATTACK 1 dB/ms: 19 dB (63 % of 30) in about 19 ms", slow);
    }

    // 6. Distortion
    std::printf ("\n6. Distortion\n");
    {
        Setup s; s.ratio = kRatioInf; s.thr = thrPos (-10.0);
        std::vector<float> v;
        steady (s, 0.0, 1000.0, 0, &v);
        const double t = thd (v, 1000.0);
        check (t < 0.006, "infinity:1, 0 dBu in, AUTO, 1 kHz: THD (manual: 0.05 % h2 + 0.2 % h3)", t * 100.0);
        s.autoOn = false; s.atk = 0.0; s.rel = 0.0;
        std::vector<float> w;
        steady (s, 0.0, 100.0, 0, &w);
        check (thd (w, 100.0) > t * 3.0, "fastest manual settings on 100 Hz: the detector ripple distorts", thd (w, 100.0) * 100.0);
        Setup u; u.ratio = kRatio1;
        std::vector<float> z;
        steady (u, 0.0, 1000.0, 0, &z);
        check (thd (z, 1000.0) < 0.001, "1:1 at 0 dBu: clean line amp (< 0.1 %)", thd (z, 1000.0) * 100.0);
    }

    // 7. PeakStop
    std::printf ("\n7. PeakStop\n");
    {
        Setup s; s.ratio = kRatio1; s.stop = 0.5;     // +10 dBm
        std::vector<float> v;
        Comp165* C = 0;
        steady (s, 20.0, 1000.0, 0, &v, &C);
        double pk = 0.0;
        for (size_t i = v.size() / 2; i < v.size(); ++i) pk = std::max (pk, (double) std::fabs (v[i]));
        const double stopPk = 0.7746 * std::sqrt (2.0) * std::pow (10.0, 10.0 / 20.0) / Comp165::kVoltsPerUnit;
        std::printf ("      +20 dBu in, stop +10: peak %.3f, stop level %.3f\n", pk, stopPk);
        check (pk < stopPk * 1.03 && pk > stopPk * 0.85, "the output is held at the stop level", pk / stopPk);
        check (C->peakLit (0), "PEAKSTOP LED lit", 1);
        delete C;
        steady (s, 0.0, 1000.0, 0, &v, &C);
        check (! C->peakLit (0), "and out below it", 0);
        delete C;
        s.stop = 1.0;
        steady (s, 20.0, 1000.0, 0, &v);
        pk = 0.0;
        for (size_t i = v.size() / 2; i < v.size(); ++i) pk = std::max (pk, (double) std::fabs (v[i]));
        check (pk > stopPk * 2.5, "STOP LEVEL +24: PeakStop out", pk / stopPk);
    }

    // 8. Sidechain unit and DRY / WET
    std::printf ("\n8. Sidechain unit, DRY / WET\n");
    {
        Setup s; s.thr = thrPos (-20.0); s.ratio = kRatio10;
        double off, flat, noLow, lowUp;
        steady (s, 0.0, 80.0, &off);
        s.sc = true;
        steady (s, 0.0, 80.0, &flat);
        s.low = 0.0; steady (s, 0.0, 80.0, &noLow);
        s.low = 1.0; steady (s, 0.0, 80.0, &lowUp);
        s.low = 0.5;
        std::printf ("      80 Hz tone GR: OFF %.2f, INTERNAL flat %.2f, LOW 0 %.2f, LOW 100 %.2f dB\n", off, flat, noLow, lowUp);
        check (std::fabs (off - flat) < 0.05, "INTERNAL with LOW / MID / HIGH at 50 = OFF (flat)", flat - off);
        check (noLow < off - 5.0, "LOW at 0: the bass stops pumping the compressor", off - noLow);
        check (lowUp > off + 1.5, "LOW at 100: the bass pushes it harder", lowUp - off);
        double hiOff, hiCut;
        s.sc = false; steady (s, 0.0, 8000.0, &hiOff);
        s.sc = true; s.high = 0.0; steady (s, 0.0, 8000.0, &hiCut);
        check (hiCut < hiOff - 5.0, "HIGH at 0: 8 kHz is ignored by the detector", hiOff - hiCut);
        s.high = 0.5; s.mid = 0.0;
        double midCut, midOff;
        steady (s, 0.0, 1000.0, &midCut);
        s.sc = false; steady (s, 0.0, 1000.0, &midOff);
        check (midCut < midOff - 3.0, "MID at 0: 1 kHz is mostly ignored", midOff - midCut);

        Setup d; d.thr = thrPos (-30.0); d.ratio = kRatioInf; d.mix = 0.0;
        const double dry = steady (d, 0.0);
        d.mix = 1.0;
        const double wet = steady (d, 0.0);
        d.mix = 0.5;
        const double half = steady (d, 0.0);
        std::printf ("      0 dBu in, 30 dB over at infinity:1: DRY %.2f, WET %.2f, half %.2f dBu\n", dry, wet, half);
        check (std::fabs (dry) < 0.15, "DRY: the input unchanged", dry);
        check (wet < -18.0, "WET: fully compressed", wet);
        check (half > wet + 10.0 && half < dry, "in between: parallel compression", half);
    }

    // 9. Stability
    std::printf ("\n9. Stability\n");
    {
        unsigned seed = 165u;
        int bad = 0;
        double peak = 0.0;
        std::clock_t t0 = std::clock();
        double audioSecs = 0.0;
        const double rates[5] = { 1200.0, 8000.0, 44100.0, 192000.0, 384000.0 };
        for (int trial = 0; trial < 60; ++trial)
        {
            seed = seed * 1664525u + 1013904223u;
            Setup s;
            double* knobs[11] = { &s.thr, &s.ratio, &s.atk, &s.rel, &s.out, &s.stop, &s.low, &s.mid, &s.high, &s.mix, 0 };
            for (int k = 0; k < 10; ++k) { seed = seed * 1664525u + 1013904223u; *knobs[k] = (trial % 4 == 0) ? (double) ((seed >> 20) & 1) : (seed >> 8) / 16777216.0; }
            s.autoOn = (seed >> 3) & 1; s.sc = (seed >> 5) & 1; s.mode = (int) ((seed >> 7) % 3);
            const double fs = rates[trial % 5];
            Comp165* C = make (s, fs);
            const int n = (int) (fs * 0.3);
            std::vector<float> a (n), b (n), oa, ob;
            const double amp = std::pow (10.0, -2.0 + 2.6 * ((seed >> 12) & 255) / 255.0);
            const double hz = 41.0 * std::pow (15000.0 / 41.0, ((seed >> 16) & 255) / 255.0);
            for (int i = 0; i < n; ++i)
            {
                seed = seed * 1664525u + 1013904223u;
                const double noise = ((seed >> 8) / 16777216.0 - 0.5) * (trial % 3 == 0 ? 2.0 : 0.0);
                a[i] = (float) (amp * std::sin (kPi2 * std::min (hz, 0.45 * fs) * i / fs) + noise);
                b[i] = (float) (0.5 * a[i] + 0.3 * noise);
            }
            run (*C, a, b, oa, ob);
            audioSecs += n / fs;
            for (int i = 0; i < n; ++i)
            {
                if (! (oa[i] == oa[i]) || ! (ob[i] == ob[i]) || std::fabs (oa[i]) > 50.0) ++bad;
                else peak = std::max (peak, (double) std::fabs (oa[i]));
            }
            delete C;
        }
        const double secs = (double) (std::clock() - t0) / CLOCKS_PER_SEC;
        check (bad == 0, "60 random settings x levels x 1.2-384 kHz: no NaN or runaway", bad);
        std::printf ("      peak %.2f, CPU %.1f%% of one core (mixed rates)\n", peak, 100.0 * secs / audioSecs);

        Setup s;
        Comp165* C = make (s);
        std::vector<float> z (96000, 0.0f), oa, ob, dc (48000, 0.5f);
        run (*C, dc, dc, oa, ob);
        run (*C, z, z, oa, ob);
        double tail = 0.0;
        for (int i = 72000; i < 96000; ++i) tail = std::max (tail, (double) std::fabs (oa[i]));
        check (tail < 1e-5, "DC then 2 s of silence: settles to silence (output coupling)", tail);
        delete C;
    }

    // 10. Demo renders: a drum-like pattern and a bass line through a few settings
    if (! dir.empty())
    {
        std::printf ("\n10. Renders in %s\n", dir.c_str());
        const int n = (int) (kFs * 4.0);
        std::vector<float> l (n), r (n);
        unsigned seed = 7u;
        for (int i = 0; i < n; ++i)
        {
            const double t = i / kFs, beat = std::fmod (t, 0.5), half = std::fmod (t + 0.25, 0.5);
            seed = seed * 1664525u + 1013904223u;
            const double noise = (seed >> 8) / 16777216.0 - 0.5;
            const double kick = std::exp (-beat * 18.0) * std::sin (kPi2 * (50.0 + 120.0 * std::exp (-beat * 30.0)) * beat);
            const double snare = std::exp (-half * 25.0) * noise * 1.2 * (std::fmod (t, 1.0) > 0.5 ? 1.0 : 0.3);
            const double bass = 0.25 * std::sin (kPi2 * (t < 2.0 ? 55.0 : 73.4) * t);
            l[i] = r[i] = (float) (0.45 * (kick + snare) + bass * 0.6);
        }
        writeWav (dir + "/dry.wav", l, r);
        struct R { double thr, ratio; bool autoOn; double atk, rel, out, mix; const char* name; } rs[] = {
            { -20.0, kRatio4,   true,  0.5,  0.5,  0.6,  1.0, "auto_4to1.wav" },
            { -25.0, kRatioInf, true,  0.5,  0.5,  0.7,  1.0, "auto_infinity.wav" },
            { -25.0, kRatio10,  false, 0.75, 0.25, 0.7,  1.0, "manual_punch.wav" },
            { -35.0, kRatioInf, false, 0.0,  0.0,  0.75, 0.5, "parallel_smash.wav" } };
        for (int k = 0; k < 4; ++k)
        {
            Setup s; s.thr = thrPos (rs[k].thr); s.ratio = rs[k].ratio; s.autoOn = rs[k].autoOn;
            s.atk = rs[k].atk; s.rel = rs[k].rel; s.out = rs[k].out; s.mix = rs[k].mix; s.mode = kModeStereo;
            Comp165* C = make (s);
            std::vector<float> ol, orr;
            run (*C, l, r, ol, orr);
            writeWav (dir + "/" + rs[k].name, ol, orr);
            std::printf ("      %s: %.1f dBu RMS out\n", rs[k].name, unitRmsToDbu (rms (ol, 0, n)));
            delete C;
        }
    }

    std::printf ("\n%d checks, %d failure%s\n", checks, failures, failures == 1 ? "" : "s");
    return failures ? 1 : 0;
}
