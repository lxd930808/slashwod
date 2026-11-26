#import <CloudKit/CloudKit.h>

/// CloudKit can raise an Objective-C exception before it can report an account status.
CKContainer * _Nullable SlashWODOpenCloudContainer(NSString * _Nonnull identifier);
