// The part of Markery that runs on the audio thread, as plain C so Swift can
// reach it. Three threads meet here:
//
//   the feeder   reads files and fills blocks (mk_begin_block, mk_commit_block)
//   the audio    takes blocks, mixes them and makes LTC (mk_render)
//   any other    moves faders and reads where it is (everything else)
//
// A block says where on the timeline it is, so a loop or a jump is only
// blocks whose positions aren't in a row: the audio thread needn't know.
#pragma once
#include <CoreAudio/CoreAudio.h>
#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

enum { MK_BLOCK_FRAMES = 512, MK_MAX_STEMS = 64, MK_MAX_OUTPUTS = 128, MK_BANDS = 4 };

typedef struct MKEngine MKEngine;
typedef struct MKOutput MKOutput;

/// Tracks are stereo. `ringBlocks` is how far ahead the feeder can read.
MKEngine *_Nullable mk_create(int sampleRate, int stems, int outputs, int ringBlocks);
/// Only once its output is closed and its feeder has stopped.
void mk_destroy(MKEngine *_Nonnull engine);

// The feeder -----------------------------------------------------------------

/// The next block to fill, or null while the ring is full: MK_BLOCK_FRAMES of
/// track 0's left, then its right, then track 1's left, and so on.
float *_Nullable mk_begin_block(MKEngine *_Nonnull engine);
/// `last` stops playback once the block has played.
void mk_commit_block(MKEngine *_Nonnull engine, int64_t position, int frames, uint32_t generation, bool last);
/// A block that's heard while the timeline waits at `position`, for a count-in:
/// it isn't playing yet, and there's no LTC.
void mk_commit_wait(MKEngine *_Nonnull engine, int64_t position, int frames, uint32_t generation);

// Any thread -----------------------------------------------------------------

/// Drops the blocks committed with an earlier generation, for a jump.
/// Returns the generation to commit the new ones with.
uint32_t mk_flush(MKEngine *_Nonnull engine);
void mk_set_playing(MKEngine *_Nonnull engine, bool playing);
void mk_set_stem_gain(MKEngine *_Nonnull engine, int stem, float gain);
/// The first of the pair of outputs a track plays on, from 0, or -1 for none.
void mk_set_stem_output(MKEngine *_Nonnull engine, int stem, int output);
/// LTC on one output (-1 for none), with nothing else on it: a track on that
/// pair plays both its sides on the other. It counts so that the timeline's 0 is
/// `startFrame`.
/// `rate` is 0 to 3: 24, 25, 29.97 drop, 30.
void mk_set_ltc(MKEngine *_Nonnull engine, int output, int rate, int startFrame, float level);

// What's done to a pair of outputs, from 0 for the first two. LTC is never
// touched by any of it.

/// Louder or quieter, once all else is done to it.
void mk_set_output_level(MKEngine *_Nonnull engine, int pair, float level);
/// In samples, up to a second.
void mk_set_output_delay(MKEngine *_Nonnull engine, int pair, int frames);
/// Adds what the tracks play on another pair, before that one's EQ, delay and
/// level, or -1 for none.
void mk_set_output_source(MKEngine *_Nonnull engine, int pair, int source);
/// Its EQ: band 0 is a low shelf, 1 and 2 are bells and 3 is a high shelf.
/// `gain` is in dB.
void mk_set_output_band(MKEngine *_Nonnull engine, int pair, int band, float frequency, float gain, float q);
/// Makes a shelf a bell, or puts it back.
void mk_set_output_band_bell(MKEngine *_Nonnull engine, int pair, int band, bool bell);
/// How much a band changes a frequency, in dB, to draw it. A shelf that's been
/// made a bell is band 1.
double mk_band_response(int sampleRate, int band, double frequency, double gain, double q, double at);

typedef struct {
    /// Where the timeline is at `hostTime`, in samples.
    int64_t position;
    uint64_t hostTime;
    bool playing;
    /// Times the ring ran dry while playing: each one was heard.
    uint32_t underruns;
    uint64_t renders;
    /// The loudest sample since the last mk_take_peak.
    float peak;
} MKStatus;
MKStatus mk_status(MKEngine *_Nonnull engine);
float mk_take_peak(MKEngine *_Nonnull engine);
/// The same for one side of a stem, 0 or 1, before its gain, so for a muted one
/// too.
float mk_take_stem_peak(MKEngine *_Nonnull engine, int stem, int side);

// The audio thread -----------------------------------------------------------

/// Fills `frames` of each output. `hostTime` is when the first will be heard.
void mk_render(MKEngine *_Nonnull engine, float *_Nonnull const *_Nonnull outputs, int frames, uint64_t hostTime);

// Core Audio -----------------------------------------------------------------

/// Plays the engine on a device. `muted` runs all of it and then plays silence.
MKOutput *_Nullable mk_output_open(
    MKEngine *_Nonnull engine, AudioDeviceID device, bool muted, OSStatus *_Nonnull error);
void mk_output_close(MKOutput *_Nonnull output);

typedef struct {
    /// Core Audio said a render took too long.
    uint32_t overloads;
    /// The device's clock jumped between two renders.
    uint32_t skips;
    /// The longest a render has taken, as a part of the time it had.
    float worstLoad;
} MKOutputStatus;
MKOutputStatus mk_output_status(MKOutput *_Nonnull output);

// NDI, on any thread but the audio's -----------------------------------------

typedef struct MKNDISender MKNDISender;

/// Loads NDI's library, if it's installed. It takes a moment the first time.
bool mk_ndi_load(void);
/// Null without the library.
MKNDISender *_Nullable mk_ndi_create(const char *_Nonnull name);
void mk_ndi_destroy(MKNDISender *_Nonnull sender);
/// How many are showing it.
int mk_ndi_watchers(MKNDISender *_Nonnull sender);
/// A picture of four bytes a pixel: blue, green, red, and one that's ignored.
/// It has finished with them once it returns.
void mk_ndi_send(
    MKNDISender *_Nonnull sender, const uint8_t *_Nonnull pixels, int width, int height, int stride, int rate);

#ifdef __cplusplus
}
#endif
