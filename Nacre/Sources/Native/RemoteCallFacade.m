//
//  RemoteCallFacade.m
//  Nacre
//

#import "RemoteCallFacade.h"
#import "remotecall/duo_milestone.h"

#include <string.h>

@interface RemoteCall () {
    void *_session;
}
@end

@implementation RemoteCall

- (instancetype)initWithSession:(void *)session
{
    self = [super init];
    if (self) {
        _session = session;
        _pid = session ? RCDuoRemoteSessionTargetPID(
            (RCDuoRemoteSession *)session) : 0;
    }
    return self;
}

- (NSUInteger)doRemoteCallStableWithTimeout:(int)timeout
                               functionName:(char *)name
                            functionPointer:(void *)ptr
                                       args:(uint64_t *)args
                                   argCount:(NSUInteger)argCount
{
    (void)timeout;
    (void)name;
    if (!_session || !ptr) {
        self.lastError = @"remote session is not active";
        return 0;
    }
    uint64_t local[8] = {0};
    NSUInteger count = argCount;
    if (count > 8) count = 8;
    if (args && count) memcpy(local, args, count * sizeof(uint64_t));

    uint64_t result = 0;
    NSError *error = nil;
    if (!RCDuoRemoteSessionDispatch(
            (RCDuoRemoteSession *)_session, (uint64_t)(uintptr_t)ptr,
            local, count, NULL, 0, &result, &error)) {
        self.lastError = error.localizedDescription ?:
            @"remote dispatch failed";
        return 0;
    }
    self.lastError = nil;
    return (NSUInteger)result;
}

- (BOOL)remoteRead:(uint64_t)src to:(void *)dst size:(uint64_t)size
{
    if (!_session || !dst || !size) {
        self.lastError = @"invalid remote read";
        return NO;
    }
    NSError *error = nil;
    if (!RCDuoRemoteSessionReadMemory(
            (RCDuoRemoteSession *)_session, src, dst, (size_t)size, &error)) {
        self.lastError = error.localizedDescription ?: @"remote read failed";
        return NO;
    }
    self.lastError = nil;
    return YES;
}

- (uint64_t)remoteRead64From:(uint64_t)src
{
    uint64_t value = 0;
    if (![self remoteRead:src to:&value size:sizeof(value)]) return 0;
    return value;
}

- (BOOL)remote_write:(uint64_t)dst from:(const void *)src size:(uint64_t)size
{
    if (!_session || !src || !size) {
        self.lastError = @"invalid remote write";
        return NO;
    }
    NSError *error = nil;
    if (!RCDuoRemoteSessionWriteMemory(
            (RCDuoRemoteSession *)_session, dst, src, (size_t)size, &error)) {
        self.lastError = error.localizedDescription ?: @"remote write failed";
        return NO;
    }
    self.lastError = nil;
    return YES;
}

- (BOOL)remote_write64:(uint64_t)dst value:(uint64_t)val
{
    return [self remote_write:dst from:&val size:sizeof(val)];
}

- (BOOL)remote_write:(uint64_t)dst string:(const char *)str
{
    if (!str) {
        self.lastError = @"remote string is nil";
        return NO;
    }
    return [self remote_write:dst from:str size:strlen(str) + 1];
}

@end
