#import <Foundation/Foundation.h>
#include <stdint.h>

NS_ASSUME_NONNULL_BEGIN

typedef struct NMAudioChannelMetricsSnapshot {
    uint64_t callbackCount;
    uint64_t lastCallbackHostTime;
    uint64_t invalidSampleCount;
    uint64_t validFrameCount;
    uint64_t emptyBufferCount;
    uint64_t lastValidHostTime;
    uint64_t meterUpdateCount;
    float inputPeak;
    float outputPeak;
    float inputRMS;
    float outputRMS;
    float meterInputPeak;
    float meterOutputPeak;
    float meterInputRMS;
    float meterOutputRMS;
} NMAudioChannelMetricsSnapshot;

@interface NMAudioChannelMetrics : NSObject

@property(nonatomic, readonly) uint64_t callbackCount;
@property(nonatomic, readonly) uint64_t lastCallbackHostTime;
@property(nonatomic, readonly) uint64_t invalidSampleCount;
@property(nonatomic, readonly) uint64_t validFrameCount;
@property(nonatomic, readonly) uint64_t emptyBufferCount;
@property(nonatomic, readonly) uint64_t lastValidHostTime;
@property(nonatomic, readonly) uint64_t meterUpdateCount;
@property(nonatomic, readonly) float inputPeak;
@property(nonatomic, readonly) float outputPeak;
@property(nonatomic, readonly) float inputRMS;
@property(nonatomic, readonly) float outputRMS;
@property(nonatomic, readonly) float meterInputPeak;
@property(nonatomic, readonly) float meterOutputPeak;
@property(nonatomic, readonly) float meterInputRMS;
@property(nonatomic, readonly) float meterOutputRMS;

@end

@interface NMAudioGraphEngine : NSObject

@property(nonatomic, readonly, getter=isRunning) BOOL running;

- (BOOL)addChannelWithID:(NSString*)channelID
        processObjectIDs:(NSArray<NSNumber*>*)processObjectIDs
                  volume:(float)volume
                   muted:(BOOL)muted
                   error:(NSError* _Nullable* _Nullable)error
    NS_SWIFT_NAME(addChannel(channelID:processObjectIDs:volume:muted:));
- (BOOL)setControlWithVolume:(float)volume
                       muted:(BOOL)muted
                forChannelID:(NSString*)channelID
    NS_SWIFT_NAME(setControlSynchronously(volume:muted:channelID:));
- (void)setVolume:(float)volume muted:(BOOL)muted forChannelID:(NSString*)channelID
    NS_SWIFT_NAME(setControl(volume:muted:channelID:));
- (BOOL)getMetricsSnapshot:(NMAudioChannelMetricsSnapshot*)outSnapshot
              forChannelID:(NSString*)channelID
    NS_SWIFT_NAME(copyMetricsSnapshot(_:forChannelID:));
- (NMAudioChannelMetrics*)metricsForChannelID:(NSString*)channelID
    NS_SWIFT_NAME(metrics(channelID:));
- (void)removeChannelWithID:(NSString*)channelID gracefully:(BOOL)gracefully
    NS_SWIFT_NAME(removeChannel(channelID:gracefully:));
- (void)stopImmediately;

@end

/// Single-channel facade backed by `NMAudioGraphEngine`.
/// Lifecycle methods must be serialized on a non-real-time executor.
@interface NMAudioChannelEngine : NSObject

@property(nonatomic, copy, readonly) NSString* channelID;
@property(nonatomic, readonly, getter=isRunning) BOOL running;
@property(nonatomic) float volume;
@property(nonatomic, getter=isMuted) BOOL muted;

- (BOOL)startWithChannelID:(NSString*)channelID
          processObjectIDs:(NSArray<NSNumber*>*)processObjectIDs
                    volume:(float)volume
                     muted:(BOOL)muted
                     error:(NSError* _Nullable* _Nullable)error
    NS_SWIFT_NAME(start(channelID:processObjectIDs:volume:muted:));

- (void)stopGracefully;
- (void)stopImmediately;
- (NMAudioChannelMetrics*)metrics;

@end

NS_ASSUME_NONNULL_END
