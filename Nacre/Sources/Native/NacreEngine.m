//
//  RemoteCallFacade.m
//  Nacre
//

#import "NacreEngine.h"
#import "NacreTweaks.h"
#import "RemoteCallFacade.h"

#import "CyanideHome/CHRemote.h"
#import "demo_target.h"
#import "krw.h"
#import "remotecall/duo_milestone.h"
#import "remotecall/duo_worker_io.h"

#import <sys/sysctl.h>
#import <unistd.h>

static NSString *const NacreEngineErrorDomain = @"app.nacre.engine";

static void NacreAppendLine(NSMutableArray<NSString *> *lines, NSString *message)
{
    if (!message.length) return;
    [lines addObject:message];
}

@interface NacreConfiguration ()
- (instancetype)nacreCopy;
@end

@implementation NacreConfiguration

- (id)copyWithZone:(NSZone *)zone
{
    NacreConfiguration *copy = [[[self class] allocWithZone:zone] init];
    copy.clockEnabled = self.clockEnabled;
    copy.clockStyle = self.clockStyle;
    copy.clock24Hour = self.clock24Hour;
    copy.clockColor = self.clockColor;
    copy.glowEnabled = self.glowEnabled;
    copy.glowColor = self.glowColor;
    copy.glowStrength = self.glowStrength;
    copy.glowAnimated = self.glowAnimated;
    copy.gravityEnabled = self.gravityEnabled;
    copy.gravityStrength = self.gravityStrength;
    copy.bounce = self.bounce;
    copy.tiltEnabled = self.tiltEnabled;
    return copy;
}

- (instancetype)nacreCopy
{
    return [self copy];
}

@end

@interface NacreEngine () {
    dispatch_queue_t _workQueue;
    dispatch_queue_t _workerServerQueue;
    NSLock *_stateLock;
    BOOL _busy;
    BOOL _kernelReady;
    BOOL _supported;
    NSString *_machine;
    NSString *_build;
    NSString *_lastErrorMessage;
    void (^_logHandler)(NSString *line);
    BOOL _installedLogSink;
}
- (void)appendLog:(NSString *)line;
@end

static void NacreCHLogCallback(const char *message)
{
    if (!message) return;
    NSString *line = [NSString stringWithUTF8String:message];
    if (line) [[NacreEngine sharedEngine] appendLog:line];
}

@implementation NacreEngine

+ (instancetype)sharedEngine
{
    static NacreEngine *engine;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        engine = [[NacreEngine alloc] init];
    });
    return engine;
}

- (instancetype)init
{
    self = [super init];
    if (!self) return nil;
    _workQueue = dispatch_queue_create("app.nacre.engine.work",
                                       DISPATCH_QUEUE_SERIAL);
    _workerServerQueue = dispatch_queue_create(
        "app.nacre.engine.worker-server", DISPATCH_QUEUE_SERIAL);
    _stateLock = [[NSLock alloc] init];
    NSString *machine = nil;
    NSString *build = nil;
    RCDemoTarget target = RCDemoCurrentTarget(&machine, &build);
    _machine = [machine copy] ?: @"";
    _build = [build copy] ?: @"";
    _supported = target == RCDemoTargetPhone15_24A446;
    return self;
}

- (NSString *)deviceSummary
{
    if (!self.machine.length) return @"Неизвестно";
    return [NSString stringWithFormat:@"%@ / iOS %@", self.machine,
            self.build.length ? self.build : @"?"];
}

- (BOOL)isSupported { return _supported; }

- (BOOL)kernelReady
{
    [_stateLock lock];
    BOOL ready = _kernelReady;
    [_stateLock unlock];
    return ready;
}

- (BOOL)isBusy
{
    [_stateLock lock];
    BOOL busy = _busy;
    [_stateLock unlock];
    return busy;
}

- (NSString *)lastErrorMessage
{
    [_stateLock lock];
    NSString *message = _lastErrorMessage;
    [_stateLock unlock];
    return message;
}

- (void)setLogHandler:(void (^)(NSString *))handler
{
    [_stateLock lock];
    _logHandler = [handler copy];
    BOOL install = !_installedLogSink;
    _installedLogSink = YES;
    [_stateLock unlock];
    if (install) ch_set_log_callback(NacreCHLogCallback);
}

- (void)appendLog:(NSString *)line
{
    if (!line.length) return;
    NSLog(@"[Nacre] %@", line);
    void (^handler)(NSString *) = nil;
    [_stateLock lock];
    handler = _logHandler;
    [_stateLock unlock];
    if (handler) handler(line);
}

- (BOOL)tryBeginBusy
{
    [_stateLock lock];
    BOOL accepted = !_busy;
    if (accepted) {
        _busy = YES;
        _lastErrorMessage = nil;
    }
    [_stateLock unlock];
    return accepted;
}

- (void)finishBusyWithErrorMessage:(NSString *)message
{
    [_stateLock lock];
    _busy = NO;
    _lastErrorMessage = [message copy];
    [_stateLock unlock];
}

- (BOOL)prepareKernelWithError:(NSError **)error
{
    if (krw_is_ready()) {
        [_stateLock lock];
        _kernelReady = YES;
        [_stateLock unlock];
        return YES;
    }
    [self appendLog:@"Инициализация KRW (KASLR + эксплойт)…"];
    __weak NacreEngine *weakSelf = self;
    krw_log_block_t logger = ^(NSString *line) {
        [weakSelf appendLog:line];
    };
    int status = krw_init(logger);
    if (status == KRWStatusSlideStaged) status = krw_init(logger);
    if (status != KRWStatusOK) {
        NSString *detail = krw_last_error();
        if (!detail.length) detail = [NSString stringWithFormat:
            @"код KRW %d", status];
        if (error) {
            *error = [NSError errorWithDomain:NacreEngineErrorDomain
                                         code:status
                                     userInfo:@{
                NSLocalizedDescriptionKey:
                    [NSString stringWithFormat:@"KRW не инициализирован: %@",
                        detail]
            }];
        }
        return NO;
    }
    [_stateLock lock];
    _kernelReady = YES;
    [_stateLock unlock];
    KRWInfo info = krw_info();
    [self appendLog:[NSString stringWithFormat:
        @"KRW готов: slide=%#llx base=%#llx capabilities=%#llx",
        info.kernelSlide, info.kernelBase, info.capabilities]];
    return YES;
}

- (BOOL)runSessionRestoring:(BOOL)restoring
              configuration:(NacreConfiguration *)configuration
                    message:(NSString **)messageOut
                      error:(NSError **)errorOut
{
    NSMutableArray<NSString *> *messages = [NSMutableArray array];
    NSMutableArray<NSString *> *failures = [NSMutableArray array];

    dispatch_semaphore_t serverDone = dispatch_semaphore_create(0);
    RCDuoWorkerIOPrepareLocalToken();
    dispatch_async(_workerServerQueue, ^{
        RCDuoWorkerIOServer();
        dispatch_semaphore_signal(serverDone);
    });

    RCDuoWorkerIO io = {.fd = -1};
    NSError *error = nil;
    BOOL connected = RCDuoWorkerIOConnect(&io, NULL, &error);
    BOOL attached = connected && krw_duo_attach_worker_io(&io, &error);
    [self appendLog:[NSString stringWithFormat:
        @"RemoteCall worker: connected=%d attached=%d",
        connected ? 1 : 0, attached ? 1 : 0]];

    __block BOOL tweaksOK = YES;
    __block BOOL bodyRan = NO;
    BOOL sessionOK = NO;
    if (attached) {
        __weak NacreEngine *weakSelf = self;
        sessionOK = krw_duo_remote_session_run(
            ^BOOL(RCDuoRemoteSession *session, NSError **sessionError) {
                NacreEngine *strongSelf = weakSelf;
                if (!strongSelf) {
                    if (sessionError) {
                        *sessionError = [NSError
                            errorWithDomain:NacreEngineErrorDomain
                                       code:-1
                                   userInfo:@{
                            NSLocalizedDescriptionKey:
                                @"NacreEngine был освобождён"
                        }];
                    }
                    return NO;
                }
                bodyRan = YES;
                RemoteCall *facade =
                    [[RemoteCall alloc] initWithSession:session];
                ch_remote_set_session(facade);
                int oldSettleMode = r_settle_get_mode();
                r_settle_set_mode(2); /* async-only settle */
                [strongSelf appendLog:[NSString stringWithFormat:
                    @"Постоянная сессия SpringBoard PID=%d",
                    facade.pid]];

                NSString *tweakMessage = nil;
                BOOL ok = YES;

                if (restoring) {
                    BOOL clockOK =
                        NacreRestoreClock(&tweakMessage);
                    if (tweakMessage) NacreAppendLine(messages, tweakMessage);
                    if (!clockOK) {
                        ok = NO;
                        NacreAppendLine(failures,
                            tweakMessage ?: @"Часы: ошибка восстановления");
                    }

                    tweakMessage = nil;
                    BOOL glowOK =
                        NacreRestoreIslandGlow(&tweakMessage);
                    if (tweakMessage) NacreAppendLine(messages, tweakMessage);
                    if (!glowOK) {
                        ok = NO;
                        NacreAppendLine(failures,
                            tweakMessage ?: @"Свечение острова: ошибка восстановления");
                    }

                    tweakMessage = nil;
                    BOOL gravityOK =
                        NacreRestoreGravity(&tweakMessage);
                    if (tweakMessage) NacreAppendLine(messages, tweakMessage);
                    if (!gravityOK) {
                        ok = NO;
                        NacreAppendLine(failures,
                            tweakMessage ?: @"Gravity: ошибка восстановления");
                    }
                } else {
                    NacreConfiguration *cfg = configuration;
                    BOOL clockOK = NacreApplyClock(
                        cfg.clockEnabled, cfg.clockStyle,
                        cfg.clock24Hour, cfg.clockColor, &tweakMessage);
                    if (tweakMessage) NacreAppendLine(messages, tweakMessage);
                    if (!clockOK) {
                        ok = NO;
                        NacreAppendLine(failures,
                            tweakMessage ?: @"Часы: ошибка применения");
                    }

                    tweakMessage = nil;
                    BOOL glowOK = NacreApplyIslandGlow(
                        cfg.glowEnabled, cfg.glowColor,
                        cfg.glowStrength, cfg.glowAnimated, &tweakMessage);
                    if (tweakMessage) NacreAppendLine(messages, tweakMessage);
                    if (!glowOK) {
                        ok = NO;
                        NacreAppendLine(failures,
                            tweakMessage ?: @"Свечение острова: ошибка применения");
                    }

                    tweakMessage = nil;
                    BOOL gravityOK = NacreApplyGravity(
                        cfg.gravityEnabled, cfg.gravityStrength,
                        cfg.bounce, cfg.tiltEnabled, &tweakMessage);
                    if (tweakMessage) NacreAppendLine(messages, tweakMessage);
                    if (!gravityOK) {
                        ok = NO;
                        NacreAppendLine(failures,
                            tweakMessage ?: @"Gravity: ошибка применения");
                    }
                }

                tweaksOK = ok;
                ch_remote_set_session(nil);
                r_settle_set_mode(oldSettleMode);
                if (!ok && sessionError) {
                    NSString *summary = failures.count ?
                        [failures componentsJoinedByString:@"\n"] :
                        @"операция с твиками завершилась с ошибкой";
                    *sessionError = [NSError
                        errorWithDomain:NacreEngineErrorDomain
                                   code:-2
                               userInfo:@{
                        NSLocalizedDescriptionKey: summary
                    }];
                }
                return ok;
            },
            ^(NSString *line) {
                [weakSelf appendLog:line];
            },
            &error);
    }

    if (attached) krw_duo_detach_worker_io();
    if (io.fd >= 0 && !krw_duo_worker_io_quarantined()) {
        NSError *quiesceError = nil;
        if (!RCDuoWorkerIOQuiesce(&io, &quiesceError)) {
            [self appendLog:[NSString stringWithFormat:
                @"RemoteCall quiesce: %@",
                quiesceError.localizedDescription ?: @"ошибка"]];
        }
        RCDuoWorkerIOClose(&io);
    }
    if (krw_duo_worker_io_quarantined()) {
        [self appendLog:@"Внимание: worker помечен как quarantined, может потребоваться перезагрузка."];
    }
    if (connected &&
        dispatch_semaphore_wait(serverDone,
            dispatch_time(DISPATCH_TIME_NOW, 15 * NSEC_PER_SEC)) != 0) {
        [self appendLog:@"RemoteCall worker: сервер не завершился за 15 с после закрытия соединения."];
    }

    NSString *joined = [messages componentsJoinedByString:@"\n"];
    if (messageOut) *messageOut = joined;
    if (sessionOK && tweaksOK) {
        return YES;
    }

    NSString *detail = error.localizedDescription;
    if (!detail.length && failures.count) {
        detail = [failures componentsJoinedByString:@"\n"];
    }
    if (!detail.length) {
        if (!attached) {
            detail = @"не удалось подключить foreground worker RemoteCall";
        } else if (!bodyRan) {
            detail = @"постоянная сессия RemoteCall не запустилась";
        } else {
            detail = @"операция RemoteCall завершилась с ошибкой";
        }
    }
    if (joined.length) detail = [detail stringByAppendingFormat:@"\n%@", joined];
    if (errorOut) {
        *errorOut = [NSError errorWithDomain:NacreEngineErrorDomain
                                        code:-3
                                    userInfo:@{
            NSLocalizedDescriptionKey: detail
        }];
    }
    return NO;
}

- (void)runOperationRestoring:(BOOL)restoring
                configuration:(NacreConfiguration *)configuration
                   completion:(NacreEngineCompletion)completion
{
    NacreConfiguration *cfg = [configuration nacreCopy];
    if (![self tryBeginBusy]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(NO, @"Операция уже выполняется. Дождитесь завершения.");
        });
        return;
    }
    __weak NacreEngine *weakSelf = self;
    dispatch_async(_workQueue, ^{
        @autoreleasepool {
            NacreEngine *strongSelf = weakSelf;
            if (!strongSelf) return;
            BOOL success = NO;
            NSString *message = nil;
            NSError *error = nil;
            if (!strongSelf->_supported) {
                message = [NSString stringWithFormat:
                    @"Nacre работает только на iPhone15,4 / 24A446. Текущее устройство: %@.",
                    strongSelf.deviceSummary];
                error = [NSError errorWithDomain:NacreEngineErrorDomain
                                            code:10
                                        userInfo:@{
                    NSLocalizedDescriptionKey: message
                }];
            } else if (![strongSelf prepareKernelWithError:&error]) {
                message = error.localizedDescription;
            } else {
                NSString *tweakMessage = nil;
                success = [strongSelf runSessionRestoring:restoring
                                            configuration:cfg
                                                  message:&tweakMessage
                                                    error:&error];
                if (success) {
                    message = restoring ?
                        @"Все эффекты восстановлены." :
                        @"Набор применён к SpringBoard.";
                    if (tweakMessage.length) {
                        message = [message stringByAppendingFormat:
                            @"\n%@", tweakMessage];
                    }
                } else {
                    message = error.localizedDescription ?:
                        @"Не удалось выполнить операцию.";
                }
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                [strongSelf finishBusyWithErrorMessage:success ? nil : message];
                completion(success, message);
            });
        }
    });
}

- (void)applyConfiguration:(NacreConfiguration *)configuration
                 completion:(NacreEngineCompletion)completion
{
    [self runOperationRestoring:NO
                  configuration:configuration
                     completion:completion ?: ^(BOOL ok, NSString *msg) {}];
}

- (void)restoreAllWithCompletion:(NacreEngineCompletion)completion
{
    [self runOperationRestoring:YES
                  configuration:[[NacreConfiguration alloc] init]
                     completion:completion ?: ^(BOOL ok, NSString *msg) {}];
}

@end
