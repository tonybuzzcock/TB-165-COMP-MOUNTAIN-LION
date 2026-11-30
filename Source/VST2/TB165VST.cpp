// TB165VST.cpp
// VST 2.4 wrapper for TB 165 Comp (dbx 165A Over Easy Compressor/Limiter, with the
// SKnote C165a's sidechain unit and DRY / WET).
//
// - Parameters follow the 165A's front panel (Threshold, Compression, Attack,
//   Release, Auto, Stop Level, Output Gain, Meter), then the sidechain unit
//   (Sidechain, Low, Mid, High, Mix, Mode), then Bypass.
// - Stereo in, stereo out. MODE picks MONO (both inputs summed into one unit, its
//   output on both sides), STEREO (the two detectors' powers summed, like two 165As
//   on the stereo coupler) or DUAL MONO (two independent units).
// - BYPASS (the panel button) crossfades this plugin to its dry input over about
//   10 ms, the dry delayed by the plugin's latency so the two line up; fully
//   bypassed it passes the (delayed) input bit for bit. It is not tied to the
//   host's bypass, so PatchWork and the other plugins in it are unaffected;
//   presets leave it alone, and the host saves it with the session.
// - On the Mac, a custom panel (PanelView.mm); elsewhere the host shows generic
//   controls.
// - Latency: the 4x oversampler's, reported to the host.
// - Plain C++98; the editor uses only Cocoa APIs present in Mac OS X 10.8.5.

#include "vst2_abi.h"
#include "Params.h"
#include "Editor.h"
#include "Presets.h"
#include "../DSP/Comp165.h"

#include <cmath>
#include <cstdio>
#include <cstring>
#include <algorithm>

#if defined(__SSE__) || defined(__x86_64__) || defined(_M_X64)
  #include <xmmintrin.h>
  #define TBVS_HAVE_SSE 1
#endif

namespace
{

const VstInt32 kUniqueID    = VST_FOURCC ('T', 'B', '6', '5');
const VstInt32 kVersion     = 1000;       // 1.0.0
const VstInt32 kNumChannels = 2;
const char* const kPluginName = "TB 165 Comp";

using namespace tb165;

void copyString (char* dst, const char* src, size_t maxLen)
{
    std::strncpy (dst, src, maxLen);
    dst[maxLen] = 0;
}

class TB165VST : public EditorHost
{
public:
    explicit TB165VST (audioMasterCallback hostCallback)
        : host (hostCallback), sampleRate (44100.0), editor (0), byp (0.0f), bypK (0.01f), dryPos (0)
    {
        std::memset (&effect, 0, sizeof (effect));
        effect.magic = kEffectMagic;
        effect.dispatcher = &dispatcherProc;
        effect.process = &processAccumulateProc;
        effect.setParameter = &setParameterProc;
        effect.getParameter = &getParameterProc;
        effect.processReplacing = &processReplacingProc;
        effect.processDoubleReplacing = 0;
        effect.numPrograms = 1;
        effect.numParams = kNumParams;
        effect.numInputs = kNumChannels;
        effect.numOutputs = kNumChannels;
        effect.flags = effFlagsCanReplacing;
#if defined(__APPLE__)
        effect.flags |= effFlagsHasEditor;
#endif
        effect.initialDelay = Comp165::latencySamples();
        effect.ioRatio = 1.0f;
        effect.object = this;
        effect.uniqueID = kUniqueID;
        effect.version = kVersion;

        for (int i = 0; i < kNumParams; ++i)
            params[i] = kDefaults[i];

        copyString (programName, "Default", kVstMaxProgNameLen);
        applyAllParams();
        prepare();
    }

    ~TB165VST()
    {
#if defined(__APPLE__)
        if (editor) editorClose (editor);
#endif
    }

    AEffect* getAEffect() { return &effect; }

    //==========================================================================
    // EditorHost
    float getParam (int index) const
    {
        return (index >= 0 && index < kNumParams) ? params[index] : 0.0f;
    }
    void getParamDisplay (int index, char* text) const
    {
        if (index >= 0 && index < kNumParams) formatParam (index, text);
        else text[0] = 0;
    }
    float getMeter (int which) const
    {
        if (which == kMeterGrDb)   return (float) std::max (unit.grDb (0), unit.grDb (1));
        if (which == kMeterInDbu)  return (float) std::max (unit.inDbu (0), unit.inDbu (1));
        if (which == kMeterOutDbu) return (float) std::max (unit.outDbu (0), unit.outDbu (1));
        if (which == kMeterKnee)   return (float) std::max (unit.knee (0), unit.knee (1));
        if (which == kMeterPeak)   return unit.peakLit (0) || unit.peakLit (1) ? 1.0f : 0.0f;
        return 0.0f;
    }
    void guiBeginEdit (int index) { if (host) host (&effect, audioMasterBeginEdit, index, 0, 0, 0.0f); }
    void guiEndEdit (int index)   { if (host) host (&effect, audioMasterEndEdit, index, 0, 0, 0.0f); }
    void guiSetParam (int index, float value)
    {
        setParameter (index, value);
        if (host && index >= 0 && index < kNumParams)
            host (&effect, audioMasterAutomate, index, 0, 0, params[index]);
    }

    void refreshPresets() { presets.load(); }
    bool presetExists (int slot) const { return presets.has (slot); }
    bool savePreset (int slot)
    {
        presets.load();                 // keep slots saved by other instances
        presets.put (slot, params);
        return presets.save();
    }
    void presetName (int slot, char* text, int size) const
    {
        if (! text || size <= 0) return;
        const std::string n = presets.name (slot);
        std::strncpy (text, n.c_str(), (size_t) size - 1);
        text[size - 1] = 0;
    }
    bool renamePreset (int slot, const char* name)
    {
        presets.load();                 // keep slots saved by other instances
        if (! presets.has (slot)) return false;
        presets.setName (slot, name ? name : "");
        return presets.save();
    }
    bool loadPreset (int slot)
    {
        float v[kNumParams];
        if (! presets.get (slot, v)) return false;
        for (int i = 0; i < kNumParams; ++i)
        {
            if (i == kBypass) continue;     // a preset never bypasses the plugin
            guiBeginEdit (i);
            guiSetParam (i, v[i]);
            guiEndEdit (i);
        }
        return true;
    }

private:
    //==========================================================================
    static TB165VST* self (AEffect* e) { return static_cast<TB165VST*> (e->object); }

    static VstIntPtr VST_CALL dispatcherProc (AEffect* e, VstInt32 opcode, VstInt32 index,
                                              VstIntPtr value, void* ptr, float opt)
    {
        TB165VST* p = self (e);
        if (opcode == effClose)
        {
            delete p;
            return 1;
        }
        return p->dispatch (opcode, index, value, ptr, opt);
    }

    static void VST_CALL setParameterProc (AEffect* e, VstInt32 index, float value)
    {
        self (e)->setParameter (index, value);
    }

    static float VST_CALL getParameterProc (AEffect* e, VstInt32 index)
    {
        TB165VST* p = self (e);
        return (index >= 0 && index < kNumParams) ? p->params[index] : 0.0f;
    }

    static void VST_CALL processReplacingProc (AEffect* e, float** in, float** out, VstInt32 n)
    {
        self (e)->processReplacing (in, out, n);
    }

    static void VST_CALL processAccumulateProc (AEffect* e, float** in, float** out, VstInt32 n)
    {
        TB165VST* p = self (e);
        float* tmp[kNumChannels];
        for (int c = 0; c < kNumChannels; ++c)
            tmp[c] = p->scratch[c];

        VstInt32 done = 0;
        while (done < n)
        {
            const VstInt32 chunk = (n - done) < kScratch ? (n - done) : kScratch;
            float* ins[kNumChannels];
            for (int c = 0; c < kNumChannels; ++c)
                ins[c] = in[c] + done;
            p->processReplacing (ins, tmp, chunk);
            for (int c = 0; c < kNumChannels; ++c)
                for (VstInt32 i = 0; i < chunk; ++i)
                    out[c][done + i] += tmp[c][i];
            done += chunk;
        }
    }

    //==========================================================================
    VstIntPtr dispatch (VstInt32 opcode, VstInt32 index, VstIntPtr value, void* ptr, float opt)
    {
        switch (opcode)
        {
            case effOpen:              return 0;
            case effSetProgram:        return 0;
            case effGetProgram:        return 0;
            case effSetProgramName:
                if (ptr) copyString (programName, (const char*) ptr, kVstMaxProgNameLen);
                return 0;
            case effGetProgramName:
                if (ptr) copyString ((char*) ptr, programName, kVstMaxProgNameLen);
                return 0;
            case effGetProgramNameIndexed:
                if (ptr && index == 0) { copyString ((char*) ptr, programName, kVstMaxProgNameLen); return 1; }
                return 0;

            case effGetParamLabel:
                if (ptr && index >= 0 && index < kNumParams)
                    copyString ((char*) ptr, paramLabel (index), kVstMaxParamStrLen);
                return 0;
            case effGetParamDisplay:
                if (ptr && index >= 0 && index < kNumParams)
                    formatParam (index, (char*) ptr);
                return 0;
            case effGetParamName:
                if (ptr && index >= 0 && index < kNumParams)
                    copyString ((char*) ptr, kParamNames[index], kVstMaxParamStrLen);
                return 0;
            case effCanBeAutomated:
                return (index >= 0 && index < kNumParams) ? 1 : 0;

            case effSetSampleRate:
                if (opt > 0.0f) sampleRate = opt;
                return 0;
            case effSetBlockSize:
                return 0;
            case effMainsChanged:
                if (value) prepare();
                return 0;

#if defined(__APPLE__)
            case effEditGetRect:
                if (ptr)
                {
                    editRect.top = 0; editRect.left = 0;
                    editRect.bottom = (short) kEditorHeight; editRect.right = (short) kEditorWidth;
                    *(ERect**) ptr = &editRect;
                    return 1;
                }
                return 0;
            case effEditOpen:
                if (editor) { editorClose (editor); editor = 0; }
                if (ptr) editor = editorOpen (ptr, this);
                return editor ? 1 : 0;
            case effEditClose:
                if (editor) { editorClose (editor); editor = 0; }
                return 0;
            case effEditIdle:
                return 0;
#endif
            case effGetPlugCategory:   return kPlugCategEffect;
            case effGetEffectName:
                if (ptr) copyString ((char*) ptr, kPluginName, kVstMaxEffectNameLen);
                return 1;
            case effGetProductString:
                if (ptr) copyString ((char*) ptr, kPluginName, kVstMaxProductStrLen);
                return 1;
            case effGetVendorString:
                if (ptr) copyString ((char*) ptr, "TB", kVstMaxVendorStrLen);
                return 1;
            case effGetVendorVersion:  return kVersion;
            case effGetVstVersion:     return 2400;

            case effCanDo:
                if (ptr)
                {
                    const char* s = (const char*) ptr;
                    if (! std::strcmp (s, "plugAsChannelInsert") || ! std::strcmp (s, "plugAsSend"))
                        return 1;
                    if (! std::strcmp (s, "receiveVstEvents") || ! std::strcmp (s, "receiveVstMidiEvent")
                        || ! std::strcmp (s, "sendVstEvents") || ! std::strcmp (s, "sendVstMidiEvent"))
                        return -1;
                }
                return 0;

            case effGetTailSize:       return (VstIntPtr) (Comp165::latencySamples() + sampleRate * 0.05);
            case effStartProcess:      return 0;
            case effStopProcess:       return 0;
            default:                   return 0;
        }
    }

    const char* paramLabel (int index) const
    {
        switch (kParamKind[index])
        {
            case kThrKind: case kOutKind: return "dB";
            case kAtkKind:  return "dB/ms";
            case kRelKind:  return "dB/s";
            case kStopKind: return Comp165::peakStopOff (params[index]) ? "" : "dBm";
            case kMixKind:  return "% wet";
            default:        return "";
        }
    }

    void formatParam (int index, char* text) const
    {
        char buf[32];
        const float v = params[index];
        switch (kParamKind[index])
        {
            case kThrKind: std::snprintf (buf, sizeof (buf), "%+.1f", Comp165::thresholdDb (v)); break;
            case kRatioKind:
            {
                const double r = Comp165::ratioOf (v);
                if (r > 1e6) std::strcpy (buf, "inf:1");
                else if (r >= 10.0) std::snprintf (buf, sizeof (buf), "%.0f:1", r);
                else std::snprintf (buf, sizeof (buf), "%.1f:1", r);
                break;
            }
            case kAtkKind:
            {
                const double a = Comp165::attackDbPerMs (v);
                std::snprintf (buf, sizeof (buf), a >= 10.0 ? "%.0f" : "%.1f", a);
                break;
            }
            case kRelKind:  std::snprintf (buf, sizeof (buf), "%.0f", Comp165::releaseDbPerS (v)); break;
            case kAutoKind: std::strcpy (buf, isOn (v) ? "On" : "Off"); break;
            case kStopKind:
                if (Comp165::peakStopOff (v)) std::strcpy (buf, "Off");
                else std::snprintf (buf, sizeof (buf), "%+.1f", Comp165::peakStopDbm (v));
                break;
            case kOutKind: std::snprintf (buf, sizeof (buf), "%+.1f", Comp165::outputDb (v)); break;
            case kMeterKind:
            {
                static const char* const names[kMeterCount] = { "Input", "Output", "Gain" };
                std::strcpy (buf, names[stepIndex (v, kMeterCount)]);
                break;
            }
            case kScKind:   std::strcpy (buf, isOn (v) ? "Int" : "Off"); break;
            case kBandKind: std::snprintf (buf, sizeof (buf), "%.0f", v * 100.0); break;
            case kMixKind:  std::snprintf (buf, sizeof (buf), "%.0f", v * 100.0); break;
            case kModeKind:
            {
                static const char* const names[kModeCount] = { "Mono", "Stereo", "Dual" };
                std::strcpy (buf, names[stepIndex (v, kModeCount)]);
                break;
            }
            case kBypassKind: std::strcpy (buf, isOn (v) ? "Bypass" : "In"); break;
            default:        buf[0] = 0; break;
        }
        copyString (text, buf, kVstMaxParamStrLen);
    }

    void setParameter (VstInt32 index, float value)
    {
        if (index < 0 || index >= kNumParams) return;
        if (! (value == value)) return;   // NaN guard
        if (value < 0.0f) value = 0.0f;
        if (value > 1.0f) value = 1.0f;
        params[index] = value;
        applyParam (index);
    }

    void applyParam (int index)
    {
        const double v = params[index];
        switch (index)
        {
            case kThreshold: unit.setThreshold (v); break;
            case kRatio:     unit.setRatio (v); break;
            case kAttack:    unit.setAttack (v); break;
            case kRelease:   unit.setRelease (v); break;
            case kAuto:      unit.setAuto (isOn (params[index])); break;
            case kStopLevel: unit.setPeakStop (v); break;
            case kOutput:    unit.setOutput (v); break;
            case kScIn:      unit.setSidechain (isOn (params[index])); break;
            case kScLow:     unit.setScLow (v); break;
            case kScMid:     unit.setScMid (v); break;
            case kScHigh:    unit.setScHigh (v); break;
            case kMix:       unit.setMix (v); break;
            case kModeSel:   unit.setMode (stepIndex (params[index], kModeCount)); break;
            default: break;     // METER is the panel's; BYPASS is applied in processReplacing
        }
    }

    void applyAllParams()
    {
        for (int i = 0; i < kNumParams; ++i)
            applyParam (i);
    }

    void prepare()
    {
        unit.prepare (sampleRate);
        bypK = (float) (1.0 - std::exp (-1.0 / (0.003 * sampleRate)));   // about 10 ms to settle
        byp = isOn (params[kBypass]) ? 1.0f : 0.0f;
        std::memset (dryLine, 0, sizeof (dryLine));
        dryPos = 0;
    }

    // BYPASS: fade one side's output to its dry input; fully bypassed, the input bit for bit.
    // Returns the crossfade state at the end so both sides can follow the same curve.
    float applyBypass (float* out, const float* dry, VstInt32 n, float start, float target) const
    {
        float b = start;
        for (VstInt32 i = 0; i < n; ++i)
        {
            b += (target - b) * bypK;
            if (std::fabs (target - b) < 1e-5f) b = target;
            if (b >= 1.0f) out[i] = dry[i];
            else           out[i] += (dry[i] - out[i]) * b;
        }
        return b;
    }

    void processReplacing (float** in, float** out, VstInt32 n)
    {
        if (n <= 0 || ! in || ! out) return;

#if TBVS_HAVE_SSE
        const unsigned int oldCsr = _mm_getcsr();
        _mm_setcsr (oldCsr | 0x8040);   // flush denormals to zero
#endif
        const int lat = Comp165::latencySamples();
        // Inputs may alias the outputs (in-place): process in chunks through scratch
        VstInt32 done = 0;
        while (done < n)
        {
            const VstInt32 chunk = (n - done) < kScratch ? (n - done) : kScratch;
            std::memcpy (inBuf[0], in[0] + done, (size_t) chunk * sizeof (float));
            std::memcpy (inBuf[1], in[1] + done, (size_t) chunk * sizeof (float));
            unit.process (inBuf[0], inBuf[1], out[0] + done, out[1] + done, (int) chunk);

            // Dry signal delayed by the latency, so BYPASS lines up with the processed sound
            for (VstInt32 i = 0; i < chunk; ++i)
                for (int c = 0; c < kNumChannels; ++c)
                {
                    float* line = dryLine[c];
                    const float x = inBuf[c][i];
                    inBuf[c][i] = line[(dryPos + kDryLen - lat) % kDryLen];
                    line[dryPos] = x;
                    if (c == kNumChannels - 1) dryPos = (dryPos + 1) % kDryLen;
                }

            const float target = isOn (params[kBypass]) ? 1.0f : 0.0f;
            if (target != byp || byp != 0.0f)
            {
                const float start = byp;
                byp = applyBypass (out[0] + done, inBuf[0], chunk, start, target);
                if (out[1] != out[0]) applyBypass (out[1] + done, inBuf[1], chunk, start, target);
            }
            done += chunk;
        }

#if TBVS_HAVE_SSE
        _mm_setcsr (oldCsr);
#endif
    }

    //==========================================================================
    enum { kScratch = 512 };

    AEffect effect;
    audioMasterCallback host;
    double sampleRate;
    float params[kNumParams];
    char programName[kVstMaxProgNameLen + 1];
    Comp165 unit;
    void* editor;
    ERect editRect;
    PresetStore presets;
    float scratch[kNumChannels][kScratch];   // processAccumulate's outputs
    float inBuf[kNumChannels][kScratch];     // processReplacing's inputs (in-place safe)
    float byp, bypK;                         // BYPASS crossfade (1 = dry)
    enum { kDryLen = 64 };                   // > the latency
    float dryLine[kNumChannels][kDryLen];
    int dryPos;
};

} // namespace

//==============================================================================
VST_EXPORT AEffect* VSTPluginMain (audioMasterCallback host)
{
    if (! host)
        return 0;
    TB165VST* plugin = new TB165VST (host);
    return plugin->getAEffect();
}

#if defined(__APPLE__)
VST_EXPORT AEffect* main_macho (audioMasterCallback host)
{
    return VSTPluginMain (host);
}
#endif
