//
//  NSRemoteChannelSocketPair.m
//  
//
//  Created by Lakr Aream on 2022/3/9.
//

#import "NSRemoteChannelSocketPair.h"

static const NSUInteger kSocketPairMaxPendingBytes = 256 * 1024;
static const NSUInteger kSocketPairMaxDrainPerTick = 256 * 1024;

@interface NSRemoteChannelSocketPair () {
    char *_ioBuffer;
}
@property (nonatomic, nullable, strong) dispatch_source_t socketReadSource;
@property (nonatomic, assign) BOOL socketReadSourceSuspended;
@property (nonatomic, nonnull, strong) NSLock *sourceLock;
@property (nonatomic, nullable, copy) dispatch_block_t wakeHandler;
@property (nonatomic, nonnull, strong) NSMutableData *pendingToChannel;
@property (nonatomic, nonnull, strong) NSMutableData *pendingToSocket;
@property (nonatomic, readwrite) BOOL hasPendingIO;
@end

@implementation NSRemoteChannelSocketPair

- (instancetype)initWithSocket:(int)socket
                   withChannel:(LIBSSH2_CHANNEL*)channel
{
    self = [super init];
    if (self) {
        _socket = socket;
        _channel = channel;
        _completed = NO;
        _hasPendingIO = NO;
        _ioBuffer = NULL;
        _sourceLock = [[NSLock alloc] init];
        _socketReadSourceSuspended = NO;
        _pendingToChannel = [[NSMutableData alloc] init];
        _pendingToSocket = [[NSMutableData alloc] init];
        setsockopt(socket, SOL_SOCKET, SO_NOSIGPIPE, &(int){1}, sizeof(int));
    }
    return self;
}

- (void)dealloc {
    [self cancelSocketReadSource];
    if (_ioBuffer) { free(_ioBuffer); _ioBuffer = NULL; }
}

- (void)cancelSocketReadSource {
    [self.sourceLock lock];
    dispatch_source_t source = self.socketReadSource;
    BOOL wasSuspended = self.socketReadSourceSuspended;
    self.socketReadSource = nil;
    self.socketReadSourceSuspended = NO;
    [self.sourceLock unlock];
    if (source) {
        dispatch_source_cancel(source);
        if (wasSuspended) {
            dispatch_resume(source);
        }
    }
}

- (void)resumeSocketReadSourceIfNeeded {
    [self.sourceLock lock];
    if (self.socketReadSource && self.socketReadSourceSuspended) {
        self.socketReadSourceSuspended = NO;
        dispatch_resume(self.socketReadSource);
    }
    [self.sourceLock unlock];
}

- (void)setOnSocketReadable:(nullable dispatch_block_t)handler {
    [self cancelSocketReadSource];
    self.wakeHandler = [handler copy];
    if (!handler || self.socket <= 0) { return; }
    dispatch_source_t source = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ,
                                                      (uintptr_t)self.socket,
                                                      0,
                                                      dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0));
    if (!source) { return; }
    __weak typeof(self) weakSelf = self;
    dispatch_block_t copied = [handler copy];
    dispatch_source_set_event_handler(source, ^{
        NSRemoteChannelSocketPair *strongSelf = weakSelf;
        if (!strongSelf) { return; }
        [strongSelf.sourceLock lock];
        if (strongSelf.socketReadSource == source && !strongSelf.socketReadSourceSuspended) {
            strongSelf.socketReadSourceSuspended = YES;
            dispatch_suspend(source);
        }
        [strongSelf.sourceLock unlock];
        copied();
    });
    [self.sourceLock lock];
    self.socketReadSource = source;
    self.socketReadSourceSuspended = NO;
    [self.sourceLock unlock];
    dispatch_resume(source);
}

- (void)unsafeCallNonblockingOperations {
    if (self.completed) { return; }
    if (![self seatbeltCheckPassed]) { return; }
    [self unsafeProcessReadWrite];
    if (!self.completed && self.pendingToChannel.length < kSocketPairMaxPendingBytes) {
        [self resumeSocketReadSourceIfNeeded];
    }
}

- (BOOL)flushPendingToChannel {
    while (self.pendingToChannel.length > 0) {
        long written = libssh2_channel_write(self.channel,
                                             self.pendingToChannel.bytes,
                                             self.pendingToChannel.length);
        if (written == LIBSSH2_ERROR_EAGAIN) {
            return YES;
        }
        if (written <= 0) {
            NSRLog(@"libssh2_channel_write returns failure %ld", written);
            self.completed = YES;
            return NO;
        }
        if ((NSUInteger)written >= self.pendingToChannel.length) {
            [self.pendingToChannel setLength:0];
        } else {
            [self.pendingToChannel replaceBytesInRange:NSMakeRange(0, (NSUInteger)written) withBytes:NULL length:0];
        }
    }
    return YES;
}

- (BOOL)flushPendingToSocket {
    while (self.pendingToSocket.length > 0) {
        ssize_t written = send(self.socket,
                               self.pendingToSocket.bytes,
                               self.pendingToSocket.length,
                               0);
        if (written < 0) {
            if (errno == EINTR) { continue; }
            if (errno == EAGAIN || errno == EWOULDBLOCK) {
                return YES;
            }
            self.completed = YES;
            return NO;
        }
        if (written == 0) {
            self.completed = YES;
            return NO;
        }
        if ((NSUInteger)written >= self.pendingToSocket.length) {
            [self.pendingToSocket setLength:0];
        } else {
            [self.pendingToSocket replaceBytesInRange:NSMakeRange(0, (NSUInteger)written) withBytes:NULL length:0];
        }
    }
    return YES;
}

- (void)unsafeProcessReadWrite {
    if (!_ioBuffer) {
        _ioBuffer = (char *)malloc(BUFFER_SIZE);
        if (!_ioBuffer) { return; }
    }
    self.hasPendingIO = NO;

    // 1. Local socket -> SSH channel (flush buffered bytes first, then drain socket)
    if (![self flushPendingToChannel]) { return; }
    NSUInteger sockDrained = 0;
    while (self.pendingToChannel.length == 0 && sockDrained < kSocketPairMaxDrainPerTick) {
        ssize_t len = recv(self.socket, _ioBuffer, BUFFER_SIZE, 0);
        if (len > 0) {
            sockDrained += (NSUInteger)len;
            ssize_t wr = 0;
            while (wr < len) {
                long i = libssh2_channel_write(self.channel, _ioBuffer + wr, (size_t)(len - wr));
                if (i == LIBSSH2_ERROR_EAGAIN) {
                    // Buffer remainder without blocking the shared TSEventLoop thread.
                    [self.pendingToChannel appendBytes:_ioBuffer + wr length:(NSUInteger)(len - wr)];
                    break;
                }
                if (i <= 0) {
                    NSRLog(@"libssh2_channel_write returns failure %ld", i);
                    self.completed = YES;
                    return;
                }
                wr += i;
            }
        } else if (len == 0 || (len < 0 && errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR)) {
            self.completed = YES;
            return;
        } else {
            break;
        }
    }
    if (sockDrained >= kSocketPairMaxDrainPerTick) {
        self.hasPendingIO = YES;
    }

    // 2. SSH channel -> Local socket (flush buffered bytes first, then drain channel)
    if (![self flushPendingToSocket]) { return; }
    NSUInteger chanDrained = 0;
    while (self.pendingToSocket.length == 0 && chanDrained < kSocketPairMaxDrainPerTick) {
        long len = libssh2_channel_read(self.channel, _ioBuffer, BUFFER_SIZE);
        if (len > 0) {
            chanDrained += (NSUInteger)len;
            long wr = 0;
            while (wr < len) {
                ssize_t i = send(self.socket, _ioBuffer + wr, (size_t)(len - wr), 0);
                if (i < 0) {
                    if (errno == EINTR) { continue; }
                    if (errno == EAGAIN || errno == EWOULDBLOCK) {
                        // Local socket buffer is temporarily full; keep the remainder
                        // instead of dropping an otherwise healthy tunnel.
                        [self.pendingToSocket appendBytes:_ioBuffer + wr length:(NSUInteger)(len - wr)];
                        break;
                    }
                    self.completed = YES;
                    return;
                }
                if (i == 0) {
                    self.completed = YES;
                    return;
                }
                wr += i;
            }
        } else if (len == LIBSSH2_ERROR_EAGAIN) {
            break;
        } else if (len == 0) {
            break;
        } else {
            NSRLog(@"libssh2_channel_read returns failure %ld", len);
            self.completed = YES;
            return;
        }
    }
    if (chanDrained >= kSocketPairMaxDrainPerTick) {
        self.hasPendingIO = YES;
    }

    // If local send() returned EAGAIN, re-wake shortly to drain the local socket
    // buffer without spinning synchronously.
    if (self.pendingToSocket.length > 0 && self.wakeHandler) {
        dispatch_block_t wake = self.wakeHandler;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_MSEC),
                       dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0), ^{
            wake();
        });
    }
}

- (void)setCompleted:(BOOL)completed {
    if (_completed != completed) {
        _completed = completed;
        [self unsafeDisconnectAndPrepareForRelease];
    }
}

- (BOOL)seatbeltCheckPassed {
    if (!self.channel) { self.completed = YES; return NO; }
    if (!self.socket) { self.completed = YES; return NO; }
    return YES;
}

- (BOOL)unsafeInsanityCheckAndReturnDidSuccess {
    do {
        if (self.completed) { break; }
        if (![self seatbeltCheckPassed]) { break; }
        if (libssh2_channel_eof(self.channel) && self.pendingToSocket.length == 0) { break; }
        return YES;
    } while (0);
    return NO;
}

- (void)unsafeDisconnectAndPrepareForRelease {
    if (!self.completed) { self.completed = YES; }
    [self cancelSocketReadSource];
    self.wakeHandler = nil;
    [self.pendingToChannel setLength:0];
    [self.pendingToSocket setLength:0];
    if (!self.channel) { return; }
    if (!self.socket) { return; }
    LIBSSH2_CHANNEL *channel = self.channel;
    [GenericNetworking destroyNativeSocket:self.socket];
    self.channel = NULL;
    self.socket = 0;
    LIBSSH2_CHANNEL_SHUTDOWN(channel);
}

@end
