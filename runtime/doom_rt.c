// Hosted runtime for POSIX, Windows, and WASI. Functions return a
// nonnegative result or a negated status code from the table below.

#if !defined(_GNU_SOURCE)
#define _GNU_SOURCE
#endif
#if defined(__APPLE__) && !defined(_DARWIN_C_SOURCE)
#define _DARWIN_C_SOURCE
#endif

#include "doom_rt.h"

#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>

#if defined(_WIN32)
#define WIN32_LEAN_AND_MEAN
#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>
#include <winioctl.h>
#include <direct.h>
#include <io.h>
#include <process.h>
#include <wchar.h>
#else
#include <dirent.h>
#include <unistd.h>
#if defined(__APPLE__)
#include <mach-o/dyld.h>
#include <crt_externs.h>
// Libraries cannot refer to the variable itself.
#define environ (*_NSGetEnviron())
#include <sys/random.h>
#endif
#if !defined(__wasi__)
#include <arpa/inet.h>
#include <netdb.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <poll.h>
#include <pthread.h>
#include <signal.h>
#include <spawn.h>
#include <sys/file.h>
#include <sys/ioctl.h>
#include <sys/resource.h>
#include <sys/select.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <termios.h>
#endif
#endif

#ifndef O_BINARY
#define O_BINARY 0
#endif
#ifndef O_CLOEXEC
#define O_CLOEXEC 0
#endif

enum {
    RT_OTHER = 1,
    RT_NOT_FOUND = 2,
    RT_DENIED = 3,
    RT_EXISTS = 4,
    RT_INVALID = 5,
    RT_IS_DIRECTORY = 6,
    RT_NOT_DIRECTORY = 7,
    RT_NOT_EMPTY = 8,
    RT_NO_SPACE = 9,
    RT_INTERRUPTED = 10,
    RT_BROKEN_PIPE = 11,
    RT_REFUSED = 12,
    RT_RESET = 13,
    RT_TIMED_OUT = 14,
    RT_UNSUPPORTED = 15,
    RT_ADDRESS = 16,
    RT_WOULD_BLOCK = 17,
    RT_INVALID_DATA = 18,
    RT_UNTRUSTED = 19,
};

static int64_t status_of(int error) {
    switch (error) {
    case ENOENT: return -RT_NOT_FOUND;
    case EACCES:
    case EPERM: return -RT_DENIED;
    case EEXIST: return -RT_EXISTS;
    case EINVAL:
    case ENAMETOOLONG: return -RT_INVALID;
    case EISDIR: return -RT_IS_DIRECTORY;
    case ENOTDIR: return -RT_NOT_DIRECTORY;
#if ENOTEMPTY != EEXIST
    case ENOTEMPTY: return -RT_NOT_EMPTY;
#endif
    case ENOSPC: return -RT_NO_SPACE;
    case EINTR: return -RT_INTERRUPTED;
    case EPIPE: return -RT_BROKEN_PIPE;
    case ECONNREFUSED: return -RT_REFUSED;
    case ECONNRESET: return -RT_RESET;
    case ETIMEDOUT: return -RT_TIMED_OUT;
    case ENOTSUP: return -RT_UNSUPPORTED;
    case EADDRINUSE:
    case EADDRNOTAVAIL: return -RT_ADDRESS;
    case EAGAIN: return -RT_WOULD_BLOCK;
    default: return -RT_OTHER;
    }
}

#if defined(_WIN32)
static int64_t windows_status(DWORD error) {
    switch (error) {
    case ERROR_FILE_NOT_FOUND:
    case ERROR_PATH_NOT_FOUND:
    case ERROR_INVALID_DRIVE:
    case ERROR_BAD_NETPATH: return -RT_NOT_FOUND;
    case ERROR_ACCESS_DENIED:
    case ERROR_SHARING_VIOLATION:
    case ERROR_LOCK_VIOLATION:
    case ERROR_PRIVILEGE_NOT_HELD: return -RT_DENIED;
    case ERROR_FILE_EXISTS:
    case ERROR_ALREADY_EXISTS: return -RT_EXISTS;
    case ERROR_INVALID_NAME:
    case ERROR_INVALID_PARAMETER:
    case ERROR_FILENAME_EXCED_RANGE:
    case ERROR_BAD_PATHNAME: return -RT_INVALID;
    case ERROR_DIRECTORY: return -RT_NOT_DIRECTORY;
    case ERROR_DIR_NOT_EMPTY: return -RT_NOT_EMPTY;
    case ERROR_DISK_FULL: return -RT_NO_SPACE;
    case ERROR_BROKEN_PIPE:
    case ERROR_NO_DATA: return -RT_BROKEN_PIPE;
    case ERROR_NOT_SUPPORTED: return -RT_UNSUPPORTED;
    default: return -RT_OTHER;
    }
}
// DOOM text is UTF-8 and Windows expects UTF-16. The results of these
// functions belong to the caller.
static wchar_t *to_wide(const char *text, uintptr_t length) {
    int count = length ? MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, text, (int)length, NULL, 0) : 0;
    if (length && !count) return NULL;
    wchar_t *wide = malloc(((size_t)count + 1) * sizeof *wide);
    if (!wide) return NULL;
    if (count) MultiByteToWideChar(CP_UTF8, 0, text, (int)length, wide, count);
    wide[count] = 0;
    return wide;
}
static char *to_narrow(const wchar_t *wide) {
    int count = WideCharToMultiByte(CP_UTF8, 0, wide, -1, NULL, 0, NULL, NULL);
    char *text = count ? malloc((size_t)count) : NULL;
    if (text) WideCharToMultiByte(CP_UTF8, 0, wide, -1, text, count, NULL, NULL);
    return text;
}
#endif

// Process state

static int argument_count;
static char **arguments;
#if defined(_WIN32)
static UINT console_encoding;
static void restore_console(void) {
    if (console_encoding) SetConsoleOutputCP(console_encoding);
}
#endif

// Key for the hashes of maps. Libraries without a start keep this value.
uint64_t doom_rt_secret = 0x243F6A8885A308D3;
int64_t doom_rt_random(uint8_t *to, uintptr_t count);

// Without help, the system ends a program that uses up its stack without a word.
#if defined(_WIN32) || defined(__APPLE__) || defined(__linux__)
#define WATCHES_STACK 1
#else
#define WATCHES_STACK 0
#endif
#define RESERVE_SIZE 65536

#if WATCHES_STACK
static void stack_is_full(void) {
    static const char message[] = "stack overflow";
    doom_rt_panic((doom_str){(const uint8_t *)message, sizeof message - 1}, "a function that calls itself too often, or has very large variables");
}
#endif

#if WATCHES_STACK && defined(_WIN32)
static LONG CALLBACK on_exception(EXCEPTION_POINTERS *details) {
    if (details->ExceptionRecord->ExceptionCode == EXCEPTION_STACK_OVERFLOW) stack_is_full();
    return EXCEPTION_CONTINUE_SEARCH;
}
static void *watch_stack(bool first) {
    // Room for the message when everything else is used.
    ULONG size = RESERVE_SIZE;
    SetThreadStackGuarantee(&size);
    if (first) AddVectoredExceptionHandler(0, on_exception);
    return NULL;
}
static void leave_stack(void *reserve) { (void)reserve; }
#elif WATCHES_STACK
// Lowest address of the stack of this thread, or 0 when it is not known.
static _Thread_local uintptr_t stack_end;
// What handled these signals before, such as the address sanitizer.
static struct sigaction before_segment, before_bus;

static void on_bad_access(int number, siginfo_t *info, void *context) {
    (void)context;
    uintptr_t place = (uintptr_t)info->si_addr;
    // Large functions can miss the page right behind the end.
    if (stack_end && place < stack_end + RESERVE_SIZE && place + (1u << 20) >= stack_end) stack_is_full();
    // Anything else happens again at once, as if nobody had looked.
    sigaction(number, number == SIGBUS ? &before_bus : &before_segment, NULL);
}

static void *watch_stack(bool first) {
#if defined(__APPLE__)
    stack_end = (uintptr_t)pthread_get_stackaddr_np(pthread_self()) - pthread_get_stacksize_np(pthread_self());
#else
    pthread_attr_t attributes;
    void *low = NULL;
    size_t size = 0;
    if (pthread_getattr_np(pthread_self(), &attributes) != 0) return NULL;
    pthread_attr_getstack(&attributes, &low, &size);
    pthread_attr_destroy(&attributes);
    stack_end = (uintptr_t)low;
    struct rlimit limit;
    // The first stack grows until this limit.
    if (first) stack_end = getrlimit(RLIMIT_STACK, &limit) == 0 && limit.rlim_cur != RLIM_INFINITY ? stack_end + size - limit.rlim_cur : 0;
#endif
    // The handler cannot use the stack that is full, and others may have
    // prepared another one already.
    stack_t known = {0};
    stack_t reserve = {.ss_sp = NULL, .ss_size = RESERVE_SIZE};
    if (sigaltstack(NULL, &known) != 0 || (known.ss_flags & SS_DISABLE)) {
        reserve.ss_sp = malloc(RESERVE_SIZE);
        if (!reserve.ss_sp || sigaltstack(&reserve, NULL) != 0) {
            free(reserve.ss_sp);
            return NULL;
        }
    }
    if (first) {
        struct sigaction action = {.sa_sigaction = on_bad_access, .sa_flags = SA_SIGINFO | SA_ONSTACK};
        sigemptyset(&action.sa_mask);
        sigaction(SIGSEGV, &action, &before_segment);
        sigaction(SIGBUS, &action, &before_bus);
    }
    return reserve.ss_sp;
}
static void leave_stack(void *reserve) {
    if (!reserve) return;
    stack_t none = {.ss_flags = SS_DISABLE, .ss_size = RESERVE_SIZE};
    sigaltstack(&none, NULL);
    free(reserve);
}
#else
static void *watch_stack(bool first) { return (void)first, NULL; }
static void leave_stack(void *reserve) { (void)reserve; }
#endif

void doom_rt_start(int argc, char **argv) {
    watch_stack(true);
    doom_rt_random((uint8_t *)&doom_rt_secret, sizeof doom_rt_secret);
    argument_count = argc;
    arguments = argv;
#if defined(_WIN32)
    _setmode(0, _O_BINARY);
    _setmode(1, _O_BINARY);
    _setmode(2, _O_BINARY);
    if (GetConsoleOutputCP() != CP_UTF8) {
        console_encoding = GetConsoleOutputCP();
        SetConsoleOutputCP(CP_UTF8);
        atexit(restore_console);
    }
    // Old consoles only understand the codes for colors when asked.
    const DWORD outputs[] = {STD_OUTPUT_HANDLE, STD_ERROR_HANDLE};
    for (int index = 0; index < 2; index++) {
        DWORD mode = 0;
        HANDLE console = GetStdHandle(outputs[index]);
        if (GetConsoleMode(console, &mode)) SetConsoleMode(console, mode | 4);
    }
    // The arguments of main use the encoding of the system.
    typedef wchar_t **(WINAPI * split)(const wchar_t *, int *);
    split parse = (split)(void *)GetProcAddress(LoadLibraryExA("shell32.dll", NULL, LOAD_LIBRARY_SEARCH_SYSTEM32), "CommandLineToArgvW");
    int count = 0;
    wchar_t **wide = parse ? parse(GetCommandLineW(), &count) : NULL;
    char **converted = wide ? calloc((size_t)count + 1, sizeof *converted) : NULL;
    for (int index = 0; converted && index < count; index++) {
        converted[index] = to_narrow(wide[index]);
        if (!converted[index]) converted[index] = "";
    }
    if (converted) {
        argument_count = count;
        arguments = converted;
    }
    LocalFree(wide);
#elif !defined(__wasi__)
    signal(SIGPIPE, SIG_IGN);
#endif
}

int64_t doom_rt_terminal_mode(uint32_t mode);

int32_t doom_rt_finish(int32_t status) {
    fflush(NULL);
    return status;
}

int64_t doom_rt_open(const uint8_t *path, uintptr_t length, uint32_t mode);
int64_t doom_rt_write(int64_t file, const uint8_t *from, uintptr_t count);
int64_t doom_rt_close(int64_t file);

// The panic that the running test expects, and the file that notes passed tests.
static const char *expected_panic;
static int64_t test_progress = -1;

static void pass_test(void) {
    puts("ok");
    fflush(stdout);
    if (test_progress >= 0) doom_rt_write(test_progress, (const uint8_t *)".", 1);
}

static bool is_expected(doom_str message) {
    uintptr_t length = expected_panic ? strlen(expected_panic) : 0;
    if (!expected_panic || message.len < length) return false;
    for (uintptr_t i = 0; i + length <= message.len; i++)
        if (memcmp(message.ptr + i, expected_panic, length) == 0) return true;
    return false;
}

DOOM_COLD void doom_rt_panic(doom_str message, const char *place) {
    if (is_expected(message)) {
        // Nothing can go on after a panic, so the caller starts the next test.
        pass_test();
        _Exit(102);
    }
    fflush(stdout);
    fprintf(stderr, "panic: %.*s\n  at %s\n", (int)message.len, (const char *)message.ptr, place);
    if (expected_panic) fprintf(stderr, "  the test expects a panic with \"%s\"\n", expected_panic);
    fflush(stderr);
#if defined(_WIN32)
    restore_console();
#endif
    doom_rt_terminal_mode(0);
    if (getenv("DOOM_ABORT")) abort();
    _Exit(101);
}

// Operating system times 256 plus processor, matching std/os.dm.
int32_t doom_rt_platform(void) {
#if defined(__APPLE__)
    int32_t system = 2;
#elif defined(_WIN32)
    int32_t system = 3;
#elif defined(__wasi__)
    int32_t system = 4;
#elif defined(__linux__)
    int32_t system = 1;
#else
    int32_t system = 0;
#endif
#if defined(__x86_64__)
    int32_t processor = 1;
#elif defined(__aarch64__)
    int32_t processor = 2;
#elif defined(__wasm32__)
    int32_t processor = 3;
#elif defined(__riscv) && __riscv_xlen == 64
    int32_t processor = 4;
#else
    int32_t processor = 0;
#endif
    return system * 256 + processor;
}

// Paths larger than the caller's buffer report an invalid argument.
static int64_t copy_text(const char *text, uint8_t *to, uintptr_t limit) {
    uintptr_t count = strlen(text);
    if (count > limit) return -RT_INVALID;
    memcpy(to, text, count);
    return (int64_t)count;
}
#define PATH_LIMIT 4096
#if defined(_WIN32)
// Paths of the system use forward slashes and no `\\?\` prefix.
static int64_t copy_path(const wchar_t *path, uint8_t *to, uintptr_t limit) {
    bool network = wcsncmp(path, L"\\\\?\\UNC\\", 8) == 0;
    if (network) path += 6;
    else if (wcsncmp(path, L"\\\\?\\", 4) == 0) path += 4;
    char *text = to_narrow(path);
    if (!text) return -RT_INVALID;
    for (char *at = text; *at; at++)
        if (*at == '\\') *at = '/';
    if (network) text[0] = '/';
    int64_t count = copy_text(text, to, limit);
    free(text);
    return count;
}
#endif

// Path of the running program.
int64_t doom_rt_executable(uint8_t *to, uintptr_t limit) {
#if defined(_WIN32)
    wchar_t name[PATH_LIMIT];
    DWORD count = GetModuleFileNameW(NULL, name, PATH_LIMIT);
    return count == 0 || count >= PATH_LIMIT ? -RT_OTHER : copy_path(name, to, limit);
#elif defined(__APPLE__)
    uint32_t size = (uint32_t)limit;
    return _NSGetExecutablePath((char *)to, &size) == 0 ? (int64_t)strlen((const char *)to) : -RT_OTHER;
#elif defined(__linux__)
    ssize_t count = readlink("/proc/self/exe", (char *)to, limit);
    return count < 0 ? status_of(errno) : (int64_t)count;
#else
    (void)to;
    (void)limit;
    return -RT_UNSUPPORTED;
#endif
}

// Run compiled tests in order, starting at the index in the first argument.
// The file in the second argument receives one byte per passed test, so the
// caller can skip a test that stopped the program and continue after it. The
// status is 102 after a panic that a test expected.
int32_t doom_rt_run_tests(const doom_test *tests, uintptr_t count) {
    uintptr_t start = argument_count > 1 ? strtoul(arguments[1], NULL, 10) : 0;
    const uint8_t *path = argument_count > 2 ? (const uint8_t *)arguments[2] : NULL;
    test_progress = path ? doom_rt_open(path, strlen((const char *)path), 2 | 4 | 32) : -1;
    for (uintptr_t i = start; i < count; i++) {
        printf("test %s ... ", tests[i].name);
        fflush(stdout);
        expected_panic = tests[i].panics;
        tests[i].run();
        expected_panic = NULL;
        if (tests[i].panics) {
            const char *problem = "the test did not panic";
            doom_rt_panic((doom_str){(const uint8_t *)problem, strlen(problem)}, tests[i].place);
        }
        pass_test();
    }
    if (test_progress >= 0) doom_rt_close(test_progress);
    return doom_rt_finish(0);
}

int32_t doom_rt_argument_count(void) { return argument_count; }
const uint8_t *doom_rt_argument(int32_t index) {
    return (const uint8_t *)(index >= 0 && index < argument_count ? arguments[index] : "");
}
uintptr_t doom_rt_c_length(const uint8_t *text) { return strlen((const char *)text); }

DOOM_COLD void doom_rt_exit(int32_t status) {
    fflush(NULL);
    exit(status);
}

// Memory. Sizes and alignments travel with every call, so blocks need no
// header.
//
// Small blocks come from lists of free blocks, one for each class of sizes.
// Every thread has lists of its own and does not lock anything to use them.
// Lists are divided into batches. A thread keeps up to two batches of a class
// and exchanges whole ones with the other threads, so that a thread that only
// releases what another one allocates does not collect memory without end.
// Free blocks are reused and stay with the process until it ends.
//
// Sanitizers and tools that observe allocations need the system allocator,
// which -DDOOM_SYSTEM_MALLOC selects.

#if defined(__has_feature)
#if __has_feature(address_sanitizer) || __has_feature(thread_sanitizer) || __has_feature(memory_sanitizer)
#define DOOM_SYSTEM_MALLOC 1
#endif
#endif
#if defined(__SANITIZE_ADDRESS__) || defined(__SANITIZE_THREAD__)
#define DOOM_SYSTEM_MALLOC 1
#endif

static void *system_allocate(uintptr_t size, uintptr_t align) {
    if (align <= 16) return malloc(size);
#if defined(_WIN32)
    return _aligned_malloc(size, align);
#else
    return aligned_alloc(align, (size + align - 1) / align * align);
#endif
}

static void system_release(void *pointer, uintptr_t align) {
#if defined(_WIN32)
    if (align > 16) {
        _aligned_free(pointer);
        return;
    }
#else
    (void)align;
#endif
    free(pointer);
}

#if defined(DOOM_SYSTEM_MALLOC)
static inline bool is_small(uintptr_t size, uintptr_t align) {
    (void)size;
    (void)align;
    return false;
}
static inline uint32_t class_of(uintptr_t size) { (void)size; return 0; }
static void *small_allocate(uintptr_t size) { (void)size; return NULL; }
static void small_release(void *pointer, uintptr_t size) { (void)pointer; (void)size; }
#else

enum {
    SMALL_SIZE = 2048,
    // Steps of 16 bytes up to 128, then four steps for each doubling.
    CLASS_COUNT = 24,
    BATCH_BYTES = 16384,
    FIRST_CHUNK = 32768,
    LAST_CHUNK = 1048576,
};

typedef struct block {
    struct block *next;
    // Set in the first block of a batch that waits in the shared pool.
    struct block *next_batch;
} block;

typedef struct {
    block *free;
    // A complete batch, or NULL.
    block *spare;
    uint32_t count;
} size_class;

typedef struct {
    size_class classes[CLASS_COUNT];
    // Memory that was never used.
    char *fresh;
    char *end;
    uintptr_t chunk;
    bool watched;
} heap;

static _Thread_local heap local_heap;
static block *shared_batches[CLASS_COUNT];

#if defined(__wasi__)
static void lock_shared(void) {}
static void unlock_shared(void) {}
static void watch_thread(void) {}
#else
static void leave_heap(void);
#if defined(_WIN32)
static SRWLOCK shared_lock = SRWLOCK_INIT;
static INIT_ONCE shared_once = INIT_ONCE_STATIC_INIT;
static DWORD shared_key;
static void lock_shared(void) { AcquireSRWLockExclusive(&shared_lock); }
static void unlock_shared(void) { ReleaseSRWLockExclusive(&shared_lock); }
static void NTAPI thread_ends(void *state) {
    if (state) leave_heap();
}
static BOOL CALLBACK create_key(PINIT_ONCE once, void *parameter, void **context) {
    (void)once;
    (void)parameter;
    (void)context;
    shared_key = FlsAlloc(thread_ends);
    return TRUE;
}
static void watch_thread(void) {
    InitOnceExecuteOnce(&shared_once, create_key, NULL, NULL);
    FlsSetValue(shared_key, &shared_key);
}
#else
static pthread_mutex_t shared_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_once_t shared_once = PTHREAD_ONCE_INIT;
static pthread_key_t shared_key;
static void lock_shared(void) { pthread_mutex_lock(&shared_lock); }
static void unlock_shared(void) { pthread_mutex_unlock(&shared_lock); }
static void thread_ends(void *state) {
    (void)state;
    leave_heap();
}
static void create_key(void) { pthread_key_create(&shared_key, thread_ends); }
static void watch_thread(void) {
    pthread_once(&shared_once, create_key);
    pthread_setspecific(shared_key, &shared_key);
}
#endif

// Leave the free blocks of a thread that ends to the others.
static void leave_heap(void) {
    heap *own = &local_heap;
    lock_shared();
    for (uint32_t class = 0; class < CLASS_COUNT; class++) {
        block *lists[] = {own->classes[class].free, own->classes[class].spare};
        for (int i = 0; i < 2; i++) {
            if (!lists[i]) continue;
            lists[i]->next_batch = shared_batches[class];
            __atomic_store_n(&shared_batches[class], lists[i], __ATOMIC_RELAXED);
        }
    }
    unlock_shared();
    char *fresh = own->fresh;
    uintptr_t rest = (uintptr_t)(own->end - fresh);
    memset(own, 0, sizeof *own);
    // The unused end of the chunk becomes blocks of the largest class.
    block *first = NULL;
    for (; rest >= SMALL_SIZE; rest -= SMALL_SIZE, fresh += SMALL_SIZE) {
        ((block *)fresh)->next = first;
        first = (block *)fresh;
    }
    if (!first) return;
    lock_shared();
    first->next_batch = shared_batches[CLASS_COUNT - 1];
    __atomic_store_n(&shared_batches[CLASS_COUNT - 1], first, __ATOMIC_RELAXED);
    unlock_shared();
}
#endif

static inline bool is_small(uintptr_t size, uintptr_t align) { return size <= SMALL_SIZE && align <= 16; }

static inline uint32_t class_of(uintptr_t size) {
    if (size <= 128) return (uint32_t)((size - 1) >> 4);
    uint32_t last = (uint32_t)(size - 1);
    uint32_t shift = 29 - (uint32_t)__builtin_clz(last);
    return (shift - 5) * 4 + 8 + ((last >> shift) & 3);
}

static inline uintptr_t class_size(uint32_t class) {
    if (class < 8) return (class + 1) * 16;
    uint32_t shift = (class - 8) / 4 + 5;
    return (uintptr_t)(class % 4 + 5) << shift;
}

static __attribute__((noinline)) void *refill(uint32_t class) {
    heap *own = &local_heap;
    size_class *list = &own->classes[class];
    if (!own->watched) {
        own->watched = true;
        watch_thread();
    }
    block *found = list->spare;
    list->spare = NULL;
    if (!found && __atomic_load_n(&shared_batches[class], __ATOMIC_RELAXED)) {
        lock_shared();
        found = shared_batches[class];
        if (found) __atomic_store_n(&shared_batches[class], found->next_batch, __ATOMIC_RELAXED);
        unlock_shared();
    }
    if (found) {
        list->free = found->next;
        list->count = 0;
        return found;
    }
    uintptr_t size = class_size(class);
    if ((uintptr_t)(own->end - own->fresh) < size) {
        own->chunk = own->chunk ? own->chunk * 2 : FIRST_CHUNK;
        if (own->chunk > LAST_CHUNK) own->chunk = LAST_CHUNK;
        char *chunk = malloc(own->chunk);
        if (!chunk) return NULL;
        own->fresh = chunk;
        own->end = chunk + own->chunk;
    }
    void *result = own->fresh;
    own->fresh += size;
    return result;
}

static inline void *small_allocate(uintptr_t size) {
    uint32_t class = class_of(size);
    size_class *list = &local_heap.classes[class];
    block *found = list->free;
    if (__builtin_expect(!found, 0)) return refill(class);
    list->free = found->next;
    if (list->count) list->count--;
    return found;
}

// Put a complete batch aside, and the one before it into the shared pool.
static __attribute__((noinline)) void retire(uint32_t class) {
    heap *own = &local_heap;
    size_class *list = &own->classes[class];
    if (!own->watched) {
        own->watched = true;
        watch_thread();
    }
    if (list->spare) {
        lock_shared();
        list->spare->next_batch = shared_batches[class];
        __atomic_store_n(&shared_batches[class], list->spare, __ATOMIC_RELAXED);
        unlock_shared();
    }
    list->spare = list->free;
    list->free = NULL;
    list->count = 0;
}

static inline void small_release(void *pointer, uintptr_t size) {
    uint32_t class = class_of(size);
    size_class *list = &local_heap.classes[class];
    ((block *)pointer)->next = list->free;
    list->free = pointer;
    if (__builtin_expect(++list->count * class_size(class) >= BATCH_BYTES, 0)) retire(class);
}
#endif

void *doom_rt_allocate(uintptr_t size, uintptr_t align) {
    if (size == 0) return (void *)align;
    return is_small(size, align) ? small_allocate(size) : system_allocate(size, align);
}

void doom_rt_release(void *pointer, uintptr_t size, uintptr_t align) {
    if (size == 0) return;
    if (is_small(size, align)) small_release(pointer, size);
    else system_release(pointer, align);
}

void *doom_rt_reallocate(void *pointer, uintptr_t old_size, uintptr_t size, uintptr_t align) {
    if (old_size == 0) return doom_rt_allocate(size, align);
    if (size == 0) {
        doom_rt_release(pointer, old_size, align);
        return (void *)align;
    }
    bool was_small = is_small(old_size, align);
    bool small = is_small(size, align);
    if (was_small && small && class_of(old_size) == class_of(size)) return pointer;
    if (!was_small && !small && align <= 16) return realloc(pointer, size);
    void *grown = doom_rt_allocate(size, align);
    if (!grown) return NULL;
    memcpy(grown, pointer, old_size < size ? old_size : size);
    doom_rt_release(pointer, old_size, align);
    return grown;
}

// Files

#if defined(_WIN32)
// Long paths need a prefix that turns off their normalization.
static int c_path(wchar_t *out, const uint8_t *path, uintptr_t length) {
    if (length == 0 || length >= PATH_LIMIT - 8 || memchr(path, 0, length)) return 0;
    int count = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, (const char *)path, (int)length, out, PATH_LIMIT - 1);
    if (count <= 0) return 0;
    out[count] = 0;
    if (wcsncmp(out, L"\\\\", 2) == 0) return 1;
    // The system adds the current directory to other paths, and its limit
    // counts for both together.
    bool absolute = count > 2 && out[1] == ':' && (out[2] == '\\' || out[2] == '/');
    if ((DWORD)count + (absolute ? 0 : GetCurrentDirectoryW(0, NULL)) < 240) return 1;
    wchar_t full[PATH_LIMIT];
    DWORD size = GetFullPathNameW(out, PATH_LIMIT - 4, full, NULL);
    if (size == 0 || size >= PATH_LIMIT - 4) return 0;
    wcscpy(out, L"\\\\?\\");
    wcscpy(out + 4, full);
    return 1;
}
#define WITH_PATH(name)       \
    wchar_t name[PATH_LIMIT]; \
    if (!c_path(name, path, length)) return -RT_INVALID
#else
static int c_path(char *out, const uint8_t *path, uintptr_t length) {
    if (length == 0 || length >= PATH_LIMIT || memchr(path, 0, length)) return 0;
    memcpy(out, path, length);
    out[length] = 0;
    return 1;
}
#define WITH_PATH(name)      \
    char name[PATH_LIMIT];   \
    if (!c_path(name, path, length)) return -RT_INVALID
#endif

// Mode bits: 1 read, 2 write, 4 create, 8 truncate, 16 exclusive, 32 append,
// 64 only for this user.
int64_t doom_rt_open(const uint8_t *path, uintptr_t length, uint32_t mode) {
    WITH_PATH(name);
#if defined(_WIN32)
    DWORD access = (mode & 1 ? GENERIC_READ : 0) | (mode & 32 ? FILE_APPEND_DATA | SYNCHRONIZE : mode & 2 ? GENERIC_WRITE : 0);
    DWORD action = mode & 16 ? CREATE_NEW : mode & 4 ? (mode & 8 ? CREATE_ALWAYS : OPEN_ALWAYS) : mode & 8 ? TRUNCATE_EXISTING : OPEN_EXISTING;
    DWORD share = FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE;
    HANDLE handle = CreateFileW(name, access, share, NULL, action, FILE_ATTRIBUTE_NORMAL, NULL);
    if (handle == INVALID_HANDLE_VALUE) return windows_status(GetLastError());
    int file = _open_osfhandle((intptr_t)handle, _O_BINARY | _O_NOINHERIT | (mode & 32 ? _O_APPEND : 0) | (mode & 2 ? 0 : _O_RDONLY));
    if (file < 0) CloseHandle(handle);
    return file < 0 ? status_of(errno) : file;
#else
    int flags = O_BINARY | O_CLOEXEC;
    flags |= (mode & 3) == 3 ? O_RDWR : (mode & 2) ? O_WRONLY : O_RDONLY;
    if (mode & 4) flags |= O_CREAT;
    if (mode & 8) flags |= O_TRUNC;
    if (mode & 16) flags |= O_EXCL;
    if (mode & 32) flags |= O_APPEND;
    int file = open(name, flags, mode & 64 ? 0600 : 0666);
    return file < 0 ? status_of(errno) : file;
#endif
}
int64_t doom_rt_close(int64_t file) { return close((int)file) < 0 ? status_of(errno) : 0; }

int64_t doom_rt_read(int64_t file, uint8_t *to, uintptr_t count) {
    if (count > 0x40000000) count = 0x40000000;
    for (;;) {
        int64_t done = read((int)file, to, count);
        if (done >= 0) return done;
        if (errno != EINTR) return status_of(errno);
    }
}
int64_t doom_rt_write(int64_t file, const uint8_t *from, uintptr_t count) {
    if (count > 0x40000000) count = 0x40000000;
    for (;;) {
        int64_t done = write((int)file, from, count);
        if (done >= 0) return done;
#if defined(_WIN32)
        if (_doserrno == ERROR_NO_DATA || _doserrno == ERROR_BROKEN_PIPE) return -RT_BROKEN_PIPE;
#endif
        if (errno != EINTR) return status_of(errno);
    }
}
int64_t doom_rt_seek(int64_t file, int64_t offset, int32_t from) {
    int whence = from == 0 ? SEEK_SET : from == 1 ? SEEK_CUR : SEEK_END;
#if defined(_WIN32)
    int64_t at = _lseeki64((int)file, offset, whence);
#else
    int64_t at = lseek((int)file, offset, whence);
#endif
    return at < 0 ? status_of(errno) : at;
}
int64_t doom_rt_sync(int64_t file) {
#if defined(_WIN32)
    return _commit((int)file) < 0 ? status_of(errno) : 0;
#else
    return fsync((int)file) < 0 ? status_of(errno) : 0;
#endif
}
// Mode 0 gives a lock back, 1 shares it, and 2 excludes everyone else.
int64_t doom_rt_lock(int64_t file, uint32_t mode, bool wait) {
#if defined(_WIN32)
    HANDLE handle = (HANDLE)_get_osfhandle((int)file);
    OVERLAPPED at = {0};
    // Another lock of the same file would come on top of the old one.
    BOOL held = UnlockFileEx(handle, 0, MAXDWORD, MAXDWORD, &at);
    if (!mode) return held || GetLastError() == ERROR_NOT_LOCKED ? 0 : windows_status(GetLastError());
    DWORD flags = (mode == 2 ? LOCKFILE_EXCLUSIVE_LOCK : 0) | (wait ? 0 : LOCKFILE_FAIL_IMMEDIATELY);
    if (LockFileEx(handle, flags, 0, MAXDWORD, MAXDWORD, &at)) return 0;
    DWORD error = GetLastError();
    return error == ERROR_LOCK_VIOLATION || error == ERROR_IO_PENDING ? -RT_WOULD_BLOCK : windows_status(error);
#elif defined(__wasi__)
    (void)file, (void)mode, (void)wait;
    return -RT_UNSUPPORTED;
#else
    int action = mode == 0 ? LOCK_UN : (mode == 1 ? LOCK_SH : LOCK_EX) | (wait ? 0 : LOCK_NB);
    int result;
    do { result = flock((int)file, action); } while (result < 0 && errno == EINTR && wait);
    return result < 0 ? (errno == EWOULDBLOCK ? -RT_WOULD_BLOCK : status_of(errno)) : 0;
#endif
}
int64_t doom_rt_is_terminal(int64_t file) { return isatty((int)file) ? 1 : 0; }

int64_t doom_rt_terminal_size(int64_t file, uint32_t *columns, uint32_t *rows) {
#if defined(__wasi__)
    (void)file, (void)columns, (void)rows;
    return -RT_UNSUPPORTED;
#elif defined(_WIN32)
    CONSOLE_SCREEN_BUFFER_INFO info;
    if (!GetConsoleScreenBufferInfo((HANDLE)_get_osfhandle((int)file), &info)) return -RT_UNSUPPORTED;
    *columns = (uint32_t)(info.srWindow.Right - info.srWindow.Left + 1);
    *rows = (uint32_t)(info.srWindow.Bottom - info.srWindow.Top + 1);
    return 0;
#else
    struct winsize size;
    if (ioctl((int)file, TIOCGWINSZ, &size) < 0) return -RT_UNSUPPORTED;
    *columns = size.ws_col;
    *rows = size.ws_row;
    return 0;
#endif
}

#if !defined(__wasi__)
#if defined(_WIN32)
static DWORD first_mode;
static UINT first_input;
#else
static struct termios first_mode;
#endif
static bool changed_mode;
static void restore_terminal(void) { doom_rt_terminal_mode(0); }
#if defined(__linux__)
static void restore_terminal_at_exit(void *unused) { (void)unused, restore_terminal(); }
#endif
#endif
// Modes of the input: 0 as it was, 1 for single keys, 2 for lines that are not
// shown. Only one thread may do this at a time.
int64_t doom_rt_terminal_mode(uint32_t mode) {
#if defined(__wasi__)
    return mode ? -RT_UNSUPPORTED : 0;
#else
    static bool ready;
    if (!mode && !changed_mode) return 0;
#if defined(_WIN32)
    HANDLE console = GetStdHandle(STD_INPUT_HANDLE);
    if (!mode) {
        changed_mode = false;
        SetConsoleCP(first_input);
        return SetConsoleMode(console, first_mode) ? 0 : windows_status(GetLastError());
    }
    if (!changed_mode) {
        if (!GetConsoleMode(console, &first_mode)) return -RT_UNSUPPORTED;
        first_input = GetConsoleCP();
    }
    // Without lines, echo, and handling of Control and "c", and with the codes
    // that other systems send.
    DWORD wanted = mode == 1 ? (first_mode & ~(DWORD)7) | 0x200 : first_mode & ~(DWORD)4;
    if (!SetConsoleMode(console, wanted)) return windows_status(GetLastError());
    SetConsoleCP(CP_UTF8);
#else
    if (!mode) {
        changed_mode = false;
        return tcsetattr(0, TCSADRAIN, &first_mode) < 0 ? status_of(errno) : 0;
    }
    if (!changed_mode && tcgetattr(0, &first_mode) < 0) return status_of(errno);
    struct termios wanted = first_mode;
    if (mode == 1) {
        // Output stays the same, so that lines still begin on the left.
        wanted.c_iflag &= ~(tcflag_t)(BRKINT | ICRNL | INLCR | IGNCR | ISTRIP | IXON);
        wanted.c_lflag &= ~(tcflag_t)(ECHO | ECHONL | ICANON | IEXTEN | ISIG);
        wanted.c_cc[VMIN] = 1;
        wanted.c_cc[VTIME] = 0;
    } else {
        wanted.c_lflag &= ~(tcflag_t)ECHO;
    }
    if (tcsetattr(0, TCSADRAIN, &wanted) < 0) return status_of(errno);
#endif
    changed_mode = true;
#if defined(__linux__)
    // `atexit` is in a library of its own there, which our linker does not read.
    extern int __cxa_atexit(void (*function)(void *), void *argument, void *library);
    if (!ready) __cxa_atexit(restore_terminal_at_exit, NULL, NULL);
#else
    if (!ready) atexit(restore_terminal);
#endif
    ready = true;
    return 0;
#endif
}

// Whether the input has something to read within a time.
int64_t doom_rt_terminal_wait(int64_t milliseconds) {
#if defined(__wasi__)
    (void)milliseconds;
    return -RT_UNSUPPORTED;
#elif defined(_WIN32)
    HANDLE console = GetStdHandle(STD_INPUT_HANDLE);
    ULONGLONG start = GetTickCount64();
    for (;;) {
        int64_t rest = milliseconds - (int64_t)(GetTickCount64() - start);
        DWORD found = WaitForSingleObject(console, rest < 0 ? 0 : rest > INT_MAX ? INT_MAX : (DWORD)rest);
        if (found == WAIT_TIMEOUT) return 0;
        if (found != WAIT_OBJECT_0) return windows_status(GetLastError());
        // Changes of the window and released keys give nothing to read.
        INPUT_RECORD record;
        DWORD count = 0;
        if (!PeekConsoleInputW(console, &record, 1, &count)) return windows_status(GetLastError());
        if (!count) continue;
        if (record.EventType == KEY_EVENT && record.Event.KeyEvent.bKeyDown && record.Event.KeyEvent.uChar.UnicodeChar) return 1;
        ReadConsoleInputW(console, &record, 1, &count);
    }
#else
    if (milliseconds < 0) milliseconds = 0;
    fd_set files;
    FD_ZERO(&files);
    FD_SET(0, &files);
    struct timeval limit = {(time_t)(milliseconds / 1000), (suseconds_t)(milliseconds % 1000 * 1000)};
    int ready = select(1, &files, NULL, NULL, &limit);
    return ready < 0 ? (errno == EINTR ? 0 : status_of(errno)) : ready;
#endif
}

// Fill kind, size, modification time in nanoseconds, and permission bits.
// Kinds: 1 file, 2 directory, 3 symbolic link, 4 other.
int64_t doom_rt_stat(const uint8_t *path, uintptr_t length, bool follow, int64_t *out) {
    WITH_PATH(name);
#if defined(_WIN32)
    DWORD flags = FILE_FLAG_BACKUP_SEMANTICS | (follow ? 0 : FILE_FLAG_OPEN_REPARSE_POINT);
    DWORD share = FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE;
    HANDLE handle = CreateFileW(name, FILE_READ_ATTRIBUTES, share, NULL, OPEN_EXISTING, flags, NULL);
    DWORD opened = GetLastError();
    // A socket looks like a link that leads nowhere.
    bool is_socket = false;
    if (handle == INVALID_HANDLE_VALUE || !follow) {
        HANDLE own = handle;
        if (own == INVALID_HANDLE_VALUE) own = CreateFileW(name, FILE_READ_ATTRIBUTES, share, NULL, OPEN_EXISTING, flags | FILE_FLAG_OPEN_REPARSE_POINT, NULL);
        if (own == INVALID_HANDLE_VALUE) return windows_status(opened);
        FILE_ATTRIBUTE_TAG_INFO tag;
        is_socket = GetFileInformationByHandleEx(own, FileAttributeTagInfo, &tag, sizeof tag) && tag.ReparseTag == 0x80000023;
        if (handle == INVALID_HANDLE_VALUE && !is_socket) {
            CloseHandle(own);
            return windows_status(opened);
        }
        handle = own;
    }
    BY_HANDLE_FILE_INFORMATION info;
    BOOL known = GetFileInformationByHandle(handle, &info);
    DWORD failure = GetLastError();
    DWORD type = GetFileType(handle);
    CloseHandle(handle);
    if (!known) return windows_status(failure);
    bool link = !follow && (info.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT);
    bool folder = info.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY;
    uint64_t ticks = ((uint64_t)info.ftLastWriteTime.dwHighDateTime << 32) | info.ftLastWriteTime.dwLowDateTime;
    out[0] = is_socket ? 4 : link ? 3 : folder ? 2 : type == FILE_TYPE_DISK ? 1 : 4;
    out[1] = (int64_t)(((uint64_t)info.nFileSizeHigh << 32) | info.nFileSizeLow);
    out[2] = ((int64_t)ticks - 116444736000000000) * 100;
    out[3] = folder ? 0777 : (info.dwFileAttributes & FILE_ATTRIBUTE_READONLY) ? 0444 : 0666;
    return 0;
#else
    struct stat info;
    if ((follow ? stat(name, &info) : lstat(name, &info)) < 0) return status_of(errno);
    out[0] = S_ISREG(info.st_mode) ? 1 : S_ISDIR(info.st_mode) ? 2 : S_ISLNK(info.st_mode) ? 3 : 4;
#if defined(__APPLE__)
    out[2] = (int64_t)info.st_mtimespec.tv_sec * 1000000000 + info.st_mtimespec.tv_nsec;
#else
    out[2] = (int64_t)info.st_mtim.tv_sec * 1000000000 + info.st_mtim.tv_nsec;
#endif
    out[1] = (int64_t)info.st_size;
    out[3] = (int64_t)(info.st_mode & 07777);
    return 0;
#endif
}
int64_t doom_rt_set_mode(const uint8_t *path, uintptr_t length, uint32_t mode) {
    WITH_PATH(name);
#if defined(__wasi__)
    (void)mode;
    return -RT_UNSUPPORTED;
#elif defined(_WIN32)
    return _wchmod(name, mode & 0200 ? _S_IREAD | _S_IWRITE : _S_IREAD) < 0 ? status_of(errno) : 0;
#else
    return chmod(name, (int)mode) < 0 ? status_of(errno) : 0;
#endif
}
int64_t doom_rt_make_directory(const uint8_t *path, uintptr_t length) {
    WITH_PATH(name);
#if defined(_WIN32)
    return CreateDirectoryW(name, NULL) ? 0 : windows_status(GetLastError());
#else
    return mkdir(name, 0777) < 0 ? status_of(errno) : 0;
#endif
}
// Create a directory that other users cannot open. On Windows, the rights come
// from the parent, which is private for temporary files.
int64_t doom_rt_make_private_directory(const uint8_t *path, uintptr_t length) {
#if defined(_WIN32)
    return doom_rt_make_directory(path, length);
#else
    WITH_PATH(name);
    return mkdir(name, 0700) < 0 ? status_of(errno) : 0;
#endif
}
int64_t doom_rt_remove(const uint8_t *path, uintptr_t length, bool directory) {
    WITH_PATH(name);
#if defined(_WIN32)
    // Like on other systems, the name of an open file is free at once.
    DWORD share = FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE;
    DWORD flags = FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT;
    DWORD attributes = GetFileAttributesW(name);
    if (attributes == INVALID_FILE_ATTRIBUTES) return windows_status(GetLastError());
    // Links to directories are removed like files.
    bool link = attributes & FILE_ATTRIBUTE_REPARSE_POINT;
    bool folder = attributes & FILE_ATTRIBUTE_DIRECTORY;
    if (!link && directory != folder) return directory ? -RT_NOT_DIRECTORY : -RT_IS_DIRECTORY;
    HANDLE handle = CreateFileW(name, DELETE, share, NULL, OPEN_EXISTING, flags, NULL);
    if (handle == INVALID_HANDLE_VALUE) return windows_status(GetLastError());
    // Delete, with POSIX semantics, even when read-only.
    DWORD request = 0x1 | 0x2 | 0x10;
    BOOL done = SetFileInformationByHandle(handle, (FILE_INFO_BY_HANDLE_CLASS)21, &request, sizeof request);
    DWORD failure = GetLastError();
    CloseHandle(handle);
    if (done) return 0;
    if (failure == ERROR_DIR_NOT_EMPTY) return -RT_NOT_EMPTY;
    // Older versions and other file systems.
    return (folder ? RemoveDirectoryW(name) : DeleteFileW(name)) ? 0 : windows_status(GetLastError());
#else
    return (directory ? rmdir(name) : unlink(name)) < 0 ? status_of(errno) : 0;
#endif
}
#if !defined(_WIN32) && !defined(__wasi__)
// Remove a name in an open directory. Names below it are always looked up in
// the directory that was opened, so nobody can lead the way out of the tree
// by replacing a directory with a link.
static int64_t remove_entry(int parent, const char *name) {
    struct stat info;
    if (fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) < 0) return status_of(errno);
    if (!S_ISDIR(info.st_mode)) return unlinkat(parent, name, 0) < 0 ? status_of(errno) : 0;
    int file = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (file < 0) return status_of(errno);
    DIR *entries = fdopendir(file);
    if (!entries) {
        int64_t status = status_of(errno);
        close(file);
        return status;
    }
    int64_t status = 0;
    // Some systems skip names when others are removed while reading, so read
    // again until nothing is left.
    for (bool removed = true; removed && status == 0;) {
        removed = false;
        rewinddir(entries);
        for (;;) {
            errno = 0;
            struct dirent *entry = readdir(entries);
            if (!entry) {
                if (errno) status = status_of(errno);
                break;
            }
            if (strcmp(entry->d_name, ".") == 0 || strcmp(entry->d_name, "..") == 0) continue;
            status = remove_entry(file, entry->d_name);
            // Somebody else can remove files at the same time.
            if (status == -RT_NOT_FOUND) status = 0;
            if (status < 0) break;
            removed = true;
        }
    }
    closedir(entries);
    if (status < 0) return status;
    return unlinkat(parent, name, AT_REMOVEDIR) < 0 ? status_of(errno) : 0;
}
#endif
int64_t doom_rt_remove_tree(const uint8_t *path, uintptr_t length) {
#if defined(_WIN32) || defined(__wasi__)
    (void)path;
    (void)length;
    return -RT_UNSUPPORTED;
#else
    // A slash at the end would follow a link.
    while (length > 1 && path[length - 1] == '/') length--;
    WITH_PATH(name);
    return remove_entry(AT_FDCWD, name);
#endif
}
int64_t doom_rt_rename(const uint8_t *path, uintptr_t length, const uint8_t *target, uintptr_t target_length) {
    WITH_PATH(name);
#if defined(_WIN32)
    wchar_t to[PATH_LIMIT];
    if (!c_path(to, target, target_length)) return -RT_INVALID;
    return MoveFileExW(name, to, MOVEFILE_REPLACE_EXISTING) ? 0 : windows_status(GetLastError());
#else
    char to[PATH_LIMIT];
    if (!c_path(to, target, target_length)) return -RT_INVALID;
    return rename(name, to) < 0 ? status_of(errno) : 0;
#endif
}

// Create a link at a path: another name for the target, or a symbolic link.
int64_t doom_rt_link(const uint8_t *path, uintptr_t length, const uint8_t *target, uintptr_t target_length, bool symbolic) {
    WITH_PATH(name);
#if defined(_WIN32)
    if (!symbolic) {
        wchar_t from[PATH_LIMIT];
        if (!c_path(from, target, target_length)) return -RT_INVALID;
        return CreateHardLinkW(name, from, NULL) ? 0 : windows_status(GetLastError());
    }
    if (target_length == 0 || target_length >= PATH_LIMIT || memchr(target, 0, target_length)) return -RT_INVALID;
    wchar_t *to = to_wide((const char *)target, target_length);
    if (!to) return -RT_INVALID;
    // Links with forward slashes cannot be followed.
    for (wchar_t *at = to; *at; at++)
        if (*at == '/') *at = '\\';
    // Links to directories are of another kind. A relative target counts from
    // the directory of the link.
    bool absolute = to[0] == '\\' || (to[0] && to[1] == ':');
    wchar_t full[PATH_LIMIT * 2];
    size_t start = 0;
    if (!absolute)
        for (size_t index = 0; name[index]; index++)
            if (name[index] == '\\' || name[index] == '/') start = index + 1;
    wmemcpy(full, name, start);
    wcscpy(full + start, to);
    DWORD attributes = GetFileAttributesW(full);
    DWORD flags = attributes != INVALID_FILE_ATTRIBUTES && (attributes & FILE_ATTRIBUTE_DIRECTORY) ? 1 : 0;
    // Since Windows 10, developers need no privilege when they ask for that.
    BOOLEAN done = CreateSymbolicLinkW(name, to, flags | 2);
    if (!done && GetLastError() == ERROR_INVALID_PARAMETER) done = CreateSymbolicLinkW(name, to, flags);
    DWORD failure = GetLastError();
    free(to);
    return done ? 0 : windows_status(failure);
#else
    char to[PATH_LIMIT];
    if (!c_path(to, target, target_length)) return -RT_INVALID;
    return (symbolic ? symlink(to, name) : link(to, name)) < 0 ? status_of(errno) : 0;
#endif
}
int64_t doom_rt_read_link(const uint8_t *path, uintptr_t length, uint8_t *to, uintptr_t limit) {
    WITH_PATH(name);
#if defined(_WIN32)
    DWORD share = FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE;
    DWORD flags = FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT;
    HANDLE handle = CreateFileW(name, 0, share, NULL, OPEN_EXISTING, flags, NULL);
    if (handle == INVALID_HANDLE_VALUE) return windows_status(GetLastError());
    // The kind, two sizes, and the places of two names in the text behind
    // them. Symbolic links have a number more than junctions.
    union {
        DWORD kind;
        WORD words[8192];
    } link;
    DWORD size = 0;
    BOOL known = DeviceIoControl(handle, FSCTL_GET_REPARSE_POINT, NULL, 0, &link, sizeof link, &size, NULL);
    DWORD failure = GetLastError();
    CloseHandle(handle);
    if (!known) return failure == ERROR_NOT_A_REPARSE_POINT ? -RT_INVALID : windows_status(failure);
    bool symbolic = link.kind == IO_REPARSE_TAG_SYMLINK;
    if (!symbolic && link.kind != IO_REPARSE_TAG_MOUNT_POINT) return -RT_INVALID;
    // The name to show, or the other one when it is empty.
    size_t text = symbolic ? 10 : 8;
    size_t start = text + link.words[6] / 2, count = link.words[7] / 2;
    if (!count) {
        start = text + link.words[4] / 2;
        count = link.words[5] / 2;
    }
    if (start + count >= sizeof link / 2) return -RT_INVALID;
    link.words[start + count] = 0;
    return copy_path((const wchar_t *)&link.words[start], to, limit);
#else
    ssize_t count = readlink(name, (char *)to, limit);
    if (count < 0) return status_of(errno);
    return (uintptr_t)count == limit ? -RT_INVALID : (int64_t)count;
#endif
}

int64_t doom_rt_canonical(const uint8_t *path, uintptr_t length, uint8_t *to, uintptr_t limit) {
    WITH_PATH(name);
#if defined(_WIN32)
    DWORD share = FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE;
    HANDLE handle = CreateFileW(name, 0, share, NULL, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, NULL);
    if (handle == INVALID_HANDLE_VALUE) return windows_status(GetLastError());
    wchar_t full[PATH_LIMIT];
    DWORD size = GetFinalPathNameByHandleW(handle, full, PATH_LIMIT, 0);
    DWORD failure = GetLastError();
    CloseHandle(handle);
    if (size == 0) return windows_status(failure);
    return size >= PATH_LIMIT ? -RT_INVALID : copy_path(full, to, limit);
#elif defined(__wasi__)
    if (access(name, F_OK) < 0) return status_of(errno);
    return copy_text(name, to, limit);
#else
    char *full = realpath(name, NULL);
    if (!full) return status_of(errno);
    int64_t count = copy_text(full, to, limit);
    free(full);
    return count;
#endif
}
// Whether two paths lead to the same file, also by different names.
int64_t doom_rt_same_file(const uint8_t *path, uintptr_t length, const uint8_t *other, uintptr_t other_length) {
    WITH_PATH(name);
#if defined(_WIN32)
    wchar_t second[PATH_LIMIT];
    if (!c_path(second, other, other_length)) return -RT_INVALID;
    const wchar_t *names[] = {name, second};
    BY_HANDLE_FILE_INFORMATION known[2];
    for (int index = 0; index < 2; index++) {
        DWORD share = FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE;
        HANDLE handle = CreateFileW(names[index], 0, share, NULL, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, NULL);
        if (handle == INVALID_HANDLE_VALUE) return windows_status(GetLastError());
        BOOL found = GetFileInformationByHandle(handle, &known[index]);
        DWORD failure = GetLastError();
        CloseHandle(handle);
        if (!found) return windows_status(failure);
    }
    return known[0].dwVolumeSerialNumber == known[1].dwVolumeSerialNumber && known[0].nFileIndexHigh == known[1].nFileIndexHigh &&
           known[0].nFileIndexLow == known[1].nFileIndexLow;
#else
    char second[PATH_LIMIT];
    if (!c_path(second, other, other_length)) return -RT_INVALID;
    struct stat first, last;
    if (stat(name, &first) < 0 || stat(second, &last) < 0) return status_of(errno);
    return first.st_dev == last.st_dev && first.st_ino == last.st_ino;
#endif
}
int64_t doom_rt_current_directory(uint8_t *to, uintptr_t limit) {
#if defined(_WIN32)
    wchar_t name[PATH_LIMIT];
    DWORD size = GetCurrentDirectoryW(PATH_LIMIT, name);
    return size == 0 || size >= PATH_LIMIT ? -RT_OTHER : copy_path(name, to, limit);
#else
    char name[PATH_LIMIT];
    if (!getcwd(name, sizeof name)) return status_of(errno);
    return copy_text(name, to, limit);
#endif
}
int64_t doom_rt_change_directory(const uint8_t *path, uintptr_t length) {
    WITH_PATH(name);
#if defined(_WIN32)
    return SetCurrentDirectoryW(name) ? 0 : windows_status(GetLastError());
#else
    return chdir(name) < 0 ? status_of(errno) : 0;
#endif
}

#if defined(_WIN32)
typedef struct {
    HANDLE handle;
    WIN32_FIND_DATAW entry;
    bool ready;
} directory;
#endif

int64_t doom_rt_directory_open(const uint8_t *path, uintptr_t length, void **out) {
#if defined(_WIN32)
    WITH_PATH(pattern);
    if (wcslen(pattern) + 3 >= PATH_LIMIT) return -RT_INVALID;
    wcscat(pattern, L"\\*");
    directory *state = malloc(sizeof *state);
    if (!state) return -RT_OTHER;
    state->handle = FindFirstFileW(pattern, &state->entry);
    if (state->handle == INVALID_HANDLE_VALUE) {
        int64_t status = windows_status(GetLastError());
        free(state);
        return status;
    }
    state->ready = true;
    *out = state;
    return 0;
#else
    WITH_PATH(name);
    DIR *state = opendir(name);
    if (!state) return status_of(errno);
    *out = state;
    return 0;
#endif
}
// Copy the next entry name. Returns its length or zero at the end.
int64_t doom_rt_directory_next(void *state, uint8_t *to, uintptr_t limit) {
#if defined(_WIN32)
    directory *entries = state;
    for (;;) {
        if (!entries->ready && !FindNextFileW(entries->handle, &entries->entry)) return 0;
        entries->ready = false;
        const wchar_t *name = entries->entry.cFileName;
        if (wcscmp(name, L".") == 0 || wcscmp(name, L"..") == 0) continue;
        char *text = to_narrow(name);
        int64_t count = text ? copy_text(text, to, limit) : -RT_INVALID;
        free(text);
        return count;
    }
#else
    for (;;) {
        errno = 0;
        struct dirent *entry = readdir(state);
        if (!entry) return errno ? status_of(errno) : 0;
        const char *name = entry->d_name;
        if (strcmp(name, ".") == 0 || strcmp(name, "..") == 0) continue;
        return copy_text(name, to, limit);
    }
#endif
}
void doom_rt_directory_close(void *state) {
#if defined(_WIN32)
    FindClose(((directory *)state)->handle);
    free(state);
#else
    closedir(state);
#endif
}

// Environment and time

const uint8_t *doom_rt_environment(const uint8_t *path, uintptr_t length) {
#if defined(_WIN32)
    // The caller copies the value before the next call on its thread.
    static __thread char *value;
    free(value);
    value = NULL;
    wchar_t *name = length ? to_wide((const char *)path, length) : NULL;
    DWORD size = name ? GetEnvironmentVariableW(name, NULL, 0) : 0;
    wchar_t *wide = size ? malloc(size * sizeof *wide) : NULL;
    if (wide) {
        wide[0] = 0;
        GetEnvironmentVariableW(name, wide, size);
        value = to_narrow(wide);
    }
    free(wide);
    free(name);
    return (const uint8_t *)value;
#else
    char name[PATH_LIMIT];
    if (!c_path(name, path, length)) return NULL;
    return (const uint8_t *)getenv(name);
#endif
}
int64_t doom_rt_time(bool monotonic) {
#if defined(_WIN32)
    if (monotonic) {
        LARGE_INTEGER rate, count;
        QueryPerformanceFrequency(&rate);
        QueryPerformanceCounter(&count);
        int64_t seconds = count.QuadPart / rate.QuadPart;
        return seconds * 1000000000 + count.QuadPart % rate.QuadPart * 1000000000 / rate.QuadPart;
    }
    FILETIME now;
    GetSystemTimeAsFileTime(&now);
    uint64_t ticks = ((uint64_t)now.dwHighDateTime << 32) | now.dwLowDateTime;
    return ((int64_t)ticks - 116444736000000000) * 100;
#else
    struct timespec now;
    clock_gettime(monotonic ? CLOCK_MONOTONIC : CLOCK_REALTIME, &now);
    return (int64_t)now.tv_sec * 1000000000 + now.tv_nsec;
#endif
}
#if defined(DOOM_RT_SEPARATE)
// Programs with machine code of our own call this. In a program from C, its
// compiler puts the function from doom_rt.h in place of the call, and knows
// what the program looks for.

// Whether some bytes are equal. Most are few, and a call would take longer.
static bool doom_rt_same(const uint8_t *left, const uint8_t *right, uintptr_t count) {
    if (count >= 8) return __builtin_memcmp(left, right, count) == 0;
    if (count >= 4) {
        uint32_t a, b, c, d;
        __builtin_memcpy(&a, left, 4);
        __builtin_memcpy(&b, right, 4);
        // The last part may overlap the first one.
        __builtin_memcpy(&c, left + count - 4, 4);
        __builtin_memcpy(&d, right + count - 4, 4);
        return a == b && c == d;
    }
    return count == 0 || (left[0] == right[0] && left[count / 2] == right[count / 2] && left[count - 1] == right[count - 1]);
}

#if defined(__GNUC__) && defined(__BYTE_ORDER__) && __BYTE_ORDER__ == __ORDER_LITTLE_ENDIAN__
#define DOOM_FINDS_BLOCKS 1
typedef uint8_t bytes16 __attribute__((vector_size(16)));
typedef uint64_t words2 __attribute__((vector_size(16)));

// One to eight bytes as a number, without reading others.
static inline uint64_t doom_rt_few(const uint8_t *text, uintptr_t count) {
    if (count >= 8) {
        uint64_t all;
        __builtin_memcpy(&all, text, 8);
        return all;
    }
    if (count >= 4) {
        // Both parts have the same bytes where they overlap.
        uint32_t first, last;
        __builtin_memcpy(&first, text, 4);
        __builtin_memcpy(&last, text + count - 4, 4);
        return first | (uint64_t)last << (count - 4) * 8;
    }
    return text[0] | (uint64_t)text[count / 2] << count / 2 * 8 | (uint64_t)text[count - 1] << (count - 1) * 8;
}

// The highest bit of each of the first `count` bytes that are zero.
static inline uint64_t doom_rt_zeros(uint64_t bytes, uintptr_t count) {
    const uint64_t low = UINT64_C(0x7F7F7F7F7F7F7F7F);
    return ~(((bytes & low) + low) | bytes | low) & ~UINT64_C(0) >> (8 - count) * 8;
}
#endif

// Offset of the first byte with a value, or the length without one.
static uintptr_t doom_rt_find_byte(const uint8_t *text, uintptr_t length, uint8_t wanted) {
    uintptr_t at = 0;
#if defined(DOOM_FINDS_BLOCKS)
    bytes16 all = (bytes16){0} + wanted;
    for (; length - at >= 16; at += 16) {
        bytes16 part;
        __builtin_memcpy(&part, text + at, 16);
        words2 same = (words2)(part == all);
        if (same[0]) return at + (uintptr_t)__builtin_ctzll(same[0]) / 8;
        if (same[1]) return at + 8 + (uintptr_t)__builtin_ctzll(same[1]) / 8;
    }
    while (at < length) {
        uintptr_t count = length - at < 8 ? length - at : 8;
        uint64_t same = doom_rt_zeros(doom_rt_few(text + at, count) ^ wanted * UINT64_C(0x0101010101010101), count);
        if (same) return at + (uintptr_t)__builtin_ctzll(same) / 8;
        at += count;
    }
#else
    for (; at < length; at++) {
        if (text[at] == wanted) return at;
    }
#endif
    return length;
}

// Offset of the first occurrence of some bytes, or the length without one.
// Many places are compared at once by their first and last wanted byte.
uintptr_t doom_rt_find(const uint8_t *text, uintptr_t length, const uint8_t *wanted, uintptr_t count) {
    if (count == 0) return 0;
    if (count > length) return length;
    if (count == 1) return doom_rt_find_byte(text, length, wanted[0]);
    uintptr_t at = 0, end = length - count + 1;
    uint8_t head = wanted[0], tail = wanted[count - 1];
#if defined(DOOM_FINDS_BLOCKS)
    if (end >= 16) {
        bytes16 heads = (bytes16){0} + head, tails = (bytes16){0} + tail;
        for (; end - at >= 16; at += 16) {
            bytes16 left, right;
            __builtin_memcpy(&left, text + at, 16);
            __builtin_memcpy(&right, text + at + count - 1, 16);
            words2 same = (words2)((left == heads) & (right == tails));
            for (uintptr_t half = 0; half < 2; half++) {
                for (uint64_t bits = same[half] & UINT64_C(0x8080808080808080); bits; bits &= bits - 1) {
                    uintptr_t place = at + half * 8 + (uintptr_t)__builtin_ctzll(bits) / 8;
                    if (doom_rt_same(text + place + 1, wanted + 1, count - 2)) return place;
                }
            }
        }
    }
    uint64_t heads = head * UINT64_C(0x0101010101010101), tails = tail * UINT64_C(0x0101010101010101);
    while (at < end) {
        uintptr_t places = end - at < 8 ? end - at : 8;
        uint64_t left = doom_rt_few(text + at, places), right = doom_rt_few(text + at + count - 1, places);
        for (uint64_t same = doom_rt_zeros((left ^ heads) | (right ^ tails), places); same; same &= same - 1) {
            uintptr_t place = at + (uintptr_t)__builtin_ctzll(same) / 8;
            if (doom_rt_same(text + place + 1, wanted + 1, count - 2)) return place;
        }
        at += places;
    }
#else
    for (; at < end; at++) {
        if (text[at] == head && text[at + count - 1] == tail && doom_rt_same(text + at + 1, wanted + 1, count - 2)) return at;
    }
#endif
    return length;
}
#else
uintptr_t doom_rt_find(const uint8_t *text, uintptr_t length, const uint8_t *wanted, uintptr_t count) {
    return doom_rt_find_bytes(text, length, wanted, count);
}
#endif

void doom_rt_sleep(int64_t nanoseconds) {
    if (nanoseconds <= 0) return;
#if defined(_WIN32)
    // One call can wait for up to 49 days.
    for (int64_t left = nanoseconds / 1000000 + (nanoseconds % 1000000 != 0); left > 0; left -= 1000000000)
        Sleep((DWORD)(left < 1000000000 ? left : 1000000000));
#else
    struct timespec wait = {(time_t)(nanoseconds / 1000000000), (long)(nanoseconds % 1000000000)};
    while (nanosleep(&wait, &wait) < 0 && errno == EINTR) {
    }
#endif
}
int64_t doom_rt_random(uint8_t *to, uintptr_t count) {
#if !defined(_WIN32)
    while (count > 0) {
        uintptr_t chunk = count < 256 ? count : 256;
        if (getentropy(to, chunk) < 0) return status_of(errno);
        to += chunk;
        count -= chunk;
    }
    return 0;
#else
    BOOLEAN(NTAPI * fill)(PVOID, ULONG) =
        (BOOLEAN(NTAPI *)(PVOID, ULONG))(void *)GetProcAddress(LoadLibraryExA("advapi32.dll", NULL, LOAD_LIBRARY_SEARCH_SYSTEM32), "SystemFunction036");
    unsigned char *at = (unsigned char *)to;
    while (count) {
        ULONG part = count > 1u << 30 ? 1u << 30 : (ULONG)count;
        if (!fill || !fill(at, part)) return -RT_OTHER;
        at += part;
        count -= part;
    }
    return 0;
#endif
}

static const double tens[] = {1e0,  1e1,  1e2,  1e3,  1e4,  1e5,  1e6,  1e7,  1e8,  1e9,  1e10, 1e11,
                              1e12, 1e13, 1e14, 1e15, 1e16, 1e17, 1e18, 1e19, 1e20, 1e21, 1e22};

// Write a whole number without zeros at the end as digits.
static void decimal_digits(uint64_t number, int places, char *digits, int *count, int *point) {
    while (number % 10 == 0) {
        number /= 10;
        places--;
    }
    char reversed[20];
    int length = 0;
    for (; number; number /= 10) reversed[length++] = (char)('0' + number % 10);
    for (int index = 0; index < length; index++) digits[index] = reversed[length - 1 - index];
    *count = length;
    *point = length - places;
}

// Most numbers were short decimals before. A whole number below 2^53 divided
// by a power of ten up to 10^22 is rounded once, like reading the decimal, so
// an equal result proves it. No shorter decimal exists, because the fewest
// places are tried first and so few digits always survive.
static bool decimal_quick(double size, bool single, char *digits, int *count, int *point) {
    double limit = single ? 1e6 : 1e15;
    for (int places = 0; places <= 22; places++) {
        double whole = rint(size * tens[places]);
        if (whole >= limit) return false;
        double back = whole / tens[places];
        if (whole > 0 && (single ? (float)back == (float)size : back == size)) {
            decimal_digits((uint64_t)whole, places, digits, count, point);
            return true;
        }
    }
    return false;
}

// The shortest digits that lead back to the number. Every decimal with 15
// digits, or 6 for f32, survives, so there is nothing to find below that,
// except for tiny numbers with less precision.
static void decimal_slow(double size, bool single, char *digits, int *count, int *point) {
    char text[40];
    int precision = single ? (size < 1.2e-38 ? 1 : 6) : (size < 2.3e-308 ? 1 : 15);
    for (;; precision++) {
        snprintf(text, sizeof text, "%.*e", precision - 1, size);
        double back = strtod(text, NULL);
        if (precision >= 17 || (single ? (float)back == (float)size : back == size)) break;
    }
    int length = 0;
    const char *at = text;
    for (; *at && *at != 'e'; at++) {
        if (*at >= '0' && *at <= '9') digits[length++] = *at;
    }
    while (length > 1 && digits[length - 1] == '0') length--;
    *count = length;
    *point = atoi(at + 1) + 1;
}

// Shortest decimal text that reads back as the same value.
int32_t doom_rt_format_f64(double value, uint8_t *to, bool single) {
    char text[40];
    if (isnan(value)) return (int32_t)copy_text("NaN", to, 40);
    if (isinf(value)) return (int32_t)copy_text(value < 0 ? "-Infinity" : "Infinity", to, 40);
    double size = fabs(value);
    char digits[20];
    // The number is 0.DIGITS times ten to the power of `point`.
    int count = 0, point = 0;
    if (size != 0 && !decimal_quick(size, single, digits, &count, &point)) decimal_slow(size, single, digits, &count, &point);
    char *out = text;
    if (signbit(value)) *out++ = '-';
    if (size == 0) {
        memcpy(out, "0.0", 3);
        out += 3;
    } else if (size >= 1e-5 && size < 1e17) {
        if (point <= 0) *out++ = '0';
        // Large numbers show all digits that they have.
        else if (count < point) out += snprintf(out, 20, "%llu", (unsigned long long)size);
        else for (int index = 0; index < point; index++) *out++ = digits[index];
        *out++ = '.';
        for (int index = point; index < 0; index++) *out++ = '0';
        if (count <= point) *out++ = '0';
        for (int index = point > 0 ? point : 0; index < count; index++) *out++ = digits[index];
    } else {
        *out++ = digits[0];
        if (count > 1) *out++ = '.';
        for (int index = 1; index < count; index++) *out++ = digits[index];
        out += snprintf(out, 8, "e%+03d", point - 1);
    }
    *out = 0;
    return (int32_t)copy_text(text, to, 40);
}
int32_t doom_rt_format_fixed(double value, int32_t places, uint8_t *to, uintptr_t limit) {
    int count = snprintf((char *)to, limit, "%.*f", places, value);
    return count < 0 || (uintptr_t)count >= limit ? -1 : count;
}
// The text has already been validated as a decimal float.
double doom_rt_parse_f64(const uint8_t *text, uintptr_t length) {
    // Few digits with a small exponent are exact in both parts, so one
    // operation rounds them correctly.
    uint64_t whole = 0;
    int64_t exponent = 0;
    uintptr_t at = 0;
    bool negative = length > 0 && text[0] == '-', fraction = false;
    if (length > 0 && (text[0] == '-' || text[0] == '+')) at++;
    uintptr_t start = at;
    for (; at < length && at - start < 19; at++) {
        if (text[at] == '.' && !fraction) fraction = true;
        else if (text[at] >= '0' && text[at] <= '9') {
            whole = whole * 10 + (uint64_t)(text[at] - '0');
            exponent -= fraction;
        } else break;
    }
    if (at < length && at > start && (text[at] == 'e' || text[at] == 'E')) {
        uintptr_t place = at + 1;
        bool down = place < length && text[place] == '-';
        if (place < length && (text[place] == '-' || text[place] == '+')) place++;
        int64_t given = 0;
        uintptr_t first = place;
        for (; place < length && place - first < 4 && text[place] >= '0' && text[place] <= '9'; place++) given = given * 10 + (text[place] - '0');
        if (place == length && place > first) {
            exponent += down ? -given : given;
            at = length;
        }
    }
    if (at == length && at > start && whole <= (uint64_t)1 << 53 && exponent >= -22 && exponent <= 22) {
        double value = exponent < 0 ? (double)whole / tens[-exponent] : (double)whole * tens[exponent];
        return negative ? -value : value;
    }
    char buffer[512];
    if (length >= sizeof buffer) return NAN;
    memcpy(buffer, text, length);
    buffer[length] = 0;
    return strtod(buffer, NULL);
}

// Processes

#if !defined(__wasi__)
static char variable_letter(char letter) {
#if defined(_WIN32)
    return letter >= 'a' && letter <= 'z' ? letter - 32 : letter;
#else
    return letter;
#endif
}
static bool same_variable(const char *left, const char *right) {
    while (*left && variable_letter(*left) == variable_letter(*right) && *left != '=') {
        left++;
        right++;
    }
    return *left == '=' && *right == '=';
}
// The variables of this process with changes in the form NAME=VALUE.
static char **changed_environment(char **own, const uint8_t *const *changes) {
    size_t count = 0;
    while (own[count]) count++;
    size_t extra = 0;
    while (changes[extra]) extra++;
    char **result = malloc((count + extra + 1) * sizeof *result);
    if (!result) return NULL;
    size_t used = 0;
    for (size_t index = 0; index < count + extra; index++) {
        char *entry = index < count ? own[index] : (char *)(uintptr_t)changes[index - count];
        bool replaced = false;
        for (size_t later = index < count ? 0 : index - count + 1; later < extra; later++)
            if (same_variable(entry, (const char *)changes[later])) replaced = true;
        if (!replaced) result[used++] = entry;
    }
    result[used] = NULL;
    return result;
}
#endif
#if defined(_WIN32)
// The variables of a new program as one block of terminated strings.
static wchar_t *environment_block(const uint8_t *const *changes) {
    wchar_t *own = GetEnvironmentStringsW();
    size_t count = 0;
    for (wchar_t *at = own; own && *at; at += wcslen(at) + 1) count++;
    char **texts = calloc(count + 1, sizeof *texts);
    if (!own || !texts) return NULL;
    size_t index = 0;
    for (wchar_t *at = own; *at; at += wcslen(at) + 1) {
        texts[index] = to_narrow(at);
        if (texts[index]) index++;
    }
    FreeEnvironmentStringsW(own);
    char **variables = changed_environment(texts, changes);
    size_t size = 1;
    for (size_t i = 0; variables && variables[i]; i++) size += strlen(variables[i]) + 1;
    char *joined = malloc(size);
    size_t used = 0;
    for (size_t i = 0; joined && variables && variables[i]; i++) {
        size_t length = strlen(variables[i]) + 1;
        memcpy(joined + used, variables[i], length);
        used += length;
    }
    wchar_t *block = joined && variables ? to_wide(joined, used) : NULL;
    for (size_t i = 0; i < index; i++) free(texts[i]);
    free(texts);
    free(variables);
    free(joined);
    return block;
}
// A command line that is too long keeps its last valid length.
typedef struct {
    char text[32768];
    size_t length;
    bool full;
} command_line;
static void add_text(command_line *line, const char *text) {
    size_t count = strlen(text);
    if (line->length + count >= sizeof line->text) {
        line->full = true;
        return;
    }
    memcpy(line->text + line->length, text, count);
    line->length += count;
}
// Quote an argument so that the program gets it back unchanged.
static void add_argument(command_line *line, const char *text) {
    // Quotes around options confuse some programs, such as cmd.
    bool quoted = !*text || strpbrk(text, " \t\n\v\"");
    if (quoted) add_text(line, "\"");
    size_t slashes = 0;
    for (; *text; text++) {
        if (*text == '"')
            for (slashes++; slashes > 0; slashes--) add_text(line, "\\");
        slashes = *text == '\\' ? slashes + 1 : 0;
        add_text(line, (char[]){*text, 0});
    }
    if (!quoted) return;
    for (; slashes > 0; slashes--) add_text(line, "\\");
    add_text(line, "\"");
}
// Batch files run in cmd, which has rules of its own. It must not see the
// end of a quote or a variable in an argument, because then the text behind
// it could be another command.
static void add_batch_argument(command_line *line, const char *text, bool quoted) {
    if (!*text || text[strlen(text) - 1] == '\\') quoted = true;
    for (const char *at = text; *at; at++) {
        bool letter = (*at >= 'a' && *at <= 'z') || (*at >= 'A' && *at <= 'Z') || (*at >= '0' && *at <= '9');
        if (!letter && !strchr("#$*+-./:?@\\_", *at)) quoted = true;
    }
    if (quoted) add_text(line, "\"");
    size_t slashes = 0;
    for (; *text; text++) {
        if (*text == '"') {
            for (; slashes > 0; slashes--) add_text(line, "\\");
            add_text(line, "\"");
        }
        // This expands to nothing, and then the sign stands for itself.
        if (*text == '%') add_text(line, "%%cd:~,");
        slashes = *text == '\\' ? slashes + 1 : 0;
        add_text(line, (char[]){*text, 0});
    }
    if (!quoted) return;
    for (; slashes > 0; slashes--) add_text(line, "\\");
    add_text(line, "\"");
}
static bool is_batch(const char *program) {
    // Windows ignores dots and spaces at the end of a file name.
    size_t length = strlen(program);
    while (length && (program[length - 1] == '.' || program[length - 1] == ' ')) length--;
    return length >= 4 && (!_strnicmp(program + length - 4, ".bat", 4) || !_strnicmp(program + length - 4, ".cmd", 4));
}
// The file of a program that is given without a directory. Windows itself
// looks into the current directory first, where anybody could have put a
// file with the same name.
static wchar_t *find_program(const char *name) {
    wchar_t own[MAX_PATH + 1], system[MAX_PATH + 1], windows[MAX_PATH + 1];
    DWORD length = GetModuleFileNameW(NULL, own, MAX_PATH);
    if (length >= MAX_PATH) length = 0;
    while (length && own[length] != L'\\') length--;
    own[length] = 0;
    if (!GetSystemDirectoryW(system, MAX_PATH)) return NULL;
    if (!GetWindowsDirectoryW(windows, MAX_PATH)) return NULL;
    DWORD size = GetEnvironmentVariableW(L"PATH", NULL, 0);
    size_t room = (size_t)size + 3 * MAX_PATH + 8;
    wchar_t *places = malloc(room * sizeof *places);
    wchar_t *wide = to_wide(name, strlen(name));
    wchar_t *found = NULL;
    if (places && wide) {
        size_t used = (size_t)_snwprintf(places, room, L"%ls;%ls;%ls;", own, system, windows);
        places[used] = 0;
        if (size) GetEnvironmentVariableW(L"PATH", places + used, size);
        // The second try finds names with a dot, such as python3.12.
        for (int attempt = 0; attempt < 2 && !found; attempt++) {
            if (attempt) {
                size_t count = wcslen(wide);
                wchar_t *longer = realloc(wide, (count + 5) * sizeof *wide);
                if (!longer) break;
                wide = longer;
                wcscpy(wide + count, L".exe");
            }
            DWORD needed = SearchPathW(places, wide, L".exe", 0, NULL, NULL);
            if (!needed) continue;
            found = malloc(((size_t)needed + 1) * sizeof *found);
            DWORD got = found ? SearchPathW(places, wide, L".exe", needed + 1, found, NULL) : 0;
            if (got && got <= needed) continue;
            free(found);
            found = NULL;
        }
    }
    free(places);
    free(wide);
    return found;
}
#elif !defined(__wasi__)
// Another program that starts at the same time must not inherit the pipes.
static pthread_mutex_t starting = PTHREAD_MUTEX_INITIALIZER;
#endif
// Start a program with changed environment variables. Each stream is -1 to
// inherit, -2 to discard, or -3 to open a pipe whose parent end is stored back.
// Only Windows knows raw arguments, which become part of the command line
// without quotes.
int64_t doom_rt_spawn(const uint8_t *const *argv, const bool *raw, const uint8_t *directory_path, const uint8_t *const *changes, int64_t *streams) {
#if defined(__wasi__)
    (void)argv;
    (void)raw;
    (void)changes;
    (void)directory_path;
    (void)streams;
    return -RT_UNSUPPORTED;
#elif defined(_WIN32)
    const char *program = (const char *)argv[0];
    wchar_t *file = NULL;
    if (!strpbrk(program, "\\/:")) {
        file = *program ? find_program(program) : NULL;
        if (!file) return windows_status(ERROR_FILE_NOT_FOUND);
    }
    command_line *command = malloc(sizeof *command);
    char *script = NULL;
    if (!command) {
        free(file);
        return -RT_OTHER;
    }
    command->length = 0;
    command->full = false;
    bool valid = true;
    if (is_batch(program)) {
        // Batch files need cmd, and it gets the whole path of the file.
        if (!file) {
            wchar_t *given = to_wide(program, strlen(program));
            DWORD needed = given ? GetFullPathNameW(given, 0, NULL, NULL) : 0;
            file = needed ? malloc((size_t)needed * sizeof *file) : NULL;
            if (file && GetFullPathNameW(given, needed, file, NULL) >= needed) {
                free(file);
                file = NULL;
            }
            free(given);
        }
        script = file ? to_narrow(file) : NULL;
        free(file);
        file = malloc((MAX_PATH + 16) * sizeof *file);
        UINT length = file ? GetSystemDirectoryW(file, MAX_PATH) : 0;
        if (!script || strchr(script, '"') || !length || length >= MAX_PATH) valid = false;
        if (valid) {
            wcscpy(file + length, L"\\cmd.exe");
            add_text(command, "cmd.exe /e:ON /v:OFF /d /c \"");
            add_batch_argument(command, script, true);
        }
    } else {
        add_argument(command, program);
    }
    for (int index = 1; valid && argv[index]; index++) {
        const char *text = (const char *)argv[index];
        add_text(command, " ");
        if (raw[index]) {
            add_text(command, text);
        } else if (script) {
            // These end the command, and cmd knows no way to quote them.
            if (strpbrk(text, "\r\n")) valid = false;
            add_batch_argument(command, text, false);
        } else {
            add_argument(command, text);
        }
    }
    if (script) add_text(command, "\"");
    wchar_t *line = valid && !command->full ? to_wide(command->text, command->length) : NULL;
    free(command);
    free(script);
    wchar_t *place = directory_path ? to_wide((const char *)directory_path, strlen((const char *)directory_path)) : NULL;
    wchar_t *block = changes[0] ? environment_block(changes) : NULL;
    if (!line || (directory_path && !place) || (changes[0] && !block)) {
        free(file);
        free(line);
        free(place);
        free(block);
        return -RT_INVALID;
    }
    STARTUPINFOW startup = {0};
    startup.cb = sizeof startup;
    startup.dwFlags = STARTF_USESTDHANDLES;
    HANDLE child[3];
    HANDLE parent[3] = {0};
    SECURITY_ATTRIBUTES inherit = {sizeof inherit, NULL, TRUE};
    DWORD ids[] = {STD_INPUT_HANDLE, STD_OUTPUT_HANDLE, STD_ERROR_HANDLE};
    bool ready = true;
    // Another program that starts at the same time must not inherit the pipes.
    static SRWLOCK starting = SRWLOCK_INIT;
    AcquireSRWLockExclusive(&starting);
    for (int index = 0; index < 3; index++) {
        child[index] = GetStdHandle(ids[index]);
        if (streams[index] == -2) {
            child[index] = CreateFileW(L"NUL", index ? GENERIC_WRITE : GENERIC_READ, 3, &inherit, OPEN_EXISTING, 0, NULL);
        } else if (streams[index] == -3) {
            HANDLE ends[2] = {0};
            if (!CreatePipe(&ends[0], &ends[1], &inherit, 0)) ready = false;
            child[index] = ends[index ? 1 : 0];
            parent[index] = ends[index ? 0 : 1];
            if (parent[index]) SetHandleInformation(parent[index], HANDLE_FLAG_INHERIT, 0);
        }
    }
    startup.hStdInput = child[0];
    startup.hStdOutput = child[1];
    startup.hStdError = child[2];
    PROCESS_INFORMATION process;
    BOOL started = ready && CreateProcessW(file, line, NULL, NULL, TRUE, CREATE_UNICODE_ENVIRONMENT, block, place, &startup, &process);
    DWORD failure = ready ? GetLastError() : ERROR_NOT_ENOUGH_MEMORY;
    for (int index = 0; index < 3; index++)
        if (streams[index] < -1 && child[index]) CloseHandle(child[index]);
    ReleaseSRWLockExclusive(&starting);
    free(file);
    free(line);
    free(place);
    free(block);
    for (int index = 0; index < 3; index++) {
        if (!parent[index]) continue;
        if (started) streams[index] = _open_osfhandle((intptr_t)parent[index], (index ? _O_RDONLY : 0) | _O_BINARY | _O_NOINHERIT);
        else CloseHandle(parent[index]);
    }
    if (!started) return windows_status(failure);
    CloseHandle(process.hThread);
    return (int64_t)(intptr_t)process.hProcess;
#else
    (void)raw;
    int report[2];
    int pipes[3][2];
    pthread_mutex_lock(&starting);
    if (pipe(report) < 0) {
        int error = errno;
        pthread_mutex_unlock(&starting);
        return status_of(error);
    }
    fcntl(report[1], F_SETFD, FD_CLOEXEC);
    fcntl(report[0], F_SETFD, FD_CLOEXEC);
    for (int index = 0; index < 3; index++) {
        pipes[index][0] = pipes[index][1] = -1;
        if (streams[index] == -2) {
            pipes[index][index == 0 ? 0 : 1] = open("/dev/null", (index ? O_WRONLY : O_RDONLY) | O_CLOEXEC);
        } else if (streams[index] == -3) {
            if (pipe(pipes[index]) < 0) {
                int error = errno;
                for (int other = 0; other < index; other++)
                    for (int end = 0; end < 2; end++)
                        if (pipes[other][end] >= 0) close(pipes[other][end]);
                close(report[0]);
                close(report[1]);
                pthread_mutex_unlock(&starting);
                return status_of(error);
            }
            fcntl(pipes[index][0], F_SETFD, FD_CLOEXEC);
            fcntl(pipes[index][1], F_SETFD, FD_CLOEXEC);
        }
    }
    // Only plain system calls are safe in the child, so memory comes first.
    char **variables = changes[0] ? changed_environment(environ, changes) : NULL;
    fflush(NULL);
    pid_t child = fork();
    if (child != 0) {
        int error = errno;
        pthread_mutex_unlock(&starting);
        free(variables);
        if (child < 0) return status_of(error);
    }
    if (child == 0) {
        for (int index = 0; index < 3; index++) {
            int end = pipes[index][index == 0 ? 0 : 1];
            if (end == index) {
                fcntl(end, F_SETFD, 0);
            } else if (end >= 0) {
                dup2(end, index);
            }
        }
        signal(SIGPIPE, SIG_DFL);
        if (variables) environ = variables;
        if (!directory_path || chdir((const char *)directory_path) == 0) {
            execvp((const char *)argv[0], (char *const *)(uintptr_t)argv);
        }
        int error = errno;
        ssize_t ignored = write(report[1], &error, sizeof error);
        (void)ignored;
        _exit(127);
    }
    close(report[1]);
    for (int index = 0; index < 3; index++) {
        int end = index == 0 ? 0 : 1;
        if (pipes[index][end] >= 0) close(pipes[index][end]);
        if (streams[index] == -3) streams[index] = pipes[index][1 - end];
    }
    int error = 0;
    int64_t received = doom_rt_read(report[0], (uint8_t *)&error, sizeof error);
    close(report[0]);
    if (received == (int64_t)sizeof error) {
        waitpid(child, NULL, 0);
        for (int index = 0; index < 3; index++)
            if (streams[index] >= 0) close((int)streams[index]);
        return status_of(error);
    }
    return child;
#endif
}
// Wait for a process. Signals report 128 plus the signal number.
int64_t doom_rt_wait(int64_t process) {
#if defined(__wasi__)
    (void)process;
    return -RT_UNSUPPORTED;
#elif defined(_WIN32)
    HANDLE handle = (HANDLE)(intptr_t)process;
    DWORD status = 0;
    WaitForSingleObject(handle, INFINITE);
    GetExitCodeProcess(handle, &status);
    CloseHandle(handle);
    return (int64_t)(status & 0x7FFFFFFF);
#else
    int status = 0;
    while (waitpid((pid_t)process, &status, 0) < 0)
        if (errno != EINTR) return status_of(errno);
    return WIFSIGNALED(status) ? 128 + WTERMSIG(status) : WEXITSTATUS(status);
#endif
}
// Wait for a limited time. Returns -RT_TIMED_OUT while the process runs.
int64_t doom_rt_wait_for(int64_t process, int64_t nanoseconds) {
#if defined(__wasi__)
    (void)process;
    (void)nanoseconds;
    return -RT_UNSUPPORTED;
#elif defined(_WIN32)
    // The largest number would wait forever.
    int64_t wait = nanoseconds < 0 ? 0 : nanoseconds / 1000000;
    DWORD limit = wait < INFINITE ? (DWORD)wait : INFINITE - 1;
    if (WaitForSingleObject((HANDLE)(intptr_t)process, limit) == WAIT_TIMEOUT) return -RT_TIMED_OUT;
    return doom_rt_wait(process);
#else
    int64_t end;
    if (__builtin_add_overflow(doom_rt_time(true), nanoseconds, &end)) end = INT64_MAX;
    int64_t pause = 50000;
    for (;;) {
        int status = 0;
        pid_t done = waitpid((pid_t)process, &status, WNOHANG);
        if (done < 0 && errno != EINTR) return status_of(errno);
        if (done > 0) return WIFSIGNALED(status) ? 128 + WTERMSIG(status) : WEXITSTATUS(status);
        int64_t left = end - doom_rt_time(true);
        if (left <= 0) return -RT_TIMED_OUT;
        doom_rt_sleep(pause < left ? pause : left);
        if (pause < 5000000) pause *= 2;
    }
#endif
}
int64_t doom_rt_kill(int64_t process) {
#if defined(__wasi__)
    (void)process;
    return -RT_UNSUPPORTED;
#elif defined(_WIN32)
    return TerminateProcess((HANDLE)(intptr_t)process, 1) ? 0 : -RT_OTHER;
#else
    return kill((pid_t)process, SIGKILL) < 0 ? status_of(errno) : 0;
#endif
}
int64_t doom_rt_stop(int64_t process) {
#if defined(__wasi__) || defined(_WIN32)
    (void)process;
    return -RT_UNSUPPORTED;
#else
    return kill((pid_t)process, SIGTERM) < 0 ? status_of(errno) : 0;
#endif
}

// Requests to stop. The first one is noted, and the second one ends the
// program as usual.
#if defined(_WIN32)
static volatile LONG interrupted;
static BOOL WINAPI on_interrupt(DWORD kind) {
    (void)kind;
    return InterlockedExchange(&interrupted, 1) == 0;
}
#elif !defined(__wasi__)
static volatile sig_atomic_t interrupted;
static void on_interrupt(int number) {
    interrupted = 1;
    signal(number, SIG_DFL);
}
#endif
void doom_rt_catch_interrupts(void) {
#if defined(_WIN32)
    SetConsoleCtrlHandler(on_interrupt, TRUE);
#elif !defined(__wasi__)
    signal(SIGINT, on_interrupt);
    signal(SIGTERM, on_interrupt);
#endif
}
bool doom_rt_interrupted(void) {
#if defined(__wasi__)
    return false;
#else
    return interrupted != 0;
#endif
}
int64_t doom_rt_process_id(void) {
#if defined(__wasi__)
    return 1;
#else
    return getpid();
#endif
}

// Threads

typedef void (*thread_entry)(void *);

#if defined(__wasi__)
int64_t doom_rt_thread_start(thread_entry entry, void *data, void **out) {
    (void)entry;
    (void)data;
    (void)out;
    return -RT_UNSUPPORTED;
}
void doom_rt_thread_join(void *thread) { (void)thread; }
void doom_rt_thread_detach(void *thread) { (void)thread; }
int64_t doom_rt_cpu_count(void) { return 1; }
void doom_rt_yield(void) {}
void *doom_rt_mutex_new(void) { return calloc(1, 1); }
void doom_rt_mutex_free(void *mutex) { free(mutex); }
bool doom_rt_mutex_lock(void *mutex) {
    bool is_free = !*(bool *)mutex;
    *(bool *)mutex = true;
    return is_free;
}
void doom_rt_mutex_unlock(void *mutex) { *(bool *)mutex = false; }
void *doom_rt_condition_new(void) { return malloc(1); }
void doom_rt_condition_free(void *condition) { free(condition); }
void doom_rt_condition_wait(void *condition, void *mutex) {
    (void)condition;
    (void)mutex;
    doom_rt_trap("waiting would deadlock without threads", "runtime");
}
// Nobody can wake the only thread, so the time just passes.
bool doom_rt_condition_wait_for(void *condition, void *mutex, int64_t nanoseconds) {
    (void)condition;
    (void)mutex;
    doom_rt_sleep(nanoseconds);
    return false;
}
void doom_rt_condition_notify(void *condition, bool all) {
    (void)condition;
    (void)all;
}
#else
typedef struct {
    thread_entry entry;
    void *data;
} thread_task;

typedef struct {
#if defined(_WIN32)
    HANDLE handle;
#else
    pthread_t handle;
#endif
} thread;

static void run_task(void *state) {
    thread_task task = *(thread_task *)state;
    free(state);
    void *reserve = watch_stack(false);
    task.entry(task.data);
    leave_stack(reserve);
}

#if defined(_WIN32)
static unsigned __stdcall thread_main(void *state) {
    run_task(state);
    return 0;
}
#else
static void *thread_main(void *state) {
    run_task(state);
    return NULL;
}
#endif

int64_t doom_rt_thread_start(thread_entry entry, void *data, void **out) {
    thread *state = malloc(sizeof *state);
    thread_task *task = malloc(sizeof *task);
    int64_t status = -RT_OTHER;
    if (state && task) {
        task->entry = entry;
        task->data = data;
#if defined(_WIN32)
        state->handle = (HANDLE)_beginthreadex(NULL, 8u << 20, thread_main, task, STACK_SIZE_PARAM_IS_A_RESERVATION, NULL);
        if (state->handle) status = 0;
#else
        pthread_attr_t attributes;
        pthread_attr_init(&attributes);
        pthread_attr_setstacksize(&attributes, 8u << 20);
        int error = pthread_create(&state->handle, &attributes, thread_main, task);
        pthread_attr_destroy(&attributes);
        status = error ? status_of(error) : 0;
#endif
    }
    if (status < 0) {
        free(state);
        free(task);
        return status;
    }
    *out = state;
    return 0;
}
void doom_rt_thread_join(void *state) {
#if defined(_WIN32)
    WaitForSingleObject(((thread *)state)->handle, INFINITE);
    CloseHandle(((thread *)state)->handle);
#else
    pthread_join(((thread *)state)->handle, NULL);
#endif
    free(state);
}
// Let a thread finish on its own.
void doom_rt_thread_detach(void *state) {
#if defined(_WIN32)
    CloseHandle(((thread *)state)->handle);
#else
    pthread_detach(((thread *)state)->handle);
#endif
    free(state);
}
int64_t doom_rt_cpu_count(void) {
#if defined(_WIN32)
    SYSTEM_INFO info;
    GetSystemInfo(&info);
    return info.dwNumberOfProcessors;
#else
    long count = sysconf(_SC_NPROCESSORS_ONLN);
    return count < 1 ? 1 : count;
#endif
}

#if defined(_WIN32)
void doom_rt_yield(void) { SwitchToThread(); }
// A mutex remembers the thread that has it, so that a program that waits for
// itself can stop with a message.
typedef struct {
    SRWLOCK lock;
    const void *owner;
} mutex_state;
static _Thread_local char own_thread;
static void set_owner(mutex_state *own, const void *owner) { __atomic_store_n(&own->owner, owner, __ATOMIC_RELAXED); }
void *doom_rt_mutex_new(void) {
    mutex_state *own = calloc(1, sizeof *own);
    if (own) InitializeSRWLock(&own->lock);
    return own;
}
void doom_rt_mutex_free(void *mutex) { free(mutex); }
// Returns false when this thread has the mutex already.
bool doom_rt_mutex_lock(void *mutex) {
    mutex_state *own = mutex;
    if (__atomic_load_n(&own->owner, __ATOMIC_RELAXED) == &own_thread) return false;
    AcquireSRWLockExclusive(&own->lock);
    set_owner(own, &own_thread);
    return true;
}
void doom_rt_mutex_unlock(void *mutex) {
    mutex_state *own = mutex;
    set_owner(own, NULL);
    ReleaseSRWLockExclusive(&own->lock);
}
void *doom_rt_condition_new(void) {
    CONDITION_VARIABLE *condition = malloc(sizeof *condition);
    if (condition) InitializeConditionVariable(condition);
    return condition;
}
void doom_rt_condition_free(void *condition) { free(condition); }
void doom_rt_condition_wait(void *condition, void *mutex) {
    mutex_state *own = mutex;
    set_owner(own, NULL);
    SleepConditionVariableSRW(condition, &own->lock, INFINITE, 0);
    set_owner(own, &own_thread);
}
// Returns false when the time is over.
bool doom_rt_condition_wait_for(void *condition, void *mutex, int64_t nanoseconds) {
    if (nanoseconds < 0) nanoseconds = 0;
    int64_t milliseconds = nanoseconds / 1000000 + (nanoseconds % 1000000 != 0);
    if (milliseconds > INFINITE - 1) milliseconds = INFINITE - 1;
    mutex_state *own = mutex;
    set_owner(own, NULL);
    bool woken = SleepConditionVariableSRW(condition, &own->lock, (DWORD)milliseconds, 0) != 0;
    set_owner(own, &own_thread);
    return woken;
}
void doom_rt_condition_notify(void *condition, bool all) {
    if (all) WakeAllConditionVariable(condition);
    else WakeConditionVariable(condition);
}
#else
void doom_rt_yield(void) { sched_yield(); }
// A mutex remembers the thread that has it, so that a program that waits for
// itself can stop with a message.
typedef struct {
    pthread_mutex_t lock;
    const void *owner;
} mutex_state;
static _Thread_local char own_thread;
static void set_owner(mutex_state *own, const void *owner) { __atomic_store_n(&own->owner, owner, __ATOMIC_RELAXED); }
void *doom_rt_mutex_new(void) {
    mutex_state *own = calloc(1, sizeof *own);
    if (own) pthread_mutex_init(&own->lock, NULL);
    return own;
}
void doom_rt_mutex_free(void *mutex) {
    pthread_mutex_destroy(&((mutex_state *)mutex)->lock);
    free(mutex);
}
// Returns false when this thread has the mutex already.
bool doom_rt_mutex_lock(void *mutex) {
    mutex_state *own = mutex;
    if (__atomic_load_n(&own->owner, __ATOMIC_RELAXED) == &own_thread) return false;
    pthread_mutex_lock(&own->lock);
    set_owner(own, &own_thread);
    return true;
}
void doom_rt_mutex_unlock(void *mutex) {
    mutex_state *own = mutex;
    set_owner(own, NULL);
    pthread_mutex_unlock(&own->lock);
}
void *doom_rt_condition_new(void) {
    pthread_cond_t *condition = malloc(sizeof *condition);
    if (!condition) return NULL;
#if defined(__APPLE__)
    pthread_cond_init(condition, NULL);
#else
    // Changes of the clock must not change how long a wait takes.
    pthread_condattr_t attributes;
    pthread_condattr_init(&attributes);
    pthread_condattr_setclock(&attributes, CLOCK_MONOTONIC);
    pthread_cond_init(condition, &attributes);
    pthread_condattr_destroy(&attributes);
#endif
    return condition;
}
void doom_rt_condition_free(void *condition) {
    pthread_cond_destroy(condition);
    free(condition);
}
void doom_rt_condition_wait(void *condition, void *mutex) {
    mutex_state *own = mutex;
    set_owner(own, NULL);
    pthread_cond_wait(condition, &own->lock);
    set_owner(own, &own_thread);
}
// Returns false when the time is over.
bool doom_rt_condition_wait_for(void *condition, void *mutex, int64_t nanoseconds) {
    if (nanoseconds < 0) nanoseconds = 0;
    // A century is as good as forever, and fits into every clock.
    if (nanoseconds > 3153600000000000000) nanoseconds = 3153600000000000000;
    struct timespec limit = {(time_t)(nanoseconds / 1000000000), (long)(nanoseconds % 1000000000)};
    mutex_state *own = mutex;
    set_owner(own, NULL);
#if defined(__APPLE__)
    bool woken = pthread_cond_timedwait_relative_np(condition, &own->lock, &limit) == 0;
#else
    struct timespec now;
    clock_gettime(CLOCK_MONOTONIC, &now);
    limit.tv_sec += now.tv_sec;
    limit.tv_nsec += now.tv_nsec;
    if (limit.tv_nsec >= 1000000000) {
        limit.tv_nsec -= 1000000000;
        limit.tv_sec += 1;
    }
    bool woken = pthread_cond_timedwait(condition, &own->lock, &limit) == 0;
#endif
    set_owner(own, &own_thread);
    return woken;
}
void doom_rt_condition_notify(void *condition, bool all) {
    if (all) pthread_cond_broadcast(condition);
    else pthread_cond_signal(condition);
}
#endif
#endif

// Sockets

#define WITH_HOST(name)                                                          \
    char name[256];                                                              \
    if (length == 0 || length >= sizeof name || memchr(path, 0, length)) return -RT_INVALID; \
    memcpy(name, path, length);                                                  \
    name[length] = 0

#if defined(__wasi__)
int64_t doom_rt_socket_open(const uint8_t *path, uintptr_t length, uint16_t port, uint32_t mode, int64_t milliseconds) {
    (void)path;
    (void)length;
    (void)port;
    (void)mode;
    (void)milliseconds;
    return -RT_UNSUPPORTED;
}
int64_t doom_rt_socket_local(const uint8_t *path, uintptr_t length, bool listens) {
    (void)path;
    (void)length;
    (void)listens;
    return -RT_UNSUPPORTED;
}
int64_t doom_rt_socket_accept(int64_t socket_id) {
    (void)socket_id;
    return -RT_UNSUPPORTED;
}
int64_t doom_rt_socket_port(int64_t socket_id) {
    (void)socket_id;
    return -RT_UNSUPPORTED;
}
int64_t doom_rt_socket_read(int64_t socket_id, uint8_t *to, uintptr_t count) { return doom_rt_read(socket_id, to, count); }
int64_t doom_rt_socket_write(int64_t socket_id, const uint8_t *from, uintptr_t count) { return doom_rt_write(socket_id, from, count); }
int64_t doom_rt_socket_shutdown(int64_t socket_id) {
    (void)socket_id;
    return -RT_UNSUPPORTED;
}
int64_t doom_rt_socket_timeout(int64_t socket_id, int64_t milliseconds) {
    (void)socket_id;
    (void)milliseconds;
    return -RT_UNSUPPORTED;
}
int64_t doom_rt_socket_blocking(int64_t socket_id, bool blocking) {
    (void)socket_id;
    (void)blocking;
    return -RT_UNSUPPORTED;
}
int64_t doom_rt_socket_send_to(int64_t socket_id, const uint8_t *from, uintptr_t count, const uint8_t *address, uintptr_t size) {
    (void)socket_id;
    (void)from;
    (void)count;
    (void)address;
    (void)size;
    return -RT_UNSUPPORTED;
}
int64_t doom_rt_socket_receive_from(int64_t socket_id, uint8_t *to, uintptr_t count, uint8_t *address, uintptr_t *size) {
    (void)socket_id;
    (void)to;
    (void)count;
    (void)address;
    (void)size;
    return -RT_UNSUPPORTED;
}
int64_t doom_rt_socket_address(const uint8_t *path, uintptr_t length, uint16_t port, int64_t socket_id, uint8_t *address, uintptr_t *size) {
    (void)path;
    (void)length;
    (void)port;
    (void)socket_id;
    (void)address;
    (void)size;
    return -RT_UNSUPPORTED;
}
int64_t doom_rt_socket_close(int64_t socket_id) { return doom_rt_close(socket_id); }
int64_t doom_rt_poll(int64_t *items, uintptr_t count, int64_t milliseconds) {
    (void)items;
    (void)count;
    (void)milliseconds;
    return -RT_UNSUPPORTED;
}
#else
#if defined(_WIN32)
typedef SOCKET socket_type;
#define BAD_SOCKET INVALID_SOCKET
#define close_socket closesocket
#define poll WSAPoll
typedef ULONG nfds_type;
static int64_t socket_status(void) {
    switch (WSAGetLastError()) {
    case WSAECONNREFUSED: return -RT_REFUSED;
    case WSAECONNRESET: return -RT_RESET;
    case WSAETIMEDOUT: return -RT_TIMED_OUT;
    case WSAEADDRINUSE: return -RT_ADDRESS;
    case WSAEWOULDBLOCK: return -RT_WOULD_BLOCK;
    default: return -RT_OTHER;
    }
}
#else
typedef int socket_type;
typedef nfds_t nfds_type;
#define BAD_SOCKET (-1)
#define close_socket close
static int64_t socket_status(void) { return status_of(errno); }
#endif

int64_t doom_rt_socket_blocking(int64_t socket_id, bool blocking);

// Connect to the first address that answers within a time, or without a limit
// for zero. The next address gets its chance as soon as one fails, or after a
// moment, because some systems need seconds to notice that nobody listens.
#define CONNECT_ATTEMPTS 16
#define CONNECT_PAUSE 250
static int64_t connect_any(const struct addrinfo *next, int64_t milliseconds) {
    struct pollfd waiting[CONNECT_ATTEMPTS];
    nfds_type count = 0;
    socket_type found = BAD_SOCKET;
    int64_t status = -RT_ADDRESS;
    int64_t start = doom_rt_time(true) / 1000000, latest = start;
    while (found == BAD_SOCKET && (next || count)) {
        int64_t now = doom_rt_time(true) / 1000000;
        if (milliseconds > 0 && now - start >= milliseconds) {
            status = -RT_TIMED_OUT;
            break;
        }
        if (next && count < CONNECT_ATTEMPTS && (!count || now - latest >= CONNECT_PAUSE)) {
            const struct addrinfo *item = next;
            next = next->ai_next;
            latest = now;
            socket_type handle = socket(item->ai_family, item->ai_socktype, item->ai_protocol);
            if (handle == BAD_SOCKET) {
                status = socket_status();
                continue;
            }
            int64_t changed = doom_rt_socket_blocking((int64_t)handle, false);
            if (changed < 0) {
                status = changed;
                close_socket(handle);
                continue;
            }
            if (!connect(handle, item->ai_addr, (int)item->ai_addrlen)) {
                found = handle;
                break;
            }
#if defined(_WIN32)
            bool started = WSAGetLastError() == WSAEWOULDBLOCK;
#else
            bool started = errno == EINPROGRESS || errno == EINTR;
#endif
            if (!started) {
                status = socket_status();
                close_socket(handle);
                continue;
            }
            waiting[count++] = (struct pollfd){handle, POLLOUT, 0};
        }
        // Old versions of Windows do not report failures here, so look again
        // after each pause.
        int64_t pause = CONNECT_PAUSE;
        if (milliseconds > 0 && milliseconds - (now - start) < pause) pause = milliseconds - (now - start);
        for (nfds_type i = 0; i < count; i++) waiting[i].revents = 0;
        int ready = poll(waiting, count, (int)pause);
#if !defined(_WIN32)
        if (ready < 0 && errno == EINTR) continue;
#endif
        if (ready < 0) {
            status = socket_status();
            break;
        }
        for (nfds_type i = 0; i < count && found == BAD_SOCKET;) {
            int error = 0;
            socklen_t size = sizeof error;
            getsockopt(waiting[i].fd, SOL_SOCKET, SO_ERROR, (char *)&error, &size);
            if (!error && !waiting[i].revents) {
                i++;
                continue;
            }
            if (!error) {
                found = waiting[i].fd;
            } else {
#if defined(_WIN32)
                WSASetLastError(error);
#else
                errno = error;
#endif
                status = socket_status();
                close_socket(waiting[i].fd);
                latest = now - CONNECT_PAUSE;
            }
            waiting[i] = waiting[--count];
        }
    }
    for (nfds_type i = 0; i < count; i++) close_socket(waiting[i].fd);
    if (found == BAD_SOCKET) return status;
    status = doom_rt_socket_blocking((int64_t)found, true);
    if (status >= 0) return (int64_t)found;
    close_socket(found);
    return status;
}

#if defined(_WIN32)
static int64_t start_sockets(void) {
    static bool ready;
    if (!ready) {
        WSADATA data;
        if (WSAStartup(0x0202, &data)) return -RT_OTHER;
        ready = true;
    }
    return 0;
}
#endif

// Mode bit 1 listens and bit 2 selects datagrams.
int64_t doom_rt_socket_open(const uint8_t *path, uintptr_t length, uint16_t port, uint32_t mode, int64_t milliseconds) {
#if defined(_WIN32)
    int64_t started = start_sockets();
    if (started < 0) return started;
#endif
    WITH_HOST(name);
    char service[8];
    snprintf(service, sizeof service, "%u", port);
    struct addrinfo hints = {0}, *found = NULL;
    hints.ai_family = AF_UNSPEC;
    hints.ai_socktype = (mode & 2) ? SOCK_DGRAM : SOCK_STREAM;
    if (mode & 1) hints.ai_flags = AI_PASSIVE;
    if (getaddrinfo(name, service, &hints, &found) != 0) return -RT_NOT_FOUND;
    int64_t status = -RT_ADDRESS;
    if (!mode) {
        status = connect_any(found, milliseconds);
        freeaddrinfo(found);
        if (status < 0) return status;
        int on = 1;
        setsockopt((socket_type)status, IPPROTO_TCP, TCP_NODELAY, (const char *)&on, sizeof on);
#if !defined(_WIN32)
        fcntl((int)status, F_SETFD, FD_CLOEXEC);
#endif
        return status;
    }
    for (struct addrinfo *item = found; item; item = item->ai_next) {
        socket_type handle = socket(item->ai_family, item->ai_socktype, item->ai_protocol);
        if (handle == BAD_SOCKET) {
            status = socket_status();
            continue;
        }
        int on = 1;
        bool failed;
        if (mode & 1) {
            setsockopt(handle, SOL_SOCKET, SO_REUSEADDR, (const char *)&on, sizeof on);
            failed = bind(handle, item->ai_addr, (int)item->ai_addrlen);
            if (!failed && !(mode & 2)) failed = listen(handle, 128);
            if (failed) status = socket_status();
        } else {
            failed = connect(handle, item->ai_addr, (int)item->ai_addrlen);
            if (failed) status = socket_status();
        }
        if (!failed) {
#if !defined(_WIN32)
            fcntl(handle, F_SETFD, FD_CLOEXEC);
#endif
            freeaddrinfo(found);
            return (int64_t)handle;
        }
        close_socket(handle);
    }
    freeaddrinfo(found);
    return status;
}
// Sockets with a path instead of an address, for programs on one computer.
int64_t doom_rt_socket_local(const uint8_t *path, uintptr_t length, bool listens) {
#if defined(_WIN32)
    int64_t started = start_sockets();
    if (started < 0) return started;
    // Not every set of headers has this type.
    struct {
        unsigned short sun_family;
        char sun_path[108];
    } address = {0};
#else
    struct sockaddr_un address = {0};
#endif
    address.sun_family = AF_UNIX;
    char *name = address.sun_path;
    struct sockaddr *place = (struct sockaddr *)&address;
    if (length == 0 || length >= sizeof address.sun_path || memchr(path, 0, length)) return -RT_INVALID;
    memcpy(name, path, length);
    for (int attempt = 0;; attempt++) {
        socket_type handle = socket(AF_UNIX, SOCK_STREAM, 0);
        if (handle == BAD_SOCKET) return socket_status();
#if !defined(_WIN32)
        fcntl(handle, F_SETFD, FD_CLOEXEC);
#endif
        if (!(listens ? bind(handle, place, sizeof address) || listen(handle, 128) : connect(handle, place, sizeof address))) return (int64_t)handle;
        int64_t status = socket_status();
        close_socket(handle);
        if (!listens || status != -RT_ADDRESS || attempt) return status;
#if !defined(_WIN32)
        // The file stays when a program ends early. Nobody listens then.
        struct stat info;
        if (lstat(name, &info) < 0 || !S_ISSOCK(info.st_mode)) return status;
        int64_t other = doom_rt_socket_local(path, length, false);
        if (other >= 0) close_socket((socket_type)other);
        if (other != -RT_REFUSED || unlink(name) < 0) return status;
#endif
    }
}
int64_t doom_rt_socket_accept(int64_t socket_id) {
    for (;;) {
        socket_type handle = accept((socket_type)socket_id, NULL, NULL);
        if (handle != BAD_SOCKET) {
#if !defined(_WIN32)
            fcntl(handle, F_SETFD, FD_CLOEXEC);
#endif
            return (int64_t)handle;
        }
#if !defined(_WIN32)
        if (errno == EINTR) continue;
#endif
        return socket_status();
    }
}
int64_t doom_rt_socket_port(int64_t socket_id) {
    struct sockaddr_storage address;
    socklen_t size = sizeof address;
    if (getsockname((socket_type)socket_id, (struct sockaddr *)&address, &size) < 0) return socket_status();
    if (address.ss_family != AF_INET && address.ss_family != AF_INET6) return -RT_UNSUPPORTED;
    return ntohs(address.ss_family == AF_INET6 ? ((struct sockaddr_in6 *)&address)->sin6_port
                                               : ((struct sockaddr_in *)&address)->sin_port);
}
int64_t doom_rt_socket_read(int64_t socket_id, uint8_t *to, uintptr_t count) {
    if (count > 0x40000000) count = 0x40000000;
    for (;;) {
        int64_t done = recv((socket_type)socket_id, (void *)to, count, 0);
        if (done >= 0) return done;
#if !defined(_WIN32)
        if (errno == EINTR) continue;
#endif
        return socket_status();
    }
}
int64_t doom_rt_socket_write(int64_t socket_id, const uint8_t *from, uintptr_t count) {
    if (count > 0x40000000) count = 0x40000000;
    for (;;) {
        int64_t done = send((socket_type)socket_id, (const void *)from, count, 0);
        if (done >= 0) return done;
#if !defined(_WIN32)
        if (errno == EINTR) continue;
#endif
        return socket_status();
    }
}
int64_t doom_rt_socket_shutdown(int64_t socket_id) {
    return shutdown((socket_type)socket_id, 1) < 0 ? socket_status() : 0;
}
int64_t doom_rt_socket_timeout(int64_t socket_id, int64_t milliseconds) {
#if defined(_WIN32)
    DWORD wait = milliseconds < INFINITE ? (DWORD)milliseconds : INFINITE - 1;
#else
    struct timeval wait = {(time_t)(milliseconds / 1000), (suseconds_t)(milliseconds % 1000 * 1000)};
#endif
    if (setsockopt((socket_type)socket_id, SOL_SOCKET, SO_RCVTIMEO, (const char *)&wait, sizeof wait) < 0
        || setsockopt((socket_type)socket_id, SOL_SOCKET, SO_SNDTIMEO, (const char *)&wait, sizeof wait) < 0)
        return socket_status();
    return 0;
}
int64_t doom_rt_socket_blocking(int64_t socket_id, bool blocking) {
#if defined(_WIN32)
    u_long mode = !blocking;
    return ioctlsocket((socket_type)socket_id, FIONBIO, &mode) ? socket_status() : 0;
#else
    int flags = fcntl((int)socket_id, F_GETFL);
    if (flags < 0) return socket_status();
    flags = blocking ? flags & ~O_NONBLOCK : flags | O_NONBLOCK;
    return fcntl((int)socket_id, F_SETFL, flags) < 0 ? socket_status() : 0;
#endif
}

// Datagrams. Addresses are opaque bytes of at most 128 bytes.
int64_t doom_rt_socket_send_to(int64_t socket_id, const uint8_t *from, uintptr_t count, const uint8_t *address, uintptr_t size) {
    struct sockaddr_storage to;
    if (count > 0xFFFF || size > sizeof to) return -RT_INVALID;
    memcpy(&to, address, size);
    int64_t done = sendto((socket_type)socket_id, (const void *)from, count, 0, (struct sockaddr *)&to, (socklen_t)size);
    return done < 0 ? socket_status() : done;
}
int64_t doom_rt_socket_receive_from(int64_t socket_id, uint8_t *to, uintptr_t count, uint8_t *address, uintptr_t *size) {
    struct sockaddr_storage from;
    if (count > 0xFFFF) count = 0xFFFF;
    for (;;) {
        socklen_t length = sizeof from;
        int64_t done = recvfrom((socket_type)socket_id, (void *)to, count, 0, (struct sockaddr *)&from, &length);
        if (done >= 0) {
            memcpy(address, &from, length);
            *size = length;
            return done;
        }
#if !defined(_WIN32)
        if (errno == EINTR) continue;
#endif
        return socket_status();
    }
}
// Resolve a name to an address that the socket can reach.
int64_t doom_rt_socket_address(const uint8_t *path, uintptr_t length, uint16_t port, int64_t socket_id, uint8_t *address, uintptr_t *size) {
    WITH_HOST(name);
    char service[8];
    snprintf(service, sizeof service, "%u", port);
    struct sockaddr_storage own;
    socklen_t own_size = sizeof own;
    if (getsockname((socket_type)socket_id, (struct sockaddr *)&own, &own_size) < 0) return socket_status();
    struct addrinfo hints = {0}, *found = NULL;
    hints.ai_family = own.ss_family;
    hints.ai_socktype = SOCK_DGRAM;
    if (getaddrinfo(name, service, &hints, &found) != 0) return -RT_NOT_FOUND;
    memcpy(address, found->ai_addr, found->ai_addrlen);
    *size = found->ai_addrlen;
    freeaddrinfo(found);
    return 0;
}
int64_t doom_rt_socket_close(int64_t socket_id) { return close_socket((socket_type)socket_id) ? socket_status() : 0; }

// Wait for readiness. Items are (handle, interest) pairs and the interest,
// 1 to read and 2 to write, is replaced by what became ready.
int64_t doom_rt_poll(int64_t *items, uintptr_t count, int64_t milliseconds) {
    struct pollfd fixed[64];
    struct pollfd *list = count <= 64 ? fixed : malloc(count * sizeof *list);
    if (!list) return -RT_OTHER;
    for (uintptr_t index = 0; index < count; index++) {
        list[index].fd = (socket_type)items[index * 2];
        list[index].events = (short)(((items[index * 2 + 1] & 1) ? POLLIN : 0) | ((items[index * 2 + 1] & 2) ? POLLOUT : 0));
        list[index].revents = 0;
    }
    int ready = poll(list, (unsigned)count, milliseconds > INT_MAX ? INT_MAX : (int)milliseconds);
    int64_t status = ready;
#if defined(_WIN32)
    if (ready < 0) status = socket_status();
#else
    if (ready < 0) status = errno == EINTR ? 0 : status_of(errno);
#endif
    for (uintptr_t index = 0; index < count; index++) {
        short events = ready > 0 ? list[index].revents : 0;
        items[index * 2 + 1] = ((events & (POLLIN | POLLHUP | POLLERR)) ? 1 : 0) | ((events & (POLLOUT | POLLERR)) ? 2 : 0);
    }
    if (list != fixed) free(list);
    return status;
}
#endif

// Event queues for asynchronous programs
//
// A queue collects tokens of tasks that can continue: because a socket became
// ready, or because `doom_rt_events_wake` named them from any thread. Linux
// uses epoll, macOS and the BSDs use kqueue, and other systems use poll.
// Interests end after they were reported once.

#if defined(__linux__)
#define EVENTS_EPOLL 1
#include <sys/epoll.h>
#include <sys/eventfd.h>
#elif defined(__APPLE__) || defined(__FreeBSD__) || defined(__NetBSD__) || defined(__OpenBSD__) || defined(__DragonFly__)
#define EVENTS_KQUEUE 1
#include <sys/event.h>
#endif

typedef struct { uint64_t token; uint32_t interest; } event_waiter;
typedef struct {
    int64_t socket;
    uint32_t count, capacity;
    event_waiter *waiters;
} event_socket;
typedef struct {
    uint64_t *tokens;
    uintptr_t count, capacity;
} event_tokens;
typedef struct {
    uint32_t owners;
    uint32_t lock;
    uint32_t sleeping;
    event_tokens woken, ready;
    event_socket *sockets;
    uintptr_t socket_count;
#if defined(EVENTS_EPOLL)
    int queue, alarm;
#elif defined(EVENTS_KQUEUE)
    int queue;
    // Changes travel with the next wait. Those that fail come back as events.
    struct kevent *changes;
    int change_count, change_capacity;
#elif defined(_WIN32)
    SOCKET alarm;
    struct sockaddr_in alarm_address;
#endif
} event_queue;

static void events_push(event_tokens *list, uint64_t token) {
    if (list->count == list->capacity) {
        uintptr_t capacity = list->capacity ? list->capacity * 2 : 64;
        uint64_t *grown = realloc(list->tokens, capacity * sizeof *grown);
        if (!grown) abort();
        list->tokens = grown;
        list->capacity = capacity;
    }
    list->tokens[list->count++] = token;
}
static void events_lock(event_queue *own) {
    while (__atomic_exchange_n(&own->lock, 1, __ATOMIC_ACQUIRE)) doom_rt_yield();
}
static void events_unlock(event_queue *own) { __atomic_store_n(&own->lock, 0, __ATOMIC_RELEASE); }

void *doom_rt_events_new(void) {
    event_queue *own = calloc(1, sizeof *own);
    if (!own) return NULL;
    own->owners = 1;
#if defined(EVENTS_EPOLL)
    own->queue = epoll_create1(EPOLL_CLOEXEC);
    own->alarm = eventfd(0, EFD_CLOEXEC | EFD_NONBLOCK);
    struct epoll_event event = {.events = EPOLLIN | EPOLLET, .data.fd = own->alarm};
    if (own->queue < 0 || own->alarm < 0 || epoll_ctl(own->queue, EPOLL_CTL_ADD, own->alarm, &event) < 0) {
        if (own->queue >= 0) close(own->queue);
        if (own->alarm >= 0) close(own->alarm);
        free(own);
        return NULL;
    }
#elif defined(EVENTS_KQUEUE)
    own->queue = kqueue();
    if (own->queue < 0) {
        free(own);
        return NULL;
    }
    fcntl(own->queue, F_SETFD, FD_CLOEXEC);
    struct kevent event;
    EV_SET(&event, 0, EVFILT_USER, EV_ADD | EV_CLEAR, 0, 0, NULL);
    kevent(own->queue, &event, 1, NULL, 0, NULL);
#elif defined(_WIN32)
    // A socket that sends to itself wakes the thread.
    WSADATA data;
    WSAStartup(0x0202, &data);
    own->alarm = socket(AF_INET, SOCK_DGRAM, 0);
    own->alarm_address.sin_family = AF_INET;
    own->alarm_address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    int size = sizeof own->alarm_address;
    u_long mode = 1;
    if (own->alarm == INVALID_SOCKET || bind(own->alarm, (struct sockaddr *)&own->alarm_address, size)
        || getsockname(own->alarm, (struct sockaddr *)&own->alarm_address, &size) || ioctlsocket(own->alarm, FIONBIO, &mode)) {
        if (own->alarm != INVALID_SOCKET) closesocket(own->alarm);
        free(own);
        return NULL;
    }
#endif
    return own;
}
void *doom_rt_events_share(void *events) {
    if (events) __atomic_add_fetch(&((event_queue *)events)->owners, 1, __ATOMIC_RELAXED);
    return events;
}
void doom_rt_events_free(void *events) {
    event_queue *own = events;
    if (!own || __atomic_sub_fetch(&own->owners, 1, __ATOMIC_ACQ_REL)) return;
#if defined(EVENTS_EPOLL)
    close(own->queue);
    close(own->alarm);
#elif defined(EVENTS_KQUEUE)
    close(own->queue);
    free(own->changes);
#elif defined(_WIN32)
    closesocket(own->alarm);
#endif
    for (uintptr_t index = 0; index < own->socket_count; index++) free(own->sockets[index].waiters);
    free(own->sockets);
    free(own->woken.tokens);
    free(own->ready.tokens);
    free(own);
}

// Any thread can call this.
void doom_rt_events_wake(void *events, uint64_t token) {
    event_queue *own = events;
    if (!own) return;
    events_lock(own);
    events_push(&own->woken, token);
    events_unlock(own);
    if (!__atomic_exchange_n(&own->sleeping, 0, __ATOMIC_SEQ_CST)) return;
#if defined(EVENTS_EPOLL)
    uint64_t one = 1;
    ssize_t done = write(own->alarm, &one, sizeof one);
    (void)done;
#elif defined(EVENTS_KQUEUE)
    struct kevent event;
    EV_SET(&event, 0, EVFILT_USER, 0, NOTE_TRIGGER, 0, NULL);
    kevent(own->queue, &event, 1, NULL, 0, NULL);
#elif defined(_WIN32)
    sendto(own->alarm, "", 1, 0, (struct sockaddr *)&own->alarm_address, sizeof own->alarm_address);
#endif
}

static event_socket *events_socket(event_queue *own, int64_t socket_id) {
#if defined(EVENTS_EPOLL) || defined(EVENTS_KQUEUE)
    // File descriptors are small numbers.
    uintptr_t index = (uintptr_t)socket_id;
#else
    uintptr_t index = 0;
    while (index < own->socket_count && own->sockets[index].socket != socket_id) index++;
#endif
    if (index >= own->socket_count) {
        uintptr_t count = index + 1 > own->socket_count * 2 ? index + 1 : own->socket_count * 2;
#if !defined(EVENTS_EPOLL) && !defined(EVENTS_KQUEUE)
        count = index + 1;
#endif
        event_socket *grown = realloc(own->sockets, count * sizeof *grown);
        if (!grown) abort();
        memset(grown + own->socket_count, 0, (count - own->socket_count) * sizeof *grown);
        own->sockets = grown;
        own->socket_count = count;
        own->sockets[index].socket = socket_id;
    }
    return &own->sockets[index];
}
__attribute__((unused)) static uint32_t events_interest(const event_socket *item) {
    uint32_t interest = 0;
    for (uint32_t index = 0; index < item->count; index++) interest |= item->waiters[index].interest;
    return interest;
}
#if defined(EVENTS_EPOLL)
static int events_arm(event_queue *own, int64_t socket_id, uint32_t interest) {
    struct epoll_event event = {.events = EPOLLONESHOT, .data.fd = (int)socket_id};
    if (interest & 1) event.events |= EPOLLIN | EPOLLRDHUP;
    if (interest & 2) event.events |= EPOLLOUT;
    if (!epoll_ctl(own->queue, EPOLL_CTL_MOD, (int)socket_id, &event)) return 0;
    return errno == ENOENT ? epoll_ctl(own->queue, EPOLL_CTL_ADD, (int)socket_id, &event) : -1;
}
#endif

// Report a token once when a socket can be read (1) or written (2). A socket
// that cannot be watched reports at once, so that its next use finds the
// error.
void doom_rt_events_watch(void *events, int64_t socket_id, uint32_t interest, uint64_t token) {
    event_queue *own = events;
    if (socket_id < 0) {
        events_push(&own->ready, token);
        return;
    }
    event_socket *item = events_socket(own, socket_id);
    uint32_t index = 0;
    while (index < item->count && item->waiters[index].token != token) index++;
    if (index == item->count) {
        if (item->count == item->capacity) {
            uint32_t capacity = item->capacity ? item->capacity * 2 : 2;
            event_waiter *grown = realloc(item->waiters, capacity * sizeof *grown);
            if (!grown) abort();
            item->waiters = grown;
            item->capacity = capacity;
        }
        item->waiters[item->count++] = (event_waiter){token, 0};
    }
    // A task can wait for both directions with two calls.
    item->waiters[index].interest |= interest;
#if defined(EVENTS_EPOLL)
    if (events_arm(own, socket_id, events_interest(item)) < 0) {
        item->waiters[index] = item->waiters[--item->count];
        events_push(&own->ready, token);
    }
#elif defined(EVENTS_KQUEUE)
    for (uint32_t bit = 1; bit <= 2; bit++) {
        if (!(interest & bit)) continue;
        if (own->change_count == own->change_capacity) {
            int capacity = own->change_capacity ? own->change_capacity * 2 : 64;
            struct kevent *grown = realloc(own->changes, (size_t)capacity * sizeof *grown);
            if (!grown) abort();
            own->changes = grown;
            own->change_capacity = capacity;
        }
        EV_SET(&own->changes[own->change_count], (uintptr_t)socket_id, bit == 1 ? EVFILT_READ : EVFILT_WRITE, EV_ADD | EV_ONESHOT, 0, 0, NULL);
        own->change_count++;
    }
#endif
}

static void events_report(event_queue *own, event_socket *item, uint32_t bits) {
    uint32_t left = 0;
    for (uint32_t index = 0; index < item->count; index++) {
        if (item->waiters[index].interest & bits) events_push(&own->ready, item->waiters[index].token);
        else item->waiters[left++] = item->waiters[index];
    }
    item->count = left;
}

// Wait until something can continue, but not longer than a time, or without a
// limit when it is negative. Stores tokens and returns their number.
int64_t doom_rt_events_wait(void *events, uint64_t *tokens, uintptr_t limit, int64_t nanoseconds) {
    event_queue *own = events;
    if (own->ready.count || nanoseconds == 0) {
        nanoseconds = 0;
    } else {
        __atomic_store_n(&own->sleeping, 1, __ATOMIC_SEQ_CST);
        events_lock(own);
        if (own->woken.count) nanoseconds = 0;
        events_unlock(own);
    }
    // Rounding up avoids short waits that end too early.
    int64_t milliseconds = nanoseconds < 0 ? -1 : nanoseconds > 3600000000000 ? 3600000 : (nanoseconds + 999999) / 1000000;
    (void)milliseconds;
#if defined(EVENTS_EPOLL)
    struct epoll_event found[256];
    int count = epoll_wait(own->queue, found, 256, (int)milliseconds);
    __atomic_store_n(&own->sleeping, 0, __ATOMIC_SEQ_CST);
    for (int index = 0; index < count; index++) {
        if (found[index].data.fd == own->alarm) continue;
        event_socket *item = events_socket(own, found[index].data.fd);
        uint32_t flags = found[index].events, bits = 0;
        if (flags & (EPOLLIN | EPOLLRDHUP | EPOLLHUP | EPOLLERR)) bits |= 1;
        if (flags & (EPOLLOUT | EPOLLHUP | EPOLLERR)) bits |= 2;
        events_report(own, item, bits);
        if (item->count && events_arm(own, found[index].data.fd, events_interest(item)) < 0) events_report(own, item, 3);
    }
#elif defined(EVENTS_KQUEUE)
    struct kevent found[256];
    struct timespec wait = {nanoseconds / 1000000000, nanoseconds % 1000000000};
    int count = kevent(own->queue, own->changes, own->change_count, found, 256, nanoseconds < 0 ? NULL : &wait);
    __atomic_store_n(&own->sleeping, 0, __ATOMIC_SEQ_CST);
    own->change_count = 0;
    for (int index = 0; index < count; index++) {
        if (found[index].filter == EVFILT_USER) continue;
        uint32_t bits = found[index].filter == EVFILT_READ ? 1 : 2;
        events_report(own, events_socket(own, (int64_t)found[index].ident), bits);
    }
#elif defined(__wasi__)
    if (nanoseconds > 0) doom_rt_sleep(nanoseconds);
#else
    struct pollfd *list = malloc((own->socket_count + 1) * sizeof *list);
    if (!list) abort();
    unsigned used = 0;
#if defined(_WIN32)
    list[used++] = (struct pollfd){own->alarm, POLLIN, 0};
#endif
    for (uintptr_t index = 0; index < own->socket_count; index++) {
        uint32_t interest = events_interest(&own->sockets[index]);
        if (!interest) {
            // Forget sockets that nobody waits for.
            free(own->sockets[index].waiters);
            own->sockets[index--] = own->sockets[--own->socket_count];
            continue;
        }
        short wanted = (short)(((interest & 1) ? POLLIN : 0) | ((interest & 2) ? POLLOUT : 0));
        list[used++] = (struct pollfd){(socket_type)own->sockets[index].socket, wanted, 0};
    }
    int count = poll(list, used, (int)milliseconds);
    __atomic_store_n(&own->sleeping, 0, __ATOMIC_SEQ_CST);
    unsigned first = 0;
#if defined(_WIN32)
    first = 1;
    char byte;
    if (count > 0 && list[0].revents) while (recv(own->alarm, &byte, 1, 0) > 0) {}
#endif
    for (unsigned index = first; count > 0 && index < used; index++) {
        short flags = list[index].revents;
        uint32_t bits = ((flags & (POLLIN | POLLHUP | POLLERR | POLLNVAL)) ? 1 : 0) | ((flags & (POLLOUT | POLLHUP | POLLERR | POLLNVAL)) ? 2 : 0);
        if (bits) events_report(own, &own->sockets[index - first], bits);
    }
    free(list);
#endif
    uintptr_t done = 0;
    while (done < limit && done < own->ready.count) {
        tokens[done] = own->ready.tokens[done];
        done++;
    }
    own->ready.count -= done;
    if (own->ready.count) memmove(own->ready.tokens, own->ready.tokens + done, own->ready.count * sizeof *tokens);
    events_lock(own);
    uintptr_t taken = 0;
    while (done < limit && taken < own->woken.count) tokens[done++] = own->woken.tokens[taken++];
    own->woken.count -= taken;
    if (own->woken.count) memmove(own->woken.tokens, own->woken.tokens + taken, own->woken.count * sizeof *tokens);
    events_unlock(own);
    return (int64_t)done;
}

// Time zones
//
// Windows has no files with zones that a program could read, but a library
// with the same data. The result are times, offsets, and whether it is summer
// time, starting with the offset before the first change.
#if defined(_WIN32) || defined(DOOM_TEST_ZONES)
#if defined(_WIN32)
#define ICU __cdecl
static void *zone_function(const char *name) {
    HMODULE library = LoadLibraryExA("icu.dll", NULL, LOAD_LIBRARY_SEARCH_SYSTEM32);
    return library ? (void *)GetProcAddress(library, name) : NULL;
}
#else
#define ICU
#include <dlfcn.h>
static void *zone_function(const char *name) { return dlsym(dlopen("/usr/lib/libicucore.dylib", 1), name); }
#endif

int64_t doom_rt_zone(const uint8_t *name, uintptr_t length, int64_t *out, uintptr_t limit) {
    void *(ICU *open)(const uint16_t *, int32_t, const char *, int, int *) = zone_function("ucal_open");
    void (ICU *close)(void *) = zone_function("ucal_close");
    void (ICU *set)(void *, double, int *) = zone_function("ucal_setMillis");
    int32_t (ICU *get)(const void *, int, int *) = zone_function("ucal_get");
    signed char (ICU *next)(const void *, int, double *, int *) = zone_function("ucal_getTimeZoneTransitionDate");
    int32_t (ICU *known)(const uint16_t *, int32_t, uint16_t *, int32_t, signed char *, int *) = zone_function("ucal_getCanonicalTimeZoneID");
    if (!open || !close || !set || !get || !next || !known) return -RT_UNSUPPORTED;
    uint16_t wide[256], canonical[256];
    if (length > 255) return -RT_NOT_FOUND;
    for (uintptr_t i = 0; i < length; i++) wide[i] = name[i];
    int error = 0;
    if (length) {
        // Unknown names would mean the time of Greenwich.
        known(wide, (int32_t)length, canonical, 256, NULL, &error);
        if (error > 0) return -RT_NOT_FOUND;
    }
    void *calendar = open(length ? wide : NULL, (int32_t)length, "en", 0, &error);
    if (error > 0 || !calendar) return -RT_OTHER;
    // From 1800 to 2200, in milliseconds.
    double time = -5364662400000.0, end = 7258118400000.0;
    uintptr_t count = 0;
    while (count < limit && time < end) {
        set(calendar, time, &error);
        int64_t summer = get(calendar, 16, &error);
        int64_t offset = (get(calendar, 15, &error) + summer) / 1000;
        if (error > 0) break;
        out[count * 3] = (int64_t)(time / 1000);
        out[count * 3 + 1] = offset;
        out[count * 3 + 2] = summer != 0;
        count++;
        if (!next(calendar, 0, &time, &error) || error > 0) break;
    }
    close(calendar);
    return error > 0 ? -RT_OTHER : (int64_t)count;
}
#else
int64_t doom_rt_zone(const uint8_t *name, uintptr_t length, int64_t *out, uintptr_t limit) {
    (void)name;
    (void)length;
    (void)out;
    (void)limit;
    return -RT_UNSUPPORTED;
}
#endif

// Encrypted connections
//
// The library of the system does the work: Secure Transport on macOS,
// Schannel on Windows, and OpenSSL elsewhere. They are loaded by the first
// connection, so other programs do not need them.
//
// Certificates and keys are in DER. Lists of certificates have four bytes with
// the length before each, and lists of protocols one byte, as in TLS itself.

typedef struct {
    const uint8_t *bytes;
    uintptr_t length;
} tls_bytes;

// Take the next certificate from a list.
#if !defined(__wasi__)
static bool tls_next(tls_bytes *list, tls_bytes *item) {
    if (list->length < 4) return false;
    uintptr_t size = (uintptr_t)list->bytes[0] << 24 | (uintptr_t)list->bytes[1] << 16 | (uintptr_t)list->bytes[2] << 8 | list->bytes[3];
    if (size > list->length - 4) return false;
    *item = (tls_bytes){list->bytes + 4, size};
    list->bytes += 4 + size;
    list->length -= 4 + size;
    return true;
}
#endif

void doom_rt_tls_close(void *connection);
#if defined(__wasi__)
int64_t doom_rt_tls_server(const uint8_t *chain, uintptr_t chain_length, const uint8_t *key, uintptr_t key_length,
    const uint8_t *protocols, uintptr_t protocols_length, void **out) {
    (void)chain, (void)chain_length, (void)key, (void)key_length, (void)protocols, (void)protocols_length, (void)out;
    return -RT_UNSUPPORTED;
}
void doom_rt_tls_server_free(void *server) { (void)server; }
int64_t doom_rt_tls_start(void *server, int64_t socket_id, const uint8_t *path, uintptr_t length, const uint8_t *protocols,
    uintptr_t protocols_length, const uint8_t *wanted, uintptr_t wanted_length, void **out) {
    (void)server, (void)socket_id, (void)path, (void)length, (void)protocols, (void)protocols_length, (void)wanted, (void)wanted_length, (void)out;
    return -RT_UNSUPPORTED;
}
int64_t doom_rt_tls_handshake(void *connection) { (void)connection; return -RT_UNSUPPORTED; }
bool doom_rt_tls_wants_write(const void *connection) { (void)connection; return false; }
int64_t doom_rt_tls_protocol(void *connection, uint8_t *to) { (void)connection, (void)to; return 0; }
int64_t doom_rt_tls_read(void *connection, uint8_t *to, uintptr_t count) { (void)connection, (void)to, (void)count; return -RT_UNSUPPORTED; }
int64_t doom_rt_tls_write(void *connection, const uint8_t *from, uintptr_t count) { (void)connection, (void)from, (void)count; return -RT_UNSUPPORTED; }
void doom_rt_tls_close(void *connection) { (void)connection; }
#elif defined(_WIN32)
#define SECURITY_WIN32
#include <sspi.h>
#include <schannel.h>
#include <wincrypt.h>
#include <ncrypt.h>

// Newer systems need this description of credentials for TLS 1.3.
typedef struct {
    DWORD version, format, count;
    PCCERT_CONTEXT *certificates;
    HCERTSTORE roots;
    DWORD mapper_count;
    void *mappers;
    DWORD lifespan, flags, parameter_count;
    void *parameters;
} tls_credentials;

#define CRYPT_FUNCTIONS(X) \
    X(CertOpenStore) X(CertCloseStore) X(CertAddEncodedCertificateToStore) X(CertFreeCertificateContext) X(CertSetCertificateContextProperty)
#define NCRYPT_FUNCTIONS(X) X(NCryptOpenStorageProvider) X(NCryptImportKey) X(NCryptDeleteKey) X(NCryptFreeObject)
#define X(name) __typeof__(name) *name;
static struct { CRYPT_FUNCTIONS(X) } crypt;
static struct { NCRYPT_FUNCTIONS(X) } keys;
#undef X
static PSecurityFunctionTableW security;
static bool keys_ready;
static INIT_ONCE tls_once = INIT_ONCE_STATIC_INIT;

static BOOL CALLBACK tls_prepare(PINIT_ONCE once, PVOID parameter, PVOID *context) {
    (void)once, (void)parameter, (void)context;
    HMODULE library = LoadLibraryExA("crypt32.dll", NULL, LOAD_LIBRARY_SEARCH_SYSTEM32);
    HMODULE store = LoadLibraryExA("ncrypt.dll", NULL, LOAD_LIBRARY_SEARCH_SYSTEM32);
    HMODULE base = LoadLibraryExA("secur32.dll", NULL, LOAD_LIBRARY_SEARCH_SYSTEM32);
    if (!library || !base) return TRUE;
#define X(name) if (!(crypt.name = (__typeof__(name) *)(void *)GetProcAddress(library, #name))) return TRUE;
    CRYPT_FUNCTIONS(X)
#undef X
    INIT_SECURITY_INTERFACE_W start = (INIT_SECURITY_INTERFACE_W)(void *)GetProcAddress(base, "InitSecurityInterfaceW");
    if (start) security = start();
    if (!store) return TRUE;
#define X(name) if (!(keys.name = (__typeof__(name) *)(void *)GetProcAddress(store, #name))) return TRUE;
    NCRYPT_FUNCTIONS(X)
#undef X
    keys_ready = true;
    return TRUE;
}

typedef struct {
    CredHandle credentials;
    bool has_credentials;
    HCERTSTORE store;
    PCCERT_CONTEXT certificate;
    NCRYPT_KEY_HANDLE key;
    uint8_t *protocols;
    uintptr_t protocols_length;
} tls_server;

typedef struct {
    uint8_t *bytes;
    uintptr_t start, length, capacity;
} tls_buffer;

typedef struct {
    int64_t socket;
    tls_server *server;
    CredHandle credentials;
    bool has_credentials;
    CtxtHandle session;
    bool has_session, is_done, is_open, wants_write, is_closed;
    SecPkgContext_StreamSizes sizes;
    wchar_t host[256];
    uint8_t *protocols;
    uintptr_t protocols_length;
    uint8_t *wanted;
    uintptr_t wanted_length;
    // Received and encrypted, decrypted, and encrypted bytes to send.
    tls_buffer in, plain, out;
    // Size of the text in the bytes that are not sent yet.
    uintptr_t pending;
    // What both sides agreed on. The library forgets it after later messages.
    uint8_t agreed[255];
    uint8_t agreed_length;
} tls_connection;

static uint8_t *tls_copy(const uint8_t *bytes, uintptr_t length) {
    uint8_t *copy = malloc(length ? length : 1);
    if (copy && length) memcpy(copy, bytes, length);
    return copy;
}
static bool tls_room(tls_buffer *buffer, uintptr_t count) {
    if (buffer->start) {
        memmove(buffer->bytes, buffer->bytes + buffer->start, buffer->length);
        buffer->start = 0;
    }
    if (buffer->length + count <= buffer->capacity) return true;
    uint8_t *bytes = realloc(buffer->bytes, buffer->length + count);
    if (!bytes) return false;
    buffer->bytes = bytes;
    buffer->capacity = buffer->length + count;
    return true;
}
static bool tls_append(tls_buffer *buffer, const void *bytes, uintptr_t count) {
    if (!count) return true;
    if (!tls_room(buffer, count)) return false;
    memcpy(buffer->bytes + buffer->length, bytes, count);
    buffer->length += count;
    return true;
}

static int64_t tls_status(SECURITY_STATUS status) {
    switch ((DWORD)status) {
    case (DWORD)SEC_E_UNTRUSTED_ROOT:
    case (DWORD)SEC_E_WRONG_PRINCIPAL:
    case (DWORD)SEC_E_CERT_EXPIRED:
    case (DWORD)SEC_E_CERT_UNKNOWN:
    case (DWORD)CERT_E_CN_NO_MATCH:
    case (DWORD)CERT_E_EXPIRED:
    case (DWORD)CERT_E_UNTRUSTEDROOT:
    case (DWORD)CERT_E_CHAINING:
    case (DWORD)CRYPT_E_REVOKED: return -RT_UNTRUSTED;
    case (DWORD)SEC_E_INSUFFICIENT_MEMORY: return -RT_OTHER;
    default: return -RT_INVALID_DATA;
    }
}

static bool tls_acquire(CredHandle *out, const wchar_t *side_name, bool is_server, PCCERT_CONTEXT certificate, DWORD flags) {
    PCCERT_CONTEXT list[1] = {certificate};
    TimeStamp expires;
    DWORD use = is_server ? SECPKG_CRED_INBOUND : SECPKG_CRED_OUTBOUND;
    tls_credentials modern = {.version = 5, .count = certificate ? 1 : 0, .certificates = certificate ? list : NULL, .flags = flags};
    if (security->AcquireCredentialsHandleW(NULL, (wchar_t *)side_name, use, NULL, &modern, NULL, NULL, out, &expires) == SEC_E_OK) return true;
    SCHANNEL_CRED old = {.dwVersion = SCHANNEL_CRED_VERSION, .cCreds = certificate ? 1 : 0, .paCred = certificate ? list : NULL, .dwFlags = flags};
    old.grbitEnabledProtocols = is_server ? 0x00000400 : 0x00000800; // TLS 1.2
    return security->AcquireCredentialsHandleW(NULL, (wchar_t *)side_name, use, NULL, &old, NULL, NULL, out, &expires) == SEC_E_OK;
}

void doom_rt_tls_server_free(void *server) {
    tls_server *own = server;
    if (own->has_credentials) security->FreeCredentialsHandle(&own->credentials);
    if (own->certificate) crypt.CertFreeCertificateContext(own->certificate);
    if (own->store) crypt.CertCloseStore(own->store, 0);
    // The key only lived in the store of the user for this server.
    if (own->key) keys.NCryptDeleteKey(own->key, 0);
    free(own->protocols);
    free(own);
}
int64_t doom_rt_tls_server(const uint8_t *chain, uintptr_t chain_length, const uint8_t *key, uintptr_t key_length,
    const uint8_t *protocols, uintptr_t protocols_length, void **out) {
    InitOnceExecuteOnce(&tls_once, tls_prepare, NULL, NULL);
    if (!security || !keys_ready) return -RT_UNSUPPORTED;
    tls_server *own = calloc(1, sizeof *own);
    if (!own) return -RT_OTHER;
    int64_t status = -RT_INVALID_DATA;
    NCRYPT_PROV_HANDLE provider = 0;
    own->protocols = tls_copy(protocols, protocols_length);
    own->protocols_length = protocols_length;
    own->store = crypt.CertOpenStore(CERT_STORE_PROV_MEMORY, 0, 0, CERT_STORE_CREATE_NEW_FLAG, NULL);
    if (!own->store || !own->protocols) goto failed;
    tls_bytes list = {chain, chain_length}, item;
    while (tls_next(&list, &item)) {
        if (!crypt.CertAddEncodedCertificateToStore(own->store, X509_ASN_ENCODING, item.bytes, (DWORD)item.length,
            CERT_STORE_ADD_ALWAYS, own->certificate ? NULL : &own->certificate)) goto failed;
    }
    if (!own->certificate || list.length) goto failed;
    // Schannel lives in another process, so it only finds keys with a name.
    static LONG counter;
    wchar_t name[64], place[] = L"Microsoft Software Key Storage Provider";
    _snwprintf(name, 64, L"doom-%lu-%ld-%llu", GetCurrentProcessId(), InterlockedIncrement(&counter), (unsigned long long)GetTickCount64());
    BCryptBuffer part = {(ULONG)(wcslen(name) + 1) * 2, 45 /* NCRYPTBUFFER_PKCS_KEY_NAME */, name};
    BCryptBufferDesc description = {0, 1, &part};
    if (keys.NCryptOpenStorageProvider(&provider, place, 0)) goto failed;
    if (keys.NCryptImportKey(provider, 0, L"PKCS8_PRIVATEKEY", &description, &own->key, (PBYTE)key, (DWORD)key_length, 0x40 /* silent */)) goto failed;
    CRYPT_KEY_PROV_INFO info = {.pwszContainerName = name, .pwszProvName = place};
    if (!crypt.CertSetCertificateContextProperty(own->certificate, CERT_KEY_PROV_INFO_PROP_ID, 0, &info)) goto failed;
    if (!tls_acquire(&own->credentials, UNISP_NAME_W, true, own->certificate, SCH_USE_STRONG_CRYPTO | SCH_CRED_NO_SYSTEM_MAPPER)) goto failed;
    own->has_credentials = true;
    keys.NCryptFreeObject(provider);
    *out = own;
    return 0;
failed:
    if (provider) keys.NCryptFreeObject(provider);
    doom_rt_tls_server_free(own);
    return status;
}

int64_t doom_rt_tls_start(void *server, int64_t socket_id, const uint8_t *path, uintptr_t length, const uint8_t *protocols,
    uintptr_t protocols_length, const uint8_t *wanted, uintptr_t wanted_length, void **out) {
    InitOnceExecuteOnce(&tls_once, tls_prepare, NULL, NULL);
    if (!security) return -RT_UNSUPPORTED;
    tls_connection *own = calloc(1, sizeof *own);
    if (!own) return -RT_OTHER;
    own->socket = socket_id;
    own->server = server;
    if (server) {
        protocols = own->server->protocols;
        protocols_length = own->server->protocols_length;
    }
    own->protocols = tls_copy(protocols, protocols_length);
    own->protocols_length = protocols_length;
    own->wanted = tls_copy(wanted, wanted_length);
    own->wanted_length = wanted_length;
    int64_t status = own->protocols && own->wanted ? 0 : -RT_OTHER;
    if (!server && !status) {
        if (length == 0 || memchr(path, 0, length) || !MultiByteToWideChar(CP_UTF8, 0, (const char *)path, (int)length, own->host, 255)) {
            status = -RT_INVALID;
        } else if (tls_acquire(&own->credentials, UNISP_NAME_W, false, NULL, SCH_USE_STRONG_CRYPTO | SCH_CRED_NO_DEFAULT_CREDS
            | (wanted_length ? SCH_CRED_MANUAL_CRED_VALIDATION : SCH_CRED_AUTO_CRED_VALIDATION))) {
            own->has_credentials = true;
        } else {
            status = -RT_UNSUPPORTED;
        }
    }
    if (status) {
        doom_rt_tls_close(own);
        return status;
    }
    *out = own;
    return 0;
}

// Send what is encrypted.
static int64_t tls_flush(tls_connection *own) {
    while (own->out.length) {
        int64_t count = doom_rt_socket_write(own->socket, own->out.bytes + own->out.start, own->out.length);
        own->wants_write = count == -RT_WOULD_BLOCK;
        if (count < 0) return count;
        own->out.start += (uintptr_t)count;
        own->out.length -= (uintptr_t)count;
    }
    own->out.start = 0;
    return 0;
}
static int64_t tls_fill(tls_connection *own) {
    own->wants_write = false;
    if (!tls_room(&own->in, 16384)) return -RT_OTHER;
    int64_t count = doom_rt_socket_read(own->socket, own->in.bytes + own->in.length, own->in.capacity - own->in.length);
    if (count > 0) own->in.length += (uintptr_t)count;
    return count;
}

#ifndef SEC_E_APPLICATION_PROTOCOL_MISMATCH
#define SEC_E_APPLICATION_PROTOCOL_MISMATCH ((SECURITY_STATUS)0x80090367)
#endif

// Give received bytes to the library, and keep its answer for sending.
static SECURITY_STATUS tls_step(tls_connection *own) {
    union { SEC_APPLICATION_PROTOCOLS list; uint8_t bytes[1024]; } offer;
    SecBuffer in[3], sent[2] = {{0, SECBUFFER_TOKEN, NULL}, {0, SECBUFFER_ALERT, NULL}};
    unsigned count = 0;
    uintptr_t given = own->in.length;
    if (own->has_session || own->server) {
        in[count++] = (SecBuffer){(unsigned long)given, SECBUFFER_TOKEN, own->in.bytes ? own->in.bytes + own->in.start : NULL};
        in[count++] = (SecBuffer){0, SECBUFFER_EMPTY, NULL};
    }
    if (!own->has_session && own->protocols_length && own->protocols_length < 900) {
        offer.list.ProtocolListsSize = (unsigned long)(offsetof(SEC_APPLICATION_PROTOCOL_LIST, ProtocolList) + own->protocols_length);
        offer.list.ProtocolLists[0].ProtoNegoExt = SecApplicationProtocolNegotiationExt_ALPN;
        offer.list.ProtocolLists[0].ProtocolListSize = (unsigned short)own->protocols_length;
        memcpy(offer.list.ProtocolLists[0].ProtocolList, own->protocols, own->protocols_length);
        in[count++] = (SecBuffer){(unsigned long)(sizeof(unsigned long) + offer.list.ProtocolListsSize), SECBUFFER_APPLICATION_PROTOCOLS, &offer};
    }
    SecBufferDesc from = {SECBUFFER_VERSION, count, in}, to = {SECBUFFER_VERSION, 2, sent};
    TimeStamp expires;
    unsigned long result;
    SECURITY_STATUS status;
    if (own->server) {
        status = security->AcceptSecurityContext(&own->server->credentials, own->has_session ? &own->session : NULL, &from,
            ASC_REQ_CONFIDENTIALITY | ASC_REQ_REPLAY_DETECT | ASC_REQ_SEQUENCE_DETECT | ASC_REQ_STREAM | ASC_REQ_ALLOCATE_MEMORY | ASC_REQ_EXTENDED_ERROR,
            0, &own->session, &to, &result, &expires);
    } else {
        status = security->InitializeSecurityContextW(&own->credentials, own->has_session ? &own->session : NULL, own->host,
            ISC_REQ_CONFIDENTIALITY | ISC_REQ_REPLAY_DETECT | ISC_REQ_SEQUENCE_DETECT | ISC_REQ_STREAM | ISC_REQ_ALLOCATE_MEMORY | ISC_REQ_EXTENDED_ERROR,
            0, 0, count ? &from : NULL, 0, &own->session, &to, &result, &expires);
    }
    if (own->server && !own->has_session && own->protocols_length && status == SEC_E_APPLICATION_PROTOCOL_MISMATCH) {
        // Other libraries go on without a protocol, so begin again like them.
        for (int i = 0; i < 2; i++) if (sent[i].pvBuffer) security->FreeContextBuffer(sent[i].pvBuffer);
        own->protocols_length = 0;
        return tls_step(own);
    }
    if (status == SEC_E_OK || status == SEC_I_CONTINUE_NEEDED) own->has_session = true;
    for (int i = 0; i < 2; i++) {
        if (!sent[i].pvBuffer) continue;
        if (!tls_append(&own->out, sent[i].pvBuffer, sent[i].cbBuffer)) status = SEC_E_INSUFFICIENT_MEMORY;
        security->FreeContextBuffer(sent[i].pvBuffer);
    }
    if (status == SEC_E_INCOMPLETE_MESSAGE || !given) return status;
    // The library did not use everything.
    uintptr_t rest = 0;
    for (unsigned i = 0; i < count; i++) if (in[i].BufferType == SECBUFFER_EXTRA) rest = in[i].cbBuffer;
    own->in.start += given - rest;
    own->in.length = rest;
    return status;
}

int64_t doom_rt_tls_handshake(void *connection) {
    tls_connection *own = connection;
    if (own->is_open) return 0;
    for (;;) {
        int64_t status = tls_flush(own);
        if (status) return status;
        if (own->is_done) break;
        bool needs_bytes = own->has_session || own->server;
        SECURITY_STATUS result = needs_bytes && !own->in.length ? SEC_E_INCOMPLETE_MESSAGE : tls_step(own);
        if (result == SEC_E_OK) {
            own->is_done = true;
        } else if (result == SEC_E_INCOMPLETE_MESSAGE) {
            int64_t count = tls_fill(own);
            if (count <= 0) return count ? count : -RT_RESET;
        } else if (result != SEC_I_CONTINUE_NEEDED) {
            // Tell the other side what went wrong, when that is possible.
            tls_flush(own);
            return tls_status(result);
        }
    }
    if (own->wanted_length) {
        PCCERT_CONTEXT found = NULL;
        security->QueryContextAttributesW(&own->session, SECPKG_ATTR_REMOTE_CERT_CONTEXT, &found);
        bool same = found && found->cbCertEncoded == own->wanted_length && !memcmp(found->pbCertEncoded, own->wanted, own->wanted_length);
        if (found) crypt.CertFreeCertificateContext(found);
        if (!same) return -RT_UNTRUSTED;
    }
    if (security->QueryContextAttributesW(&own->session, SECPKG_ATTR_STREAM_SIZES, &own->sizes) != SEC_E_OK) return -RT_OTHER;
    SecPkgContext_ApplicationProtocol found = {0};
    if (security->QueryContextAttributesW(&own->session, SECPKG_ATTR_APPLICATION_PROTOCOL, &found) == SEC_E_OK
        && found.ProtoNegoStatus == SecApplicationProtocolNegotiationStatus_Success) {
        memcpy(own->agreed, found.ProtocolId, found.ProtocolIdSize);
        own->agreed_length = found.ProtocolIdSize;
    }
    own->is_open = true;
    return 0;
}
int64_t doom_rt_tls_protocol(void *connection, uint8_t *to) {
    tls_connection *own = connection;
    memcpy(to, own->agreed, own->agreed_length);
    return own->agreed_length;
}
bool doom_rt_tls_wants_write(const void *connection) { return ((const tls_connection *)connection)->wants_write; }

int64_t doom_rt_tls_read(void *connection, uint8_t *to, uintptr_t count) {
    tls_connection *own = connection;
    if (!count) return 0;
    while (!own->plain.length) {
        if (own->is_closed) return 0;
        SECURITY_STATUS result = SEC_E_INCOMPLETE_MESSAGE;
        if (own->in.length) {
            SecBuffer parts[4] = {{(unsigned long)own->in.length, SECBUFFER_DATA, own->in.bytes + own->in.start}};
            SecBufferDesc message = {SECBUFFER_VERSION, 4, parts};
            uintptr_t given = own->in.length;
            result = security->DecryptMessage(&own->session, &message, 0, NULL);
            if (result == SEC_E_OK || result == SEC_I_RENEGOTIATE || result == SEC_I_CONTEXT_EXPIRED) {
                uintptr_t rest = 0;
                for (int i = 0; i < 4; i++) {
                    if (parts[i].BufferType == SECBUFFER_EXTRA) rest = parts[i].cbBuffer;
                    // Only then it is content. Otherwise the bytes are still encrypted.
                    if (result == SEC_E_OK && parts[i].BufferType == SECBUFFER_DATA && !tls_append(&own->plain, parts[i].pvBuffer, parts[i].cbBuffer)) return -RT_OTHER;
                }
                own->in.start += given - rest;
                own->in.length = rest;
            }
        }
        if (result == SEC_E_INCOMPLETE_MESSAGE) {
            int64_t received = tls_fill(own);
            // The connection ended without a farewell, so data may be missing.
            if (received <= 0) return received ? received : -RT_RESET;
        } else if (result == SEC_I_CONTEXT_EXPIRED) {
            own->is_closed = true;
        } else if (result == SEC_I_RENEGOTIATE) {
            // Later messages of a handshake, such as new keys or tickets.
            SECURITY_STATUS next = tls_step(own);
            if (next != SEC_E_OK && next != SEC_I_CONTINUE_NEEDED && next != SEC_E_INCOMPLETE_MESSAGE) return tls_status(next);
        } else if (result != SEC_E_OK) {
            return tls_status(result);
        }
    }
    uintptr_t done = own->plain.length < count ? own->plain.length : count;
    memcpy(to, own->plain.bytes + own->plain.start, done);
    own->plain.start += done;
    own->plain.length -= done;
    return (int64_t)done;
}
int64_t doom_rt_tls_write(void *connection, const uint8_t *from, uintptr_t count) {
    tls_connection *own = connection;
    int64_t status = tls_flush(own);
    if (status) return status;
    if (!own->pending) {
        if (count > own->sizes.cbMaximumMessage) count = own->sizes.cbMaximumMessage;
        if (!tls_room(&own->out, own->sizes.cbHeader + count + own->sizes.cbTrailer)) return -RT_OTHER;
        uint8_t *place = own->out.bytes;
        memcpy(place + own->sizes.cbHeader, from, count);
        SecBuffer parts[4] = {
            {own->sizes.cbHeader, SECBUFFER_STREAM_HEADER, place},
            {(unsigned long)count, SECBUFFER_DATA, place + own->sizes.cbHeader},
            {own->sizes.cbTrailer, SECBUFFER_STREAM_TRAILER, place + own->sizes.cbHeader + count},
            {0, SECBUFFER_EMPTY, NULL},
        };
        SecBufferDesc message = {SECBUFFER_VERSION, 4, parts};
        SECURITY_STATUS result = security->EncryptMessage(&own->session, 0, &message, 0);
        if (result != SEC_E_OK) return tls_status(result);
        own->out.length = (uintptr_t)parts[0].cbBuffer + parts[1].cbBuffer + parts[2].cbBuffer;
        own->pending = count;
        status = tls_flush(own);
        if (status) return status;
    }
    int64_t done = (int64_t)own->pending;
    own->pending = 0;
    return done;
}
void doom_rt_tls_close(void *connection) {
    tls_connection *own = connection;
    if (own->is_open && !own->out.length) {
        DWORD farewell = SCHANNEL_SHUTDOWN;
        SecBuffer part = {sizeof farewell, SECBUFFER_TOKEN, &farewell};
        SecBufferDesc message = {SECBUFFER_VERSION, 1, &part};
        if (security->ApplyControlToken(&own->session, &message) == SEC_E_OK) {
            own->in.length = 0;
            tls_step(own);
            tls_flush(own);
        }
    }
    if (own->has_session) security->DeleteSecurityContext(&own->session);
    if (own->has_credentials) security->FreeCredentialsHandle(&own->credentials);
    free(own->protocols);
    free(own->wanted);
    free(own->in.bytes);
    free(own->plain.bytes);
    free(own->out.bytes);
    free(own);
}
#else
// Old C libraries keep `dlopen` in a library of its own, and programs
// without shared libraries lack it.
extern void *dlopen(const char *path, int mode) __attribute__((weak));
extern void *dlsym(void *library, const char *name) __attribute__((weak));

static pthread_once_t tls_once = PTHREAD_ONCE_INIT;
static bool tls_ready;

static bool tls_load(const char *const *libraries, const char *const *names, void **functions, size_t count) {
    if (!dlopen || !dlsym) return false;
    for (; *libraries; libraries++) {
        void *library = dlopen(*libraries, 1);
        if (!library) continue;
        size_t found = 0;
        while (found < count && (functions[found] = dlsym(library, names[found]))) found++;
        if (found == count) return true;
    }
    return false;
}

#define TLS_POINTER(result, name, parameters) result(*name) parameters;
#define TLS_NAME(result, name, parameters) #name,
#define TLS_COUNT(table) (sizeof(table) / sizeof(void *))

#if defined(__APPLE__) && !defined(DOOM_OPENSSL)
typedef const void *mac_object;

#define MAC_FUNCTIONS(X) \
    X(mac_object, SSLCreateContext, (mac_object, int, int)) \
    X(int32_t, SSLSetIOFuncs, (mac_object, void *, void *)) \
    X(int32_t, SSLSetConnection, (mac_object, const void *)) \
    X(int32_t, SSLSetPeerDomainName, (mac_object, const char *, size_t)) \
    X(int32_t, SSLSetProtocolVersionMin, (mac_object, int)) \
    X(int32_t, SSLSetSessionOption, (mac_object, int, unsigned char)) \
    X(int32_t, SSLSetCertificate, (mac_object, mac_object)) \
    X(int32_t, SSLSetALPNProtocols, (mac_object, mac_object)) \
    X(int32_t, SSLCopyALPNProtocols, (mac_object, mac_object *)) \
    X(int32_t, SSLCopyPeerTrust, (mac_object, mac_object *)) \
    X(mac_object, SecTrustCopyCertificateChain, (mac_object)) \
    X(mac_object, SecCertificateCopyData, (mac_object)) \
    X(mac_object, SecCertificateCreateWithData, (mac_object, mac_object)) \
    X(mac_object, SecKeyCreateWithData, (mac_object, mac_object, mac_object *)) \
    X(mac_object, SecIdentityCreate, (mac_object, mac_object, mac_object)) \
    X(int32_t, SSLHandshake, (mac_object)) \
    X(int32_t, SSLRead, (mac_object, void *, size_t, size_t *)) \
    X(int32_t, SSLWrite, (mac_object, const void *, size_t, size_t *)) \
    X(int32_t, SSLClose, (mac_object))
#define MAC_VARIABLES(X) \
    X(kSecAttrKeyType) X(kSecAttrKeyTypeRSA) X(kSecAttrKeyTypeECSECPrimeRandom) X(kSecAttrKeyClass) X(kSecAttrKeyClassPrivate)
#define BASE_FUNCTIONS(X) \
    X(void, CFRelease, (mac_object)) \
    X(mac_object, CFDataCreate, (mac_object, const uint8_t *, long)) \
    X(const uint8_t *, CFDataGetBytePtr, (mac_object)) \
    X(long, CFDataGetLength, (mac_object)) \
    X(mac_object, CFArrayCreateMutable, (mac_object, long, const void *)) \
    X(void, CFArrayAppendValue, (mac_object, mac_object)) \
    X(long, CFArrayGetCount, (mac_object)) \
    X(mac_object, CFArrayGetValueAtIndex, (mac_object, long)) \
    X(mac_object, CFDictionaryCreate, (mac_object, const mac_object *, const mac_object *, long, const void *, const void *)) \
    X(mac_object, CFStringCreateWithBytes, (mac_object, const uint8_t *, long, uint32_t, unsigned char)) \
    X(unsigned char, CFStringGetCString, (mac_object, char *, long, uint32_t))
#define BASE_VARIABLES(X) X(kCFTypeArrayCallBacks) X(kCFTypeDictionaryKeyCallBacks) X(kCFTypeDictionaryValueCallBacks)
#define VARIABLE_POINTER(name) const mac_object *name;
#define VARIABLE_NAME(name) #name,
static struct { MAC_FUNCTIONS(TLS_POINTER) MAC_VARIABLES(VARIABLE_POINTER) } mac;
static struct { BASE_FUNCTIONS(TLS_POINTER) BASE_VARIABLES(VARIABLE_POINTER) } base;

static void tls_prepare(void) {
    static const char *const security[] = {"/System/Library/Frameworks/Security.framework/Security", NULL};
    static const char *const foundation[] = {"/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation", NULL};
    static const char *const names[] = {MAC_FUNCTIONS(TLS_NAME) MAC_VARIABLES(VARIABLE_NAME)};
    static const char *const others[] = {BASE_FUNCTIONS(TLS_NAME) BASE_VARIABLES(VARIABLE_NAME)};
    tls_ready = tls_load(security, names, (void **)&mac, TLS_COUNT(mac)) && tls_load(foundation, others, (void **)&base, TLS_COUNT(base));
}

#define MAC_UTF8 0x08000100
#define MAC_WOULD_BLOCK (-9803)
#define MAC_CLOSED (-9805)
#define MAC_ABORTED (-9806)
#define MAC_CHECK_PEER (-9841)

// The library only offers protocols, and never chooses one for a server.
typedef struct {
    // The identity and the other certificates.
    mac_object certificates;
} tls_server;

typedef struct {
    int64_t socket;
    mac_object session, wanted;
    // Last failure of the socket.
    int64_t status;
    // Size of the text that the library keeps until the socket has room.
    size_t pending;
    bool is_open, wants_write, is_rejected;
} tls_connection;

static void mac_release(mac_object object) { if (object) base.CFRelease(object); }

static int32_t mac_receive(const void *connection, void *data, size_t *length) {
    tls_connection *own = (tls_connection *)connection;
    size_t done = 0;
    int32_t result = 0;
    while (done < *length) {
        int64_t count = doom_rt_socket_read(own->socket, (uint8_t *)data + done, *length - done);
        if (count <= 0) {
            own->status = count;
            own->wants_write = false;
            result = count == 0 ? MAC_CLOSED : count == -RT_WOULD_BLOCK ? MAC_WOULD_BLOCK : MAC_ABORTED;
            break;
        }
        done += (size_t)count;
    }
    *length = done;
    return result;
}
static int32_t mac_send(const void *connection, const void *data, size_t *length) {
    tls_connection *own = (tls_connection *)connection;
    size_t done = 0;
    int32_t result = 0;
    while (done < *length) {
        int64_t count = doom_rt_socket_write(own->socket, (const uint8_t *)data + done, *length - done);
        if (count < 0) {
            own->status = count;
            own->wants_write = true;
            result = count == -RT_WOULD_BLOCK ? MAC_WOULD_BLOCK : MAC_ABORTED;
            break;
        }
        done += (size_t)count;
    }
    *length = done;
    return result;
}
static int64_t mac_status(const tls_connection *own, int32_t error) {
    switch (error) {
    case MAC_WOULD_BLOCK: return -RT_WOULD_BLOCK;
    case MAC_ABORTED: return own->status < 0 ? own->status : -RT_RESET;
    // The connection ended without a farewell, so data may be missing.
    case MAC_CLOSED:
    case -9816: return -RT_RESET;
    // Broken, unknown, expired, or future certificates, and other names.
    case -9807:
    case -9808:
    case -9812:
    case -9813:
    case -9814:
    case -9815:
    case -9843: return -RT_UNTRUSTED;
    default: return -RT_INVALID_DATA;
    }
}

// Take the next value of an encoded structure, and return its kind.
static int der_next(tls_bytes *from, tls_bytes *item) {
    if (from->length < 2) return -1;
    int kind = from->bytes[0];
    uintptr_t size = from->bytes[1], start = 2;
    if (size >= 128) {
        uintptr_t count = size - 128;
        if (count == 0 || count > 4 || from->length < 2 + count) return -1;
        for (size = 0; start < 2 + count; start++) size = size << 8 | from->bytes[start];
    }
    if (size > from->length - start) return -1;
    *item = (tls_bytes){from->bytes + start, size};
    from->bytes += start + size;
    from->length -= start + size;
    return kind;
}
static mac_object mac_key(const uint8_t *key, uintptr_t length) {
    static const uint8_t curve[] = {0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01};
    static const uint8_t rsa[] = {0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x01};
    tls_bytes whole = {key, length}, all = whole, body, item, kind;
    if (der_next(&all, &body) != 0x30 || der_next(&body, &item) != 2 || item.length != 1) return NULL;
    bool is_curve = item.bytes[0] == 1;
    int next = der_next(&body, &item);
    if (next == 0x30) {
        // The common wrapper around both kinds of keys.
        if (der_next(&item, &kind) != 6 || der_next(&body, &whole) != 4) return NULL;
        is_curve = kind.length == sizeof curve && !memcmp(kind.bytes, curve, sizeof curve);
        if (!is_curve && (kind.length != sizeof rsa || memcmp(kind.bytes, rsa, sizeof rsa))) return NULL;
        all = whole;
        if (is_curve && (der_next(&all, &body) != 0x30 || der_next(&body, &item) != 2 || der_next(&body, &item) != 4)) return NULL;
    }
    // Keys of curves consist of the public point and the secret number.
    uint8_t point[1 + 3 * 66];
    if (is_curve) {
        tls_bytes secret = item, outer = {0};
        while ((next = der_next(&body, &outer)) == 0xa0) {}
        if (next != 0xa1 || der_next(&outer, &item) != 3 || item.length < 2) return NULL;
        uintptr_t size = (item.length - 2) / 2;
        if (size == 0 || size > 66 || secret.length > size) return NULL;
        memset(point, 0, sizeof point);
        memcpy(point, item.bytes + 1, 1 + 2 * size);
        memcpy(point + 1 + 2 * size + (size - secret.length), secret.bytes, secret.length);
        whole = (tls_bytes){point, 1 + 3 * size};
    }
    mac_object data = base.CFDataCreate(NULL, whole.bytes, (long)whole.length);
    memset(point, 0, sizeof point);
    mac_object names[] = {*mac.kSecAttrKeyType, *mac.kSecAttrKeyClass};
    mac_object values[] = {is_curve ? *mac.kSecAttrKeyTypeECSECPrimeRandom : *mac.kSecAttrKeyTypeRSA, *mac.kSecAttrKeyClassPrivate};
    mac_object about = base.CFDictionaryCreate(NULL, names, values, 2, base.kCFTypeDictionaryKeyCallBacks, base.kCFTypeDictionaryValueCallBacks);
    mac_object error = NULL, result = data && about ? mac.SecKeyCreateWithData(data, about, &error) : NULL;
    mac_release(error);
    mac_release(about);
    mac_release(data);
    return result;
}
static mac_object mac_protocols(const uint8_t *protocols, uintptr_t length) {
    if (!length) return NULL;
    mac_object list = base.CFArrayCreateMutable(NULL, 0, base.kCFTypeArrayCallBacks);
    for (uintptr_t at = 0; list && at < length && protocols[at] < length - at; at += 1 + (uintptr_t)protocols[at]) {
        mac_object name = base.CFStringCreateWithBytes(NULL, protocols + at + 1, protocols[at], MAC_UTF8, 0);
        if (!name) continue;
        base.CFArrayAppendValue(list, name);
        base.CFRelease(name);
    }
    return list;
}

void doom_rt_tls_server_free(void *server) {
    tls_server *own = server;
    mac_release(own->certificates);
    free(own);
}
int64_t doom_rt_tls_server(const uint8_t *chain, uintptr_t chain_length, const uint8_t *key, uintptr_t key_length,
    const uint8_t *protocols, uintptr_t protocols_length, void **out) {
    (void)protocols;
    (void)protocols_length;
    pthread_once(&tls_once, tls_prepare);
    if (!tls_ready) return -RT_UNSUPPORTED;
    tls_server *own = calloc(1, sizeof *own);
    if (!own) return -RT_OTHER;
    own->certificates = base.CFArrayCreateMutable(NULL, 0, base.kCFTypeArrayCallBacks);
    mac_object secret = mac_key(key, key_length);
    tls_bytes list = {chain, chain_length}, item;
    bool valid = own->certificates && secret;
    while (valid && tls_next(&list, &item)) {
        mac_object data = base.CFDataCreate(NULL, item.bytes, (long)item.length);
        mac_object certificate = data ? mac.SecCertificateCreateWithData(NULL, data) : NULL;
        if (certificate && !base.CFArrayGetCount(own->certificates)) {
            mac_object identity = mac.SecIdentityCreate(NULL, certificate, secret);
            base.CFRelease(certificate);
            certificate = identity;
        }
        if (certificate) base.CFArrayAppendValue(own->certificates, certificate);
        valid = certificate != NULL;
        mac_release(certificate);
        mac_release(data);
    }
    mac_release(secret);
    valid = valid && !list.length && base.CFArrayGetCount(own->certificates);
    if (valid) *out = own; else doom_rt_tls_server_free(own);
    return valid ? 0 : -RT_INVALID_DATA;
}

int64_t doom_rt_tls_start(void *server, int64_t socket_id, const uint8_t *path, uintptr_t length, const uint8_t *protocols,
    uintptr_t protocols_length, const uint8_t *wanted, uintptr_t wanted_length, void **out) {
    pthread_once(&tls_once, tls_prepare);
    if (!tls_ready) return -RT_UNSUPPORTED;
    if (!server && (!length || memchr(path, 0, length))) return -RT_INVALID;
    tls_connection *own = calloc(1, sizeof *own);
    if (!own) return -RT_OTHER;
    own->socket = socket_id;
    // The client or server side of a stream.
    own->session = mac.SSLCreateContext(NULL, server ? 0 : 1, 0);
    if (!own->session) {
        doom_rt_tls_close(own);
        return -RT_OTHER;
    }
    // At least TLS 1.2, which is also the newest version of this library.
    int32_t error = mac.SSLSetIOFuncs(own->session, (void *)mac_receive, (void *)mac_send);
    if (!error) error = mac.SSLSetConnection(own->session, own);
    if (!error) error = mac.SSLSetProtocolVersionMin(own->session, 8);
    if (server) {
        const tls_server *shared = server;
        if (!error) error = mac.SSLSetCertificate(own->session, shared->certificates);
    } else {
        if (!error) error = mac.SSLSetPeerDomainName(own->session, (const char *)path, length);
        mac_object list = mac_protocols(protocols, protocols_length);
        if (!error && list) error = mac.SSLSetALPNProtocols(own->session, list);
        mac_release(list);
        if (wanted_length) {
            own->wanted = base.CFDataCreate(NULL, wanted, (long)wanted_length);
            if (!error) error = own->wanted ? mac.SSLSetSessionOption(own->session, 0, 1) : -1;
        }
    }
    if (error) {
        doom_rt_tls_close(own);
        return -RT_INVALID;
    }
    *out = own;
    return 0;
}
// Whether the other side has exactly the wanted certificate.
static bool mac_matches(const tls_connection *own) {
    mac_object trust = NULL, chain = NULL, data = NULL;
    if (own->wanted && !mac.SSLCopyPeerTrust(own->session, &trust) && trust) chain = mac.SecTrustCopyCertificateChain(trust);
    if (chain && base.CFArrayGetCount(chain)) data = mac.SecCertificateCopyData(base.CFArrayGetValueAtIndex(chain, 0));
    long size = data ? base.CFDataGetLength(data) : -1;
    bool same = data && size == base.CFDataGetLength(own->wanted)
        && !memcmp(base.CFDataGetBytePtr(data), base.CFDataGetBytePtr(own->wanted), (size_t)size);
    mac_release(data);
    mac_release(chain);
    mac_release(trust);
    return same;
}
int64_t doom_rt_tls_handshake(void *connection) {
    tls_connection *own = connection;
    // The library would continue after the wrong certificate.
    if (own->is_rejected) return -RT_UNTRUSTED;
    int32_t error = mac.SSLHandshake(own->session);
    if (error == MAC_CHECK_PEER) {
        own->is_rejected = !mac_matches(own);
        if (own->is_rejected) return -RT_UNTRUSTED;
        error = mac.SSLHandshake(own->session);
    }
    own->is_open = !error;
    return error ? mac_status(own, error) : 0;
}
bool doom_rt_tls_wants_write(const void *connection) { return ((const tls_connection *)connection)->wants_write; }
int64_t doom_rt_tls_protocol(void *connection, uint8_t *to) {
    tls_connection *own = connection;
    mac_object list = NULL;
    if (mac.SSLCopyALPNProtocols(own->session, &list) || !list) return 0;
    char name[256] = "";
    if (base.CFArrayGetCount(list) == 1) base.CFStringGetCString(base.CFArrayGetValueAtIndex(list, 0), name, sizeof name, MAC_UTF8);
    base.CFRelease(list);
    size_t size = strlen(name);
    memcpy(to, name, size);
    return (int64_t)size;
}
int64_t doom_rt_tls_read(void *connection, uint8_t *to, uintptr_t count) {
    tls_connection *own = connection;
    size_t done = 0;
    int32_t error = mac.SSLRead(own->session, to, count, &done);
    if (done > 0) return (int64_t)done;
    return error == 0 || error == MAC_CLOSED ? 0 : mac_status(own, error);
}
int64_t doom_rt_tls_write(void *connection, const uint8_t *from, uintptr_t count) {
    tls_connection *own = connection;
    size_t done = 0;
    // The library takes the whole text, and only sending it has to wait.
    if (count > 65536) count = 65536;
    int32_t error = own->pending ? mac.SSLWrite(own->session, NULL, 0, &done) : mac.SSLWrite(own->session, from, count, &done);
    if (error == MAC_WOULD_BLOCK && !own->pending) own->pending = count;
    if (error) return mac_status(own, error);
    if (own->pending) done = own->pending;
    own->pending = 0;
    return (int64_t)done;
}
void doom_rt_tls_close(void *connection) {
    tls_connection *own = connection;
    if (own->is_open) mac.SSLClose(own->session);
    mac_release(own->session);
    mac_release(own->wanted);
    free(own);
}
#else
#define SSL_FUNCTIONS(X) \
    X(const void *, TLS_client_method, (void)) \
    X(const void *, TLS_server_method, (void)) \
    X(void *, SSL_CTX_new, (const void *)) \
    X(void, SSL_CTX_free, (void *)) \
    X(long, SSL_CTX_ctrl, (void *, int, long, void *)) \
    X(int, SSL_CTX_set_default_verify_paths, (void *)) \
    X(int, SSL_CTX_use_certificate, (void *, void *)) \
    X(int, SSL_CTX_use_PrivateKey, (void *, void *)) \
    X(int, SSL_CTX_check_private_key, (const void *)) \
    X(void, SSL_CTX_set_alpn_select_cb, (void *, int (*)(void *, const uint8_t **, uint8_t *, const uint8_t *, unsigned, void *), void *)) \
    X(void *, SSL_new, (void *)) \
    X(void, SSL_free, (void *)) \
    X(int, SSL_set_fd, (void *, int)) \
    X(long, SSL_ctrl, (void *, int, long, void *)) \
    X(void, SSL_set_verify, (void *, int, void *)) \
    X(int, SSL_set1_host, (void *, const char *)) \
    X(int, SSL_set_alpn_protos, (void *, const uint8_t *, unsigned)) \
    X(void, SSL_get0_alpn_selected, (const void *, const uint8_t **, unsigned *)) \
    X(void *, SSL_get0_param, (void *)) \
    X(void, SSL_set_connect_state, (void *)) \
    X(void, SSL_set_accept_state, (void *)) \
    X(int, SSL_do_handshake, (void *)) \
    X(int, SSL_read, (void *, void *, int)) \
    X(int, SSL_write, (void *, const void *, int)) \
    X(int, SSL_get_error, (const void *, int)) \
    X(long, SSL_get_verify_result, (const void *)) \
    X(void *, SSL_get_peer_cert_chain, (const void *)) \
    X(int, SSL_shutdown, (void *))
#define CRYPTO_FUNCTIONS(X) \
    X(int, X509_VERIFY_PARAM_set1_ip_asc, (void *, const char *)) \
    X(void, ERR_clear_error, (void)) \
    X(void *, d2i_X509, (void **, const uint8_t **, long)) \
    X(int, i2d_X509, (const void *, uint8_t **)) \
    X(void, X509_free, (void *)) \
    X(void *, OPENSSL_sk_value, (const void *, int)) \
    X(void *, d2i_AutoPrivateKey, (void **, const uint8_t **, long)) \
    X(void, EVP_PKEY_free, (void *))
static struct { SSL_FUNCTIONS(TLS_POINTER) } ssl;
static struct { CRYPTO_FUNCTIONS(TLS_POINTER) } crypto;
static void *ssl_client;

typedef struct {
    void *context;
    uintptr_t protocols_length;
    uint8_t protocols[];
} tls_server;

typedef struct {
    void *session;
    uint8_t *wanted;
    uintptr_t wanted_length;
    bool is_open, wants_write;
} tls_connection;

static void *ssl_context(const void *method) {
    void *context = ssl.SSL_CTX_new(method);
    // At least TLS 1.2. Writes may be partial and continue from another
    // place, and idle connections need no buffers.
    if (!context) return NULL;
    ssl.SSL_CTX_ctrl(context, 123, 0x0303, NULL);
    ssl.SSL_CTX_ctrl(context, 33, 1 | 2 | 16, NULL);
    return context;
}
static void tls_prepare(void) {
    static const char *const libraries[] = {"libssl.so.3", "libssl.so.4", "libssl.so.1.1", "libssl.so", NULL};
    static const char *const names[] = {SSL_FUNCTIONS(TLS_NAME)};
    static const char *const bases[] = {"libcrypto.so.3", "libcrypto.so.4", "libcrypto.so.1.1", "libcrypto.so", NULL};
    static const char *const others[] = {CRYPTO_FUNCTIONS(TLS_NAME)};
    if (!tls_load(libraries, names, (void **)&ssl, TLS_COUNT(ssl)) || !tls_load(bases, others, (void **)&crypto, TLS_COUNT(crypto))) return;
    ssl_client = ssl_context(ssl.TLS_client_method());
    // The certificates of the system.
    tls_ready = ssl_client && ssl.SSL_CTX_set_default_verify_paths(ssl_client) == 1;
}
static int64_t ssl_status(tls_connection *own, int result) {
    int saved = errno;
    int error = ssl.SSL_get_error(own->session, result);
    own->wants_write = error == 3;
    // After these, a farewell is not allowed.
    if (error == 1 || error == 5) own->is_open = false;
    switch (error) {
    case 2:
    case 3: return -RT_WOULD_BLOCK;
    case 5: return saved ? status_of(saved) : -RT_RESET;
    case 6: return 0;
    default: return ssl.SSL_get_verify_result(own->session) && !own->wanted_length ? -RT_UNTRUSTED : -RT_INVALID_DATA;
    }
}

// The first protocol of the server that the client offers.
static int ssl_choose(void *session, const uint8_t **out, uint8_t *size, const uint8_t *offer, unsigned length, void *data) {
    (void)session;
    const tls_server *own = data;
    for (uintptr_t i = 0; i < own->protocols_length; i += 1 + (uintptr_t)own->protocols[i]) {
        for (unsigned at = 0; at < length; at += 1u + offer[at]) {
            if (offer[at] != own->protocols[i] || offer[at] >= length - at || memcmp(offer + at + 1, own->protocols + i + 1, offer[at])) continue;
            *out = offer + at + 1;
            *size = offer[at];
            return 0;
        }
    }
    // Continue without a protocol.
    return 3;
}
void doom_rt_tls_server_free(void *server) {
    tls_server *own = server;
    if (own->context) ssl.SSL_CTX_free(own->context);
    free(own);
}
int64_t doom_rt_tls_server(const uint8_t *chain, uintptr_t chain_length, const uint8_t *key, uintptr_t key_length,
    const uint8_t *protocols, uintptr_t protocols_length, void **out) {
    pthread_once(&tls_once, tls_prepare);
    if (!tls_ready) return -RT_UNSUPPORTED;
    tls_server *own = calloc(1, sizeof *own + protocols_length);
    if (!own) return -RT_OTHER;
    if (protocols_length) memcpy(own->protocols, protocols, protocols_length);
    own->protocols_length = protocols_length;
    own->context = ssl_context(ssl.TLS_server_method());
    bool valid = own->context != NULL;
    tls_bytes list = {chain, chain_length}, item;
    for (bool is_first = true; valid && tls_next(&list, &item); is_first = false) {
        const uint8_t *at = item.bytes;
        void *certificate = crypto.d2i_X509(NULL, &at, (long)item.length);
        valid = certificate && (is_first ? ssl.SSL_CTX_use_certificate(own->context, certificate)
            // Add a copy to the chain.
            : (int)ssl.SSL_CTX_ctrl(own->context, 89, 1, certificate)) == 1;
        if (certificate) crypto.X509_free(certificate);
    }
    const uint8_t *at = key;
    void *secret = valid && !list.length ? crypto.d2i_AutoPrivateKey(NULL, &at, (long)key_length) : NULL;
    valid = secret && ssl.SSL_CTX_use_PrivateKey(own->context, secret) == 1 && ssl.SSL_CTX_check_private_key(own->context) == 1;
    if (secret) crypto.EVP_PKEY_free(secret);
    crypto.ERR_clear_error();
    if (valid && protocols_length) ssl.SSL_CTX_set_alpn_select_cb(own->context, ssl_choose, own);
    if (valid) *out = own; else doom_rt_tls_server_free(own);
    return valid ? 0 : -RT_INVALID_DATA;
}

int64_t doom_rt_tls_start(void *server, int64_t socket_id, const uint8_t *path, uintptr_t length, const uint8_t *protocols,
    uintptr_t protocols_length, const uint8_t *wanted, uintptr_t wanted_length, void **out) {
    char name[256] = "";
    if (!server) {
        if (length == 0 || length >= sizeof name || memchr(path, 0, length)) return -RT_INVALID;
        memcpy(name, path, length);
    }
    pthread_once(&tls_once, tls_prepare);
    if (!tls_ready) return -RT_UNSUPPORTED;
    tls_connection *own = calloc(1, sizeof *own);
    if (!own) return -RT_OTHER;
    crypto.ERR_clear_error();
    own->session = ssl.SSL_new(server ? ((tls_server *)server)->context : ssl_client);
    bool valid = own->session && ssl.SSL_set_fd(own->session, (int)socket_id) == 1;
    if (valid && server) ssl.SSL_set_accept_state(own->session);
    if (valid && !server) {
        ssl.SSL_set_connect_state(own->session);
        ssl.SSL_set_verify(own->session, wanted_length ? 0 : 1, NULL);
        struct in6_addr address;
        bool is_address = inet_pton(AF_INET, name, &address) == 1 || inet_pton(AF_INET6, name, &address) == 1;
        valid = is_address ? crypto.X509_VERIFY_PARAM_set1_ip_asc(ssl.SSL_get0_param(own->session), name) == 1
            : ssl.SSL_set1_host(own->session, name) == 1 && ssl.SSL_ctrl(own->session, 55, 0, name) == 1;
        if (valid && protocols_length) valid = ssl.SSL_set_alpn_protos(own->session, protocols, (unsigned)protocols_length) == 0;
        if (valid && wanted_length) {
            own->wanted = malloc(wanted_length);
            own->wanted_length = wanted_length;
            valid = own->wanted != NULL;
            if (valid) memcpy(own->wanted, wanted, wanted_length);
        }
    }
    if (valid) *out = own; else doom_rt_tls_close(own);
    return valid ? 0 : -RT_INVALID;
}
// Whether the other side has exactly the wanted certificate.
static bool ssl_matches(const tls_connection *own) {
    void *chain = ssl.SSL_get_peer_cert_chain(own->session);
    void *certificate = chain ? crypto.OPENSSL_sk_value(chain, 0) : NULL;
    int size = certificate ? crypto.i2d_X509(certificate, NULL) : -1;
    if (size < 0 || (uintptr_t)size != own->wanted_length) return false;
    uint8_t *bytes = malloc((size_t)size), *end = bytes;
    bool same = bytes && crypto.i2d_X509(certificate, &end) == size && !memcmp(bytes, own->wanted, (size_t)size);
    free(bytes);
    return same;
}
int64_t doom_rt_tls_handshake(void *connection) {
    tls_connection *own = connection;
    crypto.ERR_clear_error();
    int result = ssl.SSL_do_handshake(own->session);
    if (result != 1) {
        int64_t status = ssl_status(own, result);
        return status ? status : -RT_RESET;
    }
    if (own->wanted_length && !ssl_matches(own)) return -RT_UNTRUSTED;
    own->is_open = true;
    return 0;
}
bool doom_rt_tls_wants_write(const void *connection) { return ((const tls_connection *)connection)->wants_write; }
int64_t doom_rt_tls_protocol(void *connection, uint8_t *to) {
    const uint8_t *name = NULL;
    unsigned size = 0;
    ssl.SSL_get0_alpn_selected(((tls_connection *)connection)->session, &name, &size);
    if (size > 255) return 0;
    if (size) memcpy(to, name, size);
    return size;
}
int64_t doom_rt_tls_read(void *connection, uint8_t *to, uintptr_t count) {
    tls_connection *own = connection;
    crypto.ERR_clear_error();
    int done = ssl.SSL_read(own->session, to, count > 0x40000000 ? 0x40000000 : (int)count);
    return done > 0 ? done : ssl_status(own, done);
}
int64_t doom_rt_tls_write(void *connection, const uint8_t *from, uintptr_t count) {
    tls_connection *own = connection;
    crypto.ERR_clear_error();
    int done = ssl.SSL_write(own->session, from, count > 0x40000000 ? 0x40000000 : (int)count);
    if (done > 0) return done;
    int64_t status = ssl_status(own, done);
    return status ? status : -RT_RESET;
}
void doom_rt_tls_close(void *connection) {
    tls_connection *own = connection;
    crypto.ERR_clear_error();
    if (own->is_open) ssl.SSL_shutdown(own->session);
    if (own->session) ssl.SSL_free(own->session);
    free(own->wanted);
    free(own);
}
#endif
#endif

// Kernels
//
// Threads start with the work, and OpenCL does the rest on a graphics card
// if that is faster. Programs also work without OpenCL.
// `DOOM_GPU` changes the choice: `off` only uses threads, `require` only uses
// a graphics card and stops the program if it cannot do the work, and `any` also accepts
// other devices of OpenCL.

typedef struct {
    doom_kernel_range range;
    void *env;
    uintptr_t next;
    uintptr_t count;
    uintptr_t step;
    int64_t end;
} kernel_work;

static void kernel_steps(void *state) {
    kernel_work *work = state;
    while (work->end == 0 || doom_rt_time(true) < work->end) {
        uintptr_t from = __atomic_fetch_add(&work->next, work->step, __ATOMIC_RELAXED);
        if (from >= work->count) return;
        uintptr_t left = work->count - from;
        work->range(work->env, from, from + (left < work->step ? left : work->step));
    }
}

// Do the first part of the work alone. Short work finishes before threads
// would start. Returns how much is done and sets the size of steps.
static uintptr_t kernel_alone(uintptr_t count, doom_kernel_range range, void *env, uintptr_t *step) {
    int64_t start = doom_rt_time(true), time = 0;
    uintptr_t done = 0;
    for (uintptr_t part = 1; done < count && time < 50000; part *= 2) {
        uintptr_t left = count - done;
        uintptr_t end = done + (left < part ? left : part);
        range(env, done, end);
        done = end;
        time = doom_rt_time(true) - start;
    }
    *step = time > 0 ? (uintptr_t)((double)done / (double)time * 50000) : done;
    return done;
}

// Continue with threads until the work is done or the time is over, unless
// that is zero. Returns how much is done.
static uintptr_t kernel_threads(uintptr_t done, uintptr_t count, uintptr_t step, int64_t end, doom_kernel_range range, void *env) {
    enum { MOST = 256 };
    void *threads[MOST];
    int64_t wanted = doom_rt_cpu_count() - 1;
    if (wanted > MOST) wanted = MOST;
    if ((uintptr_t)wanted > count - done) wanted = (int64_t)(count - done);
    uintptr_t most = (count - done) / ((uintptr_t)(wanted + 1) * 8);
    if (step > most) step = most;
    kernel_work work = {range, env, done, count, step ? step : 1, end};
    int64_t started = 0;
    while (started < wanted && doom_rt_thread_start(kernel_steps, &work, &threads[started]) == 0) started++;
    kernel_steps(&work);
    while (started > 0) doom_rt_thread_join(threads[--started]);
    return work.next < count ? work.next : count;
}

#if defined(__wasi__)
void doom_rt_dispatch(doom_kernel *kernel, uintptr_t count, const doom_kernel_argument *arguments, uint32_t length,
                      doom_kernel_range range, void *env, const char *place) {
    (void)kernel, (void)arguments, (void)length, (void)place;
    range(env, 0, count);
}
int64_t doom_rt_graphics_card(uint8_t *out, uintptr_t size) {
    (void)out, (void)size;
    return 0;
}
#else
#if defined(_WIN32)
#define CL_CALL __stdcall
#else
#define CL_CALL
#endif

#define CL_FUNCTIONS(X) \
    X(int32_t, clGetPlatformIDs, (uint32_t, void **, uint32_t *)) \
    X(int32_t, clGetDeviceIDs, (void *, uint64_t, uint32_t, void **, uint32_t *)) \
    X(int32_t, clGetDeviceInfo, (void *, uint32_t, size_t, void *, size_t *)) \
    X(void *, clCreateContext, (const intptr_t *, uint32_t, void *const *, void *, void *, int32_t *)) \
    X(void *, clCreateCommandQueue, (void *, void *, uint64_t, int32_t *)) \
    X(void *, clCreateProgramWithSource, (void *, uint32_t, const char **, const size_t *, int32_t *)) \
    X(int32_t, clBuildProgram, (void *, uint32_t, void *const *, const char *, void *, void *)) \
    X(int32_t, clGetProgramBuildInfo, (void *, void *, uint32_t, size_t, void *, size_t *)) \
    X(void *, clCreateKernel, (void *, const char *, int32_t *)) \
    X(int32_t, clSetKernelArg, (void *, uint32_t, size_t, const void *)) \
    X(void *, clCreateBuffer, (void *, uint64_t, size_t, void *, int32_t *)) \
    X(int32_t, clEnqueueNDRangeKernel, \
      (void *, void *, uint32_t, const size_t *, const size_t *, const size_t *, uint32_t, const void *, void **)) \
    X(void *, clEnqueueMapBuffer, \
      (void *, void *, uint32_t, uint64_t, size_t, size_t, uint32_t, const void *, void **, int32_t *)) \
    X(int32_t, clEnqueueUnmapMemObject, (void *, void *, void *, uint32_t, const void *, void **)) \
    X(int32_t, clFinish, (void *)) \
    X(int32_t, clReleaseMemObject, (void *)) \
    X(int32_t, clReleaseKernel, (void *)) \
    X(int32_t, clReleaseProgram, (void *))
#define CL_POINTER(result, name, parameters) result(CL_CALL *name) parameters;
#define CL_NAME(result, name, parameters) #name,

static struct { CL_FUNCTIONS(CL_POINTER) } cl;
static const char *const cl_names[] = {CL_FUNCTIONS(CL_NAME)};

typedef enum { CL_USUAL, CL_OFF, CL_REQUIRE, CL_ANY } cl_choice;

static struct {
    cl_choice choice;
    void *context;
    void *device;
    void *queue;
    bool has_double;
    bool rounds;
    char name[256];
    char problem[2048];
} cl_state;

static bool cl_functions(void) {
    void **functions = (void **)(void *)&cl;
    size_t count = sizeof cl_names / sizeof *cl_names, found = 0;
#if defined(_WIN32)
    HMODULE library = LoadLibraryExA("OpenCL.dll", NULL, LOAD_LIBRARY_SEARCH_SYSTEM32);
    if (!library) return false;
    while (found < count && (functions[found] = (void *)GetProcAddress(library, cl_names[found]))) found++;
    return found == count;
#else
#if defined(__APPLE__)
    const char *const paths[] = {"/System/Library/Frameworks/OpenCL.framework/OpenCL", NULL};
#else
    const char *const paths[] = {"libOpenCL.so.1", "libOpenCL.so", NULL};
#endif
    (void)found;
    return tls_load(paths, cl_names, functions, count);
#endif
}

// Find the first device that fits.
static bool cl_find(void) {
    void *platforms[16];
    uint32_t count = 0;
    if (cl.clGetPlatformIDs(16, platforms, &count) != 0) return false;
    uint64_t wanted = cl_state.choice == CL_ANY ? 0xFFFFFFFF : 1 << 2;
    for (uint32_t i = 0; i < count && i < 16; i++) {
        void *devices[16];
        uint32_t found = 0;
        if (cl.clGetDeviceIDs(platforms[i], wanted, 16, devices, &found) != 0) continue;
        for (uint32_t n = 0; n < found && n < 16; n++) {
            uint32_t available = 0, little = 0;
            uint64_t doubles = 0, singles = 0;
            cl.clGetDeviceInfo(devices[n], 0x1027, sizeof available, &available, NULL);
            cl.clGetDeviceInfo(devices[n], 0x1026, sizeof little, &little, NULL);
            if (!available || !little) continue;
            int32_t status = 0;
            void *context = cl.clCreateContext(NULL, 1, &devices[n], NULL, NULL, &status);
            if (!context) continue;
            void *queue = cl.clCreateCommandQueue(context, devices[n], 0, &status);
            if (!queue) continue;
            if (cl.clGetDeviceInfo(devices[n], 0x1032, sizeof doubles, &doubles, NULL) != 0) doubles = 0;
            if (cl.clGetDeviceInfo(devices[n], 0x101B, sizeof singles, &singles, NULL) != 0) singles = 0;
            cl.clGetDeviceInfo(devices[n], 0x102B, sizeof cl_state.name - 1, cl_state.name, NULL);
            cl_state.has_double = doubles != 0;
            cl_state.rounds = (singles & 1 << 7) != 0;
            cl_state.device = devices[n];
            cl_state.context = context;
            cl_state.queue = queue;
            return true;
        }
    }
    return false;
}

static void cl_choose(void) {
    const char *choice = getenv("DOOM_GPU");
    if (choice && !strcmp(choice, "off")) cl_state.choice = CL_OFF;
    if (choice && !strcmp(choice, "require")) cl_state.choice = CL_REQUIRE;
    if (choice && !strcmp(choice, "any")) cl_state.choice = CL_ANY;
}

static void cl_start(void) {
    if (!cl_functions()) {
        snprintf(cl_state.problem, sizeof cl_state.problem, "OpenCL is not installed");
    } else if (!cl_find()) {
        snprintf(cl_state.problem, sizeof cl_state.problem, "OpenCL has no graphics card");
    }
}

#if defined(_WIN32)
static INIT_ONCE cl_once = INIT_ONCE_STATIC_INIT, cl_chosen = INIT_ONCE_STATIC_INIT;
static SRWLOCK cl_lock = SRWLOCK_INIT;
static BOOL CALLBACK cl_start_once(INIT_ONCE *once, void *parameter, void **context) {
    (void)once, (void)context;
    if (parameter) cl_start(); else cl_choose();
    return TRUE;
}
static cl_choice cl_chosen_device(void) {
    InitOnceExecuteOnce(&cl_chosen, cl_start_once, NULL, NULL);
    return cl_state.choice;
}
static void cl_ready(void) {
    if (cl_chosen_device() != CL_OFF) InitOnceExecuteOnce(&cl_once, cl_start_once, &cl_state, NULL);
}
static void cl_acquire(void) { AcquireSRWLockExclusive(&cl_lock); }
static void cl_release(void) { ReleaseSRWLockExclusive(&cl_lock); }
#else
static pthread_once_t cl_once = PTHREAD_ONCE_INIT, cl_chosen = PTHREAD_ONCE_INIT;
static pthread_mutex_t cl_lock = PTHREAD_MUTEX_INITIALIZER;
static cl_choice cl_chosen_device(void) {
    pthread_once(&cl_chosen, cl_choose);
    return cl_state.choice;
}
static void cl_ready(void) {
    if (cl_chosen_device() != CL_OFF) pthread_once(&cl_once, cl_start);
}
static void cl_acquire(void) { pthread_mutex_lock(&cl_lock); }
static void cl_release(void) { pthread_mutex_unlock(&cl_lock); }
#endif

// The name of the graphics card that runs kernels, or nothing.
int64_t doom_rt_graphics_card(uint8_t *out, uintptr_t size) {
    cl_ready();
    size_t length = cl_state.queue ? strlen(cl_state.name) : 0;
    if (length > size) length = size;
    memcpy(out, cl_state.name, length);
    return (int64_t)length;
}

static bool cl_problem(const char *what, int32_t status) {
    cl_acquire();
    snprintf(cl_state.problem, sizeof cl_state.problem, "%s failed with status %d", what, (int)status);
    cl_release();
    return false;
}

// Build the program of a kernel once. Returns nothing when that fails.
static void *cl_program(doom_kernel *kernel) {
    cl_acquire();
    if (!kernel->built) {
        int32_t status = 0;
        void *program = cl.clCreateProgramWithSource(cl_state.context, 1, &kernel->source, NULL, &status);
        const char *options = cl_state.rounds ? "-cl-std=CL1.2 -w -cl-fp32-correctly-rounded-divide-sqrt" : "-cl-std=CL1.2 -w";
        if (program) status = cl.clBuildProgram(program, 1, &cl_state.device, options, NULL, NULL);
        if (program && status != 0) {
            size_t length = 0;
            cl.clGetProgramBuildInfo(program, cl_state.device, 0x1183, 0, NULL, &length);
            char *log = calloc(1, length + 1);
            if (log) cl.clGetProgramBuildInfo(program, cl_state.device, 0x1183, length, log, NULL);
            snprintf(cl_state.problem, sizeof cl_state.problem, "the kernel does not build (%d): %s", (int)status, log ? log : "");
            free(log);
            cl.clReleaseProgram(program);
            program = NULL;
        }
        __atomic_store_n(&kernel->program, program, __ATOMIC_RELAXED);
        __atomic_store_n(&kernel->built, true, __ATOMIC_RELEASE);
    }
    void *program = kernel->program;
    cl_release();
    return program;
}

// Returns false when nothing was started.
static bool cl_run(doom_kernel *kernel, uintptr_t from, uintptr_t count, const doom_kernel_argument *arguments, uint32_t length, const char *place) {
    if (!cl_state.queue) return false;
    if (kernel->uses_double && !cl_state.has_double) {
        cl_acquire();
        snprintf(cl_state.problem, sizeof cl_state.problem, "%s cannot compute with 'f64'", cl_state.name);
        cl_release();
        return false;
    }
    for (uint32_t i = 0; i < length; i++) {
        if (arguments[i].count > UINT32_MAX) return cl_problem("passing more than 2^32 elements", 0);
    }
    void *program = cl_program(kernel);
    if (!program) return false;
    int32_t status = 0, failure = 0;
    void *run = cl.clCreateKernel(program, "doom_kernel", &status);
    if (!run) return cl_problem("clCreateKernel", status);
    void **buffers = calloc(length + 1, sizeof *buffers);
    uint32_t at = 0;
    if (!buffers) status = -6;
    for (uint32_t i = 0; i < length && status == 0; i++) {
        const doom_kernel_argument *own = &arguments[i];
        if (own->kind == 0) {
            status = cl.clSetKernelArg(run, at++, own->bytes, own->pointer);
            continue;
        }
        // The card works in the memory of the program if it can.
        if (own->bytes > 0) {
            buffers[i] = cl.clCreateBuffer(cl_state.context, (own->kind == 1 ? 1 << 2 : 1 << 0) | 1 << 3, own->bytes, own->pointer, &status);
        }
        uint64_t size = own->count;
        if (status == 0) status = cl.clSetKernelArg(run, at++, sizeof(void *), &buffers[i]);
        if (status == 0) status = cl.clSetKernelArg(run, at++, sizeof size, &size);
    }
    if (status == 0) buffers[length] = cl.clCreateBuffer(cl_state.context, 1 << 0 | 1 << 5, sizeof failure, &failure, &status);
    if (status == 0) status = cl.clSetKernelArg(run, at, sizeof(void *), &buffers[length]);
    size_t first = from, total = count - from;
    int64_t start = doom_rt_time(true);
    if (status == 0) status = cl.clEnqueueNDRangeKernel(cl_state.queue, run, 1, &first, &total, NULL, 0, NULL, NULL);
    bool started = buffers && status == 0;
    if (started) {
        status = cl.clFinish(cl_state.queue);
        // Mapping a buffer brings its content back.
        for (uint32_t i = 0; i <= length && status == 0; i++) {
            if (!buffers[i] || (i < length && arguments[i].kind != 2)) continue;
            size_t bytes = i < length ? arguments[i].bytes : sizeof failure;
            void *view = cl.clEnqueueMapBuffer(cl_state.queue, buffers[i], 1, 1, 0, bytes, 0, NULL, NULL, &status);
            if (status != 0) break;
            if (i == length) memcpy(&failure, view, sizeof failure);
            status = cl.clEnqueueUnmapMemObject(cl_state.queue, buffers[i], view, 0, NULL, NULL);
        }
        int32_t last = cl.clFinish(cl_state.queue);
        if (status == 0) status = last;
    }
    uint64_t time = (uint64_t)(doom_rt_time(true) - start);
    __atomic_store_n(&kernel->rate, (uint64_t)((double)time * 1000 / (double)total) + 1, __ATOMIC_RELAXED);
    for (uint32_t i = 0; buffers && i <= length; i++) if (buffers[i]) cl.clReleaseMemObject(buffers[i]);
    free(buffers);
    cl.clReleaseKernel(run);
    if (!started) return cl_problem("starting the kernel", status);
    if (status != 0) doom_rt_trap("the graphics card stopped before the kernel finished", place);
    if (failure != 0) doom_rt_trap(kernel->failures[failure].message, kernel->failures[failure].place);
    return true;
}

void doom_rt_dispatch(doom_kernel *kernel, uintptr_t count, const doom_kernel_argument *arguments, uint32_t length,
                      doom_kernel_range range, void *env, const char *place) {
    if (count == 0) return;
    cl_choice choice = cl_chosen_device();
    if (choice == CL_REQUIRE || choice == CL_ANY) {
        cl_ready();
        if (cl_run(kernel, 0, count, arguments, length, place)) return;
        char message[sizeof cl_state.problem + 32];
        snprintf(message, sizeof message, "no graphics card: %s", cl_state.problem);
        doom_rt_trap(message, place);
    }
    uintptr_t step = 1;
    int64_t start = doom_rt_time(true);
    uintptr_t done = kernel_alone(count, range, env, &step);
    bool built = __atomic_load_n(&kernel->built, __ATOMIC_ACQUIRE);
    bool usable = choice != CL_OFF && (!built || __atomic_load_n(&kernel->program, __ATOMIC_RELAXED));
    // Building a program for the card takes about this long. It happens once
    // threads have spent as much time on the kernel.
    const int64_t building = 80000000, starting = 300000;
    int64_t spent = (int64_t)__atomic_load_n(&kernel->spent, __ATOMIC_RELAXED);
    int64_t limit = built || spent >= building - starting ? starting : building - spent;
    while (done < count) {
        done = kernel_threads(done, count, step, usable ? start + limit : 0, range, env);
        if (done == count) break;
        // Compare the time that the rest would take on both sides.
        double left = (double)(count - done);
        double here = (double)(doom_rt_time(true) - start) / (double)done * left;
        double there = (double)starting + (double)__atomic_load_n(&kernel->rate, __ATOMIC_RELAXED) / 1000 * left;
        if (here > there) {
            // Loading OpenCL takes a while too.
            cl_ready();
            if (cl_run(kernel, done, count, arguments, length, place)) return;
            usable = false;
        }
        limit *= 4;
    }
    __atomic_fetch_add(&kernel->spent, (uint64_t)(doom_rt_time(true) - start), __ATOMIC_RELAXED);
}
#endif

// Shared libraries that a program opens while it runs.

#if defined(__APPLE__)
#include <dlfcn.h>
#elif !defined(_WIN32) && !defined(__wasi__)
extern void *dlopen(const char *path, int mode) __attribute__((weak));
extern void *dlsym(void *library, const char *name) __attribute__((weak));
extern int dlclose(void *library) __attribute__((weak));
#endif

int64_t doom_rt_library_open(const uint8_t *path, uintptr_t length, void **out) {
#if defined(__wasi__)
    (void)path, (void)length, (void)out;
    return -RT_UNSUPPORTED;
#else
    WITH_PATH(name);
#if defined(_WIN32)
    *out = (void *)LoadLibraryW(name);
    return *out ? 0 : GetLastError() == ERROR_MOD_NOT_FOUND ? -RT_NOT_FOUND : windows_status(GetLastError());
#else
#if !defined(__APPLE__)
    if (!dlopen || !dlsym || !dlclose) return -RT_UNSUPPORTED;
#endif
    // 2 is RTLD_NOW on every system.
    *out = dlopen(name, 2);
    if (*out) return 0;
    // The path of a file that exists leads to something that is no library.
    return access(name, F_OK) == 0 ? -RT_INVALID_DATA : -RT_NOT_FOUND;
#endif
#endif
}

void *doom_rt_library_symbol(void *library, const uint8_t *name) {
#if defined(__wasi__)
    (void)library, (void)name;
    return NULL;
#elif defined(_WIN32)
    return (void *)GetProcAddress((HMODULE)library, (const char *)name);
#else
    return dlsym(library, (const char *)name);
#endif
}

void doom_rt_library_close(void *library) {
#if defined(__wasi__)
    (void)library;
#elif defined(_WIN32)
    FreeLibrary((HMODULE)library);
#else
    dlclose(library);
#endif
}
