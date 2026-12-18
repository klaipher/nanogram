#import <MtProtoKit/MTKeychain.h>

@implementation MTDeprecated

+ (id)unarchiveDeprecatedWithData:(NSData *)data {
    // Older video edit adjustments store geometry as NSValue and their tools
    // as nested Foundation dictionaries. Never accept application classes here.
    NSSet<Class> *classes = [NSSet setWithObjects:[NSDictionary class], [NSArray class], [NSString class], [NSNumber class], [NSValue class], [NSData class], [NSNull class], nil];
    @try {
        return [NSKeyedUnarchiver unarchivedObjectOfClasses:classes fromData:data error:NULL];
    } @catch (__unused NSException *exception) {
        return nil;
    }
}

@end


