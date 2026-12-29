// SPDX-License-Identifier: GPL-2.0-only
#import "OmniWMDisplayScale.h"
#import "SkyLightVirtualDisplay.h"
#import <AppKit/AppKit.h>
#import <Carbon/Carbon.h>
#import <IOKit/IOKitLib.h>
#import <QuartzCore/QuartzCore.h>
#import <dlfcn.h>
#import <poll.h>
#import <signal.h>
#import <unistd.h>

static const uint32_t sourceVendor = 0x4f57;
static const uint32_t sourceProduct = 0x1501;
static const uint32_t sourceSerial = 0x20261230;

typedef struct {
    int scale;
    SLSize points;
} ScalePreset;

// Keep every preset at the panel's 32:9 aspect ratio.
static const ScalePreset presets[] = {
    {100, {7680, 2160}},
    {105, {7328, 2061}},
    {110, {6976, 1962}},
    {115, {6688, 1881}},
    {120, {6400, 1800}},
    {125, {6144, 1728}},
    {130, {5920, 1665}},
    {135, {5696, 1602}},
    {140, {5472, 1539}},
    {145, {5312, 1494}},
    {150, {5120, 1440}},
    {200, {3840, 1080}},
};
enum { presetCount = sizeof(presets) / sizeof(presets[0]) };

static int presetIndex(int scale) {
    for (int index = 0; index < presetCount; index++) {
        if (presets[index].scale == scale) return index;
    }
    return -1;
}

static SLSize backingSize(ScalePreset preset) {
    if (preset.scale == 100) return preset.points;
    return (SLSize){preset.points.width * 2, preset.points.height * 2};
}

OmniWMDesktopScaleSize OmniWMDesktopScalePoints(int scale) {
    int index = presetIndex(scale);
    if (index < 0) return (OmniWMDesktopScaleSize){0, 0};
    SLSize points = presets[index].points;
    return (OmniWMDesktopScaleSize){points.width, points.height};
}

static volatile sig_atomic_t stopRequested;
static void requestStop(int signalNumber) {
    (void)signalNumber;
    stopRequested = 1;
}

static const OSType emergencyHotKeySignature = 0x4F4D4453;

static OSStatus emergencyHotKeyPressed(EventHandlerCallRef next, EventRef event, void *context) {
    (void)next;
    (void)context;
    EventHotKeyID hotKey;
    if (GetEventParameter(event, kEventParamDirectObject, typeEventHotKeyID, NULL,
                          sizeof(hotKey), NULL, &hotKey) != noErr ||
        hotKey.signature != emergencyHotKeySignature || hotKey.id != 1) return eventNotHandledErr;
    if (!stopRequested) {
        stopRequested = 1;
        puts("emergency-stop");
    }
    return noErr;
}

static EventHotKeyRef registerEmergencyStop(EventHandlerRef *handler) {
    EventTargetRef target = GetApplicationEventTarget();
    EventTypeSpec pressed = {kEventClassKeyboard, kEventHotKeyPressed};
    if (InstallEventHandler(target, emergencyHotKeyPressed, 1, &pressed, NULL, handler) != noErr) return NULL;
    EventHotKeyID hotKey = {emergencyHotKeySignature, 1};
    EventHotKeyRef reference = NULL;
    if (RegisterEventHotKey(kVK_Escape, controlKey | optionKey | shiftKey, hotKey, target, 0, &reference) != noErr) {
        return NULL;
    }
    return reference;
}

static id framebufferProperty(io_service_t service, CFStringRef key) {
    return CFBridgingRelease(IORegistryEntryCreateCFProperty(service, key, kCFAllocatorDefault, 0));
}

static NSDictionary *odysseyTiming(void) {
    io_iterator_t iterator = IO_OBJECT_NULL;
    if (IOServiceGetMatchingServices(kIOMainPortDefault,
            IOServiceMatching("IOMobileFramebufferShim"), &iterator) != KERN_SUCCESS) return nil;
    NSDictionary *timing = nil;
    for (io_service_t service; (service = IOIteratorNext(iterator)) != IO_OBJECT_NULL;) {
        NSDictionary *attributes = framebufferProperty(service, CFSTR("DisplayAttributes"));
        BOOL matches = [attributes[@"ProductAttributes"][@"ProductName"] isEqual:@"Odyssey G95NC"];
        NSNumber *mode = matches ? framebufferProperty(service, CFSTR("DPTimingModeId")) : nil;
        NSNumber *width = matches ? framebufferProperty(service, CFSTR("DisplayWidth")) : nil;
        NSNumber *height = matches ? framebufferProperty(service, CFSTR("DisplayHeight")) : nil;
        NSNumber *clock = matches ? framebufferProperty(service, CFSTR("PixelClock")) : nil;
        IOObjectRelease(service);
        if (mode && width && height && clock) {
            NSDictionary *entry = @{@"mode": mode, @"width": width, @"height": height, @"pixelClock": clock};
            if (timing && ![timing isEqualToDictionary:entry]) {
                timing = nil;
                break;
            }
            timing = entry;
        }
    }
    IOObjectRelease(iterator);
    return timing;
}

static void waitForEvents(double seconds) {
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while (end.timeIntervalSinceNow > 0) {
        @autoreleasepool {
            NSEvent *event = [NSApp nextEventMatchingMask:NSEventMaskAny untilDate:end
                                                  inMode:NSDefaultRunLoopMode dequeue:YES];
            if (event) [NSApp sendEvent:event];
            [NSApp updateWindows];
        }
    }
}

static CGDisplayModeRef copyMode(CGDirectDisplayID display, size_t width, size_t height,
                                 size_t pixelsWide, size_t pixelsHigh, double rate) {
    NSDictionary *options = @{(__bridge NSString *)kCGDisplayShowDuplicateLowResolutionModes: @YES};
    NSArray *modes = CFBridgingRelease(CGDisplayCopyAllDisplayModes(display, (__bridge CFDictionaryRef)options));
    for (id candidate in modes) {
        CGDisplayModeRef mode = (__bridge CGDisplayModeRef)candidate;
        if (CGDisplayModeGetWidth(mode) == width && CGDisplayModeGetHeight(mode) == height &&
            CGDisplayModeGetPixelWidth(mode) == pixelsWide && CGDisplayModeGetPixelHeight(mode) == pixelsHigh &&
            fabs(CGDisplayModeGetRefreshRate(mode) - rate) < 0.2) {
            return CGDisplayModeRetain(mode);
        }
    }
    return NULL;
}

static int32_t modeID(CGDisplayModeRef mode) {
    return mode ? CGDisplayModeGetIODisplayModeID(mode) : -1;
}

// Mirroring uses session scope. Teardown explicitly restores the starting mode.
static CGError apply(CGDirectDisplayID physical, CGDisplayModeRef physicalMode,
                     CGDirectDisplayID virtualDisplay, CGDisplayModeRef virtualMode, BOOL mirror,
                     const CGPoint *origin) {
    CGDisplayConfigRef config = NULL;
    CGError result = CGBeginDisplayConfiguration(&config);
    if (result != kCGErrorSuccess) return result;
    if (physicalMode) result = CGConfigureDisplayWithDisplayMode(config, physical, physicalMode, NULL);
    if (result == kCGErrorSuccess && virtualMode) {
        result = CGConfigureDisplayWithDisplayMode(config, virtualDisplay, virtualMode, NULL);
    }
    if (result == kCGErrorSuccess && virtualDisplay && (!virtualMode || mirror)) {
        result = CGConfigureDisplayMirrorOfDisplay(config, physical, mirror ? virtualDisplay : kCGNullDirectDisplay);
    }
    if (result == kCGErrorSuccess && origin) {
        CGDirectDisplayID desktop = (mirror || virtualMode) ? virtualDisplay : physical;
        result = CGConfigureDisplayOrigin(config, desktop, origin->x, origin->y);
    }
    if (result != kCGErrorSuccess) {
        CGCancelDisplayConfiguration(config);
        return result;
    }
    return CGCompleteDisplayConfiguration(config, kCGConfigureForSession);
}

static CGError makePrimary(CGDirectDisplayID physical, CGDirectDisplayID virtualDisplay) {
    if (CGMainDisplayID() == virtualDisplay) return kCGErrorSuccess;
    CGDisplayConfigRef config = NULL;
    CGError result = CGBeginDisplayConfiguration(&config);
    if (result != kCGErrorSuccess) return result;
    CGFloat left = 0;
    for (NSScreen *screen in NSScreen.screens) {
        NSNumber *number = screen.deviceDescription[@"NSScreenNumber"];
        if (number && number.unsignedIntValue != virtualDisplay) {
            left = MIN(left, CGRectGetMinX(CGDisplayBounds(number.unsignedIntValue)));
        }
    }
    result = CGConfigureDisplayOrigin(config, physical, (int32_t)(left - CGDisplayBounds(physical).size.width), 0);
    if (result == kCGErrorSuccess) result = CGConfigureDisplayOrigin(config, virtualDisplay, 0, 0);
    if (result != kCGErrorSuccess) {
        CGCancelDisplayConfiguration(config);
        return result;
    }
    return CGCompleteDisplayConfiguration(config, kCGConfigureForSession);
}

static CGError positionDesktop(CGDirectDisplayID display, CGPoint origin) {
    CGDisplayConfigRef config = NULL;
    CGError result = CGBeginDisplayConfiguration(&config);
    if (result != kCGErrorSuccess) return result;
    result = CGConfigureDisplayOrigin(config, display, origin.x, origin.y);
    if (result != kCGErrorSuccess) {
        CGCancelDisplayConfiguration(config);
        return result;
    }
    return CGCompleteDisplayConfiguration(config, kCGConfigureForSession);
}

static SLVirtualDisplay *makeMixedVirtual(void) {
    void *framework = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LOCAL | RTLD_NOW);
    if (!framework) return nil;
    Class modeClass = NSClassFromString(@"SLVirtualDisplayMode");
    Class configClass = NSClassFromString(@"SLVirtualDisplayConfiguration");
    Class settingsClass = NSClassFromString(@"SLVirtualDisplaySettings");
    Class displayClass = NSClassFromString(@"SLVirtualDisplay");
    NSError *error = nil;
    SLVirtualDisplayMode *native = nil;
    SLVirtualDisplayMode *preferred = nil;
    NSMutableArray<SLVirtualDisplayMode *> *optional = [NSMutableArray array];
    SLSize maximumBacking = {0, 0};
    for (int index = 0; index < presetCount; index++) {
        ScalePreset preset = presets[index];
        SLSize backing = backingSize(preset);
        SLVirtualDisplayMode *mode = [[modeClass alloc] initWithSizeInPixels:backing sizeInPoints:preset.points
            refreshRate:120 error:&error];
        if (!mode) {
            fprintf(stderr, "Unable to construct %d%% display mode: %s\n",
                preset.scale, error.localizedDescription.UTF8String ?: "");
            return nil;
        }
        if (backing.width > maximumBacking.width) maximumBacking = backing;
        if (preset.scale == 100) native = mode;
        else if (preset.scale == 150) preferred = mode;
        else [optional addObject:mode];
    }
    SLVirtualDisplaySettings *settings = [[settingsClass alloc] initWithNativeMode:native preferredMode:preferred
            optionalModes:optional rotations:0 error:&error];
    SLChromaticities colors = {{.640f, .330f}, {.300f, .600f}, {.150f, .060f}, {.3127f, .3290f}};
    SLVirtualDisplayConfiguration *config = [[configClass alloc] initWithName:@"OmniWM Desktop Scale"
        vendorID:sourceVendor productID:sourceProduct serialNumber:sourceSerial sizeInMillimeters:(SLPoint){1182.f, 332.f}
        maximumSizeInPixels:maximumBacking chromaticities:colors error:&error];
    SLVirtualDisplay *display = config && settings ? [[displayClass alloc] initWithConfiguration:config error:&error] : nil;
    if (!display || ![display applySettings:settings error:&error]) {
        fprintf(stderr, "Unable to open the mixed-mode desktop: %s\n", error.localizedDescription.UTF8String ?: "");
        [display destroy];
        return nil;
    }
    return display;
}

static CGError extendOwnedVirtualDisplay(CGDirectDisplayID display) {
    // The caller supplies only the ID returned by the child we launched.
    void *skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY | RTLD_LOCAL);
    if (!skyLight) return kCGErrorNotImplemented;
    CGError (*independent)(CGDisplayConfigRef, CGDirectDisplayID, bool) =
        dlsym(skyLight, "SLSConfigureDisplayIndependentOutput");
    CGDisplayConfigRef config = NULL;
    CGError status = independent ? CGBeginDisplayConfiguration(&config) : kCGErrorNotImplemented;
    if (status == kCGErrorSuccess) {
        status = independent(config, display, false);
        if (status == kCGErrorSuccess) status = CGCompleteDisplayConfiguration(config, kCGConfigureForAppOnly);
        else CGCancelDisplayConfiguration(config);
    }
    dlclose(skyLight);
    return status;
}

static BOOL mirrorMatchesMode(CGDirectDisplayID physical, CGDirectDisplayID display,
                              CGDisplayModeRef expected) {
    CGDisplayModeRef actual = CGDisplayCopyDisplayMode(display);
    if (!actual && CGDisplayMirrorsDisplay(physical) == display) actual = CGDisplayCopyDisplayMode(physical);
    BOOL matches = actual && CGDisplayModeGetWidth(actual) == CGDisplayModeGetWidth(expected) &&
        CGDisplayModeGetHeight(actual) == CGDisplayModeGetHeight(expected) &&
        CGDisplayModeGetPixelWidth(actual) == CGDisplayModeGetPixelWidth(expected) &&
        CGDisplayModeGetPixelHeight(actual) == CGDisplayModeGetPixelHeight(expected) &&
        fabs(CGDisplayModeGetRefreshRate(actual) - 120) < .2 &&
        CGDisplayMirrorsDisplay(physical) == display && CGDisplayIsInHWMirrorSet(physical);
    if (actual) CGDisplayModeRelease(actual);
    return matches;
}

static NSString *displayIdentity(CGDirectDisplayID display) {
    CFUUIDRef uuid = CGDisplayCreateUUIDFromDisplayID(display);
    if (!uuid) return nil;
    NSString *value = CFBridgingRelease(CFUUIDCreateString(kCFAllocatorDefault, uuid));
    CFRelease(uuid);
    return value;
}

static BOOL originalDisplayIsAwake(CGDirectDisplayID display, NSString *identity) {
    return CGDisplayIsOnline(display) && !CGDisplayIsAsleep(display) && [identity isEqual:displayIdentity(display)];
}

static NSSet<NSNumber *> *otherDesktops(CGDirectDisplayID physical, CGDirectDisplayID source) {
    NSMutableSet<NSNumber *> *displays = [NSMutableSet set];
    for (NSScreen *screen in NSScreen.screens) {
        NSNumber *number = screen.deviceDescription[@"NSScreenNumber"];
        if (number && number.unsignedIntValue != physical && number.unsignedIntValue != source) {
            [displays addObject:number];
        }
    }
    return displays;
}

static BOOL supportedSystem(void) {
    NSOperatingSystemVersion version = NSProcessInfo.processInfo.operatingSystemVersion;
    return version.majorVersion == 27 && (version.minorVersion == 2 || version.minorVersion == 3);
}

bool OmniWMIsDesktopScaleSource(uint32_t display) {
    return CGDisplayVendorNumber(display) == sourceVendor &&
        CGDisplayModelNumber(display) == sourceProduct && CGDisplaySerialNumber(display) == sourceSerial;
}

uint32_t OmniWMDesktopScaleDisplay(void) {
    if (!supportedSystem()) return 0;
    CGDirectDisplayID display = 0;
    for (NSScreen *screen in NSScreen.screens) {
        if (![screen.localizedName isEqualToString:@"Odyssey G95NC"]) continue;
        if (display) return 0;
        NSNumber *number = screen.deviceDescription[@"NSScreenNumber"];
        display = number.unsignedIntValue;
    }
    if (!display || !CGDisplayIsOnline(display) || CGDisplayIsAsleep(display) ||
        CGDisplayIsInMirrorSet(display)) return 0;
    CGDisplayModeRef mode = CGDisplayCopyDisplayMode(display);
    if (!mode) return 0;
    BOOL native = CGDisplayModeGetWidth(mode) == 7680 && CGDisplayModeGetHeight(mode) == 2160 &&
        CGDisplayModeGetPixelWidth(mode) == 7680 && CGDisplayModeGetPixelHeight(mode) == 2160 &&
        fabs(CGDisplayModeGetRefreshRate(mode) - 120) < .2;
    CGDisplayModeRelease(mode);
    return native && odysseyTiming() ? display : 0;
}

int OmniWMRunDesktopScaleSource(void) {
    @autoreleasepool {
        if (!supportedSystem()) return 2;
        SLVirtualDisplay *display __attribute__((objc_precise_lifetime)) = makeMixedVirtual();
        printf("%u\n", display.displayID);
        fflush(stdout);
        if (!display) return 4;
        // Closing the control pipe removes this display, including after a crash.
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            (void)getchar();
            dispatch_async(dispatch_get_main_queue(), ^{
                [display destroy];
                exit(0);
            });
        });
        [NSRunLoop.mainRunLoop run];
        return 0;
    }
}

static BOOL confirmMode(CGDirectDisplayID physical, CGDirectDisplayID source, CGDisplayModeRef mode,
                        NSDictionary *timing) {
    for (int attempt = 0; attempt < 12 && !stopRequested; attempt++) {
        waitForEvents(.1);
        if (mirrorMatchesMode(physical, source, mode) && [timing isEqual:odysseyTiming()]) return YES;
    }
    return NO;
}

static int serve(CGDirectDisplayID physical, CGDirectDisplayID source, NSTask *owner,
                 CGDisplayModeRef modes[], CGDisplayModeRef active, NSDictionary *timing) {
    char command[8];
    size_t length = 0;
    double nextCheck = CACurrentMediaTime() + 1;
    unsigned mismatches = 0;
    while (!stopRequested) {
        @autoreleasepool {
            waitForEvents(.1);
            if (stopRequested) break;
            if (!owner.running) return 9;

            double now = CACurrentMediaTime();
            if (now >= nextCheck) {
                nextCheck = now + 1;
                BOOL asleep = CGDisplayIsOnline(physical) && CGDisplayIsAsleep(physical);
                BOOL intact = asleep || (mirrorMatchesMode(physical, source, active) &&
                    [timing isEqual:odysseyTiming()]);
                mismatches = intact ? 0 : mismatches + 1;
                // The panel can disappear and renegotiate its link during wake.
                if (mismatches >= 5) return 9;
            }
            struct pollfd input = {STDIN_FILENO, POLLIN, 0};
            if (poll(&input, 1, 0) <= 0) continue;
            char character;
            if (read(STDIN_FILENO, &character, 1) != 1) return 0;
            if (character != '\n') {
                if (length == sizeof(command) - 1) return 2;
                command[length++] = character;
                continue;
            }
            command[length] = '\0';
            length = 0;
            if (strcmp(command, "native") == 0) return 0;
            char *end = NULL;
            long scale = strtol(command, &end, 10);
            int index = *end == '\0' && scale >= 100 && scale <= 200 ? presetIndex((int)scale) : -1;
            CGDisplayModeRef mode = index >= 0 ? modes[index] : NULL;
            if (!mode) return 2;
            CGPoint origin = CGDisplayBounds(source).origin;
            if (apply(physical, NULL, source, mode, NO, NULL) != kCGErrorSuccess ||
                !confirmMode(physical, source, mode, timing)) return 5;
            // WindowServer can reposition a secondary mirror when its mode changes.
            // Set the origin after the new mode has settled.
            if (!CGPointEqualToPoint(CGDisplayBounds(source).origin, origin)) {
                if (positionDesktop(source, origin) != kCGErrorSuccess ||
                    !confirmMode(physical, source, mode, timing)) return 5;
            }
            active = mode;
            mismatches = 0;
            printf("scale=%ld\n", scale);
        }
    }
    return 0;
}

static CGDirectDisplayID readSource(NSFileHandle *output) {
    struct pollfd pipe = {output.fileDescriptor, POLLIN, 0};
    if (poll(&pipe, 1, 5000) <= 0) return 0;
    NSData *response = output.availableData;
    unsigned int source = 0;
    NSString *line = [[NSString alloc] initWithData:response encoding:NSUTF8StringEncoding];
    if (line && sscanf(line.UTF8String, "%u", &source) == 1) return source;
    return 0;
}

static BOOL restore(CGDirectDisplayID physical, CGDisplayModeRef mode, NSString *identity,
                    NSDictionary *timing, const CGPoint *origin) {
    BOOL reapplied = NO;
    for (int attempt = 0; attempt < 10; attempt++) {
        if (originalDisplayIsAwake(physical, identity) && !CGDisplayIsInMirrorSet(physical)) {
            CGDisplayModeRef current = CGDisplayCopyDisplayMode(physical);
            BOOL restored = current && modeID(current) == modeID(mode) &&
                (!origin || CGPointEqualToPoint(CGDisplayBounds(physical).origin, *origin));
            if (current) CGDisplayModeRelease(current);
            if (restored && [timing isEqual:odysseyTiming()]) return YES;
            if (attempt > 0 && !reapplied && !restored) {
                reapplied = YES;
                apply(physical, mode, 0, NULL, NO, origin);
            }
        }
        waitForEvents(.1);
    }
    return NO;
}

int OmniWMRunDesktopScaleSession(const char *executable, int scale) {
    @autoreleasepool {
        int initialIndex = presetIndex(scale);
        if (!supportedSystem() || scale == 100 || initialIndex < 0) return 2;
        setbuf(stdout, NULL);
        signal(SIGINT, requestStop);
        signal(SIGTERM, requestStop);
        signal(SIGPIPE, SIG_IGN);
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
        [NSApp finishLaunching];

        CGDirectDisplayID physical = OmniWMDesktopScaleDisplay();
        if (!physical) return 3;
        CGPoint originalOrigin = CGDisplayBounds(physical).origin;
        BOOL wasPrimary = CGMainDisplayID() == physical;
        NSSet<NSNumber *> *originalPeers = otherDesktops(physical, 0);
        NSDictionary *timing = odysseyTiming();
        NSString *identity = displayIdentity(physical);
        CGDisplayModeRef original = CGDisplayCopyDisplayMode(physical);
        if (!timing || !identity || !original) {
            if (original) CGDisplayModeRelease(original);
            return 3;
        }

        NSTask *owner = [NSTask new];
        owner.executableURL = [NSURL fileURLWithPath:[NSString stringWithUTF8String:executable]];
        owner.arguments = @[@"--desktop-scale-source"];
        NSPipe *commands = [NSPipe pipe];
        NSPipe *output = [NSPipe pipe];
        owner.standardInput = commands;
        owner.standardOutput = output;
        NSError *error = nil;
        if (![owner launchAndReturnError:&error]) {
            fprintf(stderr, "Could not start desktop scale source: %s\n", error.localizedDescription.UTF8String);
            CGDisplayModeRelease(original);
            return 4;
        }

        // The worker owns the shortcut so it can restore the display even
        // while the main app is busy handling a display change.
        EventHandlerRef emergencyHandler = NULL;
        EventHotKeyRef emergencyHotKey = registerEmergencyStop(&emergencyHandler);
        if (emergencyHotKey) puts("emergency-shortcut=1");
        CGDirectDisplayID source = readSource(output.fileHandleForReading);
        int status = 4;
        if (source) {
            waitForEvents(.35);
            if (!CGDisplayIsOnline(source)) extendOwnedVirtualDisplay(source);
            CGDisplayModeRef modes[presetCount] = {0};
            BOOL available = NO;
            for (int attempt = 0; attempt < 12 && !stopRequested; attempt++) {
                waitForEvents(.25);
                available = YES;
                for (int index = 0; index < presetCount; index++) {
                    if (!modes[index]) {
                        SLSize points = presets[index].points;
                        SLSize pixels = backingSize(presets[index]);
                        modes[index] = copyMode(source, points.width, points.height, pixels.width, pixels.height, 120);
                    }
                    if (!modes[index]) available = NO;
                }
                if (available) break;
            }
            if (available && !stopRequested) {
                CGDisplayModeRef initial = modes[initialIndex];
                status = 5;
                if (originalDisplayIsAwake(physical, identity) &&
                    CGDisplaySetDisplayMode(source, initial, NULL) == kCGErrorSuccess) {
                    waitForEvents(.55);
                    // Replace the Odyssey's desktop without moving the menu bar to
                    // the scaled source when a different display is already primary.
                    if (!stopRequested && originalDisplayIsAwake(physical, identity) &&
                        (!wasPrimary || makePrimary(physical, source) == kCGErrorSuccess)) {
                        waitForEvents(.55);
                        if (!stopRequested && originalDisplayIsAwake(physical, identity) &&
                            apply(physical, NULL, source, NULL, YES, &originalOrigin) == kCGErrorSuccess &&
                            confirmMode(physical, source, initial, timing)) {
                            printf("scale=%d\n", scale);
                            status = serve(physical, source, owner, modes, initial, timing);
                        }
                    }
                }
            }
            for (int index = 0; index < presetCount; index++) {
                if (modes[index]) CGDisplayModeRelease(modes[index]);
            }
            if (originalDisplayIsAwake(physical, identity) && CGDisplayMirrorsDisplay(physical) == source) {
                BOOL samePeers = [originalPeers isEqualToSet:otherDesktops(physical, source)];
                apply(physical, original, source, NULL, NO, samePeers ? &originalOrigin : NULL);
            }
        }
        [commands.fileHandleForWriting closeFile];
        [owner waitUntilExit];
        waitForEvents(.5);
        if (stopRequested) status = 0;
        BOOL samePeers = [originalPeers isEqualToSet:otherDesktops(physical, 0)];
        if (!restore(physical, original, identity, timing, samePeers ? &originalOrigin : NULL)) status = 6;
        if (emergencyHotKey) UnregisterEventHotKey(emergencyHotKey);
        if (emergencyHandler) RemoveEventHandler(emergencyHandler);
        CGDisplayModeRelease(original);
        return status;
    }
}
