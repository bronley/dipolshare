#import "Receiver.h"

@interface TestReceiver : Receiver
@property (nonatomic) BOOL noSpace;
@end

@interface TestConnection : NSObject
@property (atomic, getter=isCurrentConnectionOpen) BOOL open;
@end

// An offer blocks its worker until the recipient answers or the connection closes.
@interface PendingOffer : NSObject
+ (instancetype)startOn:(Receiver *)receiver
                  files:(NSDictionary *)files
             connection:(TestConnection *)connection;
- (NSDictionary *)waitForApprovalPrompt;
- (NSDictionary *)waitForResponse;
@end

void Check(BOOL condition, NSString *label);
int ReportTestResults(void);
void DrainNotifications(void);

extern NSString *testRunDirectory;
extern int simulatedWriteError;
TestReceiver *NewReceiver(const char *scenario);
NSString *FixturePath(NSString *relativePath);
NSUInteger StagedFileCount(void);

NSData *Bytes(NSString *text);
NSString *SHA256(NSData *data);
NSDictionary *Sender(void);
NSDictionary *File(NSString *identifier, NSString *name, unsigned long long size, NSString *hash);
NSDictionary *SampleFiles(void);

NSDictionary *PostOfferFrom(Receiver *receiver, NSDictionary *files, NSDictionary *peer);
NSDictionary *PostOffer(Receiver *receiver, NSDictionary *files);
NSDictionary *CancelOffer(Receiver *receiver, NSString *sessionId);
NSInteger Status(NSDictionary *response);
BOOL HasError(NSDictionary *response, NSInteger status, NSString *message);
NSDictionary *AcceptOffer(Receiver *receiver, NSDictionary *files);

NSString *UploadTarget(NSDictionary *session, NSString *fileId);
id BeginUpload(Receiver *receiver, NSDictionary *session, NSString *fileId, NSString *length,
               ReceiveResult *result);
unsigned long long ExpectedUploadBytes(id upload);
ReceiveResult Append(Receiver *receiver, id upload, NSData *bytes);
ReceiveResult Finish(Receiver *receiver, id upload);
id StartSampleUpload(Receiver *receiver);
NSString *SaveSampleFile(Receiver *receiver, NSString *text);
