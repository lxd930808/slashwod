#import "SlashWODCloudKitGuard.h"

CKContainer * _Nullable SlashWODOpenCloudContainer(NSString *identifier) {
    @try {
        return [CKContainer containerWithIdentifier:identifier];
    } @catch (NSException *exception) {
        return nil;
    }
}
