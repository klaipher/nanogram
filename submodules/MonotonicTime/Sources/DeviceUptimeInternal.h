#pragma once

#include <stdint.h>
#include <string.h>

static inline int32_t deviceUptimeSeconds(int64_t now, int64_t bootSeconds, int32_t *bootTime) {
    if (bootSeconds <= 0 || now < bootSeconds || now - bootSeconds > INT32_MAX) {
        return -1;
    }
    if (bootTime != NULL) {
        // lockState.json stores the boot identity as Int32. Preserve its low bits
        // for equality checks: saturating the Unix time would merge boots after 2038.
        const uint32_t identity = (uint32_t)bootSeconds;
        memcpy(bootTime, &identity, sizeof(identity));
    }
    return (int32_t)(now - bootSeconds);
}
