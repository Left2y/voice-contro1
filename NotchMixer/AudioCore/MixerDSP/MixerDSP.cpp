#include "MixerDSP.hpp"

#include <algorithm>
#include <cmath>
#include <cstring>
#include <limits>

namespace notchmixer {
namespace {

float sanitizeGain(float gain) noexcept {
    if (!std::isfinite(gain)) {
        return 1.0F;
    }
    return std::clamp(gain, 0.0F, 1.0F);
}

float limitSample(float sample) noexcept {
    if (!std::isfinite(sample)) {
        return 0.0F;
    }
    constexpr float knee = 0.9F;
    constexpr float headroom = 1.0F - knee;
    const auto magnitude = std::abs(sample);
    if (magnitude <= knee) {
        return sample;
    }
    const auto normalizedExcess = (magnitude - knee) / headroom;
    const auto compressed = knee
        + headroom * normalizedExcess / (1.0F + normalizedExcess);
    return std::copysign(std::min(compressed, 1.0F), sample);
}

} // namespace

void applySafetyLimiter(AudioBuffer& buffer) noexcept {
    if (buffer.mData == nullptr || buffer.mDataByteSize == 0) {
        return;
    }
    auto* samples = static_cast<float*>(buffer.mData);
    const auto sampleCount = buffer.mDataByteSize / sizeof(float);
    for (std::uint32_t index = 0; index < sampleCount; ++index) {
        samples[index] = limitSample(samples[index]);
    }
}

MixerDSP::MixerDSP(double sampleRate, float initialGain) noexcept {
    reset(sampleRate, initialGain);
}

void MixerDSP::reset(double sampleRate, float initialGain) noexcept {
    const auto safeSampleRate = std::isfinite(sampleRate) && sampleRate > 0.0
        ? sampleRate
        : 48'000.0;
    rampFrameCount_ = static_cast<std::uint32_t>(std::max(
        1.0,
        std::round(safeSampleRate * rampDurationSeconds)
    ));
    meterWindowFrameCount_ = static_cast<std::uint32_t>(std::max(
        1.0,
        std::round(safeSampleRate / 30.0)
    ));
    meterAccumulatedFrameCount_ = 0;
    meterInputPeakAccumulator_ = 0.0F;
    meterOutputPeakAccumulator_ = 0.0F;
    meterInputEnergyAccumulator_ = 0.0;
    meterOutputEnergyAccumulator_ = 0.0;
    meterMeasuredSampleCount_ = 0;

    const auto safeGain = sanitizeGain(initialGain);
    targetGain_.store(safeGain, std::memory_order_relaxed);
    activeTargetGain_ = safeGain;
    currentGain_ = safeGain;
    rampFramesRemaining_ = 0;
    callbackCount_.store(0, std::memory_order_relaxed);
    lastCallbackHostTime_.store(0, std::memory_order_relaxed);
    invalidSampleCount_.store(0, std::memory_order_relaxed);
    validFrameCount_.store(0, std::memory_order_relaxed);
    emptyBufferCount_.store(0, std::memory_order_relaxed);
    lastValidHostTime_.store(0, std::memory_order_relaxed);
    meterSequence_.store(0, std::memory_order_relaxed);
    meterUpdateCount_.store(0, std::memory_order_relaxed);
    inputPeak_.store(0.0F, std::memory_order_relaxed);
    outputPeak_.store(0.0F, std::memory_order_relaxed);
    inputRMS_.store(0.0F, std::memory_order_relaxed);
    outputRMS_.store(0.0F, std::memory_order_relaxed);
    meterInputPeak_.store(0.0F, std::memory_order_relaxed);
    meterOutputPeak_.store(0.0F, std::memory_order_relaxed);
    meterInputRMS_.store(0.0F, std::memory_order_relaxed);
    meterOutputRMS_.store(0.0F, std::memory_order_relaxed);
}

void MixerDSP::setTargetGain(float gain) noexcept {
    targetGain_.store(sanitizeGain(gain), std::memory_order_relaxed);
}

float MixerDSP::targetGain() const noexcept {
    return targetGain_.load(std::memory_order_relaxed);
}

void MixerDSP::process(
    const AudioBufferList* input,
    AudioBufferList* output,
    UInt32 frameCount,
    std::uint64_t hostTime
) noexcept {
    if (output == nullptr) {
        return;
    }

    for (UInt32 index = 0; index < output->mNumberBuffers; ++index) {
        auto& buffer = output->mBuffers[index];
        if (buffer.mData != nullptr && buffer.mDataByteSize > 0) {
            std::memset(buffer.mData, 0, buffer.mDataByteSize);
        }
    }

    if (input == nullptr || frameCount == 0) {
        inputPeak_.store(0.0F, std::memory_order_relaxed);
        outputPeak_.store(0.0F, std::memory_order_relaxed);
        inputRMS_.store(0.0F, std::memory_order_relaxed);
        outputRMS_.store(0.0F, std::memory_order_relaxed);
        meterAccumulatedFrameCount_ = 0;
        meterInputPeakAccumulator_ = 0.0F;
        meterOutputPeakAccumulator_ = 0.0F;
        meterInputEnergyAccumulator_ = 0.0;
        meterOutputEnergyAccumulator_ = 0.0;
        meterMeasuredSampleCount_ = 0;
        publishSilentMeterWindow();
        return;
    }

    const auto bufferCount = std::min(input->mNumberBuffers, output->mNumberBuffers);
    for (UInt32 index = 0; index < bufferCount; ++index) {
        mix(input->mBuffers[index], output->mBuffers[index], frameCount, hostTime);
    }
}

void MixerDSP::mix(
    const AudioBuffer& input,
    AudioBuffer& output,
    UInt32 frameCount,
    std::uint64_t hostTime
) noexcept {
    callbackCount_.fetch_add(1, std::memory_order_relaxed);
    lastCallbackHostTime_.store(hostTime, std::memory_order_relaxed);

    if (frameCount == 0 || input.mData == nullptr || output.mData == nullptr) {
        emptyBufferCount_.fetch_add(1, std::memory_order_relaxed);
        inputPeak_.store(0.0F, std::memory_order_relaxed);
        outputPeak_.store(0.0F, std::memory_order_relaxed);
        inputRMS_.store(0.0F, std::memory_order_relaxed);
        outputRMS_.store(0.0F, std::memory_order_relaxed);
        meterAccumulatedFrameCount_ = 0;
        meterInputPeakAccumulator_ = 0.0F;
        meterOutputPeakAccumulator_ = 0.0F;
        meterInputEnergyAccumulator_ = 0.0;
        meterOutputEnergyAccumulator_ = 0.0;
        meterMeasuredSampleCount_ = 0;
        publishSilentMeterWindow();
        return;
    }
    validFrameCount_.fetch_add(frameCount, std::memory_order_relaxed);
    lastValidHostTime_.store(hostTime, std::memory_order_relaxed);

    const auto requestedTarget = targetGain_.load(std::memory_order_relaxed);
    if (requestedTarget != activeTargetGain_) {
        activeTargetGain_ = requestedTarget;
        rampFramesRemaining_ = rampFrameCount_;
    }

    float inputPeak = 0.0F;
    float outputPeak = 0.0F;
    double inputEnergy = 0.0;
    double outputEnergy = 0.0;
    std::uint64_t measuredSampleCount = 0;
    std::uint64_t invalidSamples = 0;
    const auto channels = std::min(input.mNumberChannels, output.mNumberChannels);
    const auto inputSamples = input.mDataByteSize / sizeof(float);
    const auto outputSamples = output.mDataByteSize / sizeof(float);
    const auto* source = static_cast<const float*>(input.mData);
    auto* destination = static_cast<float*>(output.mData);

    for (UInt32 frame = 0; frame < frameCount; ++frame) {
        if (rampFramesRemaining_ > 0) {
            currentGain_ += (activeTargetGain_ - currentGain_)
                / static_cast<float>(rampFramesRemaining_);
            --rampFramesRemaining_;
        } else {
            currentGain_ = activeTargetGain_;
        }

        const auto baseIndex = static_cast<std::uint64_t>(frame) * channels;
        if (baseIndex + channels > inputSamples || baseIndex + channels > outputSamples) {
            continue;
        }
        float frameInputPeak = 0.0F;
        float frameOutputPeak = 0.0F;
        double frameInputEnergy = 0.0;
        double frameOutputEnergy = 0.0;
        std::uint64_t frameMeasuredSampleCount = 0;

        for (UInt32 channel = 0; channel < channels; ++channel) {
            const auto sampleIndex = baseIndex + channel;
            auto sample = source[sampleIndex];
            if (!std::isfinite(sample)) {
                sample = 0.0F;
                ++invalidSamples;
            }
            const auto processed = sample * currentGain_;
            destination[sampleIndex] += processed;
            inputPeak = std::max(inputPeak, std::abs(sample));
            outputPeak = std::max(outputPeak, std::abs(processed));
            frameInputPeak = std::max(frameInputPeak, std::abs(sample));
            frameOutputPeak = std::max(frameOutputPeak, std::abs(processed));
            const auto inputSquare = static_cast<double>(sample) * sample;
            const auto outputSquare = static_cast<double>(processed) * processed;
            inputEnergy += inputSquare;
            outputEnergy += outputSquare;
            frameInputEnergy += inputSquare;
            frameOutputEnergy += outputSquare;
            ++measuredSampleCount;
            ++frameMeasuredSampleCount;
        }

        meterInputPeakAccumulator_ = std::max(
            meterInputPeakAccumulator_,
            frameInputPeak
        );
        meterOutputPeakAccumulator_ = std::max(
            meterOutputPeakAccumulator_,
            frameOutputPeak
        );
        meterInputEnergyAccumulator_ += frameInputEnergy;
        meterOutputEnergyAccumulator_ += frameOutputEnergy;
        meterMeasuredSampleCount_ += frameMeasuredSampleCount;
        ++meterAccumulatedFrameCount_;
        if (meterAccumulatedFrameCount_ >= meterWindowFrameCount_) {
            publishMeterWindow();
        }
    }

    invalidSampleCount_.fetch_add(invalidSamples, std::memory_order_relaxed);
    inputPeak_.store(inputPeak, std::memory_order_relaxed);
    outputPeak_.store(outputPeak, std::memory_order_relaxed);
    const auto inputRMS = measuredSampleCount > 0
        ? static_cast<float>(std::sqrt(inputEnergy / measuredSampleCount))
        : 0.0F;
    const auto outputRMS = measuredSampleCount > 0
        ? static_cast<float>(std::sqrt(outputEnergy / measuredSampleCount))
        : 0.0F;
    inputRMS_.store(inputRMS, std::memory_order_relaxed);
    outputRMS_.store(outputRMS, std::memory_order_relaxed);

}

MixerDSPMetrics MixerDSP::metrics() const noexcept {
    MixerDSPMetrics result{};
    result.callbackCount = callbackCount_.load(std::memory_order_relaxed);
    result.lastCallbackHostTime = lastCallbackHostTime_.load(std::memory_order_relaxed);
    result.invalidSampleCount = invalidSampleCount_.load(std::memory_order_relaxed);
    result.validFrameCount = validFrameCount_.load(std::memory_order_relaxed);
    result.emptyBufferCount = emptyBufferCount_.load(std::memory_order_relaxed);
    result.lastValidHostTime = lastValidHostTime_.load(std::memory_order_relaxed);
    result.inputPeak = inputPeak_.load(std::memory_order_relaxed);
    result.outputPeak = outputPeak_.load(std::memory_order_relaxed);
    result.inputRMS = inputRMS_.load(std::memory_order_relaxed);
    result.outputRMS = outputRMS_.load(std::memory_order_relaxed);

    std::uint64_t firstSequence = 0;
    std::uint64_t secondSequence = 0;
    do {
        firstSequence = meterSequence_.load(std::memory_order_acquire);
        if ((firstSequence & 1U) != 0) {
            continue;
        }
        result.meterUpdateCount = meterUpdateCount_.load(std::memory_order_relaxed);
        result.meterInputPeak = meterInputPeak_.load(std::memory_order_relaxed);
        result.meterOutputPeak = meterOutputPeak_.load(std::memory_order_relaxed);
        result.meterInputRMS = meterInputRMS_.load(std::memory_order_relaxed);
        result.meterOutputRMS = meterOutputRMS_.load(std::memory_order_relaxed);
        secondSequence = meterSequence_.load(std::memory_order_acquire);
    } while (firstSequence != secondSequence || (secondSequence & 1U) != 0);
    return result;
}

void MixerDSP::publishMeterWindow() noexcept {
    const auto meterInputRMS = meterMeasuredSampleCount_ > 0
        ? static_cast<float>(std::sqrt(
            meterInputEnergyAccumulator_ / meterMeasuredSampleCount_
        ))
        : 0.0F;
    const auto meterOutputRMS = meterMeasuredSampleCount_ > 0
        ? static_cast<float>(std::sqrt(
            meterOutputEnergyAccumulator_ / meterMeasuredSampleCount_
        ))
        : 0.0F;

    meterSequence_.fetch_add(1, std::memory_order_acq_rel);
    meterInputPeak_.store(meterInputPeakAccumulator_, std::memory_order_relaxed);
    meterOutputPeak_.store(meterOutputPeakAccumulator_, std::memory_order_relaxed);
    meterInputRMS_.store(meterInputRMS, std::memory_order_relaxed);
    meterOutputRMS_.store(meterOutputRMS, std::memory_order_relaxed);
    meterUpdateCount_.fetch_add(1, std::memory_order_relaxed);
    meterSequence_.fetch_add(1, std::memory_order_release);

    meterAccumulatedFrameCount_ = 0;
    meterInputPeakAccumulator_ = 0.0F;
    meterOutputPeakAccumulator_ = 0.0F;
    meterInputEnergyAccumulator_ = 0.0;
    meterOutputEnergyAccumulator_ = 0.0;
    meterMeasuredSampleCount_ = 0;
}

void MixerDSP::publishSilentMeterWindow() noexcept {
    meterSequence_.fetch_add(1, std::memory_order_acq_rel);
    meterInputPeak_.store(0.0F, std::memory_order_relaxed);
    meterOutputPeak_.store(0.0F, std::memory_order_relaxed);
    meterInputRMS_.store(0.0F, std::memory_order_relaxed);
    meterOutputRMS_.store(0.0F, std::memory_order_relaxed);
    meterUpdateCount_.fetch_add(1, std::memory_order_relaxed);
    meterSequence_.fetch_add(1, std::memory_order_release);
}

} // namespace notchmixer
