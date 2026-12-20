//
//  HDCleanPolicyTests.m
//  ZTAppCleanTests
//
//  Created by zt on 2026/12/17.
//

#import <XCTest/XCTest.h>
#import "HDCleanPolicy.h"

@interface HDCleanPolicyTests : XCTestCase
@end

@implementation HDCleanPolicyTests

- (void)testNormalizePath {
    XCTAssertEqualObjects(HDCleanPolicyNormalizePath(@"/var/mobile/Containers/Data/Application/ABC"),
                          @"/private/var/mobile/Containers/Data/Application/ABC");
    XCTAssertEqualObjects(HDCleanPolicyNormalizePath(@"/private/var/mobile/Containers/Data/Application/ABC/../ABC/tmp/"),
                          @"/private/var/mobile/Containers/Data/Application/ABC/tmp");
    XCTAssertEqualObjects(HDCleanPolicyNormalizePath(@"relative/path"), @"");
    XCTAssertEqualObjects(HDCleanPolicyNormalizePath(@"/../../etc"), @"");
    XCTAssertEqualObjects(HDCleanPolicyNormalizePath(nil), @"");
}

- (void)testMatchedRoot {
    NSString *app = @"/private/var/mobile/Containers/Data/Application/UUID-1/Library/Caches";
    XCTAssertEqualObjects(HDCleanPolicyMatchedRoot(app),
                          @"/private/var/mobile/Containers/Data/Application");
    XCTAssertEqualObjects(HDCleanPolicyMatchedRoot(@"/var/mobile/Containers/Shared/AppGroup/G1/Library/Caches"),
                          @"/private/var/mobile/Containers/Shared/AppGroup");
    XCTAssertNil(HDCleanPolicyMatchedRoot(@"/private/var/mobile/Library/Caches"));
    XCTAssertNil(HDCleanPolicyMatchedRoot(@"/private/var/mobile/Containers/Data/ApplicationX/UUID"));
    XCTAssertNil(HDCleanPolicyMatchedRoot(@"/private/var/mobile/Containers/Data/ApplicationSuffix"));
}

- (void)testFixedSandboxDirectoryNames {
    for (NSString *name in @[@"Documents", @"documents", @"Library", @"tmp", @"SystemData", @"systemdata"]) {
        XCTAssertTrue(HDCleanPolicyIsFixedSandboxDirectory(name), @"%@ should be fixed", name);
    }
    for (NSString *name in @[@"Caches", @"Media", @"Preferences", @"Library/Caches", @"Documents/Caches", @"tmp/foo"]) {
        XCTAssertFalse(HDCleanPolicyIsFixedSandboxDirectory(name), @"%@ should not be fixed", name);
    }
    XCTAssertFalse(HDCleanPolicyIsFixedSandboxDirectory(nil));
    XCTAssertFalse(HDCleanPolicyIsFixedSandboxDirectory(@""));
}

- (void)testCleanupCandidateWhitelist {
    for (NSString *name in @[@"caches", @"Caches", @"CACHE", @"cache", @"tmp", @"TMP",
                             @"temp", @"Temp", @"logs", @"LOG", @"log", @".cache", @".tmp", @".TMP"]) {
        XCTAssertTrue(HDCleanPolicyIsCleanupCandidateName(name), @"%@ should match whitelist", name);
    }
    for (NSString *name in @[@"cache2", @"caches-old", @"media", @"Preferences",
                             @"Library/Caches", @"Documents/Caches", @".cached", @".DS_Store"]) {
        XCTAssertFalse(HDCleanPolicyIsCleanupCandidateName(name), @"%@ should not match whitelist", name);
    }
    XCTAssertFalse(HDCleanPolicyIsCleanupCandidateName(nil));
    XCTAssertFalse(HDCleanPolicyIsCleanupCandidateName(@""));
}

- (void)testProtectedFiles {
    for (NSString *name in @[@"MM.sqlite", @"message.sqlite-wal", @"cache.db", @"foo.db-shm",
                             @"data.realm", @"a.sqlite3", @"wcdb.dat", @"keychain-2.db", @"tcc.db"]) {
        XCTAssertTrue(HDCleanPolicyIsProtectedFile(name), @"%@ should be protected", name);
    }
    for (NSString *name in @[@"thumb.jpg", @"video.mp4", @"config.plist", @"random.bin", @"README"]) {
        XCTAssertFalse(HDCleanPolicyIsProtectedFile(name), @"%@ should not be protected", name);
    }
}

- (void)testEvaluateRelativeDirectoryPath {
    NSString *reason = nil;
    XCTAssertTrue(HDCleanPolicyEvaluateRelativeDirectoryPath(@"Library/Caches", &reason));
    XCTAssertEqualObjects(reason, HDCleanPolicyReasonOK);
    XCTAssertTrue(HDCleanPolicyEvaluateRelativeDirectoryPath(@"Documents/Caches", &reason));
    XCTAssertEqualObjects(reason, HDCleanPolicyReasonOK);
    XCTAssertTrue(HDCleanPolicyEvaluateRelativeDirectoryPath(@"Documents/foo/bar", &reason));
    XCTAssertTrue(HDCleanPolicyEvaluateRelativeDirectoryPath(@"tmp/.hidden", &reason));
    XCTAssertTrue(HDCleanPolicyEvaluateRelativeDirectoryPath(@"Library/Logs", &reason));
    XCTAssertTrue(HDCleanPolicyEvaluateRelativeDirectoryPath(@"Library/.cache", &reason));
    XCTAssertTrue(HDCleanPolicyEvaluateRelativeDirectoryPath(@"Library/Caches/sub", &reason));
    XCTAssertTrue(HDCleanPolicyEvaluateRelativeDirectoryPath(@"Library/Application Support/Chat", &reason));

    for (NSString *fixed in @[@"Documents", @"documents", @"Library", @"tmp", @"TMP", @"SystemData"]) {
        XCTAssertFalse(HDCleanPolicyEvaluateRelativeDirectoryPath(fixed, &reason), @"%@ should be rejected", fixed);
        XCTAssertEqualObjects(reason, HDCleanPolicyReasonFixedSandboxDirectory);
    }

    XCTAssertFalse(HDCleanPolicyEvaluateRelativeDirectoryPath(@"../Caches", &reason));
    XCTAssertEqualObjects(reason, HDCleanPolicyReasonInvalidComponent);
    XCTAssertFalse(HDCleanPolicyEvaluateRelativeDirectoryPath(@"/Library/Caches", &reason));
    XCTAssertEqualObjects(reason, HDCleanPolicyReasonAbsolutePath);
    XCTAssertFalse(HDCleanPolicyEvaluateRelativeDirectoryPath(@"", &reason));
    XCTAssertEqualObjects(reason, HDCleanPolicyReasonEmptyPath);
    XCTAssertFalse(HDCleanPolicyEvaluateRelativeDirectoryPath(nil, &reason));
    XCTAssertEqualObjects(reason, HDCleanPolicyReasonEmptyPath);
}

@end
