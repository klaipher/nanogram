#include <HeapCensus/HeapCensus.h>

#include <objc/runtime.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum {
    ObjectCount = 30000,
    RawCount = 20000,
    PointerCount = 10000,
};

static atomic_int keepChurning = 1;

void heap_census_test_marker(void) {
}

static void *churn(void *argument) {
    (void)argument;
    unsigned int round = 0;
    while (atomic_load(&keepChurning)) {
        void *block = malloc(64 + (round % 4096));
        free(block);
        round += 1;
    }
    return NULL;
}

static int fail(const char *message, const char *line) {
    fprintf(stderr, "FAIL: %s\nline: %s\n", message, line != NULL ? line : "(null)");
    return 1;
}

static unsigned long long scaledCount(const char *line, const char *name) {
    const char *found = strstr(line, name);
    if (found == NULL) {
        return 0;
    }
    found += strlen(name);
    while (*found == ' ') {
        found += 1;
    }
    double value = strtod(found, NULL);
    const char *unit = found;
    while ((*unit >= '0' && *unit <= '9') || *unit == '.') {
        unit += 1;
    }
    if (*unit == 'M') {
        value *= 1000000.0;
    } else if (*unit == 'k') {
        value *= 1000.0;
    }
    return (unsigned long long)value;
}

int main(void) {
    Class root = objc_getClass("NSObject");
    Class leakClass = objc_allocateClassPair(root, "HeapCensusTestLeak", 0);
    if (leakClass == NULL || !class_addIvar(leakClass, "padding", 1000, 3, "[1000c]")) {
        return fail("could not make the test class", NULL);
    }
    objc_registerClassPair(leakClass);

    void **objects = calloc(ObjectCount, sizeof(void *));
    void **raw = calloc(RawCount, sizeof(void *));
    void **pointers = calloc(PointerCount, sizeof(void *));
    for (int i = 0; i < ObjectCount; i++) {
        objects[i] = (void *)class_createInstance(leakClass, 0);
    }
    for (int i = 0; i < RawCount; i++) {
        raw[i] = calloc(1, 1312);
    }
    for (int i = 0; i < PointerCount; i++) {
        void **block = calloc(1, 2000);
        block[0] = (void *)&heap_census_test_marker;
        pointers[i] = block;
    }

    pthread_t threads[2];
    for (int i = 0; i < 2; i++) {
        pthread_create(&threads[i], NULL, churn, NULL);
    }
    char *line = heap_census_line(65536, 12, 6);
    atomic_store(&keepChurning, 0);
    for (int i = 0; i < 2; i++) {
        pthread_join(threads[i], NULL);
    }

    if (line == NULL) {
        return fail("no line", NULL);
    }
    printf("%s\n", line);
    if (strncmp(line, "Heap census: ", 13) != 0) {
        return fail("prefix", line);
    }
    unsigned long long objectsSeen = scaledCount(line, "HeapCensusTestLeak");
    if (objectsSeen < ObjectCount / 2 || objectsSeen > ObjectCount * 2) {
        return fail("the class instances are not named with about their count", line);
    }
    if (strstr(line, "img HeapCensusTests+0x") == NULL && strstr(line, "heap_census_test_marker") == NULL) {
        return fail("blocks whose first word points into the test binary are not attributed to it", line);
    }
    if (strstr(line, "raw ") == NULL) {
        return fail("raw blocks are missing", line);
    }
    if (strstr(line, "; sizes: ") == NULL || strstr(line, "; types (scaled from the sample): ") == NULL) {
        return fail("sections", line);
    }
    free(line);

    char *histogram = heap_census_line(1, 0, 6);
    if (histogram == NULL) {
        return fail("histogram-only census returned NULL", "");
    }
    if (strstr(histogram, "; sizes: ") == NULL || strstr(histogram, "types") != NULL || strstr(histogram, " 0 sampled in ") == NULL) {
        return fail("histogram-only census must report sizes and read no block contents", histogram);
    }
    free(histogram);

    for (int i = 0; i < ObjectCount; i++) {
        object_dispose((id)objects[i]);
    }
    for (int i = 0; i < RawCount; i++) {
        free(raw[i]);
    }
    for (int i = 0; i < PointerCount; i++) {
        free(pointers[i]);
    }
    free(objects);
    free(raw);
    free(pointers);
    printf("PASS\n");
    return 0;
}
