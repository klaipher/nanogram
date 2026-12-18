#import "TGMediaAssetsGifCell.h"
#import "TGMediaPickerShadow.h"

#import "LegacyComponentsInternal.h"
#import <LegacyComponents/TGFont.h>

NSString *const TGMediaAssetsGifCellKind = @"TGMediaAssetsGifCellKind";

@interface TGMediaAssetsGifCell ()
{
    UIImageView *_shadowView;
    UILabel *_typeLabel;
}
@end

@implementation TGMediaAssetsGifCell

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self != nil)
    {
        _shadowView = [[UIImageView alloc] initWithFrame:CGRectMake(0, frame.size.height - 20, frame.size.width, 20)];
        _shadowView.image = TGMediaPickerShadowImage();
        [self addSubview:_shadowView];
        
        _typeLabel = [[UILabel alloc] init];
        _typeLabel.textColor = [UIColor whiteColor];
        _typeLabel.backgroundColor = [UIColor clearColor];
        _typeLabel.textAlignment = NSTextAlignmentLeft;
        _typeLabel.font = TGBoldSystemFontOfSize(13);
        _typeLabel.text = @"GIF";
        [_typeLabel sizeToFit];
        [self addSubview:_typeLabel];
        
        if (@available(iOS 11.0, *)) {
            _shadowView.accessibilityIgnoresInvertColors = true;
            _typeLabel.accessibilityIgnoresInvertColors = true;
        }
    }
    return self;
}

- (void)layoutSubviews
{
    [super layoutSubviews];
    
    _shadowView.frame = (CGRect){ { 0, self.frame.size.height - _shadowView.frame.size.height }, {self.frame.size.width, _shadowView.frame.size.height } };
    
    CGSize typeSize = _typeLabel.frame.size;
    _typeLabel.frame = CGRectMake(self.frame.size.width - floor(typeSize.width) - 5.0, self.frame.size.height - floor(typeSize.height) - 4.0, typeSize.width, typeSize.height);
}

@end
