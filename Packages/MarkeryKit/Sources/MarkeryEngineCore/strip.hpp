// What's done to a pair of outputs once the stems are mixed: EQ, then delay,
// then level. Any thread sets it, and the audio thread moves towards what's
// been set a little at a time, so nothing clicks.
#pragma once
#include "MarkeryEngineCore.h"

#include <algorithm>
#include <atomic>
#include <cmath>
#include <vector>

namespace {

/// How many samples are done at a time: the EQ moves once in each.
constexpr int stripFrames = 32;

struct Coefficients {
    double b0, b1, b2, a1, a2;
};

/// A low shelf, two bells and a high shelf, from Robert Bristow-Johnson's EQ
/// cookbook. At 0 dB each is exactly nothing.
inline Coefficients design(int band, double rate, double frequency, double gain, double q) {
    const double a = std::pow(10, gain / 40), w = 2 * M_PI * std::clamp(frequency, 10.0, rate * 0.45) / rate;
    const double c = std::cos(w), alpha = std::sin(w) / (2 * std::clamp(q, 0.1, 20.0));
    double b0, b1, b2, a0, a1, a2;
    if (band == 1 || band == 2) {
        b0 = 1 + alpha * a, b1 = -2 * c, b2 = 1 - alpha * a;
        a0 = 1 + alpha / a, a1 = -2 * c, a2 = 1 - alpha / a;
    } else {
        // a high shelf is a low one with its cosine the other way round
        const double s = band == 0 ? 1 : -1, k = s * c, r = 2 * std::sqrt(a) * alpha;
        b0 = a * ((a + 1) - (a - 1) * k + r), b1 = s * 2 * a * ((a - 1) - (a + 1) * k);
        b2 = a * ((a + 1) - (a - 1) * k - r);
        a0 = (a + 1) + (a - 1) * k + r, a1 = s * -2 * ((a - 1) + (a + 1) * k), a2 = (a + 1) + (a - 1) * k - r;
    }
    return {b0 / a0, b1 / a0, b2 / a0, a1 / a0, a2 / a0};
}

struct Band {
    std::atomic<float> frequency{1000}, gain{0}, q{0.7f};
    std::atomic<bool> bell{false};
    // the audio thread's own from here
    double f = 1000, g = 0, w = 0.7;
    bool isBell = false;
    Coefficients c{1, 0, 0, 0, 0};
    double state[2][2] = {};

    void move(int index, double rate, bool atOnce) {
        const double toF = frequency.load(std::memory_order_relaxed), toW = q.load(std::memory_order_relaxed);
        const bool toBell = bell.load(std::memory_order_relaxed);
        double toG = gain.load(std::memory_order_relaxed);
        if (isBell != toBell) {
            // by way of nothing at all, where they're both the same
            if (atOnce || (g == 0 && isQuiet())) {
                isBell = toBell;
            } else {
                toG = 0;
            }
        }
        if (f == toF && g == toG && w == toW) return;
        if (atOnce || (g == 0 && isQuiet())) {
            // nobody can hear these move
            f = toF, w = toW;
        } else {
            f = std::clamp(toF, f * 0.97, f * 1.03), w = std::clamp(toW, w * 0.97, w * 1.03);
        }
        g = atOnce ? toG : std::clamp(toG, g - 0.5, g + 0.5);
        c = design(isBell ? 1 : index, rate, f, g, w);
    }

    bool isQuiet() const {
        return std::fabs(state[0][0]) + std::fabs(state[0][1]) + std::fabs(state[1][0]) + std::fabs(state[1][1]) < 1e-9;
    }

    void run(float *samples, int frames, int side) {
        double one = state[side][0], two = state[side][1];
        for (int i = 0; i < frames; i++) {
            const double in = samples[i], out = c.b0 * in + one;
            one = c.b1 * in - c.a1 * out + two;
            two = c.b2 * in - c.a2 * out;
            samples[i] = float(out);
        }
        // numbers too small to hear are slow to work with
        state[side][0] = std::fabs(one) < 1e-15 ? 0 : one;
        state[side][1] = std::fabs(two) < 1e-15 ? 0 : two;
    }
};

struct Strip {
    std::atomic<float> level{1};
    std::atomic<int> delay{0};
    std::atomic<int> source{-1};
    Band bands[MK_BANDS];

    // the audio thread's own from here
    float current = 1;
    int from = 0, to = 0;  // delays, in samples
    float across = 1;      // how far it's got from one to the other
    std::vector<float> lines[2];
    uint32_t at = 0;

    /// Up to `stripFrames` of the pair. A side that's null is left alone.
    void run(float *const *sides, int frames, double rate, float step, bool atOnce) {
        const float wanted = level.load(std::memory_order_relaxed);
        const int late = delay.load(std::memory_order_relaxed);
        if (atOnce) {
            current = wanted;
            from = to = late;
            across = 1;
        } else if (across >= 1 && late != to) {
            from = to;
            to = late;
            across = 0;
        }
        for (int b = 0; b < MK_BANDS; b++) {
            bands[b].move(b, rate, atOnce);
            if (bands[b].g == 0 && bands[b].isQuiet()) continue;
            for (int side = 0; side < 2; side++)
                if (sides[side]) bands[b].run(sides[side], frames, side);
        }

        const uint32_t mask = uint32_t(lines[0].size()) - 1;
        const float gain = current, mixed = across;
        for (int side = 0; side < 2; side++) {
            float *out = sides[side], *line = lines[side].data();
            float g = gain, x = mixed;
            for (int i = 0; i < frames; i++) {
                const uint32_t now = at + uint32_t(i);
                // kept even while there's no delay, for when there is
                line[now & mask] = out ? out[i] : 0;
                float value = line[(now - uint32_t(to)) & mask];
                if (x < 1) {
                    value = value * x + line[(now - uint32_t(from)) & mask] * (1 - x);
                    x = std::min(1.0f, x + step);
                }
                g += std::clamp(wanted - g, -step, step);
                if (out) out[i] = value * g;
            }
            current = g;
            across = x;
        }
        at += uint32_t(frames);
    }
};

}  // namespace
