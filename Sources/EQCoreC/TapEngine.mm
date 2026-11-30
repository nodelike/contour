// Core Audio Process Tap engine.
//
// Signal path: other processes playing to the default output device -> tap bound to its first output
// stream (muted while we read it) -> private aggregate clocked by that device -> DSP -> that device.
// A global tap is not used: it adds roughly 20 ms of safety offset in each direction.
//
// Threading:
//   * control queue (serial): owns every HAL object, listener, timer, state transition, and
//     synchronous EqDeviceChangeCallback (invoked before DSP reset & AudioDeviceStart).
//   * notify queue (serial): runs EqStatusChangeCallback asynchronously.
//   * HAL IO thread: runs ioProc only. No ObjC, allocation, locks, or logging there.

#include "eq_core.h"
#include "DspKernel.hpp"

#import <AppKit/NSWorkspace.h>
#import <CoreAudio/AudioHardware.h>
#import <CoreAudio/AudioHardwareTapping.h>
#import <CoreAudio/CATapDescription.h>
#import <Foundation/Foundation.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstddef>
#include <cstdio>
#include <cstring>
#include <memory>
#include <mutex>
#include <new>
#include <string>
#include <unistd.h>
#include <vector>

#if !__has_feature(objc_arc)
#error "TapEngine.mm requires ARC"
#endif

namespace {

using contoureq::DspKernel;

constexpr uint32_t kDefaultBufferFrames = 64;
constexpr uint32_t kWirelessMinBufferFrames = EQ_WIRELESS_MIN_BUFFER_FRAMES;
constexpr uint32_t kScratchFrames = 4096;
constexpr int64_t kDeviceDebounceMs = 50;
constexpr int64_t kOverloadDebounceMs = 150;
constexpr int64_t kOverloadStableResetMs = 30000;
constexpr int64_t kOverloadBackoffStepsMs[] = {2000, 4000, 8000, 16000, 30000};
constexpr int64_t kServiceRestartDelayMs = 250;
constexpr int64_t kWakeDelayMs = 750;
constexpr int64_t kWatchdogPeriodMs = 2000;
constexpr int kStallTicks = 2;
constexpr int kMaxBackoffTicks = 32;
constexpr int kSilentTapTicks = 3;
constexpr auto kPeakCacheWindow = std::chrono::milliseconds(25);
NSString* const kAggregateUIDPrefix = @"com.nodelike.contoureq.agg.";

int64_t monotonicNowMs() {
    return std::chrono::duration_cast<std::chrono::milliseconds>(
               std::chrono::steady_clock::now().time_since_epoch())
        .count();
}

// ---------------------------------------------------------------------------
// HAL property helpers (never called from the IO thread)

AudioObjectPropertyAddress propAddress(AudioObjectPropertySelector selector,
                                       AudioObjectPropertyScope scope = kAudioObjectPropertyScopeGlobal) {
    return {selector, scope, kAudioObjectPropertyElementMain};
}

template <typename T>
bool getProp(AudioObjectID object, AudioObjectPropertySelector selector, T& out,
             AudioObjectPropertyScope scope = kAudioObjectPropertyScopeGlobal) {
    const auto addr = propAddress(selector, scope);
    T value{};
    UInt32 size = sizeof(T);
    if (AudioObjectGetPropertyData(object, &addr, 0, nullptr, &size, &value) != noErr) return false;
    out = value;
    return true;
}

template <typename T>
OSStatus setProp(AudioObjectID object, AudioObjectPropertySelector selector, const T& value,
                 AudioObjectPropertyScope scope = kAudioObjectPropertyScopeGlobal) {
    const auto addr = propAddress(selector, scope);
    return AudioObjectSetPropertyData(object, &addr, 0, nullptr, sizeof(T), &value);
}

NSString* getPropString(AudioObjectID object, AudioObjectPropertySelector selector) {
    CFStringRef value = nullptr;
    return getProp(object, selector, value) && value ? CFBridgingRelease(value) : nil;
}

std::vector<AudioObjectID> getObjectList(AudioObjectID object, AudioObjectPropertySelector selector,
                                         AudioObjectPropertyScope scope = kAudioObjectPropertyScopeGlobal) {
    const auto addr = propAddress(selector, scope);
    UInt32 size = 0;
    if (AudioObjectGetPropertyDataSize(object, &addr, 0, nullptr, &size) != noErr || size == 0) return {};
    std::vector<AudioObjectID> ids(size / sizeof(AudioObjectID));
    if (AudioObjectGetPropertyData(object, &addr, 0, nullptr, &size, ids.data()) != noErr) return {};
    ids.resize(size / sizeof(AudioObjectID));
    return ids;
}

struct StreamShape {
    uint32_t buffers = 0;
    uint32_t channels = 0;
};

StreamShape streamShape(AudioObjectID device, AudioObjectPropertyScope scope) {
    const auto addr = propAddress(kAudioDevicePropertyStreamConfiguration, scope);
    UInt32 size = 0;
    if (AudioObjectGetPropertyDataSize(device, &addr, 0, nullptr, &size) != noErr || size < sizeof(UInt32)) {
        return {};
    }
    std::vector<std::max_align_t> storage(size / sizeof(std::max_align_t) + 1);
    auto* list = reinterpret_cast<AudioBufferList*>(storage.data());
    if (AudioObjectGetPropertyData(device, &addr, 0, nullptr, &size, list) != noErr) return {};
    StreamShape shape{list->mNumberBuffers, 0};
    for (UInt32 i = 0; i < list->mNumberBuffers; ++i) shape.channels += list->mBuffers[i].mNumberChannels;
    return shape;
}

// Truncates on a UTF-8 character boundary.
void copyString(NSString* source, char* dst, size_t capacity) {
    if (!dst || capacity == 0) return;
    NSUInteger used = 0;
    if (source) {
        [source getBytes:dst maxLength:capacity - 1 usedLength:&used encoding:NSUTF8StringEncoding
                 options:0 range:NSMakeRange(0, source.length) remainingRange:nullptr];
    }
    dst[used] = '\0';
}

std::string describeStatus(OSStatus status) {
    const uint32_t code = static_cast<uint32_t>(status);
    char fourcc[5] = {static_cast<char>(code >> 24), static_cast<char>(code >> 16),
                      static_cast<char>(code >> 8), static_cast<char>(code), 0};
    std::string text = std::to_string(status);
    if (std::all_of(fourcc, fourcc + 4, [](char c) { return c >= 32 && c < 127; })) {
        text += std::string(" '") + fourcc + "'";
    }
    return text;
}

// Virtual devices that forward their audio to real hardware from another process.
bool isForwardingRouter(NSString* uid, NSString* name) {
    static NSArray<NSString*>* const markers = @[
        @"EQMDevice", @"eqMac", @"BlackHole", @"Soundflower", @"Loopback", @"Background Music"
    ];
    for (NSString* marker in markers) {
        if ([uid rangeOfString:marker options:NSCaseInsensitiveSearch].location != NSNotFound ||
            [name rangeOfString:marker options:NSCaseInsensitiveSearch].location != NSNotFound) {
            return true;
        }
    }
    return false;
}

bool fillDeviceInfo(AudioObjectID device, EqDeviceInfo& info) {
    const uint32_t channels = streamShape(device, kAudioObjectPropertyScopeOutput).channels;
    if (channels == 0) return false;
    NSString* uid = getPropString(device, kAudioDevicePropertyDeviceUID);
    if (!uid || uid.length == 0 || [uid hasPrefix:kAggregateUIDPrefix]) return false;
    NSString* name = getPropString(device, kAudioObjectPropertyName) ?: uid;

    std::memset(&info, 0, sizeof(info));
    info.device_id = device;
    copyString(uid, info.uid, sizeof(info.uid));
    copyString(name, info.name, sizeof(info.name));
    getProp(device, kAudioDevicePropertyTransportType, info.transport_type);
    getProp(device, kAudioDevicePropertyNominalSampleRate, info.sample_rate);
    info.channels = channels;
    info.is_virtual = info.transport_type == kAudioDeviceTransportTypeVirtual ||
                      info.transport_type == kAudioDeviceTransportTypeAggregate || isForwardingRouter(uid, name);
    return true;
}

AudioObjectID defaultOutputDevice() {
    AudioObjectID device = kAudioObjectUnknown;
    getProp(kAudioObjectSystemObject, kAudioHardwarePropertyDefaultOutputDevice, device);
    return device;
}

AudioObjectID translateOwnProcess() {
    const auto addr = propAddress(kAudioHardwarePropertyTranslatePIDToProcessObject);
    const pid_t pid = getpid();
    AudioObjectID process = kAudioObjectUnknown;
    UInt32 size = sizeof(process);
    return AudioObjectGetPropertyData(kAudioObjectSystemObject, &addr, sizeof(pid), &pid, &size, &process) == noErr
               ? process
               : kAudioObjectUnknown;
}

bool otherProcessPlaysTo(AudioObjectID device) {
    const AudioObjectID self = translateOwnProcess();
    for (AudioObjectID process : getObjectList(kAudioObjectSystemObject, kAudioHardwarePropertyProcessObjectList)) {
        UInt32 running = 0;
        if (process == self || !getProp(process, kAudioProcessPropertyIsRunningOutput, running) || !running) continue;
        const auto outputs = getObjectList(process, kAudioProcessPropertyDevices, kAudioObjectPropertyScopeOutput);
        if (std::find(outputs.begin(), outputs.end(), device) != outputs.end()) return true;
    }
    return false;
}

// ---------------------------------------------------------------------------
// Real-time IO (strictly [[clang::nonblocking]])

struct IOContext {
    DspKernel* dsp = nullptr;
    std::atomic<uint64_t> callbacks{0};
    std::atomic<bool> signal_seen{false};
    uint32_t tap_buffer = 0;  // index of the first tap AudioBuffer in inInputData
    float scratch_in_l[kScratchFrames];
    float scratch_in_r[kScratchFrames];
    float scratch_out_l[kScratchFrames];
    float scratch_out_r[kScratchFrames];
};

static_assert(std::atomic<uint64_t>::is_always_lock_free);
static_assert(std::atomic<bool>::is_always_lock_free);

struct Channel {
    float* data = nullptr;
    uint32_t stride = 0;
    uint32_t frames = 0;
};

Channel channelAt(const AudioBuffer& buffer, uint32_t channel) noexcept [[clang::nonblocking]] {
    const uint32_t stride = buffer.mNumberChannels;
    if (!buffer.mData || stride == 0 || channel >= stride) return {};
    const uint32_t frames = (buffer.mDataByteSize / static_cast<uint32_t>(sizeof(float))) / stride;
    return {static_cast<float*>(buffer.mData) + channel, stride, frames};
}

uint32_t countChannels(const AudioBufferList* list, uint32_t first) noexcept [[clang::nonblocking]] {
    if (!list || first >= list->mNumberBuffers) return 0;
    uint32_t total = 0;
    for (UInt32 b = first; b < list->mNumberBuffers; ++b) total += list->mBuffers[b].mNumberChannels;
    return total;
}

Channel channelInList(const AudioBufferList* list, uint32_t first, uint32_t index) noexcept [[clang::nonblocking]] {
    if (!list || first >= list->mNumberBuffers) return {};
    uint32_t remaining = index;
    for (UInt32 b = first; b < list->mNumberBuffers; ++b) {
        const AudioBuffer& buffer = list->mBuffers[b];
        if (remaining < buffer.mNumberChannels) return channelAt(buffer, remaining);
        remaining -= buffer.mNumberChannels;
    }
    return {};
}

bool hasSignal(const Channel& ch, uint32_t frames) noexcept [[clang::nonblocking]] {
    for (uint32_t i = 0; i < frames; ++i) {
        if (ch.data[i * ch.stride] != 0.0f) return true;
    }
    return false;
}

OSStatus ioProc(AudioObjectID, const AudioTimeStamp*, const AudioBufferList* input, const AudioTimeStamp*,
                AudioBufferList* output, const AudioTimeStamp*, void* client) noexcept [[clang::nonblocking]] {
    auto* context = static_cast<IOContext*>(client);
    context->callbacks.fetch_add(1, std::memory_order_relaxed);
    if (!output) return noErr;

    // Silence everything first: unmatched extra channels and any early return stay clean.
    for (UInt32 i = 0; i < output->mNumberBuffers; ++i) {
        AudioBuffer& buffer = output->mBuffers[i];
        if (buffer.mData) __builtin_memset(buffer.mData, 0, buffer.mDataByteSize);
    }

    const uint32_t in_channels = countChannels(input, context->tap_buffer);
    const uint32_t out_channels = countChannels(output, 0);
    if (in_channels == 0 || out_channels == 0) return noErr;

    const Channel in_l = channelInList(input, context->tap_buffer, 0);
    const Channel raw_in_r = in_channels >= 2 ? channelInList(input, context->tap_buffer, 1) : Channel{};
    const Channel in_r = raw_in_r.data ? raw_in_r : in_l;
    const Channel out_l = channelInList(output, 0, 0);
    const Channel out_r = out_channels >= 2 ? channelInList(output, 0, 1) : Channel{};
    if (!in_l.data || !out_l.data) return noErr;

    uint32_t frames = in_l.frames < in_r.frames ? in_l.frames : in_r.frames;
    if (out_l.frames < frames) frames = out_l.frames;
    if (out_r.data && out_r.frames < frames) frames = out_r.frames;
    if (frames == 0) return noErr;

    bool seen = context->signal_seen.load(std::memory_order_relaxed);
    if (!seen && (hasSignal(in_l, frames) || (in_r.data != in_l.data && hasSignal(in_r, frames)))) {
        context->signal_seen.store(true, std::memory_order_relaxed);
        seen = true;
    }

    const bool in_interleaved = in_l.stride == 2 && in_r.data == in_l.data + 1;
    const bool out_interleaved = out_l.stride == 2 && out_r.data == out_l.data + 1;
    const bool in_planar = in_l.stride == 1 && in_r.stride == 1;
    const bool out_planar = out_r.data && out_l.stride == 1 && out_r.stride == 1;

    if (in_interleaved && out_interleaved) {
        context->dsp->processInterleaved(in_l.data, out_l.data, frames);
    } else if (in_planar && out_planar) {
        context->dsp->processPlanar(in_l.data, in_r.data, out_l.data, out_r.data, frames);
    } else {
        // Mixed layouts, multichannel interleaved output, or a mono device.
        for (uint32_t done = 0; done < frames;) {
            const uint32_t remaining = frames - done;
            const uint32_t chunk = remaining < kScratchFrames ? remaining : kScratchFrames;
            for (uint32_t i = 0; i < chunk; ++i) {
                context->scratch_in_l[i] = in_l.data[(done + i) * in_l.stride];
                context->scratch_in_r[i] = in_r.data[(done + i) * in_r.stride];
            }
            context->dsp->processPlanar(context->scratch_in_l, context->scratch_in_r, context->scratch_out_l,
                                        context->scratch_out_r, chunk);
            for (uint32_t i = 0; i < chunk; ++i) {
                if (out_r.data) {
                    out_l.data[(done + i) * out_l.stride] = context->scratch_out_l[i];
                    out_r.data[(done + i) * out_r.stride] = context->scratch_out_r[i];
                } else {
                    out_l.data[(done + i) * out_l.stride] =
                        0.5f * (context->scratch_out_l[i] + context->scratch_out_r[i]);
                }
            }
            done += chunk;
        }
    }

    // Copy matching extra channels (3+) dry so multichannel DACs pass surround/aux cleanly.
    const uint32_t shared_channels = in_channels < out_channels ? in_channels : out_channels;
    for (uint32_t ch = 2; ch < shared_channels; ++ch) {
        const Channel src = channelInList(input, context->tap_buffer, ch);
        const Channel dst = channelInList(output, 0, ch);
        if (!src.data || !dst.data) continue;
        uint32_t copy_frames = frames;
        if (src.frames < copy_frames) copy_frames = src.frames;
        if (dst.frames < copy_frames) copy_frames = dst.frames;
        if (copy_frames == 0) continue;

        if (!seen && hasSignal(src, copy_frames)) {
            context->signal_seen.store(true, std::memory_order_relaxed);
            seen = true;
        }
        for (uint32_t i = 0; i < copy_frames; ++i) {
            const float sample = src.data[i * src.stride];
            dst.data[i * dst.stride] = __builtin_isfinite(sample) ? sample : 0.0f;
        }
    }
    return noErr;
}

// Only used to make coreaudiod publish our process object.
OSStatus idleProc(AudioObjectID, const AudioTimeStamp*, const AudioBufferList*, const AudioTimeStamp*,
                  AudioBufferList*, const AudioTimeStamp*, void*) noexcept [[clang::nonblocking]] {
    return noErr;
}

// Engine lifecycle. Every state except Idle means the client wants audio running.
enum class Phase { Idle, Live, Pending, Failed, Blocked, Asleep };
enum class TapSignal { Waiting, Active, SilentWarned };

struct BuildResult {
    Phase phase;
    EqEngineStatus status;
    std::string message;
};

BuildResult failure(std::string message, Phase phase = Phase::Failed) {
    return {phase, EQ_STATUS_ERROR, std::move(message)};
}

BuildResult osFailure(const char* what, OSStatus status) {
    if (status == kAudioDevicePermissionsError || status == kAudioHardwareIllegalOperationError) {
        return {Phase::Blocked, EQ_STATUS_NO_PERMISSION,
                std::string(what) + " was refused (" + describeStatus(status) +
                    "). Allow ContourEQ under System Settings > Privacy & Security > Screen & System Audio Recording."};
    }
    return failure(std::string(what) + " failed: " + describeStatus(status));
}

dispatch_time_t afterMs(int64_t milliseconds) {
    return dispatch_time(DISPATCH_TIME_NOW, milliseconds * static_cast<int64_t>(NSEC_PER_MSEC));
}

}  // namespace

// ---------------------------------------------------------------------------

struct EqEngine {
    // Lets queued blocks outlive the engine safely. Only touched on the control queue.
    struct Liveness {
        EqEngine* engine;
    };

    dispatch_queue_t control;
    dispatch_queue_t notify;
    std::shared_ptr<Liveness> live;
    std::shared_ptr<std::atomic<bool>> destroyed = std::make_shared<std::atomic<bool>>(false);

    // Guards the non-real-time side of the DSP kernel.
    mutable std::mutex dsp_mutex;
    mutable DspKernel dsp{DspKernel::kDefaultSampleRate};
    EqParams params = eq_params_default_flat();
    mutable std::chrono::steady_clock::time_point peaks_read_at{};
    mutable float input_peak = DspKernel::kMeterFloorDbfs;
    mutable float output_peak = DspKernel::kMeterFloorDbfs;
    mutable bool clipped = false;

    mutable std::mutex metrics_mutex;
    EqMetrics snapshot{};
    IOContext io;

    // Everything below belongs to the control queue.
    Phase phase = Phase::Idle;
    uint32_t target_frames = kDefaultBufferFrames;
    uint32_t effective_frames = kDefaultBufferFrames;

    AudioObjectID tap = kAudioObjectUnknown;
    AudioObjectID aggregate = kAudioObjectUnknown;
    AudioDeviceIOProcID proc = nullptr;
    AudioObjectID target = kAudioObjectUnknown;
    NSString* target_uid = nil;
    uint32_t target_transport = 0;
    size_t tap_stream_index = 0;
    NSString* notified_uid = nil;
    double built_rate = 0.0;

    AudioObjectPropertyListenerBlock default_listener = nil;
    AudioObjectPropertyListenerBlock restart_listener = nil;
    AudioObjectPropertyListenerBlock rate_listener = nil;
    AudioObjectID rate_listener_device = kAudioObjectUnknown;
    AudioObjectPropertyListenerBlock alive_listener = nil;
    AudioObjectID alive_listener_device = kAudioObjectUnknown;
    AudioObjectPropertyListenerBlock overload_listener = nil;
    AudioObjectID overload_listener_device = kAudioObjectUnknown;
    AudioObjectPropertyListenerBlock buffer_listener = nil;
    AudioObjectID buffer_listener_device = kAudioObjectUnknown;
    id sleep_observer = nil;
    id wake_observer = nil;
    dispatch_source_t watchdog = nil;
    dispatch_source_t overload_source = nil;

    uint64_t audio_session = 0;
    std::shared_ptr<std::atomic<uint64_t>> overload_session = std::make_shared<std::atomic<uint64_t>>(0);

    uint64_t rebuild_generation = 0;
    uint64_t device_generation = 0;
    uint64_t rate_generation = 0;
    uint64_t overload_generation = 0;
    uint64_t alive_generation = 0;
    bool overload_pending = false;
    EqOverloadBackoff overload_backoff{};

    struct Health {
        uint64_t callbacks = 0;
        int stalled_ticks = 0;
        int silent_ticks = 0;
        TapSignal signal = TapSignal::Waiting;
    } health;

    struct Backoff {
        int stall_limit = kStallTicks;
        int retry_limit = 1;
        int retry_ticks = 0;
    } backoff;

    EqDeviceChangeCallback device_callback = nullptr;
    void* device_context = nullptr;
    EqStatusChangeCallback status_callback = nullptr;
    void* status_context = nullptr;

    static inline char control_key = 0;
    static inline char notify_key = 0;

    EqEngine() {
        dispatch_queue_attr_t attr =
            dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0);
        control = dispatch_queue_create("com.nodelike.contoureq.engine.control", attr);
        notify = dispatch_queue_create("com.nodelike.contoureq.engine.notify", attr);
        dispatch_queue_set_specific(control, &control_key, this, nullptr);
        dispatch_queue_set_specific(notify, &notify_key, this, nullptr);
        live = std::make_shared<Liveness>(Liveness{this});
        io.dsp = &dsp;
        dsp.setParams(params);
        snapshot.status = EQ_STATUS_STOPPED;
        snapshot.input_peak_dbfs = DspKernel::kMeterFloorDbfs;
        snapshot.output_peak_dbfs = DspKernel::kMeterFloorDbfs;
        std::fill_n(snapshot.band_levels_dbfs, EQ_NUM_BANDS, DspKernel::kMeterFloorDbfs);
    }

    void onControl(dispatch_block_t block) {
        if (dispatch_get_specific(&control_key) == this) {
            block();
        } else {
            dispatch_sync(control, block);
        }
    }

    template <typename Fn>
    void withMetrics(Fn&& fn) {
        std::lock_guard<std::mutex> lock(metrics_mutex);
        fn(snapshot);
    }

    void scheduleAfter(int64_t delay_ms, uint64_t& counter, void (^action)(EqEngine*)) {
        const uint64_t generation = ++counter;
        const auto token = live;
        uint64_t* counter_ptr = &counter;
        dispatch_after(afterMs(delay_ms), control, ^{
            EqEngine* engine = token->engine;
            if (engine && generation == *counter_ptr) {
                @autoreleasepool {
                    action(engine);
                }
            }
        });
    }

    // ---- status & callbacks ------------------------------------------------

    void setStatus(EqEngineStatus status, const std::string& message) {
        withMetrics([&](EqMetrics& m) {
            m.status = status;
            if (status == EQ_STATUS_ERROR || status == EQ_STATUS_NO_PERMISSION) {
                std::snprintf(m.last_error, sizeof(m.last_error), "%s", message.c_str());
            } else if (status == EQ_STATUS_RUNNING || status == EQ_STATUS_STOPPED) {
                m.last_error[0] = '\0';
            }
        });
        emitStatus(status, message);
    }

    void emitStatus(EqEngineStatus status, const std::string& message) {
        if (!status_callback) return;
        const EqStatusChangeCallback callback = status_callback;
        void* context = status_context;
        const std::string text = message;
        const auto cancelled = destroyed;
        dispatch_async(notify, ^{
            if (!cancelled->load(std::memory_order_acquire)) callback(status, text.c_str(), context);
        });
    }

    // Synchronously notifies client of a new default output UID and lets it supply the device's
    // EQ parameters before DSP reset and AudioDeviceStart, preventing any wrong-EQ transient.
    void resolveDeviceChange(const EqDeviceInfo& device, NSString* output_uid) {
        if (notified_uid && [notified_uid isEqualToString:output_uid]) return;
        notified_uid = output_uid;
        if (!device_callback || destroyed->load(std::memory_order_acquire)) return;

        EqParams resolved{};
        {
            std::lock_guard<std::mutex> lock(dsp_mutex);
            resolved = params;
        }
        if (device_callback(&device, &resolved, device_context)) {
            std::lock_guard<std::mutex> lock(dsp_mutex);
            params = resolved;
            dsp.setParams(params);
        }
    }

    // ---- audio objects -----------------------------------------------------

    // Never tap ourselves: without our own process object there is no safe exclusion list.
    AudioObjectID ownProcessObject(AudioObjectID output) {
        AudioObjectID process = translateOwnProcess();
        if (process != kAudioObjectUnknown) return process;

        AudioDeviceIOProcID registration = nullptr;
        const OSStatus created = AudioDeviceCreateIOProcID(output, idleProc, nullptr, &registration);
        for (int attempt = 0; attempt < 50 && process == kAudioObjectUnknown &&
                              !destroyed->load(std::memory_order_acquire);
             ++attempt) {
            usleep(10000);
            process = translateOwnProcess();
        }
        if (created == noErr && registration) AudioDeviceDestroyIOProcID(output, registration);
        return process;
    }

    BuildResult buildAudio() {
        EqDeviceInfo device{};
        const AudioObjectID output = defaultOutputDevice();
        if (output == kAudioObjectUnknown || !fillDeviceInfo(output, device)) {
            return failure("No usable default output device", Phase::Blocked);
        }
        NSString* output_uid = [NSString stringWithUTF8String:device.uid];
        if (!output_uid || output_uid.length == 0) {
            return failure("Default output device has an unreadable UID", Phase::Blocked);
        }
        target = output;
        target_uid = output_uid;
        target_transport = device.transport_type;
        withMetrics([&](EqMetrics& m) {
            std::memcpy(m.active_device_uid, device.uid, sizeof(m.active_device_uid));
            std::memcpy(m.active_device_name, device.name, sizeof(m.active_device_name));
        });

        // Resolve and install the target device's profile synchronously before tap/IO starts.
        resolveDeviceChange(device, output_uid);

        const AudioObjectID self = ownProcessObject(output);
        if (self == kAudioObjectUnknown) {
            return failure("Core Audio has no process object for ContourEQ; refusing to create a tap that includes itself");
        }

        CATapDescription* description = [[CATapDescription alloc] initExcludingProcesses:@[ @(self) ]
                                                                           andDeviceUID:output_uid
                                                                             withStream:0];
        description.name = @"ContourEQ Process Tap";
        description.muteBehavior = CATapMutedWhenTapped;
        description.privateTap = YES;

        OSStatus status = AudioHardwareCreateProcessTap(description, &tap);
        if (status != noErr || tap == kAudioObjectUnknown) {
            tap = kAudioObjectUnknown;
            return osFailure("Creating the process tap", status);
        }

        NSDictionary* composition = @{
            @(kAudioAggregateDeviceUIDKey) : [kAggregateUIDPrefix stringByAppendingString:NSUUID.UUID.UUIDString],
            @(kAudioAggregateDeviceNameKey) : @"ContourEQ Private Aggregate",
            @(kAudioAggregateDeviceIsPrivateKey) : @YES,
            @(kAudioAggregateDeviceIsStackedKey) : @NO,
            @(kAudioAggregateDeviceMainSubDeviceKey) : output_uid,
            @(kAudioAggregateDeviceClockDeviceKey) : output_uid,
            @(kAudioAggregateDeviceSubDeviceListKey) : @[ @{@(kAudioSubDeviceUIDKey) : output_uid} ],
            // The tap runs on the output device's own clock; drift compensation would resample and add latency.
            @(kAudioAggregateDeviceTapListKey) : @[ @{
                @(kAudioSubTapUIDKey) : description.UUID.UUIDString,
                @(kAudioSubTapDriftCompensationKey) : @NO
            } ],
            @(kAudioAggregateDeviceTapAutoStartKey) : @YES,
        };
        status = AudioHardwareCreateAggregateDevice((__bridge CFDictionaryRef)composition, &aggregate);
        if (status != noErr || aggregate == kAudioObjectUnknown) {
            aggregate = kAudioObjectUnknown;
            return osFailure("Creating the private aggregate device", status);
        }

        // The aggregate publishes its streams asynchronously. Sub-device inputs come first,
        // tap streams are appended after them.
        const size_t hardware_input_streams =
            getObjectList(output, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput).size();
        const uint32_t hardware_input_buffers = streamShape(output, kAudioObjectPropertyScopeInput).buffers;
        size_t input_streams = 0;
        bool streams_ready = false;
        for (int attempt = 0; attempt < 400 && !destroyed->load(std::memory_order_acquire); ++attempt) {
            input_streams = getObjectList(aggregate, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput).size();
            if (input_streams > hardware_input_streams &&
                streamShape(aggregate, kAudioObjectPropertyScopeInput).buffers > hardware_input_buffers &&
                streamShape(aggregate, kAudioObjectPropertyScopeOutput).channels > 0) {
                streams_ready = true;
                break;
            }
            usleep(5000);
        }
        if (!streams_ready) {
            return failure("The aggregate device did not publish its tap and output streams");
        }

        tap_stream_index = hardware_input_streams;
        setBufferSize();

        double rate = 0.0;
        if (!getProp(aggregate, kAudioDevicePropertyNominalSampleRate, rate) || rate <= 0.0) {
            rate = device.sample_rate > 0.0 ? device.sample_rate : DspKernel::kDefaultSampleRate;
        }
        double current_output_rate = 0.0;
        if (!getProp(output, kAudioDevicePropertyNominalSampleRate, current_output_rate) || current_output_rate <= 0.0) {
            current_output_rate = device.sample_rate > 0.0 ? device.sample_rate : rate;
        }
        built_rate = current_output_rate;
        {
            std::lock_guard<std::mutex> lock(dsp_mutex);
            dsp.reset(rate);
            dsp.setParams(params);
            peaks_read_at = {};
            input_peak = DspKernel::kMeterFloorDbfs;
            output_peak = DspKernel::kMeterFloorDbfs;
            clipped = false;
        }

        io.tap_buffer = hardware_input_buffers;
        io.signal_seen.store(false, std::memory_order_relaxed);

        status = AudioDeviceCreateIOProcID(aggregate, ioProc, &io, &proc);
        if (status != noErr || !proc) {
            proc = nullptr;
            return osFailure("Registering the IOProc", status);
        }
        if (hardware_input_streams > 0) disableHardwareInputs(input_streams, hardware_input_streams);
        ++audio_session;
        overload_session->store(0, std::memory_order_release);
        addRateListener(output);
        addAliveListener(output);
        addOverloadListener(aggregate, audio_session);
        addBufferSizeListener(aggregate);

        status = AudioDeviceStart(aggregate, proc);
        if (status != noErr) return osFailure("Starting the aggregate device", status);

        updateLatency(rate);
        health = {.callbacks = io.callbacks.load(std::memory_order_relaxed)};
        return {Phase::Live, EQ_STATUS_RUNNING, std::string("Running on ") + device.name};
    }

    void setBufferSize() {
        uint32_t min_frames = 0;
        uint32_t max_frames = 0;
        AudioValueRange range{};
        if (getProp(aggregate, kAudioDevicePropertyBufferFrameSizeRange, range) &&
            std::isfinite(range.mMaximum) && range.mMaximum > 0.0) {
            const double max_clamped = std::min(range.mMaximum, static_cast<double>(UINT32_MAX));
            const double min_clamped =
                std::isfinite(range.mMinimum) ? std::clamp(range.mMinimum, 0.0, max_clamped) : 0.0;
            min_frames = static_cast<uint32_t>(std::ceil(min_clamped));
            max_frames = static_cast<uint32_t>(std::floor(max_clamped));
        }
        const UInt32 frames =
            eq_engine_effective_buffer_frames(target_frames, target_transport, min_frames, max_frames);
        effective_frames = frames;
        setProp(aggregate, kAudioDevicePropertyBufferFrameSize, frames);
    }

    // Keeps the output device's own microphone streams closed.
    void disableHardwareInputs(size_t total, size_t hardware) {
        const size_t size = offsetof(AudioHardwareIOProcStreamUsage, mStreamIsOn) + total * sizeof(UInt32);
        std::vector<std::max_align_t> storage(size / sizeof(std::max_align_t) + 1);
        auto* usage = reinterpret_cast<AudioHardwareIOProcStreamUsage*>(storage.data());
        usage->mIOProc = reinterpret_cast<void*>(proc);
        usage->mNumberStreams = static_cast<UInt32>(total);
        for (size_t i = 0; i < total; ++i) usage->mStreamIsOn[i] = i >= hardware ? 1 : 0;
        const auto addr = propAddress(kAudioDevicePropertyIOProcStreamUsage, kAudioObjectPropertyScopeInput);
        const OSStatus status =
            AudioObjectSetPropertyData(aggregate, &addr, 0, nullptr, static_cast<UInt32>(size), usage);
        if (status != noErr) NSLog(@"ContourEQ: could not disable hardware input streams: %d", static_cast<int>(status));
    }

    void updateLatency(double rate) {
        UInt32 frames = 0;
        if (!getProp(aggregate, kAudioDevicePropertyBufferFrameSize, frames) || frames == 0) {
            frames = effective_frames ? effective_frames : target_frames;
        }

        EqLatencyInput input{};
        input.sample_rate = rate;
        input.buffer_frames = frames;

        UInt32 value = 0;
        if (getProp(target, kAudioDevicePropertyLatency, value, kAudioObjectPropertyScopeOutput)) {
            input.output_device_latency = value;
        }
        if (getProp(target, kAudioDevicePropertySafetyOffset, value, kAudioObjectPropertyScopeOutput)) {
            input.output_safety_offset = value;
        }
        const auto output_streams = getObjectList(target, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput);
        if (!output_streams.empty() && getProp(output_streams.front(), kAudioStreamPropertyLatency, value)) {
            input.output_stream_latency = value;
        }
        if (getProp(target, kAudioDevicePropertyLatency, value, kAudioObjectPropertyScopeInput)) {
            input.target_input_latency = value;
        }
        if (getProp(aggregate, kAudioDevicePropertyLatency, value, kAudioObjectPropertyScopeInput)) {
            input.aggregate_input_latency = value;
        }
        if (getProp(aggregate, kAudioDevicePropertySafetyOffset, value, kAudioObjectPropertyScopeInput)) {
            input.aggregate_input_safety_offset = value;
        }
        const auto input_streams = getObjectList(aggregate, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput);
        if (tap_stream_index < input_streams.size() &&
            getProp(input_streams[tap_stream_index], kAudioStreamPropertyLatency, value)) {
            input.tap_stream_latency = value;
        }

        const EqLatencyEstimate estimate = eq_engine_compute_latency(&input);

        withMetrics([&](EqMetrics& m) {
            m.sample_rate = rate;
            m.buffer_frames = frames;
            m.output_latency_ms = estimate.output_latency_ms;
            m.estimated_total_latency_ms = estimate.estimated_total_latency_ms;
        });
    }

    // Idempotent. Order matters: stop IO (unmutes other processes), then destroy outward.
    void teardownAudio() {
        ++rate_generation;
        ++overload_generation;
        ++alive_generation;
        ++audio_session;
        overload_pending = false;
        removeRateListener();
        removeAliveListener();
        removeOverloadListener();
        removeBufferSizeListener();
        if (proc && aggregate != kAudioObjectUnknown) {
            AudioDeviceStop(aggregate, proc);
            AudioDeviceDestroyIOProcID(aggregate, proc);
        }
        overload_session->store(0, std::memory_order_release);
        proc = nullptr;
        if (aggregate != kAudioObjectUnknown) AudioHardwareDestroyAggregateDevice(aggregate);
        aggregate = kAudioObjectUnknown;
        if (tap != kAudioObjectUnknown) AudioHardwareDestroyProcessTap(tap);
        tap = kAudioObjectUnknown;
        target = kAudioObjectUnknown;
        target_uid = nil;
        target_transport = 0;
        effective_frames = target_frames;
        tap_stream_index = 0;
        built_rate = 0.0;
    }

    // ---- lifecycle ---------------------------------------------------------

    void buildAndPublish() {
        teardownAudio();
        const BuildResult result = buildAudio();
        if (result.phase != Phase::Live) teardownAudio();
        phase = result.phase;
        if (phase == Phase::Live) backoff.retry_limit = 1;
        backoff.retry_ticks = 0;
        setStatus(result.status, result.message);
    }

    void rebuild(const std::string& reason) {
        if (phase == Phase::Idle || phase == Phase::Asleep) return;
        ++rebuild_generation;
        setStatus(EQ_STATUS_RECOVERING, reason);
        buildAndPublish();
    }

    void scheduleRebuild(int64_t delay_ms, const std::string& reason) {
        phase = Phase::Pending;
        setStatus(EQ_STATUS_RECOVERING, reason);
        const std::string why = reason;
        scheduleAfter(delay_ms, rebuild_generation, ^(EqEngine* engine) {
            engine->rebuild(why);
        });
    }

    void defaultDeviceChanged() {
        scheduleAfter(kDeviceDebounceMs, device_generation, ^(EqEngine* engine) {
            if (engine->phase == Phase::Idle || engine->phase == Phase::Asleep) return;
            const AudioObjectID device = defaultOutputDevice();
            NSString* uid = getPropString(device, kAudioDevicePropertyDeviceUID);
            const bool same = device == engine->target && uid && [uid isEqualToString:engine->target_uid ?: @""];
            if (same && engine->phase == Phase::Live) return;
            engine->backoff.retry_limit = 1;
            eq_overload_backoff_reset(&engine->overload_backoff);
            engine->rebuild("Default output device changed");
        });
    }

    void sampleRateChanged() {
        scheduleAfter(kDeviceDebounceMs, rate_generation, ^(EqEngine* engine) {
            if (engine->phase != Phase::Live) return;
            double rate = 0.0;
            if (getProp(engine->target, kAudioDevicePropertyNominalSampleRate, rate) &&
                std::abs(rate - engine->built_rate) > 0.5) {
                engine->rebuild("Output sample rate changed");
            }
        });
    }

    void deviceAliveChanged() {
        if (phase != Phase::Live) return;
        UInt32 alive = 1;
        if (getProp(target, kAudioDevicePropertyDeviceIsAlive, alive) && alive != 0) return;

        scheduleAfter(kDeviceDebounceMs, alive_generation, ^(EqEngine* engine) {
            if (engine->phase != Phase::Live) return;
            UInt32 still_alive = 1;
            if (getProp(engine->target, kAudioDevicePropertyDeviceIsAlive, still_alive) && still_alive != 0) return;
            engine->backoff.retry_limit = 1;
            eq_overload_backoff_reset(&engine->overload_backoff);
            engine->withMetrics([](EqMetrics& m) { ++m.recovery_count; });
            engine->rebuild("Output device disconnected");
        });
    }

    void processorOverloaded() {
        if (phase != Phase::Live) return;
        if (overload_session->load(std::memory_order_acquire) != audio_session) return;
        if (overload_pending) return;

        overload_pending = true;
        const int64_t delay_ms = eq_overload_backoff_next_delay_ms(&overload_backoff, monotonicNowMs());
        NSLog(@"ContourEQ: HAL processor overload on %@; scheduling recovery in %lld ms",
              target_uid ?: @"unknown", static_cast<long long>(delay_ms));
        scheduleAfter(delay_ms, overload_generation, ^(EqEngine* engine) {
            engine->overload_pending = false;
            if (engine->phase != Phase::Live) return;
            eq_overload_backoff_record_recovery(&engine->overload_backoff, monotonicNowMs());
            engine->withMetrics([](EqMetrics& m) { ++m.recovery_count; });
            engine->rebuild("Audio IO overload");
        });
    }

    void bufferSizeChanged() {
        if (phase != Phase::Live || aggregate == kAudioObjectUnknown) return;
        double rate = 0.0;
        if (!getProp(aggregate, kAudioDevicePropertyNominalSampleRate, rate) || rate <= 0.0) {
            rate = built_rate > 0.0 ? built_rate : DspKernel::kDefaultSampleRate;
        }
        updateLatency(rate);
    }

    // A restarted coreaudiod has forgotten every object and listener we had.
    void serviceRestarted() {
        if (phase == Phase::Idle) return;
        removeSystemListeners();
        teardownAudio();
        addSystemListeners();
        withMetrics([](EqMetrics& m) { ++m.recovery_count; });
        if (phase != Phase::Asleep) scheduleRebuild(kServiceRestartDelayMs, "Core Audio service restarted");
    }

    void willSleep() {
        if (phase == Phase::Idle) return;
        phase = Phase::Asleep;
        ++rebuild_generation;
        teardownAudio();
        setStatus(EQ_STATUS_RECOVERING, "System going to sleep");
    }

    void didWake() {
        if (phase != Phase::Asleep) return;
        backoff.retry_limit = 1;
        scheduleRebuild(kWakeDelayMs, "System woke from sleep");
    }

    void watchdogTick() {
        if (phase == Phase::Failed) {
            if (++backoff.retry_ticks < backoff.retry_limit) return;
            backoff.retry_limit = std::min(backoff.retry_limit * 2, kMaxBackoffTicks);
            buildAndPublish();
            return;
        }
        if (phase != Phase::Live) return;

        // With tap auto-start the IOProc may idle until some process plays audio,
        // so a stall only counts while another process is playing to the tapped device.
        const bool playing = otherProcessPlaysTo(target);
        const uint64_t callbacks = io.callbacks.load(std::memory_order_relaxed);
        if (callbacks != health.callbacks) {
            health.callbacks = callbacks;
            health.stalled_ticks = 0;
            backoff.stall_limit = kStallTicks;
            checkForSilentTap(playing);
            return;
        }
        if (!playing) {
            health.stalled_ticks = 0;
            return;
        }
        if (++health.stalled_ticks < backoff.stall_limit) return;

        backoff.stall_limit = std::min(backoff.stall_limit * 2, kMaxBackoffTicks);
        withMetrics([](EqMetrics& m) { ++m.recovery_count; });
        rebuild("Audio callbacks stalled");
    }

    // Without the System Audio Recording grant the tap can run and deliver only zeros.
    void checkForSilentTap(bool playing) {
        if (io.signal_seen.load(std::memory_order_relaxed)) {
            if (health.signal == TapSignal::SilentWarned) {
                withMetrics([](EqMetrics& m) { m.last_error[0] = '\0'; });
                emitStatus(EQ_STATUS_RUNNING, "Tap signal active");
            }
            health.signal = TapSignal::Active;
            health.silent_ticks = 0;
            return;
        }
        if (!playing || health.signal == TapSignal::SilentWarned || ++health.silent_ticks < kSilentTapTicks) return;
        health.signal = TapSignal::SilentWarned;
        const char* warning =
            "Tap is delivering only silence while audio plays; check the System Audio Recording permission";
        withMetrics([&](EqMetrics& m) { std::snprintf(m.last_error, sizeof(m.last_error), "%s", warning); });
        emitStatus(EQ_STATUS_RUNNING, warning);
    }

    // ---- listeners ---------------------------------------------------------

    bool installListener(AudioObjectID object, AudioObjectPropertySelector selector,
                         AudioObjectPropertyListenerBlock __strong& slot, dispatch_block_t handler) {
        if (slot) return true;
        AudioObjectPropertyListenerBlock block = ^(UInt32, const AudioObjectPropertyAddress*) { handler(); };
        const auto addr = propAddress(selector);
        if (AudioObjectAddPropertyListenerBlock(object, &addr, control, block) != noErr) return false;
        slot = block;
        return true;
    }

    void removeListener(AudioObjectID object, AudioObjectPropertySelector selector,
                        AudioObjectPropertyListenerBlock __strong& slot) {
        if (!slot) return;
        const auto addr = propAddress(selector);
        AudioObjectRemovePropertyListenerBlock(object, &addr, control, slot);
        slot = nil;
    }

    void addSystemListeners() {
        const auto token = live;
        installListener(kAudioObjectSystemObject, kAudioHardwarePropertyDefaultOutputDevice, default_listener, ^{
            if (token->engine) token->engine->defaultDeviceChanged();
        });
        installListener(kAudioObjectSystemObject, kAudioHardwarePropertyServiceRestarted, restart_listener, ^{
            if (token->engine) token->engine->serviceRestarted();
        });
    }

    void removeSystemListeners() {
        removeListener(kAudioObjectSystemObject, kAudioHardwarePropertyDefaultOutputDevice, default_listener);
        removeListener(kAudioObjectSystemObject, kAudioHardwarePropertyServiceRestarted, restart_listener);
    }

    void addRateListener(AudioObjectID device) {
        removeRateListener();
        const auto token = live;
        if (installListener(device, kAudioDevicePropertyNominalSampleRate, rate_listener, ^{
                if (token->engine) token->engine->sampleRateChanged();
            })) {
            rate_listener_device = device;
        }
    }

    void removeRateListener() {
        removeListener(rate_listener_device, kAudioDevicePropertyNominalSampleRate, rate_listener);
        rate_listener_device = kAudioObjectUnknown;
    }

    void addAliveListener(AudioObjectID device) {
        removeAliveListener();
        const auto token = live;
        if (installListener(device, kAudioDevicePropertyDeviceIsAlive, alive_listener, ^{
                if (token->engine) token->engine->deviceAliveChanged();
            })) {
            alive_listener_device = device;
        }
    }

    void removeAliveListener() {
        removeListener(alive_listener_device, kAudioDevicePropertyDeviceIsAlive, alive_listener);
        alive_listener_device = kAudioObjectUnknown;
    }

    void addOverloadListener(AudioObjectID device, uint64_t session) {
        removeOverloadListener();
        if (!overload_source) return;
        // CoreAudio dispatches kAudioDeviceProcessorOverload synchronously from the IO thread when
        // given a dispatch queue; passing a null queue and coalescing onto a DATA_ADD source avoids
        // blocking the IO thread or deadlocking with AudioDeviceStop on the control queue.
        dispatch_source_t source = overload_source;
        const auto session_slot = overload_session;
        AudioObjectPropertyListenerBlock block = ^(UInt32, const AudioObjectPropertyAddress*) {
            session_slot->store(session, std::memory_order_release);
            dispatch_source_merge_data(source, 1);
        };
        const auto addr = propAddress(kAudioDeviceProcessorOverload, kAudioObjectPropertyScopeWildcard);
        if (AudioObjectAddPropertyListenerBlock(device, &addr, nullptr, block) == noErr) {
            overload_listener = block;
            overload_listener_device = device;
        }
    }

    void removeOverloadListener() {
        if (!overload_listener) return;
        const auto addr = propAddress(kAudioDeviceProcessorOverload, kAudioObjectPropertyScopeWildcard);
        AudioObjectRemovePropertyListenerBlock(overload_listener_device, &addr, nullptr, overload_listener);
        overload_listener = nil;
        overload_listener_device = kAudioObjectUnknown;
    }

    void addBufferSizeListener(AudioObjectID device) {
        removeBufferSizeListener();
        const auto token = live;
        if (installListener(device, kAudioDevicePropertyBufferFrameSize, buffer_listener, ^{
                if (token->engine) token->engine->bufferSizeChanged();
            })) {
            buffer_listener_device = device;
        }
    }

    void removeBufferSizeListener() {
        removeListener(buffer_listener_device, kAudioDevicePropertyBufferFrameSize, buffer_listener);
        buffer_listener_device = kAudioObjectUnknown;
    }

    void startOverloadSource() {
        if (overload_source) return;
        overload_source = dispatch_source_create(DISPATCH_SOURCE_TYPE_DATA_ADD, 0, 0, control);
        const auto token = live;
        dispatch_source_set_event_handler(overload_source, ^{
            if (token->engine) {
                @autoreleasepool {
                    token->engine->processorOverloaded();
                }
            }
        });
        dispatch_resume(overload_source);
    }

    void stopOverloadSource() {
        if (overload_source) dispatch_source_cancel(overload_source);
        overload_source = nil;
    }

    // Delivered on the main thread; the synchronous hop holds off sleep until teardown is done.
    void addPowerObservers() {
        if (sleep_observer) return;
        const auto token = live;
        const auto cancelled = destroyed;
        dispatch_queue_t queue = control;
        NSNotificationCenter* center = NSWorkspace.sharedWorkspace.notificationCenter;
        sleep_observer = [center addObserverForName:NSWorkspaceWillSleepNotification object:nil queue:nil
                                         usingBlock:^(NSNotification*) {
                                             if (cancelled->load(std::memory_order_acquire)) return;
                                             dispatch_sync(queue, ^{
                                                 if (token->engine) token->engine->willSleep();
                                             });
                                         }];
        wake_observer = [center addObserverForName:NSWorkspaceDidWakeNotification object:nil queue:nil
                                        usingBlock:^(NSNotification*) {
                                            if (cancelled->load(std::memory_order_acquire)) return;
                                            dispatch_async(queue, ^{
                                                if (token->engine) token->engine->didWake();
                                            });
                                        }];
    }

    void removePowerObservers() {
        NSNotificationCenter* center = NSWorkspace.sharedWorkspace.notificationCenter;
        if (sleep_observer) [center removeObserver:sleep_observer];
        if (wake_observer) [center removeObserver:wake_observer];
        sleep_observer = nil;
        wake_observer = nil;
    }

    void startWatchdog() {
        if (watchdog) return;
        watchdog = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, control);
        dispatch_source_set_timer(watchdog, afterMs(kWatchdogPeriodMs),
                                  static_cast<uint64_t>(kWatchdogPeriodMs) * NSEC_PER_MSEC, 100 * NSEC_PER_MSEC);
        const auto token = live;
        dispatch_source_set_event_handler(watchdog, ^{
            if (token->engine) {
                @autoreleasepool {
                    token->engine->watchdogTick();
                }
            }
        });
        dispatch_resume(watchdog);
    }

    void stopWatchdog() {
        if (watchdog) dispatch_source_cancel(watchdog);
        watchdog = nil;
    }

    // Keeps listeners, power observers, and watchdog active even when the initial build fails
    // so device hot-plug, coreaudiod restart, wake, or transient HAL recovery all happen here.
    bool start(uint32_t frames) {
        if (!live->engine) return false;
        stopInternal(false);
        target_frames = frames ? frames : kDefaultBufferFrames;
        effective_frames = target_frames;
        startOverloadSource();
        addSystemListeners();
        addPowerObservers();
        startWatchdog();
        buildAndPublish();
        return phase == Phase::Live;
    }

    void stopInternal(bool emit_stopped) {
        phase = Phase::Idle;
        ++rebuild_generation;
        ++device_generation;
        ++rate_generation;
        ++overload_generation;
        ++alive_generation;
        overload_pending = false;
        eq_overload_backoff_reset(&overload_backoff);
        notified_uid = nil;
        backoff = {};
        stopWatchdog();
        removePowerObservers();
        removeSystemListeners();
        teardownAudio();
        stopOverloadSource();
        if (!emit_stopped) return;
        EqEngineStatus previous = EQ_STATUS_STOPPED;
        withMetrics([&](EqMetrics& m) { previous = m.status; });
        if (previous != EQ_STATUS_STOPPED) setStatus(EQ_STATUS_STOPPED, "Stopped");
    }
};

// ---------------------------------------------------------------------------
// C ABI

extern "C" {

EqEngine* eq_engine_create(void) {
    @autoreleasepool { return new (std::nothrow) EqEngine(); }
}

void eq_engine_destroy(EqEngine* engine) {
    if (!engine) return;
    @autoreleasepool {
        engine->destroyed->store(true, std::memory_order_release);
        engine->onControl(^{
            engine->stopInternal(false);
            engine->live->engine = nullptr;
        });
        if (dispatch_get_specific(&EqEngine::notify_key) != engine) {
            dispatch_sync(engine->notify, ^{});
        }
        delete engine;
    }
}

bool eq_engine_start(EqEngine* engine, uint32_t target_buffer_frames) {
    if (!engine) return false;
    __block bool started = false;
    engine->onControl(^{ @autoreleasepool { started = engine->start(target_buffer_frames); } });
    return started;
}

void eq_engine_stop(EqEngine* engine) {
    if (!engine) return;
    engine->onControl(^{ @autoreleasepool { engine->stopInternal(true); } });
}

void eq_engine_set_params(EqEngine* engine, const EqParams* params) {
    if (!engine || !params) return;
    std::lock_guard<std::mutex> lock(engine->dsp_mutex);
    engine->params = *params;
    engine->dsp.setParams(*params);
}

void eq_engine_set_buffer_frames(EqEngine* engine, uint32_t target_buffer_frames) {
    if (!engine) return;
    const uint32_t frames = target_buffer_frames ? target_buffer_frames : kDefaultBufferFrames;
    engine->onControl(^{
        @autoreleasepool {
            if (!engine->live->engine || engine->target_frames == frames) return;
            engine->target_frames = frames;
            engine->rebuild("Buffer size changed");
        }
    });
}

void eq_engine_set_band_metering(EqEngine* engine, bool enabled) {
    if (!engine) return;
    engine->dsp.setBandMetering(enabled);
}

void eq_engine_get_metrics(const EqEngine* engine, EqMetrics* out_metrics) {
    if (!out_metrics) return;
    std::memset(out_metrics, 0, sizeof(*out_metrics));
    out_metrics->input_peak_dbfs = DspKernel::kMeterFloorDbfs;
    out_metrics->output_peak_dbfs = DspKernel::kMeterFloorDbfs;
    std::fill_n(out_metrics->band_levels_dbfs, EQ_NUM_BANDS, DspKernel::kMeterFloorDbfs);
    if (!engine) return;
    {
        std::lock_guard<std::mutex> lock(engine->metrics_mutex);
        *out_metrics = engine->snapshot;
    }
    out_metrics->callbacks_processed = engine->io.callbacks.load(std::memory_order_relaxed);

    std::lock_guard<std::mutex> lock(engine->dsp_mutex);
    const auto now = std::chrono::steady_clock::now();
    if (now - engine->peaks_read_at >= kPeakCacheWindow) {
        engine->dsp.getPeaksAndReset(&engine->input_peak, &engine->output_peak, &engine->clipped);
        engine->peaks_read_at = now;
    }
    const bool running = out_metrics->status == EQ_STATUS_RUNNING;
    out_metrics->effective_preamp_db = engine->dsp.effectivePreampDb();
    out_metrics->input_peak_dbfs = running ? engine->input_peak : DspKernel::kMeterFloorDbfs;
    out_metrics->output_peak_dbfs = running ? engine->output_peak : DspKernel::kMeterFloorDbfs;
    out_metrics->clipping_prevented = running && engine->clipped;
    if (running) {
        engine->dsp.getBandLevels(out_metrics->band_levels_dbfs);
    } else {
        std::fill_n(out_metrics->band_levels_dbfs, EQ_NUM_BANDS, DspKernel::kMeterFloorDbfs);
    }
}

void eq_engine_set_device_change_callback(EqEngine* engine, EqDeviceChangeCallback cb, void* ctx) {
    if (!engine) return;
    engine->onControl(^{
        if (!engine->live->engine) return;
        engine->device_callback = cb;
        engine->device_context = ctx;
    });
}

void eq_engine_set_status_change_callback(EqEngine* engine, EqStatusChangeCallback cb, void* ctx) {
    if (!engine) return;
    engine->onControl(^{
        if (!engine->live->engine) return;
        engine->status_callback = cb;
        engine->status_context = ctx;
    });
}

// With a null buffer, returns the number of output devices; otherwise the number written.
size_t eq_engine_list_output_devices(EqDeviceInfo* out_devices, size_t max_devices) {
    @autoreleasepool {
        size_t count = 0;
        for (AudioObjectID device : getObjectList(kAudioObjectSystemObject, kAudioHardwarePropertyDevices)) {
            if (out_devices && count >= max_devices) break;
            EqDeviceInfo info{};
            if (!fillDeviceInfo(device, info)) continue;
            if (out_devices) out_devices[count] = info;
            ++count;
        }
        return count;
    }
}

bool eq_engine_get_default_output_device(EqDeviceInfo* out_device) {
    if (!out_device) return false;
    @autoreleasepool { return fillDeviceInfo(defaultOutputDevice(), *out_device); }
}

bool eq_transport_is_wireless(uint32_t transport_type) {
    switch (transport_type) {
        case kAudioDeviceTransportTypeBluetooth:
        case kAudioDeviceTransportTypeBluetoothLE:
        case kAudioDeviceTransportTypeAirPlay:
#ifdef kAudioDeviceTransportTypeBluetoothA2DP
        case kAudioDeviceTransportTypeBluetoothA2DP:
#endif
            return true;
        default:
            return false;
    }
}

uint32_t eq_engine_effective_buffer_frames(
    uint32_t target_frames,
    uint32_t transport_type,
    uint32_t min_range_frames,
    uint32_t max_range_frames
) {
    uint32_t frames = target_frames ? target_frames : kDefaultBufferFrames;
    if (eq_transport_is_wireless(transport_type)) {
        frames = std::max(frames, kWirelessMinBufferFrames);
    }
    if (max_range_frames > 0) {
        const uint32_t lo = std::min(min_range_frames, max_range_frames);
        frames = std::clamp(frames, lo, max_range_frames);
    }
    return frames;
}

EqLatencyEstimate eq_engine_compute_latency(const EqLatencyInput* input) {
    EqLatencyEstimate out{};
    if (!input || !std::isfinite(input->sample_rate) || input->sample_rate <= 0.0) return out;

    // A device-bound Process Tap captures audio before the output device's hardware/A2DP
    // transmitter, and hardware input streams on the aggregate are disabled. CoreAudio often
    // mirrors the output sub-device's latency into aggregate Input kAudioDevicePropertyLatency
    // (e.g. Bluetooth A2DP's 9900-frame transmit buffer), so subtract any already-counted
    // device latency rather than double-counting it on the capture side.
    const uint32_t mirrored = std::max(input->output_device_latency, input->target_input_latency);
    const uint32_t tap_device_latency =
        input->aggregate_input_latency > mirrored ? (input->aggregate_input_latency - mirrored) : 0;

    const double output_frames = static_cast<double>(input->output_device_latency) +
                                 input->output_stream_latency + input->output_safety_offset + input->buffer_frames;
    const double capture_frames = static_cast<double>(input->buffer_frames) + tap_device_latency +
                                  input->tap_stream_latency + input->aggregate_input_safety_offset;

    out.output_latency_ms = output_frames * 1000.0 / input->sample_rate;
    out.estimated_total_latency_ms = (output_frames + capture_frames) * 1000.0 / input->sample_rate;
    return out;
}

void eq_overload_backoff_reset(EqOverloadBackoff* state) {
    if (!state) return;
    state->last_recovery_ms = 0;
    state->consecutive_count = 0;
    state->has_recovered = false;
}

int64_t eq_overload_backoff_next_delay_ms(EqOverloadBackoff* state, int64_t now_ms) {
    if (!state || !state->has_recovered) return kOverloadDebounceMs;

    const int64_t elapsed = now_ms >= state->last_recovery_ms ? (now_ms - state->last_recovery_ms) : 0;
    if (elapsed >= kOverloadStableResetMs) {
        state->consecutive_count = 0;
        return kOverloadDebounceMs;
    }
    if (state->consecutive_count == 0) return kOverloadDebounceMs;

    constexpr size_t kStepCount = sizeof(kOverloadBackoffStepsMs) / sizeof(kOverloadBackoffStepsMs[0]);
    const size_t idx = std::min(static_cast<size_t>(state->consecutive_count - 1), kStepCount - 1);
    const int64_t cooldown = kOverloadBackoffStepsMs[idx];
    const int64_t remaining = cooldown > elapsed ? (cooldown - elapsed) : 0;
    return std::max(kOverloadDebounceMs, remaining);
}

void eq_overload_backoff_record_recovery(EqOverloadBackoff* state, int64_t now_ms) {
    if (!state) return;
    state->has_recovered = true;
    state->last_recovery_ms = now_ms;
    constexpr uint32_t kMaxConsecutive =
        static_cast<uint32_t>(sizeof(kOverloadBackoffStepsMs) / sizeof(kOverloadBackoffStepsMs[0]));
    if (state->consecutive_count < kMaxConsecutive) {
        ++state->consecutive_count;
    }
}

}  // extern "C"
