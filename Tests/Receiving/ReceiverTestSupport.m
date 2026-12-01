#import <Foundation/Foundation.h>
#import <Security/Security.h>
#import <pthread.h>
#import <unistd.h>
#import <errno.h>

int simulatedWriteError;
static ssize_t TestWrite(int fd, const void *bytes, size_t length) {
    if (simulatedWriteError != 0) {
        errno = simulatedWriteError;
        return -1;
    }
    return write(fd, bytes, length);
}

NSString *testRunDirectory;
static NSString *testRootDirectory;
static NSArray *TestSearchDirectories(NSSearchPathDirectory directory, NSSearchPathDomainMask domain,
                                      BOOL expand) {
    NSString *name = directory == NSDocumentDirectory ? @"Documents"
                     : directory == NSCachesDirectory ? @"Caches"
                                                      : @"ApplicationSupport";
    return [NSArray arrayWithObject:[testRootDirectory stringByAppendingPathComponent:name]];
}
// Redirect only the production file-store and receiver calls compiled into this test binary.
#define NSSearchPathForDirectoriesInDomains TestSearchDirectories
#import "ReceivedFileStore.m"
#define write TestWrite
#import "Receiver.m"
#undef write
#undef NSSearchPathForDirectoriesInDomains
#import "ReceiverTestSupport.h"

void DrainNotifications(void) {
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.002]];
}
@implementation TestReceiver
- (ReceiveResult)checkSpaceLocked:(unsigned long long)size {
    return self.noSpace ? ReceiveInsufficientSpace : ReceiveOK;
}
@end

@implementation TestConnection
- (id)init {
    if ((self = [super init])) {
        self.open = YES;
    }
    return self;
}
@end

@interface PendingOffer () {
    Receiver *_receiver;
    NSDictionary *_files;
    TestConnection *_connection;
    NSDictionary *_response;
    NSCondition *_completion;
    pthread_t _worker;
}
- (void)sendRequest;
@end

static void *SendOfferOnWorker(void *context) {
    @autoreleasepool {
        [(PendingOffer *)context sendRequest];
    }
    return NULL;
}

NSDictionary *Sender(void) {
    return @{
        @"protocol" : @"https",
        @"address" : @"192.0.2.10",
        @"fingerprint" : @"0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
    };
}
NSDictionary *File(NSString *fileId, NSString *name, unsigned long long size, NSString *hash) {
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
static NSDictionary *Post(Receiver *receiver, NSString *target, NSDictionary *payload, NSDictionary *peer,
                          TestConnection *connection) {
    NSData *body = payload == nil ? [NSData data]
                                  : [NSJSONSerialization dataWithJSONObject:payload options:0 error:NULL];
    return [receiver receiveServer:(ReceiveServer *)connection
                 responseForMethod:@"POST"
                            target:target
                           headers:@{}
                              body:body
                              peer:peer];
}

NSDictionary *PostOfferFrom(Receiver *receiver, NSDictionary *files, NSDictionary *peer) {
    return Post(receiver, @"/api/localsend/v2/prepare-upload", Payload(files), peer, nil);
}

NSDictionary *PostOffer(Receiver *receiver, NSDictionary *files) {
    return PostOfferFrom(receiver, files, Sender());
}

NSDictionary *CancelOffer(Receiver *receiver, NSString *sessionId) {
    NSString *target = @"/api/localsend/v2/cancel";
    if (sessionId) {
        target = [target stringByAppendingFormat:@"?sessionId=%@", sessionId];
    }
    return Post(receiver, target, nil, Sender(), nil);
}

@implementation PendingOffer
+ (instancetype)startOn:(Receiver *)receiver
                  files:(NSDictionary *)files
             connection:(TestConnection *)connection {
    PendingOffer *offer = [[[self alloc] init] autorelease];
    offer->_receiver = [receiver retain];
    offer->_files = [files copy];
    offer->_connection = [connection retain];
    offer->_completion = [[NSCondition alloc] init];
    if (pthread_create(&offer->_worker, NULL, SendOfferOnWorker, offer) != 0) {
        abort();
    }
    return offer;
}

- (void)sendRequest {
    NSDictionary *response =
        Post(_receiver, @"/api/localsend/v2/prepare-upload", Payload(_files), Sender(), _connection);
    [_completion lock];
    _response = [response retain];
    [_completion broadcast];
    [_completion unlock];
}

- (NSDictionary *)waitForApprovalPrompt {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:2];
    while ([deadline timeIntervalSinceNow] > 0) {
        NSDictionary *request = [_receiver pendingRequest];
        if (request) {
            return request;
        }
        [_completion lock];
        BOOL finished = _response != nil;
        [_completion unlock];
        if (finished) {
            break;
        }
        DrainNotifications();
    }
    fprintf(stderr, "Offer did not reach the approval prompt\n");
    exit(2);
}

- (NSDictionary *)waitForResponse {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:2];
    [_completion lock];
    while (!_response && [_completion waitUntilDate:deadline]) {
    }
    BOOL finished = _response != nil;
    [_completion unlock];
    if (!finished) {
        fprintf(stderr, "Timed out waiting for the offer response\n");
        exit(2);
    }
    pthread_join(_worker, NULL);
    DrainNotifications();
    return _response;
}

- (void)dealloc {
    [_receiver release];
    [_files release];
    [_connection release];
    [_response release];
    [_completion release];
    [super dealloc];
}
@end

NSString *SHA256(NSData *data) {
    unsigned char hash[32];
    CC_SHA256([data bytes], (CC_LONG)[data length], hash);
    NSMutableString *value = [NSMutableString string];
    for (int i = 0; i < 32; i++) {
        [value appendFormat:@"%02x", hash[i]];
    }
    return value;
}
NSUInteger StagedFileCount(void) {
    return [[[NSFileManager defaultManager]
        contentsOfDirectoryAtPath:[testRootDirectory
                                      stringByAppendingPathComponent:@"Caches/LocalSendIncoming"]
                            error:NULL] count];
}
TestReceiver *NewReceiver(const char *scenario) {
    testRootDirectory = [testRunDirectory stringByAppendingPathComponent:@(scenario)];
    [[NSFileManager defaultManager] removeItemAtPath:testRootDirectory error:NULL];
    TestReceiver *receiver = [[[TestReceiver alloc] init] autorelease];
    [receiver setLocalInfo:@{@"alias" : @"Receiver", @"fingerprint" : @"receiver"}];
    return receiver;
}

NSString *FixturePath(NSString *relativePath) {
    return [testRootDirectory stringByAppendingPathComponent:relativePath];
}

unsigned long long ExpectedUploadBytes(id upload) {
    return ((IncomingUpload *)upload)->expectedByteCount;
}

static int checks, failures;
void Check(BOOL condition, NSString *label) {
    checks++;
    printf("%s %s\n", condition ? "PASS" : "FAIL", [label UTF8String]);
    if (!condition) {
        failures++;
    }
}

NSDictionary *SampleFiles(void) {
    return @{@"one" : File(@"one", @"hello.txt", 3, nil)};
}

NSData *Bytes(NSString *text) {
    return [text dataUsingEncoding:NSUTF8StringEncoding];
}

NSInteger Status(NSDictionary *response) {
    return [[response objectForKey:@"status"] integerValue];
}

BOOL HasError(NSDictionary *response, NSInteger status, NSString *message) {
    NSData *body = [response objectForKey:@"body"];
    if (Status(response) != status || ![body length]) {
        return NO;
    }
    NSDictionary *payload = [NSJSONSerialization JSONObjectWithData:body options:0 error:NULL];
    return [payload isEqual:@{@"message" : message}];
}

NSDictionary *AcceptOffer(Receiver *receiver, NSDictionary *files) {
    PendingOffer *offer = [PendingOffer startOn:receiver files:files connection:nil];
    NSDictionary *prompt = [offer waitForApprovalPrompt];
    [receiver respondToRequest:prompt[@"requestId"] accept:YES];
    NSDictionary *response = [offer waitForResponse];
    if (Status(response) != 200) {
        fprintf(stderr, "Expected the receiver to accept the test offer (HTTP %ld)\n",
                (long)Status(response));
        exit(2);
    }
    return [NSJSONSerialization JSONObjectWithData:response[@"body"] options:0 error:NULL];
}

NSString *UploadTarget(NSDictionary *session, NSString *fileId) {
    return [NSString stringWithFormat:@"/api/localsend/v2/upload?sessionId=%@&fileId=%@&token=%@",
                                      session[@"sessionId"], fileId, session[@"files"][fileId]];
}
id BeginUpload(Receiver *receiver, NSDictionary *session, NSString *fileId, NSString *length,
               ReceiveResult *result) {
    return [receiver receiveServer:nil
               beginUploadToTarget:UploadTarget(session, fileId)
                           headers:length ? @{@"content-length" : length} : @{}
                              peer:Sender()
                            result:result];
}

ReceiveResult Append(Receiver *receiver, id upload, NSData *bytes) {
    return [receiver receiveServer:nil upload:upload appendData:bytes];
}

ReceiveResult Finish(Receiver *receiver, id upload) {
    return [receiver receiveServer:nil finishUpload:upload];
}

id StartSampleUpload(Receiver *receiver) {
    NSDictionary *session = AcceptOffer(receiver, SampleFiles());
    ReceiveResult result;
    id upload = BeginUpload(receiver, session, @"one", @"3", &result);
    if (!upload) {
        fprintf(stderr, "Could not start the sample upload (HTTP %ld)\n", (long)result.status);
        exit(2);
    }
    return upload;
}

NSString *SaveSampleFile(Receiver *receiver, NSString *text) {
    NSData *content = Bytes(text);
    NSDictionary *session =
        AcceptOffer(receiver, @{@"one" : File(@"one", @"hello.txt", content.length, nil)});
    ReceiveResult result;
    id upload = BeginUpload(receiver, session, @"one", [@(content.length) stringValue], &result);
    if (!upload || Append(receiver, upload, content).status != 200 ||
        Finish(receiver, upload).status != 200) {
        fprintf(stderr, "Could not save the sample file\n");
        exit(2);
    }
    return [receiver receivedFiles][0][@"path"];
}

int ReportTestResults(void) {
    printf("RESULT %d checks, %d failures\n", checks, failures);
    return failures ? 1 : 0;
}
