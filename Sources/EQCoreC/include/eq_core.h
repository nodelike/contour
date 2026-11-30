#ifndef EQ_CORE_H
#define EQ_CORE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define EQ_NUM_BANDS 10
#define EQ_MIN_GAIN_DB (-24.0f)
#define EQ_MAX_GAIN_DB (24.0f)
#define EQ_DEFAULT_BANDWIDTH_OCT (0.5f)
#define EQ_MIN_BANDWIDTH_OCT (0.1f)
#define EQ_MAX_BANDWIDTH_OCT (4.0f)
#define EQ_MIN_MANUAL_PREAMP_DB (-30.0f)
#define EQ_MAX_MANUAL_PREAMP_DB (12.0f)
#define EQ_WIRELESS_MIN_BUFFER_FRAMES 512

static const float EQ_BAND_FREQUENCIES[EQ_NUM_BANDS] = {
    32.0f, 64.0f, 125.0f, 250.0f, 500.0f,
    1000.0f, 2000.0f, 4000.0f, 8000.0f, 16000.0f
};

typedef enum EqHeadroomMode {
    EQ_HEADROOM_CLEAN = 0,   // Exact auto-preamp from combined cascade peak (0% clipping)
    EQ_HEADROOM_PUNCH = 1,   // Partial auto-preamp + gentle zero-latency soft-clipper
    EQ_HEADROOM_MANUAL = 2   // User manual preamp + optional safety ceiling
} EqHeadroomMode;

typedef enum EqEngineStatus {
    EQ_STATUS_STOPPED = 0,
    EQ_STATUS_RUNNING = 1,
    EQ_STATUS_NO_PERMISSION = 2,
    EQ_STATUS_RECOVERING = 3,
    EQ_STATUS_ERROR = 4
} EqEngineStatus;

typedef struct EqParams {
    float gains_db[EQ_NUM_BANDS];
    float bandwidth_oct;
    float manual_preamp_db;
    EqHeadroomMode headroom_mode;
    bool bypass;
    bool safety_ceiling_enabled;
} EqParams;

typedef struct EqDeviceInfo {
    uint32_t device_id;
    char uid[256];
    char name[256];
    uint32_t transport_type;
    double sample_rate;
    uint32_t channels;
    bool is_virtual;
} EqDeviceInfo;

typedef struct EqMetrics {
    EqEngineStatus status;
    double sample_rate;
    uint32_t buffer_frames;
    double output_latency_ms;
    double estimated_total_latency_ms;
    float effective_preamp_db;
    float input_peak_dbfs;
    float output_peak_dbfs;
    float band_levels_dbfs[EQ_NUM_BANDS];
    uint64_t recovery_count;
    uint64_t callbacks_processed;
    bool clipping_prevented;
    char active_device_uid[256];
    char active_device_name[256];
    char last_error[256];
} EqMetrics;

typedef struct EqDsp EqDsp;
typedef struct EqEngine EqEngine;

// Invoked synchronously on the engine's control queue whenever the active default output changes,
// before DSP reset and AudioDeviceStart on the new output. Populate `out_params` and return true
// to apply the device's EQ parameters atomically before the first buffer plays; return false to
// keep current parameters. Must be non-blocking and must not call eq_engine_* lifecycle functions.
typedef bool (*EqDeviceChangeCallback)(
    const EqDeviceInfo* new_default_device,
    EqParams* out_params,
    void* ctx
);
typedef void (*EqStatusChangeCallback)(EqEngineStatus status, const char* message, void* ctx);

// Preset parameter helpers
EqParams eq_params_default_flat(void);

// Real-time DSP kernel API (thread-safe parameter updates; lock-free/alloc-free process calls)
EqDsp* eq_dsp_create(double sample_rate);
void eq_dsp_destroy(EqDsp* dsp);
void eq_dsp_reset(EqDsp* dsp, double sample_rate);
void eq_dsp_set_params(EqDsp* dsp, const EqParams* params);
float eq_dsp_compute_cascade_peak_db(const float gains_db[EQ_NUM_BANDS], float bandwidth_oct, double sample_rate);
void eq_dsp_compute_magnitude_curve(
    const EqParams* params,
    double sample_rate,
    const float* freqs_hz,
    float* out_db,
    size_t count
);
void eq_dsp_process_interleaved(EqDsp* dsp, const float* in_lr, float* out_lr, uint32_t frames);
void eq_dsp_process_planar(
    EqDsp* dsp,
    const float* in_l,
    const float* in_r,
    float* out_l,
    float* out_r,
    uint32_t frames
);
float eq_dsp_get_effective_preamp_db(const EqDsp* dsp);
void eq_dsp_get_peaks_and_reset(
    EqDsp* dsp,
    float* out_in_peak_dbfs,
    float* out_out_peak_dbfs,
    bool* out_clipped
);
void eq_dsp_set_band_metering(EqDsp* dsp, bool enabled);
void eq_dsp_get_band_levels(const EqDsp* dsp, float out_levels_dbfs[EQ_NUM_BANDS]);

// Core Audio Process Tap engine API
EqEngine* eq_engine_create(void);
void eq_engine_destroy(EqEngine* engine);
bool eq_engine_start(EqEngine* engine, uint32_t target_buffer_frames);
void eq_engine_stop(EqEngine* engine);
void eq_engine_set_params(EqEngine* engine, const EqParams* params);
void eq_engine_set_buffer_frames(EqEngine* engine, uint32_t target_buffer_frames);
void eq_engine_set_band_metering(EqEngine* engine, bool enabled);
void eq_engine_get_metrics(const EqEngine* engine, EqMetrics* out_metrics);
void eq_engine_set_device_change_callback(EqEngine* engine, EqDeviceChangeCallback cb, void* ctx);
void eq_engine_set_status_change_callback(EqEngine* engine, EqStatusChangeCallback cb, void* ctx);
size_t eq_engine_list_output_devices(EqDeviceInfo* out_devices, size_t max_devices);
bool eq_engine_get_default_output_device(EqDeviceInfo* out_device);

// Pure engine policy helpers (used by TapEngine and directly unit-testable)
typedef struct EqLatencyInput {
    double sample_rate;
    uint32_t buffer_frames;
    uint32_t output_device_latency;
    uint32_t output_stream_latency;
    uint32_t output_safety_offset;
    uint32_t target_input_latency;
    uint32_t aggregate_input_latency;
    uint32_t tap_stream_latency;
    uint32_t aggregate_input_safety_offset;
} EqLatencyInput;

typedef struct EqLatencyEstimate {
    double output_latency_ms;
    double estimated_total_latency_ms;
} EqLatencyEstimate;

typedef struct EqOverloadBackoff {
    int64_t last_recovery_ms;
    uint32_t consecutive_count;
    bool has_recovered;
} EqOverloadBackoff;

bool eq_transport_is_wireless(uint32_t transport_type);
uint32_t eq_engine_effective_buffer_frames(
    uint32_t target_frames,
    uint32_t transport_type,
    uint32_t min_range_frames,
    uint32_t max_range_frames
);
EqLatencyEstimate eq_engine_compute_latency(const EqLatencyInput* input);
void eq_overload_backoff_reset(EqOverloadBackoff* state);
int64_t eq_overload_backoff_next_delay_ms(EqOverloadBackoff* state, int64_t now_ms);
void eq_overload_backoff_record_recovery(EqOverloadBackoff* state, int64_t now_ms);

#ifdef __cplusplus
}
#endif

#endif // EQ_CORE_H
