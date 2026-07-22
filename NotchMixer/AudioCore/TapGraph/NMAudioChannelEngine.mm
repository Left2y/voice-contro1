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
    startDeviceFailed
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
    return format.mBitsPerChannel == 32 && format.mBytesPerFrame > 0;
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

} // namespace

@interface NMAudioChannelMetrics ()

@property(nonatomic, readwrite) uint64_t callbackCount;
@property(nonatomic, readwrite) uint64_t lastCallbackHostTime;
@property(nonatomic, readwrite) uint64_t invalidSampleCount;
@property(nonatomic, readwrite) float inputPeak;
@property(nonatomic, readwrite) float outputPeak;

@end

@implementation NMAudioChannelMetrics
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
    tapDescription.name = [NSString stringWithFormat:@"Notch Mixer · %@", channelID];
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
        @kAudioAggregateDeviceNameKey: [NSString stringWithFormat:@"Notch Mixer · %@", channelID],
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
    result.inputPeak = snapshot.inputPeak;
    result.outputPeak = snapshot.outputPeak;
    return result;
}

@end
