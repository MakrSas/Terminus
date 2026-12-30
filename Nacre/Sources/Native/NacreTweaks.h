//
//  NacreTweaks.h
//  Nacre
//
//  In-memory SpringBoard tweak handlers executed inside an active persistent
//  RemoteCall session. Colors/styles are passed as plain integers matching
//  the Swift enums in Models.swift / NacreApp.swift.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, NacreClockStyle) {
    NacreClockStyleClassic = 0,
    NacreClockStyleRounded = 1,
    NacreClockStyleMonospaced = 2,
    NacreClockStyleOutline = 3,
};

typedef NS_ENUM(NSInteger, NacreGlowColor) {
    NacreGlowColorWhite = 0,
    NacreGlowColorViolet = 1,
    NacreGlowColorBlue = 2,
    NacreGlowColorMint = 3,
    NacreGlowColorAmber = 4,
};

FOUNDATION_EXPORT BOOL NacreApplyClock(BOOL enabled,
                                       NSInteger style,
                                       BOOL use24Hour,
                                       NSInteger color,
                                       NSString * _Nullable * _Nullable message);
FOUNDATION_EXPORT BOOL NacreRestoreClock(NSString * _Nullable * _Nullable message);

FOUNDATION_EXPORT BOOL NacreApplyIslandGlow(BOOL enabled,
                                            NSInteger color,
                                            double strength,
                                            BOOL animated,
                                            NSString * _Nullable * _Nullable message);
FOUNDATION_EXPORT BOOL NacreRestoreIslandGlow(NSString * _Nullable * _Nullable message);

FOUNDATION_EXPORT BOOL NacreApplyGravity(BOOL enabled,
                                         double strength,
                                         double bounce,
                                         BOOL tilt,
                                         NSString * _Nullable * _Nullable message);
FOUNDATION_EXPORT BOOL NacreRestoreGravity(NSString * _Nullable * _Nullable message);

NS_ASSUME_NONNULL_END
