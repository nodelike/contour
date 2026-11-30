#include "eq_core.h"

#include <cstring>

struct EqEngine {
    EqEngineStatus status = EQ_STATUS_STOPPED;
};

extern "C" {

EqEngine* eq_engine_create(void) { return new EqEngine(); }
void eq_engine_destroy(EqEngine* engine) { delete engine; }
bool eq_engine_start(EqEngine* engine, uint32_t) {
    if (!engine) return false;
    engine->status = EQ_STATUS_STOPPED;
    return false;
}
void eq_engine_stop(EqEngine* engine) {
    if (engine) engine->status = EQ_STATUS_STOPPED;
}
void eq_engine_set_params(EqEngine*, const EqParams*) {}
void eq_engine_set_buffer_frames(EqEngine*, uint32_t) {}
void eq_engine_get_metrics(const EqEngine* engine, EqMetrics* out_metrics) {
    if (!out_metrics) return;
    std::memset(out_metrics, 0, sizeof(*out_metrics));
    if (engine) out_metrics->status = engine->status;
}
void eq_engine_set_device_change_callback(EqEngine*, EqDeviceChangeCallback, void*) {}
void eq_engine_set_status_change_callback(EqEngine*, EqStatusChangeCallback, void*) {}
size_t eq_engine_list_output_devices(EqDeviceInfo*, size_t) { return 0; }
bool eq_engine_get_default_output_device(EqDeviceInfo*) { return false; }

} // extern "C"
