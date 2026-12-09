#include "SignalChannel.h"

#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

_Static_assert(ATOMIC_LONG_LOCK_FREE == 2 && ATOMIC_LLONG_LOCK_FREE == 2,
               "Signal channels require lock-free 64-bit atomics");

struct OOSignalChannel {
    size_t size;
    size_t words;
    _Atomic(uint64_t) generation;
    _Atomic(uint64_t) timestamp;
    _Atomic(uint64_t) payload[];
};

OOSignalChannel *OOSignalChannelCreate(size_t size) {
    size_t words = (size + sizeof(uint64_t) - 1) / sizeof(uint64_t);
    OOSignalChannel *channel = malloc(sizeof(*channel) + words * sizeof(channel->payload[0]));
    if (channel == NULL) {
        return NULL;
    }
    channel->size = size;
    channel->words = words;
    atomic_init(&channel->generation, 0);
    atomic_init(&channel->timestamp, 0);
    for (size_t index = 0; index < words; ++index) {
        atomic_init(&channel->payload[index], 0);
    }
    return channel;
}

void OOSignalChannelDestroy(OOSignalChannel *channel) {
    free(channel);
}

static size_t wordSize(const OOSignalChannel *channel, size_t offset) {
    size_t remaining = channel->size - offset;
    return remaining < sizeof(uint64_t) ? remaining : sizeof(uint64_t);
}

// Sequential consistency orders the generation markers with every payload word.
// An odd generation reserves the channel for one writer. Readers never wait.
bool OOSignalChannelPublish(OOSignalChannel *channel, uint64_t timestamp, const void *value) {
    uint64_t generation = atomic_load(&channel->generation);
    if ((generation & 1) || !atomic_compare_exchange_strong(&channel->generation, &generation, generation + 1)) {
        return false;
    }
    if (generation == 0 || timestamp >= atomic_load(&channel->timestamp)) {
        for (size_t index = 0; index < channel->words; ++index) {
            size_t offset = index * sizeof(uint64_t);
            uint64_t word = 0;
            memcpy(&word, (const unsigned char *)value + offset, wordSize(channel, offset));
            atomic_store(&channel->payload[index], word);
        }
        atomic_store(&channel->timestamp, timestamp);
        atomic_store(&channel->generation, generation + 2);
        return true;
    }
    atomic_store(&channel->generation, generation);
    return false;
}

bool OOSignalChannelRead(const OOSignalChannel *channel, uint64_t *timestamp, void *value) {
    uint64_t generation = atomic_load(&channel->generation);
    if (generation == 0 || (generation & 1)) {
        return false;
    }
    *timestamp = atomic_load(&channel->timestamp);
    for (size_t index = 0; index < channel->words; ++index) {
        size_t offset = index * sizeof(uint64_t);
        uint64_t word = atomic_load(&channel->payload[index]);
        memcpy((unsigned char *)value + offset, &word, wordSize(channel, offset));
    }
    return atomic_load(&channel->generation) == generation;
}
