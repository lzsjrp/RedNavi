// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2027 Felipe Eliseu and RedNavi contributors

// What a texture over client memory costs the thread that draws, as QuartzCore makes them for the images of the window server's clients (newTiledTextureWithBytesNoCopy:): making it, and
// using it again in a later command buffer. The memory can be written, or is mapped for reading only. It also checks the picture, before and after the client changes the memory.
//   clang -fobjc-arc -mmacosx-version-min=14.0 -framework Foundation -framework Metal rt_client_image_bench.m -o rt_client_image_bench
//   rt_client_image_bench [rounds [early]]      early: also images of one page whose memory the client takes away right after the commit, for the plug-in that copies them; a build that is not installed: with tools/rt_redirect.m
#import <Metal/Metal.h>
#include <mach/mach.h>
#include <mach/mach_time.h>

@protocol RNTiled
- (id<MTLTexture>)newTiledTextureWithBytesNoCopy:(void *)p length:(NSUInteger)n descriptor:(MTLTextureDescriptor *)x offset:(NSUInteger)o bytesPerRow:(NSUInteger)r;
@end

static double now(void) {
    static mach_timebase_info_data_t t;
    if (!t.denom) mach_timebase_info(&t);
    return mach_absolute_time() * 1e-3 * t.numer / t.denom;
}
static int order(const void *a, const void *b) { const double x = *(const double *)a, y = *(const double *)b; return x < y ? -1 : x > y; }
static double median(double *t, int n) { qsort(t, n, sizeof *t, order); return t[n / 2]; }
static void fill(uint32_t *p, size_t n, uint32_t seed) { for (size_t i = 0; i < n / 4; i++) p[i] = (uint32_t)(i * 2654435761u) ^ seed; }

int main(int argc, char **argv) { @autoreleasepool {
    const int n = argc > 1 ? MAX(1, MIN(atoi(argv[1]), 1000)) : 100;
    id<MTLDevice> d = MTLCreateSystemDefaultDevice();
    id<MTLCommandQueue> q = [d newCommandQueue];
    const int sides[] = {16, 32, 48, 64, 96, 128, 181, 256, 512, 1024};
    double *make = calloc(n, sizeof(double)), *again = calloc(n, sizeof(double));
    int wrong = 0;
    printf("%s, %d rounds, medians in us\n%-12s %-10s %8s %8s\n", d.name.UTF8String, n, "image", "memory", "make", "again");
    for (size_t k = 0; k < sizeof sides / sizeof *sides; k++) for (int ro = 0; ro < 2; ro++) {
        const int w = sides[k];
        const size_t row = (size_t)w * 4, page = getpagesize(), offset = 52, len = (offset + row * w + page - 1) & ~(page - 1);      // QuartzCore gives whole pages and the offset in them
        id<MTLBuffer> back = [d newBufferWithLength:row * w options:MTLResourceStorageModeShared];
        for (int i = 0; i < n; i++) @autoreleasepool {
            vm_address_t own = 0, seen = 0;
            vm_allocate(mach_task_self(), &own, len, VM_FLAGS_ANYWHERE);
            fill((uint32_t *)own, len, i);
            memory_object_size_t size = len;
            mach_port_t entry = 0;
            const vm_prot_t prot = ro ? VM_PROT_READ : VM_PROT_READ | VM_PROT_WRITE;
            mach_make_memory_entry_64(mach_task_self(), &size, own, prot, &entry, MACH_PORT_NULL);
            if (vm_map(mach_task_self(), &seen, len, 0, VM_FLAGS_ANYWHERE, entry, 0, FALSE, prot, prot, VM_INHERIT_NONE)) { printf("the memory cannot be mapped\n"); return 1; }
            MTLTextureDescriptor *x = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:w height:w mipmapped:NO];
            x.usage = MTLTextureUsageShaderRead; x.storageMode = MTLStorageModeShared;
            double t = now();
            id<MTLTexture> image = [(id<RNTiled>)d newTiledTextureWithBytesNoCopy:(void *)seen length:len descriptor:x offset:offset bytesPerRow:row];
            make[i] = now() - t;
            if (!image) { printf("no texture of %d\n", w); return 1; }
            for (int use = 0; use < 2; use++) {
                if (use) fill((uint32_t *)own, len, ~i);      // the client changes its image
                id<MTLCommandBuffer> c = [q commandBuffer];
                id<MTLBlitCommandEncoder> b = [c blitCommandEncoder];
                t = now();
                [b copyFromTexture:image sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(w, w, 1) toBuffer:back destinationOffset:0 destinationBytesPerRow:row destinationBytesPerImage:0];
                if (use) again[i] = now() - t;
                [b endEncoding]; [c commit]; [c waitUntilCompleted];
                if (c.status != MTLCommandBufferStatusCompleted || memcmp(back.contents, (const char *)own + offset, row * w)) { if (!wrong++) printf("image of %d, round %d, use %d: wrong picture\n", w, i, use); }
            }
            image = nil;
            vm_deallocate(mach_task_self(), seen, len); vm_deallocate(mach_task_self(), own, len); mach_port_deallocate(mach_task_self(), entry);
        }
        char name[16]; snprintf(name, sizeof name, "%dx%d", w, w);
        printf("%-12s %-10s %8.1f %8.1f\n", name, ro ? "read only" : "writable", median(make, n), median(again, n));
    }
    if (argc > 2 && !strcmp(argv[2], "early")) {
        const size_t len = getpagesize(), row = 64;
        int bad = 0;
        char kept[64 * 16];
        id<MTLBuffer> back = [d newBufferWithLength:sizeof kept options:MTLResourceStorageModeShared];
        for (int i = 0; i < n; i++) @autoreleasepool {
            vm_address_t own = 0;
            vm_allocate(mach_task_self(), &own, len, VM_FLAGS_ANYWHERE);
            fill((uint32_t *)own, len, ~i);
            memcpy(kept, (const char *)own + 52, sizeof kept);
            MTLTextureDescriptor *x = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:16 height:16 mipmapped:NO];
            x.usage = MTLTextureUsageShaderRead; x.storageMode = MTLStorageModeShared;
            id<MTLTexture> image = [(id<RNTiled>)d newTiledTextureWithBytesNoCopy:(void *)own length:len descriptor:x offset:52 bytesPerRow:row];
            id<MTLCommandBuffer> c = [q commandBuffer];
            id<MTLBlitCommandEncoder> b = [c blitCommandEncoder];
            [b copyFromTexture:image sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(16, 16, 1) toBuffer:back destinationOffset:0 destinationBytesPerRow:row destinationBytesPerImage:0];
            [b endEncoding]; [c commit];
            vm_deallocate(mach_task_self(), own, len);
            [c waitUntilCompleted];
            bad += !image || c.status != MTLCommandBufferStatusCompleted || memcmp(back.contents, kept, sizeof kept);
        }
        printf("memory taken away after the commit: %d of %d wrong\n", bad, n);
        wrong += bad;
    }
    printf("pictures: %d of %d wrong\n", wrong, n * 2 * 2 * (int)(sizeof sides / sizeof *sides));
    return wrong != 0;
} }
