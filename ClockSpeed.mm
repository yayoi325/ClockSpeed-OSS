// ClockSpeed-specific portions: MIT (see LICENSE).
// Embedded fishhook-derived symbol rebinding: BSD-3-Clause (see THIRD_PARTY_NOTICES.md).

//
// ClockSpeed_fixed_full.mm
// 修正版フル：LC_SEGMENT_CMD / pthread / keyWindow-deprecation / dlsym-cast / floatButton unused 修正済み
//

#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <sys/time.h>
#import <time.h>
#import <dlfcn.h>
#import <stdatomic.h>
#include <pthread.h> // pthread definitions

#ifdef __OBJC__
#import <objc/runtime.h>
#endif

// Mach / Mach-O / dyld
#import <mach-o/loader.h>
#import <mach-o/fat.h>
#import <mach-o/dyld.h>
#import <mach-o/nlist.h>
#import <mach/mach.h>
#import <mach/mach_time.h>

// -----------------------------------------------------------------------------
// Compatibility fallbacks
// -----------------------------------------------------------------------------
#ifndef LC_SEGMENT_CMD
#if defined(__LP64__)
#define LC_SEGMENT_CMD LC_SEGMENT_64
#else
#define LC_SEGMENT_CMD LC_SEGMENT
#endif
#endif

#ifndef MH_MAGIC_VAL
#if defined(__LP64__)
#define MH_MAGIC_VAL MH_MAGIC_64
#else
#define MH_MAGIC_VAL MH_MAGIC
#endif
#endif

#ifndef SECTION_TYPE
#define SECTION_TYPE 0x000000ff
#endif

#ifndef S_LAZY_SYMBOL_POINTERS
#define S_LAZY_SYMBOL_POINTERS 0x1
#endif

#ifndef S_NON_LAZY_SYMBOL_POINTERS
#define S_NON_LAZY_SYMBOL_POINTERS 0x2
#endif

#ifndef INDIRECT_SYMBOL_ABS
#define INDIRECT_SYMBOL_ABS 0x80000000
#endif

#ifndef INDIRECT_SYMBOL_LOCAL
#define INDIRECT_SYMBOL_LOCAL 0x80000000
#endif

// -----------------------------------------------------------------------------
// CONFIG
// -----------------------------------------------------------------------------
#ifndef EMBEDDED_FISHHOOK
#define EMBEDDED_FISHHOOK 1
#endif

static const double kRateTable[] = {1.0, 1.5, 2.0, 3.0, 4.0};
static const int kRateCount = (int)(sizeof(kRateTable)/sizeof(kRateTable[0]));

int gClockSpeedIndex = 0;
double gClockSpeedMultiplier = 1.0;
static atomic_bool gHooksInstalled = ATOMIC_VAR_INIT(false);
static atomic_bool gInited = ATOMIC_VAR_INIT(false);

// -----------------------------------------------------------------------------
// Embedded fishhook (lightweight)
// -----------------------------------------------------------------------------
#if EMBEDDED_FISHHOOK

struct rebinding {
    const char *name;
    void *replacement;
    void **replaced;
};

#if defined(__LP64__)
typedef struct mach_header_64 mach_header_t;
typedef struct segment_command_64 segment_command_t;
typedef struct section_64 section_t;
typedef uint64_t mach_vm_address_t;
#else
typedef struct mach_header mach_header_t;
typedef struct segment_command segment_command_t;
typedef struct section section_t;
typedef uint32_t mach_vm_address_t;
#endif

static int rebind_symbols_impl(struct rebinding rebindings[], size_t rebindings_nel) {
    int retval = 0;

    uint32_t image_count = _dyld_image_count();
    for (uint32_t i = 0; i < image_count; i++) {
        const mach_header_t *header = (const mach_header_t *)_dyld_get_image_header(i);
        if (!header) continue;

        if (header->magic != MH_MAGIC_VAL) continue;

        intptr_t slide = _dyld_get_image_vmaddr_slide(i);

        segment_command_t *cur_seg_cmd = (segment_command_t *)((uintptr_t)header + sizeof(mach_header_t));
        segment_command_t *linkedit_segment = NULL;
        struct symtab_command *symtab_cmd = NULL;
        struct dysymtab_command *dysymtab_cmd = NULL;

        for (uint32_t cmd_i = 0; cmd_i < header->ncmds; cmd_i++) {
            if (cur_seg_cmd->cmd == LC_SEGMENT_CMD) {
                segment_command_t *seg = (segment_command_t *)cur_seg_cmd;
                if (strcmp(seg->segname, "__LINKEDIT") == 0) {
                    linkedit_segment = seg;
                }
            } else if (cur_seg_cmd->cmd == LC_SYMTAB) {
                symtab_cmd = (struct symtab_command *)cur_seg_cmd;
            } else if (cur_seg_cmd->cmd == LC_DYSYMTAB) {
                dysymtab_cmd = (struct dysymtab_command *)cur_seg_cmd;
            }
            cur_seg_cmd = (segment_command_t *)((uintptr_t)cur_seg_cmd + cur_seg_cmd->cmdsize);
        }

        if (!linkedit_segment || !symtab_cmd || !dysymtab_cmd) continue;

        uintptr_t linkedit_base = (uintptr_t)linkedit_segment->vmaddr + slide - linkedit_segment->fileoff;

#if defined(__LP64__)
        struct nlist_64 *symtab = (struct nlist_64 *)(linkedit_base + symtab_cmd->symoff);
#else
        struct nlist *symtab = (struct nlist *)(linkedit_base + symtab_cmd->symoff);
#endif
        char *strtab = (char *)(linkedit_base + symtab_cmd->stroff);

        uint32_t *indirect_symtab = (uint32_t *)(linkedit_base + dysymtab_cmd->indirectsymoff);

        cur_seg_cmd = (segment_command_t *)((uintptr_t)header + sizeof(mach_header_t));
        for (uint32_t cmd_i = 0; cmd_i < header->ncmds; cmd_i++) {
            if (cur_seg_cmd->cmd == LC_SEGMENT_CMD) {
                segment_command_t *seg = (segment_command_t *)cur_seg_cmd;
                if (strcmp(seg->segname, "__DATA") == 0 || strcmp(seg->segname, "__DATA_CONST") == 0) {
                    section_t *sect = (section_t *)((uintptr_t)seg + sizeof(segment_command_t));
                    for (uint32_t s = 0; s < seg->nsects; s++) {
                        uint32_t sect_type = sect->flags & SECTION_TYPE;
                        if (sect_type == S_LAZY_SYMBOL_POINTERS || sect_type == S_NON_LAZY_SYMBOL_POINTERS) {
                            uint32_t stride = sizeof(mach_vm_address_t);
                            uint32_t first_indirect_sym = sect->reserved1;
                            uint32_t indirect_sym_count = (uint32_t)(sect->size / stride);

                            for (uint32_t m = 0; m < indirect_sym_count; m++) {
                                uint32_t sym_index = indirect_symtab[first_indirect_sym + m];
                                if (sym_index == INDIRECT_SYMBOL_ABS || sym_index == INDIRECT_SYMBOL_LOCAL) continue;

#if defined(__LP64__)
                                struct nlist_64 *nl = &symtab[sym_index];
                                if ((nl->n_type & N_TYPE) != N_EXT) { sect = (section_t *)((uintptr_t)sect + sizeof(section_t)); continue; }
                                const char *symbol_name = strtab + nl->n_un.n_strx;
#else
                                struct nlist *nl = &symtab[sym_index];
                                if ((nl->n_type & N_TYPE) != N_EXT) { sect = (section_t *)((uintptr_t)sect + sizeof(section_t)); continue; }
                                const char *symbol_name = strtab + nl->n_un.n_strx;
#endif
                                if (!symbol_name) continue;

                                for (size_t r = 0; r < rebindings_nel; r++) {
                                    if (strcmp(symbol_name, rebindings[r].name) == 0) {
                                        mach_vm_address_t *indirect_symbol_ptr = (mach_vm_address_t *)((uintptr_t)sect->addr + slide + m * stride);
                                        if (rebindings[r].replaced) {
                                            *(rebindings[r].replaced) = (void *)(*indirect_symbol_ptr);
                                        }
                                        *indirect_symbol_ptr = (mach_vm_address_t)rebindings[r].replacement;
                                    }
                                }
                            }
                        }
                        sect = (section_t *)((uintptr_t)sect + sizeof(section_t));
                    }
                }
            }
            cur_seg_cmd = (segment_command_t *)((uintptr_t)cur_seg_cmd + cur_seg_cmd->cmdsize);
        }
    }

    return retval;
}

static int rebind_symbols(struct rebinding rebindings[], size_t rebindings_nel) {
    return rebind_symbols_impl(rebindings, rebindings_nel);
}

#endif // EMBEDDED_FISHHOOK

// -----------------------------------------------------------------------------
// Forward declarations
// -----------------------------------------------------------------------------
void setClockSpeedIndex(int index);
void cycleNextRateIndexAndApply(void);
void setClockSpeedIfExists(int v);

// -----------------------------------------------------------------------------
// Passthrough window
// -----------------------------------------------------------------------------
@interface CSPassthroughWindow : UIWindow
@property (nonatomic, strong) UIButton *floatButton;
@end

@implementation CSPassthroughWindow

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hitView = [super hitTest:point withEvent:event];
    if (hitView == self || (self.rootViewController && hitView == self.rootViewController.view)) {
        CGPoint p = [self.floatButton convertPoint:point fromView:self];
        if (CGRectContainsPoint(self.floatButton.bounds, p)) {
            return self.floatButton;
        }
        return nil;
    }
    return hitView;
}

// ブリッジ用メソッド：ボタンのアクションをここで受け、グローバル関数を呼ぶ
- (void)handleFloatButtonTap:(id)sender {
    cycleNextRateIndexAndApply();
}

@end

// -----------------------------------------------------------------------------
// Floating button
// -----------------------------------------------------------------------------
static CSPassthroughWindow *gPassthroughWindow = nil;

// keyWindow を直接参照せず deprecated を回避する互換関数
static UIWindow *findKeyWindowCompat(void) {
    UIWindow *keyWindow = nil;
    if (@available(iOS 13.0, *)) {
        NSSet *scenes = [UIApplication.sharedApplication connectedScenes];
        for (UIScene *scene in scenes) {
            if (scene.activationState == UISceneActivationStateForegroundActive && [scene isKindOfClass:[UIWindowScene class]]) {
                UIWindowScene *ws = (UIWindowScene *)scene;
                for (UIWindow *w in ws.windows) {
                    if (w.isKeyWindow) { keyWindow = w; break; }
                }
                if (keyWindow) break;
            }
        }
    } else {
        // iOS < 13: UIApplication.keyWindow はヘッダで deprecate されているため直接参照しない
        for (UIWindow *w in UIApplication.sharedApplication.windows) {
            if (w.isKeyWindow) { keyWindow = w; break; }
        }
        if (!keyWindow) {
            for (UIWindow *w in UIApplication.sharedApplication.windows) {
                if (!w.isHidden && w.alpha > 0.0) { keyWindow = w; break; }
            }
        }
    }
    return keyWindow;
}

static void createFloatingButtonIfNeeded() {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (gPassthroughWindow && gPassthroughWindow.floatButton) return;

        UIWindow *keyWindow = findKeyWindowCompat();
        if (!keyWindow) {
            for (UIWindow *w in UIApplication.sharedApplication.windows) {
                keyWindow = w;
                break;
            }
        }
        CGRect frame = CGRectMake(20, 100, 64, 64);
        gPassthroughWindow = [[CSPassthroughWindow alloc] initWithFrame:frame];
        gPassthroughWindow.windowLevel = UIWindowLevelStatusBar + 100;
        gPassthroughWindow.backgroundColor = [UIColor clearColor];

        UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
        b.frame = gPassthroughWindow.bounds;
        b.layer.cornerRadius = 8;
        b.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.6];
        [b setTitle:@"N-mode" forState:UIControlStateNormal];
        [b setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];

        // ターゲットをウィンドウ自身に向ける（CSPassthroughWindow に handleFloatButtonTap: を実装済み）
        [b addTarget:gPassthroughWindow action:@selector(handleFloatButtonTap:) forControlEvents:UIControlEventTouchUpInside];

        gPassthroughWindow.floatButton = b;
        [gPassthroughWindow addSubview:b];

        if (keyWindow) {
            [keyWindow addSubview:gPassthroughWindow];
        } else {
            // fallback: add to first window
            for (UIWindow *w in UIApplication.sharedApplication.windows) {
                [w addSubview:gPassthroughWindow];
                break;
            }
        }
    });
}

static void removeFloatingButtonIfNeeded() {
    dispatch_async(dispatch_get_main_queue(), ^{
        [gPassthroughWindow removeFromSuperview];
        gPassthroughWindow = nil;
    });
}

// -----------------------------------------------------------------------------
// Time-scaling internals
// -----------------------------------------------------------------------------

static uint64_t (*orig_mach_absolute_time)(void) = NULL;
static uint64_t (*orig_mach_continuous_time)(void) = NULL;
static int (*orig_clock_gettime)(clockid_t, struct timespec *) = NULL;
static int (*orig_gettimeofday)(struct timeval *, void *) = NULL;
static double (*orig_CACurrentMediaTime)(void) = NULL;
static double (*orig_CFAbsoluteTimeGetCurrent)(void) = NULL;

static uint64_t base_true_mach = 0;
static uint64_t base_fake_mach = 0;
static pthread_mutex_t mach_state_lock = PTHREAD_MUTEX_INITIALIZER;

static double currentMultiplier(void) {
    return gClockSpeedMultiplier;
}

static uint64_t scale_delta_uint64(uint64_t delta, double rate) {
    long double scaled = (long double)delta * (long double)rate;
    if (scaled < 0) return 0;
    if (scaled > (long double)UINT64_MAX) return UINT64_MAX;
    return (uint64_t)scaled;
}

// mach_absolute_time hook
static uint64_t hooked_mach_absolute_time(void) {
    uint64_t now = 0;
    if (orig_mach_absolute_time) now = orig_mach_absolute_time();
    else now = mach_absolute_time();

    double rate = currentMultiplier();

    pthread_mutex_lock(&mach_state_lock);
    if (base_true_mach == 0) {
        base_true_mach = now;
        base_fake_mach = now;
        pthread_mutex_unlock(&mach_state_lock);
        return base_fake_mach;
    }
    uint64_t delta = (now - base_true_mach);
    uint64_t scaled = scale_delta_uint64(delta, rate);
    uint64_t ret = base_fake_mach + scaled;
    pthread_mutex_unlock(&mach_state_lock);
    return ret;
}

static uint64_t hooked_mach_continuous_time(void) {
    uint64_t now = 0;
    if (orig_mach_continuous_time) now = orig_mach_continuous_time();
    else if (orig_mach_absolute_time) now = orig_mach_absolute_time();
    else now = mach_absolute_time();

    double rate = currentMultiplier();

    pthread_mutex_lock(&mach_state_lock);
    if (base_true_mach == 0) {
        base_true_mach = now;
        base_fake_mach = now;
        pthread_mutex_unlock(&mach_state_lock);
        return base_fake_mach;
    }
    uint64_t delta = (now - base_true_mach);
    uint64_t scaled = scale_delta_uint64(delta, rate);
    uint64_t ret = base_fake_mach + scaled;
    pthread_mutex_unlock(&mach_state_lock);
    return ret;
}

static int hooked_clock_gettime(clockid_t clk_id, struct timespec *tp) {
    if (!orig_clock_gettime) {
        return clock_gettime(clk_id, tp);
    }
    int res = orig_clock_gettime(clk_id, tp);
    if (res != 0) return res;

    double rate = currentMultiplier();

    if (clk_id == CLOCK_MONOTONIC || clk_id == CLOCK_MONOTONIC_RAW || clk_id == CLOCK_REALTIME) {
        uint64_t ns = (uint64_t)tp->tv_sec * 1000000000ULL + (uint64_t)tp->tv_nsec;

        pthread_mutex_lock(&mach_state_lock);
        if (base_true_mach != 0 && orig_mach_absolute_time) {
            uint64_t now_mach = orig_mach_absolute_time();
            uint64_t delta_mach = (now_mach - base_true_mach);
            uint64_t scaled_mach = scale_delta_uint64(delta_mach, rate);
            uint64_t fake_mach = base_fake_mach + scaled_mach;
            uint64_t new_ns = fake_mach; // approximate fallback
            tp->tv_sec = new_ns / 1000000000ULL;
            tp->tv_nsec = new_ns % 1000000000ULL;
        } else {
            long double scaled_ns = (long double)ns * (long double)rate;
            if (scaled_ns > (long double)UINT64_MAX) scaled_ns = (long double)UINT64_MAX;
            uint64_t new_ns = (uint64_t)scaled_ns;
            tp->tv_sec = new_ns / 1000000000ULL;
            tp->tv_nsec = new_ns % 1000000000ULL;
        }
        pthread_mutex_unlock(&mach_state_lock);
    }

    return res;
}

static int hooked_gettimeofday(struct timeval *tv, void *tz) {
    if (!orig_gettimeofday) {
        return gettimeofday(tv, tz);
    }
    int res = orig_gettimeofday(tv, tz);
    if (res != 0) return res;

    double rate = currentMultiplier();

    pthread_mutex_lock(&mach_state_lock);
    if (base_true_mach == 0 && orig_mach_absolute_time) {
        base_true_mach = orig_mach_absolute_time();
        base_fake_mach = base_true_mach;
        pthread_mutex_unlock(&mach_state_lock);
        return res;
    }

    uint64_t ns = (uint64_t)tv->tv_sec * 1000000000ULL + (uint64_t)tv->tv_usec * 1000ULL;
    long double scaled = (long double)ns * (long double)rate;
    if (scaled < 0) scaled = 0;
    if (scaled > (long double)UINT64_MAX) scaled = (long double)UINT64_MAX;
    uint64_t new_ns = (uint64_t)scaled;
    tv->tv_sec = new_ns / 1000000000ULL;
    tv->tv_usec = (new_ns % 1000000000ULL) / 1000ULL;
    pthread_mutex_unlock(&mach_state_lock);

    return res;
}

static double hooked_CACurrentMediaTime(void) {
    if (!orig_CACurrentMediaTime) {
        void *sym = dlsym(RTLD_DEFAULT, "CACurrentMediaTime");
        if (sym) orig_CACurrentMediaTime = (double (*)(void))sym;
        else return CFAbsoluteTimeGetCurrent();
    }
    double real = orig_CACurrentMediaTime();
    double rate = currentMultiplier();
    static double base_real_ca = 0;
    static double base_fake_ca = 0;
    if (base_real_ca == 0) {
        base_real_ca = real;
        base_fake_ca = real;
        return base_fake_ca;
    }
    double delta = real - base_real_ca;
    return base_fake_ca + delta * rate;
}

static double hooked_CFAbsoluteTimeGetCurrent(void) {
    if (!orig_CFAbsoluteTimeGetCurrent) {
        void *sym = dlsym(RTLD_DEFAULT, "CFAbsoluteTimeGetCurrent");
        if (sym) orig_CFAbsoluteTimeGetCurrent = (double (*)(void))sym;
        else return CFAbsoluteTimeGetCurrent();
    }
    double real = orig_CFAbsoluteTimeGetCurrent();
    double rate = currentMultiplier();
    static double base_real_cf = 0;
    static double base_fake_cf = 0;
    if (base_real_cf == 0) {
        base_real_cf = real;
        base_fake_cf = real;
        return base_fake_cf;
    }
    double delta = real - base_real_cf;
    return base_fake_cf + delta * rate;
}

// -----------------------------------------------------------------------------
// install_hooks
// -----------------------------------------------------------------------------
static void install_hooks(void) {
    if (atomic_load(&gHooksInstalled)) return;
    atomic_store(&gHooksInstalled, true);

    struct rebinding rebs[6];
    memset(rebs, 0, sizeof(rebs));
    int ri = 0;

    rebs[ri].name = "_mach_absolute_time";
    rebs[ri].replacement = (void *)hooked_mach_absolute_time;
    rebs[ri].replaced = (void **)&orig_mach_absolute_time;
    ri++;

    rebs[ri].name = "_mach_continuous_time";
    rebs[ri].replacement = (void *)hooked_mach_continuous_time;
    rebs[ri].replaced = (void **)&orig_mach_continuous_time;
    ri++;

    rebs[ri].name = "clock_gettime";
    rebs[ri].replacement = (void *)hooked_clock_gettime;
    rebs[ri].replaced = (void **)&orig_clock_gettime;
    ri++;

    rebs[ri].name = "gettimeofday";
    rebs[ri].replacement = (void *)hooked_gettimeofday;
    rebs[ri].replaced = (void **)&orig_gettimeofday;
    ri++;

    rebs[ri].name = "CACurrentMediaTime";
    rebs[ri].replacement = (void *)hooked_CACurrentMediaTime;
    rebs[ri].replaced = (void **)&orig_CACurrentMediaTime;
    ri++;

    rebs[ri].name = "CFAbsoluteTimeGetCurrent";
    rebs[ri].replacement = (void *)hooked_CFAbsoluteTimeGetCurrent;
    rebs[ri].replaced = (void **)&orig_CFAbsoluteTimeGetCurrent;
    ri++;

    rebind_symbols(rebs, ri);

    // fallback dlsym with explicit casts
    if (!orig_mach_absolute_time) {
        void *sym = dlsym(RTLD_DEFAULT, "_mach_absolute_time");
        if (sym) orig_mach_absolute_time = (uint64_t (*)(void))sym;
    }
    if (!orig_mach_continuous_time) {
        void *sym = dlsym(RTLD_DEFAULT, "_mach_continuous_time");
        if (sym) orig_mach_continuous_time = (uint64_t (*)(void))sym;
    }
    if (!orig_clock_gettime) {
        void *sym = dlsym(RTLD_DEFAULT, "clock_gettime");
        if (sym) orig_clock_gettime = (int (*)(clockid_t, struct timespec *))sym;
    }
    if (!orig_gettimeofday) {
        void *sym = dlsym(RTLD_DEFAULT, "gettimeofday");
        if (sym) orig_gettimeofday = (int (*)(struct timeval *, void *))sym;
    }
    if (!orig_CACurrentMediaTime) {
        void *sym = dlsym(RTLD_DEFAULT, "CACurrentMediaTime");
        if (sym) orig_CACurrentMediaTime = (double (*)(void))sym;
    }
    if (!orig_CFAbsoluteTimeGetCurrent) {
        void *sym = dlsym(RTLD_DEFAULT, "CFAbsoluteTimeGetCurrent");
        if (sym) orig_CFAbsoluteTimeGetCurrent = (double (*)(void))sym;
    }

    NSLog(@"[ClockSpeed.fixed] hooks installed: mach_abs=%p mach_cont=%p clock_gettime=%p gettimeofday=%p CACurr=%p CFAbs=%p rate=%.2f",
          orig_mach_absolute_time, orig_mach_continuous_time, orig_clock_gettime, orig_gettimeofday,
          orig_CACurrentMediaTime, orig_CFAbsoluteTimeGetCurrent, gClockSpeedMultiplier);

    atomic_store(&gInited, true);
}

// -----------------------------------------------------------------------------
// Rate control
// -----------------------------------------------------------------------------
void setClockSpeedIndex(int index) {
    if (index < 0) index = 0;
    if (index >= kRateCount) index = kRateCount - 1;
    gClockSpeedIndex = index;
    gClockSpeedMultiplier = kRateTable[gClockSpeedIndex];
    NSLog(@"[ClockSpeed.fixed] set rate index %d -> multiplier %.3f", gClockSpeedIndex, gClockSpeedMultiplier);

    pthread_mutex_lock(&mach_state_lock);
    if (orig_mach_absolute_time) {
        uint64_t now = orig_mach_absolute_time();
        base_true_mach = now;
        base_fake_mach = now;
    }
    pthread_mutex_unlock(&mach_state_lock);
}

void cycleNextRateIndexAndApply(void) {
    int next = (gClockSpeedIndex + 1) % kRateCount;
    setClockSpeedIndex(next);
}

void setClockSpeedIfExists(int v) {
    setClockSpeedIndex(v);
}

// -----------------------------------------------------------------------------
// constructor: early init
// -----------------------------------------------------------------------------
__attribute__((constructor)) static void startup_hook(void) {
    gClockSpeedIndex = 0;
    gClockSpeedMultiplier = kRateTable[gClockSpeedIndex];

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        createFloatingButtonIfNeeded();
    });

    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0), ^{
        install_hooks();
    });
}

// -----------------------------------------------------------------------------
// Public API
// -----------------------------------------------------------------------------
__attribute__((visibility("default"))) void CS_setSpeedIndex(int idx) {
    setClockSpeedIndex(idx);
}

__attribute__((visibility("default"))) void CS_installHooks(void) {
    install_hooks();
}

__attribute__((visibility("default"))) void CS_removeFloatingButton(void) {
    removeFloatingButtonIfNeeded();
}

// end of file
