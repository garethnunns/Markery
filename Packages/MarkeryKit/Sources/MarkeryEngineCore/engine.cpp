#include "MarkeryEngineCore.h"
#include "ltc.hpp"
#include "strip.hpp"

#include <CoreAudio/HostTime.h>
#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstring>
#include <memory>
#include <new>
#include <vector>

namespace {

constexpr auto relaxed = std::memory_order_relaxed;
constexpr auto acquire = std::memory_order_acquire;
constexpr auto release = std::memory_order_release;

struct Block {
    int64_t position;
    int frames;
    uint32_t generation;
    bool last;
    bool waits;  // the timeline stays where it is
};

struct Stem {
    std::atomic<float> gain{1};
    std::atomic<int> output{0};
    float current = 1;  // the audio thread's own, on its way to `gain`
    std::atomic<float> peaks[2]{};  // left and right
};

/// LTC's settings travel as one number, so they always change together.
uint64_t packLTC(int output, int rate, int startFrame) {
    return uint64_t(uint8_t(output + 1)) << 40 | uint64_t(rate) << 32 | uint32_t(startFrame);
}

}  // namespace

struct MKEngine {
    const int sampleRate, stemCount, outputCount;
    const uint32_t ringBlocks;
    const size_t blockSize;
    const double ticksPerFrame;
    const float step;  // how far a gain can move in a sample: 0 to 1 in 5 ms

    std::vector<float> audio;
    std::vector<Block> blocks;
    std::vector<Stem> stems;
    std::vector<Strip> strips;
    std::atomic<uint32_t> written{0}, read{0};
    std::atomic<uint32_t> generation{0};

    std::atomic<bool> playing{false};
    std::atomic<uint64_t> ltc{packLTC(-1, 1, 0)};
    std::atomic<float> ltcLevel{0.5f};

    // The audio thread's own.
    int offset = 0;
    float transport = 0;
    bool primed = false;  // a block of this generation has been played
    uint32_t playedGeneration = 0;
    int64_t position = 0;
    LTC encoder;
    bool hasStarted = false;
    float before[MK_MAX_OUTPUTS][stripFrames];  // each output as it was mixed

    // Written by the audio thread. `sequence` is odd while it does, so a
    // reader can tell it has a position and time that belong together.
    std::atomic<uint32_t> sequence{0};
    std::atomic<int64_t> shownPosition{0};
    std::atomic<uint64_t> shownTime{0};
    std::atomic<bool> shownPlaying{false};
    std::atomic<uint32_t> underruns{0};
    std::atomic<uint64_t> renders{0};
    std::atomic<float> peak{0};

    MKEngine(int rate, int stems, int outputs, int ring)
        : sampleRate(rate), stemCount(stems), outputCount(outputs), ringBlocks(uint32_t(ring)),
          blockSize(size_t(stems) * 2 * MK_BLOCK_FRAMES), ticksPerFrame(AudioGetHostClockFrequency() / rate), step(1.0f / (0.005f * float(rate))),
          audio(blockSize * size_t(ring)), blocks(size_t(ring)), stems(size_t(stems)),
          strips(size_t(outputs + 1) / 2) {
        size_t length = 1;
        while (length <= size_t(rate)) length *= 2;  // a second, and round it with a mask
        for (Strip &strip : strips)
            for (auto &line : strip.lines) line.resize(length);
    }

    float *data(uint32_t index) { return audio.data() + blockSize * (index % ringBlocks); }

    void show(uint64_t hostTime, bool isPlaying) {
        const uint32_t s = sequence.load(relaxed);
        sequence.store(s + 1, relaxed);
        // release on each, so none is seen before the odd sequence is
        shownPosition.store(position, release);
        shownTime.store(hostTime, release);
        shownPlaying.store(isPlaying, release);
        sequence.store(s + 2, release);
    }

    void mix(float *const *outputs, int at, int frames, const float *block, int ltcOutput);
    void finish(float *const *outputs, int frames, int ltcOutput);
};

/// Adds each track to its outputs, moving its gain and the transport's a
/// little each sample so nothing clicks. LTC has its output to itself: a track
/// on that pair has both sides on the other.
void MKEngine::mix(float *const *outputs, int at, int frames, const float *block, int ltcOutput) {
    const float target = playing.load(relaxed) ? 1.0f : 0.0f;
    const float from = transport;
    const float direction = target > from ? step : -step;
    auto fade = [&](int i) {
        const float value = from + direction * float(i + 1);
        return direction > 0 ? std::min(value, target) : std::max(value, target);
    };

    for (int t = 0; t < stemCount; t++) {
        Stem &stem = stems[size_t(t)];
        const float wanted = stem.gain.load(relaxed);
        const int output = stem.output.load(relaxed);
        const float *left = block + size_t(t) * 2 * MK_BLOCK_FRAMES + offset;
        const float *right = left + MK_BLOCK_FRAMES;
        for (int side = 0; side < 2; side++) {
            const float *from = side == 0 ? left : right;
            float peak = stem.peaks[side].load(relaxed);
            for (int i = 0; i < frames; i++) peak = std::max(peak, std::fabs(from[i]));
            stem.peaks[side].store(peak, relaxed);
        }
        if (output < 0 || (wanted == 0 && stem.current == 0)) {
            stem.current = wanted;
            continue;
        }
        const bool alone = ltcOutput == output || ltcOutput == output + 1;
        if (alone) {
            const int other = ltcOutput == output ? output + 1 : output;
            float *out = other < outputCount ? outputs[other] + at : nullptr;
            float gain = stem.current;
            for (int i = 0; i < frames; i++) {
                gain += std::clamp(wanted - gain, -step, step);
                const float g = gain * (from == target ? target : fade(i));
                if (out) out[i] += (left[i] + right[i]) * 0.5f * g;
            }
            stem.current = gain;
            continue;
        }
        float *outLeft = outputs[output] + at;
        float *outRight = output + 1 < outputCount ? outputs[output + 1] + at : nullptr;
        float gain = stem.current;
        const bool steady = gain == wanted && from == target;
        for (int i = 0; i < frames; i++) {
            float g = gain;
            if (!steady) {
                gain += std::clamp(wanted - gain, -step, step);
                g = gain * (from == target ? target : fade(i));
            }
            outLeft[i] += left[i] * g;
            if (outRight) outRight[i] += right[i] * g;
        }
        stem.current = gain;
    }
    if (from != target) transport = fade(frames - 1);
}

/// What each pair's strip does. It goes on while nothing plays, as a delay
/// still has some to come.
void MKEngine::finish(float *const *outputs, int frames, int ltcOutput) {
    bool copies = false;
    for (const Strip &strip : strips) copies = copies || strip.source.load(relaxed) >= 0;
    for (int done = 0; done < frames; done += stripFrames) {
        const int count = std::min(frames - done, stripFrames);
        if (copies)
            for (int o = 0; o < outputCount; o++)
                std::memcpy(before[o], outputs[o] + done, size_t(count) * sizeof(float));
        for (int p = 0; p < int(strips.size()); p++) {
            Strip &strip = strips[size_t(p)];
            float *sides[2];
            for (int side = 0; side < 2; side++) {
                const int o = p * 2 + side;
                sides[side] = o < outputCount && o != ltcOutput ? outputs[o] + done : nullptr;
            }
            const int source = strip.source.load(relaxed);
            if (source >= 0 && source != p) {
                const float *from[2];
                for (int side = 0; side < 2; side++) {
                    const int o = source * 2 + side;
                    from[side] = o < outputCount && o != ltcOutput ? before[o] : nullptr;
                }
                // one side alone, here or there, is in mono
                const bool isMono = !from[0] || !from[1];
                const bool isAlone = !sides[0] || !sides[1];
                for (int side = 0; side < 2; side++) {
                    if (!sides[side]) continue;
                    for (int i = 0; i < count; i++) {
                        if (isMono) {
                            sides[side][i] += from[0] ? from[0][i] : from[1] ? from[1][i] : 0;
                        } else if (isAlone) {
                            sides[side][i] += (from[0][i] + from[1][i]) * 0.5f;
                        } else {
                            sides[side][i] += from[side][i];
                        }
                    }
                }
            }
            strip.run(sides, count, sampleRate, step, !hasStarted);
        }
        hasStarted = true;
    }
}

MKEngine *mk_create(int sampleRate, int stems, int outputs, int ringBlocks) {
    if (sampleRate <= 0 || stems < 1 || stems > MK_MAX_STEMS || outputs < 1 || outputs > MK_MAX_OUTPUTS ||
        ringBlocks < 2)
        return nullptr;
    return new (std::nothrow) MKEngine(sampleRate, stems, outputs, ringBlocks);
}

void mk_destroy(MKEngine *e) { delete e; }

float *mk_begin_block(MKEngine *e) {
    const uint32_t written = e->written.load(relaxed);
    if (written - e->read.load(acquire) >= e->ringBlocks) return nullptr;
    return e->data(written);
}

void mk_commit_block(MKEngine *e, int64_t position, int frames, uint32_t generation, bool last) {
    const uint32_t written = e->written.load(relaxed);
    e->blocks[written % e->ringBlocks] = {position, std::clamp(frames, 0, int(MK_BLOCK_FRAMES)), generation, last, false};
    e->written.store(written + 1, release);
}

void mk_commit_wait(MKEngine *e, int64_t position, int frames, uint32_t generation) {
    const uint32_t written = e->written.load(relaxed);
    e->blocks[written % e->ringBlocks] = {
        position, std::clamp(frames, 0, int(MK_BLOCK_FRAMES)), generation, false, true};
    e->written.store(written + 1, release);
}

uint32_t mk_flush(MKEngine *e) { return e->generation.fetch_add(1, std::memory_order_acq_rel) + 1; }

void mk_set_playing(MKEngine *e, bool playing) { e->playing.store(playing, relaxed); }

void mk_set_stem_gain(MKEngine *e, int stem, float gain) {
    if (stem >= 0 && stem < e->stemCount) e->stems[size_t(stem)].gain.store(gain, relaxed);
}

// Changing output while playing jumps rather than fades.
void mk_set_stem_output(MKEngine *e, int stem, int output) {
    if (stem >= 0 && stem < e->stemCount)
        e->stems[size_t(stem)].output.store(output < e->outputCount ? std::max(output, -1) : -1, relaxed);
}

void mk_set_ltc(MKEngine *e, int output, int rate, int startFrame, float level) {
    e->ltcLevel.store(level, relaxed);
    e->ltc.store(
        packLTC(output < e->outputCount ? std::max(output, -1) : -1, std::clamp(rate, 0, 3), std::max(startFrame, 0)),
        relaxed);
}

static Strip *strip(MKEngine *e, int pair) {
    return pair >= 0 && pair < int(e->strips.size()) ? &e->strips[size_t(pair)] : nullptr;
}

void mk_set_output_level(MKEngine *e, int pair, float level) {
    if (Strip *s = strip(e, pair)) s->level.store(level, relaxed);
}

void mk_set_output_delay(MKEngine *e, int pair, int frames) {
    if (Strip *s = strip(e, pair)) s->delay.store(std::clamp(frames, 0, e->sampleRate), relaxed);
}

// Changing this while playing jumps rather than fades.
void mk_set_output_source(MKEngine *e, int pair, int source) {
    if (Strip *s = strip(e, pair)) s->source.store(strip(e, source) ? source : -1, relaxed);
}

void mk_set_output_band(MKEngine *e, int pair, int band, float frequency, float gain, float q) {
    Strip *s = strip(e, pair);
    if (!s || band < 0 || band >= MK_BANDS) return;
    s->bands[band].frequency.store(std::clamp(frequency, 10.0f, 24000.0f), relaxed);
    s->bands[band].gain.store(std::clamp(gain, -24.0f, 24.0f), relaxed);
    s->bands[band].q.store(std::clamp(q, 0.1f, 20.0f), relaxed);
}

void mk_set_output_band_bell(MKEngine *e, int pair, int band, bool bell) {
    Strip *s = strip(e, pair);
    if (s && band >= 0 && band < MK_BANDS) s->bands[band].bell.store(bell, relaxed);
}

double mk_band_response(int sampleRate, int band, double frequency, double gain, double q, double at) {
    const Coefficients c = design(band, sampleRate, frequency, gain, q);
    const double w = 2 * M_PI * at / sampleRate;
    auto size = [&](double x, double y, double z) {
        return std::hypot(x + y * std::cos(w) + z * std::cos(2 * w), y * std::sin(w) + z * std::sin(2 * w));
    };
    return 20 * std::log10(size(c.b0, c.b1, c.b2) / size(1, c.a1, c.a2));
}

MKStatus mk_status(MKEngine *e) {
    MKStatus s{};
    for (;;) {
        const uint32_t before = e->sequence.load(acquire);
        s.position = e->shownPosition.load(acquire);
        s.hostTime = e->shownTime.load(acquire);
        s.playing = e->shownPlaying.load(acquire);
        if (!(before & 1) && e->sequence.load(relaxed) == before) break;
    }
    s.underruns = e->underruns.load(relaxed);
    s.renders = e->renders.load(relaxed);
    s.peak = e->peak.load(relaxed);
    return s;
}

float mk_take_peak(MKEngine *e) { return e->peak.exchange(0, relaxed); }

float mk_take_stem_peak(MKEngine *e, int stem, int side) {
    if (stem < 0 || stem >= e->stemCount || side < 0 || side > 1) return 0;
    return e->stems[size_t(stem)].peaks[side].exchange(0, relaxed);
}

void mk_render(MKEngine *e, float *const *outputs, int frames, uint64_t hostTime) {
    for (int o = 0; o < e->outputCount; o++) std::memset(outputs[o], 0, size_t(frames) * sizeof(float));

    const uint32_t generation = e->generation.load(acquire);
    if (generation != e->playedGeneration) {
        e->playedGeneration = generation;
        e->primed = false;
        e->offset = 0;
        e->transport = 0;  // fades in from the new place
    }

    const uint64_t ltc = e->ltc.load(relaxed);
    const int ltcOutput = int(ltc >> 40 & 0xFF) - 1, ltcRate = int(ltc >> 32 & 0xFF), ltcStart = int(uint32_t(ltc));
    const float ltcLevel = e->ltcLevel.load(relaxed);

    int done = 0;
    bool shown = false;
    while (done < frames) {
        // Blocks from before a jump go even while stopped, or the ring would
        // stay full of them and the feeder could never put in the new ones.
        uint32_t read = e->read.load(relaxed);
        const uint32_t written = e->written.load(acquire);
        while (read != written && e->blocks[read % e->ringBlocks].generation != generation) read++;
        e->read.store(read, release);

        if (read != written && !e->primed) {
            e->primed = true;
            e->position = e->blocks[read % e->ringBlocks].position;
        }
        if (!e->playing.load(relaxed) && e->transport == 0) break;
        if (read == written) {
            // Waiting for the first block after a jump is expected.
            if (e->primed) e->underruns.fetch_add(1, relaxed);
            break;
        }

        const Block &block = e->blocks[read % e->ringBlocks];
        const int count = std::min(frames - done, block.frames - e->offset);
        const int64_t position = block.position + (block.waits ? 0 : e->offset);
        if (count > 0) {
            e->position = position;
            if (!shown && !block.waits) {
                // done is 0 here unless a count-in has just ended
                e->show(hostTime + uint64_t(double(done) * e->ticksPerFrame), true);
                shown = true;
            }
            e->mix(outputs, done, count, e->data(read), ltcOutput);
            if (ltcOutput >= 0 && !block.waits) {
                float *out = outputs[ltcOutput] + done;
                for (int i = 0; i < count; i++)
                    out[i] += ltcLevel * e->encoder.at(position + i, e->sampleRate, ltcRate, ltcStart);
            }
            done += count;
            e->offset += count;
            e->position = position + (block.waits ? 0 : count);
        }
        if (e->offset >= block.frames) {
            const bool last = block.last;
            e->offset = 0;
            e->read.store(read + 1, release);
            if (last) {
                e->playing.store(false, relaxed);
                e->transport = 0;
                e->primed = false;
                break;
            }
        }
    }
    if (!shown) e->show(hostTime, false);
    e->finish(outputs, frames, ltcOutput);

    float peak = e->peak.load(relaxed);
    for (int o = 0; o < e->outputCount; o++)
        for (int i = 0; i < frames; i++) peak = std::max(peak, std::fabs(outputs[o][i]));
    e->peak.store(peak, relaxed);
    e->renders.fetch_add(1, relaxed);
}
