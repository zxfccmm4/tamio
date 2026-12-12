//
//  NSRemoteEvent.m
//  
//
//  Created by Lakr Aream on 2022/2/5.
//

// TS: Thread Safe

#import "TSEventLoop.h"
#import "Constructor.h"
#import <stdatomic.h>

@interface TSEventLoop () {
    _Atomic(bool) _wakePending;
}

@property (nonatomic, nullable, strong) NSThread *associatedThread;
@property (nonatomic, nullable, strong) NSRunLoop *associatedRunLoop;
@property (nonatomic, nullable, strong) NSTimer *associatedTimer;
@property (nonatomic, nullable, strong) NSPort *associatedPort;
@property (nonatomic, nullable, weak) NSRemoteShell *parent;
@property (nonatomic, assign) BOOL loopDestroyed;
@property (nonatomic, assign) CFRunLoopRef associatedCFRunLoop;

@end

@implementation TSEventLoop

- (instancetype)initWithParent:(__weak NSRemoteShell*)parent {
    if (self = [super init]) {
        _parent = parent;
        _loopDestroyed = NO;
        _associatedCFRunLoop = NULL;
        atomic_init(&_wakePending, false);
        _associatedThread = [[NSThread alloc] initWithTarget:self
                                                    selector:@selector(associatedThreadHandler)
                                                      object:NULL];
        NSString *threadName = [[NSString alloc] initWithFormat:@"sb.moe.tamio.shell.%p", parent];
        [_associatedThread setName:threadName];
        NSRLog(@"opening thread %@", threadName);
        [_associatedThread start];
    }
    return self;
}

- (void)dealloc {
    NSRLog(@"TSEventLoop object at %p deallocating", self);
    [self destroyLoop];
    @synchronized (self) {
        if (_associatedCFRunLoop != NULL) {
            CFRelease(_associatedCFRunLoop);
            _associatedCFRunLoop = NULL;
        }
    }
}

- (BOOL)isLoopDestroyed {
    @synchronized (self) {
        return _loopDestroyed;
    }
}

- (void)explicitRequestHandle {
    bool expected = false;
    if (!atomic_compare_exchange_strong(&_wakePending, &expected, true)) {
        return;
    }
    NSPort *port = nil;
    @synchronized (self) {
        if (_loopDestroyed) {
            atomic_store(&_wakePending, false);
            return;
        }
        port = self.associatedPort;
    }
    if (!port) {
        // Thread has not finished attaching its port yet; it will run an
        // initial pass on startup so clear the flag so later wakeups fire.
        atomic_store(&_wakePending, false);
        return;
    }
    [port sendBeforeDate:[NSDate date]
              components:NULL
                    from:NULL
                reserved:NO];
}

- (void)associatedThreadHandler {
    @autoreleasepool {
        if ([self isLoopDestroyed]) {
            @synchronized (self) {
                self.associatedThread = nil;
            }
            return;
        }

        NSRunLoop *runLoop = [NSRunLoop currentRunLoop];
        CFRunLoopRef cfRunLoop = [runLoop getCFRunLoop];

        NSPort *port = [[NSPort alloc] init];
        port.delegate = self;
        [runLoop addPort:port forMode:NSRunLoopCommonModes];

        // Low-frequency housekeeping timer for keepalives and channel timeouts.
        // All active socket I/O and control requests wake the loop immediately
        // via dispatch sources and explicitRequestHandle instead of 10 Hz polling.
        NSTimer *timer = [[NSTimer alloc] initWithFireDate:[NSDate date]
                                                  interval:1.0
                                                    target:self
                                                  selector:@selector(associatedLoopHandler)
                                                  userInfo:NULL
                                                   repeats:YES];
        timer.tolerance = 0.2;
        [runLoop addTimer:timer forMode:NSRunLoopCommonModes];

        BOOL destroyedBeforeRun = NO;
        @synchronized (self) {
            if (_loopDestroyed) {
                destroyedBeforeRun = YES;
            } else {
                self.associatedRunLoop = runLoop;
                self.associatedPort = port;
                self.associatedTimer = timer;
                if (cfRunLoop != NULL) {
                    _associatedCFRunLoop = (CFRunLoopRef)CFRetain(cfRunLoop);
                }
            }
        }

        if (!destroyedBeforeRun) {
            // Drain any request enqueued while the thread was still booting.
            [self associatedLoopHandler];
            // Bound each pass instead of calling -[NSRunLoop run], which loops
            // forever even after CFRunLoopStop if any source or timer remains.
            while (![self isLoopDestroyed]) {
                @autoreleasepool {
                    CFRunLoopRunInMode(kCFRunLoopDefaultMode, 1.0, false);
                }
            }
        }

        // Invalidate the timer and port on the owning thread so CoreFoundation
        // removes both input sources cleanly before this thread exits.
        [timer invalidate];
        port.delegate = nil;
        [runLoop removePort:port forMode:NSRunLoopCommonModes];
        [port invalidate];

        @synchronized (self) {
            _loopDestroyed = YES;
            self.associatedTimer = nil;
            self.associatedPort = nil;
            self.associatedRunLoop = nil;
            self.associatedThread = nil;
            if (_associatedCFRunLoop != NULL) {
                CFRelease(_associatedCFRunLoop);
                _associatedCFRunLoop = NULL;
            }
        }
        NSRLog(@"thread %@ exiting", [[NSThread currentThread] name]);
    }
}

- (void)handleMachMessage:(void *)msg {
    // we don't care about the message, if received any, call handler
    [self associatedLoopHandler];
}

- (void)associatedLoopHandler {
    // Clear before servicing so any wakeup arriving while handleRequestsIfNeeded
    // is running triggers another pass instead of being coalesced away.
    atomic_store(&_wakePending, false);
    if ([self isLoopDestroyed]) {
        return;
    }
    NSRemoteShell *parent = self.parent;
    if (!parent) {
        [self destroyLoop];
        return;
    }
#if DEBUG
    NSString *name = [[NSThread currentThread] name];
    NSString *want = [[NSString alloc] initWithFormat:@"sb.moe.tamio.shell.%p", parent];
    if (![name isEqualToString:want]) {
        NSRLog(@"\n\n");
        NSRLog(@"[E] shell name mismatch");
        NSRLog(@"expect: %@", want);
        NSRLog(@" found: %@", name);
        NSRLog(@"\n\n");
    }
#endif
    [parent handleRequestsIfNeeded];
}

- (void)destroyLoop {
    CFRunLoopRef cfRunLoop = NULL;
    @synchronized (self) {
        if (!_loopDestroyed) {
            _loopDestroyed = YES;
        }
        if (_associatedCFRunLoop != NULL) {
            cfRunLoop = (CFRunLoopRef)CFRetain(_associatedCFRunLoop);
        }
    }
    if (cfRunLoop != NULL) {
        CFRunLoopStop(cfRunLoop);
        CFRunLoopWakeUp(cfRunLoop);
        CFRelease(cfRunLoop);
    }
}

@end
