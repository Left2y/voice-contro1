#pragma once

#include <CoreAudio/CoreAudioTypes.h>
#include <atomic>
#include <cstdint>

namespace notchmixer {

static_assert(
    std::atomic<float>::is_always_lock_free,
    "The realtime gain path requires lock-free float atomics."
);
static_assert(
    std::atomic<std::uint64_t>::is_always_lock_free,
    "The realtime meter path requires lock-free 64-bit atomics."
);

struct MixerDSPMetrics {
    std::uint64_t callbackCount;
    std::uint64_t lastCallbackHostTime;
    std::uint64_t invalidSampleCount;
    std::uint64_t validFrameCount;
    std::uint64_t emptyBufferCount;
    std::uint64_t lastValidHostTime;
    std::uint64_t meterUpdateCount;
    float inputPeak;
    float outputPeak;
    float inputRMS;
    float outputRMS;
    float meterInputPeak;
    float meterOutputPeak;
    float meterInputRMS;
    float meterOutputRMS;
};

/// Applies a low-cost 0.9 dBFS soft knee to the final mixed bus. Individual
/// routes remain untouched; only summed peaks that would otherwise clip are
/// compressed toward full scale.
void applySafetyLimiter(AudioBuffer& buffer) noexcept;

/// Real-time-safe gain stage. The audio callback performs no allocation,
/// Objective-C messaging, logging, or locking.
class MixerDSP final {
public:
    MixerDSP(double sampleRate = 48'000.0, float initialGain = 1.0F) noexcept;

    void reset(double sampleRate, float initialGain) noexcept;
    void setTargetGain(float gain) noexcept;
    [[nodiscard]] float targetGain() const noexcept;

    void process(
        const AudioBufferList* input,
        AudioBufferList* output,
        UInt32 frameCount,
        std::uint64_t hostTime
    ) noexcept;
    void mix(
        const AudioBuffer& input,
        AudioBuffer& output,
        UInt32 frameCount,
        std::uint64_t hostTime
    ) noexcept;

    [[nodiscard]] MixerDSPMetrics metrics() const noexcept;

private:
    static constexpr double rampDurationSeconds = 0.012;

    std::atomic<float> targetGain_{1.0F};
    float activeTargetGain_ = 1.0F;
    float currentGain_ = 1.0F;
    std::uint32_t rampFrameCount_ = 1;
    std::uint32_t rampFramesRemaining_ = 0;
    std::uint32_t meterWindowFrameCount_ = 1;
    std::uint32_t meterAccumulatedFrameCount_ = 0;
    float meterInputPeakAccumulator_ = 0.0F;
    float meterOutputPeakAccumulator_ = 0.0F;
    double meterInputEnergyAccumulator_ = 0.0;
    double meterOutputEnergyAccumulator_ = 0.0;
    std::uint64_t meterMeasuredSampleCount_ = 0;

    std::atomic<std::uint64_t> callbackCount_{0};
    std::atomic<std::uint64_t> lastCallbackHostTime_{0};
    std::atomic<std::uint64_t> invalidSampleCount_{0};
    std::atomic<std::uint64_t> validFrameCount_{0};
    std::atomic<std::uint64_t> emptyBufferCount_{0};
    std::atomic<std::uint64_t> lastValidHostTime_{0};
    std::atomic<std::uint64_t> meterSequence_{0};
    std::atomic<std::uint64_t> meterUpdateCount_{0};
    std::atomic<float> inputPeak_{0.0F};
    std::atomic<float> outputPeak_{0.0F};
    std::atomic<float> inputRMS_{0.0F};
    std::atomic<float> outputRMS_{0.0F};
    std::atomic<float> meterInputPeak_{0.0F};
    std::atomic<float> meterOutputPeak_{0.0F};
    std::atomic<float> meterInputRMS_{0.0F};
    std::atomic<float> meterOutputRMS_{0.0F};

    void publishMeterWindow() noexcept;
    void publishSilentMeterWindow() noexcept;
};

} // namespace notchmixer
