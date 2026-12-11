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
#include <CommonCrypto/CommonDigest.h>
#include <CoreFoundation/CoreFoundation.h>
#include <Security/Security.h>
#include <CoreMediaIO/CMIOHardware.h>
#include <IOKit/IOCFPlugIn.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/usb/IOUSBLib.h>
#include <ctype.h>
#include <math.h>
#include <dispatch/dispatch.h>
#include <errno.h>
#include <fcntl.h>
#include <mach-o/dyld.h>
#include <pthread.h>
#include <signal.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include "parse.h"
#include "gamer.h"
#include <sys/time.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#include "version.h"
#define VERSION KIYO_VERSION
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
    int xu_id, speed, bcd, spec; /* Razer extension unit (-1: none), USB speed, device release (firmware), bcdUSB (0x0300+ = USB 3 device) */
    char name[128];
} Camera;

/* ---------- finding cameras ---------- */

/* Razer extension unit GUID 23e49ed0-1178-4f31-ae52-d2fb8a8d3b48, as the descriptor stores it (first three fields little-endian). */
static const UInt8 RAZER_XU_GUID[16] = {0xd0, 0x9e, 0xe4, 0x23, 0x78, 0x11, 0x31, 0x4f, 0xae, 0x52, 0xd2, 0xfb, 0x8a, 0x8d, 0x3b, 0x48};

/* Walk the configuration descriptor for the VideoControl interface and its unit ids. */
static int parse_units(IOUSBDeviceInterface **dev, Camera *cam) {
    IOUSBConfigurationDescriptorPtr cfg = NULL;
    if ((*dev)->GetConfigurationDescriptorPtr(dev, 0, &cfg) != kIOReturnSuccess || !cfg) return 0;
    const UInt8 *p = (const UInt8 *)cfg, *end = p + USBToHostWord(cfg->wTotalLength);
    int in_vc = 0, found = 0;
    cam->camera_id = cam->processing_id = cam->xu_id = -1;
    while (p + 2 <= end && p[0] >= 2 && p + p[0] <= end) {
        if (p[1] == 0x04 && p[0] >= 9) { /* interface descriptor */
            in_vc = (p[5] == 0x0E && p[6] == 0x01);
            if (in_vc && !found) { cam->ifnum = p[2]; found = 1; }
        } else if (in_vc && p[1] == 0x24 && p[0] >= 4) { /* class-specific interface descriptor */
            if (p[2] == 0x02 && p[0] >= 8 && p[4] == 0x01 && p[5] == 0x02 && cam->camera_id < 0) cam->camera_id = p[3];
            if (p[2] == 0x05 && cam->processing_id < 0) cam->processing_id = p[3];
            if (p[2] == 0x06 && p[0] >= 20 && !memcmp(p + 4, RAZER_XU_GUID, 16)) cam->xu_id = p[3];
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
            UInt8 sp = 0; UInt16 rel = 0;
            (*dev)->GetDeviceSpeed(dev, &sp);
            (*dev)->GetDeviceReleaseNumber(dev, &rel);
            cam.speed = sp; cam.bcd = rel;
            if (parse_units(dev, &cam) && (cam.intf = open_video_control(dev))) {
                CFStringRef s = IORegistryEntryCreateCFProperty(svc, CFSTR("USB Product Name"), kCFAllocatorDefault, 0);
                if (!s || !CFStringGetCString(s, cam.name, sizeof cam.name, kCFStringEncodingUTF8)) strcpy(cam.name, "USB camera");
                if (s) CFRelease(s);
                CFNumberRef b = IORegistryEntryCreateCFProperty(svc, CFSTR("bcdUSB"), kCFAllocatorDefault, 0);
                if (b) { CFNumberGetValue(b, kCFNumberIntType, &cam.spec); CFRelease(b); }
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

/* ---------- the Kiyo's floating lens ----------
 *
 * Measured on a Razer Kiyo filming a screen, auto focus off. The lens floats on its focus motor:
 *   below ~178   the lens rests on its stop: even but soft
 *   178 to 195   half lifted: it tilts, and one side of the picture goes soft within seconds
 *   196 and up   it floats straight (197 is the sharpest straight spot at screen distance)
 * Where it lands is partly random. Sending the same number again, or nudging it 1 to 4 steps,
 * does not straighten a crooked landing. Kicking it far up (232) and coming back does.
 */
#define KIYO_KICK 232
#define KIYO_STRAIGHT 197
#define KIYO_TILT_LO 178
#define KIYO_TILT_HI 195

static int is_kiyo(const Camera *cam) { return cam->vid == RAZER_VID; }
static int in_tilt(const Camera *cam, long f) { return is_kiyo(cam) && f >= KIYO_TILT_LO && f <= KIYO_TILT_HI; }

static void tilt_warning(long f) {
    fprintf(stderr, "kiyoctl: focus %ld is in the Kiyo's tilt zone (%d to %d): the lens tips and one side goes soft.\n"
                    "         Use %d or higher (kiyoctl straight), or below %d.\n", f, KIYO_TILT_LO, KIYO_TILT_HI, KIYO_TILT_HI + 1, KIYO_TILT_LO);
}

/* Re-seat: kick the lens far up, then bring it to f. */
static int seat(const Camera *cam, long f) {
    long af = 1;
    if (!get(cam, "auto-focus", GET_CUR, &af) || af) { set(cam, "auto-focus", 0, 1); pause_ms(300); }
    if (!set(cam, "focus-abs", KIYO_KICK, 0)) return 0;
    pause_ms(1300);
    return set(cam, "focus-abs", f, 0);
}

static int cmd_focus(const Camera *cam, const char *arg, int force) {
    if (!strcmp(arg, "auto")) return set(cam, "auto-focus", 1, 0) ? 0 : 1;
    char *e;
    long target = strtol(arg, &e, 10), lo, hi, cur;
    if (*e || e == arg) { fprintf(stderr, "kiyoctl: focus takes a number or 'auto'\n"); return 2; }
    if (!focus_range(cam, &lo, &hi)) return 1;
    if (target < lo || target > hi) { fprintf(stderr, "kiyoctl: focus must be %ld to %ld\n", lo, hi); return 2; }
    if (in_tilt(cam, target) && !force) { tilt_warning(target); fprintf(stderr, "         (add --force to move there anyway)\n"); return 2; }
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
static int sweep(const Camera *cam, const char *score_cmd, long from, long to, long step, int settle_ms, long *best_f, double *best, double *low) {
    for (long f = from; f >= to; f -= step) {
        if (!set(cam, "focus-abs", f, 0)) return 0;
        pause_ms(settle_ms);
        double s = sharpness(score_cmd);
        if (s < 0) { fprintf(stderr, "kiyoctl: the scoring command gave no number: %s\n", score_cmd); return 0; }
        printf("  focus %3ld  sharpness %.1f\n", f, s);
        fflush(stdout);
        if (low && (*low < 0 || s < *low)) *low = s;
        if (s > *best) { *best = s; *best_f = f; }
        else if (*best > 0 && s < *best * 0.5 && f < *best_f) break;
    }
    return 1;
}

/*
 * Come down from `top` toward `bottom` one motor step at a time, scoring each stop, and stay on
 * the first stop that reaches `want`. The lens has play: the same number lands somewhere else
 * depending on the path that led there, so a homed jump to the best number often misses (measured:
 * 347 against a fine peak of 706). Coming down slowly and stopping where the picture is measured
 * sharp is what makes the result repeatable. Returns the stop, or -1; *got is the best score seen.
 */
/* Wait after each focus move before scoring. kiyo-sharp already drops its first 6 frames. */
#ifndef AF_SETTLE_MS
#define AF_SETTLE_MS 500
#endif

/* A real subject gives a sharp peak: measured 36x to 43x over the softest stop on a lit screen,
   2.6x on a dark one (scores 6 to 17). Below this there is nothing to focus on. */
#define AF_MIN_CONTRAST 4

static long land(const Camera *cam, const char *score_cmd, long top, long bottom, double want, int settle_ms, double *got) {
    *got = -1;
    for (long f = top; f >= bottom; f--) {
        if (!set(cam, "focus-abs", f, 1)) return -1;
        pause_ms(settle_ms);
        double s = sharpness(score_cmd);
        if (s < 0) return -1;
        printf("  landing %3ld  sharpness %.1f\n", f, s);
        fflush(stdout);
        if (s > *got) *got = s;
        if (s >= want) return f;
    }
    return -1;
}

static double wall_ms(void);

/*
 * The Kiyo's own autofocus hunts, and it locks onto the wrong thing when you film a screen.
 * This finds the sharpest position by measuring the picture: a coarse pass down from the top,
 * a fine pass around the peak, then a landing that comes down one step at a time and stays on
 * the first stop within 10% of the fine peak; after a miss it aims for 95% of the best landing seen.
 * The fine pass is the reference, not the coarse one: a coarse reading can be a one-off spike
 * (measured 1245 once, against a repeatable 706) that no landing reaches.
 * Auto focus stays off afterwards.
 */
static int cmd_autofocus(const Camera *cam, const char *score_cmd) {
    long lo, hi, best_f = -1, fine_f = -1;
    double best = -1, fine = -1, end = -1, low = -1, t0 = wall_ms();
    if (!focus_range(cam, &lo, &hi)) return 1;
    long coarse = (hi - lo) / 16 > 0 ? (hi - lo) / 16 : 1, step = coarse / 6 > 0 ? coarse / 6 : 1;
    printf("coarse pass\n");
    fflush(stdout);
    if (!home_then(cam, hi, lo, hi)) return 1;
    if (!sweep(cam, score_cmd, hi, lo, coarse, AF_SETTLE_MS, &best_f, &best, &low)) return 1;
    if (best < low * AF_MIN_CONTRAST) {
        fprintf(stderr, "kiyoctl: nothing to focus on: the sharpest stop scored %.1f, the softest %.1f (screen off, covered or too dark?)\n", best, low);
        return 1;
    }
    long top = best_f + coarse > hi ? hi : best_f + coarse, bottom = best_f - coarse < lo ? lo : best_f - coarse;
    printf("fine pass\n");
    fflush(stdout);
    if (!home_then(cam, top, lo, hi)) return 1;
    if (!sweep(cam, score_cmd, top, bottom, step, AF_SETTLE_MS, &fine_f, &fine, NULL)) return 1;
    if (fine_f < 0) { fine_f = best_f; fine = best; }
    static const double share[3] = { 0.9, 0.85, 0.8 };
    double reach = -1; /* best score any landing pass reached */
    for (int try = 0; try < 3; try++) {
        long from = fine_f + 2 * step > hi ? hi : fine_f + 2 * step;
        long to = fine_f - 2 * step < lo ? lo : fine_f - 2 * step;
        if (!home_then(cam, from, lo, hi)) return 1;
        double want = fine * share[try];
        /* The fine pass can read high (measured 1758 vs landings of 1583): after a miss, aim for 95% of what a landing really reached. */
        if (reach > 0 && reach * 0.95 < want) want = reach * 0.95;
        long f = land(cam, score_cmd, from, to, want, AF_SETTLE_MS, &end);
        if (end > reach) reach = end;
        if (f >= 0) {
            printf("focus %ld  sharpness %.1f (fine peak %.1f at %ld, %.0f%%)  took %.0f s\n",
                   f, end, fine, fine_f, 100 * end / fine, (wall_ms() - t0) / 1000);
            return 0;
        }
        printf("  no stop reached %.1f (best %.1f), trying again\n", want, end);
        fflush(stdout);
    }
    fprintf(stderr, "kiyoctl: could not land on the sharp point (fine peak %.1f at %ld, best landing %.1f)\n", fine, fine_f, end);
    return 1;
}

/* ---------- straight: re-seat the lens until the picture is evenly sharp ---------- */

static void profile_path(char *buf, size_t n, const char *arg);

static double wall_ms(void) {
    struct timeval tv;
    gettimeofday(&tv, NULL);
    return tv.tv_sec * 1000.0 + tv.tv_usec / 1000.0;
}

/* kiyo-sharp from the folder this program is in (shell-quoted), else from the PATH. */
/* Path to kiyo-sharp: next to this binary if it is there, else found on PATH. */
static void sharp_path(char *out, size_t n) {
    char self[PATH_MAX], real[PATH_MAX], *slash;
    uint32_t len = sizeof self;
    snprintf(out, n, "kiyo-sharp");
    if (!_NSGetExecutablePath(self, &len) && realpath(self, real) && (slash = strrchr(real, '/'))) {
        strcpy(slash + 1, "kiyo-sharp");
        if (!access(real, X_OK)) snprintf(out, n, "%s", real);
    }
}

/* Start kiyo-sharp with an argument list (no shell) and read its output. */
extern char **environ;
static pid_t grid_pid = -1;
static FILE *grid_open(char *const args[]) {
    int fd[2];
    posix_spawn_file_actions_t fa;
    if (pipe(fd)) return NULL;
    posix_spawn_file_actions_init(&fa);
    posix_spawn_file_actions_adddup2(&fa, fd[1], STDOUT_FILENO);
    posix_spawn_file_actions_addclose(&fa, fd[0]);
    posix_spawn_file_actions_addclose(&fa, fd[1]);
    int r = posix_spawnp(&grid_pid, args[0], &fa, NULL, args, environ);
    posix_spawn_file_actions_destroy(&fa);
    close(fd[1]);
    if (r) { close(fd[0]); grid_pid = -1; return NULL; }
    return fdopen(fd[0], "r");
}
static int grid_close(FILE *p) {
    int st = -1;
    if (p) fclose(p);
    if (grid_pid > 0) { kill(grid_pid, SIGTERM); waitpid(grid_pid, &st, 0); }
    grid_pid = -1;
    return st;
}

static void sharp_cmd(char *def, size_t n) {
    char self[PATH_MAX], real[PATH_MAX], *slash;
    uint32_t len = sizeof self;
    snprintf(def, n, "kiyo-sharp");
    if (!_NSGetExecutablePath(self, &len) && realpath(self, real) && (slash = strrchr(real, '/'))) {
        strcpy(slash + 1, "kiyo-sharp");
        if (!access(real, X_OK)) { /* single-quoted for the shell; a ' in the path becomes '\'' */
            size_t o = 0;
            def[o++] = '\'';
            for (const char *q = real; *q && o + 6 < n; q++) {
                if (*q == '\'') { memcpy(def + o, "'\\''", 4); o += 4; }
                else def[o++] = *q;
            }
            def[o++] = '\'';
            def[o] = 0;
        }
    }
}

/* Next grid line from kiyo-sharp taken at or after `after` (ms). 0 when the stream ended. */
static int grid_next(FILE *p, double after, int z[9]) {
    char line[256];
    while (fgets(line, sizeof line, p)) {
        double t;
        if (sscanf(line, "%lf %d %d %d %d %d %d %d %d %d", &t, &z[0], &z[1], &z[2], &z[3], &z[4], &z[5], &z[6], &z[7], &z[8]) == 10 && t >= after) return 1;
    }
    return 0;
}

static int cmp_int(const void *a, const void *b) { return *(const int *)a - *(const int *)b; }

/* Median of 3 frames per zone, so one noisy frame does not decide. */
static int grid_median(FILE *p, double after, int z[9]) {
    int f[3][9];
    for (int k = 0; k < 3; k++) if (!grid_next(p, k ? 0 : after, f[k])) return 0;
    for (int i = 0; i < 9; i++) { int v[3] = {f[0][i], f[1][i], f[2][i]}; qsort(v, 3, sizeof v[0], cmp_int); z[i] = v[1]; }
    return 1;
}

/* Zones with almost no edges: a flat, dark or covered picture there, which says nothing about the lens. */
#define KIYO_BLANK 5
static int blank_zones(const int z[9]) {
    int n = 0;
    for (int i = 0; i < 9; i++) if (z[i] < KIYO_BLANK) n++;
    return n;
}

/* Enough textured zones to judge the lens: at least 5, with some on both the left and the right column. */
static int judgeable(const int z[9]) {
    int l = z[0] >= KIYO_BLANK || z[3] >= KIYO_BLANK || z[6] >= KIYO_BLANK;
    int r = z[2] >= KIYO_BLANK || z[5] >= KIYO_BLANK || z[8] >= KIYO_BLANK;
    return 9 - blank_zones(z) >= 5 && l && r;
}

/* Even: over the textured zones, the softest is at least `floor` and at least 0.45 of the sharpest.
   Blank zones (no edges in the picture there) are left out. */
static int grid_even(const int z[9], int floor, int *mn, int *mx) {
    *mn = 255; *mx = 0;
    for (int i = 0; i < 9; i++) {
        if (z[i] < KIYO_BLANK) continue;
        if (z[i] < *mn) *mn = z[i];
        if (z[i] > *mx) *mx = z[i];
    }
    return judgeable(z) && *mn >= floor && *mn >= 0.45 * *mx;
}

static const char *soft_side(const int z[9]) {
    double L = (z[0] + z[3] + z[6]) / 3.0, R = (z[2] + z[5] + z[8]) / 3.0, T = (z[0] + z[1] + z[2]) / 3.0, B = (z[6] + z[7] + z[8]) / 3.0;
    if ((L < R ? L : R) < 0.5 * (L > R ? L : R)) return L < R ? "left" : "right";
    if ((T < B ? T : B) < 0.5 * (T > B ? T : B)) return T < B ? "top" : "bottom";
    return "";
}

static void print_grid(const char *lead, const int z[9], int even, int mn, int mx) {
    printf("%sgrid %3d %3d %3d | %3d %3d %3d | %3d %3d %3d   min %d max %d  %s", lead, z[0], z[1], z[2], z[3], z[4], z[5], z[6], z[7], z[8], mn, mx,
           even ? "even" : "uneven");
    int b = blank_zones(z);
    const char *s = even || !judgeable(z) ? "" : soft_side(z);
    if (!judgeable(z)) printf(" (%d zones blank: screen off, flat or covered, cannot judge the lens)", b);
    else if (b) printf(" (%d blank zone%s left out)", b, b == 1 ? "" : "s");
    if (*s) printf(" (%s side soft)", s);
    printf("\n");
    fflush(stdout);
}

/* Replace (or add) `key=value` in the profile file. Keeps every other line. */
static int profile_put(const char *path, const char *key, const char *value) {
    char tmp[1100], line[256];
    size_t kl = strlen(key);
    snprintf(tmp, sizeof tmp, "%s.new", path);
    FILE *in = fopen(path, "r"), *out = fopen(tmp, "w");
    if (!out) { if (in) fclose(in); return 0; }
    int done = 0;
    while (in && fgets(line, sizeof line, in)) {
        if (!strncmp(line, key, kl) && line[kl] == '=') { if (!done) fprintf(out, "%s=%s\n", key, value); done = 1; }
        else fputs(line, out);
    }
    if (!done) fprintf(out, "%s=%s\n", key, value);
    if (in) fclose(in);
    fclose(out);
    return rename(tmp, path) == 0;
}

/* The straight-roi line of the profile: the part of the picture that should be sharp (the filmed screen). */
static int profile_roi(const char *path, char *roi, size_t n) {
    char line[256];
    FILE *f = fopen(path, "r");
    if (!f) return 0;
    int got = 0;
    while (!got && fgets(line, sizeof line, f))
        if (!strncmp(line, "straight-roi=", 13)) { line[strcspn(line, "\r\n")] = 0; snprintf(roi, n, "%s", line + 13); got = 1; }
    fclose(f);
    return got;
}

/*
 * kiyoctl straight [n] [--check] [--hold s] [--min n] [--roi l,t,r,b] [--force]
 *
 * Keeps one picture stream open the whole time (opening the camera can itself move the lens),
 * kicks the lens to 232, sets n (197 by default), and measures a 3x3 sharpness grid. Uneven:
 * kick again with the next value of 197 196 197 198 196 197, up to 6 tries.
 * Straight: the value goes into the profile, and --hold keeps watching for that many seconds.
 */
static int cmd_straight(const Camera *cam, int argc, char **argv) {
    long target = KIYO_STRAIGHT, lo, hi;
    int check = 0, force = 0, floor = 20;
    double hold = 0;
    char roi[64] = "", path[1024];
    profile_path(path, sizeof path, NULL);
    for (int i = 0; i < argc; i++) {
        if (!strcmp(argv[i], "--check")) check = 1;
        else if (!strcmp(argv[i], "--force")) force = 1;
        else if (!strcmp(argv[i], "--hold") && i + 1 < argc) hold = atof(argv[++i]);
        else if (!strcmp(argv[i], "--min") && i + 1 < argc) floor = atoi(argv[++i]);
        else if (!strcmp(argv[i], "--roi") && i + 1 < argc) snprintf(roi, sizeof roi, "%s", argv[++i]);
        else if (!strcmp(argv[i], "--profile") && i + 1 < argc) snprintf(path, sizeof path, "%s", argv[++i]);
        else {
            char *e;
            target = strtol(argv[i], &e, 10);
            if (*e || e == argv[i]) { fprintf(stderr, "kiyoctl: straight takes a focus number and --check, --hold s, --min n, --roi l,t,r,b, --profile file, --force\n"); return 2; }
        }
    }
    for (const char *q = roi; *q; q++)
        if (!strchr("0123456789.,", *q)) { fprintf(stderr, "kiyoctl: --roi takes left,top,right,bottom as fractions, e.g. 0.2,0.17,0.79,0.78\n"); return 2; }
    int roi_given = roi[0] != 0;
    if (!roi_given) profile_roi(path, roi, sizeof roi);
    for (const char *q = roi; *q; q++) if (!strchr("0123456789.,", *q)) { roi[0] = 0; break; } /* a bad profile line is ignored */
    if (!check) {
        if (!focus_range(cam, &lo, &hi)) return 1;
        if (target < lo || target > hi || KIYO_KICK > hi) { fprintf(stderr, "kiyoctl: focus must be %ld to %ld\n", lo, hi); return 2; }
        if (in_tilt(cam, target) && !force) { tilt_warning(target); fprintf(stderr, "         (add --force to try it anyway)\n"); return 2; }
        if (!is_kiyo(cam)) fprintf(stderr, "kiyoctl: straight is made for the Razer Kiyo's floating lens; trying it on this camera anyway\n");
    }

    char sh[PATH_MAX], secs[32], ids[16];
    sharp_path(sh, sizeof sh);
    double budget = check ? 12 : 70 + hold;
    snprintf(secs, sizeof secs, "%.0f", budget);
    snprintf(ids, sizeof ids, "%04x:%04x", cam->vid, cam->pid);
    char *args[] = {sh, "--grid", secs, roi[0] ? "--roi" : ids, roi[0] ? roi : NULL, roi[0] ? ids : NULL, NULL};
    signal(SIGPIPE, SIG_IGN);
    FILE *p = grid_open(args);
    int z[9], mn, mx, even = 0;
    if (!p || !grid_median(p, 0, z)) {
        fprintf(stderr, "kiyoctl: no picture from the camera (kiyo-sharp needs camera access: kiyo-sharp --check)\n");
        if (p) grid_close(p);
        return 1;
    }
    even = grid_even(z, floor, &mn, &mx);
    print_grid(check ? "" : "before  ", z, even, mn, mx);
    if (check) {
        long f = -1;
        get(cam, "focus-abs", GET_CUR, &f);
        int blank = !judgeable(z);
        printf("lens %s (focus %ld%s)\n", even ? "straight" : blank ? "unknown, the picture is blank in places" : "crooked", f,
               in_tilt(cam, f) ? ", in the tilt zone" : "");
        grid_close(p);
        return even ? 0 : blank ? 3 : 1;
    }

    const long seq[6] = {0, -1, 0, +1, -1, 0};
    long landed = -1;
    for (int t = 0; t < 6 && landed < 0; t++) {
        long f = target + seq[t];
        if (f < lo || f > hi || in_tilt(cam, f)) f = target;
        printf("try %d: kick to %d, set %ld\n", t + 1, KIYO_KICK, f);
        fflush(stdout);
        if (!seat(cam, f)) { grid_close(p); return 1; }
        double moved = wall_ms() + 2000; /* let the lens settle */
        if (!grid_median(p, moved, z)) { fprintf(stderr, "kiyoctl: the picture stream stopped\n"); grid_close(p); return 1; }
        even = grid_even(z, floor, &mn, &mx);
        print_grid("        ", z, even, mn, mx);
        if (even) landed = f;
    }
    if (landed < 0 && !judgeable(z)) {
        printf("lens unknown after 6 tries: too much of the picture is blank. Aim the camera at a screen full of text and run it again.\n");
        grid_close(p);
        return 3;
    }
    if (landed < 0) {
        printf("lens crooked after 6 tries. Wait a minute and run it again (the lens lands partly at random).\n");
        grid_close(p);
        return 1;
    }
    char v[32];
    snprintf(v, sizeof v, "%ld", landed);
    int saved = !access(path, F_OK) && profile_put(path, "focus-abs", v) && profile_put(path, "auto-focus", "0");
    if (saved && roi_given) profile_put(path, "straight-roi", roi);
    printf("lens straight at focus %ld%s%s\n", landed, saved ? ", saved to " : "", saved ? path : "");
    fflush(stdout);
    if (hold <= 0) { grid_close(p); return 0; }

    /* hold: watch without touching the lens, and report how it kept */
    printf("holding %.0f s without touching the lens\n", hold);
    double start = wall_ms(), next = start + 10000;
    int frames = 0, blanks = 0, uneven = 0, run = 0, worst_run = 0, lowest = 255, zmin[9];
    for (int i = 0; i < 9; i++) zmin[i] = 255;
    while (wall_ms() - start < hold * 1000) {
        if (!grid_next(p, 0, z)) { fprintf(stderr, "kiyoctl: the picture stream stopped\n"); break; }
        int e = grid_even(z, floor, &mn, &mx);
        frames++;
        if (!judgeable(z)) { blanks++; continue; } /* no edges to judge: neither straight nor crooked */
        if (!e) { uneven++; run++; if (run > worst_run) worst_run = run; } else run = 0;
        if (mn < lowest) lowest = mn;
        for (int i = 0; i < 9; i++) if (z[i] < zmin[i]) zmin[i] = z[i];
        if (wall_ms() >= next) { char lead[32]; snprintf(lead, sizeof lead, "  %3.0f s ", (wall_ms() - start) / 1000); print_grid(lead, z, e, mn, mx); next += 10000; }
    }
    double held = (wall_ms() - start) / 1000;
    int judged = frames - blanks;
    int ok = judged > 0 && worst_run < 6; /* crooked for 3 s or more counts as lost */
    printf("hold %.0f s: %d frames (%d blank, not judged), %d uneven, longest uneven run %d frames, lowest zone %d\n", held, frames, blanks, uneven, worst_run, lowest);
    printf("lowest per zone %d %d %d | %d %d %d | %d %d %d\n", zmin[0], zmin[1], zmin[2], zmin[3], zmin[4], zmin[5], zmin[6], zmin[7], zmin[8]);
    if (!judged) printf("lens unknown, the picture was blank the whole time\n");
    else printf("lens %s for %.0f s%s\n", ok ? "held straight" : "went crooked", held, blanks ? " (blank frames skipped)" : "");
    grid_close(p);
    return ok ? 0 : 1;
}

/* ---------- models, pan/tilt, field of view, zoom presets, Razer settings ---------- */

/* What each Razer model can do. Two command sets ride the Razer extension unit (same GUID, selector 1, 8 bytes):
 * the Kiyo Pro's lens set (field of view, HDR, autofocus mode) and the Kiyo Pro Ultra's picture set. */
enum { RAZER_NONE = 0, RAZER_ULTRA = 1, RAZER_PRO = 2 };
typedef struct { int pid; const char *name, *video; int razer; } Model;
static const Model MODELS[] = {
    {0x0E03, "Razer Kiyo", "1080p30, USB 2", RAZER_NONE},
    {0x0E05, "Razer Kiyo Pro", "1080p60, USB 3", RAZER_PRO},
    {0x0E08, "Razer Kiyo Pro Ultra", "4K30, USB 3", RAZER_ULTRA},
    {0x0E0A, "Razer Kiyo V2 Pro", "USB 3", 0},
    {0x0E0C, "Razer Kiyo V2 X", "1080p, USB 2", 0},
};
#define NMODELS ((int)(sizeof(MODELS) / sizeof(MODELS[0])))

static const Model *model_of(const Camera *cam) {
    if (cam->vid != RAZER_VID) return NULL;
    for (int i = 0; i < NMODELS; i++) if (MODELS[i].pid == cam->pid) return &MODELS[i];
    return NULL;
}

/* A UVC request with any length: for controls longer than 4 bytes (pan/tilt, the Razer unit). */
static int uvc_raw(const Camera *cam, int unit, int selector, int request, UInt8 *buf, int len) {
    if (unit < 0) return 0;
    IOUSBDevRequest r;
    r.bmRequestType = USBmakebmRequestType(request == SET_CUR ? kUSBOut : kUSBIn, kUSBClass, kUSBInterface);
    r.bRequest = (UInt8)request;
    r.wValue = (UInt16)(selector << 8);
    r.wIndex = (UInt16)((unit << 8) | cam->ifnum);
    r.wLength = (UInt16)len;
    r.pData = buf;
    r.wLenDone = 0;
    return (*cam->intf)->ControlRequest(cam->intf, 0, &r) == kIOReturnSuccess;
}

/* Pan/tilt: camera terminal selector 0x0D, two signed 32-bit numbers (arc seconds). */
#define CT_PANTILT 0x0D
static int pantilt_get(const Camera *cam, int request, long *pan, long *tilt) {
    UInt8 b[8] = {0};
    if (!uvc_raw(cam, cam->camera_id, CT_PANTILT, request, b, 8)) return 0;
    *pan = (int32_t)((UInt32)b[0] | (UInt32)b[1] << 8 | (UInt32)b[2] << 16 | (UInt32)b[3] << 24);
    *tilt = (int32_t)((UInt32)b[4] | (UInt32)b[5] << 8 | (UInt32)b[6] << 16 | (UInt32)b[7] << 24);
    return 1;
}

static int pantilt_set(const Camera *cam, long pan, long tilt) {
    long lp, lt, hp, ht;
    if (pantilt_get(cam, GET_MIN, &lp, &lt) && pantilt_get(cam, GET_MAX, &hp, &ht)) {
        if (pan < lp) pan = lp;
        if (pan > hp) pan = hp;
        if (tilt < lt) tilt = lt;
        if (tilt > ht) tilt = ht;
    }
    UInt8 b[8];
    for (int i = 0; i < 4; i++) { b[i] = (UInt8)(((UInt32)pan >> (8 * i)) & 0xFF); b[4 + i] = (UInt8)(((UInt32)tilt >> (8 * i)) & 0xFF); }
    return uvc_raw(cam, cam->camera_id, CT_PANTILT, SET_CUR, b, 8);
}

static int cmd_pantilt(const Camera *cam, const char *x, const char *y) {
    long pan, tilt, lp, lt, hp, ht;
    if (!pantilt_get(cam, GET_CUR, &pan, &tilt)) { fprintf(stderr, "kiyoctl: this camera has no pan/tilt\n"); return 1; }
    if (!x) {
        printf("pan %ld tilt %ld", pan, tilt);
        if (pantilt_get(cam, GET_MIN, &lp, &lt) && pantilt_get(cam, GET_MAX, &hp, &ht))
            printf("  (pan %ld to %ld, tilt %ld to %ld; arc seconds, 3600 = 1 degree; zoom in first to have room)", lp, hp, lt, ht);
        printf("\n");
        return 0;
    }
    if (!strcmp(x, "center")) pan = tilt = 0;
    else {
        char *e1, *e2;
        pan = strtol(x, &e1, 10);
        tilt = y ? strtol(y, &e2, 10) : 0;
        if (*e1 || e1 == x || !y || *e2 || e2 == y) { fprintf(stderr, "kiyoctl: pantilt <pan> <tilt> | center\n"); return 2; }
    }
    if (!pantilt_set(cam, pan, tilt)) { fprintf(stderr, "kiyoctl: the camera refused pan/tilt\n"); return 1; }
    pantilt_get(cam, GET_CUR, &pan, &tilt);
    printf("pan %ld tilt %ld\n", pan, tilt);
    return 0;
}

/* Field of view. Zoom 100 is the full picture; the width shrinks as 1/zoom around the centre. */
#define FULL_FOV_DEG (2 * atan(2 * tan(22 * M_PI / 180)) * 180 / M_PI)
static double fov_deg(long zoom) { return 2 * atan(tan(FULL_FOV_DEG / 2 * M_PI / 180) * 100.0 / (zoom > 0 ? zoom : 100)) * 180 / M_PI; }

static int cmd_razer(const Camera *cam, const char *what, const char *v);
static int cmd_fov(const Camera *cam, const char *x) {
    const Model *pm = model_of(cam);
    if (x && pm && pm->razer == RAZER_PRO && cam->xu_id >= 0) return cmd_razer(cam, "fov", x); /* the real lens: 103/90/80 degrees */
    static const struct { const char *name; long zoom; } F[] = {{"wide", 100}, {"medium", 140}, {"narrow", 200}};
    long z, lo, hi;
    if (!get(cam, "zoom-abs", GET_CUR, &z)) { fprintf(stderr, "kiyoctl: this camera has no zoom\n"); return 1; }
    if (!x) { printf("zoom %ld, about %.0f degrees wide\n", z, fov_deg(z)); return 0; }
    for (int i = 0; i < 3; i++) {
        if (strcmp(x, F[i].name)) continue;
        long want = F[i].zoom;
        if (get(cam, "zoom-abs", GET_MIN, &lo) && get(cam, "zoom-abs", GET_MAX, &hi) && lo < hi) {
            if (want < lo) want = lo;
            if (want > hi) want = hi;
        }
        if (!set(cam, "zoom-abs", want, 0)) return 1;
        printf("%s: zoom %ld, about %.0f degrees wide%s\n", x, want, fov_deg(want), want != F[i].zoom ? " (as far as this camera goes)" : "");
        return 0;
    }
    fprintf(stderr, "kiyoctl: fov wide | medium | narrow\n");
    return 2;
}

/* Five zoom presets per profile: zoom, pan and tilt, kept as zoom-preset-N=zoom,pan,tilt. */
static int cmd_zoom_preset(const Camera *cam, int argc, char **argv) {
    char path[1024], line[256], key[32];
    const char *file = NULL;
    for (int i = 0; i + 1 < argc; i++) if (!strcmp(argv[i], "--profile")) file = argv[i + 1];
    profile_path(path, sizeof path, file);
    int slot = argc > 0 ? atoi(argv[0]) : 0;
    if (argc > 0 && !strcmp(argv[0], "list")) {
        FILE *f = fopen(path, "r");
        int any = 0;
        while (f && fgets(line, sizeof line, f))
            if (!strncmp(line, "zoom-preset-", 12)) { fputs(line + 12, stdout); any = 1; }
        if (f) fclose(f);
        if (!any) printf("no zoom presets in %s yet (kiyoctl zoom-preset <1-5> save)\n", path);
        return 0;
    }
    if (slot < 1 || slot > 5) { fprintf(stderr, "kiyoctl: zoom-preset <1-5> [save] | list\n"); return 2; }
    snprintf(key, sizeof key, "zoom-preset-%d", slot);
    long z = 0, pan = 0, tilt = 0;
    if (argc > 1 && !strcmp(argv[1], "save")) {
        char val[96];
        if (!get(cam, "zoom-abs", GET_CUR, &z)) { fprintf(stderr, "kiyoctl: this camera has no zoom\n"); return 1; }
        pantilt_get(cam, GET_CUR, &pan, &tilt);
        snprintf(val, sizeof val, "%ld,%ld,%ld", z, pan, tilt);
        if (!profile_put(path, key, val)) { perror(path); return 1; }
        printf("zoom preset %d = zoom %ld, pan %ld, tilt %ld (in %s)\n", slot, z, pan, tilt, path);
        return 0;
    }
    FILE *f = fopen(path, "r");
    int got = 0;
    size_t kl = strlen(key);
    while (f && !got && fgets(line, sizeof line, f))
        if (!strncmp(line, key, kl) && line[kl] == '=') got = sscanf(line + kl + 1, "%ld,%ld,%ld", &z, &pan, &tilt) >= 1;
    if (f) fclose(f);
    if (!got) { fprintf(stderr, "kiyoctl: no zoom preset %d in %s (save one: kiyoctl zoom-preset %d save)\n", slot, path, slot); return 1; }
    if (!set(cam, "zoom-abs", z, 0)) return 1;
    pantilt_set(cam, pan, tilt); /* a camera without pan/tilt still gets the zoom */
    printf("zoom preset %d: zoom %ld, pan %ld, tilt %ld\n", slot, z, pan, tilt);
    return 0;
}

static const char *speed_name(int s) {
    switch (s) {
    case 0: return "USB 1 low speed";
    case 1: return "USB 1 full speed (12 Mb/s)";
    case 2: return "USB 2 (480 Mb/s)";
    case 3: return "USB 3 (5 Gb/s)";
    case 4: return "USB 3 (10 Gb/s)";
    default: return "unknown";
    }
}

static int cmd_info(const Camera *cam) {
    const Model *m = model_of(cam);
    long lo, hi, p, t;
    printf("camera     %s (%04x:%04x)\n", cam->name, cam->vid, cam->pid);
    printf("model      %s%s%s\n", m ? m->name : "not a known Razer model", m ? ", " : "", m ? m->video : "");
    printf("usb        %s\n", speed_name(cam->speed));
    /* Warn only when the camera can do USB 3 but is linked slower (a USB 2 port, hub or cable).
       A USB 2 camera (bcdUSB 0x02xx, like the original Kiyo) on a USB 2 link is at full speed. */
    int slow = cam->spec >= 0x0300 && cam->speed < 3;
    printf("usbdevice  %s\n", cam->spec >= 0x0300 ? "USB 3" : cam->spec ? "USB 2" : "unknown");
    printf("usbslow    %s\n", slow ? "yes: a USB 3 camera on a USB 2 link (port, hub or cable)" : "no");
    printf("firmware   %x.%02x (device release)\n", cam->bcd >> 8, cam->bcd & 0xFF);
    if (get(cam, "zoom-abs", GET_MIN, &lo) && get(cam, "zoom-abs", GET_MAX, &hi)) printf("zoom       %ld to %ld (about %.0f to %.0f degrees wide)\n", lo, hi, fov_deg(lo), fov_deg(hi));
    printf("pan/tilt   %s\n", pantilt_get(cam, GET_CUR, &p, &t) ? "yes" : "no");
    printf("razer      %s\n", m && m->razer && cam->xu_id >= 0 ? (m->razer == RAZER_PRO ? "yes: kiyoctl razer fov|hdr|hdr-mode|af ..." : "yes: kiyoctl razer ...")
                                                          : "no (only the Kiyo Pro and Kiyo Pro Ultra have these settings)");
    if (slow) printf("tip        plug it into a USB 3 port: on USB 2 it cannot send 4K\n");
    return 0;
}

static int cmd_models(void) {
    printf("%-6s %-22s %-16s %s\n", "pid", "model", "video", "razer settings");
    for (int i = 0; i < NMODELS; i++) printf("%04x   %-22s %-16s %s\n", MODELS[i].pid, MODELS[i].name, MODELS[i].video, MODELS[i].razer == RAZER_PRO ? "lens: fov, hdr, af" : MODELS[i].razer ? "picture: iso, ev, ..." : "no");
    return 0;
}

/* Razer extension unit commands (Kiyo Pro Ultra). 8 bytes to selector 1; the camera answers on selector 2. */
static const long ISO_STEPS[] = {100, 200, 400, 800, 1600, 3200, 6400};

static int on_off(const char *v, int *out) {
    if (!v) return 0;
    if (!strcmp(v, "on") || !strcmp(v, "1")) { *out = 1; return 1; }
    if (!strcmp(v, "off") || !strcmp(v, "0")) { *out = 0; return 1; }
    return 0;
}

/* Fill cmd (8 bytes) for one setting. Returns 1 on success, 0 on a bad value (message printed). */
static int razer_bytes(const char *what, const char *v, UInt8 cmd[8]) {
    int b;
    memset(cmd, 0, 8);
    if (!strcmp(what, "mirror") && on_off(v, &b)) { UInt8 c[] = {0xC0, 0x0E, 0x03, (UInt8)b}; memcpy(cmd, c, 4); return 1; }
    if (!strcmp(what, "denoise-3d") && on_off(v, &b)) { UInt8 c[] = {0xC0, 0x0E, 0x01, (UInt8)b}; memcpy(cmd, c, 4); return 1; }
    if (!strcmp(what, "denoise-2d") && on_off(v, &b)) { UInt8 c[] = {0xC0, 0x0E, 0x02, (UInt8)b}; memcpy(cmd, c, 4); return 1; }
    if (!strcmp(what, "lens-correction") && on_off(v, &b)) { UInt8 c[] = {0xFF, 0x01, (UInt8)b, 0x03}; memcpy(cmd, c, 4); return 1; }
    if (!strcmp(what, "face-focus") && on_off(v, &b)) { UInt8 c[] = {0xC0, 0x0A, 0x01, (UInt8)b}; memcpy(cmd, c, 4); return 1; }
    if (!strcmp(what, "metering") && v) {
        int m = !strcmp(v, "average") ? 0 : !strcmp(v, "center") ? 1 : !strcmp(v, "face") ? 5 : -1;
        if (m >= 0) { UInt8 c[] = {0xC0, 0x0E, 0x04, (UInt8)m}; memcpy(cmd, c, 4); return 1; }
    }
    if (!strcmp(what, "tracking") && v) {
        int t = !strcmp(v, "responsive") ? 0 : !strcmp(v, "smooth") ? 1 : -1;
        if (t >= 0) { UInt8 c[] = {0xFF, 0x06, (UInt8)t}; memcpy(cmd, c, 3); return 1; }
    }
    if (!strcmp(what, "ev") && v) {
        char *e;
        double d = strtod(v, &e);
        long tenths = lround(d * 10);
        if (!*e && e != v && tenths >= -30 && tenths <= 30) { UInt8 c[] = {0xC0, 0x0E, 0x05, (UInt8)(tenths + 30)}; memcpy(cmd, c, 4); return 1; }
        fprintf(stderr, "kiyoctl: ev is -3.0 to 3.0 (face metering: -1.0 to 3.0)\n");
        return 0;
    }
    if (!strcmp(what, "iso") && v) {
        long iso = strtol(v, NULL, 10);
        for (int i = 0; i < 7; i++) if (ISO_STEPS[i] == iso) { UInt8 c[] = {0xC0, 0x09, 0x01, (UInt8)(i + 1)}; memcpy(cmd, c, 4); return 1; }
        fprintf(stderr, "kiyoctl: iso is one of 100 200 400 800 1600 3200 6400\n");
        return 0;
    }
    if (!strcmp(what, "shutter") && v) {
        char *e;
        long us = strtol(v, &e, 10);
        if (!*e && e != v && us >= 500 && us <= 100000) {
            UInt8 c[] = {0xC0, 0x09, 0x05, 0x00, (UInt8)(us >> 16), (UInt8)(us >> 8), (UInt8)us};
            memcpy(cmd, c, 7);
            return 1;
        }
        fprintf(stderr, "kiyoctl: shutter is 500 to 100000 microseconds\n");
        return 0;
    }
    fprintf(stderr, "kiyoctl: razer mirror|denoise-3d|denoise-2d|lens-correction|face-focus on|off,\n"
                    "         metering average|center|face, tracking responsive|smooth, ev <-3.0..3.0>,\n"
                    "         iso <100..6400>, shutter <500..100000 us>, save-to-camera --yes\n");
    return 0;
}

/* Kiyo Pro (1532:0e05) lens commands, from the publicly documented Synapse 3 captures. Every command is
 * 0xFF, a register, then values. Field of view: register 0x01 [apply, 0x03, index]; medium and narrow need a
 * first write with apply 0 and then the same write with apply 1. Fills up to 2 commands; returns how many
 * (0 on a bad value, message printed). The camera keeps none of this across a replug until save-to-camera. */
static const struct { const char *name; int deg; } PRO_FOV[] = {{"wide", 103}, {"medium", 90}, {"narrow", 80}};

static int razer_pro_bytes(const char *what, const char *v, UInt8 cmd[2][8]) {
    int b;
    memset(cmd, 0, 16);
    if (!strcmp(what, "fov") && v)
        for (int i = 0; i < 3; i++) {
            if (strcmp(v, PRO_FOV[i].name)) continue;
            UInt8 c[] = {0xFF, 0x01, 0x00, 0x03, (UInt8)i};
            memcpy(cmd[0], c, 5);
            if (!i) return 1;
            memcpy(cmd[1], c, 5);
            cmd[1][2] = 0x01;
            return 2;
        }
    if (!strcmp(what, "hdr") && on_off(v, &b)) { UInt8 c[] = {0xFF, 0x02, (UInt8)b}; memcpy(cmd[0], c, 3); return 1; }
    if (!strcmp(what, "hdr-mode") && v) {
        int h = !strcmp(v, "dark") ? 0 : !strcmp(v, "bright") ? 1 : -1;
        if (h >= 0) { UInt8 c[] = {0xFF, 0x07, (UInt8)h}; memcpy(cmd[0], c, 3); return 1; }
    }
    if (!strcmp(what, "af") && v) {
        int a = !strcmp(v, "responsive") ? 0 : !strcmp(v, "passive") ? 1 : -1;
        if (a >= 0) { UInt8 c[] = {0xFF, 0x06, (UInt8)a}; memcpy(cmd[0], c, 3); return 1; }
    }
    fprintf(stderr, "kiyoctl: Kiyo Pro: razer fov wide|medium|narrow (103/90/80 degrees), hdr on|off,\n"
                    "         hdr-mode dark|bright, af responsive|passive, save-to-camera --yes\n");
    return 0;
}

/* Settings memory, not firmware. The Kiyo Pro takes the one store command; the Ultra a prepare and a store. */
static const UInt8 RAZER_SAVE_PREP[8] = {0xC0, 0x09, 0x0A}, RAZER_SAVE[8] = {0xC0, 0x03, 0xA8};

static int razer_send(const Camera *cam, const UInt8 cmd[8]) {
    UInt8 out[8], reply[8] = {0};
    memcpy(out, cmd, 8);
    if (!uvc_raw(cam, cam->xu_id, 1, SET_CUR, out, 8)) return 0;
    uvc_raw(cam, cam->xu_id, 2, GET_CUR, reply, 8); /* the answer; some commands send none */
    return 1;
}

static void print_cmd(const UInt8 cmd[8]) { for (int i = 0; i < 8; i++) printf("%02x%s", cmd[i], i < 7 ? " " : "\n"); }

/* `kiyoctl razer --bytes [--pro] <setting> <value>` prints the 8-byte command(s), one per line, and sends
 * nothing (needs no camera). --pro: the Kiyo Pro's command set; without it, the Kiyo Pro Ultra's. */
static int cmd_razer_bytes(int pro, const char *what, const char *v) {
    UInt8 cmd[2][8];
    if (!what) return 2;
    if (!strcmp(what, "save-to-camera")) {
        if (!pro) print_cmd(RAZER_SAVE_PREP);
        print_cmd(RAZER_SAVE);
        return 0;
    }
    int n = pro ? razer_pro_bytes(what, v, cmd) : razer_bytes(what, v, cmd[0]);
    for (int i = 0; i < n; i++) print_cmd(cmd[i]);
    return n ? 0 : 2;
}

static int cmd_razer(const Camera *cam, const char *what, const char *v) {
    const Model *m = model_of(cam);
    if (!m || !m->razer || cam->xu_id < 0) {
        fprintf(stderr, "kiyoctl: %s has no Razer settings unit; only the Kiyo Pro (1532:0e05) and Kiyo Pro Ultra (1532:0e08) have them\n", m ? m->name : cam->name);
        return 1;
    }
    UInt8 cmd[2][8];
    if (what && !strcmp(what, "save-to-camera")) {
        if (!v || strcmp(v, "--yes")) { fprintf(stderr, "kiyoctl: save-to-camera stores the current settings in the camera's memory (not firmware); run it with --yes\n"); return 2; }
        if ((m->razer == RAZER_ULTRA && !razer_send(cam, RAZER_SAVE_PREP)) || !razer_send(cam, RAZER_SAVE)) { fprintf(stderr, "kiyoctl: the camera refused save-to-camera\n"); return 1; }
        printf("settings saved in the camera\n");
        return 0;
    }
    if (!what) return 2;
    int n = m->razer == RAZER_PRO ? razer_pro_bytes(what, v, cmd) : razer_bytes(what, v, cmd[0]);
    if (!n) return 2;
    for (int i = 0; i < n; i++)
        if (!razer_send(cam, cmd[i])) { fprintf(stderr, "kiyoctl: the camera refused %s %s\n", what, v); return 1; }
    if (m->razer == RAZER_PRO && !strcmp(what, "fov"))
        for (int i = 0; i < 3; i++) if (!strcmp(v, PRO_FOV[i].name)) { printf("fov %s (about %d degrees, lens setting)\n", v, PRO_FOV[i].deg); return 0; }
    printf("%s %s\n", what, v);
    return 0;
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

/* One-shot auto exposure / auto white balance: let the camera meter once, then hold that result.
 * Turns auto on, waits until the value stops moving (or `wait_ms` runs out), reads it, turns auto off
 * and writes the reading back, so the picture stops pumping when someone walks past or a screen changes.
 * The camera meters only while some app films with it. */
static long settle(const Camera *cam, const char *name, int wait_ms, int *steady) {
    long v = 0, last = -1;
    int same = 0;
    *steady = 0;
    for (int t = 0; t < wait_ms; t += 200) {
        pause_ms(200);
        if (!get(cam, name, GET_CUR, &v)) return -1;
        same = (v == last) ? same + 1 : 0;
        last = v;
        if (same >= 3 && t >= 600) { *steady = 1; break; } /* four equal readings in a row */
    }
    return v;
}

static int cmd_autolock(const Camera *cam, int wb, int argc, char **argv) {
    int wait_ms = 2000, json = 0;
    for (int i = 0; i < argc; i++) {
        if (!strcmp(argv[i], "--wait") && i + 1 < argc) wait_ms = atoi(argv[++i]);
        else if (!strcmp(argv[i], "--json")) json = 1;
        else { fprintf(stderr, "kiyoctl: unknown option '%s'\n", argv[i]); return 2; }
    }
    if (wait_ms < 200) wait_ms = 200;
    if (wait_ms > 10000) wait_ms = 10000;
    const char *mode = wb ? "auto-white-balance-temp" : "auto-exposure-mode";
    const char *val = wb ? "white-balance-temp" : "exposure-time-abs";
    long cur, before = 0;
    if (!get(cam, mode, GET_CUR, &cur) || !get(cam, val, GET_CUR, &before)) {
        fprintf(stderr, "kiyoctl: this camera has no %s\n", wb ? "white balance control" : "exposure control");
        return 1;
    }
    /* Auto on. Exposure: the camera's own auto mode (its default, else aperture priority 8, else auto 2). */
    long on = 1;
    if (!wb) {
        long def;
        on = get(cam, mode, GET_DEF, &def) && def != 1 ? def : 8;
        if (!set(cam, mode, on, 1) && !set(cam, mode, on = (on == 8 ? 2 : 8), 1)) {
            fprintf(stderr, "kiyoctl: the camera refused auto exposure\n");
            return 1;
        }
    } else if (!set(cam, mode, 1, 0)) return 1;
    int steady = 0;
    long v = settle(cam, val, wait_ms, &steady);
    long g = -1;
    if (!wb && !get(cam, "gain", GET_CUR, &g)) g = -1;
    /* Hold it: auto off, the metered value written back as the manual value. */
    int ok = set(cam, mode, wb ? 0 : 1, 0) && v >= 0 && set(cam, val, v, 0);
    if (ok && g >= 0) set(cam, "gain", g, 1);
    if (json) {
        printf("{\"locked\":%s,\"control\":\"%s\",\"before\":%ld,\"value\":%ld,\"steady\":%s", ok ? "true" : "false",
               val, before, v, steady ? "true" : "false");
        if (g >= 0) printf(",\"gain\":%ld", g);
        printf("}\n");
    } else if (ok) {
        if (wb) printf("white balance locked at %ld K%s\n", v, steady ? "" : " (still moving: is an app filming?)");
        else printf("exposure locked at %ld (%.1f ms)%s%s\n", v, v / 10.0, g >= 0 ? ", gain held" : "",
                    steady ? "" : " (still moving: is an app filming?)");
        printf("undo: kiyoctl set %s %ld\n", mode, wb ? 1L : on);
    }
    return ok ? 0 : 1;
}

static int cmd_save(const Camera *cam, const char *arg);
static int cmd_load(const Camera *cam, const char *arg);

/* The sharp screen settings (exposure + the focus autofocus measured) live in their own profile,
   so `preset screen` brings the measured focus back instead of starting from a guess. */
static void screen_profile(char *buf, size_t n) {
    snprintf(buf, n, "%s/.kiyoctl-screen", getenv("HOME") ? getenv("HOME") : ".");
}

static int cmd_preset(const Camera *cam, const char *name, const char *opt) {
    char sp[1024];
    screen_profile(sp, sizeof sp);
    if (!strcmp(name, "screen") && opt && !strcmp(opt, "save")) {
        long af = 1;
        if (get(cam, "auto-focus", GET_CUR, &af) && af != 0) {
            fprintf(stderr, "kiyoctl: auto focus is on: run kiyoctl preset screen fresh, then kiyoctl autofocus, then save\n");
            return 1;
        }
        int r = cmd_save(cam, sp);
        if (!r) printf("screen focus saved: kiyoctl preset screen puts it back\n");
        return r;
    }
    if (!strcmp(name, "screen") && !access(sp, R_OK) && !(opt && !strcmp(opt, "fresh"))) {
        printf("using your saved screen settings (%s); kiyoctl preset screen fresh ignores them\n", sp);
        return cmd_load(cam, sp);
    }
    if (!strcmp(name, "screen")) {
        /* Filming a monitor or laptop screen: auto exposure blows the text out into a glow. */
        /* 1.5 ms, kept inside what this camera offers. Measured on a Razer Kiyo filming a BIOS screen:
           0.3 and 0.6 ms give a black frame (mean luma 3); 1.5 ms keeps the text and cuts blown pixels
           from 11.8% (auto exposure) to 2.0%; longer times read the same. */
        long e = 15, lo, hi;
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
    char keep[4096] = "", line[256]; /* `straight` and zoom preset lines survive a save */
    FILE *old = fopen(path, "r");
    while (old && fgets(line, sizeof line, old))
        if ((!strncmp(line, "straight-", 9) || !strncmp(line, "zoom-preset-", 12)) && strlen(keep) + strlen(line) < sizeof keep) strcat(keep, line);
    if (old) fclose(old);
    FILE *f = fopen(path, "w");
    if (!f) { perror(path); return 1; }
    fprintf(f, "# kiyoctl profile for %s (%04x:%04x)\n", cam->name, cam->vid, cam->pid);
    int n = 0;
    for (int i = 0; i < NCONTROLS; i++) {
        long v;
        if (!uvc_request(cam, &CONTROLS[i], GET_CUR, &v)) continue;
        if (!strcmp(CONTROLS[i].name, "focus-abs") && in_tilt(cam, v)) {
            fprintf(stderr, "kiyoctl: focus %ld is in the tilt zone, saving %d instead\n", v, KIYO_STRAIGHT);
            v = KIYO_STRAIGHT;
        }
        fprintf(f, "%s=%ld\n", CONTROLS[i].name, v);
        n++;
    }
    long pan, tilt;
    if (pantilt_get(cam, GET_CUR, &pan, &tilt)) { fprintf(f, "pan-tilt=%ld,%ld\n", pan, tilt); n++; }
    fputs(keep, f);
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
        char *key, *rest;
        long v;
        if (!kiyo_profile_line(line, &key, &rest, &v)) continue;
        if (!strncmp(line, "straight-", 9) || !strncmp(line, "zoom-preset-", 12)) continue; /* not camera controls */
        if (!strcmp(line, "pan-tilt")) { long pt[2]; if (sscanf(rest, "%ld,%ld", &pt[0], &pt[1]) == 2 && pantilt_set(cam, pt[0], pt[1])) n++; else skipped++; continue; }
        if (!find_control(line)) { skipped++; continue; }
        if (!strcmp(line, "focus-abs")) { focus = v; continue; } /* done last, with the slack-free move */
        if (set(cam, line, v, 1)) n++; else skipped++;        /* a value governed by an auto switch is refused: fine */
    }
    fclose(f);
    long af = 1;
    long flo, fhi;
    if (focus >= 0 && get(cam, "auto-focus", GET_CUR, &af) && af == 0 && get(cam, "focus-abs", GET_MIN, &flo) && get(cam, "focus-abs", GET_MAX, &fhi)) {
        if (in_tilt(cam, focus)) { fprintf(stderr, "kiyoctl: saved focus %ld is in the tilt zone, using %d\n", focus, KIYO_STRAIGHT); focus = KIYO_STRAIGHT; }
        /* the Kiyo: kick and come back, which seats the lens straight more often than a slow homed move */
        int moved = is_kiyo(cam) ? seat(cam, focus) : focus_to(cam, focus, flo, fhi);
        if (focus >= flo && focus <= fhi && moved) n++; else skipped++;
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
    { /* GAMER: apps a crashed Kiyo Studio left lowered get put back at login */
        char gj[1024];
        gamer_home_path(gj, sizeof gj, GAMER_JOURNAL);
        gamer_replay(gj);
    }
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

/* ---------- guard: which camera ran, which app used it, in a log nobody can quietly edit ----------
 *
 * Each line of the log is: seq TAB time TAB event TAB detail TAB prev TAB hash, where
 * hash = SHA-256 of the first five fields and prev is the hash of the line before (64 zeros for
 * the first). Changing, adding or removing any line breaks every hash after it, and
 * `kiyoctl guard verify` says where. A cut-off end cannot be seen from the file alone: verify
 * prints the last hash so it can be kept somewhere else. Nothing about the picture is recorded.
 */

#define GUARD_ZERO "0000000000000000000000000000000000000000000000000000000000000000"

static void guard_path(char *buf, size_t n) {
    const char *e = getenv("KIYOCTL_GUARD_LOG");
    if (e && *e) snprintf(buf, n, "%s", e);
    else snprintf(buf, n, "%s/.kiyoctl-guard.log", getenv("HOME") ? getenv("HOME") : ".");
}

static void sha256_hex(const char *s, char out[65]) {
    unsigned char d[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(s, (CC_LONG)strlen(s), d);
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) snprintf(out + 2 * i, 3, "%02x", d[i]);
}

/* Tabs and line breaks would split a field, so they become spaces. */
static void clean_field(char *s) {
    for (; *s; s++) if (*s == '\t' || *s == '\n' || *s == '\r') *s = ' ';
}

/* Split one log line into its 6 fields (in place). Returns how many it found. */
static int guard_fields(char *line, char *f[6]) {
    int n = 0;
    line[strcspn(line, "\r\n")] = 0;
    for (char *p = line; n < 6; n++) {
        f[n] = p;
        char *t = strchr(p, '\t');
        if (!t) { n++; break; }
        *t = 0;
        p = t + 1;
    }
    return n;
}

static pthread_mutex_t guard_lock = PTHREAD_MUTEX_INITIALIZER;
static int guard_notify;

static void guard_alert(const char *text) {
    if (!guard_notify) return;
    char script[600], safe[400];
    size_t j = 0;
    for (const char *p = text; *p && j < sizeof safe - 1; p++) if (*p != '"' && *p != '\\') safe[j++] = *p;
    safe[j] = 0;
    snprintf(script, sizeof script, "display notification \"%s\" with title \"kiyoctl guard\"", safe);
    char *args[] = {"/usr/bin/osascript", "-e", script, NULL};
    pid_t pid;
    if (posix_spawn(&pid, args[0], NULL, NULL, args, NULL) == 0) waitpid(pid, NULL, 0);
}

/* Append one event. The file lock keeps two guards (or a guard and a test) from forking the chain. */
static int guard_append(const char *event, const char *detail_in) {
    char path[1024], last[2048] = "", detail[1024], ts[40], body[1400], hash[65], prev[65] = GUARD_ZERO;
    long seq = 1;
    guard_path(path, sizeof path);
    snprintf(detail, sizeof detail, "%s", detail_in ? detail_in : "");
    clean_field(detail);
    pthread_mutex_lock(&guard_lock);
    int fd = open(path, O_RDWR | O_CREAT | O_APPEND, 0600);
    if (fd < 0 || flock(fd, LOCK_EX) != 0) {
        fprintf(stderr, "kiyoctl: cannot write %s: %s\n", path, strerror(errno));
        if (fd >= 0) close(fd);
        pthread_mutex_unlock(&guard_lock);
        return 0;
    }
    /* Read the last line: its seq and hash carry on into this one. */
    off_t end = lseek(fd, 0, SEEK_END);
    if (end > 0) {
        off_t from = end > (off_t)sizeof last - 1 ? end - (off_t)sizeof last + 1 : 0;
        ssize_t got = pread(fd, last, sizeof last - 1, from);
        last[got > 0 ? got : 0] = 0;
        char *e = last + strlen(last);
        while (e > last && (e[-1] == '\n' || e[-1] == '\r')) *--e = 0;
        char *l = strrchr(last, '\n');
        char *f[6];
        if (guard_fields(l ? l + 1 : last, f) == 6) { seq = atol(f[0]) + 1; snprintf(prev, sizeof prev, "%s", f[5]); }
    }
    time_t now = time(NULL);
    struct tm tm;
    strftime(ts, sizeof ts, "%Y-%m-%dT%H:%M:%S%z", localtime_r(&now, &tm));
    snprintf(body, sizeof body, "%ld\t%s\t%s\t%s\t%s", seq, ts, event, detail, prev);
    sha256_hex(body, hash);
    dprintf(fd, "%s\t%s\n", body, hash);
    flock(fd, LOCK_UN);
    close(fd);
    printf("%s  %-14s %s\n", ts, event, detail);
    fflush(stdout);
    pthread_mutex_unlock(&guard_lock);
    return 1;
}

static int cmd_guard_verify(void) {
    char path[1024], line[4096], expect[65] = GUARD_ZERO, last[65] = GUARD_ZERO;
    guard_path(path, sizeof path);
    FILE *f = fopen(path, "r");
    if (!f) { fprintf(stderr, "kiyoctl: no guard log at %s yet (run: kiyoctl guard)\n", path); return 1; }
    long n = 0;
    while (fgets(line, sizeof line, f)) {
        n++;
        char copy[4096], *fl[6], body[4096], hash[65];
        snprintf(copy, sizeof copy, "%s", line);
        const char *why = NULL;
        if (guard_fields(copy, fl) != 6) why = "not a guard line";
        else if (atol(fl[0]) != n) why = "line number is wrong (a line was added or removed)";
        else if (strcmp(fl[4], expect)) why = "does not follow the line before it";
        else {
            snprintf(body, sizeof body, "%s\t%s\t%s\t%s\t%s", fl[0], fl[1], fl[2], fl[3], fl[4]);
            sha256_hex(body, hash);
            if (strcmp(hash, fl[5])) why = "was changed after it was written";
        }
        if (why) {
            printf("BROKEN at line %ld of %s: %s\n", n, path, why);
            fclose(f);
            return 1;
        }
        snprintf(expect, sizeof expect, "%s", fl[5]);
        snprintf(last, sizeof last, "%s", fl[5]);
    }
    fclose(f);
    printf("ok: %ld entries, chain intact\nlast hash %s (keep it elsewhere to also catch a cut-off end)\n", n, last);
    return 0;
}

static int cmd_guard_log(const char *count) {
    char path[1024], line[4096];
    guard_path(path, sizeof path);
    FILE *f = fopen(path, "r");
    if (!f) { fprintf(stderr, "kiyoctl: no guard log at %s yet (run: kiyoctl guard)\n", path); return 1; }
    long total = 0, want = count ? atol(count) : 0;
    while (fgets(line, sizeof line, f)) total++;
    rewind(f);
    for (long i = 0; fgets(line, sizeof line, f); i++) {
        char *fl[6];
        if (want > 0 && i < total - want) continue;
        if (guard_fields(line, fl) == 6) printf("%s  %-14s %s\n", fl[1], fl[2], fl[3]);
    }
    fclose(f);
    return 0;
}

/* --- the cameras, through CoreMediaIO (the same list every Mac app sees) --- */

typedef struct { CMIOObjectID id; char name[128], uid[160]; UInt32 running; int seen; } GuardCam;
static GuardCam gcams[64];
static int ngcams;
static pthread_mutex_t cams_lock = PTHREAD_MUTEX_INITIALIZER; /* the list below */
static char gapps[1024] = "?"; /* apps the menu bar says are using a camera; ? until macOS tells us */
static void bypass_soon(void);              /* these four live after the kill switch, which they use */
static void profile_hook(const char *app);
static void kiyo_listen(void);
static void guard_extras_start(void);

static void cmio_string(CMIOObjectID id, CMIOObjectPropertySelector sel, char *out, size_t n) {
    CMIOObjectPropertyAddress a = {sel, kCMIOObjectPropertyScopeGlobal, kCMIOObjectPropertyElementMain};
    CFStringRef s = NULL;
    UInt32 used = 0;
    out[0] = 0;
    if (CMIOObjectGetPropertyData(id, &a, 0, NULL, sizeof s, &used, &s) == 0 && s) {
        CFStringGetCString(s, out, (CFIndex)n, kCFStringEncodingUTF8);
        CFRelease(s);
    }
    if (!out[0]) snprintf(out, n, "unknown");
}

static UInt32 cmio_running(CMIOObjectID id) {
    CMIOObjectPropertyAddress a = {kCMIODevicePropertyDeviceIsRunningSomewhere, kCMIOObjectPropertyScopeWildcard, kCMIOObjectPropertyElementWildcard};
    UInt32 v = 0, used = 0;
    CMIOObjectGetPropertyData(id, &a, 0, NULL, sizeof v, &used, &v);
    return v;
}

static void cam_detail(const GuardCam *c, char *out, size_t n) {
    snprintf(out, n, "camera=%s; uid=%s; apps=%s", c->name, c->uid, gapps);
}

static OSStatus on_running(CMIOObjectID id, UInt32 na, const CMIOObjectPropertyAddress *addr, void *ctx) {
    (void)na; (void)addr; (void)ctx;
    pthread_mutex_lock(&cams_lock);
    for (int i = 0; i < ngcams; i++) {
        if (gcams[i].id != id) continue;
        UInt32 r = cmio_running(id);
        if (r == gcams[i].running) break;
        gcams[i].running = r;
        if (r) pause_ms(700); /* the menu bar names the app a moment after the camera starts */
        char d[700], msg[300];
        cam_detail(&gcams[i], d, sizeof d);
        guard_append(r ? "camera-on" : "camera-off", d);
        snprintf(msg, sizeof msg, "%s %s (apps: %s)", gcams[i].name, r ? "turned ON" : "turned off", gapps);
        guard_alert(msg);
        bypass_soon();
    }
    pthread_mutex_unlock(&cams_lock);
    return 0;
}

/* Read the camera list again: listen to new cameras, log the ones that left. */
static void guard_refresh(int first) {
    CMIOObjectPropertyAddress a = {kCMIOHardwarePropertyDevices, kCMIOObjectPropertyScopeGlobal, kCMIOObjectPropertyElementMain};
    UInt32 size = 0, used = 0;
    CMIOObjectID ids[64];
    int n = 0;
    if (CMIOObjectGetPropertyDataSize(kCMIOObjectSystemObject, &a, 0, NULL, &size) == 0 && size) {
        if (size > sizeof ids) size = sizeof ids;
        if (CMIOObjectGetPropertyData(kCMIOObjectSystemObject, &a, 0, NULL, size, &used, ids) == 0) n = (int)(used / sizeof ids[0]);
    }
    pthread_mutex_lock(&cams_lock);
    for (int i = 0; i < ngcams; i++) gcams[i].seen = 0;
    for (int k = 0; k < n; k++) {
        int found = 0;
        for (int i = 0; i < ngcams; i++) if (gcams[i].id == ids[k]) { gcams[i].seen = 1; found = 1; }
        if (found || ngcams >= 64) continue;
        GuardCam *c = &gcams[ngcams++];
        memset(c, 0, sizeof *c);
        c->id = ids[k];
        c->seen = 1;
        cmio_string(c->id, kCMIOObjectPropertyName, c->name, sizeof c->name);
        cmio_string(c->id, kCMIODevicePropertyDeviceUID, c->uid, sizeof c->uid);
        c->running = cmio_running(c->id);
        CMIOObjectPropertyAddress r = {kCMIODevicePropertyDeviceIsRunningSomewhere, kCMIOObjectPropertyScopeWildcard, kCMIOObjectPropertyElementWildcard};
        CMIOObjectAddPropertyListener(c->id, &r, on_running, NULL);
        char d[700], e[760];
        cam_detail(c, d, sizeof d);
        snprintf(e, sizeof e, "%s; running=%s", d, c->running ? "yes" : "no");
        guard_append(first ? "camera-present" : "camera-added", e);
        if (!first) { char msg[200]; snprintf(msg, sizeof msg, "new camera: %s", c->name); guard_alert(msg); }
    }
    for (int i = 0; i < ngcams; i++) {
        if (gcams[i].seen) continue;
        char d[700];
        cam_detail(&gcams[i], d, sizeof d);
        guard_append("camera-removed", d);
        gcams[i] = gcams[--ngcams];
        i--;
    }
    pthread_mutex_unlock(&cams_lock);
}

static OSStatus on_devices(CMIOObjectID id, UInt32 na, const CMIOObjectPropertyAddress *addr, void *ctx) {
    (void)id; (void)na; (void)addr; (void)ctx;
    guard_refresh(0);
    kiyo_listen(); /* Kiyo Studio may have been (re)installed */
    return 0;
}

/* --- which app: macOS has no public call for it. The menu bar's camera light (ControlCenter)
 * writes "cam:<app id>" to the system log each time the set of camera apps changes; guard reads
 * that line. If macOS stops writing it, apps stay "?" and the camera events still work. --- */

#define CC_PREDICATE "subsystem == \"com.apple.controlcenter\" AND category == \"sensor-indicators\" AND eventMessage BEGINSWITH \"Active activity attributions changed\""

/* "... [\"mic:x\", \"cam:a\", \"cam:b\"]" -> "a,b" (or "none"). */
static void parse_cam_apps(const char *line, char *out, size_t n) {
    out[0] = 0;
    for (const char *p = strstr(line, "\"cam:"); p; p = strstr(p, "\"cam:")) {
        p += 5;
        const char *q = strchr(p, '"');
        if (!q) break;
        size_t len = strlen(out);
        snprintf(out + len, n - len, "%s%.*s", len ? "," : "", (int)(q - p), p);
        p = q;
    }
    if (!out[0]) snprintf(out, n, "none");
}

static int app_in(const char *list, const char *app, size_t len) {
    for (const char *p = list; (p = strstr(p, app)) != NULL; p++) {
        if ((p == list || p[-1] == ',') && strncmp(p, app, len) == 0 && (p[len] == ',' || p[len] == 0)) return 1;
    }
    return 0;
}

/* Log app-on / app-off for every app that joined or left the list. */
static void apps_changed(const char *now) {
    char was[1024];
    pthread_mutex_lock(&guard_lock);
    snprintf(was, sizeof was, "%s", gapps);
    snprintf(gapps, sizeof gapps, "%s", now);
    pthread_mutex_unlock(&guard_lock);
    for (int pass = 0; pass < 2; pass++) {
        const char *a = pass ? was : now, *b = pass ? now : was;
        if (!strcmp(a, "none") || !strcmp(a, "?")) continue;
        for (const char *p = a; *p;) {
            size_t len = strcspn(p, ",");
            char app[256], d[300];
            snprintf(app, sizeof app, "%.*s", (int)len, p);
            if (!app_in(b, app, len) && strcmp(b, "?")) {
                snprintf(d, sizeof d, "app=%s", app);
                guard_append(pass ? "app-off" : "app-on", d);
                if (!pass) { char msg[300]; snprintf(msg, sizeof msg, "%s is using a camera", app); guard_alert(msg); profile_hook(app); }
            }
            p += len + (p[len] == ',');
        }
    }
}

static pid_t log_pid;

static void *watch_apps(void *arg) {
    (void)arg;
    char *args[] = {"/usr/bin/log", "stream", "--style", "compact", "--predicate", CC_PREDICATE, NULL};
    int fds[2];
    if (pipe(fds) != 0) return NULL;
    posix_spawn_file_actions_t fa;
    posix_spawn_file_actions_init(&fa);
    posix_spawn_file_actions_adddup2(&fa, fds[1], 1);
    posix_spawn_file_actions_addopen(&fa, 2, "/dev/null", O_WRONLY, 0);
    posix_spawn_file_actions_addclose(&fa, fds[0]);
    if (posix_spawn(&log_pid, args[0], &fa, NULL, args, NULL) != 0) { log_pid = 0; return NULL; }
    posix_spawn_file_actions_destroy(&fa);
    close(fds[1]);
    FILE *in = fdopen(fds[0], "r");
    char line[8192], apps[1024];
    while (in && fgets(line, sizeof line, in)) {
        if (!strstr(line, "Active activity attributions changed")) continue;
        parse_cam_apps(line, apps, sizeof apps);
        apps_changed(apps);
    }
    return NULL;
}

/* The menu bar's latest list, from the last 30 minutes of the log, so the first events have names. */
static void seed_apps(void) {
    char cmd[600], line[8192], last[8192] = "";
    snprintf(cmd, sizeof cmd, "/usr/bin/log show --last 30m --style compact --predicate '%s' 2>/dev/null", CC_PREDICATE);
    FILE *p = popen(cmd, "r");
    if (!p) return;
    while (fgets(line, sizeof line, p)) if (strstr(line, "Active activity attributions changed")) snprintf(last, sizeof last, "%s", line);
    pclose(p);
    if (last[0]) parse_cam_apps(last, gapps, sizeof gapps);
}

static int stop_pipe[2];
static void on_stop_signal(int sig) { (void)sig; char c = 1; (void)!write(stop_pipe[1], &c, 1); }
static void *wait_stop(void *arg) {
    (void)arg;
    char c;
    if (read(stop_pipe[0], &c, 1) == 1) CFRunLoopStop(CFRunLoopGetMain());
    return NULL;
}

static int cmd_guard(int notify) {
    char path[1024];
    guard_path(path, sizeof path);
    guard_notify = notify;
    seed_apps();
    signal(SIGCHLD, SIG_IGN); /* profile loads run as children: no zombies */
    printf("kiyoctl guard: watching every camera, log %s (Ctrl-C to stop)\n", path);
    guard_append("guard-start", "kiyoctl " VERSION);
    guard_refresh(1);
    CMIOObjectPropertyAddress dl = {kCMIOHardwarePropertyDevices, kCMIOObjectPropertyScopeGlobal, kCMIOObjectPropertyElementMain};
    CMIOObjectAddPropertyListener(kCMIOObjectSystemObject, &dl, on_devices, NULL);
    pthread_t t1, t2;
    if (pipe(stop_pipe) == 0) {
        signal(SIGINT, on_stop_signal);
        signal(SIGTERM, on_stop_signal);
        pthread_create(&t2, NULL, wait_stop, NULL);
    }
    pthread_create(&t1, NULL, watch_apps, NULL);
    guard_extras_start();
    CFRunLoopRun();
    guard_append("guard-stop", "");
    if (log_pid > 0) kill(log_pid, SIGTERM);
    return 0;
}

/* ---------- privacy: the kill switch ---------- */

#define KIYO_PRO_UID "6B1E5C0A-4C5B-4C0E-9B0A-4B49594F0001"
/* UVC camera terminal privacy shutter (CT_PRIVACY_CONTROL). Kept out of CONTROLS so save/load never touch it. */
static const Control PRIVACY_CTL = {"privacy", UNIT_CAMERA, 0x11, 1, 0, "1 shutter closed"};

static int cmio_ids(CMIOObjectID obj, CMIOObjectPropertySelector sel, CMIOObjectID *out, int max) {
    CMIOObjectPropertyAddress a = {sel, kCMIOObjectPropertyScopeGlobal, kCMIOObjectPropertyElementMain};
    UInt32 size = 0, used = 0;
    if (CMIOObjectGetPropertyDataSize(obj, &a, 0, NULL, &size) != 0 || !size) return 0;
    if (size > (UInt32)max * (UInt32)sizeof *out) size = (UInt32)max * (UInt32)sizeof *out;
    if (CMIOObjectGetPropertyData(obj, &a, 0, NULL, size, &used, out) != 0) return 0;
    return (int)(used / sizeof *out);
}

/* The Kiyo Pro virtual camera's stream, or 0 when it is not installed. */
static CMIOObjectID kiyo_pro_stream(void) {
    CMIOObjectID devs[64], st[4];
    int n = cmio_ids(kCMIOObjectSystemObject, kCMIOHardwarePropertyDevices, devs, 64);
    for (int i = 0; i < n; i++) {
        char uid[128];
        cmio_string(devs[i], kCMIODevicePropertyDeviceUID, uid, sizeof uid);
        if (strcmp(uid, KIYO_PRO_UID)) continue;
        return cmio_ids(devs[i], kCMIODevicePropertyStreams, st, 4) > 0 ? st[0] : 0;
    }
    return 0;
}

static const CMIOObjectPropertyAddress KPV = {0x6b707620 /* 'kpv ' */, kCMIOObjectPropertyScopeGlobal, kCMIOObjectPropertyElementMain};

/* "on", "off", or "missing" (no Kiyo Pro camera, or one from before 0.4). */
static const char *virtual_privacy(CMIOObjectID st) {
    CMIOObjectPropertyAddress a = KPV;
    CFStringRef s = NULL;
    UInt32 used = 0;
    if (!st || !CMIOObjectHasProperty(st, &a)) return "missing";
    if (CMIOObjectGetPropertyData(st, &a, 0, NULL, sizeof s, &used, &s) != 0 || !s) return "missing";
    int on = CFStringCompare(s, CFSTR("on"), 0) == kCFCompareEqualTo;
    CFRelease(s);
    return on ? "on" : "off";
}

/* Wait (up to 2 s) until the camera reports the new state: proof it took effect, not just that we asked. */
static const char *set_virtual_privacy(int on) {
    CMIOObjectID st = kiyo_pro_stream();
    CMIOObjectPropertyAddress a = KPV;
    if (!st || !CMIOObjectHasProperty(st, &a)) return "missing";
    CFStringRef v = on ? CFSTR("on") : CFSTR("off");
    if (CMIOObjectSetPropertyData(st, &a, 0, NULL, sizeof v, &v) != 0) return "refused";
    for (int i = 0; i < 40; i++) {
        if (!strcmp(virtual_privacy(st), on ? "on" : "off")) return on ? "on" : "off";
        pause_ms(50);
    }
    return "no-answer";
}

static int cmd_privacy(int argc, char **argv) {
    const char *arg = argc > 0 ? argv[0] : "status", *via = "cli";
    for (int i = 1; i + 1 < argc; i++) if (!strcmp(argv[i], "--via")) via = argv[i + 1];
    int on;
    if (!strcmp(arg, "on")) on = 1;
    else if (!strcmp(arg, "off")) on = 0;
    else if (!strcmp(arg, "toggle")) on = strcmp(virtual_privacy(kiyo_pro_stream()), "on") != 0;
    else if (!strcmp(arg, "status")) {
        const char *v = virtual_privacy(kiyo_pro_stream());
        printf("%s\n", !strcmp(v, "missing") ? "Kiyo Pro camera not found (install Kiyo Studio 0.4)" : v);
        return !strcmp(v, "missing") ? 1 : 0;
    } else { fprintf(stderr, "kiyoctl: privacy takes on, off, toggle or status\n"); return 2; }

    const char *vr = set_virtual_privacy(on);
    /* The real camera's own privacy shutter, where it has one (most webcams, the Kiyo included, do not). */
    Camera cams[16];
    int n = find_cameras(cams, 16), uvc = 0;
    for (int i = 0; i < n; i++) {
        long v = on;
        if (uvc_request(&cams[i], &PRIVACY_CTL, SET_CUR, &v)) uvc++;
    }
    char detail[200];
    snprintf(detail, sizeof detail, "kiyo-pro=%s; uvc-shutters=%d; via=%s", vr, uvc, via);
    guard_append(on ? "privacy-on" : "privacy-off", detail);
    if (strcmp(vr, on ? "on" : "off")) {
        fprintf(stderr, "kiyoctl: the Kiyo Pro camera did not switch (%s)%s\n", vr,
                !strcmp(vr, "missing") ? ": install Kiyo Studio 0.4" : "");
        return 1;
    }
    printf("Kiyo Pro camera is %s\n", on ? "OFF: apps get a black \"Camera off\" picture; the real camera is closed" : "ON");
    return 0;
}

/* ---------- allow-list: which apps may use the Kiyo Pro camera ---------- */

static const CMIOObjectPropertyAddress KAL = {0x6b616c20 /* 'kal ' */, kCMIOObjectPropertyScopeGlobal, kCMIOObjectPropertyElementMain};
static const CMIOObjectPropertyAddress KDN = {0x6b646e20 /* 'kdn ' */, kCMIOObjectPropertyScopeGlobal, kCMIOObjectPropertyElementMain};

/* A string property of the Kiyo Pro stream. 0 when the camera (or this property) is missing. */
static int stream_get(CMIOObjectID st, CMIOObjectPropertyAddress a, char *out, size_t n) {
    CFStringRef s = NULL;
    UInt32 used = 0;
    out[0] = 0;
    if (!st || !CMIOObjectHasProperty(st, &a)) return 0;
    if (CMIOObjectGetPropertyData(st, &a, 0, NULL, sizeof s, &used, &s) != 0 || !s) return 0;
    CFStringGetCString(s, out, (CFIndex)n, kCFStringEncodingUTF8);
    CFRelease(s);
    return 1;
}

/* A code-signing ID: letters, digits, '.', '_', '-'. */
static int valid_id(const char *s) {
    size_t n = strlen(s);
    if (!n || n > 200) return 0;
    for (; *s; s++) if (!isalnum((unsigned char)*s) && !strchr("._-", *s)) return 0;
    return 1;
}

static int cmd_allow(int argc, char **argv) {
    const char *sub = argc > 0 ? argv[0] : "list", *id = argc > 1 ? argv[1] : "";
    int add = !strcmp(sub, "add"), rm = !strcmp(sub, "remove"), off = !strcmp(sub, "off");
    if (!add && !rm && !off && strcmp(sub, "list")) { fprintf(stderr, "kiyoctl: allow takes list, add <id>, remove <id> or off\n"); return 2; }
    if ((add || rm) && !valid_id(id)) { fprintf(stderr, "kiyoctl: '%s' is not an app ID (like com.google.Chrome)\n", id); return 2; }
    CMIOObjectID st = kiyo_pro_stream();
    char cur[4096], last[300], next[4096] = "";
    if (!stream_get(st, KAL, cur, sizeof cur)) { fprintf(stderr, "kiyoctl: Kiyo Pro camera not found (install Kiyo Studio 0.4)\n"); return 1; }
    if (!strcmp(sub, "list")) {
        stream_get(st, KDN, last, sizeof last);
        if (!cur[0]) printf("allow-list off: every app may use the Kiyo Pro camera\n");
        else for (char *t = strtok(cur, ","); t; t = strtok(NULL, ",")) printf("%s\n", t);
        if (last[0]) printf("last refused: %s (count, app)\n", last);
        return 0;
    }
    if (!off) {
        int had = 0;
        for (char *t = strtok(cur, ","); t; t = strtok(NULL, ",")) {
            if (!strcmp(t, id)) { had = 1; if (rm) continue; }
            size_t l = strlen(next);
            snprintf(next + l, sizeof next - l, "%s%s", l ? "," : "", t);
        }
        if (add && !had) { size_t l = strlen(next); snprintf(next + l, sizeof next - l, "%s%s", l ? "," : "", id); }
    }
    CFStringRef v = CFStringCreateWithCString(NULL, next, kCFStringEncodingUTF8);
    CMIOObjectPropertyAddress a = KAL;
    OSStatus e = CMIOObjectSetPropertyData(st, &a, 0, NULL, sizeof v, &v);
    CFRelease(v);
    int took = 0;
    for (int i = 0; e == 0 && i < 20 && !took; i++) { if (stream_get(st, KAL, cur, sizeof cur) && !strcmp(cur, next)) took = 1; else pause_ms(50); }
    char detail[4200];
    snprintf(detail, sizeof detail, "list=%s; took=%s; via=cli", next[0] ? next : "off", took ? "yes" : "no");
    guard_append("allow-list", detail);
    if (!took) { fprintf(stderr, "kiyoctl: the Kiyo Pro camera did not take the new list\n"); return 1; }
    if (next[0]) printf("only these apps (and Kiyo Studio) may use the Kiyo Pro camera: %s\n", next);
    else printf("allow-list off: every app may use the Kiyo Pro camera\n");
    return 0;
}

/* ---------- guard extras: bypass warning, refused apps, setting changes, per-app profiles ---------- */

/* Bypass: the real Kiyo runs while the Kiyo Pro camera does not (or is switched off), so some app
 * opened the real camera directly and the kill switch and allow-list do not cover it. */
static int bypassing;
static void bypass_check(void *ctx) {
    (void)ctx;
    char pv[16], real[128] = "";
    snprintf(pv, sizeof pv, "%s", virtual_privacy(kiyo_pro_stream()));
    int pro = 0;
    pthread_mutex_lock(&cams_lock);
    for (int i = 0; i < ngcams; i++) {
        UInt32 r = cmio_running(gcams[i].id);
        if (!strcmp(gcams[i].uid, KIYO_PRO_UID)) pro = r != 0;
        else if (r && strstr(gcams[i].name, "Kiyo")) snprintf(real, sizeof real, "%s", gcams[i].name);
    }
    pthread_mutex_unlock(&cams_lock);
    int by = real[0] && (!pro || !strcmp(pv, "on"));
    if (by == bypassing) return;
    bypassing = by;
    char d[1300], msg[400];
    snprintf(d, sizeof d, "camera=%s; kiyo-pro=%s; privacy=%s; apps=%s", by ? real : "-", pro ? "running" : "idle", pv, gapps);
    guard_append(by ? "bypass" : "bypass-end", d);
    if (by) {
        snprintf(msg, sizeof msg, "%s uses %s directly: it skips your kill switch and allow-list", gapps, real);
        guard_alert(msg);
    }
}
/* Give the Kiyo Pro camera a moment to open or close the real one first. */
static void bypass_soon(void) {
    dispatch_after_f(dispatch_time(DISPATCH_TIME_NOW, 1500 * NSEC_PER_MSEC), dispatch_get_main_queue(), NULL, bypass_check);
}

static char kdn_last[300], kpv_last[16];
static OSStatus on_kiyo_prop(CMIOObjectID id, UInt32 na, const CMIOObjectPropertyAddress *addr, void *ctx) {
    (void)ctx;
    for (UInt32 k = 0; k < na; k++) {
        char v[4096], d[4200], msg[400];
        if (addr[k].mSelector == KPV.mSelector) {
            bypass_soon();
            if (stream_get(id, KPV, v, sizeof v) && v[0] && strcmp(v, kpv_last)) {
                snprintf(kpv_last, sizeof kpv_last, "%s", v);
                snprintf(d, sizeof d, "state=%s", v); /* logs every change, by kiyoctl or anything else */
                guard_append("kill-switch-changed", d);
            }
        }
        if (addr[k].mSelector == KDN.mSelector && stream_get(id, KDN, v, sizeof v) && v[0] && strcmp(v, kdn_last)) {
            snprintf(kdn_last, sizeof kdn_last, "%s", v);
            const char *app = strchr(v, ' ') ? strchr(v, ' ') + 1 : v;
            snprintf(d, sizeof d, "app=%s; refused=%.*s", app, (int)strcspn(v, " "), v);
            guard_append("app-blocked", d);
            snprintf(msg, sizeof msg, "%s was refused the Kiyo Pro camera (not on your allow-list)", app);
            guard_alert(msg);
        }
        if (addr[k].mSelector == KAL.mSelector && stream_get(id, KAL, v, sizeof v)) {
            snprintf(d, sizeof d, "list=%s", v[0] ? v : "off"); /* logs every change, by kiyoctl or anything else */
            guard_append("allow-list-changed", d);
        }
    }
    return 0;
}

/* Listen to the Kiyo Pro camera's switch, allow-list and refusals (again after a reinstall). */
static void kiyo_listen(void) {
    static CMIOObjectID listening;
    CMIOObjectID st = kiyo_pro_stream();
    if (!st || st == listening) return;
    listening = st;
    const CMIOObjectPropertyAddress *props[] = {&KPV, &KAL, &KDN};
    for (int i = 0; i < 3; i++) {
        CMIOObjectPropertyAddress a = *props[i];
        if (CMIOObjectHasProperty(st, &a)) CMIOObjectAddPropertyListener(st, &a, on_kiyo_prop, NULL);
    }
    stream_get(st, KDN, kdn_last, sizeof kdn_last); /* an old refusal is not news */
    stream_get(st, KPV, kpv_last, sizeof kpv_last); /* nor the switch as it stands now */
}

/* Settings: kiyoctl cannot tell who changed one, only that it changed. Values an auto mode drives are skipped. */
static volatile time_t quiet_until; /* our own profile load is not news either */
static int auto_driven(const char *name, const long *cur, const int *ok) {
    long af = 0, ae = 0, awb = 0;
    for (int c = 0; c < NCONTROLS; c++) {
        if (!ok[c]) continue;
        if (!strcmp(CONTROLS[c].name, "auto-focus")) af = cur[c];
        if (!strcmp(CONTROLS[c].name, "auto-exposure-mode")) ae = cur[c];
        if (!strcmp(CONTROLS[c].name, "auto-white-balance-temp")) awb = cur[c];
    }
    return (!strcmp(name, "focus-abs") && af == 1) || (!strcmp(name, "exposure-time-abs") && ae != 1) ||
           (!strcmp(name, "gain") && ae != 1) || (!strcmp(name, "white-balance-temp") && awb == 1);
}
static void *watch_settings(void *arg) {
    (void)arg;
    long last[NCONTROLS];
    int had[NCONTROLS], have = 0;
    for (;;) {
        Camera cams[16];
        int n = find_cameras(cams, 16);
        const Camera *k = NULL;
        for (int i = 0; i < n && !k; i++) if (is_kiyo(&cams[i])) k = &cams[i];
        if (k) {
            long cur[NCONTROLS];
            int ok[NCONTROLS];
            char d[1500] = "";
            for (int c = 0; c < NCONTROLS; c++) ok[c] = get(k, CONTROLS[c].name, GET_CUR, &cur[c]);
            for (int c = 0; have && time(NULL) >= quiet_until && c < NCONTROLS; c++) {
                if (!ok[c] || !had[c] || cur[c] == last[c] || auto_driven(CONTROLS[c].name, cur, ok)) continue;
                size_t l = strlen(d);
                snprintf(d + l, sizeof d - l, "%s%s %ld->%ld", l ? "; " : "", CONTROLS[c].name, last[c], cur[c]);
            }
            if (d[0]) {
                guard_append("setting-changed", d);
                char msg[300];
                snprintf(msg, sizeof msg, "%s settings changed (%.150s). To put yours back: kiyoctl load", k->name, d);
                guard_alert(msg);
            }
            memcpy(last, cur, sizeof last);
            memcpy(had, ok, sizeof had);
            have = 1;
        } else have = 0;
        for (int i = 0; i < n; i++) (*cams[i].intf)->Release(cams[i].intf);
        sleep(3);
    }
    return NULL;
}

/* An app started using a camera: if ~/.kiyoctl.d/<app id> exists, load it. */
static void profile_hook(const char *app) {
    const char *home = getenv("HOME");
    char path[1024], self[4096], d[1300];
    uint32_t n = sizeof self;
    if (!home || !app[0] || app[0] == '.' || strchr(app, '/')) return;
    snprintf(path, sizeof path, "%s/.kiyoctl.d/%s", home, app);
    if (access(path, R_OK) != 0 || _NSGetExecutablePath(self, &n) != 0) return;
    quiet_until = time(NULL) + 15;
    pid_t p = fork();
    if (p == 0) {
        int nul = open("/dev/null", O_WRONLY);
        if (nul >= 0) { dup2(nul, 1); dup2(nul, 2); }
        execl(self, self, "load", path, (char *)NULL);
        _exit(127);
    }
    snprintf(d, sizeof d, "app=%s; file=%s; started=%s", app, path, p > 0 ? "yes" : "no");
    guard_append("profile-loaded", d);
}

static void guard_extras_start(void) {
    pthread_t t;
    kiyo_listen();
    bypass_soon();
    pthread_create(&t, NULL, watch_settings, NULL);
}

/* 0.4 Guard G6/G7/C2: check the installed Kiyo Studio and its camera, the way they check themselves:
 * strict signature, Apple-issued chain, one Team ID on both (read from the signatures, never stored here),
 * and no network entitlement on either. */
static int sig_report(const char *label, const char *path, char *team, size_t tn) {
    CFURLRef url = CFURLCreateFromFileSystemRepresentation(NULL, (const UInt8 *)path, (CFIndex)strlen(path), true);
    SecStaticCodeRef code = NULL;
    OSStatus st = url ? SecStaticCodeCreateWithPath(url, kSecCSDefaultFlags, &code) : -1;
    if (url) CFRelease(url);
    team[0] = 0;
    if (st != errSecSuccess) { printf("%-7s %s: missing\n", label, path); return 0; }
    SecRequirementRef req = NULL;
    SecRequirementCreateWithString(CFSTR("anchor apple generic"), kSecCSDefaultFlags, &req);
    st = SecStaticCodeCheckValidity(code, kSecCSStrictValidate | kSecCSCheckAllArchitectures | kSecCSCheckNestedCode, req);
    if (req) CFRelease(req);
    CFDictionaryRef info = NULL;
    SecCodeCopySigningInformation(code, kSecCSSigningInformation, &info);
    int net = 0, sandbox = 0;
    if (info) {
        CFStringRef t = CFDictionaryGetValue(info, kSecCodeInfoTeamIdentifier);
        if (t) CFStringGetCString(t, team, (CFIndex)tn, kCFStringEncodingUTF8);
        CFDictionaryRef ent = CFDictionaryGetValue(info, kSecCodeInfoEntitlementsDict);
        if (ent) {
            CFIndex n = CFDictionaryGetCount(ent);
            const void **keys = calloc((size_t)n + 1, sizeof *keys);
            CFDictionaryGetKeysAndValues(ent, keys, NULL);
            for (CFIndex i = 0; i < n; i++) {
                char k[128];
                if (!CFStringGetCString(keys[i], k, sizeof k, kCFStringEncodingUTF8)) continue;
                if (!strncmp(k, "com.apple.security.network", 26)) net = 1;
                if (!strcmp(k, "com.apple.security.app-sandbox")) sandbox = 1;
            }
            free(keys);
        }
        CFRelease(info);
    }
    CFRelease(code);
    printf("%-7s %s\n        signature: %s; team: %s; network entitlement: %s; sandbox: %s\n", label, path,
           st == errSecSuccess ? "ok" : "FAILED", team[0] ? team : "none", net ? "YES" : "none", sandbox ? "yes" : "no");
    return st == errSecSuccess && team[0] && !net;
}

static int cmd_guard_selftest(const char *app) {
    char ext[PATH_MAX], t1[32], t2[32];
    if (!app) app = "/Applications/KiyoDriver.app";
    snprintf(ext, sizeof ext, "%s/Contents/Library/SystemExtensions/io.github.kiyoctl.KiyoDriver.Camera.systemextension", app);
    int a = sig_report("app", app, t1, sizeof t1);
    int b = sig_report("camera", ext, t2, sizeof t2);
    int same = t1[0] && !strcmp(t1, t2);
    printf("same signer on both: %s\n", same ? "yes" : "NO");
    int ok = a && b && same;
    printf("selftest: %s\n", ok ? "ok" : "FAILED");
    char d[PATH_MAX + 64];
    snprintf(d, sizeof d, "result=%s; app=%s", ok ? "ok" : "failed", app);
    guard_append("selftest", d);
    return ok ? 0 : 1;
}

/* 0.4 C3: check an installed Kiyo Studio against a release's SHA256SUMS. Lines are "<sha256>  <path>"; only
 * paths inside KiyoDriver.app/ are checked (the zip line is for the download itself). A file the list does
 * not name is not seen here; `kiyoctl guard selftest` (the code signature) covers that. */
static int file_sha256_hex(const char *path, char out[65]) {
    FILE *f = fopen(path, "rb");
    if (!f) return 0;
    CC_SHA256_CTX c;
    CC_SHA256_Init(&c);
    unsigned char buf[65536], d[CC_SHA256_DIGEST_LENGTH];
    size_t r;
    while ((r = fread(buf, 1, sizeof buf, f)) > 0) CC_SHA256_Update(&c, buf, (CC_LONG)r);
    int err = ferror(f);
    fclose(f);
    if (err) return 0;
    CC_SHA256_Final(d, &c);
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) snprintf(out + 2 * i, 3, "%02x", d[i]);
    return 1;
}

static int cmd_verify(int argc, char **argv) {
    if (argc < 1) { fprintf(stderr, "kiyoctl: verify takes: <SHA256SUMS> [app]\n"); return 2; }
    const char *sums = argv[0], *app = argc > 1 ? argv[1] : "/Applications/KiyoDriver.app";
    FILE *f = fopen(sums, "r");
    if (!f) { fprintf(stderr, "kiyoctl: cannot read %s\n", sums); return 2; }
    const char *pre = "KiyoDriver.app/";
    char line[PATH_MAX + 128];
    int checked = 0, bad = 0, ln = 0;
    while (fgets(line, sizeof line, f)) {
        ln++;
        line[strcspn(line, "\r\n")] = 0;
        if (!line[0]) continue;
        char *name = line + 64;
        int hex = strlen(line) > 66 && name[0] == ' ' && (name[1] == ' ' || name[1] == '*');
        for (int i = 0; hex && i < 64; i++) if (!isxdigit((unsigned char)line[i])) hex = 0;
        if (!hex) { fprintf(stderr, "kiyoctl: %s line %d is not \"<sha256>  <file>\"\n", sums, ln); fclose(f); return 2; }
        *name = 0;
        name += 2;
        if (strncmp(name, pre, strlen(pre)) || strstr(name, "/../")) continue;
        char path[PATH_MAX], got[65];
        snprintf(path, sizeof path, "%s/%s", app, name + strlen(pre));
        checked++;
        if (!file_sha256_hex(path, got)) { printf("MISSING  %s\n", name); bad++; }
        else if (strcasecmp(got, line)) { printf("CHANGED  %s\n", name); bad++; }
    }
    fclose(f);
    if (!checked) { fprintf(stderr, "kiyoctl: %s lists no KiyoDriver.app files\n", sums); return 2; }
    int ok = !bad;
    printf("verify: %d files, %d changed or missing: %s\n", checked, bad, ok ? "ok" : "FAILED");
    char d[PATH_MAX + 64];
    snprintf(d, sizeof d, "result=%s; files=%d; bad=%d; app=%s", ok ? "ok" : "failed", checked, bad, app);
    guard_append("verify", d);
    return ok ? 0 : 1;
}

static int cmd_guard_main(int argc, char **argv) {
    const char *sub = argc > 0 ? argv[0] : NULL;
    if (!sub || !strcmp(sub, "--notify")) return cmd_guard(sub != NULL);
    if (!strcmp(sub, "verify")) return cmd_guard_verify();
    if (!strcmp(sub, "log")) return cmd_guard_log(argc > 1 ? argv[1] : NULL);
    if (!strcmp(sub, "selftest")) return cmd_guard_selftest(argc > 1 ? argv[1] : NULL);
    if (!strcmp(sub, "note") && argc > 1) return guard_append("note", argv[1]) ? 0 : 1; /* used by tests */
    fprintf(stderr, "kiyoctl: guard takes: (nothing), --notify, verify, log [n], selftest [app]\n");
    return 2;
}


/* GAMER mode. The app does the work (it sees which app is in front); kiyoctl flips the switch
   through ~/.kiyo-gamer plus a notification, reads the app's status file, and replays the journal
   if the app died while background apps were lowered. Needs no camera, no admin rights. */
static void gamer_print_file(const char *name, int full) {
    char path[1024], line[512];
    gamer_home_path(path, sizeof path, name);
    FILE *f = fopen(path, "r");
    if (!f) { printf("GAMER: %s (Kiyo Studio is not running)\n", "no status"); return; }
    while (fgets(line, sizeof line, f)) {
        if (!full && strncmp(line, "state ", 6) && strncmp(line, "lowered ", 8) && strncmp(line, "game ", 5)) continue;
        fputs(line, stdout);
    }
    fclose(f);
}

static int cmd_gamer(int argc, char **argv) {
    const char *sub = argc > 0 ? argv[0] : "status";
    char path[1024];
    if (!strcmp(sub, "on") || !strcmp(sub, "off")) {
        gamer_home_path(path, sizeof path, GAMER_STATE);
        int fd = open(path, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW, 0600);
        if (fd < 0) { perror("kiyoctl: gamer"); return 1; }
        if (write(fd, sub, strlen(sub)) < 0 || write(fd, "\n", 1) < 0) { close(fd); perror("kiyoctl: gamer"); return 1; }
        close(fd);
        CFStringRef msg = CFStringCreateWithCString(NULL, sub, kCFStringEncodingUTF8);
        CFNotificationCenterPostNotification(CFNotificationCenterGetDistributedCenter(), CFSTR(GAMER_NOTE), msg, NULL, true);
        CFRelease(msg);
        if (!strcmp(sub, "off")) { /* the app restores too; this covers an app that is not running */
            gamer_home_path(path, sizeof path, GAMER_JOURNAL);
            int r = gamer_replay(path);
            if (r > 0) printf("restored %d app%s from the journal\n", r, r == 1 ? "" : "s");
        }
        printf("GAMER: %s\n", !strcmp(sub, "on") ? "ON" : "OFF");
        return 0;
    }
    if (!strcmp(sub, "status")) { gamer_print_file(GAMER_STATUS, 0); return 0; }
    if (!strcmp(sub, "stats")) { gamer_print_file(GAMER_STATUS, 1); return 0; }
    if (!strcmp(sub, "restore")) {
        gamer_home_path(path, sizeof path, GAMER_JOURNAL);
        int r = gamer_replay(path);
        printf("restored %d app%s\n", r < 0 ? 0 : r, r == 1 ? "" : "s");
        return 0;
    }
    fprintf(stderr, "usage: kiyoctl gamer on|off|status|restore|stats\n");
    return 2;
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
        "  kiyoctl straight [n]         Kiyo: kick the lens to 232, set n (197), check the 3x3 sharpness\n"
        "                               grid is even, retry up to 6 times, save n to the profile\n"
        "      --check                  only measure: say if the lens sits straight or crooked\n"
        "      --hold <s>               then watch for s seconds and report how it held\n"
        "      --roi l,t,r,b            measure only this part of the picture (fractions), e.g. the\n"
        "                               filmed screen; saved in the profile as straight-roi\n"
        "      --min <n>                softest zone must be at least n (default 20)\n"
        "  kiyoctl info                 model, USB speed, firmware, what this camera can do\n"
        "  kiyoctl models               the Razer models kiyoctl knows and what each can do\n"
        "  kiyoctl pantilt [p t|center] move the picture inside a zoomed-in view (arc seconds)\n"
        "  kiyoctl fov [wide|medium|narrow]  field of view: zoom 100, 140 or 200, with degrees; on a Kiyo Pro\n"
        "                               the lens itself: 103, 90 or 80 degrees\n"
        "  kiyoctl zoom-preset <1-5> [save]  save or recall zoom + pan/tilt (in the profile); also: list\n"
        "  kiyoctl razer <setting> <v>  Kiyo Pro: fov wide|medium|narrow, hdr on|off, hdr-mode dark|bright,\n"
        "                               af responsive|passive. Kiyo Pro Ultra: mirror, denoise-3d, denoise-2d,\n"
        "                               metering, ev, iso, shutter, face-focus, tracking, lens-correction.\n"
        "                               Both: save-to-camera --yes (settings memory, never firmware)\n"
        "                               --bytes [--pro] <setting> <v>: print the command, send nothing\n"
        "  kiyoctl autoexpose [--wait ms]  one-shot exposure: meter once, then hold it (no pumping)\n"
        "  kiyoctl autowb [--wait ms]   one-shot white balance: meter once, then hold the colour\n"
        "  kiyoctl preset screen [save|fresh]  filming a monitor: short manual exposure, no glow;\n"
        "                               save keeps the focus autofocus found, later runs put it back\n"
        "  kiyoctl preset default       everything back to the camera's defaults\n"
        "  kiyoctl save [file]          write the current settings (default ~/.kiyoctl)\n"
        "  kiyoctl load [file]          put saved settings back, e.g. after a replug\n"
        "  kiyoctl watch [file]         stay running and load them every time the camera is plugged in\n"
        "  kiyoctl guard [--notify]     stay running and log every camera that turns on or off, which\n"
        "                               app uses it, and cameras plugged in or out (~/.kiyoctl-guard.log)\n"
        "  kiyoctl guard verify         check that no line of the guard log was changed or removed\n"
        "  kiyoctl guard log [n]        print the guard log (last n lines)\n"
        "  kiyoctl guard selftest [app] check Kiyo Studio's and the camera's signature, signer and network\n"
        "  kiyoctl privacy on|off       kill switch: the Kiyo Pro camera sends a black \"Camera off\"\n"
        "                               picture and closes the real camera (also: toggle, status)\n"
        "  kiyoctl allow [list]         which apps may use the Kiyo Pro camera (default: every app)\n"
        "  kiyoctl allow add|remove <id>  e.g. com.google.Chrome; others are refused the camera\n"
        "  kiyoctl allow off            every app may use it again\n"
        "  kiyoctl verify <SHA256SUMS> [app]  check the installed Kiyo Studio against a release's hashes\n"
        "  kiyoctl gamer on|off         GAMER: Kiyo Studio lowers background apps while a game runs\n"
        "  kiyoctl gamer status|stats   state, apps lowered now, sweep times (from Kiyo Studio)\n"
        "  kiyoctl gamer restore        put back every app a crashed Kiyo Studio left lowered\n\n"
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

    if (!strcmp(cmd, "guard")) return cmd_guard_main(argc - a, argv + a); /* every camera, through CoreMediaIO */
    if (!strcmp(cmd, "privacy")) return cmd_privacy(argc - a, argv + a);
    if (!strcmp(cmd, "allow")) return cmd_allow(argc - a, argv + a);
    if (!strcmp(cmd, "verify")) return cmd_verify(argc - a, argv + a);
    if (!strcmp(cmd, "gamer")) return cmd_gamer(argc - a, argv + a);

    if (!strcmp(cmd, "models")) return cmd_models();
    if (!strcmp(cmd, "razer") && a < argc && !strcmp(argv[a], "--bytes")) {
        int pro = a + 1 < argc && !strcmp(argv[a + 1], "--pro"), b = a + 1 + pro;
        return cmd_razer_bytes(pro, b < argc ? argv[b] : NULL, b + 1 < argc ? argv[b + 1] : NULL);
    }

    Camera cams[16];
    int n = find_cameras(cams, 16);
    if (!strcmp(cmd, "list")) return cmd_list(cams, n);
    if (!strcmp(cmd, "watch")) { /* works with the camera unplugged too */
        unsigned v = RAZER_VID, p = KIYO_PID;
        if (pick && strchr(pick, ':')) kiyo_parse_vidpid(pick, &v, &p);
        else if (pick && atoi(pick) >= 0 && atoi(pick) < n) { v = (unsigned)cams[atoi(pick)].vid; p = (unsigned)cams[atoi(pick)].pid; }
        return cmd_watch((int)v, (int)p, a < argc ? argv[a] : NULL);
    }
    if (!n) { fprintf(stderr, "kiyoctl: no UVC camera found. Is it plugged in?\n"); return 1; }

    const Camera *cam = NULL;
    if (pick && strchr(pick, ':')) {
        unsigned v = 0, p = 0;
        kiyo_parse_vidpid(pick, &v, &p);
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
    if (!strcmp(cmd, "focus") && x) return cmd_focus(cam, x, y && !strcmp(y, "--force"));
    if (!strcmp(cmd, "straight")) return cmd_straight(cam, argc - a, argv + a);
    if (!strcmp(cmd, "autofocus")) {
        char sh[4 * PATH_MAX + 64], def[4 * PATH_MAX + 80];
        sharp_cmd(sh, sizeof sh);
        snprintf(def, sizeof def, "%s %04x:%04x", sh, cam->vid, cam->pid);
        return cmd_autofocus(cam, x && !strcmp(x, "--score") && y ? y : def);
    }
    if (!strcmp(cmd, "preset") && x) return cmd_preset(cam, x, y);
    if (!strcmp(cmd, "autoexpose")) return cmd_autolock(cam, 0, argc - a, argv + a);
    if (!strcmp(cmd, "autowb")) return cmd_autolock(cam, 1, argc - a, argv + a);
    if (!strcmp(cmd, "info")) return cmd_info(cam);
    if (!strcmp(cmd, "pantilt")) return cmd_pantilt(cam, x, y);
    if (!strcmp(cmd, "fov")) return cmd_fov(cam, x);
    if (!strcmp(cmd, "zoom-preset")) return cmd_zoom_preset(cam, argc - a, argv + a);
    if (!strcmp(cmd, "razer")) return cmd_razer(cam, x, y);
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
            if (!strcmp(x, "focus-abs") && in_tilt(cam, v)) tilt_warning(v); /* raw set: warn, still do it */
        }
        return set(cam, x, v, 0) ? 0 : 1;
    }
    usage();
    return 2;
}
