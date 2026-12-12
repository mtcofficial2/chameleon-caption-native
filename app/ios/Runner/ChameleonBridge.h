#import <Foundation/Foundation.h>
NS_ASSUME_NONNULL_BEGIN
@interface ChameleonBridge : NSObject
+ (int32_t)renderPreview:(void* _Nullable)renderer document:(void* _Nullable)document into:(uint8_t* _Nullable)dst width:(int32_t)w height:(int32_t)h stride:(int32_t)stride;
@end
NS_ASSUME_NONNULL_END
