//
//  ASLiveObjectCounters.h
//  Nanogram
//
//  Lock-free live counters for the memory log. Each is one atomic add per object created or destroyed, never a lock
//  or an allocation per count, so they are safe on the hot paths of node creation. Read by the memory probes.
//

#import <Foundation/Foundation.h>
#import <AsyncDisplayKit/ASBaseDefines.h>

NS_ASSUME_NONNULL_BEGIN

/// Kinds of chat-level objects whose live count the memory log reports. A count that only goes up after chats close is
/// the owner that something keeps alive.
typedef NS_ENUM(NSInteger, ASLiveObjectKind) {
  ASLiveObjectKindDisplayNode = 0,
  ASLiveObjectKindListViewItemNode = 1,
  ASLiveObjectKindChatMessageItemView = 2,
  ASLiveObjectKindInlineStickerItemLayer = 3,
  ASLiveObjectKindReactionIconView = 4,
  ASLiveObjectKindEmojiStatusView = 5,
};

/// Number of kinds above.
AS_EXTERN NSInteger ASLiveObjectKindCount(void);

/// Name of a kind, for the log. Empty for an unknown kind.
AS_EXTERN NSString *ASLiveObjectKindName(ASLiveObjectKind kind);

/// Live objects of a kind now (0 for an unknown kind).
AS_EXTERN int64_t ASLiveObjectCount(ASLiveObjectKind kind);

/// Adds `delta` (+1 on creation, -1 on destruction) to a kind.
AS_EXTERN void ASLiveObjectAdjust(ASLiveObjectKind kind, int64_t delta);

/// Counts one live object of a kind for as long as the token lives. A Swift object keeps one as a property
/// (`private let liveToken = ASLiveObjectToken(kind: .reactionIconView)`).
AS_SUBCLASSING_RESTRICTED
@interface ASLiveObjectToken : NSObject

- (instancetype)initWithKind:(ASLiveObjectKind)kind NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

@end

NS_ASSUME_NONNULL_END
