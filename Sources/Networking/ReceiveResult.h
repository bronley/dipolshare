#import <Foundation/Foundation.h>
#import "JSON.h"

// Literal messages can travel with the status across worker autorelease pools.
typedef struct {
    NSInteger status;
    NSString *message;
    NSString *localMessage;
} ReceiveResult;

static const ReceiveResult ReceiveOK = {200, nil, nil};
static const ReceiveResult ReceiveInvalidQuery = {400, @"Invalid request parameters.", nil};
static const ReceiveResult ReceiveInvalidOffer = {400, @"Invalid transfer details.", nil};
static const ReceiveResult ReceiveInvalidFile = {400, @"Invalid file details.", nil};
static const ReceiveResult ReceiveInvalidName = {400, @"Unsupported file name.", nil};
static const ReceiveResult ReceiveFolder = {400, @"DipolShare can’t receive folders.", nil};
static const ReceiveResult ReceiveFileLimit = {400, @"Transfer exceeds 100 files.", nil};
static const ReceiveResult ReceiveSizeLimit = {400, @"Transfer exceeds 64 GiB.", nil};
static const ReceiveResult ReceiveSizeMismatch = {400, @"File size differs from the offer.", nil};
static const ReceiveResult ReceiveIncomplete = {400, @"File received only in part.", nil};
static const ReceiveResult ReceiveDeclined = {403, @"Recipient declined the transfer.", @"You declined the transfer."};
static const ReceiveResult ReceiveExpired = {403, @"Transfer request expired.", nil};
static const ReceiveResult ReceiveUnauthorized = {403, @"Transfer not authorized.", nil};
static const ReceiveResult ReceiveEnded = {403, @"Transfer ended.", nil};
static const ReceiveResult ReceiveUnknownRequest = {404, @"Unknown transfer request.", nil};
static const ReceiveResult ReceiveBusy = {409, @"Receiver is busy.", @"Another transfer is in progress."};
static const ReceiveResult ReceiveDuplicateUpload = {409, @"File upload already started.", nil};
static const ReceiveResult ReceiveChecksumMismatch = {422, @"File checksum mismatch.", nil};
static const ReceiveResult ReceiveHTTPSRequired = {426, @"DipolShare requires HTTPS.", nil};
static const ReceiveResult ReceiveSetupFailed = {500, @"Receiver couldn’t prepare the transfer.", @"Couldn’t prepare the transfer."};
static const ReceiveResult ReceiveWriteFailed = {500, @"Receiver couldn’t write the file.", @"Couldn’t write the file."};
static const ReceiveResult ReceiveDisabled = {503, @"Receiving is disabled on the other device.", @"Receiving is disabled."};
static const ReceiveResult ReceiveInsufficientSpace = {507, @"Receiver has insufficient space.", @"Not enough space on this device."};
static const ReceiveResult ReceiveSpaceUnavailable = {507, @"Receiver couldn’t check available space.", @"Couldn’t check available space."};
static const ReceiveResult ReceiveStagingFailed = {507, @"Receiver couldn’t create a temporary file.", @"Couldn’t create a temporary file."};
static const ReceiveResult ReceiveSaveFailed = {507, @"Receiver couldn’t save the file.", @"Couldn’t save the file."};
static const ReceiveResult ReceiveIndexFailed = {507, @"Receiver couldn’t update the received-files list.", @"Couldn’t update the received-files list."};

// Local failures when the receiver can no longer reply to the sender.
static NSString *const ReceiveInterruptedMessage = @"Connection interrupted.";
static NSString *const ReceiveTimeoutMessage = @"Transfer timed out.";

static inline NSString *ReceiveLocalMessage(ReceiveResult result) {
    return result.localMessage ?: result.message;
}

static inline NSData *ReceiveResultBody(ReceiveResult result) {
    if (result.message == nil) return [NSData data];
    NSDictionary *payload = [NSDictionary dictionaryWithObject:result.message forKey:@"message"];
    return [JSON dataWithJSONObject:payload options:0 error:NULL];
}
