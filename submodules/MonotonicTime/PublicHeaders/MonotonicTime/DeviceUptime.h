#import <Foundation/Foundation.h>

// On success, writes an opaque boot identity for equality checks and returns
// elapsed seconds including sleep. On failure returns -1 without changing bootTime.
int32_t getDeviceUptimeSeconds(int32_t *bootTime);
