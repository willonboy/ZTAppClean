//
//  HDCleaner.m
//  SodaClean
//
//  Created by zt on 2026/12/17.
//

#import "HDCleaner.h"
#import "HDCleanPolicy.h"
#import "Hotd0gShim.h"

#import <dirent.h>
#import <dlfcn.h>
#import <errno.h>
#import <fcntl.h>
#import <string.h>
#import <sys/stat.h>
#import <sys/time.h>
#import <unistd.h>

#pragma mark - shared helpers

static unsigned long long HDNow(void) {
    struct timeval tv;
    gettimeofday(&tv, NULL);
    return (unsigned long long)tv.tv_sec * 1000ULL + (unsigned long long)tv.tv_usec / 1000ULL;
}

static NSString *HDSanitizedFileComponent(NSString *raw, NSString *fallback) {
    NSMutableString *out = [NSMutableString string];
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:
        @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-"];
    for (NSUInteger i = 0; i < raw.length; i++) {
        unichar c = [raw characterAtIndex:i];
        if ([allowed characterIsMember:c]) [out appendFormat:@"%C", c];
        else [out appendString:@"_"];
    }
    while ([out hasPrefix:@"."]) [out deleteCharactersInRange:NSMakeRange(0, 1)];
    if (out.length == 0) return fallback;
    if (out.length > 80) out = [[out substringToIndex:80] mutableCopy];
    return out;
}

static NSString *HDTimestampString(void) {
    static NSDateFormatter *formatter;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        formatter = [NSDateFormatter new];
        formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        formatter.dateFormat = @"yyyyMMdd-HHmmss-SSS";
    });
    @synchronized (formatter) {
        return [formatter stringFromDate:[NSDate date]];
    }
}

static NSString *HDExportsDirectory(void) {
    NSString *docs = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) firstObject];
    if (docs.length == 0) return nil;
    return [docs stringByAppendingPathComponent:@"Exports"];
}

static id HDCallObject(id target, NSString *selectorName) {
    SEL sel = NSSelectorFromString(selectorName);
    if (!target || ![target respondsToSelector:sel]) return nil;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
    return [target performSelector:sel];
#pragma clang diagnostic pop
}

/// Converts an absolute path under an allowed container root (for example
/// `.../Data/Application/<UUID>/Library/Caches`) into a path relative to that
/// container (`Library/Caches`). Returns nil for the container root itself.
static NSString *HDContainerRelativePath(NSString *path, NSString *allowedRoot) {
    if (![path hasPrefix:[allowedRoot stringByAppendingString:@"/"]]) return nil;
    NSString *rootRelative = [path substringFromIndex:allowedRoot.length + 1];
    NSArray<NSString *> *components = [rootRelative componentsSeparatedByString:@"/"];
    if (components.count == 0) return nil;
    BOOL isContainerPoolRoot = [allowedRoot isEqualToString:@"/private/var/mobile/Containers/Data/Application"] ||
        [allowedRoot isEqualToString:@"/private/var/mobile/Containers/Shared/AppGroup"] ||
        [allowedRoot isEqualToString:@"/private/var/mobile/Containers/Data/PluginKitPlugin"];
    if (isContainerPoolRoot) {
        if (components.count < 2) return nil;
        return [[components subarrayWithRange:NSMakeRange(1, components.count - 1)]
            componentsJoinedByString:@"/"];
    }
    return rootRelative;
}

#pragma mark - scan

@interface HDCleanScanContext : NSObject
@property (nonatomic) NSUInteger maxDepth;
@property (nonatomic) NSUInteger maxItems;
@property (nonatomic) NSUInteger itemCount;
@property (nonatomic) BOOL truncated;
@property (nonatomic) BOOL depthTruncated;
@property (nonatomic) NSUInteger errors;
@property (nonatomic, strong) NSMutableArray<NSDictionary<NSString *, id> *> *directories;
@end

@implementation HDCleanScanContext
@end

static NSString *HDReadContainerIdentifier(NSString *childPath);

typedef struct {
    unsigned long long bytes;
    unsigned long long files;
    unsigned long long dirs;
    unsigned long long protectedFiles;
    unsigned long long symlinks;
    unsigned long long special;
    BOOL unreadable;
    BOOL truncated;
} HDTreeStats;

static HDTreeStats HDScanDirectory(NSString *dirPath,
                                   NSString *treeRoot,
                                   NSString *relativePath,
                                   NSUInteger depth,
                                   HDCleanScanContext *ctx) {
    HDTreeStats stats = {0};
    stats.dirs = 1;

    BOOL cleanable = NO;
    NSString *reason = @"root";
    if (relativePath.length) {
        cleanable = HDCleanPolicyEvaluateRelativeDirectoryPath(relativePath, &reason);
        if (!reason) reason = @"";
    }

    BOOL unreadable = NO;
    DIR *dir = opendir(dirPath.fileSystemRepresentation);
    if (!dir) {
        unreadable = YES;
        stats.unreadable = YES;
        stats.truncated = YES;
        ctx.errors++;
    } else {
        struct dirent *entry;
        while ((entry = readdir(dir))) {
            if (!strcmp(entry->d_name, ".") || !strcmp(entry->d_name, "..")) continue;
            if (ctx.itemCount >= ctx.maxItems) {
                ctx.truncated = YES;
                stats.truncated = YES;
                break;
            }
            ctx.itemCount++;

            NSString *childName = @(entry->d_name);
            if (childName.length == 0) {
                ctx.errors++;
                continue;
            }
            NSString *childPath = [dirPath stringByAppendingPathComponent:childName];
            NSString *childRelative = relativePath.length
                ? [relativePath stringByAppendingPathComponent:childName]
                : childName;

            struct stat st;
            if (lstat(childPath.fileSystemRepresentation, &st) != 0) {
                ctx.errors++;
                continue;
            }

            if (S_ISDIR(st.st_mode)) {
                if (depth < ctx.maxDepth) {
                    HDTreeStats sub = HDScanDirectory(childPath, treeRoot, childRelative, depth + 1, ctx);
                    stats.bytes += sub.bytes;
                    stats.files += sub.files;
                    stats.dirs += sub.dirs;
                    stats.protectedFiles += sub.protectedFiles;
                    stats.symlinks += sub.symlinks;
                    stats.special += sub.special;
                    if (sub.unreadable) stats.unreadable = YES;
                    if (sub.truncated) stats.truncated = YES;
                } else {
                    ctx.depthTruncated = YES;
                    stats.truncated = YES;
                    stats.dirs += 1;
                }
            } else if (S_ISREG(st.st_mode)) {
                stats.bytes += (unsigned long long)st.st_size;
                stats.files++;
                if (HDCleanPolicyIsProtectedFile(childName)) stats.protectedFiles++;
            } else if (S_ISLNK(st.st_mode)) {
                stats.symlinks++;
            } else {
                stats.special++;
            }
        }
        closedir(dir);
    }

    if (relativePath.length) {
        NSDictionary *record = @{
            @"path": dirPath,
            @"rootPath": treeRoot,
            @"relativePath": relativePath,
            @"name": relativePath.lastPathComponent ?: @"",
            @"depth": @(depth),
            @"bytes": @(stats.bytes),
            @"fileCount": @(stats.files),
            @"dirCount": @(stats.dirs),
            @"protectedFiles": @(stats.protectedFiles),
            @"cleanable": @(cleanable && !unreadable),
            @"reason": reason ?: @"",
            @"unreadable": @(unreadable),
            @"truncated": @(stats.truncated),
        };
        [ctx.directories addObject:record];
    }
    return stats;
}

static NSDictionary<NSString *, id> *HDCleanScanTreeCore(NSString *rootPath,
                                                         NSArray<NSString *> *extraRoots,
                                                         NSUInteger maxDepth,
                                                         NSUInteger maxItems) {
    unsigned long long started = HDNow();
    NSString *root = HDCleanPolicyNormalizePath(rootPath);
    if (root.length == 0) {
        return @{ @"ok": @NO, @"error": @"invalid-root", @"root": rootPath ?: @"",
                  @"directories": @[], @"candidates": @[] };
    }

    struct stat st;
    if (lstat(root.fileSystemRepresentation, &st) != 0) {
        return @{ @"ok": @NO, @"error": [NSString stringWithFormat:@"lstat errno=%d", errno],
                  @"root": root, @"directories": @[], @"candidates": @[] };
    }
    if (S_ISLNK(st.st_mode) || !S_ISDIR(st.st_mode)) {
        return @{ @"ok": @NO, @"error": @"root is not a real directory",
                  @"root": root, @"directories": @[], @"candidates": @[] };
    }

    HDCleanScanContext *ctx = [HDCleanScanContext new];
    ctx.maxDepth = maxDepth;
    ctx.maxItems = maxItems;
    ctx.directories = [NSMutableArray array];

    HDTreeStats total = HDScanDirectory(root, root, @"", 0, ctx);
    if (total.unreadable) {
        return @{ @"ok": @NO, @"error": @"cannot open root directory",
                  @"root": root, @"directories": @[], @"candidates": @[] };
    }

    // App Group containers are attributed to the owning app by iOS Settings.
    // Include them as a separate top-level tree section so totals match and
    // their directories remain visible and cleanable.
    NSMutableArray<NSString *> *groupRoots = [NSMutableArray array];
    NSMutableSet<NSString *> *seenGroups = [NSMutableSet set];
    NSString *appGroupPool = @"/private/var/mobile/Containers/Shared/AppGroup";
    NSString *appGroupPrefix = [appGroupPool stringByAppendingString:@"/"];
    for (NSString *rawExtra in extraRoots ?: @[]) {
        NSString *extra = HDCleanPolicyNormalizePath(rawExtra);
        if (extra.length == 0 || ![extra hasPrefix:appGroupPrefix]) continue;
        NSString *leaf = [extra substringFromIndex:appGroupPrefix.length];
        if (leaf.length == 0 || [leaf containsString:@"/"]) continue;
        if (![seenGroups containsObject:extra]) {
            struct stat extraStat;
            if (lstat(extra.fileSystemRepresentation, &extraStat) == 0 &&
                S_ISDIR(extraStat.st_mode) && !S_ISLNK(extraStat.st_mode)) {
                [seenGroups addObject:extra];
                [groupRoots addObject:extra];
            }
        }
    }

    unsigned long long groupBytes = 0;
    NSUInteger groupIndex = 0;
    for (NSString *groupRoot in groupRoots) {
        groupIndex++;
        HDTreeStats groupStats = HDScanDirectory(groupRoot, groupRoot, @"", 0, ctx);
        NSString *name = groupIndex == 1 ? @"App Group"
            : [NSString stringWithFormat:@"App Group %lu", (unsigned long)groupIndex];
        NSDictionary *wrapper = @{
            @"path": groupRoot,
            @"rootPath": groupRoot,
            @"relativePath": @"",
            @"name": name,
            @"depth": @0,
            @"bytes": @(groupStats.bytes),
            @"fileCount": @(groupStats.files),
            @"dirCount": @(groupStats.dirs),
            @"protectedFiles": @(groupStats.protectedFiles),
            @"cleanable": @NO,
            @"reason": @"app-group-root",
            @"unreadable": @(groupStats.unreadable),
            @"truncated": @(groupStats.truncated),
        };
        [ctx.directories addObject:wrapper];
        groupBytes += groupStats.bytes;
        total.bytes += groupStats.bytes;
        total.files += groupStats.files;
        total.dirs += groupStats.dirs;
        total.protectedFiles += groupStats.protectedFiles;
        total.symlinks += groupStats.symlinks;
        total.special += groupStats.special;
    }

    NSArray<NSDictionary<NSString *, id> *> *directories = [ctx.directories copy];
    directories = [directories sortedArrayUsingComparator:^NSComparisonResult(
        NSDictionary<NSString *, id> *a, NSDictionary<NSString *, id> *b) {
        unsigned long long ab = [a[@"bytes"] unsignedLongLongValue];
        unsigned long long bb = [b[@"bytes"] unsignedLongLongValue];
        if (ab != bb) return ab > bb ? NSOrderedAscending : NSOrderedDescending;
        NSComparisonResult result = [a[@"relativePath"] localizedStandardCompare:b[@"relativePath"]];
        if (result != NSOrderedSame) return result;
        return [a[@"path"] localizedStandardCompare:b[@"path"]];
    }];

    // Quick-cleanup candidates only include directories whose own name matches
    // the case-insensitive whitelist. Keep the top-most matching directory when
    // a candidate is nested inside another candidate so bytes are not counted
    // twice. Compare full paths so candidates in different roots stay separate.
    NSArray<NSDictionary<NSString *, id> *> *byDepth = [directories sortedArrayUsingComparator:^NSComparisonResult(
        NSDictionary<NSString *, id> *a, NSDictionary<NSString *, id> *b) {
        NSUInteger ad = [a[@"depth"] unsignedIntegerValue];
        NSUInteger bd = [b[@"depth"] unsignedIntegerValue];
        if (ad != bd) return ad < bd ? NSOrderedAscending : NSOrderedDescending;
        return [a[@"path"] localizedStandardCompare:b[@"path"]];
    }];

    NSMutableArray<NSString *> *candidatePaths = [NSMutableArray array];
    NSMutableArray<NSDictionary<NSString *, id> *> *candidates = [NSMutableArray array];
    for (NSDictionary<NSString *, id> *record in byDepth) {
        if (![record[@"cleanable"] boolValue]) continue;
        NSString *relative = record[@"relativePath"];
        NSString *path = record[@"path"];
        if (!HDCleanPolicyIsCleanupCandidateName(relative.lastPathComponent)) continue;
        BOOL nested = NO;
        for (NSString *existing in candidatePaths) {
            if ([path hasPrefix:[existing stringByAppendingString:@"/"]]) {
                nested = YES;
                break;
            }
        }
        if (nested) continue;
        [candidatePaths addObject:path];
        [candidates addObject:record];
    }
    [candidates sortUsingComparator:^NSComparisonResult(
        NSDictionary<NSString *, id> *a, NSDictionary<NSString *, id> *b) {
        unsigned long long ab = [a[@"bytes"] unsignedLongLongValue];
        unsigned long long bb = [b[@"bytes"] unsignedLongLongValue];
        if (ab != bb) return ab > bb ? NSOrderedAscending : NSOrderedDescending;
        NSComparisonResult result = [a[@"relativePath"] localizedStandardCompare:b[@"relativePath"]];
        if (result != NSOrderedSame) return result;
        return [a[@"path"] localizedStandardCompare:b[@"path"]];
    }];

    unsigned long long cleanableBytes = 0;
    for (NSDictionary<NSString *, id> *c in candidates) {
        cleanableBytes += [c[@"bytes"] unsignedLongLongValue];
    }

    double elapsed = (double)(HDNow() - started) / 1000.0;
    return @{
        @"ok": @YES,
        @"root": root,
        @"groupRoots": [groupRoots copy],
        @"groupBytes": @(groupBytes),
        @"totalBytes": @(total.bytes),
        @"fileCount": @(total.files),
        @"dirCount": @(total.dirs),
        @"protectedFiles": @(total.protectedFiles),
        @"symlinkCount": @(total.symlinks),
        @"specialCount": @(total.special),
        @"errorCount": @(ctx.errors),
        @"truncated": @(ctx.truncated || ctx.depthTruncated),
        @"maxDepth": @(maxDepth),
        @"maxItems": @(maxItems),
        @"elapsed": @(elapsed),
        @"cleanableBytes": @(cleanableBytes),
        @"directories": directories,
        @"candidates": [candidates copy],
    };
}

NSDictionary<NSString *, id> *HDCleanScanTree(NSString *rootPath,
                                              NSUInteger maxDepth,
                                              NSUInteger maxItems) {
    return HDCleanScanTreeCore(rootPath, nil, maxDepth, maxItems);
}

NSDictionary<NSString *, id> *HDCleanScanTreeWithExtraRoots(NSString *rootPath,
                                                            NSArray<NSString *> *extraRoots,
                                                            NSUInteger maxDepth,
                                                            NSUInteger maxItems) {
    return HDCleanScanTreeCore(rootPath, extraRoots, maxDepth, maxItems);
}

#pragma mark - safe delete

typedef struct {
    unsigned long long bytes;
    unsigned long long files;
    unsigned long long dirs;
    unsigned long long skippedProtected;
    unsigned long long skippedProtectedBytes;
    unsigned long long symlinks;
    unsigned long long errors;
} HDDeleteStats;

/// Returns YES when something was left behind (failed unlink, unreadable
/// directory) so the directory itself cannot be removed.
static BOOL HDDeleteDirectoryContents(NSString *dirPath, HDDeleteStats *stats) {
    BOOL leftover = NO;
    DIR *dir = opendir(dirPath.fileSystemRepresentation);
    if (!dir) {
        stats->errors++;
        return YES;
    }

    struct dirent *entry;
    while ((entry = readdir(dir))) {
        if (!strcmp(entry->d_name, ".") || !strcmp(entry->d_name, "..")) continue;
        NSString *name = @(entry->d_name);
        if (name.length == 0) {
            stats->errors++;
            leftover = YES;
            continue;
        }
        NSString *childPath = [dirPath stringByAppendingPathComponent:name];
        struct stat st;
        if (lstat(childPath.fileSystemRepresentation, &st) != 0) {
            stats->errors++;
            leftover = YES;
            continue;
        }

        if (S_ISDIR(st.st_mode)) {
            BOOL childLeft = HDDeleteDirectoryContents(childPath, stats);
            if (childLeft) {
                leftover = YES;
            } else if (rmdir(childPath.fileSystemRepresentation) == 0) {
                stats->dirs++;
            } else if (errno != ENOTEMPTY && errno != EEXIST) {
                stats->errors++;
                leftover = YES;
            } else {
                leftover = YES;
            }
        } else if (S_ISREG(st.st_mode)) {
            if (unlink(childPath.fileSystemRepresentation) != 0) {
                stats->errors++;
                leftover = YES;
                continue;
            }
            stats->bytes += (unsigned long long)st.st_size;
            stats->files++;
        } else if (S_ISLNK(st.st_mode)) {
            if (unlink(childPath.fileSystemRepresentation) != 0) {
                stats->errors++;
                leftover = YES;
                continue;
            }
            stats->symlinks++;
            stats->files++;
        } else {
            // Sockets, fifos and device nodes can be unlinked without following them.
            if (unlink(childPath.fileSystemRepresentation) != 0) {
                stats->errors++;
                leftover = YES;
                continue;
            }
            stats->files++;
        }
    }
    closedir(dir);
    return leftover;
}

/// Returns nil when the path is allowed, otherwise a human readable reason.
/// Both files and directories are accepted; the final component may itself be
/// a symlink (the link entry is removed without following its target), but
/// intermediate path components must not be symlinks.
static NSString *HDValidateDeleteTargetInRoots(NSString *rawPath,
                                               NSArray<NSString *> *roots,
                                               NSString * _Nullable * _Nullable outPath) {
    NSString *path = HDCleanPolicyNormalizePath(rawPath);
    if (path.length == 0) return @"invalid path";
    if (outPath) *outPath = path;

    NSString *root = nil;
    for (NSString *candidate in roots) {
        NSString *normalizedRoot = HDCleanPolicyNormalizePath(candidate);
        if (normalizedRoot.length == 0) continue;
        if ([path isEqualToString:normalizedRoot]) return @"refusing to delete a container root";
        if ([path hasPrefix:[normalizedRoot stringByAppendingString:@"/"]]) {
            root = normalizedRoot;
            break;
        }
    }
    if (!root) return @"path is outside allowed container roots";

    NSString *relative = [path substringFromIndex:root.length + 1];
    NSString *containerRelative = HDContainerRelativePath(path, root);
    if (containerRelative.length == 0) {
        return @"refusing to delete a container root";
    }
    NSString *policyReason = nil;
    if (!HDCleanPolicyEvaluateRelativeDirectoryPath(containerRelative, &policyReason)) {
        return policyReason ?: @"policy rejected path";
    }

    // Refuse if any component between the container root and the target's
    // parent is a symlink. This prevents a path from being resolved to a
    // different location.
    NSArray<NSString *> *components = [relative componentsSeparatedByString:@"/"];
    NSString *cursor = root;
    NSUInteger parentCount = components.count > 0 ? components.count - 1 : 0;
    for (NSUInteger index = 0; index < parentCount; index++) {
        cursor = [cursor stringByAppendingPathComponent:components[index]];
        struct stat st;
        if (lstat(cursor.fileSystemRepresentation, &st) != 0) {
            return [NSString stringWithFormat:@"lstat failed errno=%d", errno];
        }
        if (S_ISLNK(st.st_mode)) return @"path contains symlink component";
    }

    struct stat finalStat;
    if (lstat(path.fileSystemRepresentation, &finalStat) != 0) {
        return [NSString stringWithFormat:@"lstat failed errno=%d", errno];
    }
    return nil;
}

static NSDictionary<NSString *, id> *HDCleanDeleteItemsCore(NSArray<NSString *> *paths,
                                                           NSArray<NSString *> *roots) {
    NSMutableArray<NSDictionary<NSString *, id> *> *results = [NSMutableArray array];
    unsigned long long totalReclaimed = 0;
    unsigned long long totalFiles = 0;
    unsigned long long totalDirs = 0;
    unsigned long long totalSkipped = 0;
    BOOL allAllowed = paths.count > 0;
    unsigned long long totalErrors = 0;

    for (NSString *rawPath in paths) {
        NSString *path = rawPath;
        NSString *reason = HDValidateDeleteTargetInRoots(rawPath, roots, &path);
        if (reason) {
            allAllowed = NO;
            [results addObject:@{
                @"path": path ?: rawPath ?: @"",
                @"allowed": @NO,
                @"reason": reason,
                @"reclaimedBytes": @0,
                @"files": @0,
                @"dirs": @0,
                @"skippedProtected": @0,
                @"skippedProtectedBytes": @0,
                @"isDirectory": @NO,
                @"isSymlink": @NO,
                @"errors": @0,
            }];
            continue;
        }

        HDDeleteStats stats = {0};
        BOOL leftover = NO;
        BOOL isDirectory = NO;
        BOOL isSymlink = NO;
        struct stat finalStat;
        if (lstat(path.fileSystemRepresentation, &finalStat) != 0) {
            stats.errors++;
        } else if (S_ISDIR(finalStat.st_mode)) {
            isDirectory = YES;
            leftover = HDDeleteDirectoryContents(path, &stats);
            if (!leftover) {
                if (rmdir(path.fileSystemRepresentation) == 0) {
                    stats.dirs++;
                } else if (errno != ENOTEMPTY && errno != EEXIST) {
                    stats.errors++;
                } else {
                    leftover = YES;
                }
            }
        } else if (S_ISREG(finalStat.st_mode)) {
            if (unlink(path.fileSystemRepresentation) != 0) {
                stats.errors++;
                leftover = YES;
            } else {
                stats.bytes += (unsigned long long)finalStat.st_size;
                stats.files++;
            }
        } else if (S_ISLNK(finalStat.st_mode)) {
            isSymlink = YES;
            if (unlink(path.fileSystemRepresentation) != 0) {
                stats.errors++;
                leftover = YES;
            } else {
                stats.symlinks++;
                stats.files++;
            }
        } else {
            if (unlink(path.fileSystemRepresentation) != 0) {
                stats.errors++;
                leftover = YES;
            } else {
                stats.files++;
            }
        }
        if (stats.errors > 0) allAllowed = NO;
        totalReclaimed += stats.bytes;
        totalFiles += stats.files;
        totalDirs += stats.dirs;
        totalSkipped += stats.skippedProtected;
        totalErrors += stats.errors;

        [results addObject:@{
            @"path": path,
            @"allowed": @YES,
            @"reason": stats.errors ? @"completed-with-errors" : @"ok",
            @"reclaimedBytes": @(stats.bytes),
            @"files": @(stats.files),
            @"dirs": @(stats.dirs),
            @"skippedProtected": @(stats.skippedProtected),
            @"skippedProtectedBytes": @(stats.skippedProtectedBytes),
            @"symlinks": @(stats.symlinks),
            @"isDirectory": @(isDirectory),
            @"isSymlink": @(isSymlink),
            @"errors": @(stats.errors),
            @"leftover": @(leftover),
        }];
    }

    return @{
        @"ok": @(allAllowed && totalErrors == 0),
        @"results": [results copy],
        @"totalReclaimedBytes": @(totalReclaimed),
        @"totalFiles": @(totalFiles),
        @"totalDirs": @(totalDirs),
        @"totalSkippedProtected": @(totalSkipped),
        @"totalErrors": @(totalErrors),
    };
}

NSDictionary<NSString *, id> *HDCleanDeleteItems(NSArray<NSString *> *paths) {
    return HDCleanDeleteItemsCore(paths, HDCleanPolicyAllowedContainerRoots());
}

#ifdef SODACLEAN_TESTING
NSDictionary<NSString *, id> *HDCleanDeleteItemsWithRoots(NSArray<NSString *> *paths,
                                                         NSArray<NSString *> *roots) {
    return HDCleanDeleteItemsCore(paths, roots);
}
#endif

#pragma mark - export

NSDictionary<NSString *, id> *HDCleanExportReport(NSDictionary<NSString *, id> *scanResult,
                                                  NSString *preferredName) {
    if (!scanResult) return @{ @"ok": @NO, @"error": @"no scan result" };
    NSError *jsonError = nil;
    NSData *json = [NSJSONSerialization dataWithJSONObject:scanResult
                                                   options:(NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys)
                                                     error:&jsonError];
    if (!json) {
        return @{ @"ok": @NO, @"error": jsonError.localizedDescription ?: @"json encode failed" };
    }

    NSString *exports = HDExportsDirectory();
    if (exports.length == 0) return @{ @"ok": @NO, @"error": @"no Documents directory" };
    NSFileManager *fm = [NSFileManager defaultManager];
    NSError *dirError = nil;
    if (![fm createDirectoryAtPath:exports withIntermediateDirectories:YES attributes:nil error:&dirError]) {
        return @{ @"ok": @NO, @"error": dirError.localizedDescription ?: @"create exports directory failed" };
    }

    NSString *base = HDSanitizedFileComponent(preferredName, @"clean-report");
    NSString *fileName = [NSString stringWithFormat:@"%@-%@.json", base, HDTimestampString()];
    NSString *fullPath = [exports stringByAppendingPathComponent:fileName];
    NSError *writeError = nil;
    if (![json writeToFile:fullPath options:NSDataWritingAtomic error:&writeError]) {
        return @{ @"ok": @NO, @"error": writeError.localizedDescription ?: @"write report failed" };
    }
    return @{ @"ok": @YES, @"path": fullPath, @"bytes": @(json.length) };
}

typedef struct {
    unsigned long long bytes;
    unsigned long long files;
    unsigned long long dirs;
    unsigned long long skippedSymlinks;
    unsigned long long skippedSpecial;
    unsigned long long errors;
} HDExportStats;

static BOOL HDCopyRegularFile(NSString *srcPath, NSString *dstPath, HDExportStats *stats) {
    int inFD = open(srcPath.fileSystemRepresentation, O_RDONLY);
    if (inFD < 0) {
        stats->errors++;
        return NO;
    }
    struct stat st;
    if (fstat(inFD, &st) != 0) {
        close(inFD);
        stats->errors++;
        return NO;
    }
    int outFD = open(dstPath.fileSystemRepresentation, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (outFD < 0) {
        close(inFD);
        stats->errors++;
        return NO;
    }

    uint8_t *buffer = malloc(64 * 1024);
    if (!buffer) {
        close(inFD);
        close(outFD);
        unlink(dstPath.fileSystemRepresentation);
        stats->errors++;
        return NO;
    }

    BOOL ok = YES;
    for (;;) {
        ssize_t n = read(inFD, buffer, 64 * 1024);
        if (n < 0) {
            if (errno == EINTR) continue;
            ok = NO;
            break;
        }
        if (n == 0) break;
        ssize_t written = 0;
        while (written < n) {
            ssize_t w = write(outFD, buffer + written, (size_t)(n - written));
            if (w < 0) {
                if (errno == EINTR) continue;
                ok = NO;
                break;
            }
            written += w;
        }
        if (!ok) break;
    }
    free(buffer);
    close(inFD);
    if (close(outFD) != 0) ok = NO;
    if (!ok) {
        unlink(dstPath.fileSystemRepresentation);
        stats->errors++;
        return NO;
    }
    stats->bytes += (unsigned long long)st.st_size;
    stats->files++;
    return YES;
}

static BOOL HDCopyTree(NSString *srcPath, NSString *dstPath, HDExportStats *stats) {
    struct stat st;
    if (lstat(srcPath.fileSystemRepresentation, &st) != 0) {
        stats->errors++;
        return NO;
    }
    if (S_ISLNK(st.st_mode)) {
        stats->skippedSymlinks++;
        return YES;
    }
    if (S_ISREG(st.st_mode)) {
        return HDCopyRegularFile(srcPath, dstPath, stats);
    }
    if (!S_ISDIR(st.st_mode)) {
        stats->skippedSpecial++;
        return YES;
    }

    if (mkdir(dstPath.fileSystemRepresentation, 0755) != 0) {
        stats->errors++;
        return NO;
    }
    stats->dirs++;
    DIR *dir = opendir(srcPath.fileSystemRepresentation);
    if (!dir) {
        stats->errors++;
        return NO;
    }
    BOOL ok = YES;
    struct dirent *entry;
    while ((entry = readdir(dir))) {
        if (!strcmp(entry->d_name, ".") || !strcmp(entry->d_name, "..")) continue;
        NSString *name = @(entry->d_name);
        if (name.length == 0) {
            stats->errors++;
            ok = NO;
            continue;
        }
        NSString *childSrc = [srcPath stringByAppendingPathComponent:name];
        NSString *childDst = [dstPath stringByAppendingPathComponent:name];
        if (!HDCopyTree(childSrc, childDst, stats)) ok = NO;
    }
    closedir(dir);
    return ok;
}

static NSDictionary<NSString *, id> *HDCleanExportItemCore(NSString *sourcePath,
                                                         NSString *exportName,
                                                         NSArray<NSString *> *roots) {
    NSString *src = HDCleanPolicyNormalizePath(sourcePath);
    if (src.length == 0) return @{ @"ok": @NO, @"error": @"invalid source path" };

    NSString *root = nil;
    for (NSString *candidate in roots) {
        NSString *normalizedRoot = HDCleanPolicyNormalizePath(candidate);
        if (normalizedRoot.length == 0) continue;
        if ([src isEqualToString:normalizedRoot]) {
            return @{ @"ok": @NO, @"error": @"refusing to export a whole container root" };
        }
        if ([src hasPrefix:[normalizedRoot stringByAppendingString:@"/"]]) {
            root = normalizedRoot;
            break;
        }
    }
    if (!root) return @{ @"ok": @NO, @"error": @"source is outside allowed container roots" };

    NSArray<NSString *> *components = [[src substringFromIndex:root.length + 1] componentsSeparatedByString:@"/"];
    NSString *cursor = root;
    for (NSString *component in components) {
        cursor = [cursor stringByAppendingPathComponent:component];
        struct stat st;
        if (lstat(cursor.fileSystemRepresentation, &st) != 0) {
            return @{ @"ok": @NO, @"error": [NSString stringWithFormat:@"source lstat failed errno=%d", errno] };
        }
        if (S_ISLNK(st.st_mode)) return @{ @"ok": @NO, @"error": @"source contains symlink component" };
    }

    NSString *exports = HDExportsDirectory();
    if (exports.length == 0) return @{ @"ok": @NO, @"error": @"no Documents directory" };
    NSFileManager *fm = [NSFileManager defaultManager];
    NSError *dirError = nil;
    if (![fm createDirectoryAtPath:exports withIntermediateDirectories:YES attributes:nil error:&dirError]) {
        return @{ @"ok": @NO, @"error": dirError.localizedDescription ?: @"create exports directory failed" };
    }

    NSString *base = HDSanitizedFileComponent(exportName.length ? exportName : src.lastPathComponent, @"export");
    NSString *folderName = [NSString stringWithFormat:@"%@-%@", base, HDTimestampString()];
    NSString *destFolder = [exports stringByAppendingPathComponent:folderName];
    if (![fm createDirectoryAtPath:destFolder withIntermediateDirectories:YES attributes:nil error:&dirError]) {
        return @{ @"ok": @NO, @"error": dirError.localizedDescription ?: @"create export folder failed" };
    }

    NSString *leaf = HDSanitizedFileComponent(src.lastPathComponent, @"item");
    NSString *destPath = [destFolder stringByAppendingPathComponent:leaf];
    HDExportStats stats = {0};
    BOOL ok = HDCopyTree(src, destPath, &stats);
    return @{
        @"ok": @(ok && stats.errors == 0),
        @"source": src,
        @"path": destPath,
        @"bytes": @(stats.bytes),
        @"files": @(stats.files),
        @"dirs": @(stats.dirs),
        @"skippedSymlinks": @(stats.skippedSymlinks),
        @"skippedSpecial": @(stats.skippedSpecial),
        @"errors": @(stats.errors),
        @"error": (ok && stats.errors == 0) ? @"" : @"copy completed with errors",
    };
}

NSDictionary<NSString *, id> *HDCleanExportItem(NSString *sourcePath, NSString *exportName) {
    return HDCleanExportItemCore(sourcePath, exportName, HDCleanPolicyAllowedContainerRoots());
}

#ifdef SODACLEAN_TESTING
NSDictionary<NSString *, id> *HDCleanExportItemWithRoots(NSString *sourcePath,
                                                        NSString *exportName,
                                                        NSArray<NSString *> *roots) {
    return HDCleanExportItemCore(sourcePath, exportName, roots);
}
#endif

#pragma mark - container discovery

static NSData *HDReadFileDataAtPath(NSString *path) {
    int fd = open(path.fileSystemRepresentation, O_RDONLY);
    if (fd < 0) return nil;
    struct stat st;
    if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode) || st.st_size <= 0 || st.st_size > 4 * 1024 * 1024) {
        close(fd);
        return nil;
    }
    NSMutableData *data = [NSMutableData dataWithLength:(NSUInteger)st.st_size];
    NSUInteger total = 0;
    while (total < data.length) {
        ssize_t got = read(fd, (uint8_t *)data.mutableBytes + total, data.length - total);
        if (got <= 0) break;
        total += (NSUInteger)got;
    }
    close(fd);
    if (total == 0) return nil;
    data.length = total;
    return [data copy];
}

static NSDictionary *HDMetadataDictionaryFromData(NSData *data) {
    if (data.length == 0) return nil;
    id plist = nil;
    @try {
        plist = [NSPropertyListSerialization propertyListWithData:data
                                                          options:NSPropertyListImmutable
                                                           format:NULL
                                                            error:NULL];
    } @catch (NSException *exception) {
        return nil;
    }
    return [plist isKindOfClass:NSDictionary.class] ? plist : nil;
}

static NSString *HDMetadataIdentifierFromDictionary(NSDictionary *metadata) {
    if (![metadata isKindOfClass:NSDictionary.class]) return @"";
    id value = metadata[@"MCMMetadataIdentifier"];
    if ([value isKindOfClass:NSString.class] && [(NSString *)value length] > 0) return value;
    id info = metadata[@"MCMMetadataInfo"];
    if ([info isKindOfClass:NSDictionary.class]) {
        id nested = info[@"MCMMetadataIdentifier"];
        if ([nested isKindOfClass:NSString.class] && [(NSString *)nested length] > 0) return nested;
        nested = info[@"CFBundleIdentifier"];
        if ([nested isKindOfClass:NSString.class] && [(NSString *)nested length] > 0) return nested;
    }
    return @"";
}

NSString *HDCleanMetadataIdentifierFromData(NSData *data) {
    return HDMetadataIdentifierFromDictionary(HDMetadataDictionaryFromData(data));
}

@interface HDBundleToken : NSObject
@end

@implementation HDBundleToken
@end

static NSString *HDLocalizedDisplayName(NSString *name) {
    if (name.length == 0) return name;
    static NSBundle *bundle;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        bundle = [NSBundle bundleForClass:[HDBundleToken class]];
        if ([bundle pathForResource:@"Localizable" ofType:@"strings"] == nil) {
            bundle = [NSBundle mainBundle];
        }
    });
    return NSLocalizedStringFromTableInBundle(name, @"Localizable", bundle, name);
}

static NSDictionary<NSString *, NSString *> *HDKnownDisplayNameMap(void) {
    static NSDictionary<NSString *, NSString *> *map;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        map = @{
            // System apps
            @"com.apple.appstore": @"应用商店",
            @"com.apple.mobilesafari": @"Safari 浏览器",
            @"com.apple.mobilesms": @"信息",
            @"com.apple.mobilephone": @"电话",
            @"com.apple.mobilenotes": @"备忘录",
            @"com.apple.mobiletimer": @"时钟",
            @"com.apple.calculator": @"计算器",
            @"com.apple.compass": @"指南针",
            @"com.apple.measure": @"测距仪",
            @"com.apple.magnifier": @"放大器",
            @"com.apple.weather": @"天气",
            @"com.apple.health": @"健康",
            @"com.apple.reminders": @"提醒事项",
            @"com.apple.passwords": @"密码",
            @"com.apple.preview": @"预览",
            @"com.apple.previewshell": @"预览",
            @"com.apple.documentsapp": @"文件",
            @"com.apple.freeform": @"无边记",
            @"com.apple.ibooks": @"图书",
            @"com.apple.voicememos": @"语音备忘录",
            @"com.apple.findmy": @"查找",
            @"com.apple.mobileaddressbook": @"通讯录",
            @"com.apple.tips": @"应用名.提示",
            @"com.apple.testflight": @"TestFlight",
            @"com.apple.appstoreconnect": @"App Store Connect",
            @"com.apple.appleseed.feedbackassistant": @"反馈助理",
            @"com.apple.sharing.airdropui": @"隔空投送",
            @"com.apple.barcodescanner": @"扫码器",
            @"com.apple.smsfilter": @"短信过滤",
            @"com.apple.mobilemail": @"邮件",
            @"com.apple.maps": @"地图",
            @"com.apple.music": @"音乐",
            @"com.apple.podcasts": @"播客",
            @"com.apple.tv": @"应用名.视频",
            @"com.apple.shortcuts": @"快捷指令",
            @"com.apple.home": @"家庭",
            @"com.apple.translate": @"翻译",
            @"com.apple.facetime": @"FaceTime 通话",
            @"com.apple.camera": @"相机",
            @"com.apple.mobileslideshow": @"照片",
            @"com.apple.wallet": @"钱包",
            @"com.apple.stocks": @"股市",
            @"com.apple.bridge": @"Watch",
            @"com.apple.posterboard": @"墙纸",
            @"com.apple.itunescloud": @"iTunes Store",
            // Third-party apps
            @"com.tencent.xin": @"微信",
            @"com.tencent.mm": @"微信",
            @"com.tencent.ww": @"企业微信",
            @"com.tencent.mqq": @"QQ",
            @"com.tencent.meeting": @"腾讯会议",
            @"com.tencent.qqmusic": @"QQ音乐",
            @"com.tencent.ied.app.comic": @"腾讯动漫",
            @"com.laiwang.dingtalk": @"钉钉",
            @"com.alipay.iphoneclient": @"支付宝",
            @"com.taobao.taobao4iphone": @"淘宝",
            @"com.taobao.fleamarket": @"闲鱼",
            @"com.taobao.idlefish": @"闲鱼",
            @"com.360buy.jdmobile": @"京东",
            @"com.xunmeng.pinduoduo": @"拼多多",
            @"com.meituan.imeituan": @"美团",
            @"com.sankuai.meituan": @"美团",
            @"com.sina.weibo": @"微博",
            @"tv.danmaku.bilianime": @"哔哩哔哩",
            @"com.netease.cloudmusic": @"网易云音乐",
            @"com.qiyi.iphone": @"爱奇艺",
            @"com.baidu.baidumobile": @"百度",
            @"com.baidu.map": @"百度地图",
            @"com.autonavi.amap": @"高德地图",
            @"com.ss.iphone.ugc.aweme": @"抖音",
            @"com.ss.iphone.article.news": @"今日头条",
            @"com.xingin.xhs": @"小红书",
            @"com.hammerandchisel.discord": @"Discord",
            @"com.openai.chat": @"ChatGPT",
            @"com.deepseek.chat": @"DeepSeek",
            @"ai.opencode.mobilecode": @"OpenCode",
            @"com.google.gmail": @"Gmail",
            @"com.reddit.reddit": @"Reddit",
            @"com.atebits.tweetie2": @"X",
            @"com.hpbr.bosszhipin": @"BOSS直聘",
            @"com.transferwise.transferwise": @"Wise",
            @"com.eventbrite.attendee": @"Eventbrite",
            @"com.ccb.ccbdemo": @"建设银行",
            @"com.ccb.ccbmobilebank": @"建设银行",
            @"com.spdb.company.bank": @"浦发银行",
            @"com.nbcb.mobilebank": @"宁波银行",
            @"cn.gov.tax.its": @"个人所得税",
            @"cn.gov.12333sh.humansocialsecurity": @"上海人社",
            @"cn.hsa.app": @"国家医保服务平台",
            @"cn.12306.rails12306": @"铁路12306",
            @"cn.futu.fututraderphone": @"富途牛牛",
            @"cn.cyberidentity.certification": @"网络身份认证",
            @"zjzwfw.gov.cn": @"浙里办",
            @"com.sina.sinamailcretaceous": @"新浪邮箱",
            @"com.cctv.yangshipin.app.iphone": @"央视频",
            @"com.cnr.chinabroadcast": @"云听",
            @"com.accuvally.ihuodongxing": @"活动行",
            @"com.aliyun.wstudio.amc.aliyunmobileapp": @"阿里云",
            @"com.didapinche.taxi": @"嘀嗒出行",
            @"com.lvxian.guahao": @"微医",
            @"com.zhangle.mobile.iphone.licai": @"涨乐财富通",
            @"org.geekbang.geektime": @"极客时间",
            @"com.innovation.driftbottle": @"漂流瓶",
            @"com.emotion.treehole": @"树洞",
            @"com.wiilong.minical": @"小历",
            @"com.wiilong.ioslongfm": @"龙卷风收音机",
            @"net.goc.oceantide": @"潮汐",
            @"com.little-labs.facer": @"Facer",
            @"cool.watchfaces.watchfaces": @"Watch Faces",
            @"indie.davidwang.watchwallpaper": @"Watch Wallpaper",
            @"com.jackzheng.calculator": @"计算器",
            @"com.zt.xmdraw": @"XMDraw",
            @"com.zt.appclean": @"苏打清理",
            @"com.zt.wda.runner.xctrunner": @"WebDriverAgent",
            @"com.hyoungbin.photowidget": @"Photo Widget",
            @"com.lockscreenmaker.widget": @"Lockscreen Maker",
            @"build.designand.rise": @"Rise",
            @"mobi.digitalminds.itunerfree": @"iTuner",
            @"net.newsoftwares.nsvault": @"NSVault",
            @"net.owl.spectre": @"Spectre",
        };
    });
    return map;
}

static NSString *HDNormalizedBundleIdentifier(NSString *identifier) {
    NSString *lower = identifier.lowercaseString ?: @"";
    while ([lower hasPrefix:@"group."]) {
        lower = [lower substringFromIndex:@"group.".length];
    }
    return lower;
}

static NSString *HDKnownDisplayName(NSString *identifier) {
    NSString *normalized = HDNormalizedBundleIdentifier(identifier);
    if (normalized.length == 0) return @"";
    NSDictionary<NSString *, NSString *> *map = HDKnownDisplayNameMap();
    NSString *exact = map[normalized];
    if (exact.length > 0) return HDLocalizedDisplayName(exact);
    for (NSString *key in map) {
        if ([normalized hasPrefix:[key stringByAppendingString:@"."]] ||
            [normalized hasPrefix:[key stringByAppendingString:@"-"]]) {
            return HDLocalizedDisplayName(map[key]);
        }
    }
    if ([normalized containsString:@"com.tencent.xin"] || [normalized containsString:@"com.tencent.mm"]) return HDLocalizedDisplayName(@"微信");
    if ([normalized containsString:@"com.laiwang.dingtalk"] || [normalized containsString:@"dingtalk"]) return HDLocalizedDisplayName(@"钉钉");
    if ([normalized containsString:@"com.alipay.iphoneclient"]) return HDLocalizedDisplayName(@"支付宝");
    if ([normalized containsString:@"com.tencent.mqq"]) return HDLocalizedDisplayName(@"QQ");
    if ([normalized containsString:@"com.tencent.meeting"]) return HDLocalizedDisplayName(@"腾讯会议");
    if ([normalized containsString:@"com.tencent.qqmusic"]) return HDLocalizedDisplayName(@"QQ音乐");
    if ([normalized containsString:@"com.tencent.ied.app.comic"]) return HDLocalizedDisplayName(@"腾讯动漫");
    if ([normalized containsString:@"com.taobao.taobao4iphone"]) return HDLocalizedDisplayName(@"淘宝");
    if ([normalized containsString:@"com.360buy.jdmobile"]) return HDLocalizedDisplayName(@"京东");
    if ([normalized containsString:@"com.meituan.imeituan"]) return HDLocalizedDisplayName(@"美团");
    if ([normalized containsString:@"com.xunmeng.pinduoduo"]) return HDLocalizedDisplayName(@"拼多多");
    if ([normalized containsString:@"tv.danmaku.bilianime"]) return HDLocalizedDisplayName(@"哔哩哔哩");
    if ([normalized containsString:@"com.netease.cloudmusic"]) return HDLocalizedDisplayName(@"网易云音乐");
    if ([normalized containsString:@"com.qiyi.iphone"]) return HDLocalizedDisplayName(@"爱奇艺");
    if ([normalized containsString:@"com.autonavi.amap"]) return HDLocalizedDisplayName(@"高德地图");
    return @"";
}

static NSString *HDDisplayNameFromRemoteMap(NSString *identifier,
                                            NSDictionary<NSString *, NSString *> *remoteNames) {
    if (identifier.length == 0 || remoteNames.count == 0) return @"";
    NSString *normalized = HDNormalizedBundleIdentifier(identifier);
    if (normalized.length == 0) return @"";

    id exact = remoteNames[normalized];
    if ([exact isKindOfClass:NSString.class] && [(NSString *)exact length] > 0) {
        return HDLocalizedDisplayName(exact);
    }

    NSString *bestKey = nil;
    NSString *bestName = nil;
    for (id keyObject in remoteNames) {
        if (![keyObject isKindOfClass:NSString.class]) continue;
        NSString *key = (NSString *)keyObject;
        NSString *normalizedKey = HDNormalizedBundleIdentifier(key);
        if (normalizedKey.length == 0) continue;
        if (![normalized hasPrefix:[normalizedKey stringByAppendingString:@"."]] &&
            ![normalized hasPrefix:[normalizedKey stringByAppendingString:@"-"]]) {
            continue;
        }
        if (bestKey == nil || normalizedKey.length > bestKey.length) {
            id value = remoteNames[key];
            if (![value isKindOfClass:NSString.class] || [(NSString *)value length] == 0) continue;
            bestKey = normalizedKey;
            bestName = value;
        }
    }
    return bestName.length > 0 ? HDLocalizedDisplayName(bestName) : @"";
}

NSString *HDCleanPreferredDisplayNameWithRemoteNames(NSString *identifier,
                                                     NSString *localizedName,
                                                     NSString *uuid,
                                                     NSDictionary<NSString *, NSString *> *remoteNames) {
    if (localizedName.length > 0) return localizedName;
    if (identifier.length > 0) {
        NSString *remote = HDDisplayNameFromRemoteMap(identifier, remoteNames);
        if (remote.length > 0) return remote;
        NSString *known = HDKnownDisplayName(identifier);
        if (known.length > 0) return known;
        return identifier;
    }
    return uuid.length > 0 ? uuid : HDLocalizedDisplayName(@"未知容器");
}

NSString *HDCleanPreferredDisplayName(NSString *identifier, NSString *localizedName, NSString *uuid) {
    return HDCleanPreferredDisplayNameWithRemoteNames(identifier, localizedName, uuid, nil);
}

static BOOL HDIsBundleIdentifierLike(NSString *raw) {
    if (raw.length < 4 || raw.length > 160) return NO;
    if ([raw hasPrefix:@"."] || [raw hasSuffix:@"."]) return NO;
    NSArray<NSString *> *parts = [raw componentsSeparatedByString:@"."];
    if (parts.count < 3) return NO;
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:
        @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-"];
    for (NSString *part in parts) {
        if (part.length == 0) return NO;
        if ([part rangeOfCharacterFromSet:[allowed invertedSet]].location != NSNotFound) return NO;
    }
    unichar first = [parts.firstObject characterAtIndex:0];
    return (first >= 'a' && first <= 'z') || (first >= 'A' && first <= 'Z');
}

static BOOL HDIsNoiseDomain(NSString *domain) {
    NSString *low = domain.lowercaseString ?: @"";
    static NSArray<NSString *> *prefixes;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        prefixes = @[
            @"apm", @"apm.", @"__gads__", @"ksad", @"watchfacely", @"discord_fat_client",
            @"licensechecker", @"event_downgrade_rule", @"com.firebase", @"com.google.gmp",
            @"com.google.googleplus", @"com.revenuecat", @"com.segment", @"com.applovin",
            @"com.rangersapplog", @"com.growing", @"com.ubixai", @"io.customer.sdk",
            @"qonversion", @"com.anythink", @"com.1rtb", @"com.facebook", @"com.umeng",
            @"com.tencent.bugly", @"com.bytedance", @"com.kuaishou.platform", @"com.kuaishou.security",
            @"sensorsanalytics", @"com.sensorsdata", @"com.tencent.turing", @"com.appsflyer",
            @"com.adjust", @"com.crashlytics", @"com.geoedge", @"com.huawei.hms",
            @"com.apple.adsupport", @"com.apple.appattest", @"com.apple.appleaccount",
            @"com.tencent.liteav", @"com.liteav", @"lbs.amap", @"com.autonavi.locationuserdefault",
        ];
    });
    for (NSString *prefix in prefixes) {
        if ([low hasPrefix:prefix]) return YES;
    }
    return [low containsString:@"tablename"] || [low containsString:@"startup.config"];
}

static BOOL HDHasSuspiciousIdentifierToken(NSString *identifier) {
    NSString *low = identifier.lowercaseString ?: @"";
    static NSArray<NSString *> *tokens;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        tokens = @[@"sdk", @"appsflyer", @"firebase", @"revenuecat", @"onesignal", @"remotecontrol",
                   @"licensechecker", @"analytics", @"storage", @"webstorage", @"userdefault",
                   @"locationuserdefault", @"config", @"event_index", @"records", @"-", @"com.liteav",
                   @"lbs.", @"googleplus", @"cache", @"metal"];
    });
    for (NSString *token in tokens) {
        if ([low containsString:token]) return YES;
    }
    return NO;
}

static void HDAddIdentifierCandidate(NSMutableDictionary<NSString *, NSNumber *> *scores,
                                     NSString *identifier,
                                     NSInteger score) {
    if (identifier.length == 0 || score <= 0) return;
    NSNumber *existing = scores[identifier];
    if (existing == nil || existing.integerValue < score) {
        scores[identifier] = @(score);
    }
}

static NSArray<NSString *> *HDListDirectoryNames(NSString *path) {
    DIR *dir = opendir(path.fileSystemRepresentation);
    if (!dir) return @[];
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    struct dirent *entry;
    while ((entry = readdir(dir))) {
        if (!strcmp(entry->d_name, ".") || !strcmp(entry->d_name, "..")) continue;
        NSString *name = @(entry->d_name);
        if (name.length > 0) [names addObject:name];
    }
    closedir(dir);
    return names;
}

static NSString *HDStripGroupPrefix(NSString *stem) {
    return [stem hasPrefix:@"group."] ? [stem substringFromIndex:@"group.".length] : stem;
}

/// Infers the owning bundle id from container files when the container metadata
/// plist is not readable. Saved Application State entries are authoritative,
/// followed by preferences, SplashBoard snapshots, HTTPStorages, Caches and
/// Application Support directory names.
NSString *HDCleanInferIdentifierFromContainer(NSString *containerPath) {
    if (containerPath.length == 0) return @"";
    NSMutableDictionary<NSString *, NSNumber *> *scores = [NSMutableDictionary dictionary];

    NSString *savedDir = [containerPath stringByAppendingPathComponent:@"Library/Saved Application State"];
    for (NSString *name in HDListDirectoryNames(savedDir)) {
        if (![name.pathExtension.lowercaseString isEqualToString:@"savedstate"] && ![name.lowercaseString hasSuffix:@".savedstate"]) continue;
        NSString *stem = name.length > @".savedState".length ? [name substringToIndex:name.length - @".savedState".length] : @"";
        if (HDIsBundleIdentifierLike(stem) && !HDIsNoiseDomain(stem)) {
            HDAddIdentifierCandidate(scores, stem, 100);
        }
    }

    NSString *prefsDir = [containerPath stringByAppendingPathComponent:@"Library/Preferences"];
    for (NSString *name in HDListDirectoryNames(prefsDir)) {
        if (![name.pathExtension.lowercaseString isEqualToString:@"plist"]) continue;
        NSString *stem = name.stringByDeletingPathExtension;
        if (stem.length == 0 || HDIsNoiseDomain(stem)) continue;
        NSString *base = HDStripGroupPrefix(stem);
        if (HDIsBundleIdentifierLike(base)) {
            NSInteger score = [base isEqualToString:stem] ? 60 : 40;
            if (HDHasSuspiciousIdentifierToken(base)) score = MIN(score, (NSInteger)25);
            HDAddIdentifierCandidate(scores, base, score);
        }

        // Suffixed domains such as "com.tencent.xin-com.liteav.config" or
        // "com.tencent.mqq+NTLaunch" carry the owning bundle id before the
        // separator even when the full domain is not a valid bundle id.
        for (NSString *separator in @[@"-", @"+"]) {
            NSRange range = [base rangeOfString:separator];
            if (range.location == NSNotFound || range.location == 0) continue;
            NSString *head = [base substringToIndex:range.location];
            if (!HDIsBundleIdentifierLike(head) || HDIsNoiseDomain(head)) continue;
            HDAddIdentifierCandidate(scores, head, 30);
        }
    }

    NSString *snapshotsDir = [containerPath stringByAppendingPathComponent:@"Library/SplashBoard/Snapshots"];
    for (NSString *name in HDListDirectoryNames(snapshotsDir)) {
        NSRange range = [name rangeOfString:@" - "];
        if (range.location == NSNotFound || range.location == 0) continue;
        NSString *bundleID = [[name substringToIndex:range.location] stringByTrimmingCharactersInSet:
                              [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (!HDIsBundleIdentifierLike(bundleID) || HDIsNoiseDomain(bundleID)) continue;
        if ([bundleID.lowercaseString isEqualToString:@"com.apple.webapp"]) continue;
        HDAddIdentifierCandidate(scores, bundleID, 70);
    }

    struct { NSString *subdir; NSInteger score; } directorySources[] = {
        { @"Library/HTTPStorages", 55 },
        { @"Library/Caches", 45 },
        { @"Library/Application Support", 35 },
    };
    for (size_t i = 0; i < sizeof(directorySources) / sizeof(directorySources[0]); i++) {
        NSString *dirPath = [containerPath stringByAppendingPathComponent:directorySources[i].subdir];
        for (NSString *name in HDListDirectoryNames(dirPath)) {
            NSString *candidate = HDStripGroupPrefix(name);
            if (!HDIsBundleIdentifierLike(candidate) || HDIsNoiseDomain(candidate)) continue;
            NSInteger score = directorySources[i].score;
            if (HDHasSuspiciousIdentifierToken(candidate)) score = MIN(score, (NSInteger)20);
            HDAddIdentifierCandidate(scores, candidate, score);
        }
    }

    if (scores.count == 0) return @"";
    NSArray<NSString *> *candidates = [scores.allKeys sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
        NSInteger sa = scores[a].integerValue;
        NSInteger sb = scores[b].integerValue;
        if (sa != sb) return sa > sb ? NSOrderedAscending : NSOrderedDescending;
        NSUInteger da = [[a componentsSeparatedByString:@"."] count];
        NSUInteger db = [[b componentsSeparatedByString:@"."] count];
        if (da != db) return da < db ? NSOrderedAscending : NSOrderedDescending;
        if (a.length != b.length) return a.length < b.length ? NSOrderedAscending : NSOrderedDescending;
        return [a localizedCaseInsensitiveCompare:b];
    }];
    return candidates.firstObject ?: @"";
}

#ifdef SODACLEAN_TESTING
NSString *HDCleanInferIdentifierFromPreferences(NSString *prefsPath) {
    NSString *container = prefsPath.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent;
    NSMutableDictionary<NSString *, NSNumber *> *scores = [NSMutableDictionary dictionary];
    for (NSString *name in HDListDirectoryNames(prefsPath)) {
        if (![name.pathExtension.lowercaseString isEqualToString:@"plist"]) continue;
        NSString *stem = name.stringByDeletingPathExtension;
        if (stem.length == 0 || HDIsNoiseDomain(stem)) continue;
        NSString *base = HDStripGroupPrefix(stem);
        if (HDIsBundleIdentifierLike(base)) {
            NSInteger score = [base isEqualToString:stem] ? 60 : 40;
            if (HDHasSuspiciousIdentifierToken(base)) score = MIN(score, (NSInteger)25);
            HDAddIdentifierCandidate(scores, base, score);
        }
        for (NSString *separator in @[@"-", @"+"]) {
            NSRange range = [base rangeOfString:separator];
            if (range.location == NSNotFound || range.location == 0) continue;
            NSString *head = [base substringToIndex:range.location];
            if (!HDIsBundleIdentifierLike(head) || HDIsNoiseDomain(head)) continue;
            HDAddIdentifierCandidate(scores, head, 30);
        }
    }
    (void)container;
    if (scores.count == 0) return @"";
    NSArray<NSString *> *sorted = [scores.allKeys sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
        NSInteger sa = scores[a].integerValue;
        NSInteger sb = scores[b].integerValue;
        if (sa != sb) return sa > sb ? NSOrderedAscending : NSOrderedDescending;
        return [a localizedCaseInsensitiveCompare:b];
    }];
    return sorted.firstObject ?: @"";
}
#endif

static BOOL HDContainerContainsFiles(NSString *dirPath, NSUInteger depth, NSUInteger *dirCount) {
    if (depth > 8 || *dirCount > 64) return YES;
    DIR *dir = opendir(dirPath.fileSystemRepresentation);
    if (!dir) return YES;
    BOOL found = NO;
    struct dirent *entry;
    while (!found && (entry = readdir(dir))) {
        if (!strcmp(entry->d_name, ".") || !strcmp(entry->d_name, "..")) continue;
        NSString *name = @(entry->d_name);
        if ([name isEqualToString:@".com.apple.mobile_container_manager.metadata.plist"]) continue;
        NSString *childPath = [dirPath stringByAppendingPathComponent:name];
        struct stat st;
        if (lstat(childPath.fileSystemRepresentation, &st) != 0) {
            found = YES;
            break;
        }
        if (S_ISDIR(st.st_mode)) {
            (*dirCount)++;
            if (*dirCount > 64 || HDContainerContainsFiles(childPath, depth + 1, dirCount)) {
                found = YES;
                break;
            }
        } else {
            found = YES;
            break;
        }
    }
    closedir(dir);
    return found;
}

BOOL HDCleanContainerIsEmpty(NSString *containerPath) {
    if (containerPath.length == 0) return YES;
    NSUInteger dirCount = 0;
    return !HDContainerContainsFiles(containerPath, 0, &dirCount);
}

static NSString *HDContainerMetadataPath(NSString *childPath) {
    return [childPath stringByAppendingPathComponent:@".com.apple.mobile_container_manager.metadata.plist"];
}

static NSDictionary *HDReadContainerMetadata(NSString *childPath) {
    NSData *data = HDReadFileDataAtPath(HDContainerMetadataPath(childPath));
    return HDMetadataDictionaryFromData(data);
}

static NSString *HDReadContainerIdentifier(NSString *childPath) {
    NSDictionary *metadata = HDReadContainerMetadata(childPath);
    NSString *identifier = HDMetadataIdentifierFromDictionary(metadata);
    if (identifier.length > 0) return identifier;
    return HDCleanInferIdentifierFromContainer(childPath);
}

NSDictionary<NSString *, NSDictionary<NSString *, id> *> *HDCleanInstalledAppInfo(void) {
    NSMutableDictionary *map = [NSMutableDictionary dictionary];
    Class workspaceClass = NSClassFromString(@"LSApplicationWorkspace");
    if (!workspaceClass) {
        // On recent iOS versions MobileCoreServices is a re-export stub and
        // LSApplicationWorkspace lives in CoreServices itself.
        NSArray<NSString *> *paths = @[
            @"/System/Library/Frameworks/CoreServices.framework/CoreServices",
            @"/System/Library/PrivateFrameworks/CoreServices.framework/CoreServices",
            @"/System/Library/PrivateFrameworks/MobileCoreServices.framework/MobileCoreServices",
            @"/System/Library/Frameworks/MobileCoreServices.framework/MobileCoreServices",
            @"/System/Library/Frameworks/CoreServices.framework/Frameworks/MobileCoreServices.framework/MobileCoreServices",
        ];
        for (NSString *path in paths) {
            dlopen(path.fileSystemRepresentation, RTLD_LAZY);
            workspaceClass = NSClassFromString(@"LSApplicationWorkspace");
            if (workspaceClass) break;
        }
    }
    if (!workspaceClass) {
        return map;
    }

    id workspace = HDCallObject(workspaceClass, @"defaultWorkspace");
    NSArray *apps = HDCallObject(workspace, @"allApplications");
    if (![apps isKindOfClass:NSArray.class]) apps = HDCallObject(workspace, @"allInstalledApplications");
    if (![apps isKindOfClass:NSArray.class]) apps = HDCallObject(workspace, @"installedApplications");
    if (![apps isKindOfClass:NSArray.class]) return map;

    for (id app in apps) {
        NSString *bundleID = HDCallObject(app, @"bundleIdentifier");
        if (![bundleID isKindOfClass:NSString.class] || bundleID.length == 0) continue;
        NSString *name = HDCallObject(app, @"localizedName");
        if (![name isKindOfClass:NSString.class] || name.length == 0) {
            name = HDCallObject(app, @"bundleDisplayName");
        }
        if (![name isKindOfClass:NSString.class] || name.length == 0) {
            name = HDCallObject(app, @"displayName");
        }
        if (![name isKindOfClass:NSString.class] || name.length == 0) {
            name = HDCallObject(app, @"itemName");
        }
        if (![name isKindOfClass:NSString.class]) name = @"";
        NSURL *url = HDCallObject(app, @"dataContainerURL");
        if (![url isKindOfClass:NSURL.class]) url = HDCallObject(app, @"containerURL");
        NSString *containerPath = [url isKindOfClass:NSURL.class] ? url.path : @"";
        map[bundleID] = @{ @"name": name, @"containerPath": containerPath ?: @"" };
    }
    return [map copy];
}

static void HDEnsureGrant(NSString *path) {
#ifdef SODACLEAN_TESTING
    (void)path;
#else
    (void)hd_photos_grant(path);
#endif
}

/// Maps bundle ids to their App Group container paths. iOS Settings counts
/// App Group data as part of the owning app, so size totals need these
/// paths. Computed once per process because identifying each group
/// container may involve a sandbox grant and a metadata/inference read.
static NSDictionary<NSString *, NSArray<NSString *> *> *HDAppGroupPathsByBundleID(void) {
    static NSDictionary<NSString *, NSArray<NSString *> *> *cached;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableDictionary<NSString *, NSMutableArray<NSString *> *> *map = [NSMutableDictionary dictionary];
        NSString *rootPath = @"/private/var/mobile/Containers/Shared/AppGroup";
        // The pool root itself needs a grant before it can be listed.
        HDEnsureGrant(rootPath);
        DIR *dir = opendir(rootPath.fileSystemRepresentation);
        if (dir) {
            struct dirent *entry;
            while ((entry = readdir(dir))) {
                if (!strcmp(entry->d_name, ".") || !strcmp(entry->d_name, "..")) continue;
                NSString *childPath = [rootPath stringByAppendingPathComponent:@(entry->d_name)];
                struct stat st;
                if (lstat(childPath.fileSystemRepresentation, &st) != 0 || !S_ISDIR(st.st_mode)) continue;
                // Metadata first (no grant needed when readable); fall back to
                // a grant plus full identifier inference for the rest.
                NSString *identifier = HDMetadataIdentifierFromDictionary(HDReadContainerMetadata(childPath));
                if (identifier.length == 0) {
                    HDEnsureGrant(childPath);
                    identifier = HDReadContainerIdentifier(childPath);
                }
                if (identifier.length == 0) continue;
                NSSet<NSString *> *keys = [NSSet setWithArray:@[identifier, HDStripGroupPrefix(identifier)]];
                for (NSString *key in keys) {
                    if (key.length == 0) continue;
                    NSMutableArray<NSString *> *paths = map[key];
                    if (!paths) {
                        paths = [NSMutableArray array];
                        map[key] = paths;
                    }
                    if (![paths containsObject:childPath]) [paths addObject:childPath];
                }
            }
            closedir(dir);
        }
        cached = [map copy];
    });
    return cached;
}

NSArray<NSDictionary<NSString *, id> *> *HDCleanDiscoverContainersWithDisplayNames(
    NSDictionary<NSString *, NSString *> *displayNames) {
    NSDictionary<NSString *, NSDictionary<NSString *, id> *> *installed = HDCleanInstalledAppInfo();
    NSMutableDictionary<NSString *, NSDictionary<NSString *, id> *> *byContainerPath = [NSMutableDictionary dictionary];
    for (NSString *bundleID in installed) {
        NSDictionary *info = installed[bundleID];
        NSString *containerPath = HDCleanPolicyNormalizePath(info[@"containerPath"]);
        if (containerPath.length) {
            byContainerPath[containerPath] = @{ @"name": info[@"name"] ?: @"", @"bundleID": bundleID };
        }
    }

    NSDictionary<NSString *, NSArray<NSString *> *> *groupPathsByBundleID = HDAppGroupPathsByBundleID();

    // Discovery lists App containers only; App Group paths are attached to
    // the owning app for size accounting, and Extension containers remain
    // reachable by explicit path for scanning and file operations.
    NSArray<NSDictionary<NSString *, NSString *> *> *roots = @[
        @{ @"path": @"/private/var/mobile/Containers/Data/Application", @"kind": @"App" },
    ];

    NSMutableArray<NSDictionary<NSString *, id> *> *out = [NSMutableArray array];
    for (NSDictionary<NSString *, NSString *> *rootDesc in roots) {
        NSString *rootPath = rootDesc[@"path"];
        NSString *kind = rootDesc[@"kind"];
        DIR *dir = opendir(rootPath.fileSystemRepresentation);
        if (!dir) continue;
        struct dirent *entry;
        while ((entry = readdir(dir))) {
            if (!strcmp(entry->d_name, ".") || !strcmp(entry->d_name, "..")) continue;
            NSString *uuid = @(entry->d_name);
            if (uuid.length == 0) continue;
            NSString *childPath = [rootPath stringByAppendingPathComponent:uuid];
            struct stat st;
            if (lstat(childPath.fileSystemRepresentation, &st) != 0 || !S_ISDIR(st.st_mode) || S_ISLNK(st.st_mode)) {
                continue;
            }

            NSDictionary *lsInfo = byContainerPath[childPath];
            // The container metadata plist is root-owned and unreadable on
            // recent iOS releases, so fall back to inferring the bundle id
            // from the container's own directory layout.
            NSString *identifier = HDReadContainerIdentifier(childPath);
            NSString *localizedName = @"";
            if (identifier.length == 0 && lsInfo) {
                identifier = lsInfo[@"bundleID"] ?: @"";
                localizedName = lsInfo[@"name"] ?: @"";
            }
            NSString *installedName = identifier.length ? installed[identifier][@"name"] : nil;
            if ([installedName isKindOfClass:NSString.class] && installedName.length > 0) {
                localizedName = installedName;
            } else if (identifier.length && localizedName.length == 0) {
                NSDictionary *installedInfo = installed[identifier];
                if (installedInfo && [installedInfo[@"name"] isKindOfClass:NSString.class]) {
                    localizedName = installedInfo[@"name"] ?: @"";
                }
            }
            NSString *displayName = HDCleanPreferredDisplayNameWithRemoteNames(identifier,
                                                                               localizedName,
                                                                               uuid,
                                                                               displayNames);

            [out addObject:@{
                @"uuid": uuid,
                @"identifier": identifier ?: @"",
                @"displayName": displayName ?: @"",
                @"kind": kind ?: @"",
                @"path": childPath,
                @"containerRoot": rootPath,
                @"groupContainerPaths": identifier.length ? (groupPathsByBundleID[identifier] ?: @[]) : @[],
            }];
        }
        closedir(dir);
    }

    [out sortUsingComparator:^NSComparisonResult(NSDictionary<NSString *, id> *a,
                                                 NSDictionary<NSString *, id> *b) {
        NSComparisonResult nameResult = [a[@"displayName"] localizedCaseInsensitiveCompare:b[@"displayName"]];
        if (nameResult != NSOrderedSame) return nameResult;
        return [a[@"identifier"] localizedCaseInsensitiveCompare:b[@"identifier"]];
    }];
    return [out copy];
}

NSArray<NSDictionary<NSString *, id> *> *HDCleanDiscoverContainers(void) {
    return HDCleanDiscoverContainersWithDisplayNames(nil);
}

#pragma mark - directory usage

static NSString *HDValidatePathInRoots(NSString *rawPath,
                                       NSArray<NSString *> *roots,
                                       BOOL allowMissing,
                                       BOOL allowRoot,
                                       NSString * _Nullable * _Nullable outPath,
                                       NSString * _Nullable * _Nullable outRoot);

typedef struct {
    unsigned long long bytes;
    unsigned long long files;
    unsigned long long dirs;
    unsigned long long errors;
} HDDirectoryUsageStats;

static void HDDirectoryUsageWalk(NSString *dirPath, HDDirectoryUsageStats *stats, NSUInteger depth) {
    if (depth > 64) {
        stats->errors++;
        return;
    }
    DIR *dir = opendir(dirPath.fileSystemRepresentation);
    if (!dir) {
        stats->errors++;
        return;
    }
    struct dirent *entry;
    while ((entry = readdir(dir))) {
        if (!strcmp(entry->d_name, ".") || !strcmp(entry->d_name, "..")) continue;
        NSString *childPath = [dirPath stringByAppendingPathComponent:@(entry->d_name)];
        struct stat st;
        if (lstat(childPath.fileSystemRepresentation, &st) != 0) {
            stats->errors++;
            continue;
        }
        if (S_ISLNK(st.st_mode)) continue;
        if (S_ISDIR(st.st_mode)) {
            stats->dirs++;
            HDDirectoryUsageWalk(childPath, stats, depth + 1);
        } else if (S_ISREG(st.st_mode)) {
            stats->files++;
            stats->bytes += (unsigned long long)st.st_size;
        }
    }
    closedir(dir);
}

static NSDictionary<NSString *, id> *HDCleanDirectoryUsageCore(NSString *rawPath,
                                                               NSArray<NSString *> *roots,
                                                               NSArray<NSString *> *extraPaths) {
    NSString *path = nil;
    NSString *error = HDValidatePathInRoots(rawPath, roots, NO, NO, &path, nil);
    if (error) return @{ @"ok": @NO, @"error": error ?: @"invalid path", @"path": path ?: rawPath ?: @"" };
    struct stat st;
    if (lstat(path.fileSystemRepresentation, &st) != 0) {
        return @{ @"ok": @NO, @"path": path,
                  @"error": [NSString stringWithFormat:@"lstat failed errno=%d", errno] };
    }
    if (!S_ISDIR(st.st_mode)) return @{ @"ok": @NO, @"error": @"not a directory", @"path": path };
    HDDirectoryUsageStats stats = {0};
    stats.dirs = 1;
    HDDirectoryUsageWalk(path, &stats, 0);
    // App Group containers are attributed to the owning app by iOS Settings,
    // so their bytes are summed in when the caller provides them.
    for (NSString *extraRaw in extraPaths ?: @[]) {
        NSString *extraPath = nil;
        NSString *extraError = HDValidatePathInRoots(extraRaw,
                                                     @[@"/private/var/mobile/Containers/Shared/AppGroup"],
                                                     NO, NO, &extraPath, nil);
        if (extraError || extraPath.length == 0) {
            stats.errors++;
            continue;
        }
        struct stat extraStat;
        if (lstat(extraPath.fileSystemRepresentation, &extraStat) != 0 || !S_ISDIR(extraStat.st_mode)) {
            stats.errors++;
            continue;
        }
        HDDirectoryUsageStats sub = {0};
        HDDirectoryUsageWalk(extraPath, &sub, 0);
        stats.bytes += sub.bytes;
        stats.files += sub.files;
        stats.dirs += sub.dirs;
        stats.errors += sub.errors;
    }
    return @{
        @"ok": @YES,
        @"path": path,
        @"bytes": @(stats.bytes),
        @"files": @(stats.files),
        @"dirs": @(stats.dirs),
        @"errors": @(stats.errors),
    };
}

NSDictionary<NSString *, id> *HDCleanDirectoryUsage(NSString *path) {
    return HDCleanDirectoryUsageCore(path, HDCleanPolicyAllowedContainerRoots(), nil);
}

NSDictionary<NSString *, id> *HDCleanDirectoryUsageForContainer(NSString *path,
                                                               NSArray<NSString *> *groupPaths) {
    return HDCleanDirectoryUsageCore(path, HDCleanPolicyAllowedContainerRoots(), groupPaths);
}

#ifdef SODACLEAN_TESTING
NSDictionary<NSString *, id> *HDCleanDirectoryUsageWithRoots(NSString *path, NSArray<NSString *> *roots) {
    return HDCleanDirectoryUsageCore(path, roots, nil);
}
#endif

#pragma mark - remote read/write management

NSString *HDCleanContainerPathForPath(NSString *path) {
    NSString *normalized = HDCleanPolicyNormalizePath(path);
    if (normalized.length == 0) return nil;
    for (NSString *root in HDCleanPolicyAllowedContainerRoots()) {
        if ([normalized isEqualToString:root]) return root;
        if (![normalized hasPrefix:[root stringByAppendingString:@"/"]]) continue;
        NSString *relative = [normalized substringFromIndex:root.length + 1];
        NSString *first = [relative componentsSeparatedByString:@"/"].firstObject;
        if (first.length == 0) return root;
        return [root stringByAppendingPathComponent:first];
    }
    return nil;
}

/// Validates a path below one of `roots` and rejects symlink components.
/// When `allowMissing` is YES any missing tail is accepted for writes.
static NSString *HDValidatePathInRoots(NSString *rawPath,
                                       NSArray<NSString *> *roots,
                                       BOOL allowMissing,
                                       BOOL allowRoot,
                                       NSString * _Nullable * _Nullable outPath,
                                       NSString * _Nullable * _Nullable outRoot) {
    NSString *path = HDCleanPolicyNormalizePath(rawPath);
    if (path.length == 0) return @"invalid path";
    if (outPath) *outPath = path;

    NSString *root = nil;
    for (NSString *candidate in roots) {
        NSString *normalizedRoot = HDCleanPolicyNormalizePath(candidate);
        if (normalizedRoot.length == 0) continue;
        if ([path isEqualToString:normalizedRoot] || [path hasPrefix:[normalizedRoot stringByAppendingString:@"/"]]) {
            root = normalizedRoot;
            break;
        }
    }
    if (!root) return @"path is outside allowed container roots";
    if (outRoot) *outRoot = root;
    if ([path isEqualToString:root]) {
        return allowRoot ? nil : @"refusing to access a container root";
    }

    NSArray<NSString *> *components = [[path substringFromIndex:root.length + 1] componentsSeparatedByString:@"/"];
    NSString *cursor = root;
    for (NSUInteger i = 0; i < components.count; i++) {
        NSString *component = components[i];
        if (component.length == 0 || [component isEqualToString:@"."] || [component isEqualToString:@".."]) {
            return @"invalid path component";
        }
        cursor = [cursor stringByAppendingPathComponent:component];
        struct stat st;
        if (lstat(cursor.fileSystemRepresentation, &st) != 0) {
            if (errno == ENOENT && allowMissing) return nil;
            return [NSString stringWithFormat:@"lstat failed errno=%d", errno];
        }
        if (S_ISLNK(st.st_mode)) return @"path contains symlink component";
        if (i + 1 < components.count && !S_ISDIR(st.st_mode)) {
            return @"path component is not a directory";
        }
    }
    return nil;
}

static NSDictionary<NSString *, id> *HDCleanListDirectoryCore(NSString *rawPath,
                                                             NSArray<NSString *> *roots) {
    NSString *path = nil;
    NSString *root = nil;
    NSString *error = HDValidatePathInRoots(rawPath, roots, NO, YES, &path, &root);
    if (error) return @{ @"ok": @NO, @"error": error, @"path": path ?: rawPath ?: @"", @"entries": @[] };

    struct stat dirStat;
    if (lstat(path.fileSystemRepresentation, &dirStat) != 0) {
        return @{ @"ok": @NO, @"error": [NSString stringWithFormat:@"lstat failed errno=%d", errno],
                  @"path": path, @"entries": @[] };
    }
    if (!S_ISDIR(dirStat.st_mode)) {
        return @{ @"ok": @NO, @"error": @"not a directory", @"path": path, @"entries": @[] };
    }

    DIR *dir = opendir(path.fileSystemRepresentation);
    if (!dir) {
        return @{ @"ok": @NO, @"error": [NSString stringWithFormat:@"opendir failed errno=%d", errno],
                  @"path": path, @"entries": @[] };
    }

    NSMutableArray<NSDictionary<NSString *, id> *> *entries = [NSMutableArray array];
    struct dirent *entry;
    while ((entry = readdir(dir))) {
        if (!strcmp(entry->d_name, ".") || !strcmp(entry->d_name, "..")) continue;
        NSString *name = @(entry->d_name);
        if (name.length == 0) continue;
        NSString *childPath = [path stringByAppendingPathComponent:name];
        struct stat st;
        if (lstat(childPath.fileSystemRepresentation, &st) != 0) continue;
        BOOL isDir = S_ISDIR(st.st_mode);
        BOOL isLink = S_ISLNK(st.st_mode);
        BOOL isRegular = S_ISREG(st.st_mode);
        NSString *linkTarget = @"";
        if (isLink) {
            char targetBuffer[PATH_MAX];
            ssize_t length = readlink(childPath.fileSystemRepresentation, targetBuffer, sizeof(targetBuffer) - 1);
            if (length > 0) {
                targetBuffer[length] = '\0';
                linkTarget = [NSString stringWithUTF8String:targetBuffer] ?: @"";
            }
        }
        BOOL cleanable = NO;
        if (isDir && root.length) {
            NSString *containerRelative = HDContainerRelativePath(childPath, root);
            if (containerRelative.length > 0) {
                NSString *reason = nil;
                cleanable = HDCleanPolicyEvaluateRelativeDirectoryPath(containerRelative, &reason);
            }
        }
        double createdAt = (double)st.st_birthtimespec.tv_sec + (double)st.st_birthtimespec.tv_nsec / 1000000000.0;
        double modifiedAt = (double)st.st_mtimespec.tv_sec + (double)st.st_mtimespec.tv_nsec / 1000000000.0;
        [entries addObject:@{
            @"name": name,
            @"path": childPath,
            @"isDirectory": @(isDir),
            @"isSymlink": @(isLink),
            @"isRegular": @(isRegular),
            @"bytes": @(isRegular ? (unsigned long long)st.st_size : 0ULL),
            @"protected": @(isRegular && HDCleanPolicyIsProtectedFile(name)),
            @"cleanable": @(cleanable),
            @"linkTarget": linkTarget,
            @"createdAt": @(createdAt > 0 ? createdAt : 0),
            @"modifiedAt": @(modifiedAt),
        }];
    }
    closedir(dir);

    [entries sortUsingComparator:^NSComparisonResult(NSDictionary<NSString *, id> *a,
                                                      NSDictionary<NSString *, id> *b) {
        BOOL ad = [a[@"isDirectory"] boolValue];
        BOOL bd = [b[@"isDirectory"] boolValue];
        if (ad != bd) return ad ? NSOrderedAscending : NSOrderedDescending;
        return [a[@"name"] localizedCaseInsensitiveCompare:b[@"name"]];
    }];

    return @{ @"ok": @YES, @"path": path, @"entries": [entries copy] };
}

static NSDictionary<NSString *, id> *HDCleanReadFileCore(NSString *rawPath,
                                                         NSUInteger maxBytes,
                                                         NSArray<NSString *> *roots) {
    NSString *path = nil;
    NSString *error = HDValidatePathInRoots(rawPath, roots, NO, NO, &path, nil);
    if (error) return @{ @"ok": @NO, @"error": error, @"path": path ?: rawPath ?: @"" };

    struct stat st;
    if (lstat(path.fileSystemRepresentation, &st) != 0) {
        return @{ @"ok": @NO, @"error": [NSString stringWithFormat:@"lstat failed errno=%d", errno], @"path": path };
    }
    if (!S_ISREG(st.st_mode)) return @{ @"ok": @NO, @"error": @"not a regular file", @"path": path };

    NSUInteger limit = maxBytes > 0 ? maxBytes : 32UL * 1024UL * 1024UL;
    if ((unsigned long long)st.st_size > limit) {
        return @{ @"ok": @NO, @"path": path,
                  @"error": [NSString stringWithFormat:@"file too large: %llu bytes (limit %lu)",
                             (unsigned long long)st.st_size, (unsigned long)limit] };
    }

    NSError *readError = nil;
    NSData *data = [NSData dataWithContentsOfFile:path options:0 error:&readError];
    if (!data) {
        NSString *detail = readError.localizedDescription ?: @"unknown";
        return @{ @"ok": @NO, @"error": [NSString stringWithFormat:@"read failed: %@", detail], @"path": path };
    }
    return @{
        @"ok": @YES,
        @"path": path,
        @"size": @(data.length),
        @"data": [data base64EncodedStringWithOptions:0],
    };
}

static NSDictionary<NSString *, id> *HDCleanCreateDirectoryCore(NSString *rawPath,
                                                                NSArray<NSString *> *roots) {
    NSString *path = nil;
    NSString *error = HDValidatePathInRoots(rawPath, roots, YES, NO, &path, nil);
    if (error) return @{ @"ok": @NO, @"error": error, @"path": path ?: rawPath ?: @"" };

    struct stat st;
    if (lstat(path.fileSystemRepresentation, &st) == 0) {
        if (S_ISLNK(st.st_mode)) return @{ @"ok": @NO, @"error": @"target is a symlink", @"path": path };
        if (!S_ISDIR(st.st_mode)) return @{ @"ok": @NO, @"error": @"target exists and is not a directory", @"path": path };
        return @{ @"ok": @YES, @"path": path, @"created": @NO };
    }
    if (errno != ENOENT) {
        return @{ @"ok": @NO, @"error": [NSString stringWithFormat:@"lstat failed errno=%d", errno], @"path": path };
    }

    NSError *dirError = nil;
    if (![[NSFileManager defaultManager] createDirectoryAtPath:path
                                   withIntermediateDirectories:YES
                                                    attributes:nil
                                                         error:&dirError]) {
        return @{ @"ok": @NO, @"path": path,
                  @"error": dirError.localizedDescription ?: @"create directory failed" };
    }
    return @{ @"ok": @YES, @"path": path, @"created": @YES };
}

static NSDictionary<NSString *, id> *HDCleanCreateSymlinkCore(NSString *rawPath,
                                                              NSString *target,
                                                              NSArray<NSString *> *roots) {
    NSString *path = HDCleanPolicyNormalizePath(rawPath);
    if (path.length == 0) {
        return @{ @"ok": @NO, @"error": @"invalid path", @"path": rawPath ?: @"" };
    }
    BOOL insideRoot = NO;
    for (NSString *candidate in roots) {
        NSString *normalizedRoot = HDCleanPolicyNormalizePath(candidate);
        if (normalizedRoot.length == 0) continue;
        if ([path isEqualToString:normalizedRoot]) {
            return @{ @"ok": @NO, @"error": @"refusing to access a container root", @"path": path };
        }
        if ([path hasPrefix:[normalizedRoot stringByAppendingString:@"/"]]) {
            insideRoot = YES;
            break;
        }
    }
    if (!insideRoot) {
        return @{ @"ok": @NO, @"error": @"path is outside allowed container roots", @"path": path };
    }
    NSString *parent = path.stringByDeletingLastPathComponent;
    NSString *parentError = HDValidatePathInRoots(parent, roots, YES, YES, nil, nil);
    if (parentError) return @{ @"ok": @NO, @"error": parentError, @"path": path };
    if (![target isKindOfClass:NSString.class] || target.length == 0) {
        return @{ @"ok": @NO, @"error": @"missing symlink target", @"path": path };
    }
    if ([target rangeOfString:@"\0"].location != NSNotFound) {
        return @{ @"ok": @NO, @"error": @"invalid symlink target", @"path": path };
    }

    struct stat st;
    if (lstat(path.fileSystemRepresentation, &st) == 0) {
        if (S_ISLNK(st.st_mode)) {
            char existingBuffer[PATH_MAX];
            ssize_t length = readlink(path.fileSystemRepresentation, existingBuffer, sizeof(existingBuffer) - 1);
            if (length > 0) {
                existingBuffer[length] = '\0';
                NSString *existing = [NSString stringWithUTF8String:existingBuffer] ?: @"";
                if ([existing isEqualToString:target]) {
                    return @{ @"ok": @YES, @"path": path, @"target": target, @"created": @NO };
                }
            }
        }
        return @{ @"ok": @NO, @"error": @"target already exists", @"path": path };
    }
    if (errno != ENOENT) {
        return @{ @"ok": @NO, @"error": [NSString stringWithFormat:@"lstat failed errno=%d", errno], @"path": path };
    }

    NSString *parentPath = path.stringByDeletingLastPathComponent;
    struct stat parentStat;
    if (lstat(parentPath.fileSystemRepresentation, &parentStat) != 0 || !S_ISDIR(parentStat.st_mode)) {
        return @{ @"ok": @NO, @"error": @"parent directory does not exist", @"path": path };
    }

    if (symlink(target.fileSystemRepresentation, path.fileSystemRepresentation) != 0) {
        return @{ @"ok": @NO, @"error": [NSString stringWithFormat:@"symlink failed errno=%d", errno], @"path": path };
    }
    return @{ @"ok": @YES, @"path": path, @"target": target, @"created": @YES };
}

static NSDictionary<NSString *, id> *HDCleanReadFileChunkCore(NSString *rawPath,
                                                             unsigned long long offset,
                                                             NSUInteger maxBytes,
                                                             NSArray<NSString *> *roots) {
    NSString *path = nil;
    NSString *error = HDValidatePathInRoots(rawPath, roots, NO, NO, &path, nil);
    if (error) return @{ @"ok": @NO, @"error": error, @"path": path ?: rawPath ?: @"" };

    struct stat st;
    if (lstat(path.fileSystemRepresentation, &st) != 0) {
        return @{ @"ok": @NO, @"error": [NSString stringWithFormat:@"lstat failed errno=%d", errno], @"path": path };
    }
    if (!S_ISREG(st.st_mode)) return @{ @"ok": @NO, @"error": @"not a regular file", @"path": path };

    unsigned long long totalSize = (unsigned long long)st.st_size;
    if (offset > totalSize) {
        return @{ @"ok": @NO, @"path": path,
                  @"error": [NSString stringWithFormat:@"offset %llu beyond file size %llu", offset, totalSize] };
    }

    NSUInteger limit = maxBytes > 0 ? maxBytes : 8UL * 1024UL * 1024UL;
    NSUInteger maxChunk = 64UL * 1024UL * 1024UL;
    if (limit > maxChunk) limit = maxChunk;
    unsigned long long remaining = totalSize - offset;
    NSUInteger length = (NSUInteger)MIN((unsigned long long)limit, remaining);

    int fd = open(path.fileSystemRepresentation, O_RDONLY);
    if (fd < 0) {
        return @{ @"ok": @NO, @"error": [NSString stringWithFormat:@"open failed errno=%d", errno], @"path": path };
    }
    NSMutableData *chunk = [NSMutableData dataWithLength:length];
    NSUInteger readTotal = 0;
    while (readTotal < length) {
        ssize_t got = pread(fd, (uint8_t *)chunk.mutableBytes + readTotal,
                            length - readTotal, (off_t)(offset + readTotal));
        if (got < 0) {
            if (errno == EINTR) continue;
            close(fd);
            return @{ @"ok": @NO, @"error": [NSString stringWithFormat:@"read failed errno=%d", errno], @"path": path };
        }
        if (got == 0) break;
        readTotal += (NSUInteger)got;
    }
    close(fd);
    chunk.length = readTotal;

    return @{
        @"ok": @YES,
        @"path": path,
        @"offset": @(offset),
        @"size": @(totalSize),
        @"length": @(readTotal),
        @"data": [chunk base64EncodedStringWithOptions:0],
    };
}

static NSDictionary<NSString *, id> *HDCleanWriteFileCore(NSString *rawPath,
                                                          NSData *data,
                                                          NSArray<NSString *> *roots) {
    NSString *path = nil;
    NSString *error = HDValidatePathInRoots(rawPath, roots, YES, NO, &path, nil);
    if (error) return @{ @"ok": @NO, @"error": error, @"path": path ?: rawPath ?: @"" };
    if (!data) return @{ @"ok": @NO, @"error": @"missing data", @"path": path };

    struct stat st;
    BOOL exists = lstat(path.fileSystemRepresentation, &st) == 0;
    if (exists) {
        if (S_ISLNK(st.st_mode)) return @{ @"ok": @NO, @"error": @"target is a symlink", @"path": path };
        if (S_ISDIR(st.st_mode)) return @{ @"ok": @NO, @"error": @"target is a directory", @"path": path };
        if (!S_ISREG(st.st_mode)) return @{ @"ok": @NO, @"error": @"target is not a regular file", @"path": path };
    }

    NSString *parent = path.stringByDeletingLastPathComponent;
    NSError *dirError = nil;
    if (![[NSFileManager defaultManager] createDirectoryAtPath:parent
                                   withIntermediateDirectories:YES
                                                    attributes:nil
                                                         error:&dirError]) {
        return @{ @"ok": @NO, @"path": path,
                  @"error": dirError.localizedDescription ?: @"create parent directory failed" };
    }

    NSError *writeError = nil;
    if (![data writeToFile:path options:NSDataWritingAtomic error:&writeError]) {
        return @{ @"ok": @NO, @"path": path,
                  @"error": writeError.localizedDescription ?: @"write failed" };
    }
    return @{ @"ok": @YES, @"path": path, @"bytes": @(data.length), @"offset": @0 };
}

static NSDictionary<NSString *, id> *HDCleanWriteFileChunkCore(NSString *rawPath,
                                                               unsigned long long offset,
                                                               NSData *data,
                                                               NSArray<NSString *> *roots) {
    NSString *path = nil;
    NSString *error = HDValidatePathInRoots(rawPath, roots, YES, NO, &path, nil);
    if (error) return @{ @"ok": @NO, @"error": error, @"path": path ?: rawPath ?: @"" };
    if (!data) return @{ @"ok": @NO, @"error": @"missing data", @"path": path };

    struct stat st;
    BOOL exists = lstat(path.fileSystemRepresentation, &st) == 0;
    if (exists) {
        if (S_ISLNK(st.st_mode)) return @{ @"ok": @NO, @"error": @"target is a symlink", @"path": path };
        if (S_ISDIR(st.st_mode)) return @{ @"ok": @NO, @"error": @"target is a directory", @"path": path };
        if (!S_ISREG(st.st_mode)) return @{ @"ok": @NO, @"error": @"target is not a regular file", @"path": path };
    } else if (offset > 0) {
        return @{ @"ok": @NO, @"error": @"target does not exist for chunk write", @"path": path };
    }

    NSString *parent = path.stringByDeletingLastPathComponent;
    NSError *dirError = nil;
    if (![[NSFileManager defaultManager] createDirectoryAtPath:parent
                                   withIntermediateDirectories:YES
                                                    attributes:nil
                                                         error:&dirError]) {
        return @{ @"ok": @NO, @"path": path,
                  @"error": dirError.localizedDescription ?: @"create parent directory failed" };
    }

    if (offset == 0) {
        NSError *writeError = nil;
        if (![data writeToFile:path options:NSDataWritingAtomic error:&writeError]) {
            return @{ @"ok": @NO, @"path": path,
                      @"error": writeError.localizedDescription ?: @"write failed" };
        }
        return @{ @"ok": @YES, @"path": path, @"bytes": @(data.length), @"offset": @0 };
    }

    int fd = open(path.fileSystemRepresentation, O_WRONLY);
    if (fd < 0) {
        return @{ @"ok": @NO, @"error": [NSString stringWithFormat:@"open failed errno=%d", errno], @"path": path };
    }
    NSUInteger written = 0;
    const uint8_t *bytes = (const uint8_t *)data.bytes;
    while (written < data.length) {
        ssize_t n = pwrite(fd, bytes + written, data.length - written,
                           (off_t)(offset + written));
        if (n < 0) {
            if (errno == EINTR) continue;
            int saved = errno;
            close(fd);
            return @{ @"ok": @NO, @"error": [NSString stringWithFormat:@"write failed errno=%d", saved], @"path": path };
        }
        written += (NSUInteger)n;
    }
    close(fd);
    return @{ @"ok": @YES, @"path": path, @"bytes": @(data.length), @"offset": @(offset) };
}

NSDictionary<NSString *, id> *HDCleanListDirectory(NSString *path) {
    return HDCleanListDirectoryCore(path, HDCleanPolicyAllowedContainerRoots());
}

NSDictionary<NSString *, id> *HDCleanReadFile(NSString *path, NSUInteger maxBytes) {
    return HDCleanReadFileCore(path, maxBytes, HDCleanPolicyAllowedContainerRoots());
}

NSDictionary<NSString *, id> *HDCleanReadFileChunk(NSString *path,
                                                   unsigned long long offset,
                                                   NSUInteger maxBytes) {
    return HDCleanReadFileChunkCore(path, offset, maxBytes, HDCleanPolicyAllowedContainerRoots());
}

NSDictionary<NSString *, id> *HDCleanWriteFile(NSString *path, NSData *data) {
    return HDCleanWriteFileCore(path, data, HDCleanPolicyAllowedContainerRoots());
}

NSDictionary<NSString *, id> *HDCleanWriteFileChunk(NSString *path,
                                                    unsigned long long offset,
                                                    NSData *data) {
    return HDCleanWriteFileChunkCore(path, offset, data, HDCleanPolicyAllowedContainerRoots());
}

NSDictionary<NSString *, id> *HDCleanCreateDirectory(NSString *path) {
    return HDCleanCreateDirectoryCore(path, HDCleanPolicyAllowedContainerRoots());
}

NSDictionary<NSString *, id> *HDCleanCreateSymlink(NSString *path, NSString *target) {
    return HDCleanCreateSymlinkCore(path, target, HDCleanPolicyAllowedContainerRoots());
}

#ifdef SODACLEAN_TESTING
NSDictionary<NSString *, id> *HDCleanListDirectoryWithRoots(NSString *path, NSArray<NSString *> *roots) {
    return HDCleanListDirectoryCore(path, roots);
}

NSDictionary<NSString *, id> *HDCleanReadFileWithRoots(NSString *path,
                                                       NSUInteger maxBytes,
                                                       NSArray<NSString *> *roots) {
    return HDCleanReadFileCore(path, maxBytes, roots);
}

NSDictionary<NSString *, id> *HDCleanReadFileChunkWithRoots(NSString *path,
                                                            unsigned long long offset,
                                                            NSUInteger maxBytes,
                                                            NSArray<NSString *> *roots) {
    return HDCleanReadFileChunkCore(path, offset, maxBytes, roots);
}

NSDictionary<NSString *, id> *HDCleanWriteFileWithRoots(NSString *path,
                                                        NSData *data,
                                                        NSArray<NSString *> *roots) {
    return HDCleanWriteFileCore(path, data, roots);
}

NSDictionary<NSString *, id> *HDCleanWriteFileChunkWithRoots(NSString *path,
                                                             unsigned long long offset,
                                                             NSData *data,
                                                             NSArray<NSString *> *roots) {
    return HDCleanWriteFileChunkCore(path, offset, data, roots);
}

NSDictionary<NSString *, id> *HDCleanCreateDirectoryWithRoots(NSString *path,
                                                             NSArray<NSString *> *roots) {
    return HDCleanCreateDirectoryCore(path, roots);
}

NSDictionary<NSString *, id> *HDCleanCreateSymlinkWithRoots(NSString *path,
                                                            NSString *target,
                                                            NSArray<NSString *> *roots) {
    return HDCleanCreateSymlinkCore(path, target, roots);
}
#endif
