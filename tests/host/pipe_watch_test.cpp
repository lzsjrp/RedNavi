// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2027 RedNavi contributors

// RedNavi/rn_pipe_watch.h: an underflow is reported once for each mode set, with the time it was first seen, and a card that is gone is not one.
#include "rn_pipe_watch.h"
#include <cstdio>

static int failures;
static void check(const char *what, bool ok) { if (!ok) { printf("FAIL %s\n", what); failures++; } }

int main() {
    rn_pipe_watch::Watch w;
    check("the values of a pipe without underflow (RX 7600 at 180 Hz)", !w.sample(0x00000000, 0x800f000a, 1000) && !w.underflow());
    check("the clear bit and the other bits of DCHUBP_CNTL are no underflow", !w.sample(0x00000300, 0x8fffffff, 1100) && !w.underflow());
    check("the current flag alone is not the sticky one", !w.sample(1u << 13, 0x000f000a, 1200) && !w.underflow());
    check("all ones is no device", !w.sample(0xffffffff, 0x000f000a, 1300) && !w.sample(0, 0xffffffff, 1300) && !w.underflow() && w.missing == 2 && w.samples == 3);
    check("the first OPTC underflow", w.sample(0x00000400, 0x000f000a, 1400) && w.underflow() && w.firstUs == 1400);
    check("reported once", !w.sample(0x00000400, 0x100f000a, 1500) && w.firstUs == 1400 && (w.hubpSeen & rn_pipe_watch::kHubpStatus));
    check("still known when the flag is gone", !w.sample(0, 0, 1600) && w.underflow() && w.optc == 0 && w.samples == 6);
    w.modeSet();
    check("a mode set starts again", !w.underflow() && w.modeSets == 1 && w.samples == 0 && w.firstUs == 0 && w.missing == 0);
    check("a HUBP underflow alone", w.sample(0, 0x200f000a, 1700) && w.firstUs == 1700);
    w.modeSet();
    check("the mode sets are counted", w.modeSets == 2 && !w.underflow());
    using namespace rn_pipe_watch;
    Events e;
    check("a look without the flag", !e.look(0x300, 0, 7, 1000, 1) && e.looks == 1 && !e.total);
    e.did(kMove, 2000);
    check("no device is no look", !e.look(0xffffffff, 0, 7, 2500, 1) && e.looks == 1);
    check("an underflow 1 ms after a cursor move", e.look(0x700, 0, 42, 3000, 9) && e.total == 1 && e.kept[0].ageUs[kMove] == 1000 && e.kept[0].gapUs == 2000 && e.kept[0].line == 42 && e.kept[0].unixUs == 9);
    check("what never happened is not near", e.kept[0].ageUs[kFlip] == kNever && e.nearEvents[kFlip] == 0 && e.nearEvents[kMove] == 1 && e.nearLooks[kMove] == 1);
    check("looks around a cursor write are not counted for comparison", !e.look(0, 1, 0, 3100, 9) && !e.look(0, 2, 0, 3200, 9) && e.looks == 2 && e.nearLooks[kMove] == 1);
    check("long after the move", e.look(0x400, 2, 0, 900000, 9) && e.nearEvents[kMove] == 1 && e.kept[1].where == 2);
    e.clocks(1124, 2004, 900100);
    check("the first clocks are no change", e.age(kClock, 900200) == kNever);
    e.clocks(1124, 2178, 901000);
    check("a change of FCLK", e.age(kClock, 901500) == 500 && e.look(0x400, 0, 0, 901500, 9) && e.kept[2].fclk == 2178 && e.nearEvents[kClock] == 1);
    for (uint32_t i = 0; i < 20; i++) e.look(0x400, 0, i, 1000000 + i, 9);
    check("the last ones are kept", e.total == 23 && e.kept[22 % Events::kKept].line == 19);
    check("an age past 32 bits", e.age(kMove, 1ull << 40) == kNever - 1);
    if (!failures) printf("pipe_watch_test: ok\n");
    return failures != 0;
}
