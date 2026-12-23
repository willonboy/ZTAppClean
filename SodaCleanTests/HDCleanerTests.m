//
//  HDCleanerTests.m
//  SodaCleanTests
//
//  Created by zt on 2026/12/17.
//

#import <XCTest/XCTest.h>
#import <errno.h>
#import <limits.h>
#import <sys/stat.h>
#import <unistd.h>
#import "HDCleaner.h"
#import "HDCleanPolicy.h"

@interface HDCleanerTests : XCTestCase
@property (nonatomic, copy) NSString *root;
@property (nonatomic, strong) NSMutableArray<NSString *> *cleanupPaths;
@end

@implementation HDCleanerTests

- (void)setUp {
    [super setUp];
    self.cleanupPaths = [NSMutableArray array];
    NSString *tmp = HDCleanPolicyNormalizePath(NSTemporaryDirectory());
    self.root = [tmp stringByAppendingPathComponent:
        [NSString stringWithFormat:@"SodaCleanTests-%@", NSUUID.UUID.UUIDString]];
    [[NSFileManager defaultManager] createDirectoryAtPath:self.root
                              withIntermediateDirectories:YES attributes:nil error:nil];
}

- (void)tearDown {
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *path in self.cleanupPaths) {
        [fm removeItemAtPath:path error:nil];
    }
    if (self.root.length) {
        [fm removeItemAtPath:self.root error:nil];
    }
    [super tearDown];
}

- (NSString *)path:(NSString *)relative {
    return [self.root stringByAppendingPathComponent:relative];
}

- (void)writeFile:(NSString *)relative bytes:(NSUInteger)count {
    NSString *full = [self path:relative];
    [[NSFileManager defaultManager] createDirectoryAtPath:full.stringByDeletingLastPathComponent
                              withIntermediateDirectories:YES attributes:nil error:nil];
    NSMutableData *data = [NSMutableData dataWithLength:count];
    memset(data.mutableBytes, 0x41, count);
    XCTAssertTrue([data writeToFile:full atomically:YES], @"write %@", relative);
}

- (void)buildFixture {
    [self writeFile:@"Library/Caches/big.bin" bytes:100];
    [self writeFile:@"Library/Caches/sub/nested.bin" bytes:20];
    [self writeFile:@"Library/Caches/state.sqlite" bytes:30];
    [self writeFile:@"Library/Caches/empty.db-wal" bytes:5];
    [self writeFile:@"tmp/.hidden" bytes:10];
    [self writeFile:@"Library/Logs/app.log" bytes:5];
    [self writeFile:@"Documents/Caches/chat.bin" bytes:40];
    [self writeFile:@"Library/Preferences/prefs.plist" bytes:7];
    [self writeFile:@"Library/Media/video.mp4" bytes:200];
    [self writeFile:@"Library/Other/target.bin" bytes:3];
    symlink([self path:@"Library/Other/target.bin"].fileSystemRepresentation,
            [self path:@"Library/Other/link"].fileSystemRepresentation);
}

- (void)testScanTreeStatsAndCandidates {
    [self buildFixture];
    NSDictionary *result = HDCleanScanTree(self.root, 16, 200000);
    XCTAssertTrue([result[@"ok"] boolValue], @"scan error: %@", result[@"error"]);
    XCTAssertEqualObjects(result[@"root"], self.root);
    XCTAssertEqual([result[@"totalBytes"] unsignedLongLongValue], 420ULL);
    XCTAssertEqual([result[@"fileCount"] unsignedIntegerValue], 10);
    XCTAssertEqual([result[@"protectedFiles"] unsignedIntegerValue], 2);
    XCTAssertEqual([result[@"symlinkCount"] unsignedIntegerValue], 1);
    XCTAssertEqual([result[@"errorCount"] unsignedIntegerValue], 0);
    XCTAssertFalse([result[@"truncated"] boolValue]);

    NSArray *candidates = result[@"candidates"];
    XCTAssertEqual(candidates.count, 3);
    NSMutableSet *candidatePaths = [NSMutableSet set];
    for (NSDictionary *candidate in candidates) {
        [candidatePaths addObject:candidate[@"relativePath"]];
    }
    XCTAssertEqualObjects(candidatePaths, ([NSSet setWithArray:@[
        @"Library/Caches", @"Library/Logs", @"Documents/Caches"
    ]]));
    XCTAssertEqual([result[@"cleanableBytes"] unsignedLongLongValue], 200ULL);

    NSDictionary *caches = nil;
    NSDictionary *documentsCaches = nil;
    NSDictionary *library = nil;
    NSDictionary *documents = nil;
    NSDictionary *tmp = nil;
    for (NSDictionary *directory in result[@"directories"]) {
        NSString *relative = directory[@"relativePath"];
        if ([relative isEqualToString:@"Library/Caches"]) caches = directory;
        if ([relative isEqualToString:@"Documents/Caches"]) documentsCaches = directory;
        if ([relative isEqualToString:@"Library"]) library = directory;
        if ([relative isEqualToString:@"Documents"]) documents = directory;
        if ([relative isEqualToString:@"tmp"]) tmp = directory;
    }
    XCTAssertNotNil(caches);
    XCTAssertTrue([caches[@"cleanable"] boolValue]);
    XCTAssertEqual([caches[@"bytes"] unsignedLongLongValue], 155ULL);
    XCTAssertEqual([caches[@"protectedFiles"] unsignedIntegerValue], 2);
    XCTAssertNotNil(documentsCaches);
    XCTAssertTrue([documentsCaches[@"cleanable"] boolValue]);
    XCTAssertEqualObjects(documentsCaches[@"reason"], HDCleanPolicyReasonOK);
    XCTAssertNotNil(library);
    XCTAssertFalse([library[@"cleanable"] boolValue]);
    XCTAssertEqualObjects(library[@"reason"], HDCleanPolicyReasonFixedSandboxDirectory);
    XCTAssertNotNil(documents);
    XCTAssertFalse([documents[@"cleanable"] boolValue]);
    XCTAssertEqualObjects(documents[@"reason"], HDCleanPolicyReasonFixedSandboxDirectory);
    XCTAssertNotNil(tmp);
    XCTAssertFalse([tmp[@"cleanable"] boolValue]);
    XCTAssertEqualObjects(tmp[@"reason"], HDCleanPolicyReasonFixedSandboxDirectory);
}

- (void)testCleanupCandidatesMatchWhitelistCaseInsensitively {
    // Use distinct parent directories for case variants because the macOS test
    // volume is usually case-insensitive.
    NSArray<NSString *> *matching = @[
        @"Library/Caches", @"Library/A/cache", @"Library/B/CACHE", @"Library/tmp",
        @"Library/Temp", @"Library/logs", @"Library/C/LOG", @"Library/.cache",
        @"Library/.TMP", @"Library/Other/logs"
    ];
    for (NSString *relative in matching) {
        [self writeFile:[relative stringByAppendingPathComponent:@"item.bin"] bytes:1];
    }
    NSArray<NSString *> *nonMatching = @[
        @"Library/Media", @"Library/Preferences", @"Library/caches-old",
        @"Library/.cached", @"Documents/WechatPrivate"
    ];
    for (NSString *relative in nonMatching) {
        [self writeFile:[relative stringByAppendingPathComponent:@"item.bin"] bytes:1];
    }
    // A whitelisted child under a whitelisted parent is folded into the parent.
    [self writeFile:@"Library/Caches/tmp/nested.bin" bytes:2];
    // The fixed top-level tmp directory itself is never a candidate.
    [self writeFile:@"tmp/plain/item.bin" bytes:1];

    NSDictionary *result = HDCleanScanTree(self.root, 16, 200000);
    XCTAssertTrue([result[@"ok"] boolValue], @"scan error: %@", result[@"error"]);
    NSArray *candidates = result[@"candidates"];
    XCTAssertEqual(candidates.count, matching.count);
    NSMutableSet *candidatePaths = [NSMutableSet set];
    for (NSDictionary *candidate in candidates) {
        [candidatePaths addObject:candidate[@"relativePath"]];
    }
    XCTAssertEqualObjects(candidatePaths, [NSSet setWithArray:matching]);
    XCTAssertFalse([candidatePaths containsObject:@"Library/Caches/tmp"]);
    XCTAssertFalse([candidatePaths containsObject:@"tmp"]);
    XCTAssertEqual([result[@"cleanableBytes"] unsignedLongLongValue], 12ULL);
}

- (void)testScanTruncation {
    [self buildFixture];
    NSDictionary *result = HDCleanScanTree(self.root, 1, 200000);
    XCTAssertTrue([result[@"ok"] boolValue]);
    XCTAssertTrue([result[@"truncated"] boolValue]);
}

- (void)testScanDocumentsRootTreatsNestedDirsAsCandidates {
    [self buildFixture];
    NSDictionary *result = HDCleanScanTree([self path:@"Documents"], 16, 200000);
    XCTAssertTrue([result[@"ok"] boolValue]);
    XCTAssertEqual([result[@"candidates"] count], 1);
    XCTAssertEqualObjects(result[@"candidates"][0][@"relativePath"], @"Caches");
    XCTAssertEqual([result[@"cleanableBytes"] unsignedLongLongValue], 40ULL);
    NSDictionary *caches = nil;
    for (NSDictionary *directory in result[@"directories"]) {
        if ([directory[@"relativePath"] isEqualToString:@"Caches"]) caches = directory;
    }
    XCTAssertNotNil(caches);
    XCTAssertTrue([caches[@"cleanable"] boolValue]);
    XCTAssertEqualObjects(caches[@"reason"], HDCleanPolicyReasonOK);
}

- (void)testDeleteRemovesAllFilesIncludingDatabase {
    [self buildFixture];
    NSString *caches = [self path:@"Library/Caches"];
    NSDictionary *result = HDCleanDeleteItemsWithRoots(@[caches], @[self.root]);
    XCTAssertTrue([result[@"ok"] boolValue], @"%@", result);
    XCTAssertNil(result[@"dryRun"]);
    XCTAssertEqual([result[@"totalReclaimedBytes"] unsignedLongLongValue], 155ULL);
    XCTAssertEqual([result[@"totalFiles"] unsignedIntegerValue], 4);
    XCTAssertEqual([result[@"totalDirs"] unsignedIntegerValue], 2);
    XCTAssertEqual([result[@"totalSkippedProtected"] unsignedIntegerValue], 0);
    NSDictionary *row = result[@"results"][0];
    XCTAssertFalse([row[@"leftover"] boolValue]);
    XCTAssertTrue([row[@"isDirectory"] boolValue]);
    XCTAssertFalse([row[@"isSymlink"] boolValue]);

    NSFileManager *fm = [NSFileManager defaultManager];
    XCTAssertFalse([fm fileExistsAtPath:[self path:@"Library/Caches"]]);
    XCTAssertFalse([fm fileExistsAtPath:[self path:@"Library/Caches/state.sqlite"]]);
    XCTAssertFalse([fm fileExistsAtPath:[self path:@"Library/Caches/empty.db-wal"]]);
    XCTAssertTrue([fm fileExistsAtPath:[self path:@"Documents/Caches/chat.bin"]]);
    XCTAssertTrue([fm fileExistsAtPath:[self path:@"Library/Media/video.mp4"]]);
}

- (void)testDeleteNestedDocumentsDirectoryRemovesContents {
    [self buildFixture];
    NSString *documentsCaches = [self path:@"Documents/Caches"];
    NSDictionary *result = HDCleanDeleteItemsWithRoots(@[documentsCaches], @[self.root]);
    XCTAssertTrue([result[@"ok"] boolValue], @"%@", result);
    XCTAssertEqual([result[@"totalReclaimedBytes"] unsignedLongLongValue], 40ULL);
    XCTAssertEqual([result[@"totalFiles"] unsignedIntegerValue], 1);
    XCTAssertEqual([result[@"totalDirs"] unsignedIntegerValue], 1);
    NSFileManager *fm = [NSFileManager defaultManager];
    XCTAssertFalse([fm fileExistsAtPath:documentsCaches]);
    XCTAssertTrue([fm fileExistsAtPath:[self path:@"Documents"]]);
    XCTAssertTrue([fm fileExistsAtPath:[self path:@"Library/Caches/big.bin"]]);
}

- (void)testDeleteFilesRemovesOnlyTargetAndKeepsParents {
    [self buildFixture];
    NSFileManager *fm = [NSFileManager defaultManager];

    NSDictionary *fileResult = HDCleanDeleteItemsWithRoots(@[[self path:@"Library/Caches/big.bin"]], @[self.root]);
    XCTAssertTrue([fileResult[@"ok"] boolValue], @"%@", fileResult);
    XCTAssertEqual([fileResult[@"totalReclaimedBytes"] unsignedLongLongValue], 100ULL);
    XCTAssertEqual([fileResult[@"totalFiles"] unsignedIntegerValue], 1);
    XCTAssertEqual([fileResult[@"totalDirs"] unsignedIntegerValue], 0);
    XCTAssertFalse([fileResult[@"results"][0][@"isDirectory"] boolValue]);
    XCTAssertFalse([fileResult[@"results"][0][@"isSymlink"] boolValue]);
    XCTAssertFalse([fm fileExistsAtPath:[self path:@"Library/Caches/big.bin"]]);
    XCTAssertTrue([fm fileExistsAtPath:[self path:@"Library/Caches"]]);
    XCTAssertTrue([fm fileExistsAtPath:[self path:@"Library/Caches/state.sqlite"]]);

    NSDictionary *databaseResult = HDCleanDeleteItemsWithRoots(@[[self path:@"Library/Caches/state.sqlite"]], @[self.root]);
    XCTAssertTrue([databaseResult[@"ok"] boolValue], @"%@", databaseResult);
    XCTAssertEqual([databaseResult[@"totalReclaimedBytes"] unsignedLongLongValue], 30ULL);
    XCTAssertEqual([databaseResult[@"totalFiles"] unsignedIntegerValue], 1);
    XCTAssertFalse([fm fileExistsAtPath:[self path:@"Library/Caches/state.sqlite"]]);

    NSDictionary *prefsResult = HDCleanDeleteItemsWithRoots(@[[self path:@"Library/Preferences/prefs.plist"]], @[self.root]);
    XCTAssertTrue([prefsResult[@"ok"] boolValue], @"%@", prefsResult);
    XCTAssertEqual([prefsResult[@"totalReclaimedBytes"] unsignedLongLongValue], 7ULL);
    XCTAssertFalse([fm fileExistsAtPath:[self path:@"Library/Preferences/prefs.plist"]]);
    XCTAssertTrue([fm fileExistsAtPath:[self path:@"Library/Preferences"]]);
    XCTAssertTrue([fm fileExistsAtPath:[self path:@"Library"]]);
}

- (void)testDeleteSymlinkEntry {
    [self buildFixture];
    NSFileManager *fm = [NSFileManager defaultManager];

    NSString *linkPath = [self path:@"Library/Other/link"];
    struct stat linkStat;
    XCTAssertEqual(lstat(linkPath.fileSystemRepresentation, &linkStat), 0);
    XCTAssertTrue(S_ISLNK(linkStat.st_mode));

    NSDictionary *linkResult = HDCleanDeleteItemsWithRoots(@[linkPath], @[self.root]);
    XCTAssertTrue([linkResult[@"ok"] boolValue], @"%@", linkResult);
    XCTAssertEqual([linkResult[@"totalFiles"] unsignedIntegerValue], 1);
    XCTAssertEqual([linkResult[@"totalDirs"] unsignedIntegerValue], 0);
    XCTAssertEqual([linkResult[@"results"][0][@"symlinks"] unsignedIntegerValue], 1);
    XCTAssertFalse([linkResult[@"results"][0][@"isDirectory"] boolValue]);
    XCTAssertTrue([linkResult[@"results"][0][@"isSymlink"] boolValue]);
    XCTAssertEqual(lstat(linkPath.fileSystemRepresentation, &linkStat), -1);
    XCTAssertEqual(errno, ENOENT);
    XCTAssertTrue([fm fileExistsAtPath:[self path:@"Library/Other/target.bin"]]);
    XCTAssertEqual([NSData dataWithContentsOfFile:[self path:@"Library/Other/target.bin"]].length, 3U);
}

- (void)testDeleteFileRejectsSymlinkParentComponent {
    [self writeFile:@"Victim/data.bin" bytes:16];
    NSString *library = [self path:@"Library"];
    [[NSFileManager defaultManager] createDirectoryAtPath:library withIntermediateDirectories:YES attributes:nil error:nil];
    symlink([self path:@"Victim"].fileSystemRepresentation,
            [self path:@"Library/LinkedDir"].fileSystemRepresentation);

    NSDictionary *result = HDCleanDeleteItemsWithRoots(@[[self path:@"Library/LinkedDir/data.bin"]], @[self.root]);
    XCTAssertFalse([result[@"ok"] boolValue]);
    XCTAssertFalse([result[@"results"][0][@"allowed"] boolValue]);
    XCTAssertTrue([result[@"results"][0][@"reason"] containsString:@"symlink"]);
    XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath:[self path:@"Victim/data.bin"]]);
}

- (void)testDeletePolicyRejections {
    [self buildFixture];
    NSFileManager *fm = [NSFileManager defaultManager];

    for (NSString *fixed in @[@"Documents", @"Library", @"tmp"]) {
        NSDictionary *result = HDCleanDeleteItemsWithRoots(@[[self path:fixed]], @[self.root]);
        XCTAssertFalse([result[@"ok"] boolValue], @"%@", fixed);
        XCTAssertFalse([result[@"results"][0][@"allowed"] boolValue], @"%@", fixed);
        XCTAssertEqualObjects(result[@"results"][0][@"reason"], HDCleanPolicyReasonFixedSandboxDirectory, @"%@", fixed);
    }
    XCTAssertTrue([fm fileExistsAtPath:[self path:@"Documents/Caches/chat.bin"]]);
    XCTAssertTrue([fm fileExistsAtPath:[self path:@"Library/Caches/big.bin"]]);
    XCTAssertTrue([fm fileExistsAtPath:[self path:@"tmp/.hidden"]]);

    NSDictionary *systemData = HDCleanDeleteItemsWithRoots(@[[self path:@"SystemData"]], @[self.root]);
    XCTAssertFalse([systemData[@"results"][0][@"allowed"] boolValue]);
    XCTAssertEqualObjects(systemData[@"results"][0][@"reason"], HDCleanPolicyReasonFixedSandboxDirectory);

    NSDictionary *rootDelete = HDCleanDeleteItemsWithRoots(@[self.root], @[self.root]);
    XCTAssertFalse([rootDelete[@"results"][0][@"allowed"] boolValue]);

    NSDictionary *outside = HDCleanDeleteItemsWithRoots(@[@"/private/var/mobile/Library/Caches"], @[self.root]);
    XCTAssertFalse([outside[@"results"][0][@"allowed"] boolValue]);
    XCTAssertEqualObjects(outside[@"results"][0][@"reason"], @"path is outside allowed container roots");

    NSDictionary *fixedRoots = HDCleanDeleteItems(@[[self path:@"Library/Caches"]]);
    XCTAssertFalse([fixedRoots[@"ok"] boolValue]);
    XCTAssertTrue([fm fileExistsAtPath:[self path:@"Library/Caches/big.bin"]]);
}

- (void)testDeleteRejectsSymlinkComponent {
    [self writeFile:@"Victim/data.bin" bytes:16];
    NSString *library = [self path:@"Library"];
    [[NSFileManager defaultManager] createDirectoryAtPath:library withIntermediateDirectories:YES attributes:nil error:nil];
    symlink([self path:@"Victim"].fileSystemRepresentation,
            [self path:@"Library/LinkedDir"].fileSystemRepresentation);

    NSDictionary *result = HDCleanDeleteItemsWithRoots(@[[self path:@"Library/LinkedDir/data.bin"]], @[self.root]);
    XCTAssertFalse([result[@"ok"] boolValue]);
    XCTAssertFalse([result[@"results"][0][@"allowed"] boolValue]);
    XCTAssertTrue([result[@"results"][0][@"reason"] containsString:@"symlink"]);
    XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath:[self path:@"Victim/data.bin"]]);

    NSDictionary *linkResult = HDCleanDeleteItemsWithRoots(@[[self path:@"Library/LinkedDir"]], @[self.root]);
    XCTAssertTrue([linkResult[@"ok"] boolValue], @"%@", linkResult);
    XCTAssertEqual([linkResult[@"results"][0][@"symlinks"] unsignedIntegerValue], 1);
    XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath:[self path:@"Victim/data.bin"]]);
}

- (void)testExportReport {
    [self buildFixture];
    NSDictionary *scan = HDCleanScanTree(self.root, 16, 200000);
    NSDictionary *result = HDCleanExportReport(scan, @"unit-test-report");
    XCTAssertTrue([result[@"ok"] boolValue], @"%@", result);
    NSString *path = result[@"path"];
    XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath:path]);
    [self.cleanupPaths addObject:path.stringByDeletingLastPathComponent];

    NSDictionary *decoded = [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:path]
                                                            options:0 error:nil];
    XCTAssertEqualObjects(decoded[@"root"], self.root);
    XCTAssertEqual([decoded[@"totalBytes"] unsignedLongLongValue], 420ULL);
}

- (void)testExportItemWithRoots {
    [self buildFixture];
    NSDictionary *result = HDCleanExportItemWithRoots([self path:@"Library/Caches"], @"caches-copy", @[self.root]);
    XCTAssertTrue([result[@"ok"] boolValue], @"%@", result);
    NSString *dest = result[@"path"];
    XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath:dest]);
    NSString *exportFolder = dest.stringByDeletingLastPathComponent;
    [self.cleanupPaths addObject:exportFolder];
    XCTAssertEqual([result[@"bytes"] unsignedLongLongValue], 155ULL);
    XCTAssertEqual([result[@"files"] unsignedIntegerValue], 4);
    XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath:[dest stringByAppendingPathComponent:@"big.bin"]]);
    XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath:[dest stringByAppendingPathComponent:@"state.sqlite"]]);
    XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath:[dest stringByAppendingPathComponent:@"sub/nested.bin"]]);
    XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath:[self path:@"Library/Caches/big.bin"]]);
}

- (void)testListDirectoryWithRoots {
    [self buildFixture];
    NSDictionary *result = HDCleanListDirectoryWithRoots([self path:@"Library"], @[self.root]);
    XCTAssertTrue([result[@"ok"] boolValue], @"%@", result);
    XCTAssertEqualObjects(result[@"path"], [self path:@"Library"]);
    NSArray *entries = result[@"entries"];
    XCTAssertEqual(entries.count, 5);
    XCTAssertEqualObjects(entries[0][@"name"], @"Caches");
    XCTAssertTrue([entries[0][@"isDirectory"] boolValue]);
    XCTAssertTrue([entries[0][@"cleanable"] boolValue]);
    XCTAssertFalse([entries[0][@"isSymlink"] boolValue]);
    XCTAssertEqualObjects(entries[1][@"name"], @"Logs");
    XCTAssertTrue([entries[1][@"cleanable"] boolValue]);

    NSDictionary *documents = HDCleanListDirectoryWithRoots([self path:@"Documents"], @[self.root]);
    XCTAssertTrue([documents[@"ok"] boolValue]);
    NSDictionary *documentsCaches = documents[@"entries"][0];
    XCTAssertEqualObjects(documentsCaches[@"name"], @"Caches");
    XCTAssertTrue([documentsCaches[@"cleanable"] boolValue]);

    NSDictionary *rootList = HDCleanListDirectoryWithRoots(self.root, @[self.root]);
    XCTAssertTrue([rootList[@"ok"] boolValue]);
    NSDictionary *documentsEntry = nil;
    NSDictionary *libraryEntry = nil;
    for (NSDictionary *entry in rootList[@"entries"]) {
        if ([entry[@"name"] isEqualToString:@"Documents"]) documentsEntry = entry;
        if ([entry[@"name"] isEqualToString:@"Library"]) libraryEntry = entry;
    }
    XCTAssertNotNil(documentsEntry);
    XCTAssertFalse([documentsEntry[@"cleanable"] boolValue]);
    XCTAssertNotNil(libraryEntry);
    XCTAssertFalse([libraryEntry[@"cleanable"] boolValue]);

    NSDictionary *outside = HDCleanListDirectoryWithRoots(@"/etc", @[self.root]);
    XCTAssertFalse([outside[@"ok"] boolValue]);
    XCTAssertTrue([outside[@"error"] containsString:@"outside"]);

    NSDictionary *symlinkDir = HDCleanListDirectoryWithRoots([self path:@"Library/Other/link"], @[self.root]);
    XCTAssertFalse([symlinkDir[@"ok"] boolValue]);
    XCTAssertTrue([symlinkDir[@"error"] containsString:@"symlink"]);
}

- (void)testListDirectoryReturnsFileTimestamps {
    [self writeFile:@"Library/Caches/timestamp.txt" bytes:12];
    NSDate *modified = [NSDate dateWithTimeIntervalSince1970:1700000000.0];
    NSError *attributeError = nil;
    BOOL set = [[NSFileManager defaultManager] setAttributes:@{NSFileModificationDate: modified}
                                               ofItemAtPath:[self path:@"Library/Caches/timestamp.txt"]
                                                      error:&attributeError];
    XCTAssertTrue(set, @"%@", attributeError);

    NSDictionary *result = HDCleanListDirectoryWithRoots([self path:@"Library/Caches"], @[self.root]);
    XCTAssertTrue([result[@"ok"] boolValue], @"%@", result);
    NSDictionary *entry = nil;
    for (NSDictionary *candidate in result[@"entries"]) {
        if ([candidate[@"name"] isEqualToString:@"timestamp.txt"]) entry = candidate;
    }
    XCTAssertNotNil(entry);
    XCTAssertGreaterThan([entry[@"createdAt"] doubleValue], 0.0);
    XCTAssertEqualWithAccuracy([entry[@"modifiedAt"] doubleValue], 1700000000.0, 0.01);

    NSDictionary *directoryResult = HDCleanListDirectoryWithRoots([self path:@"Library"], @[self.root]);
    NSDictionary *caches = nil;
    for (NSDictionary *candidate in directoryResult[@"entries"]) {
        if ([candidate[@"name"] isEqualToString:@"Caches"]) caches = candidate;
    }
    XCTAssertNotNil(caches);
    XCTAssertGreaterThan([caches[@"createdAt"] doubleValue], 0.0);
    XCTAssertGreaterThan([caches[@"modifiedAt"] doubleValue], 0.0);
}

- (void)testReadFileWithRoots {
    [self buildFixture];
    NSDictionary *result = HDCleanReadFileWithRoots([self path:@"Library/Caches/big.bin"], 1024, @[self.root]);
    XCTAssertTrue([result[@"ok"] boolValue], @"%@", result);
    XCTAssertEqual([result[@"size"] unsignedIntegerValue], 100);
    NSData *data = [[NSData alloc] initWithBase64EncodedString:result[@"data"] options:0];
    XCTAssertEqual(data.length, 100U);
    XCTAssertEqual(((const uint8_t *)data.bytes)[0], 0x41);

    NSDictionary *tooLarge = HDCleanReadFileWithRoots([self path:@"Library/Caches/big.bin"], 10, @[self.root]);
    XCTAssertFalse([tooLarge[@"ok"] boolValue]);
    XCTAssertTrue([tooLarge[@"error"] containsString:@"too large"]);

    NSDictionary *symlinkRead = HDCleanReadFileWithRoots([self path:@"Library/Other/link"], 1024, @[self.root]);
    XCTAssertFalse([symlinkRead[@"ok"] boolValue]);
    XCTAssertTrue([symlinkRead[@"error"] containsString:@"symlink"]);

    NSDictionary *dirRead = HDCleanReadFileWithRoots([self path:@"Library/Caches"], 1024, @[self.root]);
    XCTAssertFalse([dirRead[@"ok"] boolValue]);

    NSDictionary *outsideRead = HDCleanReadFileWithRoots(@"/etc/hosts", 1024, @[self.root]);
    XCTAssertFalse([outsideRead[@"ok"] boolValue]);
}

- (void)testWriteFileWithRoots {
    [self buildFixture];
    NSData *data = [@"hello-sodaclean" dataUsingEncoding:NSUTF8StringEncoding];

    NSDictionary *result = HDCleanWriteFileWithRoots([self path:@"tmp/new.txt"], data, @[self.root]);
    XCTAssertTrue([result[@"ok"] boolValue], @"%@", result);
    XCTAssertEqual([result[@"bytes"] unsignedIntegerValue], data.length);
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:[self path:@"tmp/new.txt"]], data);

    NSDictionary *nested = HDCleanWriteFileWithRoots([self path:@"Library/Caches/newdir/a/b.bin"], data, @[self.root]);
    XCTAssertTrue([nested[@"ok"] boolValue], @"%@", nested);
    XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath:[self path:@"Library/Caches/newdir/a/b.bin"]]);

    NSDictionary *databaseWrite = HDCleanWriteFileWithRoots([self path:@"Library/Caches/MM.sqlite"], data, @[self.root]);
    XCTAssertTrue([databaseWrite[@"ok"] boolValue], @"%@", databaseWrite);
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:[self path:@"Library/Caches/MM.sqlite"]], data);

    NSDictionary *overwriteExisting = HDCleanWriteFileWithRoots([self path:@"Library/Caches/state.sqlite"], data, @[self.root]);
    XCTAssertTrue([overwriteExisting[@"ok"] boolValue], @"%@", overwriteExisting);
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:[self path:@"Library/Caches/state.sqlite"]], data);

    NSDictionary *symlinkWrite = HDCleanWriteFileWithRoots([self path:@"Library/Other/link"], data, @[self.root]);
    XCTAssertFalse([symlinkWrite[@"ok"] boolValue]);
    XCTAssertTrue([symlinkWrite[@"error"] containsString:@"symlink"]);
    NSData *targetData = [NSData dataWithContentsOfFile:[self path:@"Library/Other/target.bin"]];
    XCTAssertEqual(targetData.length, 3U);
    XCTAssertEqual(((const uint8_t *)targetData.bytes)[0], 0x41);

    NSDictionary *rootWrite = HDCleanWriteFileWithRoots(self.root, data, @[self.root]);
    XCTAssertFalse([rootWrite[@"ok"] boolValue]);

    NSDictionary *outsideWrite = HDCleanWriteFileWithRoots(@"/tmp/sodaclean-outside.txt", data, @[self.root]);
    XCTAssertFalse([outsideWrite[@"ok"] boolValue]);
    XCTAssertFalse([[NSFileManager defaultManager] fileExistsAtPath:@"/tmp/sodaclean-outside.txt"]);
}

- (void)testReadWriteFileChunksWithRoots {
    [self writeFile:@"Library/Caches/chunk.bin" bytes:4];
    NSData *first = [@"01234567" dataUsingEncoding:NSUTF8StringEncoding];
    NSData *second = [@"89abcdef" dataUsingEncoding:NSUTF8StringEncoding];

    NSDictionary *writeFirst = HDCleanWriteFileChunkWithRoots([self path:@"Library/Caches/chunk.bin"], 0, first, @[self.root]);
    XCTAssertTrue([writeFirst[@"ok"] boolValue], @"%@", writeFirst);
    NSDictionary *writeSecond = HDCleanWriteFileChunkWithRoots([self path:@"Library/Caches/chunk.bin"], 8, second, @[self.root]);
    XCTAssertTrue([writeSecond[@"ok"] boolValue], @"%@", writeSecond);
    NSData *expected = [@"0123456789abcdef" dataUsingEncoding:NSUTF8StringEncoding];
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:[self path:@"Library/Caches/chunk.bin"]], expected);

    NSDictionary *read = HDCleanReadFileChunkWithRoots([self path:@"Library/Caches/chunk.bin"], 4, 6, @[self.root]);
    XCTAssertTrue([read[@"ok"] boolValue], @"%@", read);
    XCTAssertEqual([read[@"offset"] unsignedLongLongValue], 4ULL);
    XCTAssertEqual([read[@"size"] unsignedLongLongValue], 16ULL);
    XCTAssertEqual([read[@"length"] unsignedIntegerValue], 6U);
    NSData *chunk = [[NSData alloc] initWithBase64EncodedString:read[@"data"] options:0];
    XCTAssertEqualObjects(chunk, [@"456789" dataUsingEncoding:NSUTF8StringEncoding]);

    NSDictionary *beyond = HDCleanReadFileChunkWithRoots([self path:@"Library/Caches/chunk.bin"], 64, 6, @[self.root]);
    XCTAssertFalse([beyond[@"ok"] boolValue]);

    NSDictionary *missingChunk = HDCleanWriteFileChunkWithRoots([self path:@"Library/Caches/missing.bin"], 8, second, @[self.root]);
    XCTAssertFalse([missingChunk[@"ok"] boolValue]);
}

- (void)testCreateDirectoryAndSymlinkWithRoots {
    NSDictionary *mkdir = HDCleanCreateDirectoryWithRoots([self path:@"Library/EmptyDir/Sub"], @[self.root]);
    XCTAssertTrue([mkdir[@"ok"] boolValue], @"%@", mkdir);
    XCTAssertTrue([mkdir[@"created"] boolValue]);
    XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath:[self path:@"Library/EmptyDir/Sub"]]);

    NSDictionary *mkdirAgain = HDCleanCreateDirectoryWithRoots([self path:@"Library/EmptyDir/Sub"], @[self.root]);
    XCTAssertTrue([mkdirAgain[@"ok"] boolValue]);
    XCTAssertFalse([mkdirAgain[@"created"] boolValue]);

    NSDictionary *outsideMkdir = HDCleanCreateDirectoryWithRoots(@"/tmp/sodaclean-outside-dir", @[self.root]);
    XCTAssertFalse([outsideMkdir[@"ok"] boolValue]);

    NSDictionary *link = HDCleanCreateSymlinkWithRoots([self path:@"Library/EmptyDir/alias"], @"Sub", @[self.root]);
    XCTAssertTrue([link[@"ok"] boolValue], @"%@", link);
    XCTAssertTrue([link[@"created"] boolValue]);
    char targetBuffer[PATH_MAX];
    ssize_t length = readlink([self path:@"Library/EmptyDir/alias"].fileSystemRepresentation, targetBuffer, sizeof(targetBuffer) - 1);
    XCTAssertGreaterThan(length, 0);
    targetBuffer[length] = '\0';
    XCTAssertEqualObjects([NSString stringWithUTF8String:targetBuffer], @"Sub");

    NSDictionary *sameLink = HDCleanCreateSymlinkWithRoots([self path:@"Library/EmptyDir/alias"], @"Sub", @[self.root]);
    XCTAssertTrue([sameLink[@"ok"] boolValue]);
    XCTAssertFalse([sameLink[@"created"] boolValue]);

    NSDictionary *differentLink = HDCleanCreateSymlinkWithRoots([self path:@"Library/EmptyDir/alias"], @"Other", @[self.root]);
    XCTAssertFalse([differentLink[@"ok"] boolValue]);

    NSDictionary *throughLink = HDCleanCreateSymlinkWithRoots([self path:@"Library/EmptyDir/alias/evil"], @"x", @[self.root]);
    XCTAssertFalse([throughLink[@"ok"] boolValue]);
    XCTAssertTrue([throughLink[@"error"] containsString:@"symlink"]);

    NSDictionary *list = HDCleanListDirectoryWithRoots([self path:@"Library/EmptyDir"], @[self.root]);
    XCTAssertTrue([list[@"ok"] boolValue]);
    NSDictionary *aliasEntry = nil;
    for (NSDictionary *entry in list[@"entries"]) {
        if ([entry[@"name"] isEqualToString:@"alias"]) aliasEntry = entry;
    }
    XCTAssertNotNil(aliasEntry);
    XCTAssertTrue([aliasEntry[@"isSymlink"] boolValue]);
    XCTAssertEqualObjects(aliasEntry[@"linkTarget"], @"Sub");

    NSDictionary *deleteParent = HDCleanDeleteItemsWithRoots(@[[self path:@"Library/EmptyDir"]], @[self.root]);
    XCTAssertTrue([deleteParent[@"ok"] boolValue], @"%@", deleteParent);
    XCTAssertFalse([[NSFileManager defaultManager] fileExistsAtPath:[self path:@"Library/EmptyDir"]]);
}

- (void)testDirectoryUsageWithRoots {
    [self buildFixture];
    NSString *parent = HDCleanPolicyNormalizePath(self.root.stringByDeletingLastPathComponent);
    NSDictionary *usage = HDCleanDirectoryUsageWithRoots(self.root, @[parent]);
    XCTAssertTrue([usage[@"ok"] boolValue], @"%@", usage);
    XCTAssertEqual([usage[@"bytes"] unsignedLongLongValue], 420ULL);
    XCTAssertEqual([usage[@"files"] unsignedIntegerValue], 10);
    XCTAssertEqual([usage[@"errors"] unsignedIntegerValue], 0);

    NSDictionary *outside = HDCleanDirectoryUsageWithRoots(@"/etc", @[parent]);
    XCTAssertFalse([outside[@"ok"] boolValue]);
    XCTAssertTrue([outside[@"error"] containsString:@"outside"]);

    NSDictionary *file = HDCleanDirectoryUsageWithRoots([self path:@"Library/Caches/big.bin"], @[parent]);
    XCTAssertFalse([file[@"ok"] boolValue]);
}

- (void)testMetadataIdentifierParsing {
    NSData *normal = [NSPropertyListSerialization dataWithPropertyList:@{
        @"MCMMetadataIdentifier": @"com.tencent.xin",
        @"MCMMetadataVersion": @1,
    } format:NSPropertyListBinaryFormat_v1_0 options:0 error:NULL];
    XCTAssertEqualObjects(HDCleanMetadataIdentifierFromData(normal), @"com.tencent.xin");

    NSData *nested = [NSPropertyListSerialization dataWithPropertyList:@{
        @"MCMMetadataInfo": @{@"CFBundleIdentifier": @"com.laiwang.DingTalk"},
    } format:NSPropertyListXMLFormat_v1_0 options:0 error:NULL];
    XCTAssertEqualObjects(HDCleanMetadataIdentifierFromData(nested), @"com.laiwang.DingTalk");

    XCTAssertEqualObjects(HDCleanMetadataIdentifierFromData([@"not a plist" dataUsingEncoding:NSUTF8StringEncoding]), @"");
    XCTAssertEqualObjects(HDCleanMetadataIdentifierFromData(nil), @"");
    XCTAssertEqualObjects(HDCleanMetadataIdentifierFromData([NSData data]), @"");
}

- (void)testInferIdentifierFromPreferences {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *base = [NSTemporaryDirectory() stringByAppendingPathComponent:
                      [NSString stringWithFormat:@"sodaclean-prefs-%@", NSUUID.UUID.UUIDString]];
    XCTAssertTrue([fm createDirectoryAtPath:base withIntermediateDirectories:YES attributes:nil error:nil]);

    NSArray<NSArray<NSString *> *> *cases = @[
        @[@"com.laiwang.DingTalk.plist", @"com.laiwang.DingTalk"],
        @[@"com.tencent.xin-com.liteav.config.plist", @"com.tencent.xin"],
        @[@"group.com.alipay.iphoneclient.plist", @"com.alipay.iphoneclient"],
        @[@"com.tencent.mqq+NTLaunch.plist", @"com.tencent.mqq"],
        @[@"com.example.unknown.plist", @"com.example.unknown"],
        @[@"com.firebase.FIRInstallations.plist", @""],
        @[@"com.apple.AdSupport.plist", @""],
    ];
    for (NSArray<NSString *> *testCase in cases) {
        NSString *dir = [base stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        XCTAssertTrue([fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil]);
        NSString *file = [dir stringByAppendingPathComponent:testCase[0]];
        XCTAssertTrue([fm createFileAtPath:file contents:[NSData data] attributes:nil]);
        XCTAssertEqualObjects(HDCleanInferIdentifierFromPreferences(dir), testCase[1], @"%@", testCase[0]);
    }
    [fm removeItemAtPath:base error:nil];
}

- (void)testInferIdentifierFromContainerLayout {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *base = [NSTemporaryDirectory() stringByAppendingPathComponent:
                      [NSString stringWithFormat:@"sodaclean-infer-%@", NSUUID.UUID.UUIDString]];
    XCTAssertTrue([fm createDirectoryAtPath:base withIntermediateDirectories:YES attributes:nil error:nil]);

    // Saved Application State is authoritative.
    NSString *saved = [base stringByAppendingPathComponent:@"saved/Library/Saved Application State/com.example.Authoritative.savedState"];
    XCTAssertTrue([fm createDirectoryAtPath:saved withIntermediateDirectories:YES attributes:nil error:nil]);
    NSString *savedPrefs = [base stringByAppendingPathComponent:@"saved/Library/Preferences"];
    XCTAssertTrue([fm createDirectoryAtPath:savedPrefs withIntermediateDirectories:YES attributes:nil error:nil]);
    XCTAssertTrue([fm createFileAtPath:[savedPrefs stringByAppendingPathComponent:@"com.example.Other.plist"] contents:[NSData data] attributes:nil]);
    XCTAssertEqualObjects(HDCleanInferIdentifierFromContainer([base stringByAppendingPathComponent:@"saved"]), @"com.example.Authoritative");

    // SplashBoard snapshots name the owning bundle id.
    NSString *splash = [base stringByAppendingPathComponent:@"splash/Library/SplashBoard/Snapshots/com.example.Splash - {DEFAULT GROUP}"];
    XCTAssertTrue([fm createDirectoryAtPath:splash withIntermediateDirectories:YES attributes:nil error:nil]);
    XCTAssertEqualObjects(HDCleanInferIdentifierFromContainer([base stringByAppendingPathComponent:@"splash"]), @"com.example.Splash");

    // HTTPStorages is preferred over Caches and ignores SDK noise domains.
    NSString *http = [base stringByAppendingPathComponent:@"http/Library/HTTPStorages"];
    XCTAssertTrue([fm createDirectoryAtPath:http withIntermediateDirectories:YES attributes:nil error:nil]);
    XCTAssertTrue([fm createDirectoryAtPath:[http stringByAppendingPathComponent:@"com.example.Main"] withIntermediateDirectories:YES attributes:nil error:nil]);
    NSString *caches = [base stringByAppendingPathComponent:@"http/Library/Caches"];
    XCTAssertTrue([fm createDirectoryAtPath:caches withIntermediateDirectories:YES attributes:nil error:nil]);
    XCTAssertTrue([fm createDirectoryAtPath:[caches stringByAppendingPathComponent:@"com.example.Sdk.sdk"] withIntermediateDirectories:YES attributes:nil error:nil]);
    XCTAssertTrue([fm createDirectoryAtPath:[caches stringByAppendingPathComponent:@"com.example.Other"] withIntermediateDirectories:YES attributes:nil error:nil]);
    XCTAssertEqualObjects(HDCleanInferIdentifierFromContainer([base stringByAppendingPathComponent:@"http"]), @"com.example.Main");

    // Containers without any usable clue yield an empty string.
    NSString *empty = [base stringByAppendingPathComponent:@"empty/Library/Preferences"];
    XCTAssertTrue([fm createDirectoryAtPath:empty withIntermediateDirectories:YES attributes:nil error:nil]);
    XCTAssertTrue([fm createFileAtPath:[empty stringByAppendingPathComponent:@"com.firebase.FIRInstallations.plist"] contents:[NSData data] attributes:nil]);
    XCTAssertEqualObjects(HDCleanInferIdentifierFromContainer([base stringByAppendingPathComponent:@"empty"]), @"");

    [fm removeItemAtPath:base error:nil];
}

- (void)testPreferredDisplayName {
    NSBundle *bundle = [NSBundle bundleForClass:self.class];
    NSString *(^localized)(NSString *) = ^(NSString *key) {
        return NSLocalizedStringFromTableInBundle(key, @"Localizable", bundle, key);
    };
    XCTAssertEqualObjects(HDCleanPreferredDisplayName(@"com.tencent.xin", @"WeChat", @"uuid-1"), @"WeChat");
    XCTAssertEqualObjects(HDCleanPreferredDisplayName(@"com.tencent.xin", nil, @"uuid-1"), localized(@"微信"));
    XCTAssertEqualObjects(HDCleanPreferredDisplayName(@"group.com.tencent.xin", @"", @"uuid-2"), localized(@"微信"));
    XCTAssertEqualObjects(HDCleanPreferredDisplayName(@"com.laiwang.DingTalk", nil, @"uuid-3"), localized(@"钉钉"));
    XCTAssertEqualObjects(HDCleanPreferredDisplayName(@"com.alipay.iphoneclient", nil, @"uuid-4"), localized(@"支付宝"));
    XCTAssertEqualObjects(HDCleanPreferredDisplayName(@"com.apple.tips", nil, @"uuid-tips"), localized(@"应用名.提示"));
    XCTAssertEqualObjects(HDCleanPreferredDisplayName(@"com.apple.tv", nil, @"uuid-tv"), localized(@"应用名.视频"));
    XCTAssertEqualObjects(HDCleanPreferredDisplayName(@"com.example.demo", nil, @"uuid-5"), @"com.example.demo");
    XCTAssertEqualObjects(HDCleanPreferredDisplayName(@"", nil, @"uuid-6"), @"uuid-6");
    XCTAssertEqualObjects(HDCleanPreferredDisplayName(@"", nil, @"") , localized(@"未知容器"));
}

- (void)testPreferredDisplayNameFallsBackToRemoteNames {
    NSBundle *bundle = [NSBundle bundleForClass:self.class];
    NSString *(^localized)(NSString *) = ^(NSString *key) {
        return NSLocalizedStringFromTableInBundle(key, @"Localizable", bundle, key);
    };
    NSDictionary<NSString *, NSString *> *names = @{
        @"com.tencent.xin": @"RemoteWeChat",
        @"com.example": @"Example",
    };
    XCTAssertEqualObjects(HDCleanPreferredDisplayNameWithRemoteNames(@"com.tencent.xin", @"WeChat", @"uuid-1", names),
                          @"WeChat");
    XCTAssertEqualObjects(HDCleanPreferredDisplayNameWithRemoteNames(@"group.com.tencent.xin", @"", @"uuid-2", names),
                          @"RemoteWeChat");
    XCTAssertEqualObjects(HDCleanPreferredDisplayNameWithRemoteNames(@"com.example.demo", @"System", @"uuid-3", names),
                          @"System");
    XCTAssertEqualObjects(HDCleanPreferredDisplayNameWithRemoteNames(@"com.example.demo", nil, @"uuid-4", names),
                          @"Example");
    XCTAssertEqualObjects(HDCleanPreferredDisplayNameWithRemoteNames(@"com.tencent.xin", nil, @"uuid-5", nil),
                          localized(@"微信"));
    XCTAssertEqualObjects(HDCleanPreferredDisplayNameWithRemoteNames(@"", nil, @"uuid-6", names),
                          @"uuid-6");
}

@end
