// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2027 Felipe Eliseu and RedNavi contributors

// How often the plug-in asks the kext about the display for a frame of the desktop, and whether the right pictures arrive there. Without the window server and without the display: the three
// display calls of the Vulkan driver are replaced, in this process only, by a display in memory with the kext's rules (a surface is leased only when its head is known). Each frame is drawn as
// CoreDisplay does: into surfaces that are never shown, then what changed of it into one of the three that are.
//   clang -fobjc-arc -mmacosx-version-min=14.0 -dynamiclib -DFAKE rt_display_questions_test.m -framework Foundation -o rt_fake_display.dylib
//   clang -fobjc-arc -mmacosx-version-min=14.0 rt_display_questions_test.m -framework Foundation -framework Metal -framework IOSurface -o rt_display_questions_test
//   DYLD_INSERT_LIBRARIES=rt_fake_display.dylib rt_display_questions_test [frames]      a build that is not installed: with rt_redirect.dylib in the same list
#include <dlfcn.h>
#include <pthread.h>
#include <stdint.h>
#include <string.h>
#include "../RedNavi/rn_uapi.h"
enum { W = 640, H = 360, PITCH = 2560, LENGTH = (PITCH * H + 4095) & ~4095, KNOWN = 16 };
typedef struct { uint32_t known[KNOWN], nknown, staged, leased[3]; int front; unsigned info, name, head, lease, commit, done; uint8_t *slot[3]; } Fake;

#ifdef FAKE
#include <stdlib.h>
__attribute__((visibility("default"))) Fake rn_fake;
static pthread_mutex_t m = PTHREAD_MUTEX_INITIALIZER;
static int info(uint32_t *w, uint32_t *h, uint32_t *pitch, uint32_t *surfaces) { rn_fake.info++; *w = W; *h = H; *pitch = PITCH; *surfaces = 3; return 0; }
static int map(uint32_t s, uint32_t *w, uint32_t *h, uint32_t *pitch, void **cpu, size_t *len) {
    if (s >= 3) return -19;
    if (!rn_fake.slot[s]) { rn_fake.slot[s] = valloc(LENGTH); memset(rn_fake.slot[s], 0, LENGTH); }
    *w = W; *h = H; *pitch = PITCH; *cpu = rn_fake.slot[s]; *len = LENGTH; return 0;
}
static int present(uint32_t s, int wait) {
    pthread_mutex_lock(&m);
    Fake *f = &rn_fake; int r = -22;
    if ((s & 0xFFFF0000u) == RN_PRESENT_ID_LO) { f->name++; f->staged = (f->staged & 0xFFFF0000u) | (s & 0xFFFFu); r = 0; }
    else if ((s & 0xFFFF0000u) == RN_PRESENT_ID_HI) { f->name++; f->staged = (f->staged & 0xFFFFu) | s << 16; r = 0; }
    else if (s == RN_PRESENT_QUERY_HEAD) { f->head++; for (uint32_t i = 0; i < f->nknown; i++) if (f->known[i] == f->staged) r = 0; }
    else if (s == RN_PRESENT_LEASE) { f->lease++; r = (f->front + 1) % 3; f->leased[r] = f->staged; }
    else if ((s & ~0xFu) == RN_PRESENT_COMMIT && (s & 0xF) < 3 && f->leased[s & 0xF] == f->staged) { f->commit++; f->front = s & 0xF; r = 0; }
    else if (s == RN_PRESENT_FRAME_DONE) { f->done++; r = 0; }
    pthread_mutex_unlock(&m);
    return r;
}
static void *find(void *h, const char *n) {
    return n && !strcmp(n, "rn_bridge_scanout") ? (void *)map : n && !strcmp(n, "rn_bridge_scanout_info") ? (void *)info : n && !strcmp(n, "rn_bridge_present") ? (void *)present : dlsym(h, n);
}
__attribute__((used, section("__DATA,__interpose"))) static struct { const void *a, *b; } interpose = {find, dlsym};
#else
#import <IOSurface/IOSurface.h>
#import <Metal/Metal.h>
static id<MTLDevice> d;
static id<MTLCommandQueue> q;
static id<MTLTexture> scanout(IOSurfaceRef *io) {
    *io = IOSurfaceCreate((__bridge CFDictionaryRef)@{(id)kIOSurfaceWidth: @(W), (id)kIOSurfaceHeight: @(H), (id)kIOSurfaceBytesPerElement: @4, (id)kIOSurfacePixelFormat: @((uint32_t)'BGRA')});
    IOSurfaceSetValue(*io, CFSTR("IOSurfaceName"), CFSTR("CoreDisplay Scanout"));
    MTLTextureDescriptor *x = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:W height:H mipmapped:NO];
    x.usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget;
    return [d newTextureWithDescriptor:x iosurface:*io plane:0];
}
int main(int argc, char **argv) { @autoreleasepool {
    const int frames = argc > 1 ? MAX(20, MIN(atoi(argv[1]), 20000)) : 600;
    Fake *f = dlsym(RTLD_DEFAULT, "rn_fake");
    int (*present)(uint32_t, int) = dlsym(RTLD_DEFAULT, "rn_bridge_present");
    if (!f || !present || present(RN_PRESENT_FRAME_DONE, 0) || f->done != 1) { printf("the display in memory is not there: stopped\n"); return 2; }
    setprogname("WindowServer");      // the plug-in takes display leases for it alone
    d = MTLCreateSystemDefaultDevice(); q = [d newCommandQueue];
    IOSurfaceRef io[5];
    id<MTLTexture> t[5];      // 0 to 2 are shown in turn, 3 and 4 never
    for (int i = 0; i < 5; i++) if (!(t[i] = scanout(&io[i]))) { printf("no texture\n"); return 2; }
    id<MTLBuffer> color = [d newBufferWithLength:W * H * 4 options:MTLResourceStorageModeShared];
    uint32_t *want = calloc(W * H, 4);
    const int late = 10;      // the kext meets the third surface only then: it has been drawn in before, without being shown
    for (int i = 0; i < 2; i++) f->known[f->nknown++] = IOSurfaceGetID(io[i]);
    int wrong = 0, missed = 0;
    *f = (Fake){.known = {f->known[0], f->known[1]}, .nknown = 2, .slot = {f->slot[0], f->slot[1], f->slot[2]}};
    for (int n = 0; n < frames; n++) @autoreleasepool {
        if (n == late) f->known[f->nknown++] = IOSurfaceGetID(io[2]);
        const int to = n % 3;
        const BOOL known = to < 2 || n >= late;
        const int y = n == 0 ? 0 : n * 37 % (H - 40), h = n == 0 ? H : 40;      // the whole picture first, then a stripe each time
        uint32_t *c = color.contents;
        for (int i = 0; i < W * h; i++) c[i] = 0xff000000u | (uint32_t)(n * 2654435761u + i * 31u) >> 8;
        for (int k = 0; k < h; k++) memcpy(want + (y + k) * W, c + k * W, W * 4);
        const unsigned shown = f->commit;
        id<MTLCommandBuffer> b = [q commandBuffer];
        id<MTLBlitCommandEncoder> e = [b blitCommandEncoder];
        for (int k = 3; k < 5; k++) [e copyFromBuffer:color sourceOffset:0 sourceBytesPerRow:W * 4 sourceBytesPerImage:0 sourceSize:MTLSizeMake(W, h, 1) toTexture:t[k] destinationSlice:0 destinationLevel:0 destinationOrigin:MTLOriginMake(0, y, 0)];
        [e endEncoding]; [b commit];
        b = [q commandBuffer]; e = [b blitCommandEncoder];
        // A surface of the ring holds the picture of its last turn: bring over the stripes drawn since. The first turn of one that is known starts from the newest picture by itself.
        const int first = n < 3 ? n : n - 2;
        for (int k = first; k <= n; k++) { const int yy = k == 0 ? 0 : k * 37 % (H - 40), hh = k == 0 ? H : 40; [e copyFromTexture:t[3] sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, yy, 0) sourceSize:MTLSizeMake(W, hh, 1) toTexture:t[to] destinationSlice:0 destinationLevel:0 destinationOrigin:MTLOriginMake(0, yy, 0)]; }
        if (n == 2) [e copyFromTexture:t[3] toTexture:t[to]];      // not known yet, so nothing is brought over for it
        [e endEncoding]; [b commit]; [b waitUntilCompleted];
        for (int k = 0; k < 400 && known && f->commit == shown; k++) usleep(500);
        if ((f->commit != shown) != known) { if (!missed++) printf("frame %d: %s\n", n, known ? "not shown" : "shown, but its head is not known"); continue; }
        if (!known) continue;
        for (int k = 0; k < H; k++) if (memcmp(f->slot[f->front] + k * PITCH, want + k * W, W * 4)) { if (!wrong++) printf("frame %d, row %d: wrong picture\n", n, k); break; }
    }
    const double per = frames;
    printf("%s, %d frames, calls a frame: geometry %.2f, name a surface %.2f, ask its head %.2f, lease %.2f, show %.2f, done %.2f: %.2f in all\n", d.name.UTF8String, frames, f->info / per, f->name / per, f->head / per,
           f->lease / per, f->commit / per, f->done / per, (f->info + f->name + f->head + f->lease + f->commit + f->done) / per);
    printf("%d wrong pictures, %d frames shown or left out by mistake\n", wrong, missed);
    return wrong || missed;
} }
#endif
