/*
 * kiyoctl - control a Razer Kiyo (or any UVC webcam) on macOS from the command line.
 *
 * macOS has no Razer Synapse camera settings, and browsers cannot set focus or exposure on
 * most webcams. This tool talks to the camera with standard USB Video Class (UVC) control
 * requests, from user space. No kernel extension, no firmware change, no network.
 *
 * Copyright (c) 2026 Mauricio Alonso Moya Tapia. MIT License, see LICENSE.
 * Not affiliated with or endorsed by Razer Inc.
 */
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOCFPlugIn.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/usb/IOUSBLib.h>
#include <mach-o/dyld.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>

#define VERSION "0.1.1"
#define RAZER_VID 0x1532
#define KIYO_PID 0x0E03
/* 0 means "the default port" on every macOS version; the named constant changed in macOS 12. */
#define DEFAULT_PORT ((mach_port_t)0)

/* UVC request codes */
enum { SET_CUR = 0x01, GET_CUR = 0x81, GET_MIN = 0x82, GET_MAX = 0x83, GET_RES = 0x84, GET_DEF = 0x87 };
enum { UNIT_CAMERA, UNIT_PROCESSING };

typedef struct {
    const char *name;
    int unit, selector, size, is_signed;
    const char *help;
} Control;

/* Order matters for `load` and `reset`: each auto switch comes before the value it governs. */
static const Control CONTROLS[] = {
    {"auto-exposure-mode", UNIT_CAMERA, 0x02, 1, 0, "1 manual, 2 auto, 4 shutter priority, 8 aperture priority"},
    {"auto-exposure-priority", UNIT_CAMERA, 0x03, 1, 0, "1 lets the camera drop frame rate in low light"},
    {"exposure-time-abs", UNIT_CAMERA, 0x04, 4, 0, "shutter time, units of 0.1 ms (needs auto-exposure-mode 1)"},
    {"auto-focus", UNIT_CAMERA, 0x08, 1, 0, "1 on, 0 off"},
    {"focus-abs", UNIT_CAMERA, 0x06, 2, 0, "focus position (needs auto-focus 0)"},
    {"zoom-abs", UNIT_CAMERA, 0x0B, 2, 0, "zoom position"},
    {"auto-white-balance-temp", UNIT_PROCESSING, 0x0B, 1, 0, "1 on, 0 off"},
    {"white-balance-temp", UNIT_PROCESSING, 0x0A, 2, 0, "kelvin (needs auto-white-balance-temp 0)"},
    {"backlight-compensation", UNIT_PROCESSING, 0x01, 2, 0, ""},
    {"brightness", UNIT_PROCESSING, 0x02, 2, 1, ""},
    {"contrast", UNIT_PROCESSING, 0x03, 2, 0, ""},
    {"gain", UNIT_PROCESSING, 0x04, 2, 0, ""},
    {"power-line-frequency", UNIT_PROCESSING, 0x05, 1, 0, "0 off, 1 50 Hz, 2 60 Hz (stops light flicker)"},
    {"hue", UNIT_PROCESSING, 0x06, 2, 1, ""},
    {"saturation", UNIT_PROCESSING, 0x07, 2, 0, ""},
    {"sharpness", UNIT_PROCESSING, 0x08, 2, 0, ""},
    {"gamma", UNIT_PROCESSING, 0x09, 2, 0, ""},
};
#define NCONTROLS ((int)(sizeof(CONTROLS) / sizeof(CONTROLS[0])))

typedef struct {
    IOUSBInterfaceInterface **intf; /* the VideoControl interface */
    int vid, pid, ifnum, camera_id, processing_id;
    char name[128];
} Camera;

/* ---------- finding cameras ---------- */

/* Walk the configuration descriptor for the VideoControl interface and its unit ids. */
static int parse_units(IOUSBDeviceInterface **dev, Camera *cam) {
    IOUSBConfigurationDescriptorPtr cfg = NULL;
    if ((*dev)->GetConfigurationDescriptorPtr(dev, 0, &cfg) != kIOReturnSuccess || !cfg) return 0;
    const UInt8 *p = (const UInt8 *)cfg, *end = p + USBToHostWord(cfg->wTotalLength);
    int in_vc = 0, found = 0;
    cam->camera_id = cam->processing_id = -1;
    while (p + 2 <= end && p[0] >= 2 && p + p[0] <= end) {
        if (p[1] == 0x04 && p[0] >= 9) { /* interface descriptor */
            in_vc = (p[5] == 0x0E && p[6] == 0x01);
            if (in_vc && !found) { cam->ifnum = p[2]; found = 1; }
        } else if (in_vc && p[1] == 0x24 && p[0] >= 4) { /* class-specific interface descriptor */
            if (p[2] == 0x02 && p[0] >= 8 && p[4] == 0x01 && p[5] == 0x02 && cam->camera_id < 0) cam->camera_id = p[3];
            if (p[2] == 0x05 && cam->processing_id < 0) cam->processing_id = p[3];
        }
        p += p[0];
    }
    return found;
}

static IOUSBInterfaceInterface **open_video_control(IOUSBDeviceInterface **dev) {
    IOUSBFindInterfaceRequest want = {0x0E, 0x01, kIOUSBFindInterfaceDontCare, kIOUSBFindInterfaceDontCare};
    io_iterator_t it = 0;
    if ((*dev)->CreateInterfaceIterator(dev, &want, &it) != kIOReturnSuccess || !it) return NULL;
    io_service_t svc = IOIteratorNext(it);
    IOObjectRelease(it);
    if (!svc) return NULL;
    IOCFPlugInInterface **plug = NULL;
    SInt32 score = 0;
    kern_return_t kr = IOCreatePlugInInterfaceForService(svc, kIOUSBInterfaceUserClientTypeID, kIOCFPlugInInterfaceID, &plug, &score);
    IOObjectRelease(svc);
    if (kr != kIOReturnSuccess || !plug) return NULL;
    IOUSBInterfaceInterface **intf = NULL;
    (*plug)->QueryInterface(plug, CFUUIDGetUUIDBytes(kIOUSBInterfaceInterfaceID), (LPVOID *)&intf);
    IODestroyPlugInInterface(plug);
    return intf;
}

/* Fill `out` with every UVC camera that is plugged in. Returns how many. */
static int find_cameras(Camera *out, int max) {
    io_iterator_t it = 0;
    int n = 0;
    if (IOServiceGetMatchingServices(DEFAULT_PORT, IOServiceMatching(kIOUSBDeviceClassName), &it) != kIOReturnSuccess) return 0;
    io_service_t svc;
    while ((svc = IOIteratorNext(it))) {
        IOCFPlugInInterface **plug = NULL;
        SInt32 score = 0;
        IOUSBDeviceInterface **dev = NULL;
        if (n < max && IOCreatePlugInInterfaceForService(svc, kIOUSBDeviceUserClientTypeID, kIOCFPlugInInterfaceID, &plug, &score) == kIOReturnSuccess && plug) {
            (*plug)->QueryInterface(plug, CFUUIDGetUUIDBytes(kIOUSBDeviceInterfaceID), (LPVOID *)&dev);
            IODestroyPlugInInterface(plug);
        }
        if (dev) {
            Camera cam;
            memset(&cam, 0, sizeof cam);
            UInt16 v = 0, p = 0;
            (*dev)->GetDeviceVendor(dev, &v);
            (*dev)->GetDeviceProduct(dev, &p);
            cam.vid = v; cam.pid = p;
            if (parse_units(dev, &cam) && (cam.intf = open_video_control(dev))) {
                CFStringRef s = IORegistryEntryCreateCFProperty(svc, CFSTR("USB Product Name"), kCFAllocatorDefault, 0);
                if (!s || !CFStringGetCString(s, cam.name, sizeof cam.name, kCFStringEncodingUTF8)) strcpy(cam.name, "USB camera");
                if (s) CFRelease(s);
                out[n++] = cam;
            }
            (*dev)->Release(dev);
        }
        IOObjectRelease(svc);
    }
    IOObjectRelease(it);
    return n;
}

/* ---------- UVC requests ---------- */

static int uvc_request(const Camera *cam, const Control *c, int request, long *value) {
    int unit = c->unit == UNIT_CAMERA ? cam->camera_id : cam->processing_id;
    if (unit < 0) return 0;
    UInt8 buf[4] = {0, 0, 0, 0};
    if (request == SET_CUR)
        for (int i = 0; i < c->size; i++) buf[i] = (UInt8)(((unsigned long)*value >> (8 * i)) & 0xFF);
    IOUSBDevRequest r;
    r.bmRequestType = USBmakebmRequestType(request == SET_CUR ? kUSBOut : kUSBIn, kUSBClass, kUSBInterface);
    r.bRequest = (UInt8)request;
    r.wValue = (UInt16)(c->selector << 8);
    r.wIndex = (UInt16)((unit << 8) | cam->ifnum);
    r.wLength = (UInt16)c->size;
    r.pData = buf;
    r.wLenDone = 0;
    if ((*cam->intf)->ControlRequest(cam->intf, 0, &r) != kIOReturnSuccess) return 0;
    if (request != SET_CUR) {
        unsigned long u = 0;
        for (int i = 0; i < c->size; i++) u |= (unsigned long)buf[i] << (8 * i);
        if (c->is_signed && c->size == 2) *value = (short)u;
        else *value = (long)u;
    }
    return 1;
}

static const Control *find_control(const char *name) {
    for (int i = 0; i < NCONTROLS; i++)
        if (!strcmp(CONTROLS[i].name, name)) return &CONTROLS[i];
    return NULL;
}

static int get(const Camera *cam, const char *name, int request, long *v) {
    const Control *c = find_control(name);
    return c && uvc_request(cam, c, request, v);
}

/* Set a control. Checks the range first, so a typo gets a clear message instead of a USB stall. */
static int set(const Camera *cam, const char *name, long v, int quiet) {
    const Control *c = find_control(name);
    if (!c) { fprintf(stderr, "kiyoctl: unknown control '%s' (see: kiyoctl show)\n", name); return 0; }
    long lo, hi;
    if (c->size == 1 && (v < 0 || v > 255)) {
        fprintf(stderr, "kiyoctl: %s=%ld is out of range (0 to 255)\n", name, v);
        return 0;
    }
    if (c->size > 1 && uvc_request(cam, c, GET_MIN, &lo) && uvc_request(cam, c, GET_MAX, &hi) && lo < hi && (v < lo || v > hi)) {
        fprintf(stderr, "kiyoctl: %s=%ld is out of range (%ld to %ld)\n", name, v, lo, hi);
        return 0;
    }
    if (!uvc_request(cam, c, SET_CUR, &v)) {
        if (!quiet) fprintf(stderr, "kiyoctl: the camera refused %s=%ld%s%s\n", name, v, c->help[0] ? " - " : "", c->help);
        return 0;
    }
    return 1;
}

static void pause_ms(int ms) { usleep((useconds_t)ms * 1000); }

/* ---------- commands ---------- */

static int cmd_list(const Camera *cams, int n) {
    if (!n) { printf("No UVC camera found.\n"); return 1; }
    for (int i = 0; i < n; i++) printf("%d  %04x:%04x  %s\n", i, cams[i].vid, cams[i].pid, cams[i].name);
    return 0;
}

/* Print a string as a JSON string: quotes, backslashes and control bytes escaped. */
static void json_string(const char *s) {
    putchar('"');
    for (; *s; s++) {
        unsigned char ch = (unsigned char)*s;
        if (ch == '"' || ch == '\\') printf("\\%c", ch);
        else if (ch < 0x20) printf("\\u%04x", ch);
        else putchar(ch);
    }
    putchar('"');
}

static int cmd_show(const Camera *cam, int json) {
    int first = 1;
    if (json) {
        printf("{\"camera\":");
        json_string(cam->name);
        printf(",\"vid\":\"%04x\",\"pid\":\"%04x\",\"controls\":{", cam->vid, cam->pid);
    }
    else printf("%s (%04x:%04x)\n%-26s %8s %8s %8s %8s\n", cam->name, cam->vid, cam->pid, "control", "value", "min", "max", "default");
    for (int i = 0; i < NCONTROLS; i++) {
        const Control *c = &CONTROLS[i];
        long cur, lo = 0, hi = 0, def = 0;
        if (!uvc_request(cam, c, GET_CUR, &cur)) continue; /* this camera does not have it */
        int has_range = uvc_request(cam, c, GET_MIN, &lo) & uvc_request(cam, c, GET_MAX, &hi);
        int has_def = uvc_request(cam, c, GET_DEF, &def);
        if (json) {
            printf("%s\"%s\":{\"value\":%ld", first ? "" : ",", c->name, cur);
            if (has_range) printf(",\"min\":%ld,\"max\":%ld", lo, hi);
            if (has_def) printf(",\"default\":%ld", def);
            printf("}");
        } else {
            printf("%-26s %8ld", c->name, cur);
            if (has_range) printf(" %8ld %8ld", lo, hi); else printf(" %8s %8s", "-", "-");
            if (has_def) printf(" %8ld", def); else printf(" %8s", "-");
            printf("%s%s\n", c->help[0] ? "   " : "", c->help);
        }
        first = 0;
    }
    if (json) printf("}}\n");
    return 0;
}

/*
 * Manual focus that lands where you ask.
 *
 * Measured on a Razer Kiyo: the focus motor does not keep an absolute position. After it is
 * driven below the sharp point, or after auto focus has run, the same number gives a blurred
 * picture, and stepping back up does not fix it. Driving it to the bottom end re-homes it.
 * So every move is: home at the bottom, go to the top, then come down to the target in small
 * steps, always from above. Slow (about 8 s) but the same number then gives the same picture.
 */
static int focus_to(const Camera *cam, long target, long lo, long hi) {
    long af = 1;
    if (!get(cam, "auto-focus", GET_CUR, &af) || af) { set(cam, "auto-focus", 0, 1); pause_ms(300); }
    if (!set(cam, "focus-abs", lo, 0)) return 0;
    pause_ms(2000);
    if (!set(cam, "focus-abs", hi, 0)) return 0;
    pause_ms(3000);
    for (long f = hi - 8; f > target; f -= 8) { set(cam, "focus-abs", f, 1); pause_ms(250); }
    if (!set(cam, "focus-abs", target, 0)) return 0;
    pause_ms(800);
    return 1;
}

static int focus_range(const Camera *cam, long *lo, long *hi) {
    if (get(cam, "focus-abs", GET_MIN, lo) && get(cam, "focus-abs", GET_MAX, hi) && *lo < *hi) return 1;
    fprintf(stderr, "kiyoctl: this camera has no focus control\n");
    return 0;
}

static int cmd_focus(const Camera *cam, const char *arg) {
    if (!strcmp(arg, "auto")) return set(cam, "auto-focus", 1, 0) ? 0 : 1;
    char *e;
    long target = strtol(arg, &e, 10), lo, hi, cur;
    if (*e || e == arg) { fprintf(stderr, "kiyoctl: focus takes a number or 'auto'\n"); return 2; }
    if (!focus_range(cam, &lo, &hi)) return 1;
    if (target < lo || target > hi) { fprintf(stderr, "kiyoctl: focus must be %ld to %ld\n", lo, hi); return 2; }
    if (!focus_to(cam, target, lo, hi)) return 1;
    if (get(cam, "focus-abs", GET_CUR, &cur)) printf("focus %ld\n", cur);
    return 0;
}

/* ---------- autofocus by picture sharpness ---------- */

/* Run the scoring command; it must print one number, bigger = sharper. */
static double sharpness(const char *score_cmd) {
    double v = -1;
    FILE *p = popen(score_cmd, "r");
    if (!p) return -1;
    if (fscanf(p, "%lf", &v) != 1) v = -1;
    return pclose(p) == 0 ? v : -1;
}

/* Home the motor, then come down from the top to `from` without scoring. */
static int home_then(const Camera *cam, long from, long lo, long hi) {
    return focus_to(cam, from, lo, hi);
}

/* Step down from `from` to `to`, scoring each stop. Stops as soon as the picture falls off past the peak. */
static int sweep(const Camera *cam, const char *score_cmd, long from, long to, long step, int settle_ms, long *best_f, double *best) {
    for (long f = from; f >= to; f -= step) {
        if (!set(cam, "focus-abs", f, 0)) return 0;
        pause_ms(settle_ms);
        double s = sharpness(score_cmd);
        if (s < 0) { fprintf(stderr, "kiyoctl: the scoring command gave no number: %s\n", score_cmd); return 0; }
        printf("  focus %3ld  sharpness %.1f\n", f, s);
        fflush(stdout);
        if (s > *best) { *best = s; *best_f = f; }
        else if (*best > 0 && s < *best * 0.5 && f < *best_f) break;
    }
    return 1;
}

/*
 * The Kiyo's own autofocus hunts, and it locks onto the wrong thing when you film a screen.
 * This finds the sharpest position by measuring the picture: a coarse pass down from the top,
 * a fine pass around the peak, then a homed move to the winner, checked by a last measurement.
 * Auto focus stays off afterwards.
 */
static int cmd_autofocus(const Camera *cam, const char *score_cmd) {
    long lo, hi, best_f = -1, fine_f = -1;
    double best = -1, fine = -1;
    if (!focus_range(cam, &lo, &hi)) return 1;
    long coarse = (hi - lo) / 16 > 0 ? (hi - lo) / 16 : 1, step = coarse / 6 > 0 ? coarse / 6 : 1;
    printf("coarse pass\n");
    if (!home_then(cam, hi, lo, hi)) return 1;
    if (!sweep(cam, score_cmd, hi, lo, coarse, 800, &best_f, &best)) return 1;
    long top = best_f + coarse > hi ? hi : best_f + coarse, bottom = best_f - coarse < lo ? lo : best_f - coarse;
    printf("fine pass\n");
    if (!home_then(cam, top, lo, hi)) return 1;
    if (!sweep(cam, score_cmd, top, bottom, step, 700, &fine_f, &fine)) return 1;
    if (fine_f < 0 || fine < best * 0.8) { fine_f = best_f; fine = best; }
    double peak = fine > best ? fine : best, end = -1;
    /* The sharp point can sit right at the edge where the picture falls off: if the first landing
       misses, try a little higher, which is the safe side. */
    for (int try = 0; try < 3; try++) {
        long f = fine_f + try * step > hi ? hi : fine_f + try * step;
        if (!focus_to(cam, f, lo, hi)) return 1;
        end = sharpness(score_cmd);
        if (end >= peak * 0.7) { printf("focus %ld  sharpness %.1f (peak seen %.1f)\n", f, end, peak); return 0; }
        printf("  landing at %ld gave %.1f, trying again\n", f, end);
        fflush(stdout);
    }
    fprintf(stderr, "kiyoctl: could not land on the sharp point (best seen %.1f at %ld, now %.1f)\n", peak, fine_f, end);
    return 1;
}

static int cmd_reset(const Camera *cam) {
    int n = 0;
    for (int i = 0; i < NCONTROLS; i++) {
        long def;
        if (uvc_request(cam, &CONTROLS[i], GET_DEF, &def) && set(cam, CONTROLS[i].name, def, 1)) n++;
    }
    printf("reset %d controls to the camera's defaults\n", n);
    return 0;
}

static int cmd_preset(const Camera *cam, const char *name) {
    if (!strcmp(name, "screen")) {
        /* Filming a monitor or laptop screen: auto exposure blows the text out into a glow. */
        long e = 3, lo, hi; /* a short exposure, kept inside what this camera offers */
        if (get(cam, "exposure-time-abs", GET_MIN, &lo) && get(cam, "exposure-time-abs", GET_MAX, &hi) && lo < hi) {
            if (e < lo) e = lo;
            if (e > hi) e = hi;
        }
        int ok = set(cam, "auto-exposure-mode", 1, 0) && set(cam, "exposure-time-abs", e, 0);
        set(cam, "auto-focus", 0, 1);
        if (ok) printf("screen preset on: manual exposure %ld, auto focus off. Now run: kiyoctl autofocus\n", e);
        return ok ? 0 : 1;
    }
    if (!strcmp(name, "default")) return cmd_reset(cam);
    fprintf(stderr, "kiyoctl: presets are: screen, default\n");
    return 2;
}

static void profile_path(char *buf, size_t n, const char *arg) {
    if (arg) snprintf(buf, n, "%s", arg);
    else snprintf(buf, n, "%s/.kiyoctl", getenv("HOME") ? getenv("HOME") : ".");
}

static int cmd_save(const Camera *cam, const char *arg) {
    char path[1024];
    profile_path(path, sizeof path, arg);
    FILE *f = fopen(path, "w");
    if (!f) { perror(path); return 1; }
    fprintf(f, "# kiyoctl profile for %s (%04x:%04x)\n", cam->name, cam->vid, cam->pid);
    int n = 0;
    for (int i = 0; i < NCONTROLS; i++) {
        long v;
        if (uvc_request(cam, &CONTROLS[i], GET_CUR, &v)) { fprintf(f, "%s=%ld\n", CONTROLS[i].name, v); n++; }
    }
    fclose(f);
    printf("saved %d controls to %s\n", n, path);
    return 0;
}

/* A webcam forgets its settings when it is unplugged. `load` puts them back. */
static int cmd_load(const Camera *cam, const char *arg) {
    char path[1024], line[256];
    profile_path(path, sizeof path, arg);
    FILE *f = fopen(path, "r");
    if (!f) { perror(path); return 1; }
    int n = 0, skipped = 0;
    long focus = -1;
    while (fgets(line, sizeof line, f)) {
        char *eq = strchr(line, '=');
        if (line[0] == '#' || !eq) continue;
        *eq = 0;
        long v = strtol(eq + 1, NULL, 10);
        if (!find_control(line)) { skipped++; continue; }
        if (!strcmp(line, "focus-abs")) { focus = v; continue; } /* done last, with the slack-free move */
        if (set(cam, line, v, 1)) n++; else skipped++;        /* a value governed by an auto switch is refused: fine */
    }
    fclose(f);
    long af = 1;
    long flo, fhi;
    if (focus >= 0 && get(cam, "auto-focus", GET_CUR, &af) && af == 0 && get(cam, "focus-abs", GET_MIN, &flo) && get(cam, "focus-abs", GET_MAX, &fhi)) {
        if (focus >= flo && focus <= fhi && focus_to(cam, focus, flo, fhi)) n++; else skipped++;
    }
    printf("loaded %d controls from %s (%d skipped)\n", n, path, skipped);
    return n ? 0 : 1;
}

/* ---------- watch: put the settings back whenever the camera is plugged in ---------- */

typedef struct { int vid, pid; const char *file; io_iterator_t it; } Watch;

static int number_prop(io_service_t svc, CFStringRef key) {
    int v = -1;
    CFTypeRef n = IORegistryEntryCreateCFProperty(svc, key, kCFAllocatorDefault, 0);
    if (n && CFGetTypeID(n) == CFNumberGetTypeID()) CFNumberGetValue(n, kCFNumberIntType, &v);
    if (n) CFRelease(n);
    return v;
}

/* Run `kiyoctl -d vid:pid load [file]` as a fresh process, so it finds the new device cleanly. */
static void reload(const Watch *w) {
    char self[4096], dev[16];
    uint32_t n = sizeof self;
    if (_NSGetExecutablePath(self, &n) != 0 || access(w->file, R_OK) != 0) return; /* nothing saved yet */
    snprintf(dev, sizeof dev, "%04x:%04x", w->vid, w->pid);
    if (fork() != 0) return;
    /* In a helper process: try a few times, a camera that was just plugged in can refuse the first requests. */
    signal(SIGCHLD, SIG_DFL);
    for (int attempt = 0; attempt < 4; attempt++) {
        pid_t p = fork();
        if (p == 0) {
            execl(self, self, "-d", dev, "load", w->file, (char *)NULL);
            _exit(127);
        }
        int st = 0;
        if (p > 0 && waitpid(p, &st, 0) == p && WIFEXITED(st) && WEXITSTATUS(st) == 0) _exit(0);
        sleep(2);
    }
    _exit(1);
}

static void on_usb_arrival(void *ctx, io_iterator_t it) {
    Watch *w = ctx;
    io_service_t svc;
    int hit = 0;
    while ((svc = IOIteratorNext(it))) {
        if (number_prop(svc, CFSTR("idVendor")) == w->vid && number_prop(svc, CFSTR("idProduct")) == w->pid) hit = 1;
        IOObjectRelease(svc);
    }
    if (!hit) return;
    pause_ms(2500); /* the camera needs a moment before it takes control requests */
    printf("camera %04x:%04x plugged in, loading settings\n", w->vid, w->pid);
    fflush(stdout);
    reload(w);
}

static int cmd_watch(int vid, int pid, const char *file) {
    static Watch w;
    static char path[1024];
    profile_path(path, sizeof path, file);
    if (access(path, R_OK) != 0) fprintf(stderr, "kiyoctl: no saved settings at %s yet (run: kiyoctl save). Watching anyway.\n", path);
    w.vid = vid; w.pid = pid; w.file = path;
    signal(SIGCHLD, SIG_IGN); /* no zombie children */
    IONotificationPortRef port = IONotificationPortCreate(DEFAULT_PORT);
    CFRunLoopAddSource(CFRunLoopGetCurrent(), IONotificationPortGetRunLoopSource(port), kCFRunLoopDefaultMode);
    if (IOServiceAddMatchingNotification(port, kIOFirstMatchNotification, IOServiceMatching(kIOUSBDeviceClassName), on_usb_arrival, &w, &w.it) != kIOReturnSuccess) {
        fprintf(stderr, "kiyoctl: cannot watch USB\n");
        return 1;
    }
    /* Empty the iterator once to arm it. A camera that is already plugged in (login, restart) gets its settings now. */
    io_service_t svc;
    int present = 0;
    while ((svc = IOIteratorNext(w.it))) {
        if (number_prop(svc, CFSTR("idVendor")) == vid && number_prop(svc, CFSTR("idProduct")) == pid) present = 1;
        IOObjectRelease(svc);
    }
    printf("watching for camera %04x:%04x, settings from %s (Ctrl-C to stop)\n", vid, pid, path);
    if (present) { printf("camera is plugged in, loading settings\n"); }
    fflush(stdout);
    if (present) reload(&w);
    CFRunLoopRun();
    return 0;
}

static void usage(void) {
    printf(
        "kiyoctl %s - control a Razer Kiyo (or any UVC webcam) on macOS\n\n"
        "  kiyoctl list                 cameras that are plugged in\n"
        "  kiyoctl show [--json]        every control: value, range, default\n"
        "  kiyoctl get <control>        print one value\n"
        "  kiyoctl set <control> <n>    change one value ('default' puts it back)\n"
        "  kiyoctl focus <n|auto>       manual focus that lands exactly, or auto focus on\n"
        "  kiyoctl autofocus [--score \"cmd\"]  find the sharpest focus by measuring the picture\n"
        "  kiyoctl preset screen        filming a monitor: short manual exposure, no glow\n"
        "  kiyoctl preset default       everything back to the camera's defaults\n"
        "  kiyoctl save [file]          write the current settings (default ~/.kiyoctl)\n"
        "  kiyoctl load [file]          put saved settings back, e.g. after a replug\n"
        "  kiyoctl watch [file]         stay running and load them every time the camera is plugged in\n\n"
        "  -d <n | vid:pid>             pick a camera (default: a Razer Kiyo, else the first)\n\n"
        "Works while another app is using the camera. Changes no firmware.\n", VERSION);
}

int main(int argc, char **argv) {
    const char *pick = NULL;
    int a = 1;
    if (a + 1 < argc && !strcmp(argv[a], "-d")) { pick = argv[a + 1]; a += 2; }
    const char *cmd = a < argc ? argv[a++] : "help";
    if (!strcmp(cmd, "help") || !strcmp(cmd, "-h") || !strcmp(cmd, "--help")) { usage(); return 0; }
    if (!strcmp(cmd, "version") || !strcmp(cmd, "--version")) { printf("%s\n", VERSION); return 0; }

    Camera cams[16];
    int n = find_cameras(cams, 16);
    if (!strcmp(cmd, "list")) return cmd_list(cams, n);
    if (!strcmp(cmd, "watch")) { /* works with the camera unplugged too */
        unsigned v = RAZER_VID, p = KIYO_PID;
        if (pick && strchr(pick, ':')) sscanf(pick, "%x:%x", &v, &p);
        else if (pick && atoi(pick) >= 0 && atoi(pick) < n) { v = (unsigned)cams[atoi(pick)].vid; p = (unsigned)cams[atoi(pick)].pid; }
        return cmd_watch((int)v, (int)p, a < argc ? argv[a] : NULL);
    }
    if (!n) { fprintf(stderr, "kiyoctl: no UVC camera found. Is it plugged in?\n"); return 1; }

    const Camera *cam = NULL;
    if (pick && strchr(pick, ':')) {
        unsigned v = 0, p = 0;
        sscanf(pick, "%x:%x", &v, &p);
        for (int i = 0; i < n && !cam; i++) if (cams[i].vid == (int)v && cams[i].pid == (int)p) cam = &cams[i];
    } else if (pick) {
        int i = atoi(pick);
        if (i >= 0 && i < n) cam = &cams[i];
    } else {
        for (int i = 0; i < n && !cam; i++) if (cams[i].vid == RAZER_VID && cams[i].pid == KIYO_PID) cam = &cams[i];
        if (!cam) cam = &cams[0];
    }
    if (!cam) { fprintf(stderr, "kiyoctl: no camera matches -d %s (see: kiyoctl list)\n", pick); return 1; }

    const char *x = a < argc ? argv[a] : NULL, *y = a + 1 < argc ? argv[a + 1] : NULL;
    if (!strcmp(cmd, "show")) return cmd_show(cam, x && !strcmp(x, "--json"));
    if (!strcmp(cmd, "save")) return cmd_save(cam, x);
    if (!strcmp(cmd, "load")) return cmd_load(cam, x);
    if (!strcmp(cmd, "focus") && x) return cmd_focus(cam, x);
    if (!strcmp(cmd, "autofocus")) {
        /* kiyo-sharp from the folder this program is in, else from the PATH */
        char def[4 * PATH_MAX + 64], self[PATH_MAX], real[PATH_MAX], *slash;
        uint32_t len = sizeof self;
        snprintf(def, sizeof def, "kiyo-sharp %04x:%04x", cam->vid, cam->pid);
        if (!_NSGetExecutablePath(self, &len) && realpath(self, real) && (slash = strrchr(real, '/'))) {
            strcpy(slash + 1, "kiyo-sharp");
            if (!access(real, X_OK)) { /* single-quoted for the shell; a ' in the path becomes '\'' */
                size_t o = 0;
                def[o++] = '\'';
                for (const char *q = real; *q && o + 12 < sizeof def; q++) {
                    if (*q == '\'') { memcpy(def + o, "'\\''", 4); o += 4; }
                    else def[o++] = *q;
                }
                snprintf(def + o, sizeof def - o, "' %04x:%04x", cam->vid, cam->pid);
            }
        }
        return cmd_autofocus(cam, x && !strcmp(x, "--score") && y ? y : def);
    }
    if (!strcmp(cmd, "preset") && x) return cmd_preset(cam, x);
    if (!strcmp(cmd, "get") && x) {
        long v;
        if (!find_control(x)) { fprintf(stderr, "kiyoctl: unknown control '%s' (see: kiyoctl show)\n", x); return 2; }
        if (!get(cam, x, GET_CUR, &v)) { fprintf(stderr, "kiyoctl: this camera has no %s\n", x); return 1; }
        printf("%ld\n", v);
        return 0;
    }
    if (!strcmp(cmd, "set") && x && y) {
        long v;
        char *e;
        if (!strcmp(y, "default")) {
            if (!get(cam, x, GET_DEF, &v)) { fprintf(stderr, "kiyoctl: no default for %s\n", x); return 1; }
        } else {
            v = strtol(y, &e, 10);
            if (*e || e == y) { fprintf(stderr, "kiyoctl: '%s' is not a number\n", y); return 2; }
        }
        return set(cam, x, v, 0) ? 0 : 1;
    }
    usage();
    return 2;
}
