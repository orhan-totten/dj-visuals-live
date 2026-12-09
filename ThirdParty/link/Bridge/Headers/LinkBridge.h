#ifndef OOLinkBridge_h
#define OOLinkBridge_h

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct OOLinkSession OOLinkSession;

typedef struct {
    size_t peers;
    double tempo;
    double beat;
    double phase;
    int64_t lastBeatMicros;
    int64_t nextBeatMicros;
} OOLinkReading;

OOLinkSession *OOLinkCreate(double bpm);
void OOLinkDestroy(OOLinkSession *session);
bool OOLinkEnable(OOLinkSession *session, bool enabled);
bool OOLinkSetTempo(OOLinkSession *session, double bpm, uint64_t nanoseconds);
bool OOLinkRead(const OOLinkSession *session, uint64_t nanoseconds, OOLinkReading *reading);

#ifdef __cplusplus
}
#endif

#endif
