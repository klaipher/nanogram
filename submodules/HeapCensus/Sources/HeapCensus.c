#include <HeapCensus/HeapCensus.h>

#include <dlfcn.h>
#include <mach/mach.h>
#include <mach/mach_time.h>
#include <mach/vm_map.h>
#include <malloc/malloc.h>
#include <objc/runtime.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#if __has_feature(ptrauth_intrinsics)
#include <ptrauth.h>
#endif

// Exported by libobjc for debuggers and heap tools: the bits of an object's first word that hold its class.
extern const uintptr_t objc_debug_isa_class_mask __attribute__((weak_import));

enum {
    HCSmallLimit = 32768,
    HCSmallBins = HCSmallLimit / 16,
    HCBigBins = 64,
    HCKeyCapacity = 8192,
    HCSwiftDescriptionOffset = 64,
};

// A pointer further than this past an image's header is not in the image (dladdr can answer for wild values).
static const uintptr_t HCMaxImageOffset = (uintptr_t)1 << 32;

typedef enum {
    HCKindRaw = 0,
    HCKindClass = 1,
    HCKindImage = 2,
    HCKindGeneric = 3,
    HCKindHeapPointer = 4,
    HCKindUnreadable = 5,
    HCKindOther = 6,
} HCKind;

typedef struct {
    uint64_t blocks;
    uint64_t bytes;
    uint64_t *small_counts;
    uint64_t *big_counts;
    uint64_t *big_bytes;
    vm_range_t *samples;
    uint32_t sample_capacity;
    uint32_t sample_count;
    uint64_t random_state;
} HCWalk;

typedef struct {
    uint8_t used;
    uint8_t kind;
    uintptr_t value;
    uintptr_t extra;
    uint64_t samples;
    uint64_t bytes;
} HCKey;

typedef struct {
    char *text;
    size_t length;
    size_t capacity;
} HCText;

static uint64_t hc_next_random(uint64_t *state) {
    uint64_t x = *state;
    x ^= x << 13;
    x ^= x >> 7;
    x ^= x << 17;
    *state = x;
    return x;
}

static kern_return_t hc_reader(task_t task, vm_address_t address, vm_size_t size, void **local_memory) {
    (void)task;
    (void)size;
    *local_memory = (void *)address;
    return KERN_SUCCESS;
}

// Runs with the zone's lock held: no allocation, no Objective-C, no logging.
static void hc_recorder(task_t task, void *context, unsigned type, vm_range_t *ranges, unsigned count) {
    (void)task;
    (void)type;
    HCWalk *walk = (HCWalk *)context;
    for (unsigned i = 0; i < count; i++) {
        vm_size_t size = ranges[i].size;
        walk->blocks += 1;
        walk->bytes += size;
        if (size < HCSmallLimit) {
            walk->small_counts[size / 16] += 1;
        } else {
            unsigned bin = 63 - (unsigned)__builtin_clzll((unsigned long long)size);
            walk->big_counts[bin] += 1;
            walk->big_bytes[bin] += size;
        }
        if (walk->sample_count < walk->sample_capacity) {
            walk->samples[walk->sample_count] = ranges[i];
            walk->sample_count += 1;
        } else {
            uint64_t slot = hc_next_random(&walk->random_state) % walk->blocks;
            if (slot < walk->sample_capacity) {
                walk->samples[slot] = ranges[i];
            }
        }
    }
}

static uintptr_t hc_canonical(uintptr_t value) {
#if __has_feature(ptrauth_intrinsics)
    value = (uintptr_t)ptrauth_strip((void *)value, ptrauth_key_asda);
#endif
#if defined(__arm64__) || defined(__aarch64__)
    value &= (uintptr_t)0x00ffffffffffffffULL;
#endif
    return value;
}

static uintptr_t hc_isa_mask(void) {
    if (&objc_debug_isa_class_mask != NULL && objc_debug_isa_class_mask != 0) {
        return objc_debug_isa_class_mask;
    }
    return ~(uintptr_t)7;
}

static int hc_compare_pointers(const void *lhs, const void *rhs) {
    uintptr_t a = *(const uintptr_t *)lhs;
    uintptr_t b = *(const uintptr_t *)rhs;
    return a < b ? -1 : (a > b ? 1 : 0);
}

static int hc_contains(const uintptr_t *sorted, size_t count, uintptr_t value) {
    if (sorted == NULL || count == 0) {
        return 0;
    }
    return bsearch(&value, sorted, count, sizeof(uintptr_t), hc_compare_pointers) != NULL;
}

static int hc_read_word(uintptr_t address, uintptr_t *out) {
    uintptr_t word = 0;
    vm_size_t read = 0;
    kern_return_t result = vm_read_overwrite(mach_task_self(), (vm_address_t)address, sizeof(word), (vm_address_t)&word, &read);
    if (result != KERN_SUCCESS || read != sizeof(word)) {
        return 0;
    }
    *out = word;
    return 1;
}

static HCKey *hc_key_slot(HCKey *keys, uint8_t kind, uintptr_t value) {
    uint64_t hash = ((uint64_t)value * 0x9E3779B97F4A7C15ULL) ^ ((uint64_t)kind << 56);
    size_t index = (size_t)(hash >> 32) & (HCKeyCapacity - 1);
    for (size_t probe = 0; probe < HCKeyCapacity; probe++) {
        HCKey *key = &keys[(index + probe) & (HCKeyCapacity - 1)];
        if (!key->used) {
            key->used = 1;
            key->kind = kind;
            key->value = value;
            return key;
        }
        if (key->kind == kind && key->value == value) {
            return key;
        }
    }
    return NULL;
}

static void hc_classify(const vm_range_t *sample, const uintptr_t *classes, size_t class_count, uintptr_t isa_mask, uint8_t *kind, uintptr_t *value, uintptr_t *extra) {
    *extra = 0;
    uintptr_t first = 0;
    if (!hc_read_word((uintptr_t)sample->address, &first)) {
        *kind = HCKindUnreadable;
        *value = 0;
        return;
    }
    uintptr_t candidate = hc_canonical(first & isa_mask);
    if (hc_contains(classes, class_count, candidate)) {
        *kind = HCKindClass;
        *value = candidate;
        return;
    }
    uintptr_t pointer = hc_canonical(first);
    if (pointer == 0) {
        *kind = HCKindRaw;
        *value = (uintptr_t)sample->size;
        return;
    }
    // Swift class metadata made at run time (a generic class: on the heap, or in libswiftCore's first allocation pool):
    // its superclass is a registered class and its description points into the image that declares the type.
    uintptr_t super_word = 0;
    uintptr_t description = 0;
    Dl_info info;
    if (hc_read_word(pointer + sizeof(uintptr_t), &super_word) && hc_contains(classes, class_count, hc_canonical(super_word)) && hc_read_word(pointer + HCSwiftDescriptionOffset, &description)) {
        uintptr_t descriptor = hc_canonical(description);
        if (descriptor != 0 && dladdr((const void *)descriptor, &info) != 0 && info.dli_fbase != NULL && descriptor >= (uintptr_t)info.dli_fbase && descriptor - (uintptr_t)info.dli_fbase < HCMaxImageOffset) {
            *kind = HCKindGeneric;
            *value = descriptor;
            *extra = hc_canonical(super_word);
            return;
        }
    }
    if (dladdr((const void *)pointer, &info) != 0 && info.dli_fbase != NULL && pointer >= (uintptr_t)info.dli_fbase && pointer - (uintptr_t)info.dli_fbase < HCMaxImageOffset) {
        *kind = HCKindImage;
        *value = pointer;
        return;
    }
    if (malloc_zone_from_ptr((const void *)pointer) != NULL) {
        *kind = HCKindHeapPointer;
        *value = (uintptr_t)malloc_size((const void *)pointer);
        return;
    }
    *kind = HCKindRaw;
    *value = (uintptr_t)sample->size;
}

static int hc_append(HCText *text, const char *format, ...) {
    if (text->text == NULL) {
        return 0;
    }
    for (int attempt = 0; attempt < 2; attempt++) {
        va_list arguments;
        va_start(arguments, format);
        int written = vsnprintf(text->text + text->length, text->capacity - text->length, format, arguments);
        va_end(arguments);
        if (written < 0) {
            return 0;
        }
        if ((size_t)written < text->capacity - text->length) {
            text->length += (size_t)written;
            return 1;
        }
        size_t capacity = text->capacity * 2 + (size_t)written;
        char *grown = realloc(text->text, capacity);
        if (grown == NULL) {
            return 0;
        }
        text->text = grown;
        text->capacity = capacity;
    }
    return 0;
}

static void hc_append_bytes(HCText *text, double bytes) {
    if (bytes >= 1024.0 * 1024.0 * 1024.0) {
        hc_append(text, "%.2f GB", bytes / (1024.0 * 1024.0 * 1024.0));
    } else if (bytes >= 1024.0 * 1024.0) {
        hc_append(text, "%.1f MB", bytes / (1024.0 * 1024.0));
    } else {
        hc_append(text, "%.0f KB", bytes / 1024.0);
    }
}

static void hc_append_count(HCText *text, double count) {
    if (count >= 1000000.0) {
        hc_append(text, "%.2fM", count / 1000000.0);
    } else if (count >= 1000.0) {
        hc_append(text, "%.0fk", count / 1000.0);
    } else {
        hc_append(text, "%.0f", count);
    }
}

static const char *hc_basename(const char *path) {
    if (path == NULL) {
        return "?";
    }
    const char *slash = strrchr(path, '/');
    return slash != NULL ? slash + 1 : path;
}

static void hc_append_image_location(HCText *text, uintptr_t pointer) {
    Dl_info info;
    if (dladdr((const void *)pointer, &info) == 0 || info.dli_fbase == NULL || pointer < (uintptr_t)info.dli_fbase) {
        hc_append(text, "0x%lx", (unsigned long)pointer);
        return;
    }
    hc_append(text, "%s+0x%lx", hc_basename(info.dli_fname), (unsigned long)(pointer - (uintptr_t)info.dli_fbase));
    if (info.dli_sname != NULL && info.dli_saddr != NULL) {
        hc_append(text, " %.48s+%lu", info.dli_sname, (unsigned long)(pointer - (uintptr_t)info.dli_saddr));
    }
}

static void hc_append_key_name(HCText *text, const HCKey *key) {
    switch (key->kind) {
    case HCKindClass:
        hc_append(text, "%.96s", class_getName((Class)key->value));
        break;
    case HCKindImage:
        hc_append(text, "img ");
        hc_append_image_location(text, key->value);
        break;
    case HCKindGeneric:
        hc_append(text, "generic ");
        hc_append_image_location(text, key->value);
        hc_append(text, " (super %.64s)", class_getName((Class)key->extra));
        break;
    case HCKindHeapPointer:
        hc_append(text, "->heap %lu B", (unsigned long)key->value);
        break;
    case HCKindUnreadable:
        hc_append(text, "unreadable");
        break;
    case HCKindOther:
        hc_append(text, "other");
        break;
    default:
        hc_append(text, "raw %lu B", (unsigned long)key->value);
        break;
    }
}

static int hc_compare_keys_by_bytes(const void *lhs, const void *rhs) {
    const HCKey *a = (const HCKey *)lhs;
    const HCKey *b = (const HCKey *)rhs;
    if (a->bytes != b->bytes) {
        return a->bytes > b->bytes ? -1 : 1;
    }
    return a->samples > b->samples ? -1 : (a->samples < b->samples ? 1 : 0);
}

typedef struct {
    uint64_t size;
    uint64_t count;
    uint64_t bytes;
    int big;
} HCSizeRow;

static int hc_compare_size_rows(const void *lhs, const void *rhs) {
    const HCSizeRow *a = (const HCSizeRow *)lhs;
    const HCSizeRow *b = (const HCSizeRow *)rhs;
    return a->bytes > b->bytes ? -1 : (a->bytes < b->bytes ? 1 : 0);
}

static double hc_milliseconds(uint64_t start, uint64_t end) {
    mach_timebase_info_data_t timebase;
    if (mach_timebase_info(&timebase) != KERN_SUCCESS || timebase.denom == 0) {
        return 0.0;
    }
    return (double)(end - start) * (double)timebase.numer / (double)timebase.denom / 1000000.0;
}

char *heap_census_line(uint32_t sample_capacity, uint32_t max_types, uint32_t max_sizes) {
    if (sample_capacity == 0) {
        sample_capacity = 1;
    }
    HCWalk walk;
    memset(&walk, 0, sizeof(walk));
    walk.small_counts = calloc(HCSmallBins, sizeof(uint64_t));
    walk.big_counts = calloc(HCBigBins, sizeof(uint64_t));
    walk.big_bytes = calloc(HCBigBins, sizeof(uint64_t));
    walk.samples = calloc(sample_capacity, sizeof(vm_range_t));
    walk.sample_capacity = sample_capacity;
    walk.random_state = mach_absolute_time() | 1;

    unsigned int class_count = 0;
    Class *class_list = max_types > 0 ? objc_copyClassList(&class_count) : NULL;
    uintptr_t *classes = class_count > 0 ? calloc(class_count, sizeof(uintptr_t)) : NULL;
    if (classes != NULL && class_list != NULL) {
        for (unsigned int i = 0; i < class_count; i++) {
            classes[i] = (uintptr_t)class_list[i];
        }
        qsort(classes, class_count, sizeof(uintptr_t), hc_compare_pointers);
    }
    free(class_list);

    HCKey *keys = calloc(HCKeyCapacity, sizeof(HCKey));
    vm_address_t *zones = NULL;
    unsigned int zone_count = 0;
    char *result = NULL;
    if (walk.small_counts == NULL || walk.big_counts == NULL || walk.big_bytes == NULL || walk.samples == NULL || keys == NULL || malloc_get_all_zones(mach_task_self(), hc_reader, &zones, &zone_count) != KERN_SUCCESS || zones == NULL) {
        goto done;
    }

    {
        uint64_t walk_start = mach_absolute_time();
        unsigned int walked_zones = 0;
        for (unsigned int i = 0; i < zone_count; i++) {
            malloc_zone_t *zone = (malloc_zone_t *)zones[i];
            if (zone == NULL || zone->introspect == NULL) {
                continue;
            }
            malloc_introspection_t *introspection = zone->introspect;
            if (introspection->enumerator == NULL || introspection->force_lock == NULL || introspection->force_unlock == NULL) {
                continue;
            }
            introspection->force_lock(zone);
            introspection->enumerator(mach_task_self(), &walk, MALLOC_PTR_IN_USE_RANGE_TYPE, (vm_address_t)zone, hc_reader, hc_recorder);
            introspection->force_unlock(zone);
            walked_zones += 1;
        }
        uint64_t walk_end = mach_absolute_time();

        uintptr_t isa_mask = hc_isa_mask();
        uint64_t sampled = 0;
        HCKey *other = hc_key_slot(keys, HCKindOther, 0);
        for (uint32_t i = 0; max_types > 0 && i < walk.sample_count; i++) {
            uint8_t kind = HCKindRaw;
            uintptr_t value = 0;
            uintptr_t extra = 0;
            hc_classify(&walk.samples[i], classes, classes != NULL ? class_count : 0, isa_mask, &kind, &value, &extra);
            HCKey *key = hc_key_slot(keys, kind, value);
            if (key == NULL) {
                key = other;
            }
            if (key != NULL) {
                key->extra = extra;
                key->samples += 1;
                key->bytes += walk.samples[i].size;
            }
            sampled += 1;
        }
        uint64_t sample_end = mach_absolute_time();

        HCText text = { malloc(4096), 0, 4096 };
        if (text.text == NULL) {
            goto done;
        }
        text.text[0] = 0;
        hc_append(&text, "Heap census: ");
        hc_append_count(&text, (double)walk.blocks);
        hc_append(&text, " blocks, ");
        hc_append_bytes(&text, (double)walk.bytes);
        hc_append(&text, " in %u zones (walk %.0f ms, %llu sampled in %.0f ms)", walked_zones, hc_milliseconds(walk_start, walk_end), (unsigned long long)sampled, hc_milliseconds(walk_end, sample_end));

        HCSizeRow *rows = calloc(HCSmallBins + HCBigBins, sizeof(HCSizeRow));
        if (rows != NULL) {
            size_t row_count = 0;
            for (size_t bin = 0; bin < HCSmallBins; bin++) {
                if (walk.small_counts[bin] != 0) {
                    rows[row_count++] = (HCSizeRow){ bin * 16, walk.small_counts[bin], walk.small_counts[bin] * bin * 16, 0 };
                }
            }
            for (size_t bin = 0; bin < HCBigBins; bin++) {
                if (walk.big_counts[bin] != 0) {
                    rows[row_count++] = (HCSizeRow){ (uint64_t)1 << bin, walk.big_counts[bin], walk.big_bytes[bin], 1 };
                }
            }
            qsort(rows, row_count, sizeof(HCSizeRow), hc_compare_size_rows);
            hc_append(&text, "; sizes:");
            for (size_t i = 0; i < row_count && i < max_sizes; i++) {
                hc_append(&text, i == 0 ? " " : ", ");
                hc_append(&text, rows[i].big ? "%llu+ B " : "%llu B ", (unsigned long long)rows[i].size);
                hc_append_count(&text, (double)rows[i].count);
                hc_append(&text, " ");
                hc_append_bytes(&text, (double)rows[i].bytes);
            }
            free(rows);
        }

        size_t key_count = 0;
        for (size_t i = 0; i < HCKeyCapacity; i++) {
            if (keys[i].used) {
                keys[key_count++] = keys[i];
            }
        }
        qsort(keys, key_count, sizeof(HCKey), hc_compare_keys_by_bytes);
        if (max_types > 0) {
            hc_append(&text, "; types (scaled from the sample):");
        }
        double scale = sampled > 0 ? (double)walk.blocks / (double)sampled : 0.0;
        for (size_t i = 0; i < key_count && i < max_types; i++) {
            hc_append(&text, i == 0 ? " " : ", ");
            hc_append_key_name(&text, &keys[i]);
            hc_append(&text, " ");
            hc_append_count(&text, (double)keys[i].samples * scale);
            hc_append(&text, " ");
            hc_append_bytes(&text, (double)keys[i].bytes * scale);
        }
        result = text.text;
    }

done:
    free(walk.small_counts);
    free(walk.big_counts);
    free(walk.big_bytes);
    free(walk.samples);
    free(classes);
    free(keys);
    return result;
}
