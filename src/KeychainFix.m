// KeychainFix.m
//
// Sideload fix: "signed out on every launch".
//
// Vinted stores its login tokens in the keychain with the access group
// "4Y2CNF6C99.com.vinted.keychain-group" (Vinted's team ID). A re-signed app has
// a different team ID, so iOS rejects every SecItem call that names that group
// (errSecMissingEntitlement, -34018). The tokens are never saved, and the app
// starts signed out every time.
//
// Fix: inside the app's own binaries, SecItemAdd / CopyMatching / Update /
// Delete are rebound (symbol-pointer rebinding, as fishhook does) to wrappers.
// The wrappers replace any access group the app isn't entitled to with the
// first group it is entitled to, or drop it so iOS uses the default group.
// System libraries are never touched.

#import <Foundation/Foundation.h>
#import <Security/Security.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <mach-o/nlist.h>
#import <mach/mach.h>
#import <os/log.h>
#import <string.h>
#import "HVDiagnostics.h"
#import <objc/runtime.h>

static OSStatus (*orig_SecItemAdd)(CFDictionaryRef, CFTypeRef *);
static OSStatus (*orig_SecItemCopyMatching)(CFDictionaryRef, CFTypeRef *);
static OSStatus (*orig_SecItemUpdate)(CFDictionaryRef, CFDictionaryRef);
static OSStatus (*orig_SecItemDelete)(CFDictionaryRef);

#pragma mark - Entitled groups

typedef struct __SecTask *HVKCSecTaskRef;

/// keychain-access-groups this process is signed with (may be empty).
static NSArray<NSString *> *HVEntitledGroups(void) {
    static NSArray<NSString *> *groups;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        groups = @[];
        void *sec = dlopen("/System/Library/Frameworks/Security.framework/Security", RTLD_NOW);
        HVKCSecTaskRef (*createFromSelf)(CFAllocatorRef) = sec ? dlsym(sec, "SecTaskCreateFromSelf") : NULL;
        CFTypeRef (*copyValue)(HVKCSecTaskRef, CFStringRef, CFErrorRef *) =
            sec ? dlsym(sec, "SecTaskCopyValueForEntitlement") : NULL;
        if (!createFromSelf || !copyValue) return;
        HVKCSecTaskRef task = createFromSelf(kCFAllocatorDefault);
        if (!task) return;
        CFTypeRef value = copyValue(task, CFSTR("keychain-access-groups"), NULL);
        CFRelease(task);
        if (!value) return;
        id obj = CFBridgingRelease(value);
        if ([obj isKindOfClass:[NSArray class]]) {
            NSMutableArray *ok = [NSMutableArray new];
            for (id g in (NSArray *)obj) {
                // A wildcard entry ("TEAM.*") can't be used as a concrete group, and
                // "com.apple.token" is the system CryptoTokenKit group, not a place
                // to keep items (seen on device: re-signed apps may list only that one).
                if (![g isKindOfClass:[NSString class]] || [g containsString:@"*"] ||
                    [g isEqualToString:(__bridge NSString *)kSecAttrAccessGroupToken]) continue;
                [ok addObject:g];
            }
            groups = ok;
        }
    });
    return groups;
}

/// Returns `dict` with a usable access group (or nil when it's fine as it is).
static CFDictionaryRef HVCopyFixedQuery(CFDictionaryRef dict) {
    if (!dict) return NULL;
    CFTypeRef group = CFDictionaryGetValue(dict, kSecAttrAccessGroup);
    if (!group || CFGetTypeID(group) != CFStringGetTypeID()) return NULL;
    NSString *g = (__bridge NSString *)group;
    if ([g isEqualToString:(__bridge NSString *)kSecAttrAccessGroupToken]) return NULL;
    NSArray<NSString *> *entitled = HVEntitledGroups();
    if ([entitled containsObject:g]) return NULL;
    CFMutableDictionaryRef copy = CFDictionaryCreateMutableCopy(kCFAllocatorDefault, 0, dict);
    if (entitled.count) {
        CFDictionarySetValue(copy, kSecAttrAccessGroup, (__bridge CFStringRef)entitled.firstObject);
    } else {
        CFDictionaryRemoveValue(copy, kSecAttrAccessGroup); // iOS picks the app's default group
    }
    HVDiagIncrement(@"keychainGroupRewritten");
    return copy;
}

static NSString *HVStr(CFDictionaryRef d, CFStringRef key) {
    CFTypeRef v = d ? CFDictionaryGetValue(d, key) : NULL;
    if (!v) return @"-";
    if (CFGetTypeID(v) == CFStringGetTypeID()) return (__bridge NSString *)v;
    if (CFGetTypeID(v) == CFBooleanGetTypeID()) return CFBooleanGetValue(v) ? @"yes" : @"no";
    return @"?";
}

/// One line per keychain call for the debug report, kept across launches.
/// Item class, service and access group only: never accounts or data.
static void HVKCLog(NSString *op, CFDictionaryRef original, CFDictionaryRef used, OSStatus status, int attempt) {
    NSString *line = [NSString stringWithFormat:@"%@ %d class=%@ svc=%@ group=%@%@ sync=%@%@", op, (int)status,
                      HVStr(original, kSecClass), HVStr(original, kSecAttrService), HVStr(original, kSecAttrAccessGroup),
                      used && used != original ? [@"→" stringByAppendingString:HVStr(used, kSecAttrAccessGroup)] : @"",
                      HVStr(original, kSecAttrSynchronizable), attempt ? [NSString stringWithFormat:@" retry%d", attempt] : @""];
    HVDiagPersistLine(line);
    if (status != errSecSuccess && status != errSecItemNotFound) {
        HVDiagCount(@"keychainErrors", [NSString stringWithFormat:@"%@ %d", op, (int)status]);
    }
}

static CFDictionaryRef HVCopyWithout(CFDictionaryRef d, CFStringRef key) {
    if (!d || !CFDictionaryContainsKey(d, key)) return NULL;
    CFMutableDictionaryRef m = CFDictionaryCreateMutableCopy(kCFAllocatorDefault, 0, d);
    CFDictionaryRemoveValue(m, key);
    return m;
}

typedef OSStatus (^HVKCCall)(CFDictionaryRef query, CFDictionaryRef attrs);

/// Runs a SecItem call with a usable access group. If iOS still answers
/// errSecMissingEntitlement (-34018), retries without the group (the app's
/// default group), then also without kSecAttrSynchronizable. Reads that come back
/// errSecItemNotFound with a rewritten group are retried without the group too.
static OSStatus HVKCRun(NSString *op, CFDictionaryRef query, CFDictionaryRef attrs, HVKCCall call) {
    CFDictionaryRef q = HVCopyFixedQuery(query);
    CFDictionaryRef a = HVCopyFixedQuery(attrs);
    OSStatus s = call(q ?: query, a ?: attrs);
    HVKCLog(op, query, q ?: query, s, 0);
    // Also retry "not found" for a rewritten group: an item saved by an earlier
    // build may sit in the default group.
    BOOL notFoundRetry = (q != NULL) && s == errSecItemNotFound && ![op isEqualToString:@"add"];
    for (int attempt = 1; (s == errSecMissingEntitlement || (notFoundRetry && attempt == 1)) && attempt <= 2; attempt++) {
        CFStringRef key = attempt == 1 ? kSecAttrAccessGroup : kSecAttrSynchronizable;
        CFDictionaryRef base = q ?: query;
        CFDictionaryRef q2 = HVCopyWithout(base, key);
        CFDictionaryRef a2 = HVCopyWithout(a ?: attrs, kSecAttrAccessGroup);
        if (attempt == 2) {   // keep the group removed too
            CFDictionaryRef q3 = q2 ? HVCopyWithout(q2, kSecAttrAccessGroup) : HVCopyWithout(base, kSecAttrAccessGroup);
            if (q3) { if (q2) CFRelease(q2); q2 = q3; }
        }
        if (!q2 && !a2) continue;
        s = call(q2 ?: base, a2 ?: (a ?: attrs));
        HVKCLog(op, query, q2 ?: base, s, attempt);
        if (s != errSecMissingEntitlement) {
            if (q) CFRelease(q);
            q = q2; q2 = NULL;
        }
        if (q2) CFRelease(q2);
        if (a2) CFRelease(a2);
    }
    if (q) CFRelease(q);
    if (a) CFRelease(a);
    return s;
}

#pragma mark - Wrappers

static OSStatus hv_SecItemAdd(CFDictionaryRef attributes, CFTypeRef *result) {
    return HVKCRun(@"add", attributes, NULL, ^OSStatus(CFDictionaryRef q, CFDictionaryRef a) {
        return orig_SecItemAdd(q, result);
    });
}

static OSStatus hv_SecItemCopyMatching(CFDictionaryRef query, CFTypeRef *result) {
    return HVKCRun(@"copy", query, NULL, ^OSStatus(CFDictionaryRef q, CFDictionaryRef a) {
        return orig_SecItemCopyMatching(q, result);
    });
}

static OSStatus hv_SecItemUpdate(CFDictionaryRef query, CFDictionaryRef attributesToUpdate) {
    return HVKCRun(@"update", query, attributesToUpdate, ^OSStatus(CFDictionaryRef q, CFDictionaryRef a) {
        return orig_SecItemUpdate(q, a);
    });
}

static OSStatus hv_SecItemDelete(CFDictionaryRef query) {
    return HVKCRun(@"delete", query, NULL, ^OSStatus(CFDictionaryRef q, CFDictionaryRef a) {
        return orig_SecItemDelete(q);
    });
}

#pragma mark - Symbol pointer rebinding

typedef struct {
    const char *name;   // without the leading underscore
    void *replacement;
} HVRebinding;

static HVRebinding gRebindings[4];
static const char *gBundlePath;   // only images inside the app bundle are patched
static size_t gBundlePathLen;

static void HVRebindSection(const struct section_64 *sect, intptr_t slide, const struct nlist_64 *symtab,
                            const char *strtab, const uint32_t *indirect) {
    uint32_t *indices = (uint32_t *)indirect + sect->reserved1;
    void **slots = (void **)(slide + sect->addr);
    size_t count = sect->size / sizeof(void *);
    for (size_t i = 0; i < count; i++) {
        uint32_t symIndex = indices[i];
        if (symIndex == INDIRECT_SYMBOL_ABS || symIndex == INDIRECT_SYMBOL_LOCAL ||
            symIndex == (INDIRECT_SYMBOL_LOCAL | INDIRECT_SYMBOL_ABS)) continue;
        const char *name = strtab + symtab[symIndex].n_un.n_strx;
        if (name[0] != '_') continue;
        for (size_t r = 0; r < sizeof(gRebindings) / sizeof(gRebindings[0]); r++) {
            if (strcmp(name + 1, gRebindings[r].name) != 0) continue;
            if (slots[i] == gRebindings[r].replacement) break;
            vm_address_t page = (vm_address_t)&slots[i] & ~(vm_address_t)(vm_page_size - 1);
            kern_return_t kr = vm_protect(mach_task_self(), page, vm_page_size, false,
                                          VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY);
            if (kr != KERN_SUCCESS) break;
            slots[i] = gRebindings[r].replacement;
            HVDiagIncrement(@"keychainSlotsPatched");
            break;
        }
    }
}

/// "/private/var/…" and "/var/…" are the same place; dyld and NSBundle may use either.
static const char *HVStripPrivate(const char *path) {
    return strncmp(path, "/private/", 9) == 0 ? path + 8 : path;
}

static void HVRebindImage(const struct mach_header *header, intptr_t slide) {
    Dl_info info;
    if (!dladdr(header, &info) || !info.dli_fname) return;
    if (!gBundlePath || strncmp(HVStripPrivate(info.dli_fname), gBundlePath, gBundlePathLen) != 0) return;
    HVDiagIncrement(@"keychainImagesScanned");
    if (header->magic != MH_MAGIC_64) return;

    const struct segment_command_64 *linkedit = NULL;
    const struct symtab_command *symtabCmd = NULL;
    const struct dysymtab_command *dysymtabCmd = NULL;
    const uint8_t *cursor = (const uint8_t *)header + sizeof(struct mach_header_64);
    for (uint32_t i = 0; i < header->ncmds; i++) {
        const struct load_command *lc = (const struct load_command *)cursor;
        if (lc->cmd == LC_SEGMENT_64 && strcmp(((const struct segment_command_64 *)lc)->segname, SEG_LINKEDIT) == 0) {
            linkedit = (const struct segment_command_64 *)lc;
        } else if (lc->cmd == LC_SYMTAB) {
            symtabCmd = (const struct symtab_command *)lc;
        } else if (lc->cmd == LC_DYSYMTAB) {
            dysymtabCmd = (const struct dysymtab_command *)lc;
        }
        cursor += lc->cmdsize;
    }
    if (!linkedit || !symtabCmd || !dysymtabCmd || !dysymtabCmd->nindirectsyms) return;

    uintptr_t linkeditBase = (uintptr_t)slide + linkedit->vmaddr - linkedit->fileoff;
    const struct nlist_64 *symtab = (const struct nlist_64 *)(linkeditBase + symtabCmd->symoff);
    const char *strtab = (const char *)(linkeditBase + symtabCmd->stroff);
    const uint32_t *indirect = (const uint32_t *)(linkeditBase + dysymtabCmd->indirectsymoff);

    cursor = (const uint8_t *)header + sizeof(struct mach_header_64);
    for (uint32_t i = 0; i < header->ncmds; i++) {
        const struct load_command *lc = (const struct load_command *)cursor;
        cursor += lc->cmdsize;
        if (lc->cmd != LC_SEGMENT_64) continue;
        const struct segment_command_64 *seg = (const struct segment_command_64 *)lc;
        if (strcmp(seg->segname, SEG_DATA) != 0 && strcmp(seg->segname, "__DATA_CONST") != 0 &&
            strcmp(seg->segname, "__AUTH_CONST") != 0) continue;
        const struct section_64 *sect = (const struct section_64 *)(seg + 1);
        for (uint32_t j = 0; j < seg->nsects; j++) {
            uint32_t type = sect[j].flags & SECTION_TYPE;
            if (type == S_LAZY_SYMBOL_POINTERS || type == S_NON_LAZY_SYMBOL_POINTERS) {
                HVRebindSection(&sect[j], slide, symtab, strtab, indirect);
            }
        }
    }
}

void HVInstallKeychainFix(void) {
    if ([[NSUserDefaults standardUserDefaults] boolForKey:@"HonestVintedNoKeychainFix"]) return;
    orig_SecItemAdd = dlsym(RTLD_DEFAULT, "SecItemAdd");
    orig_SecItemCopyMatching = dlsym(RTLD_DEFAULT, "SecItemCopyMatching");
    orig_SecItemUpdate = dlsym(RTLD_DEFAULT, "SecItemUpdate");
    orig_SecItemDelete = dlsym(RTLD_DEFAULT, "SecItemDelete");
    if (!orig_SecItemAdd || !orig_SecItemCopyMatching || !orig_SecItemUpdate || !orig_SecItemDelete) return;

    NSString *bundle = [NSBundle.mainBundle.bundlePath stringByAppendingString:@"/"];
    if (!bundle.length) return;
    gBundlePath = strdup(HVStripPrivate(bundle.fileSystemRepresentation));
    gBundlePathLen = strlen(gBundlePath);

    gRebindings[0] = (HVRebinding){"SecItemAdd", (void *)hv_SecItemAdd};
    gRebindings[1] = (HVRebinding){"SecItemCopyMatching", (void *)hv_SecItemCopyMatching};
    gRebindings[2] = (HVRebinding){"SecItemUpdate", (void *)hv_SecItemUpdate};
    gRebindings[3] = (HVRebinding){"SecItemDelete", (void *)hv_SecItemDelete};

    HVEntitledGroups(); // resolve once, before the app's first keychain call
    HVDiagCount(@"keychainEntitledGroups", [NSString stringWithFormat:@"%lu", (unsigned long)HVEntitledGroups().count]);
    // Called for every image already loaded, then for each new one.
    _dyld_register_func_for_add_image(HVRebindImage);
    os_log(OS_LOG_DEFAULT, "Honest Vinted: keychain group fix installed (%lu entitled groups)",
           (unsigned long)HVEntitledGroups().count);
}

#pragma mark - App group container

// The app also uses the app group "group.lt.vinted.vinted". A re-signed app isn't
// entitled to it, so -containerURLForSecurityApplicationGroupIdentifier: returns
// nil and anything the app keeps there is lost. Give it a folder inside the
// app's own container instead (only when the real call returns nil).

static NSURL *HVFallbackGroupContainer(NSString *groupId) {
    NSURL *support = [NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory
                                                          inDomains:NSUserDomainMask].firstObject;
    NSURL *dir = [[support URLByAppendingPathComponent:@"HonestVintedAppGroups" isDirectory:YES]
                  URLByAppendingPathComponent:groupId isDirectory:YES];
    [NSFileManager.defaultManager createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return dir;
}

void HVInstallAppGroupFix(void) {
    if ([[NSUserDefaults standardUserDefaults] boolForKey:@"HonestVintedNoKeychainFix"]) return;
    SEL sel = @selector(containerURLForSecurityApplicationGroupIdentifier:);
    Method m = class_getInstanceMethod([NSFileManager class], sel);
    if (!m) return;
    IMP orig = method_getImplementation(m);
    method_setImplementation(m, imp_implementationWithBlock(^NSURL *(NSFileManager *fm, NSString *groupId) {
        NSURL *url = ((NSURL * (*)(id, SEL, NSString *))orig)(fm, sel, groupId);
        if (url || !groupId.length) return url;
        HVDiagIncrement(@"appGroupFallbacks");
        return HVFallbackGroupContainer(groupId);
    }));
}
