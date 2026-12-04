#import "NMAudioChannelEngine.h"

#import "MixerDSP.hpp"

#import <CoreAudio/AudioHardwareTapping.h>
#import <CoreAudio/CATapDescription.h>
#import <CoreAudio/CoreAudio.h>
#import <algorithm>
#import <atomic>
#import <cmath>
#import <cstring>
#import <memory>
#import <os/lock.h>
#import <time.h>
#import <unistd.h>
#import <vector>

#if defined(__x86_64__)
#import <immintrin.h>
#endif

namespace {

constexpr AudioObjectPropertyAddress propertyAddress(
    AudioObjectPropertySelector selector,
    AudioObjectPropertyScope scope = kAudioObjectPropertyScopeGlobal,
    AudioObjectPropertyElement element = kAudioObjectPropertyElementMain
) noexcept { return {selector, scope, element}; }

NSString* const errorDomain = @"com.cyleft.NotchMixer.AudioChannel";

enum class EngineError : NSInteger {
    invalidProcessList = 1, defaultOutputUnavailable, defaultOutputUIDUnavailable,
    unsupportedOutputDevice, outputStreamUnavailable, unsupportedOutputFormat,
    createTapFailed, tapUIDUnavailable, tapFormatUnavailable, formatMismatch,
    createAggregateFailed, aggregateNotReady, createIOProcFailed, startDeviceFailed,
    duplicateChannel, updateTapListFailed, tapOrderMismatch, stopDeviceFailed,
    destroyIOProcFailed, destroyAggregateFailed, rollbackFailed
};

struct ScopedFlushDenormals final {
#if defined(__aarch64__)
    std::uint64_t previousFPCR = 0;
    ScopedFlushDenormals() noexcept {
        std::uint64_t cur = 0; __asm__ __volatile__("mrs %0, fpcr" : "=r"(cur)); previousFPCR = cur;
        if (const auto upd = cur | (1ULL << 24); upd != cur) { __asm__ __volatile__("msr fpcr, %0" : : "r"(upd)); }
    }
    ~ScopedFlushDenormals() noexcept { if ((previousFPCR & (1ULL << 24)) == 0) { __asm__ __volatile__("msr fpcr, %0" : : "r"(previousFPCR)); } }
#elif defined(__x86_64__)
    unsigned int previousMXCSR = 0;
    ScopedFlushDenormals() noexcept { previousMXCSR = _mm_getcsr(); _mm_setcsr(previousMXCSR | _MM_FLUSH_ZERO_MASK | _MM_DENORMALS_ZERO_MASK); }
    ~ScopedFlushDenormals() noexcept { _mm_setcsr(previousMXCSR); }
#endif
};

float sanitizeVolume(float volume) noexcept { return std::isfinite(volume) ? std::clamp(volume, 0.0F, 1.0F) : 1.0F; }
bool isMissingHardwareObject(OSStatus status) noexcept { return status == kAudioHardwareBadObjectError || status == kAudioHardwareBadDeviceError; }

NSError* makeError(EngineError code, NSString* description, OSStatus status = noErr) {
    NSMutableDictionary* info = [@{NSLocalizedDescriptionKey: description} mutableCopy];
    if (status != noErr) {
        const UInt32 v = static_cast<UInt32>(status);
        char cc[5] = {static_cast<char>((v >> 24) & 0xFF), static_cast<char>((v >> 16) & 0xFF), static_cast<char>((v >> 8) & 0xFF), static_cast<char>(v & 0xFF), '\0'};
        const bool printable = std::all_of(cc, cc + 4, [](char c) { return c >= 32 && c <= 126; });
        info[NSLocalizedFailureReasonErrorKey] = [NSString stringWithFormat:@"Core Audio: %@", printable ? [NSString stringWithFormat:@"'%s'", cc] : [NSString stringWithFormat:@"%d", static_cast<int>(status)]];
    }
    return [NSError errorWithDomain:errorDomain code:static_cast<NSInteger>(code) userInfo:info];
}

template<typename T>
bool readValue(AudioObjectID objectID, AudioObjectPropertyAddress address, T& value) noexcept {
    UInt32 size = sizeof(T);
    return AudioObjectGetPropertyData(objectID, &address, 0, nullptr, &size, &value) == noErr;
}

NSString* readString(AudioObjectID objectID, AudioObjectPropertyAddress address) {
    CFStringRef value = nullptr; UInt32 size = sizeof(value);
    if (AudioObjectGetPropertyData(objectID, &address, 0, nullptr, &size, &value) != noErr || value == nullptr) { return nil; }
    return CFBridgingRelease(value);
}

bool isSupportedFloatFormat(const AudioStreamBasicDescription& f) noexcept {
    const auto req = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked;
    if (f.mFormatID != kAudioFormatLinearPCM || f.mChannelsPerFrame == 0 || (f.mFormatFlags & req) != req ||
        (f.mFormatFlags & (kAudioFormatFlagIsNonInterleaved | kAudioFormatFlagIsBigEndian)) != 0) { return false; }
    const auto bpf = f.mChannelsPerFrame * sizeof(float);
    return f.mBitsPerChannel == 32 && f.mFramesPerPacket == 1 && f.mBytesPerFrame == bpf && f.mBytesPerPacket == bpf;
}

bool formatsMatch(const AudioStreamBasicDescription& a, const AudioStreamBasicDescription& b) noexcept {
    return std::abs(a.mSampleRate - b.mSampleRate) < 0.5 && a.mFormatID == b.mFormatID && a.mFormatFlags == b.mFormatFlags
        && a.mBytesPerPacket == b.mBytesPerPacket && a.mFramesPerPacket == b.mFramesPerPacket
        && a.mBytesPerFrame == b.mBytesPerFrame && a.mChannelsPerFrame == b.mChannelsPerFrame && a.mBitsPerChannel == b.mBitsPerChannel;
}

UInt32 channelCount(AudioObjectID deviceID, AudioObjectPropertyScope scope) {
    auto addr = propertyAddress(kAudioDevicePropertyStreamConfiguration, scope);
    UInt32 size = 0;
    if (AudioObjectGetPropertyDataSize(deviceID, &addr, 0, nullptr, &size) != noErr || size < offsetof(AudioBufferList, mBuffers)) { return 0; }
    auto storage = std::make_unique<std::byte[]>(size);
    auto* list = reinterpret_cast<AudioBufferList*>(storage.get());
    if (AudioObjectGetPropertyData(deviceID, &addr, 0, nullptr, &size, list) != noErr) { return 0; }
    UInt32 total = 0; for (UInt32 i = 0; i < list->mNumberBuffers; ++i) { total += list->mBuffers[i].mNumberChannels; }
    return total;
}

UInt32 streamCount(AudioObjectID deviceID, AudioObjectPropertyScope scope) {
    auto addr = propertyAddress(kAudioDevicePropertyStreams, scope); UInt32 size = 0;
    return AudioObjectGetPropertyDataSize(deviceID, &addr, 0, nullptr, &size) == noErr ? (size / sizeof(AudioObjectID)) : 0;
}

bool waitForGraphDevice(AudioObjectID deviceID, UInt32 expInStreams, UInt32 expInCh, UInt32 expOutCh) {
    constexpr std::uint64_t timeoutNs = 3'000'000'000ULL;
    const auto startNs = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    for (useconds_t delayUs = 1'000;; delayUs = std::min<useconds_t>(delayUs * 2, 10'000)) {
        UInt32 alive = 0;
        if (readValue(deviceID, propertyAddress(kAudioDevicePropertyDeviceIsAlive), alive) && alive != 0
            && streamCount(deviceID, kAudioDevicePropertyScopeInput) == expInStreams
            && channelCount(deviceID, kAudioDevicePropertyScopeInput) >= expInCh
            && channelCount(deviceID, kAudioDevicePropertyScopeOutput) >= expOutCh) { return true; }
        if (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - startNs >= timeoutNs) { return false; }
        usleep(delayUs);
    }
}

bool firstOutputStream(AudioObjectID deviceID, NSInteger& streamIndex, AudioStreamBasicDescription& format) {
    auto addr = propertyAddress(kAudioDevicePropertyStreams, kAudioDevicePropertyScopeOutput);
    UInt32 size = 0;
    if (AudioObjectGetPropertyDataSize(deviceID, &addr, 0, nullptr, &size) != noErr || size != sizeof(AudioObjectID)) { return false; }
    AudioObjectID streamID = kAudioObjectUnknown;
    if (AudioObjectGetPropertyData(deviceID, &addr, 0, nullptr, &size, &streamID) != noErr) { return false; }
    AudioStreamBasicDescription candidate{};
    if (!readValue(streamID, propertyAddress(kAudioStreamPropertyVirtualFormat), candidate)) { return false; }
    streamIndex = 0; format = candidate; return true;
}

struct GraphChannelContext final {
    __strong NSString* channelID;
    AudioObjectID tapID;
    __strong NSString* tapUID;
    notchmixer::MixerDSP dsp;
    float desiredGain;
    std::atomic<bool> alive{true};

    GraphChannelContext(NSString* channelID, AudioObjectID tapID, NSString* tapUID, double sampleRate, float initialGain) noexcept
        : channelID([channelID copy]), tapID(tapID), tapUID([tapUID copy]), dsp(sampleRate, 1.0F), desiredGain(initialGain) {}
};

struct GraphRuntime final { std::vector<GraphChannelContext*> channels; };

OSStatus graphIOProc(AudioObjectID, const AudioTimeStamp* now, const AudioBufferList* input, const AudioTimeStamp*, AudioBufferList* output, const AudioTimeStamp*, void* clientData) noexcept {
    auto* runtime = static_cast<GraphRuntime*>(clientData);
    if (runtime == nullptr || output == nullptr || output->mNumberBuffers != 1) { return noErr; }
    auto& outBuf = output->mBuffers[0];
    if (outBuf.mData == nullptr || outBuf.mDataByteSize == 0) { return noErr; }
    std::memset(outBuf.mData, 0, outBuf.mDataByteSize);
    if (input == nullptr || input->mNumberBuffers == 0) { return noErr; }

    ScopedFlushDenormals denormalsGuard;
    const UInt32 frameCount = outBuf.mDataByteSize / static_cast<UInt32>(std::max(outBuf.mNumberChannels, UInt32(1)) * sizeof(float));
    const auto hostTime = (now != nullptr && (now->mFlags & kAudioTimeStampHostTimeValid) != 0) ? now->mHostTime : 0;
    const auto activeCount = std::min<size_t>(input->mNumberBuffers, runtime->channels.size());
    for (size_t i = 0; i < activeCount; ++i) {
        if (auto* ch = runtime->channels[i]; ch != nullptr && ch->alive.load(std::memory_order_relaxed)) {
            ch->dsp.mix(input->mBuffers[i], outBuf, frameCount, hostTime);
        }
    }
    notchmixer::applySafetyLimiter(outBuf);
    return noErr;
}

std::unique_ptr<GraphChannelContext> createGraphChannel(
    NSString* channelID, NSArray<NSNumber*>* pids, NSString* outUID, NSInteger outStreamIdx,
    const AudioStreamBasicDescription& outFormat, float volume, bool muted, NSError** error
) {
    CATapDescription* desc = [[CATapDescription alloc] initWithProcesses:pids andDeviceUID:outUID withStream:outStreamIdx];
    desc.UUID = NSUUID.UUID; desc.name = [NSString stringWithFormat:@"Voice Contro1 · %@", channelID];
    desc.privateTap = YES; desc.muteBehavior = CATapMutedWhenTapped;

    AudioObjectID tapID = kAudioObjectUnknown;
    if (const auto st = AudioHardwareCreateProcessTap(desc, &tapID); st != noErr || tapID == kAudioObjectUnknown) {
        if (error) { *error = makeError(EngineError::createTapFailed, @"无法创建应用音频 Tap。", st); }
        return nullptr;
    }
    NSString* tapUID = readString(tapID, propertyAddress(kAudioTapPropertyUID));
    if (tapUID.length == 0) {
        if (error) { *error = makeError(EngineError::tapUIDUnavailable, @"无法读取音频 Tap 标识。"); }
        AudioHardwareDestroyProcessTap(tapID); return nullptr;
    }
    AudioStreamBasicDescription tapFmt{};
    if (!readValue(tapID, propertyAddress(kAudioTapPropertyFormat), tapFmt)) {
        if (error) { *error = makeError(EngineError::tapFormatUnavailable, @"无法读取音频 Tap 格式。"); }
        AudioHardwareDestroyProcessTap(tapID); return nullptr;
    }
    if (!isSupportedFloatFormat(tapFmt) || !formatsMatch(tapFmt, outFormat)) {
        if (error) { *error = makeError(EngineError::formatMismatch, @"Tap 与输出设备格式不匹配，已放弃接管以保护原声。"); }
        AudioHardwareDestroyProcessTap(tapID); return nullptr;
    }
    return std::make_unique<GraphChannelContext>(channelID, tapID, tapUID, tapFmt.mSampleRate, muted ? 0.0F : sanitizeVolume(volume));
}

NMAudioChannelMetricsSnapshot snapshotFromDSP(const notchmixer::MixerDSPMetrics& m) noexcept {
    return NMAudioChannelMetricsSnapshot{
        m.callbackCount, m.lastCallbackHostTime, m.invalidSampleCount, m.validFrameCount,
        m.emptyBufferCount, m.lastValidHostTime, m.meterUpdateCount, m.inputPeak,
        m.outputPeak, m.inputRMS, m.outputRMS, m.meterInputPeak, m.meterOutputPeak,
        m.meterInputRMS, m.meterOutputRMS
    };
}

} // namespace

@interface NMAudioChannelMetrics ()
@property(nonatomic, readwrite) uint64_t callbackCount, lastCallbackHostTime, invalidSampleCount, validFrameCount, emptyBufferCount, lastValidHostTime, meterUpdateCount;
@property(nonatomic, readwrite) float inputPeak, outputPeak, inputRMS, outputRMS, meterInputPeak, meterOutputPeak, meterInputRMS, meterOutputRMS;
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
    os_unfair_lock _controlLock;
    std::vector<GraphChannelContext*> _liveLookupChannels;
    std::atomic<bool> _runningFlag;
}
@end

@implementation NMAudioGraphEngine

- (instancetype)init {
    if ((self = [super init]) == nil) { return nil; }
    _outputDeviceID = kAudioObjectUnknown; _outputStreamIndex = 0; _outputFormat = {};
    _aggregateDeviceID = kAudioObjectUnknown; _ioProcID = nullptr; _controlLock = OS_UNFAIR_LOCK_INIT;
    _runningFlag.store(false, std::memory_order_relaxed);
    return self;
}

- (void)dealloc { [self stopImmediately]; }
- (BOOL)isRunning { return _runningFlag.load(std::memory_order_acquire); }

- (void)syncLiveLookup {
    os_unfair_lock_lock(&_controlLock);
    _liveLookupChannels.clear();
    _liveLookupChannels.reserve(_channels.size());
    for (const auto& ch : _channels) { if (ch != nullptr && ch->alive.load(std::memory_order_relaxed)) { _liveLookupChannels.push_back(ch.get()); } }
    os_unfair_lock_unlock(&_controlLock);
}

- (void)clearLiveLookup { os_unfair_lock_lock(&_controlLock); _liveLookupChannels.clear(); os_unfair_lock_unlock(&_controlLock); }

- (BOOL)addChannelWithID:(NSString*)channelID processObjectIDs:(NSArray<NSNumber*>*)processObjectIDs volume:(float)volume muted:(BOOL)muted error:(NSError* _Nullable* _Nullable)error {
    if (processObjectIDs.count == 0) { if (error) { *error = makeError(EngineError::invalidProcessList, @"没有可接管的音频进程。"); }; return NO; }
    if ([self contextForChannelID:channelID] != nullptr) { if (error) { *error = makeError(EngineError::duplicateChannel, @"该应用音频通道已经存在。"); }; return NO; }
    if (_outputDeviceID == kAudioObjectUnknown && ![self prepareOutput:error]) { return NO; }

    auto ch = createGraphChannel(channelID, processObjectIDs, _outputDeviceUID, _outputStreamIndex, _outputFormat, volume, muted, error);
    if (!ch) { return NO; }
    _channels.push_back(std::move(ch));

    if (_aggregateDeviceID == kAudioObjectUnknown) {
        if (![self createAggregateDevice:error] || ![self startIO:error]) { [self teardownGraphWithFade:NO]; return NO; }
        [self syncLiveLookup]; [self restoreDesiredGains];
    } else if (![self reconfigureIO:error]) {
        auto failed = std::move(_channels.back()); _channels.pop_back(); [self syncLiveLookup];
        if (_ioProcID != nullptr) { AudioHardwareDestroyProcessTap(failed->tapID); [self restoreDesiredGains]; return NO; }
        NSError* rbErr = nil;
        if ([self setAggregateTapList:&rbErr] && [self waitForCurrentGraph:&rbErr] && [self startIO:&rbErr]) {
            [self syncLiveLookup]; [self restoreDesiredGains]; AudioHardwareDestroyProcessTap(failed->tapID);
            _runningFlag.store(true, std::memory_order_release); return NO;
        }
        _channels.push_back(std::move(failed)); [self teardownGraphWithFade:NO];
        if (error) { *error = makeError(EngineError::rollbackFailed, @"共享音频图回滚失败，已停止全部接管并恢复系统原声。"); }
        return NO;
    } else { [self syncLiveLookup]; }

    _runningFlag.store(true, std::memory_order_release);
    return YES;
}

- (BOOL)setControlWithVolume:(float)volume muted:(BOOL)muted forChannelID:(NSString*)channelID {
    const auto gain = muted ? 0.0F : sanitizeVolume(volume);
    os_unfair_lock_lock(&_controlLock);
    for (auto* ch : _liveLookupChannels) {
        if ([ch->channelID isEqualToString:channelID]) {
            ch->desiredGain = gain; ch->dsp.setTargetGain(gain);
            os_unfair_lock_unlock(&_controlLock); return YES;
        }
    }
    os_unfair_lock_unlock(&_controlLock);
    return NO;
}

- (void)setVolume:(float)volume muted:(BOOL)muted forChannelID:(NSString*)channelID { [self setControlWithVolume:volume muted:muted forChannelID:channelID]; }

- (BOOL)getMetricsSnapshot:(NMAudioChannelMetricsSnapshot*)outSnapshot forChannelID:(NSString*)channelID {
    if (!outSnapshot) { return NO; }
    notchmixer::MixerDSPMetrics raw{}; bool found = false;
    os_unfair_lock_lock(&_controlLock);
    for (auto* ch : _liveLookupChannels) { if ([ch->channelID isEqualToString:channelID]) { raw = ch->dsp.metrics(); found = true; break; } }
    os_unfair_lock_unlock(&_controlLock);
    if (!found) { std::memset(outSnapshot, 0, sizeof(*outSnapshot)); return NO; }
    *outSnapshot = snapshotFromDSP(raw); return YES;
}

- (NMAudioChannelMetrics*)metricsForChannelID:(NSString*)channelID {
    NMAudioChannelMetrics* r = [[NMAudioChannelMetrics alloc] init];
    NMAudioChannelMetricsSnapshot s{};
    if (![self getMetricsSnapshot:&s forChannelID:channelID]) { return r; }
    r.callbackCount = s.callbackCount; r.lastCallbackHostTime = s.lastCallbackHostTime;
    r.invalidSampleCount = s.invalidSampleCount; r.validFrameCount = s.validFrameCount;
    r.emptyBufferCount = s.emptyBufferCount; r.lastValidHostTime = s.lastValidHostTime;
    r.meterUpdateCount = s.meterUpdateCount; r.inputPeak = s.inputPeak; r.outputPeak = s.outputPeak;
    r.inputRMS = s.inputRMS; r.outputRMS = s.outputRMS; r.meterInputPeak = s.meterInputPeak;
    r.meterOutputPeak = s.meterOutputPeak; r.meterInputRMS = s.meterInputRMS; r.meterOutputRMS = s.meterOutputRMS;
    return r;
}

- (void)removeChannelWithID:(NSString*)channelID gracefully:(BOOL)gracefully {
    const auto it = std::find_if(_channels.begin(), _channels.end(), [channelID](const auto& ch) { return [ch->channelID isEqualToString:channelID]; });
    if (it == _channels.end()) { return; }
    if (gracefully || _channels.size() > 1) { [self fadeAllToNative]; }
    if (![self stopIO:nullptr]) { [self restoreDesiredGains]; return; }

    const auto idx = static_cast<size_t>(std::distance(_channels.begin(), it));
    auto removed = std::move(*it); removed->alive.store(false, std::memory_order_relaxed);
    _channels.erase(it); [self syncLiveLookup];

    if (_channels.empty()) {
        if (![self destroyAggregateDevice:nullptr]) { _aggregateDeviceID = kAudioObjectUnknown; }
        if (removed->tapID != kAudioObjectUnknown) { AudioHardwareDestroyProcessTap(removed->tapID); }
        [self resetOutput]; _runningFlag.store(false, std::memory_order_release); return;
    }

    if ([self setAggregateTapList:nullptr] && [self waitForCurrentGraph:nullptr] && [self startIO:nullptr]) {
        [self restoreDesiredGains];
        if (removed->tapID != kAudioObjectUnknown) { AudioHardwareDestroyProcessTap(removed->tapID); }
        _runningFlag.store(true, std::memory_order_release); return;
    }

    removed->alive.store(true, std::memory_order_relaxed); _channels.insert(_channels.begin() + idx, std::move(removed));
    [self syncLiveLookup]; [self setAggregateTapList:nullptr]; [self waitForCurrentGraph:nullptr];
    const BOOL restarted = [self startIO:nullptr];
    _runningFlag.store(restarted, std::memory_order_release);
    if (restarted) { [self restoreDesiredGains]; return; }
    [self teardownGraphWithFade:NO];
}

- (void)stopImmediately { [self teardownGraphWithFade:YES]; }

- (void)teardownGraphWithFade:(BOOL)fadeFirst {
    if (fadeFirst) { [self fadeAllToNative]; }
    if (![self stopIO:nullptr]) {
        [self restoreDesiredGains];
        _runningFlag.store(_ioProcID != nullptr, std::memory_order_release);
        return;
    }
    [self clearLiveLookup];
    if (![self destroyAggregateDevice:nullptr]) { _aggregateDeviceID = kAudioObjectUnknown; }
    for (auto& ch : _channels) {
        ch->alive.store(false, std::memory_order_relaxed);
        if (ch->tapID != kAudioObjectUnknown) { AudioHardwareDestroyProcessTap(ch->tapID); ch->tapID = kAudioObjectUnknown; }
    }
    _channels.clear(); [self resetOutput]; _runningFlag.store(false, std::memory_order_release);
}

- (GraphChannelContext*)contextForChannelID:(NSString*)channelID {
    const auto it = std::find_if(_channels.begin(), _channels.end(), [channelID](const auto& ch) { return [ch->channelID isEqualToString:channelID]; });
    return it == _channels.end() ? nullptr : it->get();
}

- (BOOL)prepareOutput:(NSError* _Nullable* _Nullable)error {
    if (!readValue(kAudioObjectSystemObject, propertyAddress(kAudioHardwarePropertyDefaultOutputDevice), _outputDeviceID) || _outputDeviceID == kAudioObjectUnknown) {
        if (error) { *error = makeError(EngineError::defaultOutputUnavailable, @"找不到默认输出设备。"); }; return NO;
    }
    _outputDeviceUID = readString(_outputDeviceID, propertyAddress(kAudioDevicePropertyDeviceUID));
    if (_outputDeviceUID.length == 0) { if (error) { *error = makeError(EngineError::defaultOutputUIDUnavailable, @"无法读取默认输出设备标识。"); }; return NO; }

    UInt32 transport = 0;
    if (readValue(_outputDeviceID, propertyAddress(kAudioDevicePropertyTransportType), transport) && transport == kAudioDeviceTransportTypeAggregate) {
        if (error) { *error = makeError(EngineError::unsupportedOutputDevice, @"当前默认输出是聚合设备，暂不接管以保护原声。"); }; return NO;
    }
    if (channelCount(_outputDeviceID, kAudioDevicePropertyScopeInput) > 0) {
        if (error) { *error = makeError(EngineError::unsupportedOutputDevice, @"当前输出设备同时包含输入通道，暂不接管以避免误路由麦克风。"); }; return NO;
    }
    if (!firstOutputStream(_outputDeviceID, _outputStreamIndex, _outputFormat)) {
        if (error) { *error = makeError(EngineError::outputStreamUnavailable, @"默认设备没有可用的输出音频流。"); }; return NO;
    }
    if (!isSupportedFloatFormat(_outputFormat)) {
        if (error) { *error = makeError(EngineError::unsupportedOutputFormat, @"当前输出设备不是可安全处理的 32 位浮点格式。"); }; return NO;
    }
    return YES;
}

- (BOOL)createAggregateDevice:(NSError* _Nullable* _Nullable)error {
    NSMutableArray<NSDictionary*>* tapList = [NSMutableArray arrayWithCapacity:_channels.size()];
    for (const auto& ch : _channels) { [tapList addObject:@{@kAudioSubTapUIDKey: ch->tapUID, @kAudioSubTapDriftCompensationKey: @YES}]; }
    NSDictionary* desc = @{
        @kAudioAggregateDeviceNameKey: @"Voice Contro1 · Shared Audio Graph",
        @kAudioAggregateDeviceUIDKey: [NSString stringWithFormat:@"com.cyleft.NotchMixer.graph.%@", NSUUID.UUID.UUIDString],
        @kAudioAggregateDeviceIsPrivateKey: @YES, @kAudioAggregateDeviceIsStackedKey: @NO,
        @kAudioAggregateDeviceMainSubDeviceKey: _outputDeviceUID,
        @kAudioAggregateDeviceSubDeviceListKey: @[@{@kAudioSubDeviceUIDKey: _outputDeviceUID}],
        @kAudioAggregateDeviceTapListKey: tapList, @kAudioAggregateDeviceTapAutoStartKey: @YES
    };
    const auto st = AudioHardwareCreateAggregateDevice((__bridge CFDictionaryRef)desc, &_aggregateDeviceID);
    if (st != noErr || _aggregateDeviceID == kAudioObjectUnknown) {
        _aggregateDeviceID = kAudioObjectUnknown;
        if (error) { *error = makeError(EngineError::createAggregateFailed, @"无法创建共享聚合音频设备。", st); }
        return NO;
    }
    return [self waitForCurrentGraph:error];
}

- (BOOL)setAggregateTapList:(NSError* _Nullable* _Nullable)error {
    if (_aggregateDeviceID == kAudioObjectUnknown) { return NO; }
    NSMutableArray<NSString*>* uids = [NSMutableArray arrayWithCapacity:_channels.size()];
    for (const auto& ch : _channels) { [uids addObject:ch->tapUID]; }
    CFArrayRef tapList = (__bridge CFArrayRef)uids;
    auto addr = propertyAddress(kAudioAggregateDevicePropertyTapList);
    const auto st = AudioObjectSetPropertyData(_aggregateDeviceID, &addr, 0, nullptr, UInt32(sizeof(tapList)), &tapList);
    if (st != noErr) { if (error) { *error = makeError(EngineError::updateTapListFailed, @"无法更新共享音频图中的应用列表。", st); }; return NO; }
    return YES;
}

- (BOOL)waitForCurrentGraph:(NSError* _Nullable* _Nullable)error {
    if (!waitForGraphDevice(_aggregateDeviceID, static_cast<UInt32>(_channels.size()), _outputFormat.mChannelsPerFrame * static_cast<UInt32>(_channels.size()), _outputFormat.mChannelsPerFrame)) {
        if (error) { *error = makeError(EngineError::aggregateNotReady, @"共享聚合音频设备未在限时内就绪。"); }; return NO;
    }
    CFArrayRef rawList = nullptr; UInt32 size = sizeof(rawList);
    auto addr = propertyAddress(kAudioAggregateDevicePropertyTapList);
    const auto st = AudioObjectGetPropertyData(_aggregateDeviceID, &addr, 0, nullptr, &size, &rawList);
    NSArray* actual = rawList == nullptr ? nil : CFBridgingRelease(rawList);
    NSMutableArray<NSString*>* expected = [NSMutableArray arrayWithCapacity:_channels.size()];
    for (const auto& ch : _channels) { [expected addObject:ch->tapUID]; }
    const BOOL matches = st == noErr && [actual isEqualToArray:expected];
    if (!matches && error) { *error = makeError(EngineError::tapOrderMismatch, @"共享音频图中的 Tap 顺序与应用线路不一致，已放弃接管。", st); }
    return matches;
}

- (BOOL)startIO:(NSError* _Nullable* _Nullable)error {
    if (_channels.empty() || _aggregateDeviceID == kAudioObjectUnknown || _ioProcID != nullptr) { return NO; }
    _runtime = std::make_unique<GraphRuntime>();
    _runtime->channels.reserve(_channels.size());
    for (const auto& ch : _channels) { _runtime->channels.push_back(ch.get()); }
    if (const auto st = AudioDeviceCreateIOProcID(_aggregateDeviceID, graphIOProc, _runtime.get(), &_ioProcID); st != noErr || _ioProcID == nullptr) {
        _ioProcID = nullptr; _runtime.reset(); if (error) { *error = makeError(EngineError::createIOProcFailed, @"无法建立共享实时音频处理回调。", st); }; return NO;
    }
    if (const auto st = AudioDeviceStart(_aggregateDeviceID, _ioProcID); st != noErr) {
        AudioDeviceDestroyIOProcID(_aggregateDeviceID, _ioProcID); _ioProcID = nullptr; _runtime.reset();
        if (error) { *error = makeError(EngineError::startDeviceFailed, @"无法启动共享应用音频通道。", st); }; return NO;
    }
    return YES;
}

- (BOOL)stopIO:(NSError* _Nullable* _Nullable)error {
    if (_aggregateDeviceID != kAudioObjectUnknown && _ioProcID != nullptr) {
        if (const auto st = AudioDeviceStop(_aggregateDeviceID, _ioProcID); st != noErr && st != kAudioHardwareNotRunningError && !isMissingHardwareObject(st)) {
            if (error) { *error = makeError(EngineError::stopDeviceFailed, @"无法安全停止共享实时音频回调。", st); }; return NO;
        }
        if (const auto st = AudioDeviceDestroyIOProcID(_aggregateDeviceID, _ioProcID); st != noErr && !isMissingHardwareObject(st)) {
            if (error) { *error = makeError(EngineError::destroyIOProcFailed, @"无法安全销毁共享实时音频回调。", st); }; return NO;
        }
    }
    _ioProcID = nullptr; _runtime.reset(); return YES;
}

- (BOOL)reconfigureIO:(NSError* _Nullable* _Nullable)error {
    [self fadeAllToNative];
    if (![self stopIO:error]) { [self restoreDesiredGains]; return NO; }
    const BOOL ok = [self setAggregateTapList:error] && [self waitForCurrentGraph:error] && [self startIO:error];
    if (ok) { [self restoreDesiredGains]; }
    return ok;
}

- (BOOL)destroyAggregateDevice:(NSError* _Nullable* _Nullable)error {
    if (![self stopIO:error]) { return NO; }
    if (_aggregateDeviceID != kAudioObjectUnknown) {
        if (const auto st = AudioHardwareDestroyAggregateDevice(_aggregateDeviceID); st != noErr && !isMissingHardwareObject(st)) {
            if (error) { *error = makeError(EngineError::destroyAggregateFailed, @"无法销毁共享聚合音频设备。", st); }; return NO;
        }
        _aggregateDeviceID = kAudioObjectUnknown;
    }
    return YES;
}

- (void)fadeAllToNative {
    if (!self.running || _ioProcID == nullptr || _channels.empty()) { return; }
    for (const auto& ch : _channels) { ch->dsp.setTargetGain(1.0F); }
    usleep(14'000);
}

- (void)restoreDesiredGains { for (const auto& ch : _channels) { ch->dsp.setTargetGain(ch->desiredGain); } }
- (void)resetOutput { _outputDeviceID = kAudioObjectUnknown; _outputDeviceUID = nil; _outputStreamIndex = 0; _outputFormat = {}; }

@end

@interface NMAudioChannelEngine () { NMAudioGraphEngine* _graph; }
@property(nonatomic, copy, readwrite) NSString* channelID;
@end

@implementation NMAudioChannelEngine

- (instancetype)init {
    if ((self = [super init]) == nil) { return nil; }
    _channelID = @""; _volume = 1.0F; _muted = NO; _graph = [[NMAudioGraphEngine alloc] init];
    return self;
}

- (void)dealloc { [_graph stopImmediately]; }
- (BOOL)isRunning { return _graph.isRunning; }
- (void)setVolume:(float)volume { _volume = sanitizeVolume(volume); [self pushControl]; }
- (void)setMuted:(BOOL)muted { _muted = muted; [self pushControl]; }
- (void)pushControl { if (_graph.isRunning && _channelID.length > 0) { [_graph setControlWithVolume:_volume muted:_muted forChannelID:_channelID]; } }

- (BOOL)startWithChannelID:(NSString*)channelID processObjectIDs:(NSArray<NSNumber*>*)processObjectIDs volume:(float)volume muted:(BOOL)muted error:(NSError* _Nullable* _Nullable)error {
    [self stopImmediately]; self.channelID = channelID; _volume = sanitizeVolume(volume); _muted = muted;
    return [_graph addChannelWithID:_channelID processObjectIDs:processObjectIDs volume:_volume muted:_muted error:error];
}

- (void)stopGracefully { if (_channelID.length > 0) { [_graph removeChannelWithID:_channelID gracefully:YES]; } else { [_graph stopImmediately]; } }
- (void)stopImmediately { [_graph stopImmediately]; }
- (NMAudioChannelMetrics*)metrics { return _channelID.length == 0 ? [[NMAudioChannelMetrics alloc] init] : [_graph metricsForChannelID:_channelID]; }

@end
