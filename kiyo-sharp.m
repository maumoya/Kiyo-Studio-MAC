/*
 * kiyo-sharp - print how sharp a camera's picture is right now (bigger = sharper).
 *
 * `kiyoctl autofocus` runs this at each focus stop and keeps the sharpest one.
 * It reads a few frames and measures edge strength in the middle of the picture.
 * Frames stay in memory: nothing is saved, nothing leaves the machine.
 *
 *   kiyo-sharp [vid:pid]     print one number
 *   kiyo-sharp --check       say whether this program may use the camera (never asks)
 *
 * Copyright (c) 2026 Mauricio Alonso Moya Tapia. MIT License, see LICENSE.
 */
#import <AVFoundation/AVFoundation.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>

@interface Grabber : NSObject <AVCaptureVideoDataOutputSampleBufferDelegate>
@property int seen;
@property double best;
@property dispatch_semaphore_t done;
@end

/* Mean squared Laplacian over the middle half of the picture, on the luma plane. */
static double sharpness_of(CVPixelBufferRef px) {
    CVPixelBufferLockBaseAddress(px, kCVPixelBufferLock_ReadOnly);
    int planar = CVPixelBufferIsPlanar(px);
    const uint8_t *base = planar ? CVPixelBufferGetBaseAddressOfPlane(px, 0) : CVPixelBufferGetBaseAddress(px);
    size_t w = planar ? CVPixelBufferGetWidthOfPlane(px, 0) : CVPixelBufferGetWidth(px);
    size_t h = planar ? CVPixelBufferGetHeightOfPlane(px, 0) : CVPixelBufferGetHeight(px);
    size_t row = planar ? CVPixelBufferGetBytesPerRowOfPlane(px, 0) : CVPixelBufferGetBytesPerRow(px);
    double sum = 0;
    long n = 0;
    if (base && w > 16 && h > 16) {
        for (size_t y = h / 4; y < h * 3 / 4; y += 2) {
            const uint8_t *p = base + y * row;
            for (size_t x = w / 4; x < w * 3 / 4; x += 2) {
                int lap = 4 * p[x] - p[x - 1] - p[x + 1] - p[x - row] - p[x + row];
                sum += (double)lap * lap;
                n++;
            }
        }
    }
    CVPixelBufferUnlockBaseAddress(px, kCVPixelBufferLock_ReadOnly);
    return n ? sum / n : -1;
}

@implementation Grabber
- (void)captureOutput:(AVCaptureOutput *)o didOutputSampleBuffer:(CMSampleBufferRef)sb fromConnection:(AVCaptureConnection *)c {
    CVPixelBufferRef px = CMSampleBufferGetImageBuffer(sb);
    if (!px) return;
    self.seen++;
    if (self.seen <= 6) return; /* let exposure and the stream settle */
    double s = sharpness_of(px);
    if (s > self.best) self.best = s;
    if (self.seen == 12) dispatch_semaphore_signal(self.done);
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
    if (pick) sscanf(pick, "%x:%x", &v, &p);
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
        [out setSampleBufferDelegate:g queue:dispatch_queue_create("kiyo-sharp", DISPATCH_QUEUE_SERIAL)];
        if (![session canAddInput:in] || ![session canAddOutput:out]) { fprintf(stderr, "kiyo-sharp: cannot start a capture\n"); return 1; }
        [session addInput:in];
        [session addOutput:out];
        [session startRunning];
        long timed_out = dispatch_semaphore_wait(g.done, dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_SEC));
        [session stopRunning];
        if (timed_out || g.best < 0) { fprintf(stderr, "kiyo-sharp: no frames from the camera\n"); return 1; }
        printf("%.1f\n", g.best);
        return 0;
    }
}
