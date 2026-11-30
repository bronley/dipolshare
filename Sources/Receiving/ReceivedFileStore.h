#import "ReceiveResult.h"

@interface ReceivedFileStore : NSObject {
    NSString *_receivedFilesPath;
    NSString *_stagingPath;
    NSString *_indexPath;
    NSMutableArray *_receivedFiles;
}
- (ReceiveResult)checkSpaceForByteCount:(unsigned long long)byteCount;
- (NSString *)stagingPathForIdentifier:(NSString *)identifier;
- (NSString *)destinationPathForIdentifier:(NSString *)identifier fileName:(NSString *)fileName;
- (void)removeStagedFileAtPath:(NSString *)path;
- (ReceiveResult)saveStagedFileAtPath:(NSString *)stagingPath
             destinationPath:(NSString *)destinationPath
                    fileName:(NSString *)fileName
                    fileType:(NSString *)fileType
                   byteCount:(unsigned long long)byteCount;
- (NSArray *)receivedFiles;
- (NSArray *)deleteFilesAtPaths:(NSArray *)paths errorMessage:(NSString **)errorMessage;
- (NSUInteger)unseenFileCount;
- (BOOL)markAllFilesSeen;
@end
