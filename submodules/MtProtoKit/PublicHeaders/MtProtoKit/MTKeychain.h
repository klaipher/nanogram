

#import <Foundation/Foundation.h>

@protocol MTKeychain <NSObject>

- (void)setObject:(id _Null_unspecified)object forKey:(NSString * _Null_unspecified)aKey group:(NSString * _Null_unspecified)group;
- (NSDictionary * _Null_unspecified)dictionaryForKey:(NSString * _Null_unspecified)aKey group:(NSString * _Null_unspecified)group;
- (NSNumber * _Null_unspecified)numberForKey:(NSString * _Null_unspecified)aKey group:(NSString * _Null_unspecified)group;
- (void)removeObjectForKey:(NSString * _Null_unspecified)aKey group:(NSString * _Null_unspecified)group;

@end

@interface MTKeychainArchive : NSObject

+ (NSDictionary * _Nullable)dictionaryFromData:(NSData * _Nonnull)data forKey:(NSString * _Nonnull)key NS_SWIFT_NAME(dictionary(from:forKey:));

@end

@interface MTDeprecated : NSObject

+ (id _Null_unspecified)unarchiveDeprecatedWithData:(NSData * _Null_unspecified)data;

@end
