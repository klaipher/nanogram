#import <MonotonicTime/DeviceUptime.h>
#import "DeviceUptimeInternal.h"

#include <sys/sysctl.h>
#include <time.h>

int32_t getDeviceUptimeSeconds(int32_t *bootTime) {
    struct timeval boottime = {0};
    int mib[2] = {CTL_KERN, KERN_BOOTTIME};
    size_t size = sizeof(boottime);
    if (sysctl(mib, 2, &boottime, &size, NULL, 0) != 0 || size != sizeof(boottime)) {
        return -1;
    }
    return deviceUptimeSeconds(time(NULL), boottime.tv_sec, bootTime);
}
