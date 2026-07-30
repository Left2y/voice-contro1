#import "NMAudioChannelEngine.h"

#import "MixerDSP.hpp"

#import <CoreAudio/CoreAudio.h>
#import <CoreAudio/CATapDescription.h>
#import <CoreAudio/AudioHardwareTapping.h>
#import <algorithm>
#import <cmath>
#import <memory>
#import <string>
#import <unistd.h>
#import <vector>

namespace {

constexpr AudioObjectPropertyAddress propertyAddress(
    AudioObjectPropertySelector selector,
    AudioObjectPropertyScope scope = kAudioObjectPropertyScopeGlobal,
    AudioObjectPropertyElement element = kAudioObjectPropertyElementMain
) noexcept {
    return {selector, scope, element};
}

NSString* const errorDomain = @"com.cyleft.NotchMixer.AudioChannel";

enum class EngineError : NSInteger {
    invalidProcessList = 1,
    defaultOutputUnavailable,
    defaultOutputUIDUnavailable,
    unsupportedOutputDevice,
    outputStreamUnavailable,
    unsupportedOutputFormat,
    createTapFailed,
    tapUIDUnavailable,
    tapFormatUnavailable,
    formatMismatch,
    createAggregateFailed,
    aggregateNotReady,
    createIOProcFailed,
    startDeviceFailed,
    duplicateChannel,
    updateTapListFailed,
    tapOrderMismatch,
    stopDeviceFailed,
    destroyIOProcFailed,
    destroyAggregateFailed,
    rollbackFailed
};

NSString* fourCC(OSStatus status) {
    const UInt32 value = static_cast<UInt32>(status);
    char characters[5] = {
        static_cast<char>((value >> 24) & 0xFF),
        static_cast<char>((value >> 16) & 0xFF),
        static_cast<char>((value >> 8) & 0xFF),
        static_cast<char>(value & 0xFF),
        '\0'
    };
    for (NSInteger index = 0; index < 4; ++index) {
        if (characters[index] < 32 || characters[index] > 126) {
            return [NSString stringWithFormat:@"%d", static_cast<int>(status)];
        }
    }
    return [NSString stringWithFormat:@"'%s'", characters];
}

NSError* makeError(EngineError code, NSString* description, OSStatus status = noErr) {
    NSMutableDictionary* userInfo = [@{NSLocalizedDescriptionKey: description} mutableCopy];
    if (status != noErr) {
        userInfo[NSLocalizedFailureReasonErrorKey] = [NSString stringWithFormat:@"Core Audio: %@", fourCC(status)];
    }
    return [NSError errorWithDomain:errorDomain code:static_cast<NSInteger>(code) userInfo:userInfo];
}

template<typename T>
bool readValue(
    AudioObjectID objectID,
    AudioObjectPropertyAddress address,
    T& value
) noexcept {
    UInt32 size = sizeof(T);
    return AudioObjectGetPropertyData(objectID, &address, 0, nullptr, &size, &value) == noErr;
}

NSString* readString(AudioObjectID objectID, AudioObjectPropertyAddress address) {
    CFStringRef value = nullptr;
    UInt32 size = sizeof(value);
    const auto status = AudioObjectGetPropertyData(objectID, &address, 0, nullptr, &size, &value);
    if (status != noErr || value == nullptr) {
        return nil;
    }
    return CFBridgingRelease(value);
}

bool isSupportedFloatFormat(const AudioStreamBasicDescription& format) noexcept {
    if (format.mFormatID != kAudioFormatLinearPCM || format.mChannelsPerFrame == 0) {
        return false;
    }
    const auto requiredFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked;
    if ((format.mFormatFlags & requiredFlags) != requiredFlags) {
        return false;
    }
    if ((format.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0
        || (format.mFormatFlags & kAudioFormatFlagIsBigEndian) != 0) {
        return false;
    }
    const auto expectedBytesPerFrame = format.mChannelsPerFrame * sizeof(float);
    return format.mBitsPerChannel == 32
        && format.mFramesPerPacket == 1
        && format.mBytesPerFrame == expectedBytesPerFrame
        && format.mBytesPerPacket == expectedBytesPerFrame;
}

bool formatsMatch(
    const AudioStreamBasicDescription& input,
    const AudioStreamBasicDescription& output
) noexcept {
    constexpr double rateTolerance = 0.5;
    return std::abs(input.mSampleRate - output.mSampleRate) < rateTolerance
        && input.mFormatID == output.mFormatID
        && input.mFormatFlags == output.mFormatFlags
        && input.mBytesPerPacket == output.mBytesPerPacket
        && input.mFramesPerPacket == output.mFramesPerPacket
        && input.mBytesPerFrame == output.mBytesPerFrame
        && input.mChannelsPerFrame == output.mChannelsPerFrame
        && input.mBitsPerChannel == output.mBitsPerChannel;
}

UInt32 channelCount(AudioObjectID deviceID, AudioObjectPropertyScope scope) {
    auto address = propertyAddress(kAudioDevicePropertyStreamConfiguration, scope);
    UInt32 size = 0;
    if (AudioObjectGetPropertyDataSize(deviceID, &address, 0, nullptr, &size) != noErr
        || size < offsetof(AudioBufferList, mBuffers)) {
        return 0;
    }

    auto storage = std::make_unique<std::byte[]>(size);
    auto* list = reinterpret_cast<AudioBufferList*>(storage.get());
    if (AudioObjectGetPropertyData(deviceID, &address, 0, nullptr, &size, list) != noErr) {
        return 0;
    }

    UInt32 total = 0;
    for (UInt32 index = 0; index < list->mNumberBuffers; ++index) {
        total += list->mBuffers[index].mNumberChannels;
    }
    return total;
}

bool waitForAggregateDevice(
    AudioObjectID deviceID,
    UInt32 expectedInputChannels,
    UInt32 expectedOutputChannels
) {
    for (NSInteger attempt = 0; attempt < 200; ++attempt) {
        UInt32 alive = 0;
        const bool isAlive = readValue(
            deviceID,
            propertyAddress(kAudioDevicePropertyDeviceIsAlive),
            alive
        ) && alive != 0;
        const auto inputChannels = channelCount(deviceID, kAudioDevicePropertyScopeInput);
        const auto outputChannels = channelCount(deviceID, kAudioDevicePropertyScopeOutput);
        if (isAlive
            && inputChannels >= expectedInputChannels
            && outputChannels >= expectedOutputChannels) {
            return true;
        }
        usleep(10'000);
    }
    return false;
}

UInt32 streamCount(AudioObjectID deviceID, AudioObjectPropertyScope scope) {
    auto address = propertyAddress(kAudioDevicePropertyStreams, scope);
    UInt32 size = 0;
    if (AudioObjectGetPropertyDataSize(deviceID, &address, 0, nullptr, &size) != noErr) {
        return 0;
    }
    return size / sizeof(AudioObjectID);
}

bool waitForGraphDevice(
    AudioObjectID deviceID,
    UInt32 expectedInputStreams,
    UInt32 expectedInputChannels,
    UInt32 expectedOutputChannels
) {
    for (NSInteger attempt = 0; attempt < 300; ++attempt) {
        UInt32 alive = 0;
        const bool isAlive = readValue(
            deviceID,
            propertyAddress(kAudioDevicePropertyDeviceIsAlive),
            alive
        ) && alive != 0;
        if (isAlive
            && streamCount(deviceID, kAudioDevicePropertyScopeInput) == expectedInputStreams
            && channelCount(deviceID, kAudioDevicePropertyScopeInput) >= expectedInputChannels
            && channelCount(deviceID, kAudioDevicePropertyScopeOutput) >= expectedOutputChannels) {
            return true;
        }
        usleep(10'000);
    }
    return false;
}

bool firstOutputStream(
    AudioObjectID deviceID,
    NSInteger& streamIndex,
    AudioStreamBasicDescription& format
) {
    auto streamsAddress = propertyAddress(kAudioDevicePropertyStreams, kAudioDevicePropertyScopeOutput);
    UInt32 size = 0;
    auto status = AudioObjectGetPropertyDataSize(deviceID, &streamsAddress, 0, nullptr, &size);
    if (status != noErr || size < sizeof(AudioObjectID)) {
        return false;
    }

    const auto count = size / sizeof(AudioObjectID);
    // A single selected tap stream must map one-to-one to the output buffer list.
    // Multi-stream and nested aggregate devices stay on native audio in Alpha.
    if (count != 1) {
        return false;
    }
    auto streams = std::make_unique<AudioObjectID[]>(count);
    status = AudioObjectGetPropertyData(deviceID, &streamsAddress, 0, nullptr, &size, streams.get());
    if (status != noErr) {
        return false;
    }

    for (UInt32 index = 0; index < count; ++index) {
        AudioStreamBasicDescription candidate{};
        auto formatAddress = propertyAddress(kAudioStreamPropertyVirtualFormat);
        if (readValue(streams[index], formatAddress, candidate)) {
            streamIndex = static_cast<NSInteger>(index);
            format = candidate;
            return true;
        }
    }
    return false;
}

struct ChannelContext final {
    notchmixer::MixerDSP dsp;
    std::atomic<bool> alive{true};

    ChannelContext(double sampleRate, float initialGain) noexcept
        : dsp(sampleRate, initialGain) {}
};

struct GraphChannelContext final {
    __strong NSString* channelID;
    AudioObjectID tapID;
    __strong NSString* tapUID;
    notchmixer::MixerDSP dsp;
    float desiredGain;
    std::atomic<bool> alive{true};

    GraphChannelContext(
        NSString* channelID,
        AudioObjectID tapID,
        NSString* tapUID,
        double sampleRate,
        float initialGain
    ) noexcept
        : channelID([channelID copy]),
          tapID(tapID),
          tapUID([tapUID copy]),
          dsp(sampleRate, 1.0F),
          desiredGain(initialGain) {}
};

struct GraphRuntime final {
    std::vector<GraphChannelContext*> channels;
};

void processAudio(
    const AudioTimeStamp* now,
    const AudioBufferList* input,
    AudioBufferList* output,
    ChannelContext* context
) noexcept {
    if (context == nullptr || !context->alive.load(std::memory_order_relaxed)) {
        return;
    }

    UInt32 frameCount = 0;
    if (output != nullptr && output->mNumberBuffers > 0) {
        const auto& buffer = output->mBuffers[0];
        const auto channelCount = std::max(buffer.mNumberChannels, UInt32(1));
        frameCount = buffer.mDataByteSize / (channelCount * sizeof(float));
    } else if (input != nullptr && input->mNumberBuffers > 0) {
        const auto& buffer = input->mBuffers[0];
        const auto channelCount = std::max(buffer.mNumberChannels, UInt32(1));
        frameCount = buffer.mDataByteSize / (channelCount * sizeof(float));
    }

    const auto hostTime = now != nullptr && (now->mFlags & kAudioTimeStampHostTimeValid) != 0
        ? now->mHostTime
        : 0;
    context->dsp.process(input, output, frameCount, hostTime);
}

void processGraphAudio(
    const AudioTimeStamp* now,
    const AudioBufferList* input,
    AudioBufferList* output,
    GraphRuntime* runtime
) noexcept {
    if (runtime == nullptr || output == nullptr || output->mNumberBuffers != 1) {
        return;
    }

    auto& outputBuffer = output->mBuffers[0];
    if (outputBuffer.mData == nullptr || outputBuffer.mDataByteSize == 0) {
        return;
    }
    std::memset(outputBuffer.mData, 0, outputBuffer.mDataByteSize);

    if (input == nullptr || input->mNumberBuffers == 0) {
        return;
    }

    const auto outputChannelCount = std::max(outputBuffer.mNumberChannels, UInt32(1));
    const UInt32 frameCount = outputBuffer.mDataByteSize
        / static_cast<UInt32>(outputChannelCount * sizeof(float));
    const auto hostTime = now != nullptr && (now->mFlags & kAudioTimeStampHostTimeValid) != 0
        ? now->mHostTime
        : 0;
    const auto channelCount = std::min(
        static_cast<size_t>(input->mNumberBuffers),
        runtime->channels.size()
    );

    for (size_t index = 0; index < channelCount; ++index) {
        auto* channel = runtime->channels[index];
        if (channel == nullptr || !channel->alive.load(std::memory_order_relaxed)) {
            continue;
        }
        channel->dsp.mix(input->mBuffers[index], outputBuffer, frameCount, hostTime);
    }
    notchmixer::applySafetyLimiter(outputBuffer);
}

OSStatus graphIOProc(
    AudioObjectID,
    const AudioTimeStamp* now,
    const AudioBufferList* input,
    const AudioTimeStamp*,
    AudioBufferList* output,
    const AudioTimeStamp*,
    void* clientData
) noexcept {
    processGraphAudio(
        now,
        input,
        output,
        static_cast<GraphRuntime*>(clientData)
    );
    return noErr;
}

std::unique_ptr<GraphChannelContext> createGraphChannel(
    NSString* channelID,
    NSArray<NSNumber*>* processObjectIDs,
    NSString* outputDeviceUID,
    NSInteger outputStreamIndex,
    const AudioStreamBasicDescription& outputFormat,
    float volume,
    bool muted,
    NSError** error
) {
    CATapDescription* tapDescription = [[CATapDescription alloc]
        initWithProcesses:processObjectIDs
        andDeviceUID:outputDeviceUID
        withStream:outputStreamIndex];
    tapDescription.UUID = NSUUID.UUID;
    tapDescription.name = [NSString stringWithFormat:@"Voice Contro1 · %@", channelID];
    tapDescription.privateTap = YES;
    tapDescription.muteBehavior = CATapMutedWhenTapped;

    AudioObjectID tapID = kAudioObjectUnknown;
    const auto status = AudioHardwareCreateProcessTap(tapDescription, &tapID);
    if (status != noErr || tapID == kAudioObjectUnknown) {
        if (error != nullptr) {
            *error = makeError(EngineError::createTapFailed, @"无法创建应用音频 Tap。", status);
        }
        return nullptr;
    }

    NSString* tapUID = readString(tapID, propertyAddress(kAudioTapPropertyUID));
    if (tapUID.length == 0) {
        if (error != nullptr) {
            *error = makeError(EngineError::tapUIDUnavailable, @"无法读取音频 Tap 标识。");
        }
        AudioHardwareDestroyProcessTap(tapID);
        return nullptr;
    }

    AudioStreamBasicDescription tapFormat{};
    if (!readValue(tapID, propertyAddress(kAudioTapPropertyFormat), tapFormat)) {
        if (error != nullptr) {
            *error = makeError(EngineError::tapFormatUnavailable, @"无法读取音频 Tap 格式。");
        }
        AudioHardwareDestroyProcessTap(tapID);
        return nullptr;
    }
    if (!isSupportedFloatFormat(tapFormat) || !formatsMatch(tapFormat, outputFormat)) {
        if (error != nullptr) {
            *error = makeError(
                EngineError::formatMismatch,
                @"Tap 与输出设备格式不匹配，已放弃接管以保护原声。"
            );
        }
        AudioHardwareDestroyProcessTap(tapID);
        return nullptr;
    }

    const auto initialGain = muted ? 0.0F : std::clamp(volume, 0.0F, 1.0F);
    return std::make_unique<GraphChannelContext>(
        channelID,
        tapID,
        tapUID,
        tapFormat.mSampleRate,
        initialGain
    );
}

} // namespace

@interface NMAudioChannelMetrics ()

@property(nonatomic, readwrite) uint64_t callbackCount;
@property(nonatomic, readwrite) uint64_t lastCallbackHostTime;
@property(nonatomic, readwrite) uint64_t invalidSampleCount;
@property(nonatomic, readwrite) uint64_t validFrameCount;
@property(nonatomic, readwrite) uint64_t emptyBufferCount;
@property(nonatomic, readwrite) uint64_t lastValidHostTime;
@property(nonatomic, readwrite) uint64_t meterUpdateCount;
@property(nonatomic, readwrite) float inputPeak;
@property(nonatomic, readwrite) float outputPeak;
@property(nonatomic, readwrite) float inputRMS;
@property(nonatomic, readwrite) float outputRMS;
@property(nonatomic, readwrite) float meterInputPeak;
@property(nonatomic, readwrite) float meterOutputPeak;
@property(nonatomic, readwrite) float meterInputRMS;
@property(nonatomic, readwrite) float meterOutputRMS;

@end

@implementation NMAudioChannelMetrics
@end

@interface NMAudioGraphEngine () {
    AudioObjectID _outputDeviceID;
    NSString* _outputDeviceUID;
    NSInteger _outputStreamIndex;
    AudioStreamBasicDescription _outputFormat;
    AudioObjectID _aggregateDeviceID;
    AudioDeviceIOProcID _ioProcID;
    std::vector<std::unique_ptr<GraphChannelContext>> _channels;
    std::unique_ptr<GraphRuntime> _runtime;
}

@property(nonatomic, readwrite, getter=isRunning) BOOL running;

- (BOOL)stopIO:(NSError* _Nullable* _Nullable)error;
- (BOOL)destroyAggregateDevice:(NSError* _Nullable* _Nullable)error;
- (void)fadeAllToNative;
- (void)restoreDesiredGains;
- (void)teardownGraphFailOpen;

@end

@implementation NMAudioGraphEngine

- (instancetype)init {
    self = [super init];
    if (self == nil) {
        return nil;
    }
    _outputDeviceID = kAudioObjectUnknown;
    _outputStreamIndex = 0;
    _outputFormat = {};
    _aggregateDeviceID = kAudioObjectUnknown;
    _ioProcID = nullptr;
    return self;
}

- (void)dealloc {
    [self stopImmediately];
}

- (BOOL)addChannelWithID:(NSString*)channelID
        processObjectIDs:(NSArray<NSNumber*>*)processObjectIDs
                  volume:(float)volume
                   muted:(BOOL)muted
                   error:(NSError* _Nullable* _Nullable)error {
    if (processObjectIDs.count == 0) {
        if (error != nullptr) {
            *error = makeError(EngineError::invalidProcessList, @"没有可接管的音频进程。");
        }
        return NO;
    }
    if ([self contextForChannelID:channelID] != nullptr) {
        if (error != nullptr) {
            *error = makeError(EngineError::duplicateChannel, @"该应用音频通道已经存在。");
        }
        return NO;
    }
    if (_outputDeviceID == kAudioObjectUnknown && ![self prepareOutput:error]) {
        return NO;
    }

    auto channel = createGraphChannel(
        channelID,
        processObjectIDs,
        _outputDeviceUID,
        _outputStreamIndex,
        _outputFormat,
        volume,
        muted,
        error
    );
    if (channel == nullptr) {
        return NO;
    }

    _channels.push_back(std::move(channel));
    if (_aggregateDeviceID == kAudioObjectUnknown) {
        if (![self createAggregateDevice:error] || ![self startIO:error]) {
            [self teardownGraphFailOpen];
            return NO;
        }
        [self restoreDesiredGains];
    } else if (![self reconfigureIO:error]) {
        auto failedChannel = std::move(_channels.back());
        _channels.pop_back();

        // If IOProc destruction itself failed, the old aggregate composition is
        // still authoritative. Do not mutate its tap list underneath a live or
        // registered callback.
        if (_ioProcID != nullptr) {
            AudioHardwareDestroyProcessTap(failedChannel->tapID);
            [self restoreDesiredGains];
            return NO;
        }

        NSError* rollbackError = nil;
        const auto rolledBack = [self setAggregateTapList:&rollbackError]
            && [self waitForCurrentGraph:&rollbackError]
            && [self startIO:&rollbackError];
        if (rolledBack) {
            [self restoreDesiredGains];
            AudioHardwareDestroyProcessTap(failedChannel->tapID);
            self.running = YES;
            return NO;
        }

        _channels.push_back(std::move(failedChannel));
        [self teardownGraphFailOpen];
        if (error != nullptr) {
            *error = makeError(
                EngineError::rollbackFailed,
                @"共享音频图回滚失败，已停止全部接管并恢复系统原声。",
                noErr
            );
        }
        return NO;
    }

    self.running = YES;
    return YES;
}

- (void)setVolume:(float)volume muted:(BOOL)muted forChannelID:(NSString*)channelID {
    auto* channel = [self contextForChannelID:channelID];
    if (channel == nullptr) {
        return;
    }
    const auto clampedVolume = std::clamp(std::isfinite(volume) ? volume : 1.0F, 0.0F, 1.0F);
    channel->desiredGain = muted ? 0.0F : clampedVolume;
    channel->dsp.setTargetGain(channel->desiredGain);
}

- (NMAudioChannelMetrics*)metricsForChannelID:(NSString*)channelID {
    NMAudioChannelMetrics* result = [[NMAudioChannelMetrics alloc] init];
    auto* channel = [self contextForChannelID:channelID];
    if (channel == nullptr) {
        return result;
    }
    const auto metrics = channel->dsp.metrics();
    result.callbackCount = metrics.callbackCount;
    result.lastCallbackHostTime = metrics.lastCallbackHostTime;
    result.invalidSampleCount = metrics.invalidSampleCount;
    result.validFrameCount = metrics.validFrameCount;
    result.emptyBufferCount = metrics.emptyBufferCount;
    result.lastValidHostTime = metrics.lastValidHostTime;
    result.meterUpdateCount = metrics.meterUpdateCount;
    result.inputPeak = metrics.inputPeak;
    result.outputPeak = metrics.outputPeak;
    result.inputRMS = metrics.inputRMS;
    result.outputRMS = metrics.outputRMS;
    result.meterInputPeak = metrics.meterInputPeak;
    result.meterOutputPeak = metrics.meterOutputPeak;
    result.meterInputRMS = metrics.meterInputRMS;
    result.meterOutputRMS = metrics.meterOutputRMS;
    return result;
}

- (void)removeChannelWithID:(NSString*)channelID gracefully:(BOOL)gracefully {
    const auto iterator = std::find_if(
        _channels.begin(),
        _channels.end(),
        [channelID](const auto& channel) {
            return [channel->channelID isEqualToString:channelID];
        }
    );
    if (iterator == _channels.end()) {
        return;
    }

    if (gracefully) {
        (*iterator)->dsp.setTargetGain(1.0F);
        usleep(20'000);
    }
    [self fadeAllToNative];
    NSError* stopError = nil;
    if (![self stopIO:&stopError]) {
        [self restoreDesiredGains];
        return;
    }

    const auto index = static_cast<size_t>(std::distance(_channels.begin(), iterator));
    auto removedChannel = std::move(*iterator);
    removedChannel->alive.store(false, std::memory_order_relaxed);
    _channels.erase(iterator);

    if (_channels.empty()) {
        if (![self destroyAggregateDevice:nullptr]) {
            // The callback is already gone, so releasing the tap is safer than
            // resurrecting a half-destroyed aggregate and risking persistent
            // silence. Private aggregate devices are reclaimed by coreaudiod.
            AudioHardwareDestroyProcessTap(removedChannel->tapID);
            _aggregateDeviceID = kAudioObjectUnknown;
            [self resetOutput];
            self.running = NO;
            return;
        }
        AudioHardwareDestroyProcessTap(removedChannel->tapID);
        [self resetOutput];
        self.running = NO;
        return;
    }

    NSError* reconfigurationError = nil;
    if ([self setAggregateTapList:&reconfigurationError]
        && [self waitForCurrentGraph:&reconfigurationError]
        && [self startIO:&reconfigurationError]) {
        [self restoreDesiredGains];
        AudioHardwareDestroyProcessTap(removedChannel->tapID);
        self.running = YES;
        return;
    }

    removedChannel->alive.store(true, std::memory_order_relaxed);
    _channels.insert(_channels.begin() + index, std::move(removedChannel));
    [self setAggregateTapList:nullptr];
    [self waitForCurrentGraph:nullptr];
    self.running = [self startIO:nullptr];
    if (self.running) {
        [self restoreDesiredGains];
        return;
    }

    [self teardownGraphFailOpen];
}

- (void)stopImmediately {
    [self fadeAllToNative];
    if (![self stopIO:nullptr]) {
        [self restoreDesiredGains];
        self.running = _ioProcID != nullptr;
        return;
    }
    const auto aggregateDestroyed = [self destroyAggregateDevice:nullptr];
    for (auto& channel : _channels) {
        channel->alive.store(false, std::memory_order_relaxed);
        if (channel->tapID != kAudioObjectUnknown) {
            AudioHardwareDestroyProcessTap(channel->tapID);
            channel->tapID = kAudioObjectUnknown;
        }
    }
    _channels.clear();
    if (!aggregateDestroyed) {
        _aggregateDeviceID = kAudioObjectUnknown;
    }
    [self resetOutput];
    self.running = NO;
}

- (GraphChannelContext*)contextForChannelID:(NSString*)channelID {
    const auto iterator = std::find_if(
        _channels.begin(),
        _channels.end(),
        [channelID](const auto& channel) {
            return [channel->channelID isEqualToString:channelID];
        }
    );
    return iterator == _channels.end() ? nullptr : iterator->get();
}

- (BOOL)prepareOutput:(NSError* _Nullable* _Nullable)error {
    if (!readValue(
        kAudioObjectSystemObject,
        propertyAddress(kAudioHardwarePropertyDefaultOutputDevice),
        _outputDeviceID
    ) || _outputDeviceID == kAudioObjectUnknown) {
        if (error != nullptr) {
            *error = makeError(EngineError::defaultOutputUnavailable, @"找不到默认输出设备。");
        }
        return NO;
    }

    _outputDeviceUID = readString(
        _outputDeviceID,
        propertyAddress(kAudioDevicePropertyDeviceUID)
    );
    if (_outputDeviceUID.length == 0) {
        if (error != nullptr) {
            *error = makeError(EngineError::defaultOutputUIDUnavailable, @"无法读取默认输出设备标识。");
        }
        return NO;
    }

    UInt32 outputTransportType = 0;
    if (readValue(
        _outputDeviceID,
        propertyAddress(kAudioDevicePropertyTransportType),
        outputTransportType
    ) && outputTransportType == kAudioDeviceTransportTypeAggregate) {
        if (error != nullptr) {
            *error = makeError(
                EngineError::unsupportedOutputDevice,
                @"当前默认输出是聚合设备，暂不接管以保护原声。"
            );
        }
        return NO;
    }
    if (channelCount(_outputDeviceID, kAudioDevicePropertyScopeInput) > 0) {
        if (error != nullptr) {
            *error = makeError(
                EngineError::unsupportedOutputDevice,
                @"当前输出设备同时包含输入通道，暂不接管以避免误路由麦克风。"
            );
        }
        return NO;
    }

    if (!firstOutputStream(_outputDeviceID, _outputStreamIndex, _outputFormat)) {
        if (error != nullptr) {
            *error = makeError(EngineError::outputStreamUnavailable, @"默认设备没有可用的输出音频流。");
        }
        return NO;
    }
    if (!isSupportedFloatFormat(_outputFormat)) {
        if (error != nullptr) {
            *error = makeError(
                EngineError::unsupportedOutputFormat,
                @"当前输出设备不是可安全处理的 32 位浮点格式。"
            );
        }
        return NO;
    }
    return YES;
}

- (BOOL)createAggregateDevice:(NSError* _Nullable* _Nullable)error {
    NSMutableArray<NSDictionary*>* tapList = [NSMutableArray arrayWithCapacity:_channels.size()];
    for (const auto& channel : _channels) {
        [tapList addObject:@{
            @kAudioSubTapUIDKey: channel->tapUID,
            @kAudioSubTapDriftCompensationKey: @YES
        }];
    }

    NSString* aggregateUID = [
        NSString stringWithFormat:@"com.cyleft.NotchMixer.graph.%@",
        NSUUID.UUID.UUIDString
    ];
    NSDictionary* aggregateDescription = @{
        @kAudioAggregateDeviceNameKey: @"Voice Contro1 · Shared Audio Graph",
        @kAudioAggregateDeviceUIDKey: aggregateUID,
        @kAudioAggregateDeviceIsPrivateKey: @YES,
        @kAudioAggregateDeviceIsStackedKey: @NO,
        @kAudioAggregateDeviceMainSubDeviceKey: _outputDeviceUID,
        @kAudioAggregateDeviceSubDeviceListKey: @[
            @{
                @kAudioSubDeviceUIDKey: _outputDeviceUID
            }
        ],
        @kAudioAggregateDeviceTapListKey: tapList,
        @kAudioAggregateDeviceTapAutoStartKey: @YES
    };

    const auto status = AudioHardwareCreateAggregateDevice(
        (__bridge CFDictionaryRef)aggregateDescription,
        &_aggregateDeviceID
    );
    if (status != noErr || _aggregateDeviceID == kAudioObjectUnknown) {
        _aggregateDeviceID = kAudioObjectUnknown;
        if (error != nullptr) {
            *error = makeError(
                EngineError::createAggregateFailed,
                @"无法创建共享聚合音频设备。",
                status
            );
        }
        return NO;
    }
    return [self waitForCurrentGraph:error];
}

- (BOOL)setAggregateTapList:(NSError* _Nullable* _Nullable)error {
    if (_aggregateDeviceID == kAudioObjectUnknown) {
        return NO;
    }
    NSMutableArray<NSString*>* tapUIDs = [NSMutableArray arrayWithCapacity:_channels.size()];
    for (const auto& channel : _channels) {
        [tapUIDs addObject:channel->tapUID];
    }
    CFArrayRef tapList = (__bridge CFArrayRef)tapUIDs;
    auto address = propertyAddress(kAudioAggregateDevicePropertyTapList);
    const auto size = UInt32(sizeof(tapList));
    const auto status = AudioObjectSetPropertyData(
        _aggregateDeviceID,
        &address,
        0,
        nullptr,
        size,
        &tapList
    );
    if (status != noErr) {
        if (error != nullptr) {
            *error = makeError(
                EngineError::updateTapListFailed,
                @"无法更新共享音频图中的应用列表。",
                status
            );
        }
        return NO;
    }
    return YES;
}

- (BOOL)waitForCurrentGraph:(NSError* _Nullable* _Nullable)error {
    const auto expectedChannels = _outputFormat.mChannelsPerFrame
        * static_cast<UInt32>(_channels.size());
    const auto ready = waitForGraphDevice(
        _aggregateDeviceID,
        static_cast<UInt32>(_channels.size()),
        expectedChannels,
        _outputFormat.mChannelsPerFrame
    );
    if (!ready && error != nullptr) {
        *error = makeError(
            EngineError::aggregateNotReady,
            @"共享聚合音频设备未在限时内就绪。"
        );
    }
    if (!ready) {
        return NO;
    }

    CFArrayRef rawTapList = nullptr;
    UInt32 tapListSize = sizeof(rawTapList);
    auto tapListAddress = propertyAddress(kAudioAggregateDevicePropertyTapList);
    const auto tapListStatus = AudioObjectGetPropertyData(
        _aggregateDeviceID,
        &tapListAddress,
        0,
        nullptr,
        &tapListSize,
        &rawTapList
    );
    NSArray* actualTapList = rawTapList == nullptr
        ? nil
        : CFBridgingRelease(rawTapList);
    NSMutableArray<NSString*>* expectedTapList = [
        NSMutableArray arrayWithCapacity:_channels.size()
    ];
    for (const auto& channel : _channels) {
        [expectedTapList addObject:channel->tapUID];
    }
    const auto orderMatches = tapListStatus == noErr
        && [actualTapList isEqualToArray:expectedTapList];
    if (!orderMatches && error != nullptr) {
        *error = makeError(
            EngineError::tapOrderMismatch,
            @"共享音频图中的 Tap 顺序与应用线路不一致，已放弃接管。",
            tapListStatus
        );
    }
    return orderMatches;
}

- (BOOL)startIO:(NSError* _Nullable* _Nullable)error {
    if (_channels.empty()
        || _aggregateDeviceID == kAudioObjectUnknown
        || _ioProcID != nullptr) {
        return NO;
    }

    _runtime = std::make_unique<GraphRuntime>();
    _runtime->channels.reserve(_channels.size());
    for (const auto& channel : _channels) {
        _runtime->channels.push_back(channel.get());
    }

    auto status = AudioDeviceCreateIOProcID(
        _aggregateDeviceID,
        graphIOProc,
        _runtime.get(),
        &_ioProcID
    );
    if (status != noErr || _ioProcID == nullptr) {
        _ioProcID = nullptr;
        _runtime.reset();
        if (error != nullptr) {
            *error = makeError(
                EngineError::createIOProcFailed,
                @"无法建立共享实时音频处理回调。",
                status
            );
        }
        return NO;
    }

    status = AudioDeviceStart(_aggregateDeviceID, _ioProcID);
    if (status != noErr) {
        AudioDeviceDestroyIOProcID(_aggregateDeviceID, _ioProcID);
        _ioProcID = nullptr;
        _runtime.reset();
        if (error != nullptr) {
            *error = makeError(
                EngineError::startDeviceFailed,
                @"无法启动共享应用音频通道。",
                status
            );
        }
        return NO;
    }
    return YES;
}

- (BOOL)stopIO:(NSError* _Nullable* _Nullable)error {
    if (_aggregateDeviceID != kAudioObjectUnknown && _ioProcID != nullptr) {
        const auto stopStatus = AudioDeviceStop(_aggregateDeviceID, _ioProcID);
        if (stopStatus != noErr
            && stopStatus != kAudioHardwareNotRunningError) {
            if (error != nullptr) {
                *error = makeError(
                    EngineError::stopDeviceFailed,
                    @"无法安全停止共享实时音频回调。",
                    stopStatus
                );
            }
            return NO;
        }
        const auto destroyStatus = AudioDeviceDestroyIOProcID(
            _aggregateDeviceID,
            _ioProcID
        );
        if (destroyStatus != noErr) {
            if (error != nullptr) {
                *error = makeError(
                    EngineError::destroyIOProcFailed,
                    @"无法安全销毁共享实时音频回调。",
                    destroyStatus
                );
            }
            return NO;
        }
    }
    _ioProcID = nullptr;
    _runtime.reset();
    return YES;
}

- (BOOL)reconfigureIO:(NSError* _Nullable* _Nullable)error {
    [self fadeAllToNative];
    if (![self stopIO:error]) {
        [self restoreDesiredGains];
        return NO;
    }
    const auto configured = [self setAggregateTapList:error]
        && [self waitForCurrentGraph:error]
        && [self startIO:error];
    if (configured) {
        [self restoreDesiredGains];
    }
    return configured;
}

- (BOOL)destroyAggregateDevice:(NSError* _Nullable* _Nullable)error {
    if (![self stopIO:error]) {
        return NO;
    }
    if (_aggregateDeviceID != kAudioObjectUnknown) {
        const auto status = AudioHardwareDestroyAggregateDevice(
            _aggregateDeviceID
        );
        if (status != noErr) {
            if (error != nullptr) {
                *error = makeError(
                    EngineError::destroyAggregateFailed,
                    @"无法销毁共享聚合音频设备。",
                    status
                );
            }
            return NO;
        }
        _aggregateDeviceID = kAudioObjectUnknown;
    }
    return YES;
}

- (void)fadeAllToNative {
    if (!self.running || _ioProcID == nullptr) {
        return;
    }
    for (const auto& channel : _channels) {
        channel->dsp.setTargetGain(1.0F);
    }
    usleep(20'000);
}

- (void)restoreDesiredGains {
    for (const auto& channel : _channels) {
        channel->dsp.setTargetGain(channel->desiredGain);
    }
}

- (void)teardownGraphFailOpen {
    if (![self stopIO:nullptr]) {
        [self restoreDesiredGains];
        return;
    }
    const auto aggregateDestroyed = [self destroyAggregateDevice:nullptr];
    for (auto& channel : _channels) {
        channel->alive.store(false, std::memory_order_relaxed);
        if (channel->tapID != kAudioObjectUnknown) {
            AudioHardwareDestroyProcessTap(channel->tapID);
            channel->tapID = kAudioObjectUnknown;
        }
    }
    _channels.clear();
    if (!aggregateDestroyed) {
        _aggregateDeviceID = kAudioObjectUnknown;
    }
    [self resetOutput];
    self.running = NO;
}

- (void)resetOutput {
    _outputDeviceID = kAudioObjectUnknown;
    _outputDeviceUID = nil;
    _outputStreamIndex = 0;
    _outputFormat = {};
}

@end

@interface NMAudioChannelEngine () {
    AudioObjectID _tapID;
    AudioObjectID _aggregateDeviceID;
    AudioDeviceIOProcID _ioProcID;
    dispatch_queue_t _ioQueue;
    std::unique_ptr<ChannelContext> _context;
}

@property(nonatomic, copy, readwrite) NSString* channelID;
@property(nonatomic, readwrite, getter=isRunning) BOOL running;

@end

@implementation NMAudioChannelEngine

- (instancetype)init {
    self = [super init];
    if (self == nil) {
        return nil;
    }
    _channelID = @"";
    _volume = 1.0F;
    _muted = NO;
    _tapID = kAudioObjectUnknown;
    _aggregateDeviceID = kAudioObjectUnknown;
    _ioProcID = nullptr;
    _ioQueue = nil;
    return self;
}

- (void)dealloc {
    [self stopImmediately];
}

- (void)setVolume:(float)volume {
    _volume = std::clamp(std::isfinite(volume) ? volume : 1.0F, 0.0F, 1.0F);
    [self updateTargetGain];
}

- (void)setMuted:(BOOL)muted {
    _muted = muted;
    [self updateTargetGain];
}

- (void)updateTargetGain {
    if (_context != nullptr) {
        _context->dsp.setTargetGain(self.muted ? 0.0F : self.volume);
    }
}

- (BOOL)startWithChannelID:(NSString*)channelID
          processObjectIDs:(NSArray<NSNumber*>*)processObjectIDs
                    volume:(float)volume
                     muted:(BOOL)muted
                     error:(NSError* _Nullable* _Nullable)error {
    [self stopImmediately];
    self.channelID = channelID;
    self.volume = volume;
    self.muted = muted;

    if (processObjectIDs.count == 0) {
        if (error != nullptr) {
            *error = makeError(EngineError::invalidProcessList, @"没有可接管的音频进程。");
        }
        return NO;
    }

    AudioObjectID outputDeviceID = kAudioObjectUnknown;
    if (!readValue(
        kAudioObjectSystemObject,
        propertyAddress(kAudioHardwarePropertyDefaultOutputDevice),
        outputDeviceID
    ) || outputDeviceID == kAudioObjectUnknown) {
        if (error != nullptr) {
            *error = makeError(EngineError::defaultOutputUnavailable, @"找不到默认输出设备。");
        }
        return NO;
    }

    NSString* outputDeviceUID = readString(
        outputDeviceID,
        propertyAddress(kAudioDevicePropertyDeviceUID)
    );
    if (outputDeviceUID.length == 0) {
        if (error != nullptr) {
            *error = makeError(EngineError::defaultOutputUIDUnavailable, @"无法读取默认输出设备标识。");
        }
        return NO;
    }

    UInt32 outputTransportType = 0;
    if (readValue(
        outputDeviceID,
        propertyAddress(kAudioDevicePropertyTransportType),
        outputTransportType
    ) && outputTransportType == kAudioDeviceTransportTypeAggregate) {
        if (error != nullptr) {
            *error = makeError(
                EngineError::unsupportedOutputDevice,
                @"当前默认输出是聚合设备，Alpha 为保护原声暂不接管。"
            );
        }
        return NO;
    }
    if (channelCount(outputDeviceID, kAudioDevicePropertyScopeInput) > 0) {
        if (error != nullptr) {
            *error = makeError(
                EngineError::unsupportedOutputDevice,
                @"当前输出设备同时包含输入通道，Alpha 为避免误路由麦克风而保持原声。"
            );
        }
        return NO;
    }

    NSInteger outputStreamIndex = 0;
    AudioStreamBasicDescription outputFormat{};
    if (!firstOutputStream(outputDeviceID, outputStreamIndex, outputFormat)) {
        if (error != nullptr) {
            *error = makeError(EngineError::outputStreamUnavailable, @"默认设备没有可用的输出音频流。");
        }
        return NO;
    }
    if (!isSupportedFloatFormat(outputFormat)) {
        if (error != nullptr) {
            *error = makeError(EngineError::unsupportedOutputFormat, @"当前输出设备不是可安全处理的 32 位浮点格式。");
        }
        return NO;
    }

    CATapDescription* tapDescription = [[CATapDescription alloc]
        initWithProcesses:processObjectIDs
        andDeviceUID:outputDeviceUID
        withStream:outputStreamIndex];
    tapDescription.UUID = NSUUID.UUID;
    tapDescription.name = [NSString stringWithFormat:@"Voice Contro1 · %@", channelID];
    tapDescription.privateTap = YES;
    tapDescription.muteBehavior = CATapMutedWhenTapped;

    OSStatus status = AudioHardwareCreateProcessTap(tapDescription, &_tapID);
    if (status != noErr || _tapID == kAudioObjectUnknown) {
        _tapID = kAudioObjectUnknown;
        if (error != nullptr) {
            *error = makeError(EngineError::createTapFailed, @"无法创建应用音频 Tap。", status);
        }
        return NO;
    }

    NSString* tapUID = tapDescription.UUID.UUIDString;
    if (tapUID.length == 0) {
        if (error != nullptr) {
            *error = makeError(EngineError::tapUIDUnavailable, @"无法读取音频 Tap 标识。");
        }
        [self stopImmediately];
        return NO;
    }

    AudioStreamBasicDescription tapFormat{};
    if (!readValue(_tapID, propertyAddress(kAudioTapPropertyFormat), tapFormat)) {
        if (error != nullptr) {
            *error = makeError(EngineError::tapFormatUnavailable, @"无法读取音频 Tap 格式。");
        }
        [self stopImmediately];
        return NO;
    }
    if (!isSupportedFloatFormat(tapFormat) || !formatsMatch(tapFormat, outputFormat)) {
        if (error != nullptr) {
            *error = makeError(EngineError::formatMismatch, @"Tap 与输出设备格式不匹配，已放弃接管以保护原声。");
        }
        [self stopImmediately];
        return NO;
    }

    NSString* aggregateUID = [NSString stringWithFormat:@"com.cyleft.NotchMixer.aggregate.%@", NSUUID.UUID.UUIDString];
    NSDictionary* aggregateDescription = @{
        @kAudioAggregateDeviceNameKey: [NSString stringWithFormat:@"Voice Contro1 · %@", channelID],
        @kAudioAggregateDeviceUIDKey: aggregateUID,
        @kAudioAggregateDeviceIsPrivateKey: @YES,
        @kAudioAggregateDeviceIsStackedKey: @NO,
        @kAudioAggregateDeviceMainSubDeviceKey: outputDeviceUID,
        @kAudioAggregateDeviceSubDeviceListKey: @[
            @{
                @kAudioSubDeviceUIDKey: outputDeviceUID
            }
        ],
        @kAudioAggregateDeviceTapListKey: @[
            @{
                @kAudioSubTapUIDKey: tapUID,
                @kAudioSubTapDriftCompensationKey: @YES
            }
        ],
        @kAudioAggregateDeviceTapAutoStartKey: @YES
    };

    status = AudioHardwareCreateAggregateDevice(
        (__bridge CFDictionaryRef)aggregateDescription,
        &_aggregateDeviceID
    );
    if (status != noErr || _aggregateDeviceID == kAudioObjectUnknown) {
        _aggregateDeviceID = kAudioObjectUnknown;
        if (error != nullptr) {
            *error = makeError(EngineError::createAggregateFailed, @"无法创建私有聚合音频设备。", status);
        }
        [self stopImmediately];
        return NO;
    }

    if (!waitForAggregateDevice(
        _aggregateDeviceID,
        tapFormat.mChannelsPerFrame,
        outputFormat.mChannelsPerFrame
    )) {
        if (error != nullptr) {
            *error = makeError(
                EngineError::aggregateNotReady,
                @"私有聚合音频设备未在限时内就绪。"
            );
        }
        [self stopImmediately];
        return NO;
    }

    const auto initialGain = muted ? 0.0F : std::clamp(volume, 0.0F, 1.0F);
    _context = std::make_unique<ChannelContext>(tapFormat.mSampleRate, initialGain);
    NSString* queueLabel = [NSString stringWithFormat:@"com.cyleft.NotchMixer.audio-io.%@", NSUUID.UUID.UUIDString];
    auto queueAttributes = dispatch_queue_attr_make_with_qos_class(
        DISPATCH_QUEUE_SERIAL,
        QOS_CLASS_USER_INTERACTIVE,
        0
    );
    _ioQueue = dispatch_queue_create(queueLabel.UTF8String, queueAttributes);
    ChannelContext* context = _context.get();
    status = AudioDeviceCreateIOProcIDWithBlock(
        &_ioProcID,
        _aggregateDeviceID,
        _ioQueue,
        ^(
            const AudioTimeStamp* now,
            const AudioBufferList* input,
            const AudioTimeStamp*,
            AudioBufferList* output,
            const AudioTimeStamp*
        ) {
            processAudio(now, input, output, context);
        }
    );
    if (status != noErr || _ioProcID == nullptr) {
        _ioProcID = nullptr;
        if (error != nullptr) {
            *error = makeError(EngineError::createIOProcFailed, @"无法建立实时音频处理回调。", status);
        }
        [self stopImmediately];
        return NO;
    }

    status = AudioDeviceStart(_aggregateDeviceID, _ioProcID);
    if (status != noErr) {
        if (error != nullptr) {
            *error = makeError(EngineError::startDeviceFailed, @"无法启动应用音频通道。", status);
        }
        [self stopImmediately];
        return NO;
    }

    self.running = YES;
    return YES;
}

- (void)stopGracefully {
    if (_context != nullptr && self.running) {
        _context->dsp.setTargetGain(1.0F);
        usleep(20'000);
    }
    [self stopImmediately];
}

- (void)stopImmediately {
    self.running = NO;
    if (_context != nullptr) {
        _context->alive.store(false, std::memory_order_relaxed);
    }
    if (_aggregateDeviceID != kAudioObjectUnknown && _ioProcID != nullptr) {
        AudioDeviceStop(_aggregateDeviceID, _ioProcID);
        AudioDeviceDestroyIOProcID(_aggregateDeviceID, _ioProcID);
    }
    _ioProcID = nullptr;
    _ioQueue = nil;
    _context.reset();

    if (_aggregateDeviceID != kAudioObjectUnknown) {
        AudioHardwareDestroyAggregateDevice(_aggregateDeviceID);
        _aggregateDeviceID = kAudioObjectUnknown;
    }
    if (_tapID != kAudioObjectUnknown) {
        AudioHardwareDestroyProcessTap(_tapID);
        _tapID = kAudioObjectUnknown;
    }
}

- (NMAudioChannelMetrics*)metrics {
    NMAudioChannelMetrics* result = [[NMAudioChannelMetrics alloc] init];
    if (_context == nullptr) {
        return result;
    }
    const auto snapshot = _context->dsp.metrics();
    result.callbackCount = snapshot.callbackCount;
    result.lastCallbackHostTime = snapshot.lastCallbackHostTime;
    result.invalidSampleCount = snapshot.invalidSampleCount;
    result.meterUpdateCount = snapshot.meterUpdateCount;
    result.inputPeak = snapshot.inputPeak;
    result.outputPeak = snapshot.outputPeak;
    result.inputRMS = snapshot.inputRMS;
    result.outputRMS = snapshot.outputRMS;
    result.meterInputPeak = snapshot.meterInputPeak;
    result.meterOutputPeak = snapshot.meterOutputPeak;
    result.meterInputRMS = snapshot.meterInputRMS;
    result.meterOutputRMS = snapshot.meterOutputRMS;
    return result;
}

@end
