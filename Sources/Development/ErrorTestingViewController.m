#import "ErrorTestingViewController.h"

#if DIPOLSHARE_DEV_TESTING
#import "Receiver.h"

static const ReceiveResult *const OfferErrors[] = {
    &ReceiveInsufficientSpace, &ReceiveSpaceUnavailable, &ReceiveFolder, &ReceiveFileLimit,
    &ReceiveSizeLimit, &ReceiveInvalidName, &ReceiveInvalidFile, &ReceiveInvalidOffer,
    &ReceiveInvalidQuery, &ReceiveBusy, &ReceiveDeclined, &ReceiveExpired, &ReceiveUnknownRequest,
    &ReceiveHTTPSRequired, &ReceiveSetupFailed, &ReceiveDisabled
};
static const ReceiveResult *const UploadStartErrors[] = {
    &ReceiveInsufficientSpace, &ReceiveSpaceUnavailable, &ReceiveStagingFailed,
    &ReceiveSizeMismatch, &ReceiveUnauthorized, &ReceiveDuplicateUpload
};
static const ReceiveResult *const UploadFinishErrors[] = {
    &ReceiveSaveFailed, &ReceiveIndexFailed, &ReceiveWriteFailed, &ReceiveIncomplete,
    &ReceiveChecksumMismatch, &ReceiveEnded
};

static ReceiveResult ResultAtIndexPath(NSIndexPath *path) {
    switch (path.section) {
        case ReceiveTestOffer: return *OfferErrors[path.row];
        case ReceiveTestUploadStart: return *UploadStartErrors[path.row];
        case ReceiveTestUploadFinish: return *UploadFinishErrors[path.row];
        default: return ReceiveOK;
    }
}

@implementation ErrorTestingViewController
- (id)init {
    if ((self = [super initWithStyle:UITableViewStyleGrouped])) {
        self.title = @"Error testing";
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(testDidChange:)
                                                     name:ReceiveErrorTestDidChangeNotification
                                                   object:[Receiver sharedReceiver]];
    }
    return self;
}

- (void)testDidChange:(NSNotification *)notification {
    if ([self isViewLoaded]) [self.tableView reloadData];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return ReceiveTestUploadFinish + 1;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    switch (section) {
        case ReceiveTestOffer: return sizeof(OfferErrors) / sizeof(OfferErrors[0]);
        case ReceiveTestUploadStart: return sizeof(UploadStartErrors) / sizeof(UploadStartErrors[0]);
        case ReceiveTestUploadFinish: return sizeof(UploadFinishErrors) / sizeof(UploadFinishErrors[0]);
        default: return 1;
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    switch (section) {
        case ReceiveTestOffer: return @"Before approval";
        case ReceiveTestUploadStart: return @"When a file starts";
        case ReceiveTestUploadFinish: return @"When a file finishes";
        default: return nil;
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    return section == ReceiveTestOff
        ? @"Select an error, then send a file to this device. The error is sent once at the selected stage."
        : nil;
}

- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)path {
    return path.section == ReceiveTestOff ? 44 : 66;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)path {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"ErrorTest"];
    if (cell == nil) {
        cell = [[[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle
                                      reuseIdentifier:@"ErrorTest"] autorelease];
        cell.textLabel.numberOfLines = 2;
        cell.textLabel.font = [UIFont boldSystemFontOfSize:15];
    }
    ReceiveErrorTest pending = [[Receiver sharedReceiver] pendingErrorTest];
    ReceiveResult result = ResultAtIndexPath(path);
    cell.textLabel.text = ReceiveLocalMessage(result) ?: @"Off";
    cell.detailTextLabel.text = result.message ? [NSString stringWithFormat:@"HTTP %ld", (long)result.status] : nil;
    BOOL selected = pending.stage == path.section &&
                    (path.section == ReceiveTestOff || [result.message isEqual:pending.result.message]);
    cell.accessoryType = selected ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)path {
    [[Receiver sharedReceiver] setTestResult:ResultAtIndexPath(path) forStage:(ReceiveTestStage)path.section];
    [tableView deselectRowAtIndexPath:path animated:YES];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [super dealloc];
}
@end
#endif
