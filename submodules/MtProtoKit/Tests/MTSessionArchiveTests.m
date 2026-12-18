#import <XCTest/XCTest.h>
#import <MtProtoKit/MTKeychain.h>
#import <MtProtoKit/MTDatacenterAuthInfo.h>
#import <MtProtoKit/MTDatacenterSaltInfo.h>

@interface MTSessionArchiveTests : XCTestCase
@end

@implementation MTSessionArchiveTests

- (void)testBothArchiveGenerationsDecode {
    NSData *key = [NSMutableData dataWithLength:256];
    MTDatacenterAuthInfo *info = [[MTDatacenterAuthInfo alloc] initWithAuthKey:key authKeyId:23 validUntilTimestamp:INT32_MAX saltSet:@[] authKeyAttributes:@{@"apiInitializationHash": @"hash"}];
    for (NSNumber *secure in @[@NO, @YES]) {
        NSData *encoded = [NSKeyedArchiver archivedDataWithRootObject:@{@2: info} requiringSecureCoding:secure.boolValue error:NULL];
        XCTAssertNotNil(encoded);
        NSDictionary *decoded = [MTKeychainArchive dictionaryFromData:encoded forKey:@"datacenterAuthInfoById"];
        MTDatacenterAuthInfo *entry = decoded[@2];
        XCTAssertEqualObjects(entry.authKey, key);
        XCTAssertEqual(entry.authKeyId, 23);
        XCTAssertEqualObjects(entry.authKeyAttributes[@"apiInitializationHash"], @"hash");
        XCTAssertNil([MTKeychainArchive dictionaryFromData:encoded forKey:@"cleanupSessionIdsByAuthKeyId"]);
    }
}

- (void)testUnexpectedClassOrDamagedDataIsRejected {
    NSData *wrong = [NSKeyedArchiver archivedDataWithRootObject:@{@2: [NSDate date]} requiringSecureCoding:YES error:NULL];
    XCTAssertNil([MTKeychainArchive dictionaryFromData:wrong forKey:@"datacenterAuthInfoById"]);
    XCTAssertNil([MTKeychainArchive dictionaryFromData:[NSData data] forKey:@"datacenterAuthInfoById"]);
}

@end
