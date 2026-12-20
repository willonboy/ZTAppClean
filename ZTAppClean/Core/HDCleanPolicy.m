//
//  HDCleanPolicy.m
//  ZTAppClean
//
//  Created by zt on 2026/12/17.
//

#import "HDCleanPolicy.h"

NSString * const HDCleanPolicyReasonOK = @"ok";
NSString * const HDCleanPolicyReasonEmptyPath = @"empty-path";
NSString * const HDCleanPolicyReasonAbsolutePath = @"absolute-path";
NSString * const HDCleanPolicyReasonInvalidComponent = @"invalid-component";
NSString * const HDCleanPolicyReasonFixedSandboxDirectory = @"fixed-sandbox-directory";

static NSSet<NSString *> *HDFixedSandboxDirectoryNames(void) {
    static NSSet<NSString *> *names;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        names = [NSSet setWithArray:@[
            @"documents", @"library", @"tmp", @"systemdata"
        ]];
    });
    return names;
}

static NSSet<NSString *> *HDCleanupCandidateDirectoryNames(void) {
    static NSSet<NSString *> *names;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        names = [NSSet setWithArray:@[
            @"caches", @"cache", @"tmp", @"temp", @"logs", @"log", @".cache", @".tmp"
        ]];
    });
    return names;
}

static NSSet<NSString *> *HDProtectedExtensions(void) {
    static NSSet<NSString *> *extensions;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        extensions = [NSSet setWithArray:@[
            @"sqlite", @"sqlite3", @"sqlite-wal", @"sqlite-shm", @"sqlite-journal",
            @"db", @"db-wal", @"db-shm", @"db-journal",
            @"realm", @"realm-wal", @"realm-shm", @"realm-lock",
            @"mmkv", @"wal", @"shm", @"journal"
        ]];
    });
    return extensions;
}

static NSSet<NSString *> *HDProtectedBaseNames(void) {
    static NSSet<NSString *> *names;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        names = [NSSet setWithArray:@[
            @"wcdb.dat",
            @"keychain-2.db", @"keychain-3.db",
            @"tcc.db",
            @"mm.sqlite", @"mm.sqlite-wal", @"mm.sqlite-shm"
        ]];
    });
    return names;
}

NSString *HDCleanPolicyNormalizePath(NSString *path) {
    if (![path isKindOfClass:NSString.class] || path.length == 0) return @"";
    if (![path isAbsolutePath]) return @"";

    NSArray<NSString *> *parts = [path componentsSeparatedByString:@"/"];
    NSMutableArray<NSString *> *stack = [NSMutableArray array];
    for (NSString *part in parts) {
        if (part.length == 0 || [part isEqualToString:@"."]) continue;
        if ([part isEqualToString:@".."]) {
            if (stack.count == 0) return @"";
            [stack removeLastObject];
            continue;
        }
        [stack addObject:part];
    }

    NSString *normalized = stack.count
        ? [@"/" stringByAppendingString:[stack componentsJoinedByString:@"/"]]
        : @"/";
    if ([normalized isEqualToString:@"/var"]) normalized = @"/private/var";
    else if ([normalized hasPrefix:@"/var/"]) {
        normalized = [@"/private" stringByAppendingString:normalized];
    }
    return normalized;
}

NSArray<NSString *> *HDCleanPolicyAllowedContainerRoots(void) {
    static NSArray<NSString *> *roots;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        roots = @[
            @"/private/var/mobile/Containers/Data/Application",
            @"/private/var/mobile/Containers/Shared/AppGroup",
            @"/private/var/mobile/Containers/Data/PluginKitPlugin"
        ];
    });
    return roots;
}

NSString *HDCleanPolicyMatchedRoot(NSString *path) {
    NSString *normalized = HDCleanPolicyNormalizePath(path);
    if (normalized.length == 0) return nil;
    for (NSString *root in HDCleanPolicyAllowedContainerRoots()) {
        if ([normalized isEqualToString:root]) return root;
        if ([normalized hasPrefix:[root stringByAppendingString:@"/"]]) return root;
    }
    return nil;
}

BOOL HDCleanPolicyIsFixedSandboxDirectory(NSString *relativePath) {
    if (![relativePath isKindOfClass:NSString.class] || relativePath.length == 0) return NO;
    NSArray<NSString *> *components = [relativePath componentsSeparatedByString:@"/"];
    if (components.count != 1) return NO;
    return [HDFixedSandboxDirectoryNames() containsObject:components.firstObject.lowercaseString];
}

BOOL HDCleanPolicyIsCleanupCandidateName(NSString *name) {
    if (![name isKindOfClass:NSString.class] || name.length == 0) return NO;
    return [HDCleanupCandidateDirectoryNames() containsObject:name.lowercaseString];
}

BOOL HDCleanPolicyIsProtectedFile(NSString *fileName) {
    if (![fileName isKindOfClass:NSString.class] || fileName.length == 0) return NO;
    NSString *lower = fileName.lowercaseString;
    if ([HDProtectedBaseNames() containsObject:lower]) return YES;
    NSString *ext = lower.pathExtension;
    if (ext.length && [HDProtectedExtensions() containsObject:ext]) return YES;
    return NO;
}

BOOL HDCleanPolicyEvaluateRelativeDirectoryPath(NSString *relativePath,
                                               NSString * _Nullable * _Nullable outReason) {
    if (![relativePath isKindOfClass:NSString.class] || relativePath.length == 0) {
        if (outReason) *outReason = HDCleanPolicyReasonEmptyPath;
        return NO;
    }
    if ([relativePath isAbsolutePath]) {
        if (outReason) *outReason = HDCleanPolicyReasonAbsolutePath;
        return NO;
    }

    NSArray<NSString *> *components = [relativePath componentsSeparatedByString:@"/"];
    if (components.count == 0 || components.count > 16) {
        if (outReason) *outReason = HDCleanPolicyReasonInvalidComponent;
        return NO;
    }

    for (NSString *component in components) {
        if (component.length == 0 || [component isEqualToString:@"."] || [component isEqualToString:@".."]) {
            if (outReason) *outReason = HDCleanPolicyReasonInvalidComponent;
            return NO;
        }
    }

    if (HDCleanPolicyIsFixedSandboxDirectory(relativePath)) {
        if (outReason) *outReason = HDCleanPolicyReasonFixedSandboxDirectory;
        return NO;
    }

    if (outReason) *outReason = HDCleanPolicyReasonOK;
    return YES;
}
