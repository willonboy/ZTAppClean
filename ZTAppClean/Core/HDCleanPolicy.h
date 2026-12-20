//
//  HDCleanPolicy.h
//  ZTAppClean
//
//  Created by zt on 2026/12/17.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const HDCleanPolicyReasonOK;
FOUNDATION_EXPORT NSString * const HDCleanPolicyReasonEmptyPath;
FOUNDATION_EXPORT NSString * const HDCleanPolicyReasonAbsolutePath;
FOUNDATION_EXPORT NSString * const HDCleanPolicyReasonInvalidComponent;
FOUNDATION_EXPORT NSString * const HDCleanPolicyReasonFixedSandboxDirectory;

/// Lexically standardizes a path and maps /var/... to /private/var/... without
/// touching the filesystem.
FOUNDATION_EXPORT NSString *HDCleanPolicyNormalizePath(NSString * _Nullable path);

/// Fixed writable roots managed by the PhotosFileProvider / LocalStorage grants.
FOUNDATION_EXPORT NSArray<NSString *> *HDCleanPolicyAllowedContainerRoots(void);

/// Returns the allowed root that contains `path` (or equals it), or nil.
FOUNDATION_EXPORT NSString * _Nullable HDCleanPolicyMatchedRoot(NSString * _Nullable path);

/// Fixed top-level sandbox directories (Documents, Library, tmp, SystemData)
/// whose directory entries themselves are never deleted.
FOUNDATION_EXPORT BOOL HDCleanPolicyIsFixedSandboxDirectory(NSString * _Nullable relativePath);

/// Case-insensitive directory-name whitelist for quick-cleanup candidates:
/// caches, cache, tmp, temp, logs, log, .cache, .tmp.
FOUNDATION_EXPORT BOOL HDCleanPolicyIsCleanupCandidateName(NSString * _Nullable name);

/// Metadata-only classification for database file names. Deletion and restore
/// no longer skip these files; the flag is kept for scan/list reporting.
FOUNDATION_EXPORT BOOL HDCleanPolicyIsProtectedFile(NSString * _Nullable fileName);

/// Validates a directory path relative to its container root. Refuses empty
/// paths, traversal components and the fixed top-level sandbox directories
/// themselves; every nested directory is allowed.
FOUNDATION_EXPORT BOOL HDCleanPolicyEvaluateRelativeDirectoryPath(
    NSString * _Nullable relativePath,
    NSString * _Nullable * _Nullable outReason);

NS_ASSUME_NONNULL_END
