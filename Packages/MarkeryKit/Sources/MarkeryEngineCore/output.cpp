// Playing the engine on a Core Audio device, straight from its IOProc.
#include "MarkeryEngineCore.h"

#include <CoreAudio/HostTime.h>
#include <algorithm>
#include <atomic>
#include <cmath>
#include <vector>

struct MKOutput {
    MKEngine *engine;
    AudioDeviceID device;
    AudioDeviceIOProcID proc = nullptr;
    int channels;
    bool muted;
    double ticksPerFrame;
    std::vector<float> scratch;
    std::vector<float *> planes;
    int scratchFrames;
    double expected = -1;  // the audio thread's own
    std::atomic<uint32_t> overloads{0}, skips{0};
    std::atomic<float> worstLoad{0};
};

namespace {

const AudioObjectPropertyAddress overloadAddress = {
    kAudioDeviceProcessorOverload, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};

OSStatus overloaded(AudioObjectID, UInt32, const AudioObjectPropertyAddress *, void *context) {
    static_cast<MKOutput *>(context)->overloads.fetch_add(1, std::memory_order_relaxed);
    return noErr;
}

OSStatus play(AudioDeviceID, const AudioTimeStamp *, const AudioBufferList *, const AudioTimeStamp *,
    AudioBufferList *out, const AudioTimeStamp *when, void *context) {
    MKOutput &o = *static_cast<MKOutput *>(context);
    const uint64_t began = AudioGetCurrentHostTime();
    if (out->mNumberBuffers == 0 || out->mBuffers[0].mNumberChannels == 0) return noErr;
    const int frames = int(out->mBuffers[0].mDataByteSize / (sizeof(float) * out->mBuffers[0].mNumberChannels));

    if (when->mFlags & kAudioTimeStampSampleTimeValid) {
        if (o.expected >= 0 && std::fabs(when->mSampleTime - o.expected) > 1)
            o.skips.fetch_add(1, std::memory_order_relaxed);
        o.expected = when->mSampleTime + frames;
    }

    for (int done = 0; done < frames;) {
        const int count = std::min(frames - done, o.scratchFrames);
        mk_render(o.engine, o.planes.data(), count, when->mHostTime + uint64_t(double(done) * o.ticksPerFrame));
        int channel = 0;
        for (UInt32 b = 0; b < out->mNumberBuffers; b++) {
            AudioBuffer &buffer = out->mBuffers[b];
            const int width = int(buffer.mNumberChannels);
            float *to = static_cast<float *>(buffer.mData) + size_t(done) * size_t(width);
            for (int c = 0; c < width; c++, channel++) {
                const float *from = channel < o.channels && !o.muted ? o.planes[size_t(channel)] : nullptr;
                for (int i = 0; i < count; i++) to[i * width + c] = from ? from[i] : 0;
            }
        }
        done += count;
    }

    const double had = double(frames) * o.ticksPerFrame;
    const float load = float(double(AudioGetCurrentHostTime() - began) / had);
    if (load > o.worstLoad.load(std::memory_order_relaxed)) o.worstLoad.store(load, std::memory_order_relaxed);
    return noErr;
}

}  // namespace

MKOutput *mk_output_open(MKEngine *engine, AudioDeviceID device, bool muted, OSStatus *error) {
    AudioObjectPropertyAddress address = {
        kAudioDevicePropertyStreamConfiguration, kAudioObjectPropertyScopeOutput, kAudioObjectPropertyElementMain};
    UInt32 size = 0;
    if ((*error = AudioObjectGetPropertyDataSize(device, &address, 0, nullptr, &size))) return nullptr;
    std::vector<uint8_t> storage(std::max<size_t>(size, sizeof(AudioBufferList)));
    auto *list = reinterpret_cast<AudioBufferList *>(storage.data());
    if ((*error = AudioObjectGetPropertyData(device, &address, 0, nullptr, &size, list))) return nullptr;
    int channels = 0;
    for (UInt32 i = 0; i < list->mNumberBuffers; i++) channels += int(list->mBuffers[i].mNumberChannels);

    Float64 rate = 0;
    size = sizeof(rate);
    address.mSelector = kAudioDevicePropertyNominalSampleRate;
    address.mScope = kAudioObjectPropertyScopeGlobal;
    if ((*error = AudioObjectGetPropertyData(device, &address, 0, nullptr, &size, &rate))) return nullptr;

    // The engine writes all of its outputs, more than the device has or not.
    const int planes = std::max(channels, int(MK_MAX_OUTPUTS));
    auto *o = new MKOutput{engine, device};
    o->channels = channels;
    o->muted = muted;
    o->ticksPerFrame = AudioGetHostClockFrequency() / rate;
    o->scratchFrames = 4096;
    o->scratch.resize(size_t(planes) * size_t(o->scratchFrames));
    for (int c = 0; c < planes; c++) o->planes.push_back(o->scratch.data() + size_t(c) * size_t(o->scratchFrames));

    AudioObjectAddPropertyListener(device, &overloadAddress, overloaded, o);
    *error = AudioDeviceCreateIOProcID(device, play, o, &o->proc);
    if (!*error) *error = AudioDeviceStart(device, o->proc);
    if (*error) {
        mk_output_close(o);
        return nullptr;
    }
    return o;
}

void mk_output_close(MKOutput *o) {
    if (o->proc) {
        // From another thread, stopping waits for a render under way.
        AudioDeviceStop(o->device, o->proc);
        AudioDeviceDestroyIOProcID(o->device, o->proc);
    }
    AudioObjectRemovePropertyListener(o->device, &overloadAddress, overloaded, o);
    delete o;
}

MKOutputStatus mk_output_status(MKOutput *o) {
    return {o->overloads.load(std::memory_order_relaxed), o->skips.load(std::memory_order_relaxed),
        o->worstLoad.load(std::memory_order_relaxed)};
}
