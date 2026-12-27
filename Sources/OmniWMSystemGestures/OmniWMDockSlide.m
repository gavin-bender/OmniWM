// SPDX-License-Identifier: GPL-2.0-only
#import "OmniWMDockSlide.h"
#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <errno.h>
#import <fcntl.h>
#import <libproc.h>
#import <math.h>
#import <poll.h>
#import <pwd.h>
#import <sys/socket.h>
#import <sys/stat.h>
#import <sys/un.h>
#import <unistd.h>

// yabai-sb, osax/common.h and SAPayload. Connect only to the logged-in user's Dock.
static bool dockAddress(struct sockaddr_un *addr) {
    *addr = (struct sockaddr_un){.sun_family = AF_UNIX};
    struct passwd *user = getpwuid(getuid());
    if (!user || snprintf(addr->sun_path, sizeof(addr->sun_path), "/tmp/yabai-sa_%s.socket",
                          user->pw_name) >= (int)sizeof(addr->sun_path)) return false;
    struct stat st;
    return !lstat(addr->sun_path, &st) && S_ISSOCK(st.st_mode) && st.st_uid == getuid();
}

static int connectDock(const struct sockaddr_un *addr) {
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return -1;
    int one = 1;
    pid_t peer = 0;
    socklen_t len = sizeof(peer);
    char path[PROC_PIDPATHINFO_MAXSIZE];
    if (fcntl(fd, F_SETFL, O_NONBLOCK) || setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one))
        || connect(fd, (const struct sockaddr *)addr, sizeof(*addr))
        || getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &peer, &len)
        || proc_pidpath(peer, path, sizeof(path)) <= 0
        || strcmp(path, "/System/Library/CoreServices/Dock.app/Contents/MacOS/Dock")) {
        close(fd);
        return -1;
    }
    return fd;
}

static int openDock(void) {
#ifdef OMNIWM_BATCH_FIXTURE
    // Standalone benchmark only. Its peer can only operate on its own panels.
    extern int openPanelFixture(void);
    return openPanelFixture();
#else
    struct sockaddr_un addr;
    return dockAddress(&addr) ? connectDock(&addr) : -1;
#endif
}

static bool reply(int fd, void *buf, size_t bytes) {
    while (bytes) {
        struct pollfd p = {.fd = fd, .events = POLLIN};
        if (poll(&p, 1, 30) <= 0) return false;
        ssize_t n = read(fd, buf, bytes);
        if (n <= 0) return false;
        buf = (char *)buf + n;
        bytes -= (size_t)n;
    }
    return true;
}

static bool dockSupports(bool batch) {
    int fd = openDock();
    if (fd < 0) return false;
    const uint8_t query[] = {1, 0, 1};
    uint8_t answer[12];
    bool ok = write(fd, query, sizeof(query)) == sizeof(query)
        && reply(fd, answer, sizeof(answer)) && answer[11] == '\n';
    close(fd);
    if (!ok) return false;
    if (!memcmp(answer, "2.1.45", 7)) return !batch;
    if (memcmp(answer, "2.1.46", 7)) return false;
    uint32_t attributes;
    memcpy(&attributes, answer + 7, sizeof(attributes));
    return !batch || (attributes & 0x10000) != 0;
}

bool omniwm_dock_slide_available(void) {
    return dockSupports(false);
}

bool omniwm_dock_batch_available(void) {
    return dockSupports(true);
}

// One native-endian frame, including a two-byte length and one-byte opcode.
static int queueBatchTransforms(const OmniWMDockTransform *transforms, size_t count) {
    enum { limit = OmniWMDockBatchWindowLimit };
    _Static_assert(sizeof(OmniWMDockTransform) == 16, "Unexpected transform layout");
    if (!count || count > limit) return -1;
    for (size_t i = 0; i < count; ++i) {
        OmniWMDockTransform t = transforms[i];
        if (!t.window || !(fabsf(t.x) <= 1000000 && fabsf(t.y) <= 1000000 &&
                           t.scale >= 1.f / 256 && t.scale <= 1)) return -1;
        for (size_t j = 0; j < i; ++j)
            if (transforms[j].window == t.window) return -1;
    }
    uint8_t request[7 + limit * sizeof(*transforms)];
    uint16_t length = (uint16_t)(5 + count * sizeof(*transforms));
    uint32_t number = (uint32_t)count;
    memcpy(request, &length, sizeof(length));
    request[2] = 0x16;
    memcpy(request + 3, &number, sizeof(number));
    memcpy(request + 7, transforms, count * sizeof(*transforms));
    int fd = openDock();
    if (fd < 0) return -1;
    size_t size = sizeof(length) + length;
    // A partial frame cannot dispatch. Close immediately on a short write.
    if (write(fd, request, size) != (ssize_t)size) {
        close(fd);
        return -1;
    }
    return fd;
}

bool omniwm_dock_batch_submit(const OmniWMDockTransform *transforms, size_t count) {
    int fd = queueBatchTransforms(transforms, count);
    if (fd < 0) return false;
    uint8_t ack;
    // Never retry a frame after an ambiguous reply, as it may already be visible.
    bool ok = reply(fd, &ack, 1) && ack == 0;
    close(fd);
    return ok;
}

static int (*slideConnection)(void);
static CGError (*slideBounds)(int, uint32_t, CGRect *);
static CGError (*slideMatrix)(int, uint32_t, CGAffineTransform *);

static void resolveSlideGeometry(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *lib = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY);
        if (lib) {
            slideConnection = dlsym(lib, "SLSMainConnectionID");
            slideBounds = dlsym(lib, "SLSGetWindowBounds");
            slideMatrix = dlsym(lib, "SLSGetWindowTransform");
        }
    });
}

bool omniwm_dock_slide_transform(uint32_t wid, CGAffineTransform *transform) {
    resolveSlideGeometry();
    return slideConnection && slideMatrix && !slideMatrix(slideConnection(), wid, transform);
}

bool omniwm_dock_slide_geometry(uint32_t wid, CGRect *base, CGAffineTransform *transform) {
    resolveSlideGeometry();
    return slideConnection && omniwm_dock_slide_geometry_on_connection(slideConnection(), wid, base, transform);
}

bool omniwm_dock_slide_geometry_on_connection(int cid, uint32_t wid, CGRect *base, CGAffineTransform *transform) {
    resolveSlideGeometry();
    if (!cid || !slideBounds || !slideMatrix) return false;
    // Bounds and transform are separate WindowServer reads. A move between them
    // can make a normal window appear translated by its entire parking distance.
    for (int attempt = 0; attempt < 3; ++attempt) {
        CGRect after;
        if (slideBounds(cid, wid, base) || slideMatrix(cid, wid, transform) || slideBounds(cid, wid, &after)) return false;
        if (CGRectEqualToRect(*base, after)) return true;
    }
    return false;
}

static int queueRequest(const struct sockaddr_un *addr, const void *request, size_t size) {
    int fd = addr ? connectDock(addr) : openDock();
    if (fd >= 0 && write(fd, request, size) != (ssize_t)size) {
        close(fd);
        return -1;
    }
    return fd;
}

// yabai-sb 2.1.45 WINDOW_ORDER_LIST with a single window. A relative
// window of zero orders it out (0) or back into its existing level (-1).
static int queueWindowOrder(uint32_t window, int32_t order) {
    struct __attribute__((packed)) {
        uint16_t length;
        uint8_t opcode;
        int32_t count;
        uint32_t window;
        int32_t order;
        uint32_t relative;
    } request = {17, 0x14, 1, window, order, 0};
    return queueRequest(NULL, &request, sizeof(request));
}

static bool orderParkedWindow(uint32_t window, int32_t order) {
    int fd = queueWindowOrder(window, order);
    if (fd < 0) return false;
    uint8_t ack;
    bool accepted = reply(fd, &ack, sizeof(ack)) && ack == 0;
    close(fd);
    return accepted;
}

bool omniwm_dock_order_parked_window(uint32_t window, bool visible) {
    return orderParkedWindow(window, visible ? -1 : 0);
}

bool omniwm_dock_show_parked_preview(uint32_t window) {
    return orderParkedWindow(window, 1);
}

// WINDOW_MOVE updates the physical origin in a single compositor operation. An
// accepted request can precede WindowServer publication, so callers verify geometry.
static int queueWindowMove(const struct sockaddr_un *addr, uint32_t window, CGPoint target) {
    if (!isfinite(target.x) || !isfinite(target.y) || target.x < INT32_MIN || target.x > INT32_MAX
        || target.y < INT32_MIN || target.y > INT32_MAX) return -1;
    struct __attribute__((packed)) { uint16_t length; uint8_t opcode; uint32_t wid; int32_t x, y; }
        request = {13, 6, window, (int32_t)lround(target.x), (int32_t)lround(target.y)};
    return queueRequest(addr, &request, sizeof(request));
}

static bool moveWindow(uint32_t window, CGPoint target, int timeoutMs) {
    int fd = queueWindowMove(NULL, window, target);
    if (fd < 0) return false;
    struct pollfd p = {.fd = fd, .events = POLLIN};
    uint8_t ack;
    bool dispatched = poll(&p, 1, timeoutMs) > 0 && read(fd, &ack, 1) == 1 && (ack == 0 || ack == 3);
    close(fd);
    return dispatched;
}

bool omniwm_dock_slide_move_window(uint32_t window, CGPoint target) {
    return moveWindow(window, target, 16);
}

// All sockets in a submission share one deadline. Only synchronous callers
// retain the moves buffer while the replies arrive.
static void drainSlideReplies(struct pollfd *fds, size_t count, size_t pending, uint64_t deadline,
                              OmniWMPhysicalSlideMove *moves) {
    while (pending) {
        uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        int timeout = now < deadline ? (int)((deadline - now + 999999) / 1000000) : 0;
        int ready = poll(fds, (nfds_t)count, timeout);
        if (ready < 0 && errno == EINTR && now < deadline) continue;
        if (ready <= 0) break;
        for (size_t i = 0; i < count; ++i) {
            if (!fds[i].revents) continue;
            uint8_t ack;
            ssize_t received = read(fds[i].fd, &ack, 1);
            if (moves) moves[i].accepted = received == 1 && (ack == 0 || ack == 3);
            close(fds[i].fd);
            fds[i].fd = -1;
            --pending;
        }
    }
    for (size_t i = 0; i < count; ++i) {
        if (fds[i].fd >= 0) close(fds[i].fd);
    }
    free(fds);
}

void omniwm_dock_slide_move_windows(OmniWMPhysicalSlideMove *moves, size_t count) {
    if (!count) return;
    for (size_t i = 0; i < count; ++i) moves[i].accepted = false;
    struct sockaddr_un addr;
    if (!dockAddress(&addr)) return;
    struct pollfd *fds = calloc(count, sizeof(*fds));
    if (!fds) return;
    size_t pending = 0;
    for (size_t i = 0; i < count; ++i) {
        fds[i].fd = queueWindowMove(&addr, moves[i].window, moves[i].target);
        fds[i].events = POLLIN;
        if (fds[i].fd >= 0) ++pending;
    }
    drainSlideReplies(fds, count, pending, clock_gettime_nsec_np(CLOCK_UPTIME_RAW) + 16000000, moves);
}

// Bound outstanding move and order replies together so a stalled Dock cannot
// consume the process's descriptors. A full queue leaves requests unsubmitted.
enum { maxPendingSlideReplies = 128 };
static dispatch_queue_t slideReplies;
static dispatch_semaphore_t slideReplySlots;

static void prepareSlideReplies(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        slideReplies = dispatch_queue_create("com.barut.OmniWM.dock-slide-replies", DISPATCH_QUEUE_SERIAL);
        slideReplySlots = dispatch_semaphore_create(maxPendingSlideReplies);
    });
}

static void scheduleSlideReplies(struct pollfd *fds, size_t queued) {
    if (!queued) {
        free(fds);
        return;
    }
    // Submit inline in Dock connection order. Only the reads run asynchronously,
    // so teardown and subsequent frames can never be overtaken by an old write.
    uint64_t deadline = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) + 16000000;
    dispatch_async(slideReplies, ^{
        drainSlideReplies(fds, queued, queued, deadline, NULL);
        for (size_t i = 0; i < queued; ++i) dispatch_semaphore_signal(slideReplySlots);
    });
}

void omniwm_dock_slide_enqueue_windows(OmniWMPhysicalSlideMove *moves, size_t count) {
    if (!count) return;
    for (size_t i = 0; i < count; ++i) moves[i].accepted = false;
    struct sockaddr_un addr;
    if (!dockAddress(&addr)) return;

    prepareSlideReplies();
    struct pollfd *fds = calloc(MIN(count, (size_t)maxPendingSlideReplies), sizeof(*fds));
    if (!fds) return;
    size_t queued = 0;
    for (size_t i = 0; i < count; ++i) {
        if (dispatch_semaphore_wait(slideReplySlots, DISPATCH_TIME_NOW) != 0) break;
        int fd = queueWindowMove(&addr, moves[i].window, moves[i].target);
        if (fd < 0) {
            dispatch_semaphore_signal(slideReplySlots);
            continue;
        }
        fds[queued++] = (struct pollfd){.fd = fd, .events = POLLIN};
        moves[i].accepted = true;
    }
    scheduleSlideReplies(fds, queued);
}

bool omniwm_dock_batch_enqueue(const OmniWMDockTransform *transforms, size_t count) {
    struct pollfd *fds = malloc(sizeof(*fds));
    if (!fds) return false;
    prepareSlideReplies();
    if (dispatch_semaphore_wait(slideReplySlots, DISPATCH_TIME_NOW) != 0) {
        free(fds);
        return false;
    }
    int fd = queueBatchTransforms(transforms, count);
    if (fd < 0) {
        dispatch_semaphore_signal(slideReplySlots);
        free(fds);
        return false;
    }
    *fds = (struct pollfd){.fd = fd, .events = POLLIN};
    scheduleSlideReplies(fds, 1);
    return true;
}

bool omniwm_dock_slide_enqueue_window_order(uint32_t window, bool visible) {
    if (!window) return false;
    struct pollfd *fds = malloc(sizeof(*fds));
    if (!fds) return false;
    prepareSlideReplies();
    if (dispatch_semaphore_wait(slideReplySlots, DISPATCH_TIME_NOW) != 0) {
        free(fds);
        return false;
    }
    int fd = queueWindowOrder(window, visible ? -1 : 0);
    if (fd < 0) {
        dispatch_semaphore_signal(slideReplySlots);
        free(fds);
        return false;
    }
    *fds = (struct pollfd){.fd = fd, .events = POLLIN};
    scheduleSlideReplies(fds, 1);
    return true;
}

// A column scroll only changes X. Leave scaling effects, resizes and vertical
// placement to their owners. The Dock may move the window even when the separate
// Space reassociation fails, so verify the drawing origin for every submission.
bool omniwm_dock_scroll_window(uint32_t window, CGRect target) {
    CGRect base;
    CGAffineTransform matrix;
    if (CGRectIsEmpty(target) || !isfinite(target.origin.y) || !isfinite(target.size.width)
        || !isfinite(target.size.height) || !omniwm_dock_slide_geometry(window, &base, &matrix)
        || !omniwm_dock_slide_at_position(matrix, base.origin)
        || fabs(base.origin.y - target.origin.y) > 0.5
        || fabs(base.size.width - target.size.width) > 0.5 || fabs(base.size.height - target.size.height) > 0.5
        || !isfinite(target.origin.x) || target.origin.x < INT32_MIN || target.origin.x > INT32_MAX
        || !isfinite(base.origin.y) || base.origin.y < INT32_MIN || base.origin.y > INT32_MAX) return false;
    if (omniwm_dock_slide_at_position(matrix, target.origin)) return true;

    if (!moveWindow(window, CGPointMake(target.origin.x, base.origin.y), 2)) return false;
    return omniwm_dock_slide_geometry(window, &base, &matrix)
        && omniwm_dock_slide_at_position(matrix, target.origin);
}

static bool writeMove(int fd, OmniWMDockSlideMove move) {
    // Choose scale 1 in do_window_scale, then translate to the requested top-left.
    struct __attribute__((packed)) {
        uint16_t length;
        uint8_t opcode;
        uint32_t wid;
        float x, y, width, height;
    } req = {21, 13, move.window, move.target.x - 3 * move.baseWidth,
             move.target.y, 4 * move.baseWidth, move.baseHeight};
    return write(fd, &req, sizeof(req)) == sizeof(req);
}

bool omniwm_dock_slide_submit(const OmniWMDockSlideMove *moves, size_t count) {
    if (!count) return true;
    int *fds = calloc(count, 2 * sizeof(*fds));
    if (!fds) return false;
    size_t queued = 0;
    bool ok = true;
    // The service accepts in connection order. Submit each reset/set pair back-to-back,
    // then collect replies after all windows are queued, avoiding a round trip per toggle.
    for (size_t i = 0; i < count && ok; ++i) {
        unsigned requests = (unsigned)moves[i].resetFirst + (unsigned)moves[i].apply;
        if (!requests) continue;
        int first = openDock();
        if (first < 0) { ok = false; break; }
        // Prepare the replacement connection before clearing the current
        // translation. A busy display can present the base position while
        // the socket and its Dock identity are being checked.
        int second = requests == 2 ? openDock() : -1;
        if ((requests == 2 && second < 0) || !writeMove(first, moves[i])) {
            close(first);
            if (second >= 0) close(second);
            ok = false;
            break;
        }
        fds[queued++] = first;
        if (second >= 0) {
            if (writeMove(second, moves[i])) fds[queued++] = second;
            else { close(second); ok = false; }
        }
    }
    for (size_t i = 0; i < queued; ++i) {
        uint8_t ack;
        if (!reply(fds[i], &ack, 1) || ack) ok = false;
        close(fds[i]);
    }
    free(fds);
    return ok;
}


bool omniwm_dock_slide_at_position(CGAffineTransform transform, CGPoint position) {
    // Window bounds can be rounded to points while the drawing origin is on a Retina half-point.
    return transform.a == 1 && transform.b == 0 && transform.c == 0 && transform.d == 1
        && fabs(transform.tx + position.x) <= 0.5 && fabs(transform.ty + position.y) <= 0.5;
}

// Only for windows whose baseline was verified before this slide took ownership.
bool omniwm_dock_slide_restore_translation(uint32_t window) {
    for (int attempt = 0; attempt <= 5; ++attempt) {
        if (attempt > 1) usleep(1000);
        CGRect base;
        CGAffineTransform transform;
        if (!omniwm_dock_slide_geometry(window, &base, &transform)) return false;
        if (omniwm_dock_slide_at_position(transform, base.origin)) return true;
        if (transform.a != 1 || transform.b != 0 || transform.c != 0 || transform.d != 1 || attempt == 5)
            return false;
        OmniWMDockSlideMove reset = {window, base.size.width, base.size.height, base.origin, true, false};
        omniwm_dock_slide_submit(&reset, 1);
    }
    return false;
}
