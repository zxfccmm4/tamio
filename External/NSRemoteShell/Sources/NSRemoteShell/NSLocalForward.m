//
//  NSLocalForward.m
//  
//
//  Created by Lakr Aream on 2022/3/9.
//

#import "NSLocalForward.h"
#import <fcntl.h>

@interface NSLocalForward ()

@property (nonatomic, readwrite, strong) NSString *targetHost;
@property (nonatomic, readwrite, strong) NSNumber *targetPort;
@property (nonatomic, readwrite, strong) NSNumber *localPort;
@property (nonatomic, readwrite, strong) NSNumber *timeout;

@property (nonatomic, nullable, readwrite, assign) LIBSSH2_SESSION *representedSession;
@property (nonatomic, readwrite, assign) int representedSocket;
@property (nonatomic, nonnull, readwrite, strong) NSMutableArray *forwardSocketPair;
@property (nonatomic, nullable, strong) dispatch_block_t terminationBlock;
@property (nonatomic, nullable, copy) dispatch_block_t wakeHandler;
@property (nonatomic, nullable, strong) NSRemoteChannelContinuationBlock continuationDecisionBlock;
@property (nonatomic, readwrite) BOOL forwardCompleted;
@property (nonatomic, readwrite) BOOL hasPendingIO;
@property (nonatomic, nullable, strong) dispatch_source_t listenerReadSource;
@property (nonatomic, assign) BOOL listenerSourceSuspended;
@property (nonatomic, nonnull, strong) NSLock *listenerSourceLock;

@end

@implementation NSLocalForward

- (instancetype)initWithRepresentedSession:(LIBSSH2_SESSION *)representedSession
                     withRepresentedSocket:(int)socketDescriptor
                            withTargetHost:(NSString*)withTargetHost
                            withTargetPort:(NSNumber*)withTargetPort
                             withLocalPort:(NSNumber*)withLocalPort
                               withTimeout:(NSNumber *)withTimeout
{
    self = [super init];
    if (self) {
        _targetHost = withTargetHost;
        _targetPort = withTargetPort;
        _localPort = withLocalPort;
        _timeout = withTimeout;
        _representedSession = representedSession;
        _representedSocket = socketDescriptor;
        _forwardSocketPair = [[NSMutableArray alloc] init];
        _forwardCompleted = NO;
        _hasPendingIO = NO;
        _listenerSourceSuspended = NO;
        _listenerSourceLock = [[NSLock alloc] init];
    }
    return self;
}

- (void)dealloc {
    [self cancelListenerSource];
}

- (void)onTermination:(dispatch_block_t)terminationHandler {
    self.terminationBlock = terminationHandler;
}

- (void)setContinuationChain:(NSRemoteChannelContinuationBlock _Nonnull)continuation {
    self.continuationDecisionBlock = continuation;
}

- (void)cancelListenerSource {
    dispatch_source_t src = nil;
    BOOL wasSuspended = NO;
    [self.listenerSourceLock lock];
    src = self.listenerReadSource;
    wasSuspended = self.listenerSourceSuspended;
    self.listenerReadSource = nil;
    self.listenerSourceSuspended = NO;
    [self.listenerSourceLock unlock];
    if (src) {
        dispatch_source_cancel(src);
        if (wasSuspended) {
            dispatch_resume(src);
        }
    }
}

- (void)resumeListenerSourceIfNeeded {
    [self.listenerSourceLock lock];
    if (self.listenerReadSource && self.listenerSourceSuspended) {
        self.listenerSourceSuspended = NO;
        dispatch_resume(self.listenerReadSource);
    }
    [self.listenerSourceLock unlock];
}

- (void)setWakeHandler:(nullable dispatch_block_t)wakeHandler {
    _wakeHandler = [wakeHandler copy];
    [self cancelListenerSource];
    if (!wakeHandler || self.representedSocket <= 0 || self.forwardCompleted) { return; }
    dispatch_source_t source = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ,
                                                      (uintptr_t)self.representedSocket,
                                                      0,
                                                      dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0));
    if (!source) { return; }
    __weak typeof(self) weakSelf = self;
    dispatch_block_t callback = [wakeHandler copy];
    dispatch_source_set_event_handler(source, ^{
        NSLocalForward *strongSelf = weakSelf;
        if (!strongSelf) { return; }
        [strongSelf.listenerSourceLock lock];
        if (strongSelf.listenerReadSource == source && !strongSelf.listenerSourceSuspended) {
            dispatch_suspend(source);
            strongSelf.listenerSourceSuspended = YES;
        }
        [strongSelf.listenerSourceLock unlock];
        callback();
    });
    [self.listenerSourceLock lock];
    self.listenerReadSource = source;
    self.listenerSourceSuspended = NO;
    [self.listenerSourceLock unlock];
    dispatch_resume(source);
}

- (void)setForwardCompleted:(BOOL)channelCompleted {
    if (_forwardCompleted != channelCompleted) {
        _forwardCompleted = channelCompleted;
        [self unsafeDisconnectAndPrepareForRelease];
    }
}

- (BOOL)seatbeltCheckPassed {
    if (!self.representedSession) { self.forwardCompleted = YES; return NO; }
    if (self.representedSocket <= 0) { self.forwardCompleted = YES; return NO; }
    return YES;
}

- (void)unsafeCallNonblockingOperations {
    if (self.forwardCompleted) { return; }
    if (![self seatbeltCheckPassed]) { return; }
    [self unsafeChannelMainSocketAccept];
    [self unsafeProcessAllSocket];
    [self unsafeChannelShouldTerminate];
}

- (void)unsafeProcessAllSocket {
    BOOL pending = NO;
    NSMutableArray *newArray = [[NSMutableArray alloc] init];
    for (NSRemoteChannelSocketPair *pair in self.forwardSocketPair) {
        if (![pair unsafeInsanityCheckAndReturnDidSuccess]) {
            [pair unsafeDisconnectAndPrepareForRelease];
            continue;
        }
        [pair unsafeCallNonblockingOperations];
        if (![pair unsafeInsanityCheckAndReturnDidSuccess]) {
            [pair unsafeDisconnectAndPrepareForRelease];
            continue;
        }
        if (pair.hasPendingIO) {
            pending = YES;
        }
        [newArray addObject:pair];
    }
    self.forwardSocketPair = newArray;
    self.hasPendingIO = pending;
}

- (void)unsafeChannelMainSocketAccept {
    while (1) {
        struct sockaddr_in peeraddr;
        socklen_t peeraddrlen = sizeof(peeraddr);
        int forwardsock = accept(self.representedSocket, (struct sockaddr *)&peeraddr, &peeraddrlen);
        if (forwardsock < 0) {
            if (errno == EINTR) { continue; }
            break;
        }
        setsockopt(forwardsock, SOL_SOCKET, SO_NOSIGPIPE, &(int){1}, sizeof(int));
        setsockopt(forwardsock, IPPROTO_TCP, TCP_NODELAY, &(int){1}, sizeof(int));
        int flags = fcntl(forwardsock, F_GETFL, 0);
        if (flags >= 0) {
            fcntl(forwardsock, F_SETFL, flags | O_NONBLOCK);
        }
        NSRLog(@"accept is returning child socket %d", forwardsock);
        NSDate *date = [[NSDate alloc] initWithTimeIntervalSinceNow:[self.timeout intValue]];
        LIBSSH2_CHANNEL *channel = NULL;
        while (true) {
            if ([date timeIntervalSinceNow] < 0) {
                libssh2_session_set_last_error(self.representedSession, LIBSSH2_ERROR_TIMEOUT, NULL);
                break;
            }
            LIBSSH2_CHANNEL *channelBuilder = libssh2_channel_direct_tcpip_ex(self.representedSession,
                                                                              [self.targetHost UTF8String],
                                                                              [self.targetPort intValue],
                                                                              "127.0.0.1",
                                                                              [self.localPort intValue]);
            if (channelBuilder) {
                channel = channelBuilder;
                break;
            }
            long rc = libssh2_session_last_errno(self.representedSession);
            if (rc == LIBSSH2_ERROR_EAGAIN) {
                usleep(LIBSSH2_CONTINUE_EAGAIN_WAIT);
                continue;
            }
            break;
        }
        if (!channel) {
            // A single refused/unreachable target must not tear down the whole listener.
            NSRLog(@"accepted connection failed to open channel");
            close(forwardsock);
            continue;
        }
        NSRLog(@"created channel for forward socket %d %p", forwardsock, channel);
        NSRemoteChannelSocketPair *pair = [[NSRemoteChannelSocketPair alloc] initWithSocket:forwardsock
                                                                                withChannel:channel];
        if (self.wakeHandler) {
            [pair setOnSocketReadable:self.wakeHandler];
        }
        [self.forwardSocketPair addObject:pair];
    }
    [self resumeListenerSourceIfNeeded];
}

- (BOOL)unsafeChannelShouldTerminate {
    do {
        if (self.continuationDecisionBlock && !self.continuationDecisionBlock()) {
            break;
        }
        return NO;
    } while (0);
    self.forwardCompleted = YES;
    return YES;
}

- (BOOL)unsafeInsanityCheckAndReturnDidSuccess {
    do {
        if (self.forwardCompleted) { break; }
        if (![self seatbeltCheckPassed]) { break; }
        return YES;
    } while (0);
    return NO;
}

- (void)unsafeDisconnectAndPrepareForRelease {
    if (!self.forwardCompleted) { self.forwardCompleted = YES; }
    [self cancelListenerSource];
    if (!self.representedSession && self.representedSocket <= 0) { return; }
    int socket = self.representedSocket;
    if (socket > 0) {
        [GenericNetworking destroyNativeSocket:socket];
    }
    self.representedSession = NULL;
    self.representedSocket = 0;
    self.hasPendingIO = NO;
    for (NSRemoteChannelSocketPair *pair in self.forwardSocketPair) {
        [pair unsafeDisconnectAndPrepareForRelease];
    }
    self.forwardSocketPair = [[NSMutableArray alloc] init];
    if (self.terminationBlock) { self.terminationBlock(); }
    self.terminationBlock = NULL;
}

@end
