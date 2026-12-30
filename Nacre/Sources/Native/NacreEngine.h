//
//  NacreEngine.h
//  Nacre
//
//  Objective-C bridge for KRW + the persistent SpringBoard RemoteCall session.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef void (^NacreEngineCompletion)(BOOL success, NSString * _Nullable message);

/// Plain value object mirroring TweakSettings in Models.swift.
@interface NacreConfiguration : NSObject <NSCopying>
@property (nonatomic) BOOL clockEnabled;
@property (nonatomic) NSInteger clockStyle;
@property (nonatomic) BOOL clock24Hour;
@property (nonatomic) NSInteger clockColor;

@property (nonatomic) BOOL glowEnabled;
@property (nonatomic) NSInteger glowColor;
@property (nonatomic) double glowStrength;
@property (nonatomic) BOOL glowAnimated;

@property (nonatomic) BOOL gravityEnabled;
@property (nonatomic) double gravityStrength;
@property (nonatomic) double bounce;
@property (nonatomic) BOOL tiltEnabled;
@end

@interface NacreEngine : NSObject

+ (instancetype)sharedEngine;

@property (nonatomic, copy, readonly) NSString *machine;
@property (nonatomic, copy, readonly) NSString *build;
@property (nonatomic, copy, readonly) NSString *deviceSummary;
@property (nonatomic, assign, readonly, getter=isSupported) BOOL supported;
@property (nonatomic, assign, readonly) BOOL kernelReady;
@property (nonatomic, assign, readonly, getter=isBusy) BOOL busy;
@property (nonatomic, copy, readonly, nullable) NSString *lastErrorMessage;

/// Called on an arbitrary queue with each KRW / RemoteCall / tweak log line.
- (void)setLogHandler:(void (^ _Nullable)(NSString *line))handler;

/// Applies every tweak in `configuration`. Tweaks disabled in the new set are
/// restored if they were active in this session.
- (void)applyConfiguration:(NacreConfiguration *)configuration
                 completion:(NacreEngineCompletion)completion;

/// Restores Clock, Island Glow and Gravity in SpringBoard.
- (void)restoreAllWithCompletion:(NacreEngineCompletion)completion;

@end

NS_ASSUME_NONNULL_END
