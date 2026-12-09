// Standalone iPad harness. The loader, key derivation and draw replay come from the pinned NX18 tree.
#import <Foundation/Foundation.h>
#ifndef NX18_PROBE_FRAMEWORK
#import <UIKit/UIKit.h>
#else
#include <errno.h>
#include <stdio.h>
// Frame capture normally asks Git for a commit string. The diagnostic is pinned
// at build time and has no subprocess. This is outside the loader and replay.
static FILE *probe_no_subprocess(const char *command, const char *mode) {
    (void)command;
    (void)mode;
    errno = ENOTSUP;
    return NULL;
}
#define popen probe_no_subprocess
#endif
#define nvn_game_fps nvn_game_fps_mtl_default
#include "../nvn/nvn_mtl.m"
#undef popen
#undef nvn_game_fps
#ifdef NX18_PROBE_FRAMEWORK
#include <mach-o/ldsyms.h>
// The NVN section belongs to this framework when replay is embedded in iBuilder.
static const struct mach_header_64 *probe_image_header(void) {
    static const struct mach_header_64 empty = {.magic = MH_MAGIC_64};
    Dl_info image;
    return dladdr((const void *)&probe_image_header, &image) && image.dli_fbase
        ? image.dli_fbase : &empty;
}
#define _mh_execute_header (*probe_image_header())
#endif
#define g_ft g_ft_hle
#include "../nvn/hle_nvn.c"
#undef g_ft
#undef _mh_execute_header

void *front_metal_layer(void) { return NULL; }
module_t *module_of(const void *p) { (void)p; return NULL; }
module_t *g_mod;
int g_nmod;
void svc_thread_dump(void) {}
uint64_t now_ns(void) { return bp_now(); }

static NSString *const vertexKey = @"acb631ada375d9d3";
static NSString *const fragmentKey = @"34599b523de8a9e0";
static NSMutableArray<NSString *> *probeLines;

static void line(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
static void line(NSString *format, ...) {
    va_list args;
    va_start(args, format);
    NSString *message = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    [probeLines addObject:message];
    fprintf(stderr, "%s\n", message.UTF8String);
    fflush(stderr);
}

static NSString *shader_path(NSString *key, NSString *suffix) {
    return [g_msl_dir stringByAppendingPathComponent:[key stringByAppendingString:suffix]];
}

static bool verify_key(const prog_t *p, unsigned i, NSString *expected) {
    uint8_t digest[8];
    if (!prog_key(p, i, digest)) return false;
    char hex[17];
    for (unsigned j = 0; j < sizeof digest; ++j) snprintf(hex + j * 2, 3, "%02x", digest[j]);
    line(@"NVN stage %u key %s", i, hex);
    return [expected isEqualToString:@(hex)];
}

static void check_stock_resolution(NSString *bundle) {
    const NSArray<NSString *> *keys = @[vertexKey, fragmentKey];
    __attribute__((objc_precise_lifetime)) NSMutableArray<NSData *> *buffers = [NSMutableArray array];
    static prog_t program;
    program = (prog_t){.magic=MAGIC('P','R','O','G'),.nstage=2,.serial=nvn_new_serial()};
    for (unsigned i = 0; i < keys.count; ++i) {
        NSString *stem = [bundle stringByAppendingPathComponent:keys[i]];
        NSData *code = [NSData dataWithContentsOfFile:[stem stringByAppendingString:@".code"]];
        NSData *control = [NSData dataWithContentsOfFile:[stem stringByAppendingString:@".ctl"]];
        if (code.length == 0 || control.length != 0x880) {
            line(@"BLOCKED stock program lookup. Fixture input missing for %@.", keys[i]);
            return;
        }
        [buffers addObjectsFromArray:@[code, control]];
        program.sd[i] = (NVNshaderData){.data=(uintptr_t)code.bytes,.control=control.bytes};
    }
    if (!verify_key(&program, 0, vertexKey) || !verify_key(&program, 1, fragmentKey)) {
        line(@"FAIL stock program lookup. Fixture key differs.");
        return;
    }
    NvProg *resolved = prog_get(&program);
    line(@"Stock program resolution. Vertex %@. Fragment %@.",
         resolved && resolved->sh[0] ? @"accepted" : @"rejected",
         resolved && resolved->sh[1] ? @"accepted" : @"rejected");
}

static bool replay_point(id<MTLLibrary> vs, id<MTLLibrary> fs, bool zero) {
    NSString *vertexName = zero ? @"main0_z" : @"main0";
    id<MTLFunction> vf = fn4_note([vs newFunctionWithName:vertexName], vs, vertexName, nil);
    id<MTLFunction> ff = fn4_note([fs newFunctionWithName:@"main0"], fs, @"main0", nil);
    if (!vf || !ff) { line(@"FAIL replay. Missing entry point %@ or fragment main0.", vertexName); return false; }
    state_reset();
    memset(&R, 0, sizeof R);
    mtl_set_depth_zero(zero);
    mtl_set_frame(zero ? 2 : 1);
    static prog_t programs[2];
    prog_t *program = &programs[zero];
    *program = (prog_t){.magic=MAGIC('P','R','O','G'),.serial=nvn_new_serial()};
    NvProg *p = [NvProg new];
    NvShader *v = [NvShader new], *f = [NvShader new];
    v->fn = vf; v->stage = 0; v->ventry = vertexName;
    f->fn = ff; f->stage = 1; f->rf.color_known = 1; f->rf.color_mask = 1;
    p->sh[0] = v; p->sh[1] = f; p->stages = 3;
    serial_put(program->serial, p);

    static tex_t targets[2];
    tex_t *image = &targets[zero];
    *image = (tex_t){.magic=MAGIC('T','E','X',0),.serial=nvn_new_serial(),
        .d={.target=NVN_TEXTURE_TARGET_2D,.format=NVN_FORMAT_RGBA8,.width=16,.height=16,.depth=1,.levels=1,.samples=1}};
    MTLTextureDescriptor *desc = tex_desc(image, 0);
    desc.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    id<MTLTexture> texture = [g_dev newTextureWithDescriptor:desc];
    id<MTLBuffer> pixels = [g_dev newBufferWithLength:256 options:MTLResourceStorageModeShared];
    if (!texture || !pixels) { line(@"FAIL replay. Cannot allocate the target or readback."); return false; }
    mtl_tex_init(image);
    serial_put(image->serial, texture);
    res_add(texture);
    res_add(pixels);
    struct {
        op_hdr rtTag; p_set_rt rt;
        op_hdr clearTag; p_clear_color clear;
        op_hdr bindTag; p_bind_program bind;
        op_hdr drawTag; p_draw draw;
        op_hdr end;
    } stream = {
        .rtTag={OP_SET_RT,sizeof(op_hdr)+sizeof(p_set_rt)},.rt={.n=1,.color={image}},
        .clearTag={OP_CLEAR_COLOR,sizeof(op_hdr)+sizeof(p_clear_color)},.clear={.index=0,.rgba={0,0,0,1},.mask=15},
        .bindTag={OP_BIND_PROGRAM,sizeof(op_hdr)+sizeof(p_bind_program)},.bind={.prog=program,.stages=3},
        .drawTag={OP_DRAW,sizeof(op_hdr)+sizeof(p_draw)},.draw={.prim=NVN_DRAW_PRIMITIVE_POINTS,.count=1,.instances=1},
        .end={OP_END,sizeof(op_hdr)},
    };
    mtl_sub_begin();
    mtl_exec((const uint8_t *)&stream);
    rp_end();
    enc_b_copy_texture_buffer(blit(), texture, 0, 0, MTLOriginMake(8,8,0), MTLSizeMake(1,1,1), pixels, 0, 256, 256);
    if (!mtl_wait(mtl_sub_commit(), 5000000000ull) || mtl_last_commit_error()) {
        line(@"FAIL replay. GPU submission did not complete cleanly for %@.", vertexName);
        return false;
    }
    const uint8_t *p8 = pixels.contents;
    const uint8_t expected[4] = {zero ? 0 : 255, 0, zero ? 0 : 255, 255};
    bool ok = memcmp(p8, expected, sizeof expected) == 0;
    line(@"%@ replay %@ RGBA [%u, %u, %u, %u]", ok ? @"PASS" : @"FAIL", vertexName, p8[0], p8[1], p8[2], p8[3]);
    return ok;
}

static void run_runtime_test(NSString *bundle) {
    NSString *map = [bundle stringByAppendingPathComponent:@"shader_map.tsv"];
    setenv("DM_NVN_SHMAP", map.fileSystemRepresentation, 1);
    setenv("DM_MSL_DIR", bundle.fileSystemRepresentation, 1);
    setenv("DM_PSO_ARCHIVE", "off", 1);
    setenv("DM_PSO_MANIFEST", "off", 1);
    unsetenv("DM_PSO_USER");
    unsetenv("DM_SAVE");
    setenv("DM_PSO_PREBUILD", "0", 1);
    setenv("DM_PSO_HYBRID", "0", 1);
    setenv("DM_NVN_PREDICT", "0", 1);
    setenv("DM_NVN_ENC_THREAD", "0", 1);
    line(@"NX18 stock runtime probe. Expected chain %s.", DMSH_CHAIN);
    mtl_init();
    line(@"GPU %@.", g_dev.name);
    check_stock_resolution(bundle);

    for (NSString *key in @[vertexKey, fragmentKey]) {
        for (NSString *suffix in @[@".metallib", @".res.json"]) {
            NSData *packed = msl_data(shader_path(key, suffix));
            NSData *loose = [NSData dataWithContentsOfFile:[bundle stringByAppendingPathComponent:[key stringByAppendingString:suffix]]];
            if (loose) line(@"%@ pack byte comparison %@%@.", [packed isEqualToData:loose] ? @"PASS" : @"FAIL", key, suffix);
        }
    }
    NSString *truncated = [bundle stringByAppendingPathComponent:@"truncated.img"];
    if ([NSFileManager.defaultManager fileExistsAtPath:truncated]) {
        romfs_img *bad = romfs_image_open(truncated.fileSystemRepresentation);
        line(@"%@ truncated shader image check.", bad ? @"FAIL" : @"PASS");
        if (bad) romfs_image_close(bad);
    }
    line(@"Exact exported libraries loaded through NX18's packed-image reader. The following replay uses explicit test bindings.");
    NSError *ve = nil, *fe = nil;
    id<MTLLibrary> vertex = lib_from_file(shader_path(vertexKey, @".metallib"), &ve);
    id<MTLLibrary> fragment = lib_from_file(shader_path(fragmentKey, @".metallib"), &fe);
    line(@"Packed iBuilder vertex library %@. %@", vertex ? @"loaded" : @"failed", ve.localizedDescription ?: @"");
    line(@"Packed iBuilder fragment library %@. %@", fragment ? @"loaded" : @"failed", fe.localizedDescription ?: @"");
    if (!vertex || !fragment) return;
    bool vsStock = shader_load(vertexKey, 0, 0) != nil;
    bool fsStock = shader_load(fragmentKey, 1, 0) != nil;
    line(@"Stock shader loader with unchanged library names. Vertex %@. Fragment %@.",
         vsStock ? @"accepted" : @"rejected", fsStock ? @"accepted" : @"rejected");
    bool gl = replay_point(vertex, fragment, false);
    bool zero = replay_point(vertex, fragment, true);
    line(@"Explicit-binding NVN replay %@.", gl && zero ? @"passed" : @"failed");
}

#ifdef NX18_PROBE_FRAMEWORK
// Run once per launch because the pinned runtime caches its shader map and pack process-wide.
__attribute__((visibility("default")))
int nx18_run_point_runtime(const char *directory) {
    if (!directory) return -1;
    @autoreleasepool {
        NSString *root = @(directory);
        @synchronized (NSBundle.class) {
            static bool used;
            if (used) return 1;
            used = true;
            const char *names[] = {
                "DM_NVN_SHMAP", "DM_MSL_DIR", "DM_PSO_ARCHIVE", "DM_PSO_MANIFEST",
                "DM_PSO_USER", "DM_SAVE", "DM_PSO_PREBUILD", "DM_PSO_HYBRID",
                "DM_NVN_PREDICT", "DM_NVN_ENC_THREAD",
            };
            const size_t count = sizeof names / sizeof names[0];
            char *saved[sizeof names / sizeof names[0]];
            for (size_t i = 0; i < count; ++i) {
                const char *value = getenv(names[i]);
                saved[i] = value ? strdup(value) : NULL;
            }
            probeLines = [NSMutableArray array];
            @try {
                run_runtime_test(root);
            } @catch (NSException *ex) {
                line(@"FAIL NX18 runtime probe raised %@. %@", ex.name, ex.reason);
            } @finally {
                for (size_t i = 0; i < count; ++i) {
                    if (saved[i]) setenv(names[i], saved[i], 1);
                    else unsetenv(names[i]);
                    free(saved[i]);
                }
            }
            NSString *path = [root stringByAppendingPathComponent:@"NX18-loader-report.txt"];
            NSString *report = [probeLines componentsJoinedByString:@"\n"];
            probeLines = nil;
            return [report writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil] ? 0 : -2;
        }
    }
}
#else
@interface NX18ProbeDelegate : UIResponder <UIApplicationDelegate>
@property(nonatomic, strong) UIWindow *window;
@end

@implementation NX18ProbeDelegate
- (BOOL)application:(UIApplication *)app didFinishLaunchingWithOptions:(NSDictionary *)options {
    (void)app; (void)options;
    UIViewController *controller = [UIViewController new];
    controller.view.backgroundColor = UIColor.systemBackgroundColor;
    UITextView *view = [[UITextView alloc] initWithFrame:CGRectZero];
    view.translatesAutoresizingMaskIntoConstraints = NO;
    view.editable = NO;
    view.font = [UIFont monospacedSystemFontOfSize:15 weight:UIFontWeightRegular];
    view.text = @"Running the NX18 shader loader and point draw diagnostic…";
    [controller.view addSubview:view];
    UILayoutGuide *safe = controller.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [view.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:16],
        [view.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-16],
        [view.topAnchor constraintEqualToAnchor:safe.topAnchor constant:16],
        [view.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-16],
    ]];
    self.window = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    self.window.rootViewController = controller;
    [self.window makeKeyAndVisible];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        @autoreleasepool {
            NSString *documents = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
            NSString *path = [documents stringByAppendingPathComponent:@"NX18-loader-report.txt"];
            int saved = dup(STDERR_FILENO);
            FILE *f = fopen(path.fileSystemRepresentation, "w");
            if (saved < 0 || !f || dup2(fileno(f), STDERR_FILENO) < 0) {
                if (saved >= 0) close(saved);
                if (f) fclose(f);
                dispatch_async(dispatch_get_main_queue(), ^{ view.text = @"Could not create the diagnostic report."; });
                return;
            }
            run_runtime_test(NSBundle.mainBundle.resourcePath);
            fflush(stderr);
            dup2(saved, STDERR_FILENO);
            close(saved);
            fclose(f);
            NSString *result = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
            dispatch_async(dispatch_get_main_queue(), ^{ view.text = result ?: @"Could not read the diagnostic report."; });
        }
    });
    return YES;
}
@end

int main(int argc, char **argv) {
    @autoreleasepool { return UIApplicationMain(argc, argv, nil, NSStringFromClass(NX18ProbeDelegate.class)); }
}
#endif
