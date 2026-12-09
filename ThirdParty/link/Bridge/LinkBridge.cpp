#include "LinkBridge.h"
#include <ableton/Link.hpp>
#include <cmath>

struct OOLinkSession {
    explicit OOLinkSession(double bpm) : link(bpm) {}
    ableton::Link link;
};

namespace {
constexpr double quantum = 4.0;

std::chrono::microseconds hostTime(uint64_t nanoseconds) {
    return std::chrono::microseconds(nanoseconds / 1000 + (nanoseconds % 1000 >= 500));
}
}

OOLinkSession *OOLinkCreate(double bpm) {
    try {
        return new OOLinkSession(bpm);
    } catch (...) {
        return nullptr;
    }
}

void OOLinkDestroy(OOLinkSession *session) { delete session; }

bool OOLinkEnable(OOLinkSession *session, bool enabled) {
    try {
        session->link.enable(enabled);
        return true;
    } catch (...) {
        return false;
    }
}

bool OOLinkSetTempo(OOLinkSession *session, double bpm, uint64_t nanoseconds) {
    try {
        auto state = session->link.captureAppSessionState();
        state.setTempo(bpm, hostTime(nanoseconds));
        session->link.commitAppSessionState(state);
        return true;
    } catch (...) {
        return false;
    }
}

bool OOLinkRead(const OOLinkSession *session, uint64_t nanoseconds, OOLinkReading *reading) {
    try {
        const auto time = hostTime(nanoseconds);
        const auto state = session->link.captureAppSessionState();
        const auto beat = state.beatAtTime(time, quantum);
        const auto last = std::floor(beat);
        reading->peers = session->link.numPeers();
        reading->tempo = state.tempo();
        reading->beat = beat;
        reading->phase = state.phaseAtTime(time, quantum);
        reading->lastBeatMicros = state.timeAtBeat(last, quantum).count();
        reading->nextBeatMicros = state.timeAtBeat(last + 1, quantum).count();
        return true;
    } catch (...) {
        return false;
    }
}
