#include "../Sources/DeviceUptimeInternal.h"
#include <stdio.h>

#define CHECK(condition) do { if (!(condition)) { fprintf(stderr, "Failed: %s\n", #condition); return 1; } } while (0)

int main(void) {
    int32_t boot = 0;
    const int64_t boundary = INT64_C(2147483648);
    CHECK(deviceUptimeSeconds(boundary + 12, boundary - 1, &boot) == 13);
    CHECK(boot == INT32_MAX);
    CHECK(deviceUptimeSeconds(boundary + 12, boundary, &boot) == 12);
    CHECK(boot == INT32_MIN);
    CHECK(deviceUptimeSeconds(boundary + 12, boundary + 1, &boot) == 11);
    CHECK(boot == INT32_MIN + 1);
    CHECK(deviceUptimeSeconds(7, 7, NULL) == 0);
    CHECK(deviceUptimeSeconds(7 + boundary - 1, 7, &boot) == INT32_MAX);
    CHECK(boot == 7);
    CHECK(deviceUptimeSeconds(9 + boundary, 9, &boot) == -1);
    CHECK(deviceUptimeSeconds(0, 8, &boot) == -1);
    CHECK(deviceUptimeSeconds(10, 0, &boot) == -1);
    CHECK(deviceUptimeSeconds(INT64_MAX, INT64_MIN, &boot) == -1);
    CHECK(deviceUptimeSeconds(-1, 100, &boot) == -1);
    CHECK(boot == 7);
    return 0;
}
