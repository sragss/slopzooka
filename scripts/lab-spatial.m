#import "lab-spatial.h"
#import <dlfcn.h>
#import <mach/mach_time.h>
#import <objc/runtime.h>
#import <simd/simd.h>

// SimulatorKit is private to Xcode. Keep its entire dependency and wire layout
// in this host helper, separate from the SwiftUI lab and the app.
@interface NSObject (LabSimulatorKit)
+ (instancetype)sharedServiceContextForDeveloperDir:(NSString *)path error:(NSError **)error;
- (id)defaultDeviceSetWithError:(NSError **)error;
- (NSArray *)availableDevices;
- (NSUUID *)UDID;
- (instancetype)initWithDevice:(id)device error:(NSError **)error;
- (void)sendWithMessage:(void *)message freeWhenDone:(BOOL)freeWhenDone
        completionQueue:(dispatch_queue_t)queue completion:(void (^)(NSError *))reply;
@end

// One Indigo HID message with one spatial collection (Xcode 27.2).
// The three rays have four-float slots but start at an unaligned byte.
typedef struct __attribute__((packed)) {
    uint32_t length;
    uint8_t pinching, hand, touching;
} Hand;
typedef struct __attribute__((packed)) {
    float origin[4], direction[4];
} Ray;
typedef struct __attribute__((packed)) {
    mach_msg_header_t header;
    uint32_t payloadSize;
    uint8_t count, reserved[3];
    uint32_t version;
    uint64_t timestamp;
    uint32_t display, event;
    Hand left, right;
    uint8_t flags;
    uint16_t axes[2];
    Ray gaze, leftHand, rightHand;
    uint8_t padding[25];
} SpatialMessage;
_Static_assert(sizeof(SpatialMessage) == 192 && offsetof(SpatialMessage, gaze) == 71, "Unexpected HID layout");

static NSError *failure(NSString *reason) {
    return [NSError errorWithDomain:@"LabSpatialInput" code:1 userInfo:@{NSLocalizedDescriptionKey: reason}];
}

@implementation LabSpatialInput {
    id _client;
}

- (instancetype)initWithDeveloperDirectory:(NSString *)directory udid:(NSUUID *)udid
                                      name:(NSString *)name error:(NSError **)error {
    self = [super init];
    if (!self) return nil;
    NSString *path = [directory.stringByDeletingLastPathComponent
        stringByAppendingPathComponent:@"SharedFrameworks/SimulatorKit.framework/SimulatorKit"];
    if (!dlopen(path.fileSystemRepresentation, RTLD_NOW)) {
        *error = failure(@"Cannot load SimulatorKit from the selected Xcode.");
        return nil;
    }
    Class contextClass = NSClassFromString(@"SimServiceContext");
    Class clientClass = NSClassFromString(@"SimulatorKit.SimDeviceLegacyHIDClient");
    Method send = class_getInstanceMethod(clientClass, @selector(sendWithMessage:freeWhenDone:completionQueue:completion:));
    if (![contextClass respondsToSelector:@selector(sharedServiceContextForDeveloperDir:error:)] ||
        ![clientClass instancesRespondToSelector:@selector(initWithDevice:error:)] ||
        !send || !strstr(method_getTypeEncoding(send), "_paloma_collection_event=II[3C]I[3C]CSS")) {
        *error = failure(@"Incompatible SimulatorKit spatial input. The lab was tested with Xcode 27.2.");
        return nil;
    }
    id context = [contextClass sharedServiceContextForDeveloperDir:directory error:error];
    id devices = [context defaultDeviceSetWithError:error];
    if (!devices) return nil;
    for (id device in [devices availableDevices]) {
        if ([[device UDID] isEqual:udid] && [[device name] isEqual:name]) {
            _client = [[clientClass alloc] initWithDevice:device error:error];
            return _client ? self : nil;
        }
    }
    *error = failure(@"Could not find the leased lab simulator.");
    return nil;
}

- (BOOL)sendGazeX:(float)x y:(float)y pinching:(BOOL)pinching error:(NSError **)error {
    SpatialMessage *message = calloc(1, sizeof(*message));
    message->payloadSize = sizeof(*message) - offsetof(SpatialMessage, version);
    message->count = 1;
    message->version = 1;
    message->timestamp = mach_absolute_time();
    message->event = 302; // spatial collection
    message->left = (Hand){3, 0, 2, 0};
    message->right = (Hand){3, pinching, 1, 0};
    simd_float3 ray = simd_normalize((simd_float3){x, y, -1});
    message->gaze = (Ray){{0, 0, 0, 0}, {ray.x, ray.y, ray.z, 0}};
    message->leftHand = (Ray){{-.19f, -.25f, -.35f, 1}, {ray.x, ray.y, ray.z, 0}};
    message->rightHand = (Ray){{.19f, -.25f, -.35f, 1}, {ray.x, ray.y, ray.z, 0}};

    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    __block NSError *result = nil;
    [_client sendWithMessage:message freeWhenDone:YES
             completionQueue:dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0)
                  completion:^(NSError *err) {
        result = err;
        dispatch_semaphore_signal(done);
    }];
    if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC))) {
        *error = failure(@"Simulator did not acknowledge spatial input.");
        return NO;
    }
    if (result) *error = result;
    return result == nil;
}
@end
