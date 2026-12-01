#import <Foundation/Foundation.h>
#import "ReceiveServer.h"

@class ReceivedFileStore;

extern NSString *const ReceiveRequestNotification;
extern NSString *const ReceiveProgressNotification;
extern NSString *const ReceivedFilesDidChangeNotification;
extern NSString *const ReceivePeerDidRegisterNotification;

#if DIPOLSHARE_DEV_TESTING
typedef enum {
    ReceiveTestOff,
    ReceiveTestOffer,
    ReceiveTestUploadStart,
    ReceiveTestUploadFinish
} ReceiveTestStage;

typedef struct {
    ReceiveTestStage stage;
    ReceiveResult result;
} ReceiveErrorTest;

extern NSString *const ReceiveErrorTestDidChangeNotification;
#endif

@interface Receiver : NSObject <ReceiveServerDelegate> {
    NSCondition *_sessionCondition;
    NSMutableDictionary *_currentSession;
    NSMutableSet *_activeUploads;
    NSDictionary *_localDeviceInfo;
    ReceivedFileStore *_fileStore;
    NSTimeInterval _lastProgressUpdateTime;
    BOOL _isReceivingEnabled;
#if DIPOLSHARE_DEV_TESTING
    ReceiveErrorTest _pendingErrorTest;
#endif
}

+ (Receiver *)sharedReceiver;
#if DIPOLSHARE_DEV_TESTING
- (ReceiveErrorTest)pendingErrorTest;
- (void)setTestResult:(ReceiveResult)result forStage:(ReceiveTestStage)stage;
#endif
- (void)setLocalInfo:(NSDictionary *)info;
- (void)stop;
- (void)checkTimeouts;
- (NSDictionary *)pendingRequest;
- (void)respondToRequest:(NSString *)requestIdentifier accept:(BOOL)accept;
- (void)cancelCurrentTransfer;
- (NSArray *)receivedFiles;
- (NSArray *)deleteReceivedFilesAtPaths:(NSArray *)paths errorMessage:(NSString **)errorMessage;
- (NSUInteger)unseenReceivedFileCount;
- (BOOL)markReceivedFilesSeen;
@end
