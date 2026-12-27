#ifndef CAUDIO_ENGINE_H
#define CAUDIO_ENGINE_H

#include <CoreAudio/CoreAudio.h>
#include <stdbool.h>
#include <stdint.h>

// Only the callback spells out which pointers may be null, to match Core Audio's own type for it.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wnullability-completeness"

#ifdef __cplusplus
extern "C" {
#endif

/// Most filters the engine can run. The app keeps every band layout loaded at once, so that
/// changing layout is a cross-fade rather than a rebuild.
#define EQ_MAX_FILTERS 96

typedef struct eq_engine eq_engine;

eq_engine *eq_create(void);
void eq_destroy(eq_engine *e);

/// Describe a filter. Call before eq_prepare, never while audio is running.
void eq_define_filter(eq_engine *e, int index, double frequency, double q);

/// Set the sample rate and clear all memory of earlier sound. Never call while audio is running.
void eq_prepare(eq_engine *e, double sample_rate);
double eq_sample_rate(const eq_engine *e);

// Controls. Safe from any thread at any time; the audio thread glides to each new value.
void eq_set_filter_gain(eq_engine *e, int index, float db);
void eq_set_preamp(eq_engine *e, float db);
void eq_set_bypass(eq_engine *e, bool bypass);
/// Auto Level: the most it may turn the equalised sound down, in dB. 0 switches it off. It acts only
/// when the sound would really go over full scale, and only by as much as that needs.
void eq_set_auto_level(eq_engine *e, float most_db);
/// While off, the engine listens and analyses but sends silence to the output.
void eq_set_output_enabled(eq_engine *e, bool enabled);
/// Which pair of output channels carries the sound (0-based). Set before starting.
void eq_set_output_channels(eq_engine *e, int left, int right);

/// The whole signal path: vocals, preamp, filters, peak limiter. in and out may be the same buffers.
void eq_process(eq_engine *e, const float *in_l, const float *in_r, float *out_l, float *out_r, int frames);

/// The Core Audio callback; client is the eq_engine. Reads the last input buffer (the tap).
OSStatus eq_io_proc(AudioObjectID device, const AudioTimeStamp *_Nonnull now, const AudioBufferList *_Nonnull input,
                    const AudioTimeStamp *_Nonnull input_time, AudioBufferList *_Nonnull output,
                    const AudioTimeStamp *_Nonnull output_time, void *_Nullable client);

// Vocals: macOS's own voice isolation, ahead of everything else, or on the way to the display alone.

/// -1 takes the voice out, 0 leaves the sound alone, 1 leaves only the voice; anything between is part way.
/// At 0 the sound does not go through it at all, so there is no change and no delay.
void eq_set_vocals(eq_engine *e, float amount);
/// When true, eq_set_vocals changes only what the display reads. The sound carries on as if it were 0, with no
/// delay, and the display follows a moment behind.
void eq_set_vocals_shown_only(eq_engine *e, bool shown_only);
/// Gets the voice isolation ready at the current sample rate. Until then eq_set_vocals has no effect. Takes a
/// moment, so never call it on the audio thread; safe while audio is running, but not alongside eq_prepare,
/// which puts it away again. False if macOS cannot provide it.
bool eq_load_vocals(eq_engine *e);
/// Delay the voice isolation is adding to the sound at this moment, in seconds. 0 when it is not in use.
double eq_vocals_delay(const eq_engine *e);

// What the display reads.
typedef enum { EQ_HISTORY_INPUT = 0, EQ_HISTORY_OUTPUT = 1 } eq_history;

/// Total frames processed since the engine was created.
uint64_t eq_frames(const eq_engine *e);
/// Copies the newest frames (oldest first), padding with silence at the start if there are too few.
void eq_read_history(const eq_engine *e, eq_history which, float *left, float *right, int frames);
/// True once any sample that is not exactly zero has arrived since eq_prepare.
bool eq_heard_sound(const eq_engine *e);
/// Lowest limiter gain since the last call (1 = untouched). Reading resets it.
float eq_take_limiter_gain(eq_engine *e);
/// How far Auto Level is turning the sound down at this moment, in dB (0 or more).
float eq_auto_reduction(const eq_engine *e);
/// Share of the available time the callback is using, 0...1.
float eq_load(const eq_engine *e);
/// Delay the limiter's look-ahead adds, in frames.
int eq_latency(const eq_engine *e);

#ifdef __cplusplus
}
#endif
#pragma clang diagnostic pop
#endif
