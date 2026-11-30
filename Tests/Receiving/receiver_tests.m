#import <Foundation/Foundation.h>
#import <Security/Security.h>
#import <pthread.h>
#import <unistd.h>
#import <errno.h>

static int simulatedWriteError;
static ssize_t TestWrite(int fd, const void *bytes, size_t length) {
    if (simulatedWriteError != 0) {
        errno = simulatedWriteError;
        return -1;
    }
    return write(fd, bytes, length);
}

static NSString *testRunDirectory;
static NSString *testRootDirectory;
static NSArray *TestSearchDirectories(NSSearchPathDirectory directory, NSSearchPathDomainMask domain,
                                      BOOL expand) {
    NSString *name = directory == NSDocumentDirectory ? @"Documents"
                     : directory == NSCachesDirectory ? @"Caches"
                                                      : @"ApplicationSupport";
    return [NSArray arrayWithObject:[testRootDirectory stringByAppendingPathComponent:name]];
}
#define NSSearchPathForDirectoriesInDomains TestSearchDirectories
#import "ReceivedFileStore.m"
#define write TestWrite
#import "Receiver.m"
#undef write
#undef NSSearchPathForDirectoriesInDomains

static int checks, failures;
static void Check(BOOL condition, NSString *label) {
    checks++;
    printf("%s %s\n", condition ? "PASS" : "FAIL", [label UTF8String]);
    if (!condition) {
        failures++;
    }
}
static void Pump(void) {
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.002]];
}
@interface TestReceiver : Receiver {
  @public
    BOOL noSpace;
}
@end
@implementation TestReceiver
- (ReceiveResult)checkSpaceLocked:(unsigned long long)size {
    return noSpace ? ReceiveInsufficientSpace : ReceiveOK;
}
@end

static NSDictionary *Peer(void) {
    return @{
        @"protocol" : @"https",
        @"address" : @"192.0.2.10",
        @"fingerprint" : @"0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
    };
}
static NSDictionary *File(NSString *fileId, NSString *name, unsigned long long size, NSString *hash) {
    NSMutableDictionary *file = [NSMutableDictionary
        dictionaryWithObjectsAndKeys:fileId, @"id", name, @"fileName", @"application/octet-stream",
                                     @"fileType", @(size), @"size", nil];
    if (hash != nil) {
        [file setObject:hash forKey:@"sha256"];
    }
    return file;
}
static NSDictionary *Payload(NSDictionary *files) {
    return @{@"info" : @{@"alias" : @"Test sender"}, @"files" : files};
}
static NSDictionary *Request(Receiver *receiver, NSString *target, NSDictionary *payload,
                             NSDictionary *peer) {
    NSData *body = payload == nil ? [NSData data]
                                  : [NSJSONSerialization dataWithJSONObject:payload options:0 error:NULL];
    return [receiver receiveServer:nil
                 responseForMethod:@"POST"
                            target:target
                           headers:@{}
                              body:body
                              peer:peer];
}
static NSInteger Status(NSDictionary *response) {
    return [[response objectForKey:@"status"] integerValue];
}

static BOOL HasError(NSDictionary *response, NSInteger status, NSString *message) {
    NSData *body = [response objectForKey:@"body"];
    if (Status(response) != status || ![body length]) return NO;
    NSDictionary *payload = [NSJSONSerialization JSONObjectWithData:body options:0 error:NULL];
    return [payload isEqual:@{@"message" : message}];
}

@interface TestConnectionServer : NSObject {
    BOOL _open;
}
- (void)setOpen:(BOOL)value;
- (BOOL)isCurrentConnectionOpen;
@end
@implementation TestConnectionServer
- (id)init {
    if ((self = [super init])) {
        _open = YES;
    }
    return self;
}
- (void)setOpen:(BOOL)value {
    @synchronized(self) {
        _open = value;
    }
}
- (BOOL)isCurrentConnectionOpen {
    @synchronized(self) {
        return _open;
    }
}
@end

@interface PrepareTask : NSObject {
  @public
    Receiver *receiver;
    NSDictionary *payload, *peer, *response;
    NSCondition *lock;
    BOOL done;
    pthread_t thread;
    id server;
}
- (id)initWithReceiver:(Receiver *)value payload:(NSDictionary *)body peer:(NSDictionary *)origin;
- (id)initWithReceiver:(Receiver *)value
               payload:(NSDictionary *)body
                  peer:(NSDictionary *)origin
                server:(id)connectionServer;
- (void)run;
@end
static void *RunPrepare(void *object) {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    [(PrepareTask *)object run];
    [pool drain];
    return NULL;
}
@implementation PrepareTask
- (id)initWithReceiver:(Receiver *)value payload:(NSDictionary *)body peer:(NSDictionary *)origin {
    return [self initWithReceiver:value payload:body peer:origin server:nil];
}
- (id)initWithReceiver:(Receiver *)value
               payload:(NSDictionary *)body
                  peer:(NSDictionary *)origin
                server:(id)connectionServer {
    if ((self = [super init])) {
        receiver = [value retain];
        payload = [body copy];
        peer = [origin copy];
        lock = [[NSCondition alloc] init];
        server = [connectionServer retain];
        if (pthread_create(&thread, NULL, RunPrepare, self) != 0) {
            abort();
        }
    }
    return self;
}
- (void)run {
    NSData *body = [NSJSONSerialization dataWithJSONObject:payload options:0 error:NULL];
    NSDictionary *result = [receiver receiveServer:server
                                 responseForMethod:@"POST"
                                            target:@"/api/localsend/v2/prepare-upload"
                                           headers:@{}
                                              body:body
                                              peer:peer];
    [lock lock];
    response = [result retain];
    done = YES;
    [lock broadcast];
    [lock unlock];
}
- (void)dealloc {
    [receiver release];
    [payload release];
    [peer release];
    [response release];
    [lock release];
    [server release];
    [super dealloc];
}
@end
static NSDictionary *Pending(PrepareTask *task) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:2];
    NSDictionary *request;
    while ((request = [task->receiver pendingRequest]) == nil && [deadline timeIntervalSinceNow] > 0) {
        [task->lock lock];
        BOOL done = task->done;
        [task->lock unlock];
        if (done) {
            break;
        }
        Pump();
    }
    if (request == nil) {
        printf("FATAL: prepare did not become pending\n");
        exit(2);
    }
    return request;
}
static NSDictionary *Join(PrepareTask *task) {
    [task->lock lock];
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:2];
    while (!task->done && [task->lock waitUntilDate:deadline]) {
    }
    if (!task->done) {
        printf("FATAL: prepare worker did not finish\n");
        exit(2);
    }
    [task->lock unlock];
    pthread_join(task->thread, NULL);
    NSDictionary *result = [[task->response retain] autorelease];
    [task release];
    Pump();
    return result;
}
static NSDictionary *Accept(Receiver *receiver, NSDictionary *files) {
    PrepareTask *task = [[PrepareTask alloc] initWithReceiver:receiver payload:Payload(files) peer:Peer()];
    NSDictionary *pending = Pending(task);
    [receiver respondToRequest:[pending objectForKey:@"requestId"] accept:YES];
    NSDictionary *response = Join(task);
    if (Status(response) != 200) {
        printf("FATAL: acceptance returned %ld\n", (long)Status(response));
        exit(2);
    }
    return [NSJSONSerialization JSONObjectWithData:[response objectForKey:@"body"] options:0 error:NULL];
}
static NSString *Target(NSDictionary *session, NSString *fileId) {
    return [NSString stringWithFormat:@"/api/localsend/v2/upload?sessionId=%@&fileId=%@&token=%@",
                                      session[@"sessionId"], fileId, session[@"files"][fileId]];
}
static id Begin(Receiver *receiver, NSDictionary *session, NSString *fileId, NSString *length,
                ReceiveResult *result) {
    return [receiver receiveServer:nil
               beginUploadToTarget:Target(session, fileId)
                           headers:length ? @{@"content-length" : length} : @{}
                              peer:Peer()
                       result:result];
}
static NSString *Hash(NSData *data) {
    unsigned char hash[32];
    CC_SHA256([data bytes], (CC_LONG)[data length], hash);
    NSMutableString *value = [NSMutableString string];
    for (int i = 0; i < 32; i++) {
        [value appendFormat:@"%02x", hash[i]];
    }
    return value;
}
static NSUInteger StagedCount(void) {
    return [[[NSFileManager defaultManager]
        contentsOfDirectoryAtPath:[testRootDirectory
                                      stringByAppendingPathComponent:@"Caches/LocalSendIncoming"]
                            error:NULL] count];
}
static TestReceiver *MakeReceiver(NSString *suite) {
    testRootDirectory = [testRunDirectory stringByAppendingPathComponent:suite];
    [[NSFileManager defaultManager] removeItemAtPath:testRootDirectory error:NULL];
    TestReceiver *receiver = [[[TestReceiver alloc] init] autorelease];
    [receiver setLocalInfo:@{@"alias" : @"Receiver", @"fingerprint" : @"receiver"}];
    return receiver;
}

#if DIPOLSHARE_DEV_TESTING
static void CheckDeveloperErrorTests(void) {
    TestReceiver *receiver = MakeReceiver(@"developer-errors");
    NSDictionary *files = @{@"one" : File(@"one", @"test.txt", 3, nil)};
    NSDictionary *offer = Payload(files);
    NSString *prepare = @"/api/localsend/v2/prepare-upload";
    NSData *content = [@"abc" dataUsingEncoding:NSUTF8StringEncoding];

    [receiver setTestResult:ReceiveInsufficientSpace forStage:ReceiveTestOffer];
    Request(receiver, prepare, Payload(@{}), Peer());
    Check([receiver pendingErrorTest].stage == ReceiveTestOffer, @"invalid offer preserves armed test");
    Check(HasError(Request(receiver, prepare, offer, Peer()), 507, ReceiveInsufficientSpace.message) &&
          [receiver pendingErrorTest].stage == ReceiveTestOff && [receiver pendingRequest] == nil,
          @"test offer returns the selected error once, before approval");

    [receiver setTestResult:ReceiveStagingFailed forStage:ReceiveTestUploadStart];
    NSDictionary *session = Accept(receiver, files);
    ReceiveResult result;
    Begin(receiver, session, @"one", @"1", &result);
    Check(result.status == 400 && [receiver pendingErrorTest].stage == ReceiveTestUploadStart,
          @"invalid upload preserves armed start test");
    id upload = Begin(receiver, session, @"one", @"3", &result);
    Check(upload == nil && result.status == 507 && [result.message isEqual:ReceiveStagingFailed.message] &&
          [receiver pendingErrorTest].stage == ReceiveTestOff && StagedCount() == 0,
          @"test at upload start returns error and releases session");

    [receiver setTestResult:ReceiveIndexFailed forStage:ReceiveTestUploadFinish];
    session = Accept(receiver, files);
    upload = Begin(receiver, session, @"one", @"3", &result);
    [receiver receiveServer:nil upload:upload appendData:content];
    result = [receiver receiveServer:nil finishUpload:upload];
    Check(result.status == 507 && [result.message isEqual:ReceiveIndexFailed.message] &&
          [receiver pendingErrorTest].stage == ReceiveTestOff && ![[receiver receivedFiles] count] && !StagedCount(),
          @"test at completion cleans up without publishing a file");

    [receiver setTestResult:ReceiveChecksumMismatch forStage:ReceiveTestUploadFinish];
    session = Accept(receiver, files);
    upload = Begin(receiver, session, @"one", @"3", &result);
    [receiver receiveServer:nil upload:upload appendData:content];
    Check([receiver receiveServer:nil finishUpload:upload].status == 422 && !StagedCount(),
          @"simulated checksum mismatch allows a retry");
    [receiver setTestResult:ReceiveWriteFailed forStage:ReceiveTestUploadFinish];
    [receiver setTestResult:ReceiveOK forStage:ReceiveTestOff];
    upload = Begin(receiver, session, @"one", @"3", &result);
    [receiver receiveServer:nil upload:upload appendData:content];
    Check([receiver receiveServer:nil finishUpload:upload].status == 200 && [[receiver receivedFiles] count] == 1,
          @"retry succeeds after clearing a pending test");
}
#endif

int main(int argc, const char **argv) {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    if (argc != 2) {
        fprintf(stderr, "Usage: receiver_tests TEMPORARY_DIRECTORY\n");
        return 2;
    }
    testRunDirectory = [NSString stringWithUTF8String:argv[1]];
    TestReceiver *r = MakeReceiver(@"primary");
    NSDictionary *peer = Peer();
    ReceiveResult result;
    NSData *abc = [@"abc" dataUsingEncoding:NSUTF8StringEncoding];
    NSDictionary *files = @{@"one" : File(@"one", @"hello.txt", 3, nil)};
    PrepareTask *task = [[PrepareTask alloc] initWithReceiver:r payload:Payload(files) peer:peer];
    NSDictionary *pending = Pending(task);
    Check([pending[@"senderAlias"] isEqual:@"Test sender"] &&
              [pending[@"totalBytes"] unsignedLongLongValue] == 3,
          @"prepare exposes correct approval metadata");
    Check(Status(Request(r, @"/api/localsend/v2/prepare-upload", Payload(files), peer)) == 409,
          @"pending request occupies session slot");
    [r respondToRequest:@"stale-id" accept:YES];
    Check([r pendingRequest] != nil, @"stale approval cannot accept pending request");
    [r respondToRequest:pending[@"requestId"] accept:NO];
    Check(Status(Join(task)) == 403 && [r pendingRequest] == nil, @"decline returns403 and releases slot");

    NSDictionary *session = Accept(r, files);
    Check([session[@"sessionId"] length] == 64 && [session[@"files"][@"one"] length] == 64 &&
              ![session[@"sessionId"] isEqual:session[@"files"][@"one"]],
          @"independent random session and file tokens");
    Check(Status(Request(r, @"/api/localsend/v2/prepare-upload", Payload(files), peer)) == 409,
          @"accepted request occupies session slot");
    NSMutableDictionary *wrong = [[peer mutableCopy] autorelease];
    wrong[@"address"] = @"192.0.2.99";
    id upload = [r receiveServer:nil
             beginUploadToTarget:Target(session, @"one")
                         headers:@{}
                            peer:wrong
                     result:&result];
    Check(upload == nil && result.status == 403, @"wrong sender IP cannot upload");
    wrong[@"address"] = peer[@"address"];
    wrong[@"fingerprint"] = @"other";
    upload = [r receiveServer:nil
          beginUploadToTarget:Target(session, @"one")
                      headers:@{}
                         peer:wrong
                  result:&result];
    Check(upload == nil && result.status == 403, @"wrong certificate cannot upload");
    upload = [r receiveServer:nil
          beginUploadToTarget:[Target(session, @"one") stringByAppendingString:@"x"]
                      headers:@{}
                         peer:peer
                  result:&result];
    Check(upload == nil && result.status == 403, @"wrong token cannot upload");
    NSString *wrongSession =
        [Target(session, @"one") stringByReplacingOccurrencesOfString:session[@"sessionId"]
                                                           withString:@"wrong-session"];
    upload = [r receiveServer:nil beginUploadToTarget:wrongSession headers:@{} peer:peer result:&result];
    Check(upload == nil && result.status == 403, @"wrong session ID cannot upload");
    upload = [r receiveServer:nil
          beginUploadToTarget:[Target(session, @"one") stringByAppendingString:@"&fileId=one"]
                      headers:@{}
                         peer:peer
                  result:&result];
    Check(upload == nil && result.status == 400, @"duplicate query parameters rejected");
    upload = Begin(r, session, @"one", @"2", &result);
    Check(upload == nil && result.status == 400, @"mismatching Content-Length rejected before opening file");
    upload = [Begin(r, session, @"one", @"3", &result) retain];
    Check(upload != nil && result.status == 200 && StagedCount() == 1, @"authenticated upload begins staging");
    id duplicate = Begin(r, session, @"one", @"3", &result);
    Check(duplicate == nil && result.status == 409, @"simultaneous duplicate upload rejected");
    Check([r receiveServer:nil upload:upload appendData:[abc subdataWithRange:NSMakeRange(0, 1)]].status == 200 &&
              [r receiveServer:nil upload:upload appendData:[abc subdataWithRange:NSMakeRange(1, 2)]].status == 200,
          @"segmented body writes succeed");
    Check([r receiveServer:nil finishUpload:upload].status == 200, @"exact length file finishes");
    [upload release];
    NSDictionary *saved = [[r receivedFiles] lastObject];
    Check([[NSData dataWithContentsOfFile:saved[@"path"]] isEqual:abc] && StagedCount() == 0,
          @"saved content exact and staging cleaned");
    Check([r unseenReceivedFileCount] == 1, @"completed file is unseen until Received opens");
    upload = Begin(r, session, @"one", @"3", &result);
    Check(upload == nil && result.status == 403, @"completed session token cannot replay");
    TestReceiver *reopened = [[[TestReceiver alloc] init] autorelease];
    Check([[reopened receivedFiles] count] == 1 &&
              [[[reopened receivedFiles] lastObject][@"name"] isEqual:@"hello.txt"],
          @"received index and file survive receiver recreation");
    Check([reopened unseenReceivedFileCount] == 1, @"unseen badge count survives receiver recreation");
    Check([r markReceivedFilesSeen] && [r unseenReceivedFileCount] == 0,
          @"opening Received clears the unseen count");
    TestReceiver *seenAgain = [[[TestReceiver alloc] init] autorelease];
    Check([seenAgain unseenReceivedFileCount] == 0, @"seen state survives receiver recreation");

    NSArray *unsafe = @[
        @"../escape", @"/absolute", @"folder/file", @"folder\\file", @"..", @".hidden", @"C:drive",
        @"bad\nname"
    ];
    for (NSString *name in unsafe) {
        Check(Status(Request(r, @"/api/localsend/v2/prepare-upload",
                             Payload(@{@"one" : File(@"one", name, 0, nil)}), peer)) == 400,
              [@"unsafe filename rejected: "
                  stringByAppendingString:[name stringByReplacingOccurrencesOfString:@"\n"
                                                                          withString:@"\\n"]]);
    }
    NSDictionary *folder = Payload(@{@"one" : File(@"one", @"folder/file", 0, nil)});
    Check(HasError(Request(r, @"/api/localsend/v2/prepare-upload", folder, peer),
                   400, @"DipolShare can’t receive folders."), @"folder offer explains the restriction");
    NSDictionary *largeOffer = Payload(@{@"one" : File(@"one", @"x", 68719476737ULL, nil)});
    Check(HasError(Request(r, @"/api/localsend/v2/prepare-upload", largeOffer, peer),
                   400, @"Transfer exceeds 64 GiB."), @"oversized offer explains the transfer limit");
    NSMutableDictionary *badFile = [[File(@"one", @"x", 0, nil) mutableCopy] autorelease];
    for (id badSize in @[ @(-1), @0.5, @YES, @68719476737ULL, @"2" ]) {
        badFile[@"size"] = badSize;
        Check(Status(Request(r, @"/api/localsend/v2/prepare-upload", Payload(@{@"one" : badFile}), peer)) ==
                  400,
              [NSString stringWithFormat:@"invalid metadata size rejected: %@", badSize]);
    }
    Check(Status(Request(r, @"/api/localsend/v2/prepare-upload", Payload(@{}), peer)) == 400,
          @"empty offer rejected");
    Check(Status(Request(r, @"/api/localsend/v2/prepare-upload",
                         Payload(@{@"one" : File(@"one", @"x", 1, @"bad")}), peer)) == 400,
          @"malformed SHA256 rejected");
    wrong[@"protocol"] = @"http";
    Check(Status(Request(r, @"/api/localsend/v2/prepare-upload", Payload(files), wrong)) == 426,
          @"plaintext receive request rejected");

    session = Accept(r, @{@"one" : File(@"one", @"empty", 0, nil)});
    upload = [Begin(r, session, @"one", @"0", &result) retain];
    Check(upload != nil && [r receiveServer:nil finishUpload:upload].status == 200, @"zero-byte file completes");
    [upload release];

    session = Accept(r, files);
    upload = [Begin(r, session, @"one", @"3", &result) retain];
    [r receiveServer:nil upload:upload appendData:[NSData dataWithBytes:"ab" length:2]];
    Check([r receiveServer:nil finishUpload:upload].status == 400 && StagedCount() == 0,
          @"truncated body rejected and partial removed");
    [upload release];
    session = Accept(r, files);
    upload = [Begin(r, session, @"one", nil, &result) retain];
    Check([r receiveServer:nil upload:upload appendData:[NSData dataWithBytes:"abcd" length:4]].status == 400 &&
              StagedCount() == 0,
          @"oversized stream rejected and partial removed");
    [upload release];

    session = Accept(r, @{@"one" : File(@"one", @"hashed", 3, Hash(abc))});
    upload = [Begin(r, session, @"one", @"3", &result) retain];
    [r receiveServer:nil upload:upload appendData:[NSData dataWithBytes:"bad" length:3]];
    Check([r receiveServer:nil finishUpload:upload].status == 422 && StagedCount() == 0,
          @"SHA256 mismatch returns422 without saving");
    [upload release];
    upload = [Begin(r, session, @"one", @"3", &result) retain];
    Check(upload != nil && [r receiveServer:nil upload:upload appendData:abc].status == 200 &&
              [r receiveServer:nil finishUpload:upload].status == 200,
          @"checksum retry uses same credentials and succeeds");
    [upload release];
    session = Accept(r, @{@"one" : File(@"one", @"hashed-again", 3, Hash(abc))});
    BOOL mismatchRetries = YES;
    for (int i = 0; i < 3; i++) {
        upload = [Begin(r, session, @"one", @"3", &result) retain];
        mismatchRetries &= upload != nil;
        [r receiveServer:nil upload:upload appendData:[NSData dataWithBytes:"bad" length:3]];
        mismatchRetries &= [r receiveServer:nil finishUpload:upload].status == 422;
        [upload release];
    }
    Check(mismatchRetries && Begin(r, session, @"one", @"3", &result) == nil && StagedCount() == 0,
          @"checksum retry limit stops after three failures");

    task = [[PrepareTask alloc] initWithReceiver:r payload:Payload(files) peer:peer];
    Pending(task);
    Check(Status(Request(r, @"/api/localsend/v2/cancel", nil, peer)) == 200 && Status(Join(task)) == 403,
          @"pending sender can cancel without unknown session ID");
    task = [[PrepareTask alloc] initWithReceiver:r payload:Payload(files) peer:peer];
    Pending(task);
    Check(Status(Request(r, @"/api/localsend/v2/cancel?sessionId=wrong", nil, peer)) == 403 &&
              [r pendingRequest] != nil,
          @"wrong ID cannot cancel pending request");
    [r cancelCurrentTransfer];
    Check(Status(Join(task)) == 403, @"local cancellation releases pending worker");
    TestConnectionServer *connection = [[[TestConnectionServer alloc] init] autorelease];
    task = [[PrepareTask alloc] initWithReceiver:r payload:Payload(files) peer:peer server:connection];
    Pending(task);
    NSDate *disconnectedAt = [NSDate date];
    [connection setOpen:NO];
    Check(Status(Join(task)) == 403 && [r pendingRequest] == nil &&
              -[disconnectedAt timeIntervalSinceNow] < 2.0,
          @"abrupt sender EOF clears pending approval within two seconds");
    [connection setOpen:YES];
    PrepareTask *oldTask = [[PrepareTask alloc] initWithReceiver:r
                                                         payload:Payload(files)
                                                            peer:peer
                                                          server:connection];
    Pending(oldTask);
    [r cancelCurrentTransfer];
    [connection setOpen:NO];
    task = [[PrepareTask alloc] initWithReceiver:r payload:Payload(files) peer:peer];
    pending = Pending(task);
    NSString *replacementId = [[pending[@"requestId"] copy] autorelease];
    Check(Status(Join(oldTask)) == 403 &&
              [[[r pendingRequest] objectForKey:@"requestId"] isEqual:replacementId],
          @"aborted old prepare worker preserves replacement pending session");
    [r respondToRequest:replacementId accept:NO];
    Check(Status(Join(task)) == 403, @"replacement session responds normally after old EOF");
    session = Accept(r, files);
    upload = [Begin(r, session, @"one", @"3", &result) retain];
    [r receiveServer:nil upload:upload appendData:[NSData dataWithBytes:"a" length:1]];
    Check(Status(Request(r, @"/api/localsend/v2/cancel", nil, peer)) == 403,
          @"accepted session requires cancellation ID");
    NSString *cancel = [@"/api/localsend/v2/cancel?sessionId=" stringByAppendingString:session[@"sessionId"]];
    Check(Status(Request(r, cancel, nil, peer)) == 200 && StagedCount() == 0 &&
              [r receiveServer:nil upload:upload appendData:abc].status == 403,
          @"authenticated cancellation closes active upload");
    NSDictionary *newSession = Accept(r, files);
    [r receiveServer:nil abortUpload:upload];
    [upload release];
    upload = [Begin(r, newSession, @"one", @"3", &result) retain];
    Check(upload != nil, @"stale aborted worker cannot cancel newer session");
    [r cancelCurrentTransfer];
    [upload release];

    session = Accept(r, @{@"a" : File(@"a", @"same.txt", 3, nil), @"b" : File(@"b", @"same.txt", 3, nil)});
    id a = [Begin(r, session, @"a", @"3", &result) retain],
       b = [Begin(r, session, @"b", @"3", &result) retain];
    BOOL multi = a != nil && b != nil && [r receiveServer:nil upload:a appendData:abc].status == 200 &&
                 [r receiveServer:nil upload:b appendData:[NSData dataWithBytes:"def" length:3]].status == 200;
    multi &= [r receiveServer:nil finishUpload:b].status == 200;
    multi &= [r receiveServer:nil finishUpload:a].status == 200;
    NSArray *history = [r receivedFiles];
    Check(multi && ![history[0][@"path"] isEqual:history[1][@"path"]] &&
              [[NSData dataWithContentsOfFile:history[0][@"path"]] isEqual:abc] &&
              [[NSData dataWithContentsOfFile:history[1][@"path"]] isEqual:[NSData dataWithBytes:"def"
                                                                                          length:3]],
          @"concurrent same-name files saved separately with exact content");
    [a release];
    [b release];

    unsigned long long large = 4294967296ULL + 123;
    task = [[PrepareTask alloc] initWithReceiver:r
                                         payload:Payload(@{@"one" : File(@"one", @"large", large, nil)})
                                            peer:peer];
    pending = Pending(task);
    Check([pending[@"totalBytes"] unsignedLongLongValue] == large, @"metadata preserves sizes beyond32bit");
    [r respondToRequest:pending[@"requestId"] accept:YES];
    NSDictionary *response = Join(task);
    session = [NSJSONSerialization JSONObjectWithData:response[@"body"] options:0 error:NULL];
    upload = [Begin(r, session, @"one", [NSString stringWithFormat:@"%llu", large], &result) retain];
    Check(upload != nil && ((IncomingUpload *)upload)->expectedByteCount == large,
          @"upload expected-byte counter preserves64bit size");
    [r cancelCurrentTransfer];
    [upload release];

    r->noSpace = YES;
    Check(HasError(Request(r, @"/api/localsend/v2/prepare-upload", Payload(files), peer),
                   507, @"Receiver has insufficient space."),
          @"insufficient storage rejects offer");
    r->noSpace = NO;
    task = [[PrepareTask alloc] initWithReceiver:r payload:Payload(files) peer:peer];
    pending = Pending(task);
    r->noSpace = YES;
    [r respondToRequest:pending[@"requestId"] accept:YES];
    Check(HasError(Join(task), 507, @"Receiver has insufficient space."), @"storage rechecked at approval");
    r->noSpace = NO;
    session = Accept(r, files);
    r->noSpace = YES;
    Check(Begin(r, session, @"one", @"3", &result) == nil && result.status == 507 &&
              [result.message isEqual:@"Receiver has insufficient space."],
          @"storage rechecked before upload");
    r->noSpace = NO;
    [r cancelCurrentTransfer];
    session = Accept(r, files);
    upload = [Begin(r, session, @"one", @"3", &result) retain];
    [r stop];
    Check(StagedCount() == 0 && [r receiveServer:nil upload:upload appendData:abc].status == 403 &&
              Status(Request(r, @"/api/localsend/v2/prepare-upload", Payload(files), peer)) == 503,
          @"stop interrupts and cleans upload; rejects new offers");
    [upload release];
    NSUInteger preserved = [[r receivedFiles] count];
    Check(preserved == 5, @"cancel/failure/stop preserve all five completed files");

    r = MakeReceiver(@"write-failure");
    for (NSNumber *errorNumber in @[@(ENOSPC), @(EIO)]) {
        session = Accept(r, files);
        upload = [Begin(r, session, @"one", @"3", &result) retain];
        simulatedWriteError = [errorNumber intValue];
        result = [r receiveServer:nil upload:upload appendData:abc];
        simulatedWriteError = 0;
        if ([errorNumber intValue] == ENOSPC) {
            Check(result.status == 507 && [result.message isEqual:@"Receiver has insufficient space."],
                  @"disk full while writing reports storage failure");
        } else {
            Check(result.status == 500 && [result.message isEqual:@"Couldn’t write the file."],
                  @"I/O failure while writing reports write failure");
        }
        Check(StagedCount() == 0, @"failed write discards the partial file");
        [upload release];
    }

    r = MakeReceiver(@"storage-failure");
    session = Accept(r, files);
    upload = [Begin(r, session, @"one", @"3", &result) retain];
    [r receiveServer:nil upload:upload appendData:abc];
    [[NSFileManager defaultManager]
        removeItemAtPath:[testRootDirectory stringByAppendingPathComponent:@"Documents/Received"]
                   error:NULL];
    result = [r receiveServer:nil finishUpload:upload];
    Check(result.status == 507 && [result.message isEqual:@"Couldn’t save the file."] && [[r receivedFiles] count] == 0 &&
              StagedCount() == 0,
          @"destination disappearance fails cleanly without publishing file");
    [upload release];
    r = MakeReceiver(@"index-failure");
    session = Accept(r, files);
    upload = [Begin(r, session, @"one", @"3", &result) retain];
    [r receiveServer:nil upload:upload appendData:abc];
    [[NSFileManager defaultManager]
              createDirectoryAtPath:[testRootDirectory stringByAppendingPathComponent:
                                                           @"ApplicationSupport/LocalSendReceived.plist"]
        withIntermediateDirectories:NO
                         attributes:nil
                              error:NULL];
    result = [r receiveServer:nil finishUpload:upload];
    Check(result.status == 507 && [result.message isEqual:@"Couldn’t update the received-files list."] && [[r receivedFiles] count] == 0 &&
              StagedCount() == 0 &&
              [[[NSFileManager defaultManager]
                  contentsOfDirectoryAtPath:[testRootDirectory
                                                stringByAppendingPathComponent:@"Documents/Received"]
                                      error:NULL] count] == 0,
          @"index write failure rolls back new final file and staging");
    [upload release];
    r = MakeReceiver(@"startup-cleanup");
    NSString *orphan =
        [testRootDirectory stringByAppendingPathComponent:@"Caches/LocalSendIncoming/orphan.part"];
    [abc writeToFile:orphan atomically:NO];
    TestReceiver *cleaned = [[[TestReceiver alloc] init] autorelease];
    Check(cleaned != nil && StagedCount() == 0, @"startup cleans only app-owned abandoned staging files");

    // A three-photo offer has one approval, independent upload tokens, and
    // three persisted files even when two source filenames are identical.
    r = MakeReceiver(@"three-photos");
    NSData *photoA = [NSData dataWithBytes:"\xff\xd8\x01\xff\xd9" length:5];
    NSData *photoB = [NSData dataWithBytes:"\xff\xd8\x02\xff\xd9" length:5];
    NSData *photoC = [NSData dataWithBytes:"\x89PNG\r\n" length:6];
    NSDictionary *photoFiles = @{
        @"p1" : File(@"p1", @"IMG_0001.JPG", 5, Hash(photoA)),
        @"p2" : File(@"p2", @"IMG_0001.JPG", 5, Hash(photoB)),
        @"p3" : File(@"p3", @"IMG_0003.PNG", 6, Hash(photoC))
    };
    task = [[PrepareTask alloc] initWithReceiver:r payload:Payload(photoFiles) peer:peer];
    pending = Pending(task);
    Check([pending[@"files"] count] == 3 && [pending[@"totalBytes"] unsignedLongLongValue] == 16,
          @"three photos appear in one approval with correct total size");
    [r respondToRequest:pending[@"requestId"] accept:YES];
    session = [NSJSONSerialization JSONObjectWithData:[Join(task) objectForKey:@"body"] options:0 error:NULL];
    Check([session[@"files"] count] == 3 && ![session[@"files"][@"p1"] isEqual:session[@"files"][@"p2"]],
          @"three photos get independent upload tokens");
    NSArray *ids = @[ @"p1", @"p2", @"p3" ];
    NSArray *contents = @[ photoA, photoB, photoC ];
    BOOL allPhotos = YES;
    for (NSUInteger i = 0; i < [ids count]; i++) {
        NSString *photoId = ids[i];
        NSData *content = contents[i];
        upload = [Begin(r, session, photoId,
                        [NSString stringWithFormat:@"%lu", (unsigned long)[content length]], &result) retain];
        allPhotos &= upload != nil && result.status == 200;
        if (upload != nil) {
            allPhotos &= [r receiveServer:nil upload:upload appendData:content].status == 200;
            allPhotos &= [r receiveServer:nil finishUpload:upload].status == 200;
            [upload release];
        }
        if (i < 2) {
            allPhotos &= [[r receivedFiles] count] == i + 1;
        }
    }
    NSArray *received = [r receivedFiles];
    Check(allPhotos && [received count] == 3 && StagedCount() == 0 &&
              ![received[1][@"path"] isEqual:received[2][@"path"]] &&
              [[NSData dataWithContentsOfFile:received[2][@"path"]] isEqual:photoA] &&
              [[NSData dataWithContentsOfFile:received[1][@"path"]] isEqual:photoB] &&
              [[NSData dataWithContentsOfFile:received[0][@"path"]] isEqual:photoC],
          @"three original photo payloads persist separately with identical names allowed");
    TestReceiver *reloaded = [[[TestReceiver alloc] init] autorelease];
    Check([[reloaded receivedFiles] count] == 3, @"all three photos survive receiver restart");
    NSFileManager *manager = [NSFileManager defaultManager];
    NSString *deleteError = nil;
    NSString *firstPath = received[2][@"path"];
    NSArray *failedDeletes = [r deleteReceivedFilesAtPaths:@[firstPath, firstPath] errorMessage:&deleteError];
    Check([failedDeletes count] == 0 && deleteError == nil && [[r receivedFiles] count] == 2 &&
          ![manager fileExistsAtPath:firstPath] &&
          ![manager fileExistsAtPath:[firstPath stringByDeletingLastPathComponent]] &&
          [[NSData dataWithContentsOfFile:received[1][@"path"]] isEqual:photoB],
          @"deleting one duplicate-named file removes only that file and its empty folder");
    Check([r unseenReceivedFileCount] == 2, @"deletion updates the unseen count");
    TestReceiver *afterDelete = [[[TestReceiver alloc] init] autorelease];
    Check([[afterDelete receivedFiles] count] == 2, @"deletion persists across restart");
    NSString *outside = [testRootDirectory stringByAppendingPathComponent:@"outside.jpg"];
    [photoA writeToFile:outside atomically:YES];
    NSString *traversal = [testRootDirectory stringByAppendingPathComponent:@"Documents/Received/../../outside.jpg"];
    failedDeletes = [r deleteReceivedFilesAtPaths:@[outside, traversal] errorMessage:&deleteError];
    Check([failedDeletes count] == 2 && [[NSData dataWithContentsOfFile:outside] isEqual:photoA],
          @"unindexed and traversal paths cannot delete outside files");
    NSString *protectedPath = received[1][@"path"];
    NSString *protectedParent = [protectedPath stringByDeletingLastPathComponent];
    NSString *movedParent = [testRootDirectory stringByAppendingPathComponent:@"moved-photo"];
    [manager moveItemAtPath:protectedParent toPath:movedParent error:NULL];
    [manager createSymbolicLinkAtPath:protectedParent withDestinationPath:movedParent error:NULL];
    failedDeletes = [r deleteReceivedFilesAtPaths:@[protectedPath, received[0][@"path"]] errorMessage:&deleteError];
    Check([failedDeletes isEqualToArray:@[protectedPath]] && deleteError != nil &&
          [[r receivedFiles] count] == 1 &&
          [manager fileExistsAtPath:[movedParent stringByAppendingPathComponent:[protectedPath lastPathComponent]]] &&
          ![manager fileExistsAtPath:received[0][@"path"]],
          @"bulk deletion reports a blocked symlink parent while removing other selected files");
    [manager removeItemAtPath:protectedParent error:NULL];
    [manager moveItemAtPath:movedParent toPath:protectedParent error:NULL];
    session = Accept(r, files);
    upload = [Begin(r, session, @"one", @"3", &result) retain];
    failedDeletes = [r deleteReceivedFilesAtPaths:@[protectedPath] errorMessage:&deleteError];
    Check([failedDeletes count] == 0 && [[r receivedFiles] count] == 0 && StagedCount() == 1 &&
          [r receiveServer:nil upload:upload appendData:abc].status == 200 && [r receiveServer:nil finishUpload:upload].status == 200,
          @"deleting received files leaves an in-progress upload intact");
    [upload release];
    NSString *lastPath = [[[r receivedFiles] objectAtIndex:0] objectForKey:@"path"];
    [manager removeItemAtPath:lastPath error:NULL];
    failedDeletes = [r deleteReceivedFilesAtPaths:@[lastPath] errorMessage:&deleteError];
    Check([failedDeletes count] == 0 && [[r receivedFiles] count] == 0,
          @"deleting an already-missing file removes its stale list entry");
    Check([[r deleteReceivedFilesAtPaths:@[] errorMessage:&deleteError] count] == 0 && deleteError == nil,
          @"empty deletion is harmless");
    session = Accept(r, files);
    upload = [Begin(r, session, @"one", @"3", &result) retain];
    [r receiveServer:nil upload:upload appendData:abc];
    [r receiveServer:nil finishUpload:upload];
    [upload release];
    lastPath = [[[r receivedFiles] objectAtIndex:0] objectForKey:@"path"];
    [manager removeItemAtPath:lastPath error:NULL];
    [manager createDirectoryAtPath:lastPath withIntermediateDirectories:NO attributes:nil error:NULL];
    NSString *unexpectedChild = [lastPath stringByAppendingPathComponent:@"keep.txt"];
    [abc writeToFile:unexpectedChild atomically:YES];
    failedDeletes = [r deleteReceivedFilesAtPaths:@[lastPath] errorMessage:&deleteError];
    Check([failedDeletes count] == 1 && [manager fileExistsAtPath:unexpectedChild] && [[r receivedFiles] count] == 1,
          @"a file replaced by a directory is never recursively deleted");
    [manager removeItemAtPath:lastPath error:NULL];
    [abc writeToFile:lastPath atomically:YES];
    NSString *indexPath = [testRootDirectory stringByAppendingPathComponent:@"ApplicationSupport/LocalSendReceived.plist"];
    NSData *savedIndex = [NSData dataWithContentsOfFile:indexPath];
    [manager removeItemAtPath:indexPath error:NULL];
    [manager createDirectoryAtPath:indexPath withIntermediateDirectories:NO attributes:nil error:NULL];
    failedDeletes = [r deleteReceivedFilesAtPaths:@[lastPath] errorMessage:&deleteError];
    Check([failedDeletes count] == 0 && deleteError != nil && ![manager fileExistsAtPath:lastPath] &&
          [[r receivedFiles] count] == 0, @"index-write failure reports a warning after successful file deletion");
    [manager removeItemAtPath:indexPath error:NULL];
    [savedIndex writeToFile:indexPath atomically:YES];
    afterDelete = [[[TestReceiver alloc] init] autorelease];
    Check([[afterDelete receivedFiles] count] == 0 && [afterDelete unseenReceivedFileCount] == 0,
          @"stale persisted entries cannot resurrect deleted files on restart");
    Pump();
#if DIPOLSHARE_DEV_TESTING
    CheckDeveloperErrorTests();
#endif
    printf("RESULT %d checks, %d failures\n", checks, failures);
    [pool drain];
    return failures ? 1 : 0;
}
