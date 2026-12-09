// SideloadFixes.m
//
// Fixes for crashes caused by entitlements a sideloaded / re-signed build no
// longer has. Independent of the price rewriting.
//
// CloudKit
// --------
// At launch Vinted's DeviceIdentifierProvider calls
//     CKContainer.default().fetchUserRecordID { ... }
// to fill the `X-ICloud-Identifier` request header. A re-signed IPA has no
// `com.apple.developer.icloud-services` / container entitlement (personal Apple
// IDs cannot sign them), and CloudKit then raises an uncaught CKException:
// the app dies immediately on open.
//
// When CloudKit is not usable we hand back a stub container that behaves like
// "no iCloud account": the completion handler gets (nil, CKErrorNotAuthenticated)
// and the app simply sends no iCloud identifier.

#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <dlfcn.h>
#import <os/log.h>

static os_log_t HVFixLog(void) {
    static os_log_t log;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ log = os_log_create("com.honestvinted", "sideload-fixes"); });
    return log;
}

#pragma mark - Entitlement check

typedef struct __SecTask *HVSecTaskRef;

static BOOL HVNonEmpty(CFTypeRef value) {
    if (!value) return NO;
    id obj = (__bridge id)value;
    if ([obj isKindOfClass:[NSArray class]]) return [(NSArray *)obj count] > 0;
    if ([obj isKindOfClass:[NSString class]]) return [(NSString *)obj length] > 0;
    return YES;
}

/// YES only when the running binary is signed with both CloudKit entitlements.
static BOOL HVHasCloudKitEntitlements(void) {
    static BOOL result = YES;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *sec = dlopen("/System/Library/Frameworks/Security.framework/Security", RTLD_LAZY);
        HVSecTaskRef (*createFromSelf)(CFAllocatorRef) = sec ? dlsym(sec, "SecTaskCreateFromSelf") : NULL;
        CFTypeRef (*copyValue)(HVSecTaskRef, CFStringRef, CFErrorRef *) =
            sec ? dlsym(sec, "SecTaskCopyValueForEntitlement") : NULL;
        if (!createFromSelf || !copyValue) return; // unknown: fall back to the @try path
        HVSecTaskRef task = createFromSelf(kCFAllocatorDefault);
        if (!task) return;
        CFTypeRef services = copyValue(task, CFSTR("com.apple.developer.icloud-services"), NULL);
        CFTypeRef containers = copyValue(task, CFSTR("com.apple.developer.icloud-container-identifiers"), NULL);
        result = HVNonEmpty(services) && HVNonEmpty(containers);
        if (services) CFRelease(services);
        if (containers) CFRelease(containers);
        CFRelease((CFTypeRef)task);
        os_log(HVFixLog(), "CloudKit entitlements present: %{public}s", result ? "yes" : "no");
    });
    return result;
}

static NSError *HVNotAuthenticatedError(void) {
    return [NSError errorWithDomain:@"CKErrorDomain"
                               code:9 /* CKErrorNotAuthenticated */
                           userInfo:@{NSLocalizedDescriptionKey: @"iCloud is unavailable in this sideloaded build"}];
}

#pragma mark - Stub container

@interface HVStubCKContainer : NSObject
@end

@implementation HVStubCKContainer

+ (instancetype)shared {
    static HVStubCKContainer *stub;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ stub = [HVStubCKContainer new]; });
    return stub;
}

- (NSString *)containerIdentifier { return nil; }
- (id)privateCloudDatabase { return nil; }
- (id)publicCloudDatabase { return nil; }
- (id)sharedCloudDatabase { return nil; }
- (id)databaseWithDatabaseScope:(NSInteger)scope { return nil; }

- (void)fetchUserRecordIDWithCompletionHandler:(void (^)(id recordID, NSError *error))completion {
    if (!completion) return;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ completion(nil, HVNotAuthenticatedError()); });
}

- (void)accountStatusWithCompletionHandler:(void (^)(NSInteger status, NSError *error))completion {
    if (!completion) return;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ completion(3 /* CKAccountStatusNoAccount */, nil); });
}

- (void)requestApplicationPermission:(NSUInteger)permission
                   completionHandler:(void (^)(NSInteger status, NSError *error))completion {
    if (!completion) return;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ completion(2 /* denied */, HVNotAuthenticatedError()); });
}

- (void)addOperation:(id)operation {
}

// Anything else CKContainer answers: swallow the call and return nil / 0.
- (NSMethodSignature *)methodSignatureForSelector:(SEL)sel {
    return [super methodSignatureForSelector:sel] ?: [NSMethodSignature signatureWithObjCTypes:"@@:"];
}

- (void)forwardInvocation:(NSInvocation *)invocation {
    os_log(HVFixLog(), "stub CKContainer swallowed -%{public}s", sel_getName(invocation.selector));
    if (invocation.methodSignature.methodReturnLength > 0 &&
        invocation.methodSignature.methodReturnLength <= 16) {
        char zero[16] = {0};
        [invocation setReturnValue:zero];
    }
}

@end

#pragma mark - Hooks

// CloudKit throws from inside a dispatch_once. Once that has happened the
// once-token is left mid-flight, so calling the original again would hang:
// after the first failure always hand out the stub.
static volatile BOOL gHVCloudKitFailed = NO;

static void HVHookCKFactory(Class cls, SEL sel, BOOL takesArgument) {
    Method m = class_getClassMethod(cls, sel);
    if (!m) return;
    IMP orig = method_getImplementation(m);
    IMP repl;
    if (takesArgument) {
        repl = imp_implementationWithBlock(^id(id cls, id identifier) {
            if (gHVCloudKitFailed || !HVHasCloudKitEntitlements()) return [HVStubCKContainer shared];
            @try {
                return ((id (*)(id, SEL, id))orig)(cls, sel, identifier);
            } @catch (NSException *e) {
                gHVCloudKitFailed = YES;
                os_log_error(HVFixLog(), "CloudKit raised %{public}@ — using stub", e.reason);
                return [HVStubCKContainer shared];
            }
        });
    } else {
        repl = imp_implementationWithBlock(^id(id cls) {
            if (gHVCloudKitFailed || !HVHasCloudKitEntitlements()) return [HVStubCKContainer shared];
            @try {
                return ((id (*)(id, SEL))orig)(cls, sel);
            } @catch (NSException *e) {
                gHVCloudKitFailed = YES;
                os_log_error(HVFixLog(), "CloudKit raised %{public}@ — using stub", e.reason);
                return [HVStubCKContainer shared];
            }
        });
    }
    method_setImplementation(m, repl);
}

static BOOL gHVCloudKitHooked = NO;

static void HVTryHookCloudKit(void) {
    if (gHVCloudKitHooked) return;
    Class ck = objc_getClass("CKContainer");
    if (!ck) return;
    gHVCloudKitHooked = YES;
    HVHookCKFactory(ck, @selector(defaultContainer), NO);
    HVHookCKFactory(ck, @selector(containerWithIdentifier:), YES);
    os_log(HVFixLog(), "CloudKit guard installed");
}

void HVInstallSideloadFixes(void) {
    @try {
        HVTryHookCloudKit();
        // The app links CloudKit, so it is already mapped here. Belt and braces:
        // retry once the main queue starts in case it was not.
        if (!gHVCloudKitHooked) dispatch_async(dispatch_get_main_queue(), ^{ HVTryHookCloudKit(); });
    } @catch (NSException *e) {
        os_log_error(HVFixLog(), "sideload fixes failed: %{public}@", e.reason);
    }
}
