// Linear timecode, worked out from the position alone: nothing is carried
// from one sample to the next but a cache, so a jump or a loop is right from
// its first sample.
#pragma once
#include <algorithm>
#include <cstdint>

struct LTC {
    struct Rate {
        int64_t numerator, denominator;
        int nominal;
        bool drop;
        int64_t perDay;
    };

    static const Rate &rate(int index) {
        static constexpr Rate rates[] = {
            {24, 1, 24, false, 24 * 86400},
            {25, 1, 25, false, 25 * 86400},
            {30000, 1001, 30, true, 2589408},
            {30, 1, 30, false, 30 * 86400},
        };
        return rates[index];
    }

    /// The signal at a position, from -1 to 1.
    float at(int64_t position, int sampleRate, int rateIndex, int startFrame) {
        const Rate &r = rate(rateIndex);
        // Counted in halves of a bit, 160 to a frame, in whole numbers: a day
        // at 192 kHz is still well inside 64 bits.
        const int64_t step = r.numerator * 160;
        const int64_t scale = int64_t(sampleRate) * r.denominator;
        const int64_t scaled = position * step;
        const int64_t half = scaled / scale;
        const int64_t frame = half / 160 + startFrame;
        if (frame != cachedFrame || rateIndex != cachedRate) encode(frame, rateIndex);

        // SMPTE 12M has each edge take 40 microseconds, give or take 10.
        const float since = float(scaled % scale) / float(step);
        const float rise = std::max(1.0f, float(sampleRate) * 40e-6f);
        const int index = int(half % 160);
        const float from = levels[index], to = levels[index + 1];
        return from + (to - from) * std::min(1.0f, since / rise);
    }

private:
    int64_t cachedFrame = -1;
    int cachedRate = -1;
    /// The level before the frame, then after each half bit's edge.
    float levels[161] = {};

    void encode(int64_t frame, int rateIndex) {
        cachedFrame = frame;
        cachedRate = rateIndex;
        const Rate &r = rate(rateIndex);

        int64_t n = frame % r.perDay;
        if (r.drop) {
            const int64_t tens = n / 17982, rest = n % 17982;
            n += 18 * tens + (rest >= 2 ? 2 * ((rest - 2) / 1798) : 0);
        }
        const int f = int(n % r.nominal);
        const int64_t total = n / r.nominal;
        const int s = int(total % 60), m = int(total / 60 % 60), h = int(total / 3600);

        bool bits[80] = {};
        auto put = [&](int at, int count, int value) {
            for (int i = 0; i < count; i++) bits[at + i] = (value >> i) & 1;
        };
        put(0, 4, f % 10);
        put(8, 2, f / 10);
        bits[10] = r.drop;
        put(16, 4, s % 10);
        put(24, 3, s / 10);
        put(32, 4, m % 10);
        put(40, 3, m / 10);
        put(48, 4, h % 10);
        put(56, 2, h / 10);
        put(64, 16, 0xBFFC);  // the sync word, 0011111111111101

        // One bit keeps the number of ones even, so each frame starts the
        // same way up: 59 at 25 fps, 27 at the rest.
        int ones = 0;
        for (bool bit : bits) ones += bit;
        if (ones % 2) bits[r.nominal == 25 ? 59 : 27] = true;

        float level = -1;
        levels[0] = level;
        for (int i = 0; i < 80; i++) {
            level = -level;
            levels[i * 2 + 1] = level;
            if (bits[i]) level = -level;
            levels[i * 2 + 2] = level;
        }
    }
};
