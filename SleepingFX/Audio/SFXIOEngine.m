//
//  SFXIOEngine.m
//  SleepingFX
//
//  Everything reachable from SFXIOProc runs on the HAL's real-time IO thread:
//  no locks, no allocation, no Objective-C messaging, no logging.
//

#import "SFXIOEngine.h"
#import <Accelerate/Accelerate.h>
#include <stdatomic.h>
#include <math.h>
#include <unistd.h>
#include <os/log.h>

#define SFX_MAX_CHANNELS 64
#define SFX_MAX_BUFFERS  16
#define SFX_SILENCE      1e-6f      // -120 dBFS

static os_log_t SFXLog(void) {
    static os_log_t log;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ log = os_log_create("com.sleepingfx.SleepingFX", "rt-engine"); });
    return log;
}

/// One installed plugin. Immutable after publication except srcL/srcR, which only the
/// IO thread touches (it is the single caller of the render block).
typedef struct SFXPluginSlot {
    void *renderBlock;          // CFBridgingRetain'ed AURenderBlock
    void *pullBlock;            // CFBridgingRetain'ed AURenderPullInputBlock
    UInt32 maxFrames;
    const float *srcL;          // input for the slice currently being rendered
    const float *srcR;
    float *pullL;               // used when the AU hands us NULL input buffers
    float *pullR;
    atomic_uint_fast64_t *pullCounter;  // points into the engine state
} SFXPluginSlot;

typedef struct {
    UInt32 mNumberBuffers;
    AudioBuffer mBuffers[2];
} SFXStereoBufferList;

typedef struct {
    // Layout, immutable while running.
    UInt32 numInBuffers, numOutBuffers;
    UInt32 firstInBuffer;               // input buffers before this one are ignored
    UInt32 inBufChannels[SFX_MAX_BUFFERS], outBufChannels[SFX_MAX_BUFFERS];
    UInt32 numInChannels, numOutChannels;
    UInt8 inChBuf[SFX_MAX_CHANNELS], inChOff[SFX_MAX_CHANNELS];
    UInt8 outChBuf[SFX_MAX_CHANNELS], outChOff[SFX_MAX_CHANNELS];
    int map[SFX_MAX_CHANNELS];
    int inL, inR, outL, outR;

    UInt32 capacity;
    float *dryL, *dryR;
    float *wetL, *wetR, *wet2L, *wet2R;     // ping-pong buffers for the chain
    Float64 sampleTime;

    _Atomic(SFXPluginSlot *) slots[SFX_PLUGIN_SLOTS];
    atomic_bool slotBypass[SFX_PLUGIN_SLOTS];
    atomic_int busy;                        // 1 while the IO thread may be inside any slot
    atomic_bool bypass;                     // whole chain
    atomic_uint_fast64_t idleAfterFrames;   // 0 = always render
    UInt64 silentFrames;                    // IO thread only

    atomic_uint_fast64_t cycles, renderErrors, mismatches;
    atomic_uint inPeakL, inPeakR, outPeakL, outPeakR;   // float bit patterns
    atomic_uint lastFrames;
    atomic_int lastRenderError;
    atomic_uint_fast64_t pullCalls;
} SFXRTState;

#pragma mark - RT helpers

static inline uint32_t f2u(float f) { uint32_t u; memcpy(&u, &f, 4); return u; }
static inline float u2f(uint32_t u) { float f; memcpy(&f, &u, 4); return f; }

static inline float blockPeak(const float *x, UInt32 n) {
    float m = 0.0f;
    vDSP_maxmgv(x, 1, &m, n);
    return m;
}

static inline void updatePeak(atomic_uint *slot, const float *x, UInt32 n) {
    float m = 0.0f;
    vDSP_maxmgv(x, 1, &m, n);
    float prev = u2f(atomic_load_explicit(slot, memory_order_relaxed));
    if (m > prev || !isfinite(prev)) atomic_store_explicit(slot, f2u(m), memory_order_relaxed);
}

static inline void copyStrided(const float *src, UInt32 srcStride, float *dst, UInt32 dstStride, UInt32 n) {
    if (srcStride == 1 && dstStride == 1) { memcpy(dst, src, n * sizeof(float)); return; }
    for (UInt32 i = 0; i < n; i++) dst[i * dstStride] = src[i * srcStride];
}

/// Replace NaN/Inf (a misbehaving plugin) with silence so nothing nasty reaches the speakers.
static inline void sanitize(float *x, UInt32 n) {
    for (UInt32 i = 0; i < n; i++) if (!isfinite(x[i])) x[i] = 0.0f;
}

/// Renders `frames` frames of one plugin from src into dst (distinct buffers), in slices of
/// at most slot->maxFrames. On a render error that slice passes through unprocessed.
static inline void SFXRenderSlot(SFXRTState *st, SFXPluginSlot *slot,
                                 const float *srcL, const float *srcR, float *dstL, float *dstR,
                                 UInt32 frames, const AudioTimeStamp *inOutputTime)
{
    __unsafe_unretained AURenderBlock render = (__bridge AURenderBlock)slot->renderBlock;
    __unsafe_unretained AURenderPullInputBlock pull = (__bridge AURenderPullInputBlock)slot->pullBlock;
    UInt32 done = 0;
    while (done < frames) {
        UInt32 n = frames - done;
        if (n > slot->maxFrames) n = slot->maxFrames;
        slot->srcL = srcL + done;
        slot->srcR = srcR + done;

        SFXStereoBufferList out;
        out.mNumberBuffers = 2;
        out.mBuffers[0].mNumberChannels = 1;
        out.mBuffers[0].mDataByteSize = n * (UInt32)sizeof(float);
        out.mBuffers[0].mData = dstL + done;
        out.mBuffers[1].mNumberChannels = 1;
        out.mBuffers[1].mDataByteSize = n * (UInt32)sizeof(float);
        out.mBuffers[1].mData = dstR + done;

        AudioTimeStamp ts;
        memset(&ts, 0, sizeof(ts));
        ts.mSampleTime = st->sampleTime + done;
        ts.mFlags = kAudioTimeStampSampleTimeValid;
        if (inOutputTime && (inOutputTime->mFlags & kAudioTimeStampHostTimeValid)) {
            ts.mHostTime = inOutputTime->mHostTime;
            ts.mFlags |= kAudioTimeStampHostTimeValid;
        }

        AudioUnitRenderActionFlags flags = 0;
        AUAudioUnitStatus err = render(&flags, &ts, n, 0, (AudioBufferList *)&out, pull);
        if (err != noErr) {
            atomic_fetch_add_explicit(&st->renderErrors, 1, memory_order_relaxed);
            atomic_store_explicit(&st->lastRenderError, (int)err, memory_order_relaxed);
            memcpy(dstL + done, srcL + done, n * sizeof(float));
            memcpy(dstR + done, srcR + done, n * sizeof(float));
        } else {
            // An AU may legally point mData at its own buffers.
            if (out.mBuffers[0].mData != NULL && out.mBuffers[0].mData != (void *)(dstL + done))
                memcpy(dstL + done, out.mBuffers[0].mData, n * sizeof(float));
            if (out.mBuffers[1].mData != NULL && out.mBuffers[1].mData != (void *)(dstR + done))
                memcpy(dstR + done, out.mBuffers[1].mData, n * sizeof(float));
        }
        done += n;
    }
    slot->srcL = NULL;
    slot->srcR = NULL;
}

static OSStatus SFXIOProc(AudioObjectID inDevice,
                          const AudioTimeStamp *inNow,
                          const AudioBufferList *inInputData,
                          const AudioTimeStamp *inInputTime,
                          AudioBufferList *outOutputData,
                          const AudioTimeStamp *inOutputTime,
                          void *inClientData)
{
    SFXRTState *st = (SFXRTState *)inClientData;
    if (outOutputData == NULL) return noErr;

    for (UInt32 b = 0; b < outOutputData->mNumberBuffers; b++) {
        AudioBuffer *ob = &outOutputData->mBuffers[b];
        if (ob->mData) memset(ob->mData, 0, ob->mDataByteSize);
    }

    UInt32 frames = UINT32_MAX;
    BOOL ok = inInputData != NULL
           && inInputData->mNumberBuffers == st->numInBuffers
           && outOutputData->mNumberBuffers == st->numOutBuffers;
    if (ok) {
        for (UInt32 b = st->firstInBuffer; b < st->numInBuffers && ok; b++) {
            const AudioBuffer *ib = &inInputData->mBuffers[b];
            if (ib->mData == NULL || ib->mNumberChannels != st->inBufChannels[b]) { ok = NO; break; }
            UInt32 f = ib->mDataByteSize / (ib->mNumberChannels * (UInt32)sizeof(float));
            if (f < frames) frames = f;
        }
        for (UInt32 b = 0; b < st->numOutBuffers && ok; b++) {
            const AudioBuffer *ob = &outOutputData->mBuffers[b];
            if (ob->mData == NULL || ob->mNumberChannels != st->outBufChannels[b]) { ok = NO; break; }
            UInt32 f = ob->mDataByteSize / (ob->mNumberChannels * (UInt32)sizeof(float));
            if (f < frames) frames = f;
        }
    }
    if (!ok || frames == UINT32_MAX) {
        atomic_fetch_add_explicit(&st->mismatches, 1, memory_order_relaxed);
        atomic_fetch_add_explicit(&st->cycles, 1, memory_order_release);
        return noErr;
    }
    atomic_store_explicit(&st->lastFrames, frames, memory_order_relaxed);
    if (frames == 0) {
        atomic_fetch_add_explicit(&st->cycles, 1, memory_order_release);
        return noErr;
    }

    // 1) Dry pass-through of every mapped channel.
    for (UInt32 c = 0; c < st->numOutChannels; c++) {
        int src = st->map[c];
        if (src < 0) continue;
        const float *ib = (const float *)inInputData->mBuffers[st->inChBuf[src]].mData;
        float *ob = (float *)outOutputData->mBuffers[st->outChBuf[c]].mData;
        copyStrided(ib + st->inChOff[src], st->inBufChannels[st->inChBuf[src]],
                    ob + st->outChOff[c], st->outBufChannels[st->outChBuf[c]], frames);
    }

    // 2) The processed stereo pair.
    if (st->inL >= 0 && st->outL >= 0 && frames <= st->capacity) {
        const float *ibL = (const float *)inInputData->mBuffers[st->inChBuf[st->inL]].mData;
        copyStrided(ibL + st->inChOff[st->inL], st->inBufChannels[st->inChBuf[st->inL]], st->dryL, 1, frames);
        if (st->inR >= 0) {
            const float *ibR = (const float *)inInputData->mBuffers[st->inChBuf[st->inR]].mData;
            copyStrided(ibR + st->inChOff[st->inR], st->inBufChannels[st->inChBuf[st->inR]], st->dryR, 1, frames);
        } else {
            memcpy(st->dryR, st->dryL, frames * sizeof(float));
        }
        updatePeak(&st->inPeakL, st->dryL, frames);
        updatePeak(&st->inPeakR, st->dryR, frames);

        // Plugin chain: each active slot reads the previous result and writes the other
        // ping-pong buffer. The dry buffers are never written.
        const float *finalL = st->dryL, *finalR = st->dryR;
        // With digital silence at the input and nothing audible left at the output (reverb and
        // delay tails included) for `idleAfterFrames`, rendering is pointless: the dry buffers
        // already hold that silence. Any non-zero input sample resumes in the same cycle.
        BOOL silentInput = blockPeak(st->dryL, frames) == 0.0f && blockPeak(st->dryR, frames) == 0.0f;
        if (!silentInput) st->silentFrames = 0;
        uint64_t idleAfter = atomic_load_explicit(&st->idleAfterFrames, memory_order_relaxed);
        BOOL idle = idleAfter > 0 && st->silentFrames >= idleAfter;
        if (!idle && !atomic_load_explicit(&st->bypass, memory_order_relaxed)) {
            atomic_store(&st->busy, 1);
            for (int i = 0; i < SFX_PLUGIN_SLOTS; i++) {
                SFXPluginSlot *slot = atomic_load(&st->slots[i]);
                if (slot == NULL || atomic_load_explicit(&st->slotBypass[i], memory_order_relaxed)) continue;
                BOOL toSecond = (finalL == st->wetL);
                float *dstL = toSecond ? st->wet2L : st->wetL;
                float *dstR = toSecond ? st->wet2R : st->wetR;
                SFXRenderSlot(st, slot, finalL, finalR, dstL, dstR, frames, inOutputTime);
                // Per stage, so a misbehaving plugin cannot poison the next one's filters.
                sanitize(dstL, frames);
                sanitize(dstR, frames);
                finalL = dstL;
                finalR = dstR;
            }
            atomic_store(&st->busy, 0);
        }

        float *obL = (float *)outOutputData->mBuffers[st->outChBuf[st->outL]].mData;
        copyStrided(finalL, 1, obL + st->outChOff[st->outL], st->outBufChannels[st->outChBuf[st->outL]], frames);
        if (st->outR >= 0) {
            float *obR = (float *)outOutputData->mBuffers[st->outChBuf[st->outR]].mData;
            copyStrided(finalR, 1, obR + st->outChOff[st->outR], st->outBufChannels[st->outChBuf[st->outR]], frames);
        }
        updatePeak(&st->outPeakL, finalL, frames);
        updatePeak(&st->outPeakR, finalR, frames);
        if (silentInput && !idle) {
            BOOL audible = blockPeak(finalL, frames) > SFX_SILENCE || blockPeak(finalR, frames) > SFX_SILENCE;
            st->silentFrames = audible ? 0 : st->silentFrames + frames;
        }
    }

    st->sampleTime += frames;
    atomic_fetch_add_explicit(&st->cycles, 1, memory_order_release);
    return noErr;
}

#pragma mark - Slot management (non-RT)

static void SFXSlotFree(SFXPluginSlot *slot) {
    if (slot == NULL) return;
    if (slot->renderBlock) CFRelease(slot->renderBlock);
    if (slot->pullBlock) CFRelease(slot->pullBlock);
    free(slot->pullL);
    free(slot->pullR);
    free(slot);
}

static SFXPluginSlot *SFXSlotCreate(AURenderBlock renderBlock, AUAudioFrameCount maxFrames) {
    SFXPluginSlot *slot = calloc(1, sizeof(SFXPluginSlot));
    if (slot == NULL) return NULL;
    slot->maxFrames = maxFrames > 0 ? maxFrames : 512;
    // x2 so an interleaved stereo request would also fit.
    slot->pullL = calloc((size_t)slot->maxFrames * 2, sizeof(float));
    slot->pullR = calloc((size_t)slot->maxFrames * 2, sizeof(float));
    if (slot->pullL == NULL || slot->pullR == NULL) { SFXSlotFree(slot); return NULL; }

    SFXPluginSlot *s = slot;
    AURenderPullInputBlock pull = ^AUAudioUnitStatus(AudioUnitRenderActionFlags *actionFlags,
                                                      const AudioTimeStamp *timestamp,
                                                      AUAudioFrameCount frameCount,
                                                      NSInteger inputBusNumber,
                                                      AudioBufferList *inputData) {
        if (s->pullCounter) atomic_fetch_add_explicit(s->pullCounter, 1, memory_order_relaxed);
        if (frameCount > s->maxFrames || s->srcL == NULL) return kAudioUnitErr_TooManyFramesToProcess;
        for (UInt32 b = 0; b < inputData->mNumberBuffers; b++) {
            AudioBuffer *buf = &inputData->mBuffers[b];
            UInt32 ch = buf->mNumberChannels ? buf->mNumberChannels : 1;
            if (buf->mData == NULL) buf->mData = (b == 0) ? s->pullL : s->pullR;
            float *dst = (float *)buf->mData;
            if (ch == 1) {
                memcpy(dst, (b == 0) ? s->srcL : s->srcR, frameCount * sizeof(float));
            } else {
                // Interleaved request: L, R, then silence for any extra channels.
                for (UInt32 i = 0; i < frameCount; i++) {
                    dst[i * ch] = s->srcL[i];
                    dst[i * ch + 1] = s->srcR[i];
                    for (UInt32 k = 2; k < ch; k++) dst[i * ch + k] = 0.0f;
                }
            }
            buf->mDataByteSize = frameCount * ch * (UInt32)sizeof(float);
        }
        return noErr;
    };
    slot->renderBlock = (void *)CFBridgingRetain(renderBlock);
    slot->pullBlock = (void *)CFBridgingRetain(pull);
    return slot;
}

#pragma mark - SFXIOEngine

@implementation SFXIOEngine {
    NSObject *_slotLock;
    SFXRTState *_st;
    AudioDeviceIOProcID _procID;
    AudioObjectID _device;
    BOOL _running;
}

- (instancetype)initWithDevice:(AudioObjectID)device
                   inputLayout:(NSArray<NSNumber *> *)inputLayout
              firstInputBuffer:(NSUInteger)firstInputBuffer
                  outputLayout:(NSArray<NSNumber *> *)outputLayout
                passthroughMap:(NSArray<NSNumber *> *)passthroughMap
                        inputL:(NSInteger)inputL
                        inputR:(NSInteger)inputR
                       outputL:(NSInteger)outputL
                       outputR:(NSInteger)outputR
                capacityFrames:(UInt32)capacityFrames
{
    self = [super init];
    if (!self) return nil;
    if (inputLayout.count == 0 || inputLayout.count > SFX_MAX_BUFFERS || firstInputBuffer >= inputLayout.count ||
        outputLayout.count == 0 || outputLayout.count > SFX_MAX_BUFFERS || capacityFrames == 0) {
        os_log_error(SFXLog(), "invalid layout: %lu in buffers, %lu out buffers",
                     (unsigned long)inputLayout.count, (unsigned long)outputLayout.count);
        return nil;
    }

    _st = calloc(1, sizeof(SFXRTState));
    if (_st == NULL) return nil;
    _device = device;
    _slotLock = [NSObject new];

    UInt32 total = 0;
    _st->numInBuffers = (UInt32)inputLayout.count;
    _st->firstInBuffer = (UInt32)firstInputBuffer;
    for (UInt32 b = 0; b < _st->numInBuffers; b++) {
        UInt32 ch = inputLayout[b].unsignedIntValue;
        _st->inBufChannels[b] = ch;
        if (b < _st->firstInBuffer) continue;
        for (UInt32 k = 0; k < ch; k++) {
            if (total >= SFX_MAX_CHANNELS) { [self freeState]; return nil; }
            _st->inChBuf[total] = (UInt8)b;
            _st->inChOff[total] = (UInt8)k;
            total++;
        }
    }
    _st->numInChannels = total;

    total = 0;
    _st->numOutBuffers = (UInt32)outputLayout.count;
    for (UInt32 b = 0; b < _st->numOutBuffers; b++) {
        UInt32 ch = outputLayout[b].unsignedIntValue;
        _st->outBufChannels[b] = ch;
        for (UInt32 k = 0; k < ch; k++) {
            if (total >= SFX_MAX_CHANNELS) { [self freeState]; return nil; }
            _st->outChBuf[total] = (UInt8)b;
            _st->outChOff[total] = (UInt8)k;
            total++;
        }
    }
    _st->numOutChannels = total;

    if (passthroughMap.count != _st->numOutChannels) {
        os_log_error(SFXLog(), "map has %lu entries, expected %u", (unsigned long)passthroughMap.count, _st->numOutChannels);
        [self freeState];
        return nil;
    }
    for (UInt32 c = 0; c < _st->numOutChannels; c++) {
        int src = passthroughMap[c].intValue;
        _st->map[c] = (src >= 0 && (UInt32)src < _st->numInChannels) ? src : -1;
    }

    BOOL inOK  = inputL  >= 0 && inputL  < _st->numInChannels  && inputR  < (NSInteger)_st->numInChannels;
    BOOL outOK = outputL >= 0 && outputL < _st->numOutChannels && outputR < (NSInteger)_st->numOutChannels;
    _st->inL  = inOK  ? (int)inputL  : -1;
    _st->inR  = inOK  ? (int)inputR  : -1;
    _st->outL = outOK ? (int)outputL : -1;
    _st->outR = outOK ? (int)outputR : -1;

    _st->capacity = capacityFrames;
    _st->dryL = calloc(capacityFrames, sizeof(float));
    _st->dryR = calloc(capacityFrames, sizeof(float));
    _st->wetL = calloc(capacityFrames, sizeof(float));
    _st->wetR = calloc(capacityFrames, sizeof(float));
    _st->wet2L = calloc(capacityFrames, sizeof(float));
    _st->wet2R = calloc(capacityFrames, sizeof(float));
    if (!_st->dryL || !_st->dryR || !_st->wetL || !_st->wetR || !_st->wet2L || !_st->wet2R) { [self freeState]; return nil; }

    for (int i = 0; i < SFX_PLUGIN_SLOTS; i++) {
        atomic_init(&_st->slots[i], NULL);
        atomic_init(&_st->slotBypass[i], false);
    }
    atomic_init(&_st->busy, 0);
    atomic_init(&_st->bypass, false);
    return self;
}

- (void)freeState {
    if (_st == NULL) return;
    // Only called when no IOProc can run any more (init failure or dealloc after -stop).
    for (int i = 0; i < SFX_PLUGIN_SLOTS; i++) SFXSlotFree(atomic_exchange(&_st->slots[i], NULL));
    free(_st->dryL); free(_st->dryR); free(_st->wetL); free(_st->wetR); free(_st->wet2L); free(_st->wet2R);
    free(_st);
    _st = NULL;
}

- (void)dealloc {
    [self stop];
    [self freeState];
}

- (AudioObjectID)device { return _device; }

- (BOOL)running { @synchronized (self) { return _running; } }

- (OSStatus)start {
    @synchronized (self) {
        if (_running) return noErr;
        if (_st == NULL) return kAudioHardwareIllegalOperationError;
        OSStatus err = AudioDeviceCreateIOProcID(_device, SFXIOProc, _st, &_procID);
        if (err != noErr) { _procID = NULL; return err; }
        [self applyInputStreamUsage];
        err = AudioDeviceStart(_device, _procID);
        if (err != noErr) {
            AudioDeviceDestroyIOProcID(_device, _procID);
            _procID = NULL;
            return err;
        }
        _running = YES;
        return noErr;
    }
}

/// Turn off the input streams we do not read (the real device's own inputs), so the HAL
/// does not run them for us. Fails soft: the IOProc ignores those buffers anyway.
- (void)applyInputStreamUsage {
    if (_st->firstInBuffer == 0) return;
    UInt32 n = _st->numInBuffers;
    size_t size = offsetof(AudioHardwareIOProcStreamUsage, mStreamIsOn) + sizeof(UInt32) * n;
    AudioHardwareIOProcStreamUsage *usage = calloc(1, size);
    if (usage == NULL) return;
    usage->mIOProc = (void *)_procID;
    usage->mNumberStreams = n;
    for (UInt32 b = 0; b < n; b++) usage->mStreamIsOn[b] = (b >= _st->firstInBuffer) ? 1 : 0;
    AudioObjectPropertyAddress addr = { kAudioDevicePropertyIOProcStreamUsage, kAudioObjectPropertyScopeInput, kAudioObjectPropertyElementMain };
    OSStatus err = AudioObjectSetPropertyData(_device, &addr, 0, NULL, (UInt32)size, usage);
    if (err != noErr) os_log_error(SFXLog(), "IOProcStreamUsage (input): %d", (int)err);
    else os_log_info(SFXLog(), "input streams 0..%u disabled for our IOProc", _st->firstInBuffer - 1);
    free(usage);
}

- (void)stop {
    @synchronized (self) {
        if (_procID == NULL) { _running = NO; return; }
        OSStatus err = AudioDeviceStop(_device, _procID);
        if (err != noErr) os_log_error(SFXLog(), "AudioDeviceStop: %d", (int)err);
        err = AudioDeviceDestroyIOProcID(_device, _procID);
        if (err != noErr) os_log_error(SFXLog(), "AudioDeviceDestroyIOProcID: %d", (int)err);
        _procID = NULL;
        _running = NO;
    }
}

- (BOOL)bypass { return _st ? atomic_load(&_st->bypass) : NO; }
- (void)setBypass:(BOOL)bypass { if (_st) atomic_store(&_st->bypass, bypass); }

- (UInt64)idleAfterFrames { return _st ? atomic_load(&_st->idleAfterFrames) : 0; }
- (void)setIdleAfterFrames:(UInt64)frames { if (_st) atomic_store(&_st->idleAfterFrames, frames); }

- (void)setBypass:(BOOL)bypass forSlot:(NSUInteger)slot {
    if (_st && slot < SFX_PLUGIN_SLOTS) atomic_store(&_st->slotBypass[slot], bypass);
}

- (BOOL)bypassForSlot:(NSUInteger)slot {
    return (_st && slot < SFX_PLUGIN_SLOTS) ? atomic_load(&_st->slotBypass[slot]) : NO;
}

- (BOOL)setRenderBlock:(AURenderBlock)renderBlock maximumFrames:(AUAudioFrameCount)maxFrames {
    return [self setRenderBlock:renderBlock forSlot:0 maximumFrames:maxFrames];
}

- (BOOL)setRenderBlock:(AURenderBlock)renderBlock forSlot:(NSUInteger)slotIndex maximumFrames:(AUAudioFrameCount)maxFrames {
    @synchronized (_slotLock) {
        if (_st == NULL) return YES;
        if (slotIndex >= SFX_PLUGIN_SLOTS) return YES;
        SFXPluginSlot *newSlot = renderBlock ? SFXSlotCreate(renderBlock, maxFrames) : NULL;
        if (renderBlock && newSlot == NULL) os_log_error(SFXLog(), "could not allocate plugin slot");
        if (newSlot) newSlot->pullCounter = &_st->pullCalls;
        SFXPluginSlot *old = atomic_exchange(&_st->slots[slotIndex], newSlot);
        if (old == NULL) return YES;
        // Wait until the IO thread is not inside a render that might still use `old`.
        for (int i = 0; i < 5000; i++) {          // up to ~1 s
            if (atomic_load(&_st->busy) == 0) { SFXSlotFree(old); return YES; }
            usleep(200);
        }
        // The IO thread looks stuck inside the plugin. Leaking is safer than freeing in use.
        os_log_fault(SFXLog(), "render still busy after 1 s; leaking previous plugin slot");
        return NO;
    }
}

- (SFXEngineStats)readStats {
    SFXEngineStats s;
    memset(&s, 0, sizeof(s));
    if (_st == NULL) return s;
    s.inputPeakL  = u2f(atomic_exchange_explicit(&_st->inPeakL, 0, memory_order_relaxed));
    s.inputPeakR  = u2f(atomic_exchange_explicit(&_st->inPeakR, 0, memory_order_relaxed));
    s.outputPeakL = u2f(atomic_exchange_explicit(&_st->outPeakL, 0, memory_order_relaxed));
    s.outputPeakR = u2f(atomic_exchange_explicit(&_st->outPeakR, 0, memory_order_relaxed));
    s.cycles = atomic_load_explicit(&_st->cycles, memory_order_acquire);
    s.renderErrors = atomic_load_explicit(&_st->renderErrors, memory_order_relaxed);
    s.layoutMismatches = atomic_load_explicit(&_st->mismatches, memory_order_relaxed);
    s.lastFrameCount = atomic_load_explicit(&_st->lastFrames, memory_order_relaxed);
    s.lastRenderError = atomic_load_explicit(&_st->lastRenderError, memory_order_relaxed);
    s.pullCalls = atomic_load_explicit(&_st->pullCalls, memory_order_relaxed);
    return s;
}

- (void)processOfflineInput:(const AudioBufferList *)input output:(AudioBufferList *)output {
    if (_st == NULL || self.running) return;
    AudioTimeStamp ts;
    memset(&ts, 0, sizeof(ts));
    SFXIOProc(_device, &ts, input, &ts, output, &ts, _st);
}

@end
