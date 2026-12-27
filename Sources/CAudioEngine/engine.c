// The real-time signal path. Nothing in eq_process or eq_io_proc allocates, locks or calls out, except to
// macOS's voice isolation while Vocals is in use.
#include "CAudioEngine.h"

#include <AudioToolbox/AudioToolbox.h>
#include <mach/mach_time.h>
#include <math.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

#define HISTORY_FRAMES (1u << 18)
#define HISTORY_MASK (HISTORY_FRAMES - 1u)
#define BLOCK 32
#define MAX_LOOKAHEAD 512
#define SCRATCH 4096
#define VOICE_RING (1u << 16)              // enough for a third of a second at 192 kHz
#define VOICE_MASK (VOICE_RING - 1u)

typedef struct {
    double frequency, q;
    bool usable;              // false when the frequency is too close to half the sample rate
    double cosw, alpha;
    double gain_db;           // where the glide has got to
    double b0, b1, b2, a1, a2;
    double z1[2], z2[2];
    bool active;
} filter;

// macOS's voice isolation. It answers late, so the original is delayed to match and the two are mixed here,
// which lets the amount glide and gives the display an original that lines up with the result.
typedef struct {
    AudioUnit unit;
    int late;                              // frames
    float *ring[4];                        // what it was given and the original, waiting for the answer
    uint32_t at;
    double time;
    const float *feed[2];                  // what the unit reads during a render
    // Owned by the audio thread.
    bool running;
    bool shown_only;                       // working on a copy for the display, not on the sound
    double settle;                         // frames before the answer can be trusted
    double linger;                         // frames to stay in use after returning to normal
    double blend, amount;                  // 0...1 into the path, and the gliding control
    float voice[2][SCRATCH], out[2][SCRATCH], original[2][SCRATCH];
} voice_stage;

struct eq_engine {
    double sample_rate;
    _Atomic(voice_stage *) voice;
    _Atomic float vocals;
    _Atomic float vocals_delay;
    _Atomic bool vocals_shown_only;
    filter filters[EQ_MAX_FILTERS];
    int filter_count;

    // Controls, written by the app.
    _Atomic float target_db[EQ_MAX_FILTERS];
    _Atomic float preamp_db;
    _Atomic float auto_most_db;
    _Atomic bool bypass;
    _Atomic bool output_enabled;
    _Atomic int out_left, out_right;

    // Glides, owned by the audio thread.
    double glide;             // per block
    double preamp, wet, level;
    double auto_db;           // what Auto Level is taking off
    double auto_hold;         // seconds left before it may ease back
    double ramp;              // largest change of wet or level per sample

    // Look-ahead limiter.
    int look;
    int pos;
    float delay[2][MAX_LOOKAHEAD];
    double window[MAX_LOOKAHEAD];
    double window_sum;
    int window_busy;          // entries in window that are not zero
    double envelope, release;
    // Falling queue that yields the largest reduction over the look-ahead.
    double queue_value[MAX_LOOKAHEAD + 2];
    uint64_t queue_time[MAX_LOOKAHEAD + 2];
    int queue_head, queue_size;
    uint64_t clock;

    // For the display.
    float *history[2][2];
    _Atomic uint64_t frames;
    _Atomic bool heard;
    _Atomic float limiter_gain;
    _Atomic float auto_reduction;
    _Atomic float load;
    double ticks_to_seconds;

    float scratch[4][SCRATCH];
    float original[2][SCRATCH], finished[2][SCRATCH];
};

static void free_voice(voice_stage *v) {
    if (!v) return;
    if (v->unit) { AudioUnitUninitialize(v->unit); AudioComponentInstanceDispose(v->unit); }
    for (int c = 0; c < 4; c++) free(v->ring[c]);
    free(v);
}

eq_engine *eq_create(void) {
    eq_engine *e = calloc(1, sizeof(eq_engine));
    if (!e) return NULL;
    for (int s = 0; s < 2; s++)
        for (int c = 0; c < 2; c++) {
            e->history[s][c] = calloc(HISTORY_FRAMES, sizeof(float));
            if (!e->history[s][c]) { eq_destroy(e); return NULL; }
        }
    mach_timebase_info_data_t tb;
    mach_timebase_info(&tb);
    e->ticks_to_seconds = (double)tb.numer / tb.denom * 1e-9;
    atomic_store(&e->out_left, 0);
    atomic_store(&e->out_right, 1);
    atomic_store(&e->limiter_gain, 1.0f);
    eq_prepare(e, 48000);
    return e;
}

void eq_destroy(eq_engine *e) {
    if (!e) return;
    free_voice(atomic_exchange(&e->voice, NULL));
    for (int s = 0; s < 2; s++) for (int c = 0; c < 2; c++) free(e->history[s][c]);
    free(e);
}

void eq_define_filter(eq_engine *e, int index, double frequency, double q) {
    if (index < 0 || index >= EQ_MAX_FILTERS) return;
    e->filters[index].frequency = frequency;
    e->filters[index].q = q;
    if (index >= e->filter_count) e->filter_count = index + 1;
}

static void set_coefficients(filter *f) {
    double a = pow(10.0, f->gain_db / 40.0);
    double a0 = 1.0 + f->alpha / a;
    f->b0 = (1.0 + f->alpha * a) / a0;
    f->b1 = -2.0 * f->cosw / a0;
    f->b2 = (1.0 - f->alpha * a) / a0;
    f->a1 = f->b1;
    f->a2 = (1.0 - f->alpha / a) / a0;
}

void eq_prepare(eq_engine *e, double sample_rate) {
    if (!(sample_rate > 0)) sample_rate = 48000;
    free_voice(atomic_exchange(&e->voice, NULL));
    atomic_store(&e->vocals_delay, 0.0f);
    e->sample_rate = sample_rate;
    for (int i = 0; i < e->filter_count; i++) {
        filter *f = &e->filters[i];
        f->usable = f->frequency > 0 && f->frequency < sample_rate * 0.47;
        double w = 2.0 * M_PI * f->frequency / sample_rate;
        f->cosw = cos(w);
        // Near half the sample rate a plain digital filter gets narrower than its Q asks for. The
        // w / sin(w) term keeps its width in octaves. Must match PeakingFilter in Equaliser.swift.
        f->alpha = f->q > 0 ? sin(w) * sinh(asinh(1.0 / (2.0 * f->q)) * w / sin(w)) : 0;
        f->gain_db = atomic_load(&e->target_db[i]);
        memset(f->z1, 0, sizeof f->z1);
        memset(f->z2, 0, sizeof f->z2);
        f->active = f->usable && f->gain_db != 0;
        set_coefficients(f);
    }
    e->glide = 1.0 - exp(-BLOCK / (0.012 * sample_rate));
    e->ramp = 1.0 / (0.02 * sample_rate);
    e->preamp = pow(10.0, atomic_load(&e->preamp_db) / 20.0);
    e->wet = atomic_load(&e->bypass) ? 0.0 : 1.0;
    e->level = 0;                                    // always fade in

    e->look = (int)lround(0.0015 * sample_rate);
    if (e->look < 8) e->look = 8;
    if (e->look > MAX_LOOKAHEAD) e->look = MAX_LOOKAHEAD;
    e->pos = 0;
    memset(e->delay, 0, sizeof e->delay);
    memset(e->window, 0, sizeof e->window);
    e->window_sum = 0;
    e->window_busy = 0;
    e->envelope = 0;
    e->release = exp(-1.0 / (0.12 * sample_rate));
    e->queue_head = e->queue_size = 0;
    e->clock = 0;
    atomic_store(&e->heard, false);
    atomic_store(&e->load, 0.0f);
}

double eq_sample_rate(const eq_engine *e) { return e->sample_rate; }
int eq_latency(const eq_engine *e) { return e->look; }

void eq_set_filter_gain(eq_engine *e, int i, float db) {
    if (i >= 0 && i < EQ_MAX_FILTERS && isfinite(db))
        atomic_store_explicit(&e->target_db[i], db, memory_order_relaxed);
}
void eq_set_preamp(eq_engine *e, float db) {
    if (isfinite(db)) atomic_store_explicit(&e->preamp_db, db, memory_order_relaxed);
}
void eq_set_auto_level(eq_engine *e, float db) {
    if (isfinite(db)) atomic_store_explicit(&e->auto_most_db, db > 0 ? db : 0, memory_order_relaxed);
}
void eq_set_bypass(eq_engine *e, bool b) { atomic_store_explicit(&e->bypass, b, memory_order_relaxed); }
void eq_set_output_enabled(eq_engine *e, bool on) { atomic_store_explicit(&e->output_enabled, on, memory_order_relaxed); }
void eq_set_output_channels(eq_engine *e, int l, int r) { atomic_store(&e->out_left, l); atomic_store(&e->out_right, r); }

static void run_filters(eq_engine *e, double *l, double *r, int n) {
    double *ch[2] = { l, r };
    for (int i = 0; i < e->filter_count; i++) {
        filter *f = &e->filters[i];
        if (!f->usable) continue;
        double target = atomic_load_explicit(&e->target_db[i], memory_order_relaxed);
        if (f->gain_db != target) {
            f->gain_db += (target - f->gain_db) * e->glide;
            if (fabs(f->gain_db - target) < 0.002) f->gain_db = target;
            set_coefficients(f);
            f->active = true;
        }
        if (!f->active) continue;
        double b0 = f->b0, b1 = f->b1, b2 = f->b2, a1 = f->a1, a2 = f->a2;
        for (int c = 0; c < 2; c++) {
            double z1 = f->z1[c], z2 = f->z2[c], *x = ch[c];
            for (int k = 0; k < n; k++) {
                double in = x[k], out = b0 * in + z1;
                z1 = b1 * in - a1 * out + z2;
                z2 = b2 * in - a2 * out;
                x[k] = out;
            }
            f->z1[c] = z1; f->z2[c] = z2;
        }
        // A flat filter that has finished ringing does nothing: stop running it.
        if (f->gain_db == 0 && target == 0 &&
            fabs(f->z1[0]) + fabs(f->z1[1]) + fabs(f->z2[0]) + fabs(f->z2[1]) < 1e-9) {
            memset(f->z1, 0, sizeof f->z1);
            memset(f->z2, 0, sizeof f->z2);
            f->active = false;
        }
    }
}

// Auto Level. Moves down within a few beats of the sound going over full scale, then stays put: it
// waits before easing back, and does that too slowly to hear, so it settles for a piece of music
// instead of pumping with it. The limiter deals with the first peaks while this catches up.
static void ride_level(eq_engine *e, double *l, double *r, int n) {
    double most = atomic_load_explicit(&e->auto_most_db, memory_order_relaxed);
    double before = e->auto_db, seconds = n / e->sample_rate;
    if (most == 0 && before == 0) return;

    double peak = 0;
    for (int k = 0; k < n; k++) peak = fmax(peak, fmax(fabs(l[k]), fabs(r[k])));
    double need = peak > 1.0 ? fmin(20.0 * log10(peak), most) : 0.0;
    if (need > e->auto_db) {
        e->auto_db += (need - e->auto_db) * (1.0 - exp(-seconds / 0.025));
        e->auto_hold = 6.0;
    } else if (e->auto_db > most) {                   // the sliders came down: follow them promptly
        e->auto_db += (most - e->auto_db) * (1.0 - exp(-seconds / 0.05));
        if (e->auto_db - most < 0.001) e->auto_db = most;
    } else if (need > e->auto_db - 0.5) {
        e->auto_hold = 6.0;                           // still needed
    } else if (e->auto_hold > 0) {
        e->auto_hold -= seconds;
    } else {
        e->auto_db = fmax(0.0, e->auto_db - 0.4 * seconds);
    }

    double gain = pow(10.0, -before / 20.0), step = (pow(10.0, -e->auto_db / 20.0) - gain) / n;
    for (int k = 0; k < n; k++) {
        gain += step;
        l[k] *= gain;
        r[k] *= gain;
    }
}

// Keeps peaks at or below full scale. The gain is always down before the peak arrives, because
// the sound is delayed by the length of the averaging window. Quieter sound passes untouched.
static inline double limiter_step(eq_engine *e, double peak) {
    double reduction = peak > 1.0 ? 1.0 - 1.0 / peak : 0.0;
    const int cap = MAX_LOOKAHEAD + 2;
    while (e->queue_size > 0) {
        int last = (e->queue_head + e->queue_size - 1) % cap;
        if (e->queue_value[last] > reduction) break;
        e->queue_size--;
    }
    int slot = (e->queue_head + e->queue_size) % cap;
    e->queue_value[slot] = reduction;
    e->queue_time[slot] = e->clock;
    e->queue_size++;
    if (e->queue_time[e->queue_head] + (uint64_t)e->look < e->clock) {
        e->queue_head = (e->queue_head + 1) % cap;
        e->queue_size--;
    }
    e->clock++;

    double held = e->queue_value[e->queue_head];
    e->envelope *= e->release;
    if (e->envelope < 1e-6) e->envelope = 0;
    if (held > e->envelope) e->envelope = held;

    double old = e->window[e->pos];
    if (old != 0) e->window_busy--;
    if (e->envelope != 0) e->window_busy++;
    e->window[e->pos] = e->envelope;
    e->window_sum += e->envelope - old;
    if (e->window_busy == 0) e->window_sum = 0;      // no rounding left behind
    return 1.0 - e->window_sum / e->look;
}

static OSStatus feed_voice(void *client, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *time,
                           UInt32 bus, UInt32 frames, AudioBufferList *data) {
    (void)flags; (void)time; (void)bus;
    voice_stage *v = client;
    for (UInt32 b = 0; b < data->mNumberBuffers && b < 2; b++) memcpy(data->mBuffers[b].mData, v->feed[b], frames * sizeof(float));
    return noErr;
}

// Fills v->voice with the voice in l and r, v->late frames behind them.
static bool render_voice(voice_stage *v, const float *l, const float *r, int n) {
    struct { AudioBufferList list; AudioBuffer second; } io;
    io.list.mNumberBuffers = 2;
    for (int c = 0; c < 2; c++) io.list.mBuffers[c] = (AudioBuffer){ 1, (UInt32)(n * sizeof(float)), v->voice[c] };
    AudioTimeStamp time = { .mSampleTime = v->time, .mFlags = kAudioTimeStampSampleTimeValid };
    AudioUnitRenderActionFlags flags = 0;
    v->feed[0] = l; v->feed[1] = r;
    v->time += n;
    if (AudioUnitRender(v->unit, &flags, &time, 0, (UInt32)n, &io.list) != noErr) return false;
    for (int c = 0; c < 2; c++)              // the unit may answer in buffers of its own
        if (io.list.mBuffers[c].mData != v->voice[c]) memcpy(v->voice[c], io.list.mBuffers[c].mData, n * sizeof(float));
    return true;
}

bool eq_load_vocals(eq_engine *e) {
    if (atomic_load(&e->voice)) return true;
    AudioComponentDescription what = { kAudioUnitType_Effect, kAudioUnitSubType_AUSoundIsolation, kAudioUnitManufacturer_Apple, 0, 0 };
    AudioComponent found = AudioComponentFindNext(NULL, &what);
    voice_stage *v = calloc(1, sizeof(voice_stage));
    if (!found || !v || AudioComponentInstanceNew(found, &v->unit) != noErr) { free_voice(v); return false; }

    AudioStreamBasicDescription f = {
        .mSampleRate = e->sample_rate, .mFormatID = kAudioFormatLinearPCM, .mFormatFlags = kAudioFormatFlagsNativeFloatPacked | kAudioFormatFlagIsNonInterleaved,
        .mBytesPerPacket = 4, .mFramesPerPacket = 1, .mBytesPerFrame = 4, .mChannelsPerFrame = 2, .mBitsPerChannel = 32 };
    UInt32 most = SCRATCH;
    AURenderCallbackStruct input = { feed_voice, v };
    bool ok = AudioUnitSetProperty(v->unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &f, sizeof f) == noErr
        && AudioUnitSetProperty(v->unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 0, &f, sizeof f) == noErr
        && AudioUnitSetProperty(v->unit, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0, &most, sizeof most) == noErr
        && AudioUnitSetProperty(v->unit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &input, sizeof input) == noErr
        && AudioUnitSetParameter(v->unit, kAUSoundIsolationParam_WetDryMixPercent, kAudioUnitScope_Global, 0, 100, 0) == noErr;
    // The better of its two kinds arrived in macOS 15.
    int kind = kAUSoundIsolationSoundType_Voice;
    if (__builtin_available(macOS 15.0, *)) kind = kAUSoundIsolationSoundType_HighQualityVoice;
    ok = ok && AudioUnitSetParameter(v->unit, kAUSoundIsolationParam_SoundToIsolate, kAudioUnitScope_Global, 0, kind, 0) == noErr
        && AudioUnitInitialize(v->unit) == noErr;
    Float64 seconds = 0;
    UInt32 size = sizeof seconds;
    ok = ok && AudioUnitGetProperty(v->unit, kAudioUnitProperty_Latency, kAudioUnitScope_Global, 0, &seconds, &size) == noErr;
    v->late = (int)lround(seconds * e->sample_rate);
    for (int c = 0; c < 4; c++) ok = ok && (v->ring[c] = calloc(VOICE_RING, sizeof(float)));
    ok = ok && v->late >= 0 && v->late < (int)VOICE_RING;

    // The first few answers take much longer than the rest, so get them over with here.
    for (int i = 0; ok && i < 50; i++) ok = render_voice(v, v->original[0], v->original[1], 512);
    if (!ok) { free_voice(v); return false; }
    atomic_store(&e->voice, v);
    return true;
}

void eq_set_vocals(eq_engine *e, float a) {
    if (isfinite(a)) atomic_store_explicit(&e->vocals, a < -1 ? -1 : a > 1 ? 1 : a, memory_order_relaxed);
}
void eq_set_vocals_shown_only(eq_engine *e, bool s) { atomic_store_explicit(&e->vocals_shown_only, s, memory_order_relaxed); }
double eq_vocals_delay(const eq_engine *e) { return atomic_load_explicit(&e->vocals_delay, memory_order_relaxed); }

// Puts the sound in l and r in v->out with more or less voice, and the original that goes with it, delayed to
// match, in v->original. False when there is nothing to do and the sound should go straight on.
static bool run_voice(eq_engine *e, voice_stage *v, bool shown_only, const float *l, const float *r, const float *was_l, const float *was_r, int n) {
    double target = atomic_load_explicit(&e->vocals, memory_order_relaxed), rate = e->sample_rate;
    if (!v->running) {
        if (target == 0) return false;
        // Whatever it last heard has to clear before its answer is any use.
        v->running = true;
        v->shown_only = shown_only;
        v->settle = v->late + 0.1 * rate;
        v->blend = 0;
        v->amount = target;
        for (int c = 0; c < 4; c++) memset(v->ring[c], 0, VOICE_RING * sizeof(float));
    }
    // Staying for a moment means the slider can pass through the middle without a skip.
    if (target != 0) v->linger = rate; else v->linger = fmax(0, v->linger - n);
    // It cannot do both jobs, so to change over it bows out of one before starting the other.
    bool leaving = v->shown_only != atomic_load_explicit(&e->vocals_shown_only, memory_order_relaxed);
    const float *in[4] = { l, r, was_l, was_r };
    float clean[4][SCRATCH];
    for (int c = 0; c < 4; c++) for (int k = 0; k < n; k++) clean[c][k] = isfinite(in[c][k]) ? in[c][k] : 0;
    bool ok = render_voice(v, clean[0], clean[1], n);

    double glide = 1 - exp(-1 / (0.015 * rate)), step = 1 / (0.04 * rate);
    bool into = ok && v->settle <= 0 && v->linger > 0 && !leaving;
    for (int k = 0; k < n; k++) {
        v->amount += (target - v->amount) * glide;
        if (into) v->blend = fmin(1, v->blend + step); else v->blend = fmax(0, v->blend - step);
        for (int c = 0; c < 2; c++) {
            v->ring[c][v->at] = clean[c][k];
            v->ring[2 + c][v->at] = clean[2 + c][k];
            uint32_t then = (v->at - (uint32_t)v->late) & VOICE_MASK;
            double given = v->ring[c][then], was = v->ring[2 + c][then], voice = ok && isfinite(v->voice[c][k]) ? v->voice[c][k] : 0;
            double made = v->amount < 0 ? given + v->amount * voice : given + v->amount * (voice - given);
            v->out[c][k] = (float)(clean[c][k] + (made - clean[c][k]) * v->blend);
            v->original[c][k] = (float)(clean[2 + c][k] + (was - clean[2 + c][k]) * v->blend);
        }
        v->at = (v->at + 1) & VOICE_MASK;
    }
    if (v->settle > 0) v->settle -= n;
    if (((target == 0 && v->linger <= 0) || leaving) && v->blend == 0) v->running = false;
    return true;
}

static void process(eq_engine *e, const float *in_l, const float *in_r, float *out_l, float *out_r, int frames);

// Keeps the original and the finished sound for the display to read.
static void remember(eq_engine *e, float *const original[2], float *const finished[2], int frames) {
    uint64_t written = atomic_load_explicit(&e->frames, memory_order_relaxed);
    for (int c = 0; c < 2; c++)
        for (int k = 0; k < frames; k++) {
            uint32_t h = (uint32_t)((written + (uint64_t)k) & HISTORY_MASK);
            e->history[0][c][h] = original[c][k];
            e->history[1][c][h] = finished[c][k];
        }
    atomic_store_explicit(&e->frames, written + (uint64_t)frames, memory_order_release);
}

void eq_process(eq_engine *e, const float *in_l, const float *in_r, float *out_l, float *out_r, int frames) {
    voice_stage *v = atomic_load_explicit(&e->voice, memory_order_acquire);
    double delay = 0;
    for (int done = 0; done < frames; done += SCRATCH) {
        int n = frames - done < SCRATCH ? frames - done : SCRATCH;
        const float *l = in_l + done, *r = in_r + done;
        // in and out may be the same place, so the original has to be set aside first.
        for (int k = 0; k < n; k++) {
            e->original[0][k] = isfinite(l[k]) ? l[k] : 0;
            e->original[1][k] = isfinite(r[k]) ? r[k] : 0;
        }
        l = e->original[0]; r = e->original[1];
        float *original[2] = { e->original[0], e->original[1] }, *finished[2] = { e->finished[0], e->finished[1] };
        bool shown_only = v && v->running ? v->shown_only : atomic_load_explicit(&e->vocals_shown_only, memory_order_relaxed);
        delay = 0;
        if (v && !shown_only && run_voice(e, v, false, l, r, l, r, n)) {
            l = v->out[0]; r = v->out[1];
            original[0] = v->original[0]; original[1] = v->original[1];
            if (v->blend > 0.5) delay = v->late / e->sample_rate;
        }
        process(e, l, r, out_l + done, out_r + done, n);
        if (v && shown_only && run_voice(e, v, true, finished[0], finished[1], original[0], original[1], n))
            for (int c = 0; c < 2; c++) { original[c] = v->original[c]; finished[c] = v->out[c]; }
        remember(e, original, finished, n);
    }
    atomic_store_explicit(&e->vocals_delay, (float)delay, memory_order_relaxed);
}

// Everything after the vocals. Leaves a copy of the result in e->finished, at full level even while listening.
static void process(eq_engine *e, const float *in_l, const float *in_r, float *out_l, float *out_r, int frames) {
    double wl[BLOCK], wr[BLOCK];
    double lowest = 1.0;
    bool heard = false;

    for (int start = 0; start < frames; start += BLOCK) {
        int n = frames - start < BLOCK ? frames - start : BLOCK;
        const float *il = in_l + start, *ir = in_r + start;
        double wet_target = atomic_load_explicit(&e->bypass, memory_order_relaxed) ? 0.0 : 1.0;
        double level_target = atomic_load_explicit(&e->output_enabled, memory_order_relaxed) ? 1.0 : 0.0;
        double pre_target = pow(10.0, atomic_load_explicit(&e->preamp_db, memory_order_relaxed) / 20.0);
        double pre_step = (pre_target - e->preamp) * e->glide / n;
        if (fabs(pre_target - e->preamp) < 1e-5) { e->preamp = pre_target; pre_step = 0; }

        float dry_l[BLOCK], dry_r[BLOCK];
        for (int k = 0; k < n; k++) {
            float l = il[k], r = ir[k];
            dry_l[k] = l; dry_r[k] = r;
            if (l != 0 || r != 0) heard = true;
            e->preamp += pre_step;
            wl[k] = l * e->preamp;
            wr[k] = r * e->preamp;
        }
        run_filters(e, wl, wr, n);
        ride_level(e, wl, wr, n);

        for (int k = 0; k < n; k++) {
            if (e->wet != wet_target)
                e->wet = wet_target > e->wet ? fmin(wet_target, e->wet + e->ramp) : fmax(wet_target, e->wet - e->ramp);
            if (e->level != level_target)
                e->level = level_target > e->level ? fmin(level_target, e->level + e->ramp) : fmax(level_target, e->level - e->ramp);
            double l = e->wet == 0 ? dry_l[k] : e->wet == 1 ? wl[k] : dry_l[k] + (wl[k] - dry_l[k]) * e->wet;
            double r = e->wet == 0 ? dry_r[k] : e->wet == 1 ? wr[k] : dry_r[k] + (wr[k] - dry_r[k]) * e->wet;

            double gain = limiter_step(e, fmax(fabs(l), fabs(r)));
            if (gain < lowest) lowest = gain;
            float yl = (float)(e->delay[0][e->pos] * gain), yr = (float)(e->delay[1][e->pos] * gain);
            e->delay[0][e->pos] = (float)l;
            e->delay[1][e->pos] = (float)r;
            if (++e->pos >= e->look) e->pos = 0;

            e->finished[0][start + k] = yl;
            e->finished[1][start + k] = yr;
            out_l[start + k] = (float)(yl * e->level);
            out_r[start + k] = (float)(yr * e->level);
        }
    }
    atomic_store_explicit(&e->auto_reduction, (float)e->auto_db, memory_order_relaxed);
    if (heard) atomic_store_explicit(&e->heard, true, memory_order_relaxed);
    float seen = atomic_load_explicit(&e->limiter_gain, memory_order_relaxed);
    while ((float)lowest < seen &&
           !atomic_compare_exchange_weak(&e->limiter_gain, &seen, (float)lowest)) {}
}

OSStatus eq_io_proc(AudioObjectID device, const AudioTimeStamp *now, const AudioBufferList *input,
                    const AudioTimeStamp *input_time, AudioBufferList *output,
                    const AudioTimeStamp *output_time, void *client) {
    (void)device; (void)now; (void)input_time; (void)output_time;
    eq_engine *e = client;
    uint64_t began = mach_absolute_time();

    int frames = 0;
    if (output)
        for (UInt32 b = 0; b < output->mNumberBuffers; b++) {
            AudioBuffer *buf = &output->mBuffers[b];
            if (!buf->mData || !buf->mNumberChannels) continue;
            memset(buf->mData, 0, buf->mDataByteSize);
            int n = (int)(buf->mDataByteSize / (sizeof(float) * buf->mNumberChannels));
            if (n > frames) frames = n;
        }

    // The tap is the last stream of the aggregate device; any microphone comes before it.
    const float *tap = NULL;
    int tap_channels = 0, tap_frames = 0;
    if (input && input->mNumberBuffers > 0) {
        const AudioBuffer *buf = &input->mBuffers[input->mNumberBuffers - 1];
        if (buf->mData && buf->mNumberChannels) {
            tap = buf->mData;
            tap_channels = (int)buf->mNumberChannels;
            tap_frames = (int)(buf->mDataByteSize / (sizeof(float) * buf->mNumberChannels));
        }
    }
    if (frames == 0) frames = tap_frames;
    int left = atomic_load_explicit(&e->out_left, memory_order_relaxed);
    int right = atomic_load_explicit(&e->out_right, memory_order_relaxed);

    for (int done = 0; done < frames; done += SCRATCH) {
        int n = frames - done < SCRATCH ? frames - done : SCRATCH;
        for (int k = 0; k < n; k++) {
            int f = done + k;
            bool ok = tap && f < tap_frames;
            e->scratch[0][k] = ok ? tap[f * tap_channels] : 0;
            e->scratch[1][k] = ok ? tap[f * tap_channels + (tap_channels > 1 ? 1 : 0)] : 0;
        }
        eq_process(e, e->scratch[0], e->scratch[1], e->scratch[2], e->scratch[3], n);

        int base = 0;                                 // channels in the buffers before this one
        for (UInt32 b = 0; output && b < output->mNumberBuffers; b++) {
            AudioBuffer *buf = &output->mBuffers[b];
            int ch = (int)buf->mNumberChannels;
            float *out = buf->mData;
            if (out && ch) {
                int have = (int)(buf->mDataByteSize / (sizeof(float) * ch));
                for (int side = 0; side < 2; side++) {
                    int c = (side ? right : left) - base;
                    if (c < 0 || c >= ch) continue;
                    for (int k = 0; k < n && done + k < have; k++)
                        out[(done + k) * ch + c] = e->scratch[2 + side][k];
                }
            }
            base += ch;
        }
    }

    if (frames > 0) {
        double used = (double)(mach_absolute_time() - began) * e->ticks_to_seconds;
        float share = (float)(used * e->sample_rate / frames);
        float old = atomic_load_explicit(&e->load, memory_order_relaxed);
        atomic_store_explicit(&e->load, old + (share - old) * 0.05f, memory_order_relaxed);
    }
    return noErr;
}

uint64_t eq_frames(const eq_engine *e) { return atomic_load_explicit(&e->frames, memory_order_acquire); }

void eq_read_history(const eq_engine *e, eq_history which, float *left, float *right, int frames) {
    uint64_t end = eq_frames(e);
    if (frames <= 0) return;
    uint64_t have = (uint64_t)frames;
    if (have > end) have = end;
    if (have > HISTORY_FRAMES) have = HISTORY_FRAMES;
    size_t blank = (size_t)frames - (size_t)have;
    uint32_t from = (uint32_t)((end - have) & HISTORY_MASK);
    size_t first = HISTORY_FRAMES - from < have ? HISTORY_FRAMES - from : (size_t)have;   // up to the wrap
    float *out[2] = { left, right };
    for (int c = 0; c < 2; c++) {
        const float *ring = e->history[which][c];
        memset(out[c], 0, blank * sizeof(float));
        memcpy(out[c] + blank, ring + from, first * sizeof(float));
        memcpy(out[c] + blank + first, ring, ((size_t)have - first) * sizeof(float));
    }
}

bool eq_heard_sound(const eq_engine *e) { return atomic_load_explicit(&e->heard, memory_order_relaxed); }
float eq_take_limiter_gain(eq_engine *e) { return atomic_exchange(&e->limiter_gain, 1.0f); }
float eq_auto_reduction(const eq_engine *e) { return atomic_load_explicit(&e->auto_reduction, memory_order_relaxed); }
float eq_load(const eq_engine *e) { return atomic_load_explicit(&e->load, memory_order_relaxed); }
