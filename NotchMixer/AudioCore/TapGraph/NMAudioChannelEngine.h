#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface NMAudioChannelMetrics : NSObject

@property(nonatomic, readonly) uint64_t callbackCount;
@property(nonatomic, readonly) uint64_t lastCallbackHostTime;
@property(nonatomic, readonly) uint64_t invalidSampleCount;
@property(nonatomic, readonly) float inputPeak;
@property(nonatomic, readonly) float outputPeak;

@end

/// Owns one process tap, one private aggregate device, and one IOProc.
/// Lifecycle methods must be serialized on a non-real-time executor. A start
/// operation may block inside Core Audio and must never run on the UI thread.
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
