/*
 * Declares the C-linkage bridge from OFX rendering to Metal. The caller passes
 * host-owned queue/buffers, fixed-layout RenderParams, and optional GainMap data;
 * the bridge compiles or reuses one fused pipeline and commits asynchronously.
 * Objective-C objects remain opaque and host synchronization owns completion.
 */

#ifndef METAL_KERNEL_H
#define METAL_KERNEL_H

#include <cstddef>
#include "RenderParams.h"

#ifdef __cplusplus
extern "C" {
#endif

void RunMetalKernel(
    void* cmdQueue,
    const void* srcBuffer,
    void* dstBuffer,
    const RenderParams* params,
    const float* gainMap,
    size_t gainMapCount
);

#ifdef __cplusplus
}
#endif

#endif
