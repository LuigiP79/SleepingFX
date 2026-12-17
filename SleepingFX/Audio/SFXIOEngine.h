//
//  SFXIOEngine.h
//  SleepingFX
//
//  Real-time core. Owns the IOProc of the private aggregate device
//  (process tap as input + real output device as output) and runs
//  tap input -> Audio Unit -> output without locks or allocations.
//

#import <Foundation/Foundation.h>
#import <CoreAudio/CoreAudio.h>
#import <AudioToolbox/AudioToolbox.h>

NS_ASSUME_NONNULL_BEGIN

/// Number of plugin slots, processed in series (slot 0 first).
#define SFX_PLUGIN_SLOTS 3

/// Snapshot of the real-time counters. Peaks are linear (0...1+), the
/// maximum seen since the previous call to -readStats.
typedef struct {
    float inputPeakL;
    float inputPeakR;
    float outputPeakL;
    float outputPeakR;
    uint64_t cycles;            // IOProc calls since start (monotonic)
    uint64_t renderErrors;      // AU render calls that returned an error (monotonic)
    uint64_t layoutMismatches;  // cycles whose buffer layout differed from the expected one (monotonic)
    uint32_t lastFrameCount;    // frames in the most recent cycle
    int32_t lastRenderError;    // OSStatus of the most recent failed render (0 if none)
    uint64_t pullCalls;         // times the plugin pulled input (monotonic)
} SFXEngineStats;

@interface SFXIOEngine : NSObject

/// @param device            The aggregate device whose IOProc we own.
/// @param inputLayout       Channels per input buffer of the device, in order (all of them).
/// @param firstInputBuffer  Index of the first input buffer the engine uses (the tap's). Earlier
///                          input buffers (e.g. the real device's own inputs) are switched off
///                          with kAudioDevicePropertyIOProcStreamUsage and ignored.
/// @param outputLayout      Channels per output buffer (device side), in order.
/// @param passthroughMap    For every output channel (flattened, 0-based), the input channel
///                          copied to it, or -1 for silence. Count must equal total output channels.
///                          Input channels are numbered from 0 at `firstInputBuffer`.
/// @param inputL/inputR     Input channels (as above) fed to the plugin. -1 disables processing.
/// @param outputL/outputR   Output channels (flattened, 0-based) that receive the plugin output.
/// @param capacityFrames    Largest IO cycle we accept (larger cycles are passed through dry).
- (nullable instancetype)initWithDevice:(AudioObjectID)device
                            inputLayout:(NSArray<NSNumber *> *)inputLayout
                       firstInputBuffer:(NSUInteger)firstInputBuffer
                           outputLayout:(NSArray<NSNumber *> *)outputLayout
                         passthroughMap:(NSArray<NSNumber *> *)passthroughMap
                                 inputL:(NSInteger)inputL
                                 inputR:(NSInteger)inputR
                                outputL:(NSInteger)outputL
                                outputR:(NSInteger)outputR
                         capacityFrames:(UInt32)capacityFrames NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

/// Creates the IOProc and starts the device. Returns noErr on success.
- (OSStatus)start;
/// Stops the device and destroys the IOProc. Safe to call repeatedly.
- (void)stop;

@property (nonatomic, readonly) BOOL running;
@property (nonatomic, readonly) AudioObjectID device;

/// When YES the whole plugin chain is skipped (dry signal goes to the output).
@property (atomic) BOOL bypass;

/// Stops rendering the chain after this many frames with digital silence at the input and the
/// output below -120 dBFS, until the input has signal again. 0 (the default) always renders.
@property (atomic) UInt64 idleAfterFrames;

/// Atomically installs (or removes, when nil) the AU render block that the IOProc calls for
/// plugin slot `slot` (0 ..< SFX_PLUGIN_SLOTS). Slots run in series; empty or bypassed slots
/// are skipped. The AU must already have render resources allocated for a stereo,
/// non-interleaved Float32 format at the device sample rate, with maximumFramesToRender >=
/// maxFrames. Blocks (briefly) until the IOProc no longer uses the previous block. Returns YES
/// when the previous AU may be deallocated safely; NO only if the IO thread stayed inside the
/// chain for over a second (the old block is then deliberately leaked; keep its AU alive).
/// Uses its own lock, so it never waits on -start/-stop. Callable from any non-IO thread.
- (BOOL)setRenderBlock:(nullable AURenderBlock)renderBlock
               forSlot:(NSUInteger)slot
         maximumFrames:(AUAudioFrameCount)maxFrames;

/// Same as above for slot 0.
- (BOOL)setRenderBlock:(nullable AURenderBlock)renderBlock maximumFrames:(AUAudioFrameCount)maxFrames;

/// Skips one slot of the chain (the plugin stays loaded).
- (void)setBypass:(BOOL)bypass forSlot:(NSUInteger)slot;
- (BOOL)bypassForSlot:(NSUInteger)slot;

/// Returns counters; peaks are reset to 0 after reading.
- (SFXEngineStats)readStats;

/// Runs one IO cycle on caller-supplied buffers without any hardware (self-tests).
/// Must not be called while the engine is running.
- (void)processOfflineInput:(const AudioBufferList *)input output:(AudioBufferList *)output;

@end

NS_ASSUME_NONNULL_END
