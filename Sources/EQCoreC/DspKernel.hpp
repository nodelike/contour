#ifndef EQ_DSP_KERNEL_HPP
#define EQ_DSP_KERNEL_HPP

#include "eq_core.h"

namespace eqrs {

class DspKernel {
public:
    explicit DspKernel(double sample_rate);
    ~DspKernel() = default;

    void reset(double sample_rate);
    void setParams(const EqParams& params);

    void processInterleaved(const float* in_lr, float* out_lr, uint32_t frames) noexcept;
    void processPlanar(const float* in_l, const float* in_r, float* out_l, float* out_r, uint32_t frames) noexcept;

    float effectivePreampDb() const noexcept;
    void getPeaksAndReset(float* out_in_peak_dbfs, float* out_out_peak_dbfs, bool* out_clipped) noexcept;

    static float computeCascadePeakDb(const float gains_db[EQ_NUM_BANDS], float bandwidth_oct, double sample_rate) noexcept;
    static void computeMagnitudeCurve(
        const EqParams& params,
        double sample_rate,
        const float* freqs_hz,
        float* out_db,
        size_t count
    ) noexcept;

private:
    double sample_rate_;
};

} // namespace eqrs

#endif // EQ_DSP_KERNEL_HPP
