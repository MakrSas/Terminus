//
//  RemoteCallFacade.h
//  Nacre
//
//  Minimal RemoteCall-compatible facade backed by Terminus' persistent
//  SpringBoard session (krw_duo_remote_session_run).
//

#ifndef NACRE_REMOTE_CALL_FACADE_H
#define NACRE_REMOTE_CALL_FACADE_H

#import <Foundation/Foundation.h>
#import <stdint.h>

NS_ASSUME_NONNULL_BEGIN

@interface RemoteCall : NSObject
@property (nonatomic) pid_t pid;
@property (nonatomic, copy, nullable) NSString *lastError;

- (instancetype)initWithSession:(void *)session;

- (NSUInteger)doRemoteCallStableWithTimeout:(int)timeout
                               functionName:(char *)name
                            functionPointer:(void *)ptr
                                       args:(uint64_t *)args
                                   argCount:(NSUInteger)argCount;

- (BOOL)remoteRead:(uint64_t)src to:(void *)dst size:(uint64_t)size;
- (uint64_t)remoteRead64From:(uint64_t)src;
- (BOOL)remote_write:(uint64_t)dst from:(const void *)src size:(uint64_t)size;
- (BOOL)remote_write64:(uint64_t)dst value:(uint64_t)val;
- (BOOL)remote_write:(uint64_t)dst string:(const char *)str;

@end

NS_ASSUME_NONNULL_END

#endif /* NACRE_REMOTE_CALL_FACADE_H */
