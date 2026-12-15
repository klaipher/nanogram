#ifndef HEAP_CENSUS_H
#define HEAP_CENSUS_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// One pass over every in-use malloc block of this process, for the short log when the heap has grown (the foreground
/// growth of 0.3-0.7 MB/s in 1-2.5 KB blocks seen since November 2026, whose owner is not known).
///
/// What it reports: the number and bytes of all blocks, the block sizes that hold the most bytes, and the types of a
/// random sample of blocks, scaled to the whole heap. A sampled block's type is the Objective-C or Swift class its first
/// word points to, else the image and offset its first word points into (a C++ vtable, a Swift metadata record: the
/// offset is symbolicated with the build's dSYM), else the image and offset of the type descriptor of a Swift generic
/// class whose metadata is on the heap, else "raw" with its size.
///
/// How: each zone's lock is taken while its blocks are listed, and nothing is allocated until it is released. Block
/// contents are never dereferenced: the first words of the sampled blocks are copied by the kernel
/// (`vm_read_overwrite`). Under checked allocations (memory tagging) that copy-in still raises a soft-mode tag-check
/// report (EXC_GUARD, MTE sync fault), because the zone enumerator hands out untagged addresses. With `max_types` 0 the
/// census reads no block contents at all and reports only the counts and the size histogram; the app calls it that way.
///
/// Returns a NUL-terminated line the caller frees with `free`, or NULL when the zones cannot be listed. Call it off the
/// main thread and rarely: every thread that allocates waits while a zone is listed (about 20-60 ms for 2-3 M blocks on an uncompressed heap, up to 10-11 s when much of the heap is compressed, 2026-12-08). Never call it in the background window; see `HeapCensusBudget`.
char * _Nullable heap_census_line(uint32_t sample_capacity, uint32_t max_types, uint32_t max_sizes);

#ifdef __cplusplus
}
#endif

#endif
