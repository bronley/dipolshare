#import "ReceiverTestSupport.h"

void TestReceiverStorage(void);

static void TestOfferApprovalAndDecline(void) {
    TestReceiver *receiver = NewReceiver(__func__);
    PendingOffer *offer = [PendingOffer startOn:receiver files:SampleFiles() connection:nil];
    NSDictionary *pending = [offer waitForApprovalPrompt];
    Check([pending[@"senderAlias"] isEqual:@"Test sender"] &&
              [pending[@"totalBytes"] unsignedLongLongValue] == 3,
          @"prepare exposes correct approval metadata");
    Check(Status(PostOffer(receiver, SampleFiles())) == 409, @"pending request occupies session slot");
    [receiver respondToRequest:@"stale-id" accept:YES];
    Check([receiver pendingRequest] != nil, @"stale approval cannot accept pending request");
    __block BOOL sawLocalDecline = NO;
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    id declineObserver = [center
        addObserverForName:ReceiveProgressNotification
                    object:receiver
                     queue:nil
                usingBlock:^(NSNotification *note) {
                    sawLocalDecline |= [note.userInfo[@"status"] isEqual:@"You declined the transfer."];
                }];
    [receiver respondToRequest:pending[@"requestId"] accept:NO];
    Check(HasError([offer waitForResponse], 403, @"Recipient declined the transfer.") &&
              [receiver pendingRequest] == nil,
          @"decline tells the sender who declined and releases the session");
    DrainNotifications();
    [center removeObserver:declineObserver];
    Check(sawLocalDecline, @"decline shows the recipient their own decision");
}

static void CheckUploadRejected(Receiver *receiver, NSString *target, NSDictionary *sender, NSInteger status,
                                NSString *reason) {
    ReceiveResult result;
    id upload = [receiver receiveServer:nil
                    beginUploadToTarget:target
                                headers:@{}
                                   peer:sender
                                 result:&result];
    Check(!upload && result.status == status, reason);
}

static void TestUploadAuthorization(void) {
    TestReceiver *receiver = NewReceiver(__func__);
    NSDictionary *session = AcceptOffer(receiver, SampleFiles());
    Check([session[@"sessionId"] length] == 64 && [session[@"files"][@"one"] length] == 64 &&
              ![session[@"sessionId"] isEqual:session[@"files"][@"one"]],
          @"independent random session and file tokens");
    Check(Status(PostOffer(receiver, SampleFiles())) == 409, @"accepted request occupies session slot");

    NSString *target = UploadTarget(session, @"one");
    NSMutableDictionary *otherPeer = [Sender() mutableCopy];
    otherPeer[@"address"] = @"192.0.2.99";
    CheckUploadRejected(receiver, target, otherPeer, 403, @"wrong sender IP cannot upload");
    otherPeer[@"address"] = Sender()[@"address"];
    otherPeer[@"fingerprint"] = @"other";
    CheckUploadRejected(receiver, target, otherPeer, 403, @"wrong certificate cannot upload");
    [otherPeer release];

    NSString *wrongToken = [target stringByAppendingString:@"x"];
    CheckUploadRejected(receiver, wrongToken, Sender(), 403, @"wrong token cannot upload");
    NSString *wrongSession = [target stringByReplacingOccurrencesOfString:session[@"sessionId"]
                                                               withString:@"wrong-session"];
    CheckUploadRejected(receiver, wrongSession, Sender(), 403, @"wrong session ID cannot upload");
    NSString *duplicateFileId = [target stringByAppendingString:@"&fileId=one"];
    CheckUploadRejected(receiver, duplicateFileId, Sender(), 400, @"duplicate query parameters rejected");

    ReceiveResult result;
    id upload = BeginUpload(receiver, session, @"one", @"2", &result);
    Check(!upload && result.status == 400, @"mismatching Content-Length rejected before opening file");
    [receiver cancelCurrentTransfer];
}

static void TestCompletedUploadAndReadState(void) {
    TestReceiver *receiver = NewReceiver(__func__);
    ReceiveResult result;
    NSDictionary *session = AcceptOffer(receiver, SampleFiles());
    id upload = BeginUpload(receiver, session, @"one", @"3", &result);
    Check(upload != nil && result.status == 200 && StagedFileCount() == 1,
          @"authenticated upload begins staging");
    id duplicate = BeginUpload(receiver, session, @"one", @"3", &result);
    Check(duplicate == nil && result.status == 409, @"simultaneous duplicate upload rejected");
    Check(Append(receiver, upload, Bytes(@"a")).status == 200 &&
              Append(receiver, upload, Bytes(@"bc")).status == 200,
          @"segmented body writes succeed");
    Check(Finish(receiver, upload).status == 200, @"exact length file finishes");

    NSDictionary *saved = [[receiver receivedFiles] lastObject];
    Check([[NSData dataWithContentsOfFile:saved[@"path"]] isEqual:Bytes(@"abc")] && StagedFileCount() == 0,
          @"saved content exact and staging cleaned");
    Check([receiver unseenReceivedFileCount] == 1, @"completed file is unseen until Received opens");
    upload = BeginUpload(receiver, session, @"one", @"3", &result);
    Check(upload == nil && result.status == 403, @"completed session token cannot replay");
    TestReceiver *reopened = [[[TestReceiver alloc] init] autorelease];
    Check([[reopened receivedFiles] count] == 1 &&
              [[[reopened receivedFiles] lastObject][@"name"] isEqual:@"hello.txt"],
          @"received index and file survive receiver recreation");
    Check([reopened unseenReceivedFileCount] == 1, @"unseen badge count survives receiver recreation");
    Check([receiver markReceivedFilesSeen] && [receiver unseenReceivedFileCount] == 0,
          @"opening Received clears the unseen count");
    TestReceiver *seenAgain = [[[TestReceiver alloc] init] autorelease];
    Check([seenAgain unseenReceivedFileCount] == 0, @"seen state survives receiver recreation");
}

static void TestInvalidOffers(void) {
    TestReceiver *receiver = NewReceiver(__func__);
    NSArray *unsafe = @[
        @"../escape", @"/absolute", @"folder/file", @"folder\\file", @"..", @".hidden", @"C:drive",
        @"bad\nname"
    ];
    for (NSString *name in unsafe) {
        NSDictionary *files = @{@"one" : File(@"one", name, 0, nil)};
        Check(Status(PostOffer(receiver, files)) == 400,
              [NSString stringWithFormat:@"rejects invalid file name %@",
                                         [name stringByReplacingOccurrencesOfString:@"\n"
                                                                         withString:@"\\n"]]);
    }

    NSDictionary *folder = @{@"one" : File(@"one", @"folder/file", 0, nil)};
    Check(HasError(PostOffer(receiver, folder), 400, @"DipolShare can’t receive folders."),
          @"folder offer explains the restriction");
    NSDictionary *oversized = @{@"one" : File(@"one", @"x", 68719476737ULL, nil)};
    Check(HasError(PostOffer(receiver, oversized), 400, @"Transfer exceeds 64 GiB."),
          @"oversized offer explains the transfer limit");

    NSMutableDictionary *badFile = [[File(@"one", @"x", 0, nil) mutableCopy] autorelease];
    for (id badSize in @[ @(-1), @0.5, @YES, @68719476737ULL, @"2" ]) {
        badFile[@"size"] = badSize;
        Check(Status(PostOffer(receiver, @{@"one" : badFile})) == 400,
              [NSString stringWithFormat:@"rejects invalid file size %@", badSize]);
    }
    Check(Status(PostOffer(receiver, @{})) == 400, @"empty offer rejected");
    NSDictionary *invalidHash = @{@"one" : File(@"one", @"x", 1, @"bad")};
    Check(Status(PostOffer(receiver, invalidHash)) == 400, @"malformed SHA256 rejected");

    NSMutableDictionary *plaintextPeer = [Sender() mutableCopy];
    plaintextPeer[@"protocol"] = @"http";
    NSDictionary *response = PostOfferFrom(receiver, SampleFiles(), plaintextPeer);
    Check(Status(response) == 426, @"plaintext receive request rejected");
    [plaintextPeer release];
}

static void TestUploadLength(void) {
    TestReceiver *receiver = NewReceiver(__func__);
    ReceiveResult result;
    NSDictionary *session = AcceptOffer(receiver, @{@"one" : File(@"one", @"empty", 0, nil)});
    id upload = BeginUpload(receiver, session, @"one", @"0", &result);
    Check(upload != nil && Finish(receiver, upload).status == 200, @"zero-byte file completes");

    session = AcceptOffer(receiver, SampleFiles());
    upload = BeginUpload(receiver, session, @"one", @"3", &result);
    Append(receiver, upload, Bytes(@"ab"));
    Check(Finish(receiver, upload).status == 400 && StagedFileCount() == 0,
          @"truncated body rejected and partial removed");

    session = AcceptOffer(receiver, SampleFiles());
    upload = BeginUpload(receiver, session, @"one", nil, &result);
    Check(Append(receiver, upload, Bytes(@"abcd")).status == 400 && StagedFileCount() == 0,
          @"oversized stream rejected and partial removed");
}

static void TestChecksumRetries(void) {
    TestReceiver *receiver = NewReceiver(__func__);
    ReceiveResult result;
    NSDictionary *session =
        AcceptOffer(receiver, @{@"one" : File(@"one", @"hashed", 3, SHA256(Bytes(@"abc")))});
    id upload = BeginUpload(receiver, session, @"one", @"3", &result);
    Append(receiver, upload, Bytes(@"bad"));
    Check(Finish(receiver, upload).status == 422 && StagedFileCount() == 0,
          @"SHA256 mismatch returns 422 without saving");

    upload = BeginUpload(receiver, session, @"one", @"3", &result);
    Check(upload != nil && Append(receiver, upload, Bytes(@"abc")).status == 200 &&
              Finish(receiver, upload).status == 200,
          @"checksum retry uses same credentials and succeeds");

    session = AcceptOffer(receiver, @{@"one" : File(@"one", @"hashed-again", 3, SHA256(Bytes(@"abc")))});
    for (NSUInteger attempt = 1; attempt <= 3; attempt++) {
        upload = BeginUpload(receiver, session, @"one", @"3", &result);
        Check(upload != nil, @"receiver accepts a checksum retry");
        if (!upload) {
            return;
        }
        Append(receiver, upload, Bytes(@"bad"));
        Check(Finish(receiver, upload).status == 422, @"checksum mismatch rejects the file");
    }
    id fourthAttempt = BeginUpload(receiver, session, @"one", @"3", &result);
    Check(!fourthAttempt && StagedFileCount() == 0, @"three checksum failures close the session");
}

static void TestPendingCancellation(void) {
    TestReceiver *receiver = NewReceiver(__func__);
    PendingOffer *offer = [PendingOffer startOn:receiver files:SampleFiles() connection:nil];
    [offer waitForApprovalPrompt];
    Check(Status(CancelOffer(receiver, nil)) == 200,
          @"sender can cancel a pending offer without a session ID");
    Check(Status([offer waitForResponse]) == 403, @"cancelled offer releases the waiting sender");
    offer = [PendingOffer startOn:receiver files:SampleFiles() connection:nil];
    [offer waitForApprovalPrompt];
    Check(Status(CancelOffer(receiver, @"wrong")) == 403 && [receiver pendingRequest] != nil,
          @"wrong ID cannot cancel pending request");
    [receiver cancelCurrentTransfer];
    Check(Status([offer waitForResponse]) == 403, @"local cancellation releases pending worker");
}

static void TestPeerDisconnectDuringApproval(void) {
    TestReceiver *receiver = NewReceiver(__func__);
    TestConnection *connection = [[[TestConnection alloc] init] autorelease];
    PendingOffer *offer = [PendingOffer startOn:receiver files:SampleFiles() connection:connection];
    [offer waitForApprovalPrompt];
    NSDate *disconnectedAt = [NSDate date];
    [connection setOpen:NO];
    Check(Status([offer waitForResponse]) == 403 && [receiver pendingRequest] == nil &&
              -[disconnectedAt timeIntervalSinceNow] < 2.0,
          @"abrupt sender EOF clears pending approval within two seconds");
    [connection setOpen:YES];
    PendingOffer *previousOffer = [PendingOffer startOn:receiver files:SampleFiles() connection:connection];
    [previousOffer waitForApprovalPrompt];
    [receiver cancelCurrentTransfer];
    [connection setOpen:NO];
    offer = [PendingOffer startOn:receiver files:SampleFiles() connection:nil];
    NSDictionary *pending = [offer waitForApprovalPrompt];
    NSString *replacementId = pending[@"requestId"];
    Check(Status([previousOffer waitForResponse]) == 403 &&
              [[[receiver pendingRequest] objectForKey:@"requestId"] isEqual:replacementId],
          @"aborted old prepare worker preserves replacement pending session");
    [receiver respondToRequest:replacementId accept:NO];
    Check(Status([offer waitForResponse]) == 403, @"replacement session responds normally after old EOF");
}

static void TestCancellationDuringUpload(void) {
    TestReceiver *receiver = NewReceiver(__func__);
    ReceiveResult result;
    NSDictionary *session = AcceptOffer(receiver, SampleFiles());
    id upload = BeginUpload(receiver, session, @"one", @"3", &result);
    Append(receiver, upload, Bytes(@"a"));
    Check(Status(CancelOffer(receiver, nil)) == 403, @"accepted session requires cancellation ID");
    Check(Status(CancelOffer(receiver, session[@"sessionId"])) == 200 && StagedFileCount() == 0 &&
              Append(receiver, upload, Bytes(@"abc")).status == 403,
          @"authenticated cancellation closes active upload");
    NSDictionary *newSession = AcceptOffer(receiver, SampleFiles());
    [receiver receiveServer:nil abortUpload:upload];

    upload = BeginUpload(receiver, newSession, @"one", @"3", &result);
    Check(upload != nil, @"stale aborted worker cannot cancel newer session");
    [receiver cancelCurrentTransfer];
}

static void TestConcurrentFilesWithSameName(void) {
    TestReceiver *receiver = NewReceiver(__func__);
    NSDictionary *files = @{@"a" : File(@"a", @"same.txt", 3, nil), @"b" : File(@"b", @"same.txt", 3, nil)};
    NSDictionary *session = AcceptOffer(receiver, files);
    ReceiveResult result;
    id first = BeginUpload(receiver, session, @"a", @"3", &result);
    id second = BeginUpload(receiver, session, @"b", @"3", &result);
    Check(first && second, @"both uploads can be active");
    Check(Append(receiver, first, Bytes(@"abc")).status == 200, @"first upload accepts its bytes");
    Check(Append(receiver, second, Bytes(@"def")).status == 200, @"second upload accepts its bytes");
    Check(Finish(receiver, second).status == 200, @"second upload can finish first");
    Check(Finish(receiver, first).status == 200, @"first upload can finish second");

    NSArray *history = [receiver receivedFiles];
    Check(history.count == 2, @"both duplicate names appear in history");
    if (history.count != 2) {
        return;
    }
    NSString *firstPath = history[0][@"path"];
    NSString *secondPath = history[1][@"path"];
    Check(![firstPath isEqual:secondPath] &&
              [[NSData dataWithContentsOfFile:firstPath] isEqual:Bytes(@"abc")] &&
              [[NSData dataWithContentsOfFile:secondPath] isEqual:Bytes(@"def")],
          @"concurrent same-name files saved separately with exact content");
}

static void TestLargeFileSizes(void) {
    TestReceiver *receiver = NewReceiver(__func__);
    ReceiveResult result;
    unsigned long long large = 4294967296ULL + 123;
    PendingOffer *offer = [PendingOffer startOn:receiver
                                          files:@{@"one" : File(@"one", @"large", large, nil)}
                                     connection:nil];
    NSDictionary *pending = [offer waitForApprovalPrompt];
    Check([pending[@"totalBytes"] unsignedLongLongValue] == large,
          @"metadata preserves sizes beyond 32 bits");
    [receiver respondToRequest:pending[@"requestId"] accept:YES];
    NSDictionary *response = [offer waitForResponse];
    NSDictionary *session = [NSJSONSerialization JSONObjectWithData:response[@"body"] options:0 error:NULL];
    id upload = BeginUpload(receiver, session, @"one", [NSString stringWithFormat:@"%llu", large], &result);
    Check(upload != nil && ExpectedUploadBytes(upload) == large,
          @"upload expected-byte counter preserves the 64-bit size");
    [receiver cancelCurrentTransfer];
}

static void TestFreeSpaceChecks(void) {
    TestReceiver *receiver = NewReceiver(__func__);
    ReceiveResult result;
    receiver.noSpace = YES;
    Check(HasError(PostOffer(receiver, SampleFiles()), 507, @"Receiver has insufficient space."),
          @"insufficient storage rejects offer");
    receiver.noSpace = NO;
    PendingOffer *offer = [PendingOffer startOn:receiver files:SampleFiles() connection:nil];
    NSDictionary *pending = [offer waitForApprovalPrompt];
    receiver.noSpace = YES;
    [receiver respondToRequest:pending[@"requestId"] accept:YES];
    Check(HasError([offer waitForResponse], 507, @"Receiver has insufficient space."),
          @"storage rechecked at approval");
    receiver.noSpace = NO;
    NSDictionary *session = AcceptOffer(receiver, SampleFiles());
    receiver.noSpace = YES;
    Check(BeginUpload(receiver, session, @"one", @"3", &result) == nil && result.status == 507 &&
              [result.message isEqual:@"Receiver has insufficient space."],
          @"storage rechecked before upload");
    receiver.noSpace = NO;
    [receiver cancelCurrentTransfer];
}

static void TestStopPreservesCompletedFiles(void) {
    TestReceiver *receiver = NewReceiver(__func__);
    NSMutableArray *completed = [NSMutableArray array];
    for (NSUInteger i = 0; i < 5; i++) {
        [completed addObject:SaveSampleFile(receiver, @"abc")];
    }

    id cancelled = StartSampleUpload(receiver);
    Append(receiver, cancelled, Bytes(@"a"));
    [receiver cancelCurrentTransfer];
    id incomplete = StartSampleUpload(receiver);
    Finish(receiver, incomplete);
    id upload = StartSampleUpload(receiver);
    [receiver stop];
    Check(
        StagedFileCount() == 0 && Append(receiver, upload, Bytes(@"abc")).status == 403 &&
            HasError(PostOffer(receiver, SampleFiles()), 503, @"Receiving is disabled on the other device."),
        @"stop interrupts and cleans upload; rejects new offers");

    NSArray *savedPaths = [[receiver receivedFiles] valueForKey:@"path"];
    Check(savedPaths.count == completed.count &&
              [[NSSet setWithArray:savedPaths] isEqual:[NSSet setWithArray:completed]],
          @"cancel, failure and stop preserve all five completed files");
}

#if DIPOLSHARE_DEV_TESTING
static void CheckDeveloperErrorTests(void) {
    TestReceiver *receiver = NewReceiver(__func__);
    NSDictionary *files = @{@"one" : File(@"one", @"test.txt", 3, nil)};
    NSData *content = [@"abc" dataUsingEncoding:NSUTF8StringEncoding];

    __block BOOL sawLocalStorageError = NO;
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    id observer = [center addObserverForName:ReceiveProgressNotification
                                      object:receiver
                                       queue:nil
                                  usingBlock:^(NSNotification *note) {
                                      sawLocalStorageError |= [note.userInfo[@"status"]
                                          isEqual:@"Not enough space on this device."];
                                  }];
    [receiver setTestResult:ReceiveInsufficientSpace forStage:ReceiveTestOffer];
    PostOffer(receiver, @{});
    Check([receiver pendingErrorTest].stage == ReceiveTestOffer, @"invalid offer preserves armed test");
    Check(HasError(PostOffer(receiver, files), 507, ReceiveInsufficientSpace.message) &&
              [receiver pendingErrorTest].stage == ReceiveTestOff && [receiver pendingRequest] == nil,
          @"test offer returns the selected error once, before approval");

    DrainNotifications();
    [center removeObserver:observer];
    Check(sawLocalStorageError, @"receiver sees local wording for the sender’s 507");

    [receiver setTestResult:ReceiveStagingFailed forStage:ReceiveTestUploadStart];
    NSDictionary *session = AcceptOffer(receiver, SampleFiles());
    ReceiveResult result;
    BeginUpload(receiver, session, @"one", @"1", &result);
    Check(result.status == 400 && [receiver pendingErrorTest].stage == ReceiveTestUploadStart,
          @"invalid upload preserves armed start test");
    id upload = BeginUpload(receiver, session, @"one", @"3", &result);
    Check(upload == nil && result.status == 507 && [result.message isEqual:ReceiveStagingFailed.message] &&
              [receiver pendingErrorTest].stage == ReceiveTestOff && StagedFileCount() == 0,
          @"test at upload start returns error and releases session");

    [receiver setTestResult:ReceiveIndexFailed forStage:ReceiveTestUploadFinish];
    session = AcceptOffer(receiver, SampleFiles());
    upload = BeginUpload(receiver, session, @"one", @"3", &result);
    Append(receiver, upload, content);
    result = Finish(receiver, upload);
    Check(result.status == 507 && [result.message isEqual:ReceiveIndexFailed.message] &&
              [receiver pendingErrorTest].stage == ReceiveTestOff && !receiver.receivedFiles.count &&
              !StagedFileCount(),
          @"test at completion cleans up without publishing a file");

    [receiver setTestResult:ReceiveChecksumMismatch forStage:ReceiveTestUploadFinish];
    session = AcceptOffer(receiver, SampleFiles());
    upload = BeginUpload(receiver, session, @"one", @"3", &result);
    Append(receiver, upload, content);
    Check(Finish(receiver, upload).status == 422 && !StagedFileCount(),
          @"simulated checksum mismatch allows a retry");
    [receiver setTestResult:ReceiveWriteFailed forStage:ReceiveTestUploadFinish];
    [receiver setTestResult:ReceiveOK forStage:ReceiveTestOff];
    upload = BeginUpload(receiver, session, @"one", @"3", &result);
    Append(receiver, upload, content);
    Check(Finish(receiver, upload).status == 200 && receiver.receivedFiles.count == 1,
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

    TestOfferApprovalAndDecline();
    TestUploadAuthorization();
    TestCompletedUploadAndReadState();
    TestInvalidOffers();
    TestUploadLength();
    TestChecksumRetries();
    TestPendingCancellation();
    TestPeerDisconnectDuringApproval();
    TestCancellationDuringUpload();
    TestConcurrentFilesWithSameName();
    TestLargeFileSizes();
    TestFreeSpaceChecks();
    TestStopPreservesCompletedFiles();
    TestReceiverStorage();
#if DIPOLSHARE_DEV_TESTING
    CheckDeveloperErrorTests();
#endif
    int status = ReportTestResults();
    [pool drain];
    return status;
}
