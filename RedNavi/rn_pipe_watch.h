// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2027 RedNavi contributors

#pragma once
#include <stdint.h>

// What rednavi_pipe_watch=1 has seen of the underflow flags of pipe 0 since the last mode set (RX 7600, DCN 3.2.1). The kext only reads the registers and a mode set is the only
// thing that clears the flags, so there is at most one new underflow to report for each mode set: when it was first seen counts, not how often it happened.
// The host test is tests/host/pipe_watch_test.cpp.
namespace rn_pipe_watch {

constexpr uint32_t kOptcOccurred = 1u << 10;        // OPTC_INPUT_GLOBAL_CONTROL: OPTC_UNDERFLOW_OCCURRED_STATUS, stays set
constexpr uint32_t kHubpStatus = 7u << 28;          // DCHUBP_CNTL: HUBP_UNDERFLOW_STATUS
constexpr uint32_t kHubpClear = 1u << 31;           // the mode set leaves it at 1 (0x800f000a read back): a HUBP status of 0 then proves nothing, only the OPTC flag does

struct Watch {
    uint32_t modeSets {0};                          // since the start; 0: the firmware's mode
    uint32_t samples {0}, missing {0};              // missing: all ones, no device
    uint32_t optc {0}, hubp {0};                    // the last values
    uint32_t optcSeen {0}, hubpSeen {0};            // every bit that was set in one of them
    uint64_t firstUs {0};                           // the time of the first sample with an underflow

    bool underflow() const { return (optcSeen & kOptcOccurred) || (hubpSeen & kHubpStatus); }
    // True when this sample is the first one with an underflow.
    bool sample(uint32_t optcNow, uint32_t hubpNow, uint64_t nowUs) {
        if (optcNow == 0xffffffffu || hubpNow == 0xffffffffu) { missing++; return false; }
        const bool had = underflow();
        samples++;
        optc = optcNow;
        hubp = hubpNow;
        optcSeen |= optcNow;
        hubpSeen |= hubpNow;
        if (had || !underflow()) return false;
        firstUs = nowUs;
        return true;
    }
    void modeSet() { const uint32_t n = modeSets + 1; *this = Watch(); modeSets = n; }
};

// rednavi_pipe_watch=2: every underflow, and what the driver had done shortly before it. The flag is cleared after each one, as a mode set does. An event that often comes soon before
// an underflow proves nothing by itself, as the events are frequent: so the same ages are counted at every look at the flag, with or without an underflow, for comparison.
enum What : uint32_t { kMove = 0, kCursorOn, kCursorImage, kFlip, kClock, kWhats };      // cursor position written, cursor switched on or off, its image changed, a new frame, FCLK or UCLK changed
constexpr uint32_t kNever = 0xffffffffu;
constexpr uint32_t kNearUs[kWhats] = {12000, 12000, 12000, 12000, 250000};              // "soon": about two frames at 180 Hz; the clocks are only known every 200 ms

struct Event {
    uint64_t unixUs {0};
    uint32_t gapUs {0};                             // since the look before this one: the underflow lies in it
    uint32_t line {0}, where {0};                   // the scan line when it was seen; where: 0 the timer, 1 before a cursor write, 2 after it
    uint32_t ageUs[kWhats] {};
    uint32_t uclk {0}, fclk {0};
};

struct Events {
    static constexpr uint32_t kKept = 16;
    Event kept[kKept] {};                           // the last ones, at total % kKept
    uint32_t total {0};
    uint64_t looks {0}, nearLooks[kWhats] {};       // timer looks alone: they do not depend on what the driver does
    uint32_t nearEvents[kWhats] {};
    uint64_t lastLook {0}, at[kWhats] {};           // uptime in us; 0: never
    uint32_t uclk {0}, fclk {0};

    void did(What w, uint64_t now) { at[w] = now; }
    void clocks(uint32_t u, uint32_t f, uint64_t now) {
        if (uclk && (u != uclk || f != fclk)) at[kClock] = now;
        uclk = u; fclk = f;
    }
    uint32_t age(uint32_t w, uint64_t now) const { return !at[w] ? kNever : now - at[w] >= kNever ? kNever - 1 : static_cast<uint32_t>(now - at[w]); }
    // One look at the flag. True when it was set: the caller clears it then.
    bool look(uint32_t optc, uint32_t where, uint32_t line, uint64_t now, uint64_t unixUs) {
        if (optc == 0xffffffffu) return false;
        const uint64_t gap = lastLook ? now - lastLook : 0;
        lastLook = now;
        const bool hit = optc & kOptcOccurred;
        if (where == 0) looks++;
        Event e;
        for (uint32_t i = 0; i < kWhats; i++) {
            e.ageUs[i] = age(i, now);
            if (e.ageUs[i] > kNearUs[i]) continue;
            if (where == 0) nearLooks[i]++;
            if (hit) nearEvents[i]++;
        }
        if (!hit) return false;
        e.unixUs = unixUs; e.gapUs = gap >= kNever ? kNever - 1 : static_cast<uint32_t>(gap); e.line = line; e.where = where; e.uclk = uclk; e.fclk = fclk;
        kept[total++ % kKept] = e;
        return true;
    }
};

}
