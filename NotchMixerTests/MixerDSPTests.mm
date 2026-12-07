#import <XCTest/XCTest.h>

#include "MixerDSP.hpp"
#include <cmath>
#include <limits>
#include <vector>

namespace {

struct StereoBufferList {
    AudioBufferList list;

    StereoBufferList(float* samples, UInt32 frameCount) {
        list.mNumberBuffers = 1;
        list.mBuffers[0].mNumberChannels = 2;
        list.mBuffers[0].mDataByteSize = frameCount * 2 * sizeof(float);
        list.mBuffers[0].mData = samples;
    }
};

struct NonInterleavedStereoBufferList {
    AudioBufferList* list = nullptr;
    std::vector<std::byte> storage;

    NonInterleavedStereoBufferList(float* left, float* right, UInt32 frameCount) {
        const std::size_t bytes = offsetof(AudioBufferList, mBuffers) + 2 * sizeof(AudioBuffer);
        storage.resize(bytes);
        list = reinterpret_cast<AudioBufferList*>(storage.data());
        list->mNumberBuffers = 2;
        list->mBuffers[0].mNumberChannels = 1;
        list->mBuffers[0].mDataByteSize = static_cast<UInt32>(frameCount * sizeof(float));
        list->mBuffers[0].mData = left;
        list->mBuffers[1].mNumberChannels = 1;
        list->mBuffers[1].mDataByteSize = static_cast<UInt32>(frameCount * sizeof(float));
        list->mBuffers[1].mData = right;
    }
};

} // namespace

@interface MixerDSPTests : XCTestCase
@end

@implementation MixerDSPTests

- (void)testUnityGainCopiesInterleavedAudio {
    std::vector<float> input{0.25F, -0.5F, 0.75F, -1.0F};
    std::vector<float> output(4, 99.0F);
    StereoBufferList inputList(input.data(), 2);
    StereoBufferList outputList(output.data(), 2);
    notchmixer::MixerDSP dsp(48'000.0, 1.0F);

    dsp.process(&inputList.list, &outputList.list, 2, 123);

    XCTAssertEqualWithAccuracy(output[0], 0.25F, 0.0001F);
    XCTAssertEqualWithAccuracy(output[1], -0.5F, 0.0001F);
    XCTAssertEqualWithAccuracy(output[2], 0.75F, 0.0001F);
    XCTAssertEqualWithAccuracy(output[3], -1.0F, 0.0001F);
    const auto metrics = dsp.metrics();
    XCTAssertEqual(metrics.callbackCount, 1ULL);
    XCTAssertEqual(metrics.lastCallbackHostTime, 123ULL);
    XCTAssertEqualWithAccuracy(metrics.inputPeak, 1.0F, 0.0001F);
    XCTAssertEqualWithAccuracy(metrics.outputPeak, 1.0F, 0.0001F);
    const auto expectedRMS = std::sqrt(0.46875F);
    XCTAssertEqualWithAccuracy(metrics.inputRMS, expectedRMS, 0.0001F);
    XCTAssertEqualWithAccuracy(metrics.outputRMS, expectedRMS, 0.0001F);
}

- (void)testGainChangeRampsWithoutDiscontinuity {
    constexpr UInt32 frameCount = 600;
    std::vector<float> input(frameCount * 2, 1.0F);
    std::vector<float> output(frameCount * 2, 0.0F);
    StereoBufferList inputList(input.data(), frameCount);
    StereoBufferList outputList(output.data(), frameCount);
    notchmixer::MixerDSP dsp(48'000.0, 1.0F);
    dsp.setTargetGain(0.25F);

    dsp.process(&inputList.list, &outputList.list, frameCount, 1);

    XCTAssertLessThan(output[0], 1.0F);
    XCTAssertGreaterThan(output[0], 0.25F);
    XCTAssertEqualWithAccuracy(output[(frameCount - 1) * 2], 0.25F, 0.0001F);
    for (UInt32 frame = 1; frame < frameCount; ++frame) {
        XCTAssertLessThanOrEqual(output[frame * 2], output[(frame - 1) * 2]);
    }
}

- (void)testMuteRampsToDigitalSilence {
    constexpr UInt32 frameCount = 700;
    std::vector<float> input(frameCount * 2, 0.8F);
    std::vector<float> output(frameCount * 2, 1.0F);
    StereoBufferList inputList(input.data(), frameCount);
    StereoBufferList outputList(output.data(), frameCount);
    notchmixer::MixerDSP dsp(48'000.0, 1.0F);
    dsp.setTargetGain(0.0F);

    dsp.process(&inputList.list, &outputList.list, frameCount, 1);

    XCTAssertEqualWithAccuracy(output.back(), 0.0F, 0.000001F);
}

- (void)testInvalidSamplesBecomeSilenceAndAreCounted {
    std::vector<float> input{
        std::numeric_limits<float>::quiet_NaN(),
        std::numeric_limits<float>::infinity()
    };
    std::vector<float> output(2, 1.0F);
    StereoBufferList inputList(input.data(), 1);
    StereoBufferList outputList(output.data(), 1);
    notchmixer::MixerDSP dsp(48'000.0, 1.0F);

    dsp.process(&inputList.list, &outputList.list, 1, 1);

    XCTAssertEqual(output[0], 0.0F);
    XCTAssertEqual(output[1], 0.0F);
    XCTAssertEqual(dsp.metrics().invalidSampleCount, 2ULL);
}

- (void)testSafetyLimiterLeavesNormalAudioUntouchedAndContainsMixedPeaks {
    std::vector<float> samples{
        0.5F,
        -0.9F,
        1.2F,
        -2.0F,
        std::numeric_limits<float>::quiet_NaN()
    };
    AudioBuffer buffer{
        .mNumberChannels = 1,
        .mDataByteSize = static_cast<UInt32>(samples.size() * sizeof(float)),
        .mData = samples.data()
    };

    notchmixer::applySafetyLimiter(buffer);

    XCTAssertEqualWithAccuracy(samples[0], 0.5F, 0.0001F);
    XCTAssertEqualWithAccuracy(samples[1], -0.9F, 0.0001F);
    XCTAssertGreaterThan(samples[2], 0.9F);
    XCTAssertLessThan(samples[2], 1.0F);
    XCTAssertGreaterThan(samples[3], -1.0F);
    XCTAssertLessThan(samples[3], -0.9F);
    XCTAssertEqual(samples[4], 0.0F);
}

- (void)testMeterWindowKeepsRemainderAcrossCommonCallbackSizes {
    constexpr UInt32 callbackFrames = 512;
    std::vector<float> input(callbackFrames * 2, 0.5F);
    std::vector<float> output(callbackFrames * 2, 0.0F);
    StereoBufferList inputList(input.data(), callbackFrames);
    StereoBufferList outputList(output.data(), callbackFrames);
    notchmixer::MixerDSP dsp(48'000.0, 1.0F);

    for (int callback = 0; callback < 10; ++callback) {
        std::fill(output.begin(), output.end(), 0.0F);
        dsp.process(
            &inputList.list,
            &outputList.list,
            callbackFrames,
            static_cast<std::uint64_t>(callback + 1)
        );
    }

    const auto metrics = dsp.metrics();
    XCTAssertEqual(metrics.meterUpdateCount, 3ULL);
    XCTAssertEqual(metrics.validFrameCount, 5'120ULL);
    XCTAssertEqual(metrics.emptyBufferCount, 0ULL);
    XCTAssertEqualWithAccuracy(metrics.meterInputRMS, 0.5F, 0.0001F);
}

- (void)testMeterPublishesACompleteThirtyHertzWindow {
    constexpr UInt32 frameCount = 800;
    std::vector<float> loudInput(frameCount * 2, 0.9F);
    std::vector<float> quietInput(frameCount * 2, 0.1F);
    std::vector<float> output(frameCount * 2, 0.0F);
    StereoBufferList loudList(loudInput.data(), frameCount);
    StereoBufferList quietList(quietInput.data(), frameCount);
    StereoBufferList outputList(output.data(), frameCount);
    notchmixer::MixerDSP dsp(48'000.0, 1.0F);

    dsp.process(&loudList.list, &outputList.list, frameCount, 1);
    XCTAssertEqual(dsp.metrics().meterUpdateCount, 0ULL);

    dsp.process(&quietList.list, &outputList.list, frameCount, 2);
    const auto metrics = dsp.metrics();
    const auto expectedRMS = std::sqrt((0.9F * 0.9F + 0.1F * 0.1F) / 2.0F);

    XCTAssertEqual(metrics.meterUpdateCount, 1ULL);
    XCTAssertEqualWithAccuracy(metrics.meterInputPeak, 0.9F, 0.0001F);
    XCTAssertEqualWithAccuracy(metrics.meterInputRMS, expectedRMS, 0.001F);
}

- (void)testEqualRouteInputsHaveEqualMeterAmplitudeAtDifferentVolumes {
    constexpr UInt32 frameCount = 1'600;
    std::vector<float> input(frameCount * 2, 0.6F);
    std::vector<float> quietOutput(frameCount * 2, 0.0F);
    std::vector<float> loudOutput(frameCount * 2, 0.0F);
    StereoBufferList inputList(input.data(), frameCount);
    StereoBufferList quietOutputList(quietOutput.data(), frameCount);
    StereoBufferList loudOutputList(loudOutput.data(), frameCount);
    notchmixer::MixerDSP quietRoute(48'000.0, 0.2F);
    notchmixer::MixerDSP loudRoute(48'000.0, 0.9F);

    quietRoute.process(
        &inputList.list,
        &quietOutputList.list,
        frameCount,
        1
    );
    loudRoute.process(
        &inputList.list,
        &loudOutputList.list,
        frameCount,
        1
    );

    const auto quietMetrics = quietRoute.metrics();
    const auto loudMetrics = loudRoute.metrics();
    XCTAssertEqualWithAccuracy(
        quietMetrics.meterInputPeak,
        loudMetrics.meterInputPeak,
        0.0001F
    );
    XCTAssertEqualWithAccuracy(
        quietMetrics.meterInputRMS,
        loudMetrics.meterInputRMS,
        0.0001F
    );
    XCTAssertLessThan(
        quietMetrics.meterOutputPeak,
        loudMetrics.meterOutputPeak
    );
}

- (void)testDifferentRoutesKeepTheirOwnMeterAmplitude {
    constexpr UInt32 frameCount = 1'600;
    std::vector<float> loudInput(frameCount * 2, 0.8F);
    std::vector<float> quietInput(frameCount * 2, 0.2F);
    std::vector<float> loudOutput(frameCount * 2, 0.0F);
    std::vector<float> quietOutput(frameCount * 2, 0.0F);
    StereoBufferList loudInputList(loudInput.data(), frameCount);
    StereoBufferList quietInputList(quietInput.data(), frameCount);
    StereoBufferList loudOutputList(loudOutput.data(), frameCount);
    StereoBufferList quietOutputList(quietOutput.data(), frameCount);
    notchmixer::MixerDSP loudRoute(48'000.0, 1.0F);
    notchmixer::MixerDSP quietRoute(48'000.0, 1.0F);

    loudRoute.process(
        &loudInputList.list,
        &loudOutputList.list,
        frameCount,
        1
    );
    quietRoute.process(
        &quietInputList.list,
        &quietOutputList.list,
        frameCount,
        1
    );

    const auto loudMetrics = loudRoute.metrics();
    const auto quietMetrics = quietRoute.metrics();
    XCTAssertEqualWithAccuracy(loudMetrics.meterInputPeak, 0.8F, 0.0001F);
    XCTAssertEqualWithAccuracy(quietMetrics.meterInputPeak, 0.2F, 0.0001F);
    XCTAssertEqualWithAccuracy(
        loudMetrics.meterInputRMS / quietMetrics.meterInputRMS,
        4.0F,
        0.001F
    );
}

- (void)testIndependentDSPsMixIntoOneOutputWithoutChangingEachOther {
    constexpr UInt32 frameCount = 2;
    std::vector<float> firstInput{0.8F, -0.8F, 0.4F, -0.4F};
    std::vector<float> secondInput{0.2F, -0.2F, 0.6F, -0.6F};
    std::vector<float> output(frameCount * 2, 0.0F);
    StereoBufferList firstList(firstInput.data(), frameCount);
    StereoBufferList secondList(secondInput.data(), frameCount);
    StereoBufferList outputList(output.data(), frameCount);
    notchmixer::MixerDSP firstDSP(48'000.0, 0.25F);
    notchmixer::MixerDSP secondDSP(48'000.0, 0.5F);

    firstDSP.mix(firstList.list.mBuffers[0], outputList.list.mBuffers[0], frameCount, 11);
    secondDSP.mix(secondList.list.mBuffers[0], outputList.list.mBuffers[0], frameCount, 11);

    XCTAssertEqualWithAccuracy(output[0], 0.30F, 0.0001F);
    XCTAssertEqualWithAccuracy(output[1], -0.30F, 0.0001F);
    XCTAssertEqualWithAccuracy(output[2], 0.40F, 0.0001F);
    XCTAssertEqualWithAccuracy(output[3], -0.40F, 0.0001F);
    XCTAssertEqualWithAccuracy(
        firstDSP.metrics().outputPeak / firstDSP.metrics().inputPeak,
        0.25F,
        0.0001F
    );
    XCTAssertEqualWithAccuracy(
        secondDSP.metrics().outputPeak / secondDSP.metrics().inputPeak,
        0.5F,
        0.0001F
    );
}

- (void)testNonInterleavedStereoBuffersMixAndMeterAllChannels {
    constexpr UInt32 frameCount = 1'600;
    std::vector<float> leftIn(frameCount, 0.8F);
    std::vector<float> rightIn(frameCount, 0.0F);
    std::vector<float> leftOut(frameCount, 99.0F);
    std::vector<float> rightOut(frameCount, 99.0F);
    NonInterleavedStereoBufferList inList(leftIn.data(), rightIn.data(), frameCount);
    NonInterleavedStereoBufferList outList(leftOut.data(), rightOut.data(), frameCount);
    notchmixer::MixerDSP dsp(48'000.0, 0.5F);

    dsp.process(inList.list, outList.list, frameCount, 42);

    XCTAssertEqualWithAccuracy(leftOut[0], 0.4F, 0.0001F);
    XCTAssertEqualWithAccuracy(leftOut.back(), 0.4F, 0.0001F);
    XCTAssertEqualWithAccuracy(rightOut[0], 0.0F, 0.0001F);
    XCTAssertEqualWithAccuracy(rightOut.back(), 0.0F, 0.0001F);
    const auto m = dsp.metrics();
    XCTAssertEqual(m.validFrameCount, static_cast<std::uint64_t>(frameCount));
    XCTAssertEqualWithAccuracy(m.meterInputPeak, 0.8F, 0.0001F);
    XCTAssertEqualWithAccuracy(m.meterOutputPeak, 0.4F, 0.0001F);
}

- (void)testCrossLayoutMonoInterleavedToStereoNonInterleaved {
    constexpr UInt32 frameCount = 4;
    std::vector<float> monoIn{0.2F, 0.4F, -0.6F, 0.8F};
    std::vector<float> leftOut(frameCount, 12.0F);
    std::vector<float> rightOut(frameCount, 12.0F);
    AudioBufferList monoList{};
    monoList.mNumberBuffers = 1;
    monoList.mBuffers[0].mNumberChannels = 1;
    monoList.mBuffers[0].mDataByteSize = static_cast<UInt32>(frameCount * sizeof(float));
    monoList.mBuffers[0].mData = monoIn.data();
    NonInterleavedStereoBufferList outList(leftOut.data(), rightOut.data(), frameCount);
    notchmixer::MixerDSP dsp(48'000.0, 0.5F);

    dsp.process(&monoList, outList.list, frameCount, 99);

    XCTAssertEqualWithAccuracy(leftOut[0], 0.1F, 0.0001F);
    XCTAssertEqualWithAccuracy(rightOut[0], 0.1F, 0.0001F);
    XCTAssertEqualWithAccuracy(leftOut[2], -0.3F, 0.0001F);
    XCTAssertEqualWithAccuracy(rightOut[2], -0.3F, 0.0001F);
    XCTAssertEqualWithAccuracy(leftOut[3], 0.4F, 0.0001F);
    XCTAssertEqualWithAccuracy(rightOut[3], 0.4F, 0.0001F);
}

- (void)testZeroByteInputBufferCountsEmptyCallbackWithoutAdvancingValidFrames {
    float dummy = 0.0F;
    std::vector<float> output(8, 1.0F);
    AudioBuffer emptyIn{
        .mNumberChannels = 2,
        .mDataByteSize = 0,
        .mData = &dummy
    };
    StereoBufferList outList(output.data(), 4);
    notchmixer::MixerDSP dsp(48'000.0, 1.0F);

    dsp.mix(emptyIn, outList.list.mBuffers[0], 4, 77);

    const auto m = dsp.metrics();
    XCTAssertEqual(m.callbackCount, 1ULL);
    XCTAssertEqual(m.emptyBufferCount, 1ULL);
    XCTAssertEqual(m.validFrameCount, 0ULL);
}

- (void)testProcessZeroesUnusedExtraOutputBuffers {
    constexpr UInt32 frameCount = 2;
    std::vector<float> inLeft{0.6F, -0.4F};
    std::vector<float> outLeft(frameCount, 88.0F);
    std::vector<float> outRight(frameCount, 88.0F);
    NonInterleavedStereoBufferList partialInList(inLeft.data(), nullptr, frameCount);
    partialInList.list->mBuffers[1].mDataByteSize = 0;
    NonInterleavedStereoBufferList outList(outLeft.data(), outRight.data(), frameCount);
    notchmixer::MixerDSP dsp(48'000.0, 1.0F);

    dsp.process(nullptr, outList.list, frameCount, 10);
    XCTAssertEqual(outLeft[0], 0.0F);
    XCTAssertEqual(outRight[0], 0.0F);

    std::fill(outLeft.begin(), outLeft.end(), 77.0F);
    std::fill(outRight.begin(), outRight.end(), 77.0F);
    dsp.process(partialInList.list, outList.list, frameCount, 11);
    XCTAssertEqualWithAccuracy(outLeft[0], 0.6F, 0.0001F);
    XCTAssertEqualWithAccuracy(outLeft[1], -0.4F, 0.0001F);
    XCTAssertEqual(outRight[0], 0.0F);
    XCTAssertEqual(outRight[1], 0.0F);
}

@end
