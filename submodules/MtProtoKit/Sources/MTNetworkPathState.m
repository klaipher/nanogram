#import "MTNetworkPathState.h"

// A deadline counts as reached up to this much early: the dispatch timer and MTAbsoluteSystemTime share the
// clock, but rounding the delay to nanoseconds could wake the timer a hair before it.
static double const MTNetworkPathSettlerTolerance = 0.001;

MTNetworkPathState MTNetworkPathStateAssumedAtStart(void) {
    MTNetworkPathState state;
    state.available = true;
    state.interface = MTNetworkPathInterfaceUnknown;
    state.tunnel = false;
    return state;
}

bool MTNetworkPathStateMake(MTNetworkPathStatus status, bool usesWifi, bool usesCellular, bool usesWired, bool usesOther, MTNetworkPathState *state) {
    MTNetworkPathState result;
    switch (status) {
        case MTNetworkPathStatusSatisfied:
        case MTNetworkPathStatusSatisfiable:
            result.available = true;
            break;
        case MTNetworkPathStatusUnsatisfied:
            result.available = false;
            break;
        default:
            return false;
    }
    if (!result.available) {
        result.interface = MTNetworkPathInterfaceNone;
        result.tunnel = false;
    } else {
        if (usesCellular) {
            result.interface = MTNetworkPathInterfaceCellular;
        } else if (usesWifi) {
            result.interface = MTNetworkPathInterfaceWifi;
        } else if (usesWired) {
            result.interface = MTNetworkPathInterfaceWired;
        } else {
            result.interface = MTNetworkPathInterfaceOther;
        }
        // A VPN's tunnel is an interface of type other that forwards through the physical link.
        result.tunnel = usesOther && result.interface != MTNetworkPathInterfaceOther;
    }
    if (state != NULL) {
        *state = result;
    }
    return true;
}

bool MTNetworkPathStateEqual(MTNetworkPathState lhs, MTNetworkPathState rhs) {
    return lhs.available == rhs.available && lhs.interface == rhs.interface && lhs.tunnel == rhs.tunnel;
}

bool MTNetworkPathStateNeedsNotification(MTNetworkPathState told, MTNetworkPathState next) {
    if (told.interface == MTNetworkPathInterfaceUnknown) {
        return told.available != next.available;
    }
    return !MTNetworkPathStateEqual(told, next);
}

NSString *MTNetworkPathStateDescription(MTNetworkPathState state) {
    if (!state.available) {
        return @"-";
    }
    NSString *interface = @"unknown";
    switch (state.interface) {
        case MTNetworkPathInterfaceWifi:
            interface = @"wifi";
            break;
        case MTNetworkPathInterfaceCellular:
            interface = @"cellular";
            break;
        case MTNetworkPathInterfaceWired:
            interface = @"wired";
            break;
        case MTNetworkPathInterfaceOther:
            interface = @"other";
            break;
        default:
            break;
    }
    return [NSString stringWithFormat:@"+%@%@", interface, state.tunnel ? @"+vpn" : @""];
}

MTNetworkPathSettler MTNetworkPathSettlerMake(double settleInterval) {
    MTNetworkPathSettler settler;
    settler.settleInterval = settleInterval > 0.0 ? settleInterval : 0.0;
    settler.hasPublished = false;
    settler.published = MTNetworkPathStateAssumedAtStart();
    settler.publishedAt = 0.0;
    settler.latest = MTNetworkPathStateAssumedAtStart();
    settler.hasPending = false;
    settler.pendingDeadline = 0.0;
    return settler;
}

static void MTNetworkPathSettlerPublish(MTNetworkPathSettler *settler, MTNetworkPathState state, double now) {
    settler->hasPublished = true;
    settler->published = state;
    settler->publishedAt = now;
    settler->hasPending = false;
    settler->pendingDeadline = 0.0;
}

bool MTNetworkPathSettlerObserve(MTNetworkPathSettler *settler, MTNetworkPathState state, double now, double *deadline) {
    if (deadline != NULL) {
        *deadline = 0.0;
    }
    if (settler == NULL) {
        return false;
    }
    settler->latest = state;
    if (!settler->hasPublished) {
        MTNetworkPathSettlerPublish(settler, state, now);
        return true;
    }
    if (MTNetworkPathStateEqual(state, settler->published)) {
        // Back where the instances already are: whatever waited is void.
        settler->hasPending = false;
        settler->pendingDeadline = 0.0;
        return false;
    }
    if (state.available != settler->published.available) {
        MTNetworkPathSettlerPublish(settler, state, now);
        return true;
    }
    double due = settler->publishedAt + settler->settleInterval;
    if (now >= due || now < settler->publishedAt) {
        MTNetworkPathSettlerPublish(settler, state, now);
        return true;
    }
    if (!settler->hasPending) {
        settler->hasPending = true;
        settler->pendingDeadline = due;
        if (deadline != NULL) {
            *deadline = due;
        }
    }
    return false;
}

bool MTNetworkPathSettlerDeadlineReached(MTNetworkPathSettler *settler, double now, double *deadline) {
    if (deadline != NULL) {
        *deadline = 0.0;
    }
    if (settler == NULL || !settler->hasPending) {
        return false;
    }
    if (now + MTNetworkPathSettlerTolerance < settler->pendingDeadline) {
        if (deadline != NULL) {
            *deadline = settler->pendingDeadline;
        }
        return false;
    }
    settler->hasPending = false;
    settler->pendingDeadline = 0.0;
    if (MTNetworkPathStateEqual(settler->latest, settler->published)) {
        return false;
    }
    MTNetworkPathSettlerPublish(settler, settler->latest, now);
    return true;
}
