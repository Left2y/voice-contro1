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

@end
