#include "PCMBuffer.h"

#include <mach/mach_time.h>
#include <stdatomic.h>
#include <stdlib.h>

_Static_assert(ATOMIC_LONG_LOCK_FREE == 2 && ATOMIC_LLONG_LOCK_FREE == 2,
               "The PCM buffer requires lock-free 64-bit atomics");

struct OOPCMBuffer {
    size_t capacity;
    _Atomic(uint64_t) read;
    _Atomic(uint64_t) write;
    _Atomic(uint64_t) dropped;
    OOPCMFrame frames[];
};

OOPCMBuffer *OOPCMBufferCreate(size_t capacity) {
    if (capacity == 0 || capacity > (SIZE_MAX - sizeof(OOPCMBuffer)) / sizeof(OOPCMFrame)) {
        return NULL;
    }
    OOPCMBuffer *buffer = calloc(1, sizeof(*buffer) + capacity * sizeof(OOPCMFrame));
    if (buffer != NULL) {
        buffer->capacity = capacity;
        atomic_init(&buffer->read, 0);
        atomic_init(&buffer->write, 0);
        atomic_init(&buffer->dropped, 0);
    }
    return buffer;
}

void OOPCMBufferDestroy(OOPCMBuffer *buffer) { free(buffer); }

size_t OOPCMBufferRead(OOPCMBuffer *buffer, OOPCMFrame *frames, size_t capacity) {
    const uint64_t read = atomic_load_explicit(&buffer->read, memory_order_relaxed);
    const uint64_t write = atomic_load_explicit(&buffer->write, memory_order_acquire);
    const size_t available = write - read;
    const size_t count = capacity < available ? capacity : available;
    size_t slot = read % buffer->capacity;
    for (size_t index = 0; index < count; ++index) {
        frames[index] = buffer->frames[slot];
        if (++slot == buffer->capacity) { slot = 0; }
    }
    atomic_store_explicit(&buffer->read, read + count, memory_order_release);
    return count;
}

uint64_t OOPCMBufferDroppedFrames(const OOPCMBuffer *buffer) {
    return atomic_load_explicit(&buffer->dropped, memory_order_relaxed);
}

size_t OOPCMBufferWrite(OOPCMBuffer *buffer, const float *left, size_t leftStride,
                       const float *right, size_t rightStride, size_t count,
                       uint64_t firstFrame, double sampleRate) {
    const uint64_t write = atomic_load_explicit(&buffer->write, memory_order_relaxed);
    const uint64_t read = atomic_load_explicit(&buffer->read, memory_order_acquire);
    const size_t room = buffer->capacity - (write - read);
    const size_t accepted = count < room ? count : room;
    const double frameNanoseconds = 1e9 / sampleRate;
    size_t slot = write % buffer->capacity;
    for (size_t index = 0; index < accepted; ++index) {
        buffer->frames[slot] = (OOPCMFrame){
            firstFrame + (uint64_t)(index * frameNanoseconds), sampleRate,
            left[index * leftStride], right[index * rightStride]
        };
        if (++slot == buffer->capacity) { slot = 0; }
    }
    atomic_store_explicit(&buffer->write, write + accepted, memory_order_release);
    if (accepted < count) {
        atomic_fetch_add_explicit(&buffer->dropped, count - accepted, memory_order_relaxed);
    }
    return accepted;
}

struct OOCaptureContext {
    OOPCMBuffer *buffer;
    double sampleRate;
    mach_timebase_info_data_t timebase;
};

OOCaptureContext *OOCaptureContextCreate(OOPCMBuffer *buffer, double sampleRate) {
    OOCaptureContext *context = malloc(sizeof(*context));
    if (context != NULL) {
        context->buffer = buffer;
        context->sampleRate = sampleRate;
        mach_timebase_info(&context->timebase);
    }
    return context;
}

void OOCaptureContextDestroy(OOCaptureContext *context) { free(context); }

static OSStatus captureIOProc(AudioObjectID device, const AudioTimeStamp *now,
                              const AudioBufferList *input, const AudioTimeStamp *inputTime,
                              AudioBufferList *output, const AudioTimeStamp *outputTime,
                              void *client) {
    const OOCaptureContext *context = client;
    if (input == NULL || input->mNumberBuffers == 0) { return noErr; }
    const AudioBuffer *left = &input->mBuffers[0];
    const AudioBuffer *right = left;
    if (left->mData == NULL || left->mNumberChannels == 0) { return noErr; }
    const float *rightSamples = left->mData;
    if (left->mNumberChannels > 1) {
        ++rightSamples;
    } else if (input->mNumberBuffers > 1 && input->mBuffers[1].mData != NULL &&
               input->mBuffers[1].mNumberChannels > 0) {
        right = &input->mBuffers[1];
        rightSamples = right->mData;
    }
    const size_t leftCount = left->mDataByteSize / sizeof(float) / left->mNumberChannels;
    const size_t rightCount = right->mDataByteSize / sizeof(float) / right->mNumberChannels;
    const size_t count = leftCount < rightCount ? leftCount : rightCount;
    const uint64_t hostTime = inputTime->mFlags & kAudioTimeStampHostTimeValid
        ? inputTime->mHostTime : mach_absolute_time();
    const uint64_t firstFrame = (__uint128_t)hostTime * context->timebase.numer / context->timebase.denom;
    OOPCMBufferWrite(context->buffer, left->mData, left->mNumberChannels,
                     rightSamples, right->mNumberChannels, count, firstFrame, context->sampleRate);
    return noErr;
}

OSStatus OOCaptureCreateIOProc(AudioObjectID device, OOCaptureContext *context, AudioDeviceIOProcID *proc) {
    return AudioDeviceCreateIOProcID(device, captureIOProc, context, proc);
}
