#ifndef OOPCMBuffer_h
#define OOPCMBuffer_h

#include <CoreAudio/CoreAudio.h>
#include <stddef.h>
#include <stdint.h>

typedef struct OOPCMBuffer OOPCMBuffer;

typedef struct {
    uint64_t nanoseconds;
    double sampleRate;
    float left;
    float right;
} OOPCMFrame;

OOPCMBuffer *OOPCMBufferCreate(size_t capacity);
void OOPCMBufferDestroy(OOPCMBuffer *buffer);
size_t OOPCMBufferRead(OOPCMBuffer *buffer, OOPCMFrame *frames, size_t capacity);
uint64_t OOPCMBufferDroppedFrames(const OOPCMBuffer *buffer);

// Only one producer may write at a time, including the HAL callback.
size_t OOPCMBufferWrite(OOPCMBuffer *buffer, const float *left, size_t leftStride,
                       const float *right, size_t rightStride, size_t count,
                       uint64_t firstFrame, double sampleRate);

typedef struct OOCaptureContext OOCaptureContext;
OOCaptureContext *OOCaptureContextCreate(OOPCMBuffer *buffer, double sampleRate);
void OOCaptureContextDestroy(OOCaptureContext *context);
OSStatus OOCaptureCreateIOProc(AudioObjectID device, OOCaptureContext *context, AudioDeviceIOProcID *proc);

#endif
