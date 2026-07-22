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

} // namespace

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

    const auto safeGain = sanitizeGain(initialGain);
    targetGain_.store(safeGain, std::memory_order_relaxed);
    activeTargetGain_ = safeGain;
    currentGain_ = safeGain;
    rampFramesRemaining_ = 0;
    callbackCount_.store(0, std::memory_order_relaxed);
    lastCallbackHostTime_.store(0, std::memory_order_relaxed);
    invalidSampleCount_.store(0, std::memory_order_relaxed);
    inputPeak_.store(0.0F, std::memory_order_relaxed);
    outputPeak_.store(0.0F, std::memory_order_relaxed);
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
    callbackCount_.fetch_add(1, std::memory_order_relaxed);
    lastCallbackHostTime_.store(hostTime, std::memory_order_relaxed);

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
        return;
    }

    const auto requestedTarget = targetGain_.load(std::memory_order_relaxed);
    if (requestedTarget != activeTargetGain_) {
        activeTargetGain_ = requestedTarget;
        rampFramesRemaining_ = rampFrameCount_;
    }

    float inputPeak = 0.0F;
    float outputPeak = 0.0F;
    std::uint64_t invalidSamples = 0;
    const auto bufferCount = std::min(input->mNumberBuffers, output->mNumberBuffers);

    for (UInt32 frame = 0; frame < frameCount; ++frame) {
        if (rampFramesRemaining_ > 0) {
            currentGain_ += (activeTargetGain_ - currentGain_)
                / static_cast<float>(rampFramesRemaining_);
            --rampFramesRemaining_;
        } else {
            currentGain_ = activeTargetGain_;
        }

        for (UInt32 bufferIndex = 0; bufferIndex < bufferCount; ++bufferIndex) {
            const auto& inputBuffer = input->mBuffers[bufferIndex];
            auto& outputBuffer = output->mBuffers[bufferIndex];
            if (inputBuffer.mData == nullptr || outputBuffer.mData == nullptr) {
                continue;
            }

            const auto channels = std::min(inputBuffer.mNumberChannels, outputBuffer.mNumberChannels);
            const auto inputSamples = inputBuffer.mDataByteSize / sizeof(float);
            const auto outputSamples = outputBuffer.mDataByteSize / sizeof(float);
            const auto baseIndex = static_cast<std::uint64_t>(frame) * channels;
            if (baseIndex + channels > inputSamples || baseIndex + channels > outputSamples) {
                continue;
            }

            const auto* source = static_cast<const float*>(inputBuffer.mData);
            auto* destination = static_cast<float*>(outputBuffer.mData);
            for (UInt32 channel = 0; channel < channels; ++channel) {
                const auto sampleIndex = baseIndex + channel;
                auto sample = source[sampleIndex];
                if (!std::isfinite(sample)) {
                    sample = 0.0F;
                    ++invalidSamples;
                }
                const auto processed = sample * currentGain_;
                destination[sampleIndex] = processed;
                inputPeak = std::max(inputPeak, std::abs(sample));
                outputPeak = std::max(outputPeak, std::abs(processed));
            }
        }
    }

    invalidSampleCount_.fetch_add(invalidSamples, std::memory_order_relaxed);
    inputPeak_.store(inputPeak, std::memory_order_relaxed);
    outputPeak_.store(outputPeak, std::memory_order_relaxed);
}

MixerDSPMetrics MixerDSP::metrics() const noexcept {
    return {
        callbackCount_.load(std::memory_order_relaxed),
        lastCallbackHostTime_.load(std::memory_order_relaxed),
        invalidSampleCount_.load(std::memory_order_relaxed),
        inputPeak_.load(std::memory_order_relaxed),
        outputPeak_.load(std::memory_order_relaxed)
    };
}

} // namespace notchmixer
