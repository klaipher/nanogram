//
//  ASLiveObjectCounters.mm
//  Nanogram
//

#import <AsyncDisplayKit/ASLiveObjectCounters.h>

#import <atomic>

static const NSInteger kASLiveObjectKindCount = 6;

static std::atomic<int64_t> gLiveObjectCounts[kASLiveObjectKindCount];

NSInteger ASLiveObjectKindCount(void)
{
  return kASLiveObjectKindCount;
}

NSString *ASLiveObjectKindName(ASLiveObjectKind kind)
{
  switch (kind) {
    case ASLiveObjectKindDisplayNode: return @"ASDisplayNode";
    case ASLiveObjectKindListViewItemNode: return @"ListViewItemNode";
    case ASLiveObjectKindChatMessageItemView: return @"ChatMessageItemView";
    case ASLiveObjectKindInlineStickerItemLayer: return @"InlineStickerItemLayer";
    case ASLiveObjectKindReactionIconView: return @"ReactionIconView";
    case ASLiveObjectKindEmojiStatusView: return @"EmojiStatusComponent.View";
  }
  return @"";
}

int64_t ASLiveObjectCount(ASLiveObjectKind kind)
{
  if (kind < 0 || kind >= kASLiveObjectKindCount) {
    return 0;
  }
  return gLiveObjectCounts[kind].load(std::memory_order_relaxed);
}

void ASLiveObjectAdjust(ASLiveObjectKind kind, int64_t delta)
{
  if (kind < 0 || kind >= kASLiveObjectKindCount) {
    return;
  }
  gLiveObjectCounts[kind].fetch_add(delta, std::memory_order_relaxed);
}

@implementation ASLiveObjectToken {
  ASLiveObjectKind _kind;
}

- (instancetype)initWithKind:(ASLiveObjectKind)kind
{
  if (self = [super init]) {
    _kind = kind;
    ASLiveObjectAdjust(kind, 1);
  }
  return self;
}

- (void)dealloc
{
  ASLiveObjectAdjust(_kind, -1);
}

@end
