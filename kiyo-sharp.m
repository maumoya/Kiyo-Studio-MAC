/*
 * kiyo-sharp - print how sharp a camera's picture is right now (bigger = sharper).
 *
 * `kiyoctl autofocus` runs this at each focus stop and keeps the sharpest one.
 * It reads 6 frames (after 6 to settle), measures edge strength in the middle of the picture, leaving out glare
 * (blown-out spots: lamps, windows, reflections), whose rim does not follow focus, and prints the median. See sharp.h.
 * Frames stay in memory: nothing is saved, nothing leaves the machine.
 *
 *   kiyo-sharp [vid:pid]     print one number
 *   kiyo-sharp --grid [seconds] [--roi l,t,r,b] [vid:pid]
 *                            keep the camera open and print, twice a second, a time in ms and
 *                            9 numbers: sharpness of a 3x3 grid, left to right, top to bottom
 *                            (99th percentile of the edge strength in each zone, 0 to 255).
 *                            --roi grids only that part of the picture (fractions 0 to 1), e.g.
 *                            the filmed screen, so blank wall or desk does not count as soft.
 *                            `kiyoctl straight` reads this to see if the lens sits straight.
 *   kiyo-sharp --check       say whether this program may use the camera (never asks)
 *
 * Copyright (c) 2026 Mauricio Alonso Moya Tapia. MIT License, see LICENSE.
 */
#import <AVFoundation/AVFoundation.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#include <signal.h>
#include <sys/time.h>
#include "parse.h"
#include "sharp.h"

@interface Grabber : NSObject <AVCaptureVideoDataOutputSampleBufferDelegate>
@property int seen;
@property int grid;           /* 1: print the 3x3 grid instead of one number */
@property double lastPrint;
@property double best;        /* median of frames 7..12: one odd frame cannot win */
@property dispatch_semaphore_t done;
@end

/* The luma (Y) plane of a frame, locked for reading; unlock with CVPixelBufferUnlockBaseAddress. */
static const u8 *luma_of(CVPixelBufferRef px, long *w, long *h, long *row) {
    CVPixelBufferLockBaseAddress(px, kCVPixelBufferLock_ReadOnly);
    int planar = CVPixelBufferIsPlanar(px);
    *w = (long)(planar ? CVPixelBufferGetWidthOfPlane(px, 0) : CVPixelBufferGetWidth(px));
    *h = (long)(planar ? CVPixelBufferGetHeightOfPlane(px, 0) : CVPixelBufferGetHeight(px));
    *row = (long)(planar ? CVPixelBufferGetBytesPerRowOfPlane(px, 0) : CVPixelBufferGetBytesPerRow(px));
    return planar ? CVPixelBufferGetBaseAddressOfPlane(px, 0) : CVPixelBufferGetBaseAddress(px);
}

/* Mean squared Laplacian over the middle half of the picture, glare left out (sharp.h). */
static double frame_sharpness(CVPixelBufferRef px) {
    long w, h, row;
    const u8 *base = luma_of(px, &w, &h, &row);
    double s = sharpness_of(base, w, h, row);
    CVPixelBufferUnlockBaseAddress(px, kCVPixelBufferLock_ReadOnly);
    return s;
}

/* Sharpness of each zone of a 3x3 grid (sharp.h): the 99th percentile of |Laplacian|, capped at 255,
   glare left out. A lens that sits crooked in the Kiyo leaves one side soft, so one column drops. */
static double roi[4] = {0, 0, 1, 1}; /* the part of the picture to grid: left, top, right, bottom as fractions */
static int frame_grid(CVPixelBufferRef px, int out[9]) {
    long w, h, row;
    const u8 *base = luma_of(px, &w, &h, &row);
    int ok = grid_of(base, w, h, row, roi, out);
    CVPixelBufferUnlockBaseAddress(px, kCVPixelBufferLock_ReadOnly);
    return ok;
}

static double now_ms(void) {
    struct timeval tv;
    gettimeofday(&tv, NULL);
    return tv.tv_sec * 1000.0 + tv.tv_usec / 1000.0;
}

static int by_value(const void *a, const void *b) {
    double x = *(const double *)a, y = *(const double *)b;
    return (x > y) - (x < y);
}

@implementation Grabber {
    double scores[6];
}
- (void)captureOutput:(AVCaptureOutput *)o didOutputSampleBuffer:(CMSampleBufferRef)sb fromConnection:(AVCaptureConnection *)c {
    CVPixelBufferRef px = CMSampleBufferGetImageBuffer(sb);
    if (!px) return;
    self.seen++;
    if (self.grid) {
        double t = now_ms();
        if (self.seen <= 6 || t - self.lastPrint < 500) return;
        int z[9];
        if (!frame_grid(px, z)) return;
        self.lastPrint = t;
        printf("%.0f %d %d %d %d %d %d %d %d %d\n", t, z[0], z[1], z[2], z[3], z[4], z[5], z[6], z[7], z[8]);
        fflush(stdout);
        return;
    }
    if (self.seen <= 6) return; /* let exposure and the stream settle */
    if (self.seen > 12) return;
    scores[self.seen - 7] = frame_sharpness(px);
    if (self.seen == 12) {
        qsort(scores, 6, sizeof scores[0], by_value);
        self.best = (scores[2] + scores[3]) / 2;
        dispatch_semaphore_signal(self.done);
    }
}
@end

static AVCaptureDevice *find_device(const char *pick) {
    NSMutableArray *types = [NSMutableArray arrayWithObject:AVCaptureDeviceTypeBuiltInWideAngleCamera];
    if (@available(macOS 14.0, *)) [types addObject:AVCaptureDeviceTypeExternal];
    else {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        [types addObject:AVCaptureDeviceTypeExternalUnknown];
#pragma clang diagnostic pop
    }
    NSArray<AVCaptureDevice *> *all = [AVCaptureDeviceDiscoverySession discoverySessionWithDeviceTypes:types mediaType:AVMediaTypeVideo position:AVCaptureDevicePositionUnspecified].devices;
    unsigned v = 0x1532, p = 0x0E03;
    if (pick) kiyo_parse_vidpid(pick, &v, &p);
    /* macOS names a USB camera's model "UVC Camera VendorID_<decimal> ProductID_<decimal>". */
    NSString *want = [NSString stringWithFormat:@"VendorID_%u ProductID_%u", v, p];
    for (AVCaptureDevice *d in all) if ([d.modelID containsString:want]) return d;
    if (pick) return nil;
    for (AVCaptureDevice *d in all) if ([d.localizedName containsString:@"Kiyo"]) return d;
    return nil;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        const char *pick = argc > 1 ? argv[1] : NULL;
        int grid = 0;
        double grid_s = 0;
        if (pick && !strcmp(pick, "--grid")) {
            grid = 1;
            int a = 2;
            if (a < argc && !strchr(argv[a], ':') && strncmp(argv[a], "--", 2)) grid_s = atof(argv[a++]);
            if (a + 1 < argc && !strcmp(argv[a], "--roi")) {
                if (!kiyo_parse_roi(argv[a + 1], roi)) { fprintf(stderr, "kiyo-sharp: --roi takes left,top,right,bottom as fractions 0 to 1\n"); return 2; }
                a += 2;
            }
            pick = a < argc ? argv[a] : NULL;
        }
        AVAuthorizationStatus st = [AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeVideo];
        if (pick && !strcmp(pick, "--check")) {
            const char *words[] = {"not asked yet (the first real run will ask)", "restricted by this Mac's settings",
                                   "denied (System Settings > Privacy & Security > Camera)", "allowed"};
            printf("camera access: %s\n", st >= 0 && st <= 3 ? words[st] : "unknown");
            return st == AVAuthorizationStatusAuthorized ? 0 : 1;
        }
        if (st == AVAuthorizationStatusNotDetermined) {
            dispatch_semaphore_t ask = dispatch_semaphore_create(0);
            [AVCaptureDevice requestAccessForMediaType:AVMediaTypeVideo completionHandler:^(BOOL ok) { (void)ok; dispatch_semaphore_signal(ask); }];
            dispatch_semaphore_wait(ask, DISPATCH_TIME_FOREVER);
            st = [AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeVideo];
        }
        if (st != AVAuthorizationStatusAuthorized) {
            fprintf(stderr, "kiyo-sharp: no camera access. Allow your terminal in System Settings > Privacy & Security > Camera.\n");
            return 1;
        }
        AVCaptureDevice *dev = find_device(pick);
        if (!dev) { fprintf(stderr, "kiyo-sharp: camera not found\n"); return 1; }
        NSError *err = nil;
        AVCaptureDeviceInput *in = [AVCaptureDeviceInput deviceInputWithDevice:dev error:&err];
        if (!in) { fprintf(stderr, "kiyo-sharp: cannot open the camera: %s\n", err.localizedDescription.UTF8String); return 1; }
        AVCaptureSession *session = [AVCaptureSession new];
        AVCaptureVideoDataOutput *out = [AVCaptureVideoDataOutput new];
        out.videoSettings = @{(id)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)};
        out.alwaysDiscardsLateVideoFrames = YES;
        Grabber *g = [Grabber new];
        g.done = dispatch_semaphore_create(0);
        g.best = -1;
        g.grid = grid;
        signal(SIGPIPE, SIG_DFL); /* the reader went away: stop */
        [out setSampleBufferDelegate:g queue:dispatch_queue_create("kiyo-sharp", DISPATCH_QUEUE_SERIAL)];
        if (![session canAddInput:in] || ![session canAddOutput:out]) { fprintf(stderr, "kiyo-sharp: cannot start a capture\n"); return 1; }
        [session addInput:in];
        [session addOutput:out];
        [session startRunning];
        if (grid) { /* until the time is up, or until the reader closes the pipe */
            if (grid_s > 0) [NSThread sleepForTimeInterval:grid_s];
            else for (;;) [NSThread sleepForTimeInterval:3600];
            [session stopRunning];
            return g.seen > 6 ? 0 : 1;
        }
        long timed_out = dispatch_semaphore_wait(g.done, dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_SEC));
        [session stopRunning];
        if (timed_out || g.best < 0) { fprintf(stderr, "kiyo-sharp: no frames from the camera\n"); return 1; }
        printf("%.1f\n", g.best);
        return 0;
    }
}
