#import <Foundation/Foundation.h>
#import "JSON.h"

// Literal messages can travel with the status across worker autorelease pools.
typedef struct {
    NSInteger status;
    NSString *message;
} ReceiveResult;

static const ReceiveResult ReceiveOK = {200, nil};
static const ReceiveResult ReceiveInvalidQuery = {400, @"Invalid request parameters."};
static const ReceiveResult ReceiveInvalidOffer = {400, @"Invalid transfer details."};
static const ReceiveResult ReceiveInvalidFile = {400, @"Invalid file details."};
static const ReceiveResult ReceiveInvalidName = {400, @"Unsupported file name."};
static const ReceiveResult ReceiveFolder = {400, @"DipolShare can’t receive folders."};
static const ReceiveResult ReceiveFileLimit = {400, @"Transfer exceeds 100 files."};
static const ReceiveResult ReceiveSizeLimit = {400, @"Transfer exceeds 64 GiB."};
static const ReceiveResult ReceiveSizeMismatch = {400, @"File size differs from the offer."};
static const ReceiveResult ReceiveIncomplete = {400, @"File received only in part."};
static const ReceiveResult ReceiveDeclined = {403, @"Transfer declined."};
static const ReceiveResult ReceiveExpired = {403, @"Transfer request expired."};
static const ReceiveResult ReceiveUnauthorized = {403, @"Transfer not authorized."};
static const ReceiveResult ReceiveEnded = {403, @"Transfer ended."};
static const ReceiveResult ReceiveUnknownRequest = {404, @"Unknown transfer request."};
static const ReceiveResult ReceiveBusy = {409, @"Receiver is busy."};
static const ReceiveResult ReceiveDuplicateUpload = {409, @"File upload already started."};
static const ReceiveResult ReceiveChecksumMismatch = {422, @"File checksum mismatch."};
static const ReceiveResult ReceiveHTTPSRequired = {426, @"DipolShare requires HTTPS."};
static const ReceiveResult ReceiveSetupFailed = {500, @"Couldn’t prepare the transfer."};
static const ReceiveResult ReceiveWriteFailed = {500, @"Couldn’t write the file."};
static const ReceiveResult ReceiveDisabled = {503, @"Receiving is disabled."};
static const ReceiveResult ReceiveInsufficientSpace = {507, @"Receiver has insufficient space."};
static const ReceiveResult ReceiveSpaceUnavailable = {507, @"Couldn’t check available space."};
static const ReceiveResult ReceiveStagingFailed = {507, @"Couldn’t create a temporary file."};
static const ReceiveResult ReceiveSaveFailed = {507, @"Couldn’t save the file."};
static const ReceiveResult ReceiveIndexFailed = {507, @"Couldn’t update the received-files list."};

// Local failures when the receiver can no longer reply to the sender.
static NSString *const ReceiveInterruptedMessage = @"Connection interrupted.";
static NSString *const ReceiveTimeoutMessage = @"Transfer timed out.";

static inline NSData *ReceiveResultBody(ReceiveResult result) {
    if (result.message == nil) return [NSData data];
    NSDictionary *payload = [NSDictionary dictionaryWithObject:result.message forKey:@"message"];
    return [JSON dataWithJSONObject:payload options:0 error:NULL];
}
