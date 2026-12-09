#include "OOHap.h"
#include <math.h>
#include <string.h>

#define BCDEC_IMPLEMENTATION
#define BCDEC_STATIC
#include "BCDec/bcdec.h"

static void decode_chunks(HapDecodeWorkFunction work, void *chunks, unsigned int count, void *unused)
{
    (void)unused;
    for (unsigned int i = 0; i < count; ++i) work(chunks, i);
}

unsigned int oo_hap_decode(const void *input, unsigned long input_size, unsigned int index,
                           void *output, unsigned long output_size, unsigned long *used,
                           unsigned int *format)
{
    return HapDecode(input, input_size, index, decode_chunks, NULL, output, output_size, used, format);
}

static uint8_t normalized_byte(float value)
{
    return (uint8_t)roundf(fminf(fmaxf(value, 0), 1) * 255);
}

void oo_hap_rgba(const uint8_t *color, const uint8_t *alpha, unsigned int format,
                 int width, int height, uint8_t *rgba)
{
    int color_stride = format == HapTextureFormat_RGB_DXT1 || format == HapTextureFormat_A_RGTC1 ? 8 : 16;
    for (int y = 0; y < height; y += 4) {
        for (int x = 0; x < width; x += 4) {
            uint8_t block[16][4];
            uint8_t opacity[16];
            float hdr[16][3];
            switch (format) {
                case HapTextureFormat_RGB_DXT1: bcdec_bc1(color, block, 16); break;
                case HapTextureFormat_RGBA_DXT5:
                case HapTextureFormat_YCoCg_DXT5: bcdec_bc3(color, block, 16); break;
                case HapTextureFormat_RGBA_BPTC_UNORM: bcdec_bc7(color, block, 16); break;
                case HapTextureFormat_A_RGTC1: bcdec_bc4(color, opacity, 4); break;
                case HapTextureFormat_RGB_BPTC_UNSIGNED_FLOAT:
                case HapTextureFormat_RGB_BPTC_SIGNED_FLOAT:
                    bcdec_bc6h_float(color, hdr, 12, format == HapTextureFormat_RGB_BPTC_SIGNED_FLOAT);
                    break;
                default: return;
            }
            if (alpha) bcdec_bc4(alpha, opacity, 4);
            for (int dy = 0; dy < 4 && y + dy < height; ++dy) {
                for (int dx = 0; dx < 4 && x + dx < width; ++dx) {
                    int index = dy * 4 + dx;
                    uint8_t *pixel = block[index];
                    if (format == HapTextureFormat_YCoCg_DXT5) {
                        float scale = 1.0f + pixel[2] * (8.0f / 255.0f);
                        float co = ((float)pixel[0] - 128.0f) / (255.0f * scale);
                        float cg = ((float)pixel[1] - 128.0f) / (255.0f * scale);
                        float luma = pixel[3] / 255.0f;
                        pixel[0] = normalized_byte(luma + co - cg);
                        pixel[1] = normalized_byte(luma + cg);
                        pixel[2] = normalized_byte(luma - co - cg);
                        pixel[3] = alpha ? opacity[index] : 255;
                    } else if (format == HapTextureFormat_A_RGTC1) {
                        pixel[0] = pixel[1] = pixel[2] = 255;
                        pixel[3] = opacity[index];
                    } else if (format == HapTextureFormat_RGB_BPTC_UNSIGNED_FLOAT ||
                               format == HapTextureFormat_RGB_BPTC_SIGNED_FLOAT) {
                        for (int c = 0; c < 3; ++c) pixel[c] = normalized_byte(hdr[index][c]);
                        pixel[3] = 255;
                    } else if (format == HapTextureFormat_RGB_DXT1) {
                        pixel[3] = 255;
                    }
                    memcpy(rgba + ((size_t)(y + dy) * width + x + dx) * 4, pixel, 4);
                }
            }
            color += color_stride;
            if (alpha) alpha += 8;
        }
    }
}
