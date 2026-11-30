# TB 165 Comp

A VST 2.4 plugin of the **dbx 165A Over Easy Compressor/Limiter** for **Mac OS X 10.8.5 Mountain Lion** (64-bit
Intel), for Pro Tools 11 through Blue Cat PatchWork. Personal, non-commercial use.

Built from the user's 165A schematic (`Docs/dbx_165A_schematic.jpg`) and the 165/165A manual's specifications, with
the panel laid out like the SKnote C165a (more room around the controls) and the C165a's sidechain unit and DRY / WET
added.

## The 165A (top unit), left to right

| Control | What it does |
|---|---|
| **BELOW / OVER EASY / ABOVE** | Green below threshold, amber in the Over Easy knee, red above. |
| **THRESHOLD** | -40 to +10 dB (0 dB = 0.775 V). As dbx define it: the level that gives 6 dB of reduction at infinity:1. |
| **COMPRESSION** | 1, 1.5, 2, 3, 4, 6, 10, 20, infinity : 1. |
| **ATTACK** | 400 to 1 dB/msec (clockwise slower). Used only with AUTO out. |
| **AUTO** (light and button) | In: program-dependent timing (15 ms for a 10 dB rise, 5 ms for 20 dB, 3 ms for 30 dB, release about 120 dB/s). Out: ATTACK and RELEASE. |
| **RELEASE** | 4K to 10 dB/sec (clockwise slower). Used only with AUTO out. |
| **PEAKSTOP** light, **STOP LEVEL** | -2 to +24 dBm. A soft, rounded, instant clipper after the output gain; the light flashes when it works. +24 = out. |
| **OUTPUT GAIN** | -20 to +20 dB. |
| **METER** | INPUT / OUTPUT (0 = +4 dBu) or GAIN CHANGE (reads down from 0). |
| **SYSTEM BYPASS** | This plugin only, never the host's bypass, so PatchWork is unaffected. The dry signal is delayed by the plugin's latency so the two line up. Presets leave it alone. |

## Sidechain unit (bottom unit)

- **SIDECHAIN OFF / INTERNAL**: OFF is the 165A's plain detector. INTERNAL brings in LOW / MID / HIGH.
- **LOW / MID / HIGH**: how much each band drives the detector, 0 to 100 (50 = flat, 0 = ignored, 100 = twice as
  much). Bands split at 250 Hz and 3.5 kHz; the three always add back up to the plain signal, so all at 50 is
  exactly the same as OFF. LOW at 0 stops bass pumping the compressor; HIGH up makes it react to cymbals and S's.
- **MODE**: MONO (both inputs summed into one unit, its output on both sides), STEREO (the two detectors' powers
  summed, like two 165As on the stereo coupler: both sides get the same gain), DUAL MONO (two independent units).
- **DRY / WET**: parallel compression. PeakStop stays the last thing on the output.
- No EXTERNAL key input: Pro Tools 11 through PatchWork may not pass one to a VST 2.4 plugin, and it isn't needed.

## Plugin strip

**PRESETS**: SAVE, then a slot; type a name (up to 40 characters) and press Return. Click the readout to rename the
preset in use. The readout shows the last control touched.

## How it's modelled

Everything runs at 4x the host rate (latency 40 samples, reported to the host). Feed-forward, like the real unit:

1. **Input amp** (OA3, NE5534): clean, clips above +24 dB.
2. **Detector**: true RMS (the BA1-BA3 RMS modules), fed from the input (the rear detector input strapped to the
   signal input, as shipped). AUTO: the RMS averaging alone, which gives the manual's program-dependent times.
   Manual: a short RMS average whose log output may rise at the ATTACK rate and fall at the RELEASE rate, in dB per
   unit time as the knobs are marked. The fastest settings follow the waveform on bass notes and distort, as the
   real unit does.
3. **Over Easy curve**: a wide, smooth knee; at threshold, 3/4 of the 6 dB the manual gives at infinity:1 for 4:1.
4. **dbx 202 VCA**: gain in dB = the control voltage, a trace of even harmonic.
5. **OUTPUT GAIN** and the output amp (OA12): about +23 dBm before clipping.
6. **DRY / WET**, then **PeakStop**.

### Measured (tests)

- 1:1, OUTPUT 0: 0 dBu in, 0.00 dBu out; OUTPUT GAIN reaches exactly ±20 dB
- Threshold: 6.0 dB of reduction at infinity:1 (manual: 6 dB)
- Ratios 30-40 dB over: 2.0 / 4.0 / 9.8 / infinity : 1
- AUTO attack (63 % of the change): 15.7 / 7.0 / 3.2 ms for 10 / 20 / 30 dB (manual: 15 / 5 / 3); release 125 dB/s
  (manual: 120)
- Manual release: 99.6 dB/s at the 100 mark, 9.97 dB/s at 10
- Infinity:1, 0 dBu, 1 kHz, AUTO: 0.05 % THD (manual: 0.05 % 2nd + 0.2 % 3rd)
- PeakStop at +10: a +20 dBu sine held to within 0.3 % of the stop level's peak
- CPU: about 6 % of one core for stereo at 96 kHz on the test machine

## Estimates (named constants in `Source/DSP/Comp165.cpp`, to tune by ear)

| Constant | Value | Notes |
|---|---|---|
| `kAutoTau` | 34 ms | RMS averaging in AUTO; sets both the auto attack times and the 120 dB/s release |
| `kManTau` | 1 ms | RMS averaging under the manual ATTACK / RELEASE rates |
| `kKneeW`, `kKneeB` | 6 dB, 3.25 dB | Over Easy knee width; offset so infinity:1 gives 6 dB at threshold |
| `kVcaH2` | 0.0004 / V | the 202 VCA's even harmonic |
| `kInRail`, `kOutRail` | 13.5 V, 15.5 V | input and output amp clipping (+24 dB in, +23 dBm out) |
| `kStopKnee` | 0.8 | PeakStop's rounding starts 2 dB below the stop level |
| `kLowHz`, `kHighHz` | 250 Hz, 3.5 kHz | sidechain band splits |
| `kVoltsPerUnit` | 8.72 V | 0 dBFS sine = +18 dBu |

## Building

GitHub Actions builds and checks everything on each push to `main`: Linux DSP and host tests, then on an Intel Mac
the bundle (verified to declare Mac OS X 10.8.5 and link only 10.8-era system libraries), a host test, the panel
test (screenshots on the `gui-preview` branch) and the DSP tests.

Install: Actions -> latest run -> Artifacts -> `TB-165-COMP-mountain-lion-vst`, unzip twice, copy
`TB 165 Comp.vst` to `/Library/Audio/Plug-Ins/VST/`, rescan in PatchWork.
