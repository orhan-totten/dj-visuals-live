#ifndef OO_SIGNAL_CHANNEL_H
#define OO_SIGNAL_CHANNEL_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef struct {
    float logBins[32];
    float linearBins[512];
} OOSpectrumStorage;

typedef struct OOSignalChannel OOSignalChannel;

OOSignalChannel *OOSignalChannelCreate(size_t size);
void OOSignalChannelDestroy(OOSignalChannel *channel);
bool OOSignalChannelPublish(OOSignalChannel *channel, uint64_t timestamp, const void *value);
bool OOSignalChannelRead(const OOSignalChannel *channel, uint64_t *timestamp, void *value);

#endif
