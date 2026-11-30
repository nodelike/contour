#include "DspKernel.hpp"

#include <cstring>

struct EqDsp {
    eqrs::DspKernel kernel;
    explicit EqDsp(double sr) : kernel(sr) {}
};

namespace eqrs {

DspKernel::DspKernel(double sample_rate) : sample_rate_(sample_rate > 0.0 ? sample_rate : 48000.0) {}

void DspKernel::reset(double sample_rate) {
    sample_rate_ = sample_rate > 0.0 ? sample_rate : 48000.0;
}

void DspKernel::setParams(const EqParams&) {}

void DspKernel::processInterleaved(const float* in_lr, float* out_lr, uint32_t frames) noexcept {
    if (in_lr != out_lr && frames > 0) {
        std::memcpy(out_lr, in_lr, static_cast<size_t>(frames) * 2 * sizeof(float));
    }
}

void DspKernel::processPlanar(
    const float* in_l,
    const float* in_r,
    float* out_l,
    float* out_r,
    uint32_t frames
) noexcept {
    if (frames == 0) return;
    if (in_l != out_l) std::memcpy(out_l, in_l, static_cast<size_t>(frames) * sizeof(float));
    if (in_r != out_r) std::memcpy(out_r, in_r, static_cast<size_t>(frames) * sizeof(float));
}

float DspKernel::effectivePreampDb() const noexcept { return 0.0f; }

void DspKernel::getPeaksAndReset(float* out_in_peak_dbfs, float* out_out_peak_dbfs, bool* out_clipped) noexcept {
    if (out_in_peak_dbfs) *out_in_peak_dbfs = -120.0f;
    if (out_out_peak_dbfs) *out_out_peak_dbfs = -120.0f;
    if (out_clipped) *out_clipped = false;
}

float DspKernel::computeCascadePeakDb(const float[EQ_NUM_BANDS], float, double) noexcept { return 0.0f; }

void DspKernel::computeMagnitudeCurve(const EqParams&, double, const float*, float* out_db, size_t count) noexcept {
    for (size_t i = 0; i < count; ++i) out_db[i] = 0.0f;
}

} // namespace eqrs

extern "C" {

EqParams eq_params_default_flat(void) {
    EqParams p{};
    for (int i = 0; i < EQ_NUM_BANDS; ++i) p.gains_db[i] = 0.0f;
    p.bandwidth_oct = EQ_DEFAULT_BANDWIDTH_OCT;
    p.manual_preamp_db = 0.0f;
    p.headroom_mode = EQ_HEADROOM_CLEAN;
    p.bypass = false;
    p.safety_ceiling_enabled = true;
    return p;
}

EqParams eq_params_default_s15_ap6(void) {
    EqParams p = eq_params_default_flat();
    const float gains[EQ_NUM_BANDS] = {
        12.7f, 13.4f, 11.1f, 1.8f, 3.4f,
        5.6f, 5.6f, 4.3f, 1.7f, 9.4f
    };
    for (int i = 0; i < EQ_NUM_BANDS; ++i) p.gains_db[i] = gains[i];
    return p;
}

EqDsp* eq_dsp_create(double sample_rate) { return new EqDsp(sample_rate); }
void eq_dsp_destroy(EqDsp* dsp) { delete dsp; }
void eq_dsp_reset(EqDsp* dsp, double sample_rate) { if (dsp) dsp->kernel.reset(sample_rate); }
void eq_dsp_set_params(EqDsp* dsp, const EqParams* params) { if (dsp && params) dsp->kernel.setParams(*params); }

float eq_dsp_compute_cascade_peak_db(const float gains_db[EQ_NUM_BANDS], float bandwidth_oct, double sample_rate) {
    return eqrs::DspKernel::computeCascadePeakDb(gains_db, bandwidth_oct, sample_rate);
}

void eq_dsp_compute_magnitude_curve(
    const EqParams* params,
    double sample_rate,
    const float* freqs_hz,
    float* out_db,
    size_t count
) {
    if (!params || !freqs_hz || !out_db) return;
    eqrs::DspKernel::computeMagnitudeCurve(*params, sample_rate, freqs_hz, out_db, count);
}

void eq_dsp_process_interleaved(EqDsp* dsp, const float* in_lr, float* out_lr, uint32_t frames) {
    if (dsp) dsp->kernel.processInterleaved(in_lr, out_lr, frames);
}

void eq_dsp_process_planar(
    EqDsp* dsp,
    const float* in_l,
    const float* in_r,
    float* out_l,
    float* out_r,
    uint32_t frames
) {
    if (dsp) dsp->kernel.processPlanar(in_l, in_r, out_l, out_r, frames);
}

float eq_dsp_get_effective_preamp_db(const EqDsp* dsp) {
    return dsp ? dsp->kernel.effectivePreampDb() : 0.0f;
}

void eq_dsp_get_peaks_and_reset(
    EqDsp* dsp,
    float* out_in_peak_dbfs,
    float* out_out_peak_dbfs,
    bool* out_clipped
) {
    if (dsp) dsp->kernel.getPeaksAndReset(out_in_peak_dbfs, out_out_peak_dbfs, out_clipped);
}

} // extern "C"
