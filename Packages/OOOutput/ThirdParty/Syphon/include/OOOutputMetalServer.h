#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

NS_ASSUME_NONNULL_BEGIN

@interface OOOutputMetalServer : NSObject
- (nullable instancetype)initWithName:(NSString *)name device:(id<MTLDevice>)device;
- (instancetype)init NS_UNAVAILABLE;
@property (nonatomic, readonly) BOOL hasClients;
- (void)copyFrame:(id<MTLTexture>)texture toCommandBuffer:(id<MTLCommandBuffer>)commands
    NS_SWIFT_NAME(copyFrame(_:into:));
@end

NS_ASSUME_NONNULL_END
