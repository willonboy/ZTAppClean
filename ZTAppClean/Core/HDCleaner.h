//
//  HDCleaner.h
//  ZTAppClean
//
//  Created by zt on 2026/12/17.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Recursively scans a directory tree without following symlinks.
/// Returns a JSON-serializable dictionary with total stats, per-directory
/// records and a top-most cleanable candidate list.
FOUNDATION_EXPORT NSDictionary<NSString *, id> *HDCleanScanTree(
    NSString *rootPath,
    NSUInteger maxDepth,
    NSUInteger maxItems);

/// Deletes files, symlinks or directories inside an allowed container.
/// Only the fixed top-level sandbox directories (Documents / Library / tmp /
/// SystemData) and the container root itself are rejected; nested directories
/// are deleted recursively with all their files, and a final symlink entry is
/// unlinked without following its target.
FOUNDATION_EXPORT NSDictionary<NSString *, id> *HDCleanDeleteItems(
    NSArray<NSString *> *paths);

/// Writes the scan dictionary as JSON into the app's Documents/Exports folder.
FOUNDATION_EXPORT NSDictionary<NSString *, id> *HDCleanExportReport(
    NSDictionary<NSString *, id> *scanResult,
    NSString * _Nullable preferredName);

/// Copies an item under an allowed container root into the app's
/// Documents/Exports folder for offline inspection.
FOUNDATION_EXPORT NSDictionary<NSString *, id> *HDCleanExportItem(
    NSString *sourcePath,
    NSString * _Nullable exportName);

/// Lists containers under the fixed roots. Caller must have granted the
/// container roots through hotd0g before calling this.
FOUNDATION_EXPORT NSArray<NSDictionary<NSString *, id> *> *HDCleanDiscoverContainers(void);

/// Optional bundle-id -> @{name, containerPath} map from LSApplicationWorkspace.
FOUNDATION_EXPORT NSDictionary<NSString *, NSDictionary<NSString *, id> *> *
    HDCleanInstalledAppInfo(void);

/// Parses MCMMetadataIdentifier from a container metadata plist payload.
FOUNDATION_EXPORT NSString *HDCleanMetadataIdentifierFromData(NSData * _Nullable data);

/// Picks localized name, then known Chinese app names by bundle id, then
/// identifier, then container UUID.
FOUNDATION_EXPORT NSString *HDCleanPreferredDisplayName(NSString * _Nullable identifier,
                                                       NSString * _Nullable localizedName,
                                                       NSString * _Nullable uuid);

/// Sums regular file sizes in a directory without following symlinks.
FOUNDATION_EXPORT NSDictionary<NSString *, id> *HDCleanDirectoryUsage(NSString *path);

/// Returns the normalized container path (root + first component) that
/// contains `path`, or nil when `path` is outside the allowed roots.
FOUNDATION_EXPORT NSString * _Nullable HDCleanContainerPathForPath(NSString *path);

/// Lists immediate entries of a directory under the allowed container roots.
FOUNDATION_EXPORT NSDictionary<NSString *, id> *HDCleanListDirectory(NSString *path);

/// Reads a regular file under the allowed container roots. `maxBytes` <= 0
/// uses the default 32 MB limit. The result carries base64 data.
FOUNDATION_EXPORT NSDictionary<NSString *, id> *HDCleanReadFile(NSString *path, NSUInteger maxBytes);

/// Reads a byte range of a regular file under the allowed container roots.
/// The result carries `offset`, total `size`, `length` and base64 `data`.
FOUNDATION_EXPORT NSDictionary<NSString *, id> *HDCleanReadFileChunk(NSString *path,
                                                                    unsigned long long offset,
                                                                    NSUInteger maxBytes);

/// Writes data to a file under the allowed container roots. Database file
/// names are allowed; symlink components and non-root container paths are
/// rejected.
FOUNDATION_EXPORT NSDictionary<NSString *, id> *HDCleanWriteFile(NSString *path, NSData *data);

/// Writes a byte chunk at `offset`. `offset == 0` creates or truncates the
/// file; larger offsets require an existing regular file and write in place.
FOUNDATION_EXPORT NSDictionary<NSString *, id> *HDCleanWriteFileChunk(NSString *path,
                                                                      unsigned long long offset,
                                                                      NSData *data);

/// Creates a directory (and missing parents) under the allowed container
/// roots. Existing directories are accepted; symlink components are rejected.
FOUNDATION_EXPORT NSDictionary<NSString *, id> *HDCleanCreateDirectory(NSString *path);

/// Creates a symlink under the allowed container roots. Existing symlinks
/// pointing to the same target are accepted; existing files or directories are
/// rejected. Symlink components in the path are rejected.
FOUNDATION_EXPORT NSDictionary<NSString *, id> *HDCleanCreateSymlink(NSString *path, NSString *target);

#ifdef ZTAPPCLEAN_TESTING
/// Test-only variants that take the container root list explicitly.
FOUNDATION_EXPORT NSDictionary<NSString *, id> *HDCleanDeleteItemsWithRoots(
    NSArray<NSString *> *paths,
    NSArray<NSString *> *roots);
FOUNDATION_EXPORT NSDictionary<NSString *, id> *HDCleanExportItemWithRoots(
    NSString *sourcePath,
    NSString *exportName,
    NSArray<NSString *> *roots);
FOUNDATION_EXPORT NSDictionary<NSString *, id> *HDCleanListDirectoryWithRoots(
    NSString *path,
    NSArray<NSString *> *roots);
FOUNDATION_EXPORT NSDictionary<NSString *, id> *HDCleanReadFileWithRoots(
    NSString *path,
    NSUInteger maxBytes,
    NSArray<NSString *> *roots);
FOUNDATION_EXPORT NSDictionary<NSString *, id> *HDCleanReadFileChunkWithRoots(
    NSString *path,
    unsigned long long offset,
    NSUInteger maxBytes,
    NSArray<NSString *> *roots);
FOUNDATION_EXPORT NSDictionary<NSString *, id> *HDCleanWriteFileWithRoots(
    NSString *path,
    NSData *data,
    NSArray<NSString *> *roots);
FOUNDATION_EXPORT NSDictionary<NSString *, id> *HDCleanWriteFileChunkWithRoots(
    NSString *path,
    unsigned long long offset,
    NSData *data,
    NSArray<NSString *> *roots);
FOUNDATION_EXPORT NSDictionary<NSString *, id> *HDCleanCreateDirectoryWithRoots(
    NSString *path,
    NSArray<NSString *> *roots);
FOUNDATION_EXPORT NSDictionary<NSString *, id> *HDCleanCreateSymlinkWithRoots(
    NSString *path,
    NSString *target,
    NSArray<NSString *> *roots);
FOUNDATION_EXPORT NSDictionary<NSString *, id> *HDCleanDirectoryUsageWithRoots(
    NSString *path,
    NSArray<NSString *> *roots);
FOUNDATION_EXPORT NSString *HDCleanInferIdentifierFromPreferences(NSString *prefsPath);
FOUNDATION_EXPORT NSString *HDCleanInferIdentifierFromContainer(NSString *containerPath);
#endif

NS_ASSUME_NONNULL_END
