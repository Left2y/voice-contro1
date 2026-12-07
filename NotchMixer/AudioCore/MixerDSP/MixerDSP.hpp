#pragma once

#include <CoreAudio/CoreAudioTypes.h>
#include <atomic>
#include <cstdint>

namespace notchmixer {

static_assert(std::atomic<float>::is_always_lock_free, "Realtime gain path requires lock-free float atomics.");
static_assert(std::atomic<std::uint64_t>::is_always_lock_free, "Realtime meter path requires lock-free 64-bit atomics.");

struct MixerDSPMetrics {
    std::uint64_t callbackCount, lastCallbackHostTime, invalidSampleCount, validFrameCount, emptyBufferCount, lastValidHostTime, meterUpdateCount;
    float inputPeak, outputPeak, inputRMS, outputRMS, meterInputPeak, meterOutputPeak, meterInputRMS, meterOutputRMS;
};

/// Soft-knee 0.9 dBFS limiter applied to the final summed bus.
void applySafetyLimiter(AudioBuffer& buffer) noexcept;

/// Real-time-safe gain & metering stage (no allocation, ObjC messaging, logging, or locking).
class MixerDSP final {
public:
    MixerDSP(double sampleRate = 48'000.0, float initialGain = 1.0F) noexcept;

    void reset(double sampleRate, float initialGain) noexcept;
    void setTargetGain(float gain) noexcept;
    [[nodiscard]] float targetGain() const noexcept;

    void process(const AudioBufferList* input, AudioBufferList* output, UInt32 frameCount, std::uint64_t hostTime) noexcept;
    void mix(const AudioBuffer& input, AudioBuffer& output, UInt32 frameCount, std::uint64_t hostTime) noexcept;
    void mixBuffers(
        const AudioBuffer* inputBuffers,
        UInt32 inputBufferCount,
        AudioBuffer* outputBuffers,
        UInt32 outputBufferCount,
        UInt32 frameCount,
        std::uint64_t hostTime
    ) noexcept;
    void recordSilentCallbackAt(std::uint64_t hostTime) noexcept;
    [[nodiscard]] MixerDSPMetrics metrics() const noexcept;

private:
    struct MixStats {
        float inputPeak = 0.0F, outputPeak = 0.0F;
        double inputEnergy = 0.0, outputEnergy = 0.0;
        std::uint64_t measuredSamples = 0, invalidSamples = 0;
    };

    static constexpr double rampDurationSeconds = 0.012;

    std::atomic<float> targetGain_{1.0F};
    float activeTargetGain_ = 1.0F, currentGain_ = 1.0F, gainStep_ = 0.0F;
    std::uint32_t rampFrameCount_ = 1, rampFramesRemaining_ = 0, meterWindowFrameCount_ = 1, meterAccumulatedFrameCount_ = 0;
    float meterInputPeakAccumulator_ = 0.0F, meterOutputPeakAccumulator_ = 0.0F;
    double meterInputEnergyAccumulator_ = 0.0, meterOutputEnergyAccumulator_ = 0.0;
    std::uint64_t meterMeasuredSampleCount_ = 0;

    std::atomic<std::uint64_t> callbackCount_{0}, lastCallbackHostTime_{0}, invalidSampleCount_{0}, validFrameCount_{0};
    std::atomic<std::uint64_t> emptyBufferCount_{0}, lastValidHostTime_{0}, meterSequence_{0}, meterUpdateCount_{0};
    std::atomic<float> inputPeak_{0.0F}, outputPeak_{0.0F}, inputRMS_{0.0F}, outputRMS_{0.0F};
    std::atomic<float> meterInputPeak_{0.0F}, meterOutputPeak_{0.0F}, meterInputRMS_{0.0F}, meterOutputRMS_{0.0F};

    void syncRampTarget() noexcept;
    float advanceRampSample(float& gainState, std::uint32_t& rampRemainingState) noexcept;
    void mixSingleBuffer(const AudioBuffer& input, AudioBuffer& output, UInt32 frameCount, bool accumulateMeters, MixStats& stats, float& gainState, std::uint32_t& rampRemainingState) noexcept;
    void mixScalarFrame(const float* source, float* destination, std::size_t baseIndex, UInt32 channels, float gain, bool accumulateMeters, MixStats& stats) noexcept;
    void accumulateMeterChunk(float inputPeak, float outputPeak, double inputEnergy, double outputEnergy, std::uint64_t sampleCount, UInt32 frameCount) noexcept;
    void clearMeterAccumulators() noexcept;
    void commitCallbackMetrics(const MixStats& stats) noexcept;
    void recordSilentCallback() noexcept;
    void publishMeterWindow() noexcept;
};

} // namespace notchmixer
