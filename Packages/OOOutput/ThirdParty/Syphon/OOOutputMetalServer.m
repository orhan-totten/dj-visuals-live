#import "OOOutputMetalServer.h"
#import "SyphonServerBase.h"
#import <IOSurface/IOSurface.h>

@interface SyphonServerBase (OOOutputSurface)
- (IOSurfaceRef)newSurfaceForWidth:(size_t)width height:(size_t)height options:(NSDictionary *)options;
- (void)publish;
@end

@implementation OOOutputMetalServer {
    SyphonServerBase *_server;
    id<MTLDevice> _device;
    id<MTLTexture> _destination;
}

- (nullable instancetype)initWithName:(NSString *)name device:(id<MTLDevice>)device {
    self = [super init];
    if (self) {
        _server = [[SyphonServerBase alloc] initWithName:name options:nil];
        if (!_server) return nil;
        _device = device;
    }
    return self;
}

- (BOOL)hasClients {
    return _server.hasClients;
}

- (void)copyFrame:(id<MTLTexture>)texture toCommandBuffer:(id<MTLCommandBuffer>)commands {
    if (!_server.hasClients || texture.pixelFormat != MTLPixelFormatBGRA8Unorm || texture.framebufferOnly) return;
    if (_destination.width != texture.width || _destination.height != texture.height) {
        IOSurfaceRef surface = [_server newSurfaceForWidth:texture.width height:texture.height options:nil];
        if (!surface) return;
        MTLTextureDescriptor *descriptor =
            [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                               width:texture.width height:texture.height mipmapped:NO];
        descriptor.storageMode = MTLStorageModeShared;
        _destination = [_device newTextureWithDescriptor:descriptor iosurface:surface plane:0];
        CFRelease(surface);
        if (!_destination) return;
    }

    id<MTLBlitCommandEncoder> blit = [commands blitCommandEncoder];
    if (!blit) return;
    [blit copyFromTexture:texture sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0)
               sourceSize:MTLSizeMake(texture.width, texture.height, 1)
                 toTexture:_destination destinationSlice:0 destinationLevel:0
         destinationOrigin:MTLOriginMake(0, 0, 0)];
    [blit endEncoding];
    SyphonServerBase *server = _server;
    [commands addCompletedHandler:^(id<MTLCommandBuffer> finished) {
        if (finished.status == MTLCommandBufferStatusCompleted) [server publish];
    }];
}
@end
