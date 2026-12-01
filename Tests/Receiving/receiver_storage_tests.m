#import "ReceiverTestSupport.h"
#import <errno.h>

static void TestDiskWriteFailures(void) {
    TestReceiver *receiver = NewReceiver(__func__);
    ReceiveResult result;
    for (NSNumber *errorNumber in @[ @(ENOSPC), @(EIO) ]) {
        id upload = StartSampleUpload(receiver);
        simulatedWriteError = [errorNumber intValue];
        result = Append(receiver, upload, Bytes(@"abc"));
        simulatedWriteError = 0;
        if ([errorNumber intValue] == ENOSPC) {
            Check(result.status == 507 && [result.message isEqual:@"Receiver has insufficient space."],
                  @"disk full while writing reports storage failure");
        } else {
            Check(result.status == 500 && [result.message isEqual:@"Receiver couldn’t write the file."] &&
                      [ReceiveLocalMessage(result) isEqual:@"Couldn’t write the file."],
                  @"I/O failure while writing reports write failure");
        }
        Check(StagedFileCount() == 0, @"failed write discards the partial file");
    }
}

static void TestMissingDestination(void) {
    TestReceiver *receiver = NewReceiver(__func__);
    ReceiveResult result;
    id upload = StartSampleUpload(receiver);
    Append(receiver, upload, Bytes(@"abc"));
    [[NSFileManager defaultManager] removeItemAtPath:FixturePath(@"Documents/Received") error:NULL];
    result = Finish(receiver, upload);
    Check(result.status == 507 && [result.message isEqual:@"Receiver couldn’t save the file."] &&
              [ReceiveLocalMessage(result) isEqual:@"Couldn’t save the file."] &&
              receiver.receivedFiles.count == 0 && StagedFileCount() == 0,
          @"destination disappearance fails cleanly without publishing file");
}

static void TestIndexWriteRollback(void) {
    TestReceiver *receiver = NewReceiver(__func__);
    ReceiveResult result;
    id upload = StartSampleUpload(receiver);
    Append(receiver, upload, Bytes(@"abc"));
    [[NSFileManager defaultManager]
              createDirectoryAtPath:FixturePath(@"ApplicationSupport/LocalSendReceived.plist")
        withIntermediateDirectories:NO
                         attributes:nil
                              error:NULL];
    result = Finish(receiver, upload);
    Check(result.status == 507 &&
              [result.message isEqual:@"Receiver couldn’t update the received-files list."] &&
              [ReceiveLocalMessage(result) isEqual:@"Couldn’t update the received-files list."] &&
              receiver.receivedFiles.count == 0 && StagedFileCount() == 0 &&
              [[[NSFileManager defaultManager] contentsOfDirectoryAtPath:FixturePath(@"Documents/Received")
                                                                   error:NULL] count] == 0,
          @"index write failure rolls back new final file and staging");
}

static void TestStartupClearsStaging(void) {
    NewReceiver(__func__);
    NSString *orphan = FixturePath(@"Caches/LocalSendIncoming/orphan.part");
    [Bytes(@"abc") writeToFile:orphan atomically:NO];
    TestReceiver *cleaned = [[[TestReceiver alloc] init] autorelease];
    Check(cleaned != nil && StagedFileCount() == 0, @"startup cleans only app-owned abandoned staging files");
}

static void TestPhotoBatch(void) {
    TestReceiver *receiver = NewReceiver(__func__);
    ReceiveResult result;
    NSData *photoA = [NSData dataWithBytes:"\xff\xd8\x01\xff\xd9" length:5];
    NSData *photoB = [NSData dataWithBytes:"\xff\xd8\x02\xff\xd9" length:5];
    NSData *photoC = [NSData dataWithBytes:"\x89PNG\r\n" length:6];
    NSDictionary *photoFiles = @{
        @"p1" : File(@"p1", @"IMG_0001.JPG", 5, SHA256(photoA)),
        @"p2" : File(@"p2", @"IMG_0001.JPG", 5, SHA256(photoB)),
        @"p3" : File(@"p3", @"IMG_0003.PNG", 6, SHA256(photoC))
    };
    PendingOffer *offer = [PendingOffer startOn:receiver files:photoFiles connection:nil];
    NSDictionary *pending = [offer waitForApprovalPrompt];
    Check([pending[@"files"] count] == 3 && [pending[@"totalBytes"] unsignedLongLongValue] == 16,
          @"three photos appear in one approval with correct total size");
    [receiver respondToRequest:pending[@"requestId"] accept:YES];
    NSDictionary *session =
        [NSJSONSerialization JSONObjectWithData:[[offer waitForResponse] objectForKey:@"body"]
                                        options:0
                                          error:NULL];
    Check([session[@"files"] count] == 3 && ![session[@"files"][@"p1"] isEqual:session[@"files"][@"p2"]],
          @"three photos get independent upload tokens");
    NSArray *ids = @[ @"p1", @"p2", @"p3" ];
    NSArray *contents = @[ photoA, photoB, photoC ];
    for (NSUInteger i = 0; i < ids.count; i++) {
        NSData *content = contents[i];
        NSString *length = [@(content.length) stringValue];
        id upload = BeginUpload(receiver, session, ids[i], length, &result);
        Check(upload && result.status == 200, @"approved photo starts uploading");
        if (!upload) {
            return;
        }
        Check(Append(receiver, upload, content).status == 200, @"photo bytes accepted");
        Check(Finish(receiver, upload).status == 200, @"photo saved");
        Check(receiver.receivedFiles.count == i + 1, @"each photo appears in history as it finishes");
    }

    NSArray *received = receiver.receivedFiles;
    Check(received.count == 3 && StagedFileCount() == 0, @"batch publishes three photos and clears staging");
    if (received.count != 3) {
        return;
    }
    Check(![received[1][@"path"] isEqual:received[2][@"path"]], @"duplicate photo names get separate paths");
    NSArray *oldestFirst = [[received reverseObjectEnumerator] allObjects];
    for (NSUInteger i = 0; i < oldestFirst.count; i++) {
        NSData *saved = [NSData dataWithContentsOfFile:oldestFirst[i][@"path"]];
        Check([saved isEqual:contents[i]], [NSString stringWithFormat:@"saved bytes match photo %@", ids[i]]);
    }
    TestReceiver *reloaded = [[[TestReceiver alloc] init] autorelease];
    Check([[reloaded receivedFiles] count] == 3, @"all three photos survive receiver restart");
}

static void TestDeletingOneOfTwoIdenticalNames(void) {
    TestReceiver *receiver = NewReceiver(__func__);
    NSString *firstPath = SaveSampleFile(receiver, @"first");
    NSString *secondPath = SaveSampleFile(receiver, @"second");

    NSString *error = nil;
    NSArray *failures = [receiver deleteReceivedFilesAtPaths:@[ firstPath, firstPath ] errorMessage:&error];
    Check(!failures.count && !error, @"selecting the same file twice succeeds");
    NSFileManager *manager = [NSFileManager defaultManager];
    Check(![manager fileExistsAtPath:firstPath], @"selected file is removed");
    Check(![manager fileExistsAtPath:firstPath.stringByDeletingLastPathComponent],
          @"its empty folder is removed");
    Check([[NSData dataWithContentsOfFile:secondPath] isEqual:Bytes(@"second")],
          @"other file with the same name survives");
    Check(receiver.receivedFiles.count == 1 && receiver.unseenReceivedFileCount == 1,
          @"history and unseen count reflect deletion");

    TestReceiver *reopened = [[[TestReceiver alloc] init] autorelease];
    Check(reopened.receivedFiles.count == 1, @"deletion persists across restart");
}

static void TestDeletionRejectsOutsideAndSymlinkPaths(void) {
    TestReceiver *receiver = NewReceiver(__func__);
    NSString *outside = FixturePath(@"outside.jpg");
    [Bytes(@"outside") writeToFile:outside atomically:YES];
    NSString *traversal = FixturePath(@"Documents/Received/../../outside.jpg");
    NSString *error = nil;
    NSArray *failures = [receiver deleteReceivedFilesAtPaths:@[ outside, traversal ] errorMessage:&error];
    Check(failures.count == 2 && [[NSData dataWithContentsOfFile:outside] isEqual:Bytes(@"outside")],
          @"unindexed and traversal paths cannot delete outside files");

    NSString *protectedPath = SaveSampleFile(receiver, @"keep");
    NSString *ordinaryPath = SaveSampleFile(receiver, @"delete");
    NSString *parent = protectedPath.stringByDeletingLastPathComponent;
    NSString *movedParent = FixturePath(@"moved-photo");
    NSString *movedFile = [movedParent stringByAppendingPathComponent:protectedPath.lastPathComponent];
    NSFileManager *manager = [NSFileManager defaultManager];
    [manager moveItemAtPath:parent toPath:movedParent error:NULL];
    [manager createSymbolicLinkAtPath:parent withDestinationPath:movedParent error:NULL];

    failures = [receiver deleteReceivedFilesAtPaths:@[ protectedPath, ordinaryPath ] errorMessage:&error];
    Check([failures isEqual:@[ protectedPath ]] && error != nil, @"bulk delete reports the blocked symlink");
    Check([manager fileExistsAtPath:movedFile], @"file behind the symlink survives");
    Check(![manager fileExistsAtPath:ordinaryPath] && receiver.receivedFiles.count == 1,
          @"bulk delete still removes the ordinary file");
}

static void TestDeletionDuringUpload(void) {
    TestReceiver *receiver = NewReceiver(__func__);
    NSString *saved = SaveSampleFile(receiver, @"previous file");
    id upload = StartSampleUpload(receiver);

    NSString *error = nil;
    NSArray *failures = [receiver deleteReceivedFilesAtPaths:@[ saved ] errorMessage:&error];
    Check(!failures.count && !receiver.receivedFiles.count, @"previously saved file is deleted");
    Check(StagedFileCount() == 1, @"in-progress upload stays in staging");
    Check(Append(receiver, upload, Bytes(@"abc")).status == 200, @"upload continues after deletion");
    Check(Finish(receiver, upload).status == 200, @"upload completes after deletion");
}

static void TestDeletingMissingFiles(void) {
    TestReceiver *receiver = NewReceiver(__func__);
    NSString *missing = SaveSampleFile(receiver, @"missing");
    [[NSFileManager defaultManager] removeItemAtPath:missing error:NULL];

    NSString *error = nil;
    NSArray *failures = [receiver deleteReceivedFilesAtPaths:@[ missing ] errorMessage:&error];
    Check(!failures.count && !receiver.receivedFiles.count,
          @"deleting a missing file removes its stale entry");
    failures = [receiver deleteReceivedFilesAtPaths:@[] errorMessage:&error];
    Check(!failures.count && !error, @"empty deletion is harmless");
}

static void TestDeletionPreservesUnexpectedDirectory(void) {
    TestReceiver *receiver = NewReceiver(__func__);
    NSFileManager *manager = [NSFileManager defaultManager];
    NSString *path = SaveSampleFile(receiver, @"original");
    [manager removeItemAtPath:path error:NULL];
    [manager createDirectoryAtPath:path withIntermediateDirectories:NO attributes:nil error:NULL];
    NSString *child = [path stringByAppendingPathComponent:@"keep.txt"];
    [Bytes(@"child") writeToFile:child atomically:YES];

    NSString *error = nil;
    NSArray *failures = [receiver deleteReceivedFilesAtPaths:@[ path ] errorMessage:&error];
    Check(failures.count == 1 && receiver.receivedFiles.count == 1, @"replaced file remains listed");
    Check([manager fileExistsAtPath:child], @"deletion preserves the contents of an unexpected directory");
}

static void TestDeletionWithUnwritableIndex(void) {
    TestReceiver *receiver = NewReceiver(__func__);
    NSFileManager *manager = [NSFileManager defaultManager];
    NSString *path = SaveSampleFile(receiver, @"original");
    NSString *indexPath = FixturePath(@"ApplicationSupport/LocalSendReceived.plist");
    NSData *oldIndex = [NSData dataWithContentsOfFile:indexPath];
    [manager removeItemAtPath:indexPath error:NULL];
    [manager createDirectoryAtPath:indexPath withIntermediateDirectories:NO attributes:nil error:NULL];

    NSString *error = nil;
    NSArray *failures = [receiver deleteReceivedFilesAtPaths:@[ path ] errorMessage:&error];
    Check(!failures.count && error != nil, @"file deletion succeeds but reports the index-write failure");
    Check(![manager fileExistsAtPath:path] && !receiver.receivedFiles.count,
          @"deleted file disappears from disk and history");

    [manager removeItemAtPath:indexPath error:NULL];
    [oldIndex writeToFile:indexPath atomically:YES];
    TestReceiver *reopened = [[[TestReceiver alloc] init] autorelease];
    Check(!reopened.receivedFiles.count && !reopened.unseenReceivedFileCount,
          @"stale index cannot restore a deleted file");
}

void TestReceiverStorage(void) {
    TestDiskWriteFailures();
    TestMissingDestination();
    TestIndexWriteRollback();
    TestStartupClearsStaging();
    TestPhotoBatch();
    TestDeletingOneOfTwoIdenticalNames();
    TestDeletionRejectsOutsideAndSymlinkPaths();
    TestDeletionDuringUpload();
    TestDeletingMissingFiles();
    TestDeletionPreservesUnexpectedDirectory();
    TestDeletionWithUnwritableIndex();
}
