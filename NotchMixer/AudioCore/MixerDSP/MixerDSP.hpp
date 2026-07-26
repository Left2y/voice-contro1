#pragma once

#include <CoreAudio/CoreAudioTypes.h>
#include <atomic>
#include <cstdint>

namespace notchmixer {

struct MixerDSPMetrics {
    std::uint64_t callbackCount;
    std::uint64_t lastCallbackHostTime;
    std::uint64_t invalidSampleCount;
    float inputPeak;
    float outputPeak;
    float inputRMS;
    float outputRMS;
};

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

    std::atomic<std::uint64_t> callbackCount_{0};
    std::atomic<std::uint64_t> lastCallbackHostTime_{0};
    std::atomic<std::uint64_t> invalidSampleCount_{0};
    std::atomic<float> inputPeak_{0.0F};
    std::atomic<float> outputPeak_{0.0F};
    std::atomic<float> inputRMS_{0.0F};
    std::atomic<float> outputRMS_{0.0F};
};

} // namespace notchmixer
