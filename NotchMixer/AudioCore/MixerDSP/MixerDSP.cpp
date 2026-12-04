#include "MixerDSP.hpp"

#include <Accelerate/Accelerate.h>
#include <algorithm>
#include <cmath>
#include <cstring>

namespace notchmixer {
namespace {

float sanitizeGain(float gain) noexcept { return std::isfinite(gain) ? std::clamp(gain, 0.0F, 1.0F) : 1.0F; }

float limitSample(float sample) noexcept {
    if (!std::isfinite(sample)) return 0.0F;
    constexpr float knee = 0.9F, headroom = 1.0F - knee;
    const float mag = std::abs(sample);
    if (mag <= knee) return sample;
    const float excess = (mag - knee) / headroom;
    return std::copysign(std::min(knee + headroom * excess / (1.0F + excess), 1.0F), sample);
}

float rmsFrom(double energy, std::uint64_t sampleCount) noexcept {
    return sampleCount > 0 ? static_cast<float>(std::sqrt(energy / sampleCount)) : 0.0F;
}

} // namespace

void applySafetyLimiter(AudioBuffer& buffer) noexcept {
    if (buffer.mData == nullptr || buffer.mDataByteSize < sizeof(float)) return;
    auto* samples = static_cast<float*>(buffer.mData);
    const auto sampleCount = buffer.mDataByteSize / sizeof(float);
    float maxMag = 0.0F, sumSq = 0.0F;
    vDSP_maxmgv(samples, 1, &maxMag, static_cast<vDSP_Length>(sampleCount));
    vDSP_svesq(samples, 1, &sumSq, static_cast<vDSP_Length>(sampleCount));
    if (std::isfinite(sumSq) && std::isfinite(maxMag) && maxMag <= 0.9F) return;
    for (std::uint32_t i = 0; i < sampleCount; ++i) samples[i] = limitSample(samples[i]);
}

MixerDSP::MixerDSP(double sampleRate, float initialGain) noexcept { reset(sampleRate, initialGain); }

void MixerDSP::reset(double sampleRate, float initialGain) noexcept {
    const double safeRate = (std::isfinite(sampleRate) && sampleRate > 0.0) ? sampleRate : 48'000.0;
    rampFrameCount_ = static_cast<std::uint32_t>(std::max(1.0, std::round(safeRate * rampDurationSeconds)));
    meterWindowFrameCount_ = static_cast<std::uint32_t>(std::max(1.0, std::round(safeRate / 30.0)));
    clearMeterAccumulators();

    const float safeGain = sanitizeGain(initialGain);
    targetGain_.store(safeGain, std::memory_order_relaxed);
    activeTargetGain_ = safeGain;
    currentGain_ = safeGain;
    gainStep_ = 0.0F;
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

void MixerDSP::setTargetGain(float gain) noexcept { targetGain_.store(sanitizeGain(gain), std::memory_order_relaxed); }
float MixerDSP::targetGain() const noexcept { return targetGain_.load(std::memory_order_relaxed); }

void MixerDSP::syncRampTarget() noexcept {
    const float requested = targetGain_.load(std::memory_order_relaxed);
    if (requested == activeTargetGain_) return;
    activeTargetGain_ = requested;
    rampFramesRemaining_ = rampFrameCount_;
    gainStep_ = rampFrameCount_ > 0 ? (activeTargetGain_ - currentGain_) / static_cast<float>(rampFrameCount_) : 0.0F;
}

void MixerDSP::process(const AudioBufferList* input, AudioBufferList* output, UInt32 frameCount, std::uint64_t hostTime) noexcept {
    if (output == nullptr) return;
    for (UInt32 i = 0; i < output->mNumberBuffers; ++i) {
        if (output->mBuffers[i].mData != nullptr && output->mBuffers[i].mDataByteSize > 0) {
            std::memset(output->mBuffers[i].mData, 0, output->mBuffers[i].mDataByteSize);
        }
    }
    if (input == nullptr || frameCount == 0 || output->mNumberBuffers == 0 || input->mNumberBuffers == 0) {
        callbackCount_.fetch_add(1, std::memory_order_relaxed);
        lastCallbackHostTime_.store(hostTime, std::memory_order_relaxed);
        recordSilentCallback();
        return;
    }

    const UInt32 bufferCount = std::min(input->mNumberBuffers, output->mNumberBuffers);
    if (bufferCount == 1) { mix(input->mBuffers[0], output->mBuffers[0], frameCount, hostTime); return; }

    callbackCount_.fetch_add(1, std::memory_order_relaxed);
    lastCallbackHostTime_.store(hostTime, std::memory_order_relaxed);
    bool anyValid = false;
    for (UInt32 i = 0; i < bufferCount; ++i) {
        if (input->mBuffers[i].mData != nullptr && output->mBuffers[i].mData != nullptr) { anyValid = true; break; }
    }
    if (!anyValid) { recordSilentCallback(); return; }

    validFrameCount_.fetch_add(frameCount, std::memory_order_relaxed);
    lastValidHostTime_.store(hostTime, std::memory_order_relaxed);
    syncRampTarget();

    MixStats totalStats{};
    const float startGain = currentGain_;
    const std::uint32_t startRamp = rampFramesRemaining_;
    float endGain = startGain;
    std::uint32_t endRamp = startRamp;

    for (UInt32 i = 0; i < bufferCount; ++i) {
        float branchGain = startGain;
        std::uint32_t branchRamp = startRamp;
        mixSingleBuffer(input->mBuffers[i], output->mBuffers[i], frameCount, i + 1 == bufferCount, totalStats, branchGain, branchRamp);
        endGain = branchGain;
        endRamp = branchRamp;
    }
    currentGain_ = endGain;
    rampFramesRemaining_ = endRamp;
    commitCallbackMetrics(totalStats);
}

void MixerDSP::mix(const AudioBuffer& input, AudioBuffer& output, UInt32 frameCount, std::uint64_t hostTime) noexcept {
    callbackCount_.fetch_add(1, std::memory_order_relaxed);
    lastCallbackHostTime_.store(hostTime, std::memory_order_relaxed);
    if (frameCount == 0 || input.mData == nullptr || output.mData == nullptr) { recordSilentCallback(); return; }
    validFrameCount_.fetch_add(frameCount, std::memory_order_relaxed);
    lastValidHostTime_.store(hostTime, std::memory_order_relaxed);
    syncRampTarget();

    MixStats stats{};
    mixSingleBuffer(input, output, frameCount, true, stats, currentGain_, rampFramesRemaining_);
    commitCallbackMetrics(stats);
}

void MixerDSP::mixScalarFrame(const float* source, float* destination, std::size_t baseIndex, UInt32 channels, float gain, bool accumulateMeters, MixStats& stats) noexcept {
    float fInPeak = 0.0F, fOutPeak = 0.0F;
    double fInEnergy = 0.0, fOutEnergy = 0.0;
    for (UInt32 ch = 0; ch < channels; ++ch) {
        const auto idx = baseIndex + ch;
        float sample = source[idx];
        if (!std::isfinite(sample)) { sample = 0.0F; ++stats.invalidSamples; }
        const float processed = sample * gain;
        destination[idx] += processed;
        fInPeak = std::max(fInPeak, std::abs(sample));
        fOutPeak = std::max(fOutPeak, std::abs(processed));
        fInEnergy += static_cast<double>(sample) * sample;
        fOutEnergy += static_cast<double>(processed) * processed;
    }
    stats.inputPeak = std::max(stats.inputPeak, fInPeak);
    stats.outputPeak = std::max(stats.outputPeak, fOutPeak);
    stats.inputEnergy += fInEnergy;
    stats.outputEnergy += fOutEnergy;
    stats.measuredSamples += channels;
    if (accumulateMeters) accumulateMeterChunk(fInPeak, fOutPeak, fInEnergy, fOutEnergy, channels, 1);
}

void MixerDSP::mixSingleBuffer(const AudioBuffer& input, AudioBuffer& output, UInt32 frameCount, bool accumulateMeters, MixStats& stats, float& gainState, std::uint32_t& rampRemainingState) noexcept {
    if (input.mData == nullptr || output.mData == nullptr) return;
    const UInt32 channels = std::min(input.mNumberChannels, output.mNumberChannels);
    if (channels == 0) return;

    const auto maxFrames = static_cast<UInt32>(std::min(input.mDataByteSize / sizeof(float), output.mDataByteSize / sizeof(float)) / channels);
    const UInt32 availableFrames = std::min(frameCount, maxFrames);
    const auto* source = static_cast<const float*>(input.mData);
    auto* destination = static_cast<float*>(output.mData);

    UInt32 frameOffset = 0;
    while (frameOffset < availableFrames && rampRemainingState > 0) {
        if (rampRemainingState == 1) { gainState = activeTargetGain_; rampRemainingState = 0; }
        else { gainState += gainStep_; --rampRemainingState; }
        mixScalarFrame(source, destination, static_cast<std::size_t>(frameOffset) * channels, channels, gainState, accumulateMeters, stats);
        ++frameOffset;
    }
    if (frameOffset >= availableFrames) return;
    gainState = activeTargetGain_;

    while (frameOffset < availableFrames) {
        const UInt32 remaining = availableFrames - frameOffset;
        UInt32 chunkFrames = remaining;
        if (accumulateMeters) {
            const UInt32 cap = meterWindowFrameCount_ > meterAccumulatedFrameCount_ ? (meterWindowFrameCount_ - meterAccumulatedFrameCount_) : meterWindowFrameCount_;
            chunkFrames = std::min(remaining, cap);
        }
        const auto sampleOffset = static_cast<std::size_t>(frameOffset) * channels;
        const auto chunkSamples = static_cast<std::size_t>(chunkFrames) * channels;
        const auto* src = source + sampleOffset;
        auto* dst = destination + sampleOffset;
        const auto length = static_cast<vDSP_Length>(chunkSamples);

        float chunkInPeak = 0.0F, chunkSumSq = 0.0F;
        vDSP_maxmgv(src, 1, &chunkInPeak, length);
        vDSP_svesq(src, 1, &chunkSumSq, length);

        if (std::isfinite(chunkSumSq) && std::isfinite(chunkInPeak)) {
            if (gainState > 0.0F) vDSP_vsma(src, 1, &gainState, dst, 1, dst, 1, length);
            const float chunkOutPeak = chunkInPeak * gainState;
            const double chunkInEnergy = static_cast<double>(chunkSumSq);
            const double gD = static_cast<double>(gainState), chunkOutEnergy = chunkInEnergy * gD * gD;
            stats.inputPeak = std::max(stats.inputPeak, chunkInPeak);
            stats.outputPeak = std::max(stats.outputPeak, chunkOutPeak);
            stats.inputEnergy += chunkInEnergy;
            stats.outputEnergy += chunkOutEnergy;
            stats.measuredSamples += chunkSamples;
            if (accumulateMeters) accumulateMeterChunk(chunkInPeak, chunkOutPeak, chunkInEnergy, chunkOutEnergy, chunkSamples, chunkFrames);
        } else {
            for (UInt32 lf = 0; lf < chunkFrames; ++lf) {
                mixScalarFrame(src, dst, static_cast<std::size_t>(lf) * channels, channels, gainState, accumulateMeters, stats);
            }
        }
        frameOffset += chunkFrames;
    }
}

void MixerDSP::accumulateMeterChunk(float inputPeak, float outputPeak, double inputEnergy, double outputEnergy, std::uint64_t sampleCount, UInt32 frameCount) noexcept {
    meterInputPeakAccumulator_ = std::max(meterInputPeakAccumulator_, inputPeak);
    meterOutputPeakAccumulator_ = std::max(meterOutputPeakAccumulator_, outputPeak);
    meterInputEnergyAccumulator_ += inputEnergy;
    meterOutputEnergyAccumulator_ += outputEnergy;
    meterMeasuredSampleCount_ += sampleCount;
    meterAccumulatedFrameCount_ += frameCount;
    if (meterAccumulatedFrameCount_ >= meterWindowFrameCount_) publishMeterWindow();
}

void MixerDSP::clearMeterAccumulators() noexcept {
    meterAccumulatedFrameCount_ = 0;
    meterInputPeakAccumulator_ = 0.0F;
    meterOutputPeakAccumulator_ = 0.0F;
    meterInputEnergyAccumulator_ = 0.0;
    meterOutputEnergyAccumulator_ = 0.0;
    meterMeasuredSampleCount_ = 0;
}

void MixerDSP::commitCallbackMetrics(const MixStats& stats) noexcept {
    invalidSampleCount_.fetch_add(stats.invalidSamples, std::memory_order_relaxed);
    inputPeak_.store(stats.inputPeak, std::memory_order_relaxed);
    outputPeak_.store(stats.outputPeak, std::memory_order_relaxed);
    inputRMS_.store(rmsFrom(stats.inputEnergy, stats.measuredSamples), std::memory_order_relaxed);
    outputRMS_.store(rmsFrom(stats.outputEnergy, stats.measuredSamples), std::memory_order_relaxed);
}

void MixerDSP::recordSilentCallback() noexcept {
    emptyBufferCount_.fetch_add(1, std::memory_order_relaxed);
    inputPeak_.store(0.0F, std::memory_order_relaxed);
    outputPeak_.store(0.0F, std::memory_order_relaxed);
    inputRMS_.store(0.0F, std::memory_order_relaxed);
    outputRMS_.store(0.0F, std::memory_order_relaxed);
    clearMeterAccumulators();
    publishMeterWindow();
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

    std::uint64_t seq1 = 0, seq2 = 0;
    do {
        seq1 = meterSequence_.load(std::memory_order_acquire);
        if ((seq1 & 1U) != 0) continue;
        result.meterUpdateCount = meterUpdateCount_.load(std::memory_order_relaxed);
        result.meterInputPeak = meterInputPeak_.load(std::memory_order_relaxed);
        result.meterOutputPeak = meterOutputPeak_.load(std::memory_order_relaxed);
        result.meterInputRMS = meterInputRMS_.load(std::memory_order_relaxed);
        result.meterOutputRMS = meterOutputRMS_.load(std::memory_order_relaxed);
        std::atomic_thread_fence(std::memory_order_acquire);
        seq2 = meterSequence_.load(std::memory_order_relaxed);
    } while (seq1 != seq2 || (seq2 & 1U) != 0);
    return result;
}

void MixerDSP::publishMeterWindow() noexcept {
    const float inRMS = rmsFrom(meterInputEnergyAccumulator_, meterMeasuredSampleCount_);
    const float outRMS = rmsFrom(meterOutputEnergyAccumulator_, meterMeasuredSampleCount_);
    meterSequence_.fetch_add(1, std::memory_order_acq_rel);
    meterInputPeak_.store(meterInputPeakAccumulator_, std::memory_order_relaxed);
    meterOutputPeak_.store(meterOutputPeakAccumulator_, std::memory_order_relaxed);
    meterInputRMS_.store(inRMS, std::memory_order_relaxed);
    meterOutputRMS_.store(outRMS, std::memory_order_relaxed);
    meterUpdateCount_.fetch_add(1, std::memory_order_relaxed);
    meterSequence_.fetch_add(1, std::memory_order_release);
    clearMeterAccumulators();
}

} // namespace notchmixer
