#ifndef OO_HAP_H
#define OO_HAP_H

#include <stdint.h>
#include "hap.h"

unsigned int oo_hap_decode(const void *input, unsigned long input_size, unsigned int index,
                           void *output, unsigned long output_size, unsigned long *used,
                           unsigned int *format);

void oo_hap_rgba(const uint8_t *color, const uint8_t *alpha, unsigned int format,
                 int width, int height, uint8_t *rgba);

#endif
