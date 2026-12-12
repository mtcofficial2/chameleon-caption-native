#import "ChameleonBridge.h"
#include "chameleon_core.h"

@implementation ChameleonBridge
+ (int32_t)renderPreview:(void*)renderer document:(void*)document into:(uint8_t*)dst width:(int32_t)w height:(int32_t)h stride:(int32_t)stride {
  if (!renderer || !document || !dst) return -1;
  uint32_t ow = 0, oh = 0;
  int32_t rc = cc_render_preview_rgba((cc_renderer*)renderer, (cc_document*)document, (uint32_t)w, (uint32_t)h, dst, (uint32_t)stride, &ow, &oh);
  for (uint32_t y = 0; y < oh; ++y) {  // CVPixelBuffer is BGRA: swap R and B
    uint8_t* row = dst + (size_t)y * stride;
    for (uint32_t x = 0; x < ow; ++x) { uint8_t t = row[x * 4]; row[x * 4] = row[x * 4 + 2]; row[x * 4 + 2] = t; }
  }
  return rc;
}
@end
