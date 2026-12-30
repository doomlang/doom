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
#include <direct.h>
#include <io.h>
#include <process.h>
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
#include <sys/socket.h>
#include <sys/wait.h>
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

void doom_rt_start(int argc, char **argv) {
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
    // The arguments of main use the encoding of the system.
    typedef wchar_t **(WINAPI * split)(const wchar_t *, int *);
    split parse = (split)(void *)GetProcAddress(LoadLibraryA("shell32.dll"), "CommandLineToArgvW");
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

int32_t doom_rt_finish(int32_t status) {
    fflush(NULL);
    return status;
}

DOOM_COLD void doom_rt_panic(doom_str message, const char *place) {
    fflush(stdout);
    fprintf(stderr, "panic: %.*s\n  at %s\n", (int)message.len, (const char *)message.ptr, place);
    fflush(stderr);
#if defined(_WIN32)
    restore_console();
#endif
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

int64_t doom_rt_open(const uint8_t *path, uintptr_t length, uint32_t mode);
int64_t doom_rt_write(int64_t file, const uint8_t *from, uintptr_t count);
int64_t doom_rt_close(int64_t file);

// Run compiled tests in order, starting at the index in the first argument.
// The file in the second argument receives one byte per passed test, so the
// caller can skip a test that stopped the program and continue after it.
int32_t doom_rt_run_tests(const doom_test *tests, uintptr_t count) {
    uintptr_t start = argument_count > 1 ? strtoul(arguments[1], NULL, 10) : 0;
    const uint8_t *path = argument_count > 2 ? (const uint8_t *)arguments[2] : NULL;
    int64_t progress = path ? doom_rt_open(path, strlen((const char *)path), 2 | 4 | 32) : -1;
    for (uintptr_t i = start; i < count; i++) {
        printf("test %s ... ", tests[i].name);
        fflush(stdout);
        tests[i].run();
        puts("ok");
        if (progress >= 0) doom_rt_write(progress, (const uint8_t *)".", 1);
    }
    if (progress >= 0) doom_rt_close(progress);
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
    if (count < 240 || wcsncmp(out, L"\\\\", 2) == 0) return 1;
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

// Mode bits: 1 read, 2 write, 4 create, 8 truncate, 16 exclusive, 32 append.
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
    int file = open(name, flags, 0666);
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
int64_t doom_rt_is_terminal(int64_t file) { return isatty((int)file) ? 1 : 0; }

// Fill kind, size, modification time in nanoseconds, and permission bits.
// Kinds: 1 file, 2 directory, 3 symbolic link, 4 other.
int64_t doom_rt_stat(const uint8_t *path, uintptr_t length, bool follow, int64_t *out) {
    WITH_PATH(name);
#if defined(_WIN32)
    DWORD flags = FILE_FLAG_BACKUP_SEMANTICS | (follow ? 0 : FILE_FLAG_OPEN_REPARSE_POINT);
    DWORD share = FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE;
    HANDLE handle = CreateFileW(name, FILE_READ_ATTRIBUTES, share, NULL, OPEN_EXISTING, flags, NULL);
    if (handle == INVALID_HANDLE_VALUE) return windows_status(GetLastError());
    BY_HANDLE_FILE_INFORMATION info;
    BOOL known = GetFileInformationByHandle(handle, &info);
    DWORD failure = GetLastError();
    DWORD type = GetFileType(handle);
    CloseHandle(handle);
    if (!known) return windows_status(failure);
    bool link = !follow && (info.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT);
    bool folder = info.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY;
    uint64_t ticks = ((uint64_t)info.ftLastWriteTime.dwHighDateTime << 32) | info.ftLastWriteTime.dwLowDateTime;
    out[0] = link ? 3 : folder ? 2 : type == FILE_TYPE_DISK ? 1 : 4;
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
uintptr_t doom_rt_find(const uint8_t *text, uintptr_t length, const uint8_t *wanted, uintptr_t count) {
    return doom_rt_find_bytes(text, length, wanted, count);
}

void doom_rt_sleep(int64_t nanoseconds) {
    if (nanoseconds <= 0) return;
#if defined(_WIN32)
    Sleep((DWORD)((nanoseconds + 999999) / 1000000));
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
        (BOOLEAN(NTAPI *)(PVOID, ULONG))(void *)GetProcAddress(LoadLibraryA("advapi32.dll"), "SystemFunction036");
    return fill && fill(to, (ULONG)count) ? 0 : -RT_OTHER;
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
#elif !defined(__wasi__)
// Another program that starts at the same time must not inherit the pipes.
static pthread_mutex_t starting = PTHREAD_MUTEX_INITIALIZER;
#endif
// Start a program with changed environment variables. Each stream is -1 to
// inherit, -2 to discard, or -3 to open a pipe whose parent end is stored back.
int64_t doom_rt_spawn(const uint8_t *const *argv, const uint8_t *directory_path, const uint8_t *const *changes, int64_t *streams) {
#if defined(__wasi__)
    (void)argv;
    (void)changes;
    (void)directory_path;
    (void)streams;
    return -RT_UNSUPPORTED;
#elif defined(_WIN32)
    char command[32768];
    size_t at = 0;
    for (int index = 0; argv[index]; index++) {
        const char *text = (const char *)argv[index];
        if (at + strlen(text) * 2 + 4 >= sizeof command) return -RT_INVALID;
        if (index) command[at++] = ' ';
        // Quotes around options confuse some programs, such as cmd.
        bool quoted = !*text || strpbrk(text, " \t\n\v\"");
        if (quoted) command[at++] = '"';
        int slashes = 0;
        for (; *text; text++) {
            if (*text == '\\') {
                slashes++;
            } else {
                if (*text == '"')
                    for (slashes++; slashes > 0; slashes--) command[at++] = '\\';
                slashes = 0;
            }
            command[at++] = *text;
        }
        if (quoted) {
            for (; slashes > 0; slashes--) command[at++] = '\\';
            command[at++] = '"';
        }
    }
    wchar_t *line = to_wide(command, at);
    wchar_t *place = directory_path ? to_wide((const char *)directory_path, strlen((const char *)directory_path)) : NULL;
    wchar_t *block = changes[0] ? environment_block(changes) : NULL;
    if (!line || (directory_path && !place) || (changes[0] && !block)) {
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
    BOOL started = ready && CreateProcessW(NULL, line, NULL, NULL, TRUE, CREATE_UNICODE_ENVIRONMENT, block, place, &startup, &process);
    DWORD failure = ready ? GetLastError() : ERROR_NOT_ENOUGH_MEMORY;
    for (int index = 0; index < 3; index++)
        if (streams[index] < -1 && child[index]) CloseHandle(child[index]);
    ReleaseSRWLockExclusive(&starting);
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
    DWORD limit = (DWORD)(nanoseconds / 1000000);
    if (WaitForSingleObject((HANDLE)(intptr_t)process, limit) == WAIT_TIMEOUT) return -RT_TIMED_OUT;
    return doom_rt_wait(process);
#else
    int64_t end = doom_rt_time(true) + nanoseconds;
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
void *doom_rt_mutex_new(void) { return malloc(1); }
void doom_rt_mutex_free(void *mutex) { free(mutex); }
void doom_rt_mutex_lock(void *mutex) { (void)mutex; }
void doom_rt_mutex_unlock(void *mutex) { (void)mutex; }
void *doom_rt_condition_new(void) { return malloc(1); }
void doom_rt_condition_free(void *condition) { free(condition); }
void doom_rt_condition_wait(void *condition, void *mutex) {
    (void)condition;
    (void)mutex;
    doom_rt_trap("waiting would deadlock without threads", "runtime");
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
    task.entry(task.data);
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
void *doom_rt_mutex_new(void) {
    SRWLOCK *lock = malloc(sizeof *lock);
    if (lock) InitializeSRWLock(lock);
    return lock;
}
void doom_rt_mutex_free(void *mutex) { free(mutex); }
void doom_rt_mutex_lock(void *mutex) { AcquireSRWLockExclusive(mutex); }
void doom_rt_mutex_unlock(void *mutex) { ReleaseSRWLockExclusive(mutex); }
void *doom_rt_condition_new(void) {
    CONDITION_VARIABLE *condition = malloc(sizeof *condition);
    if (condition) InitializeConditionVariable(condition);
    return condition;
}
void doom_rt_condition_free(void *condition) { free(condition); }
void doom_rt_condition_wait(void *condition, void *mutex) { SleepConditionVariableSRW(condition, mutex, INFINITE, 0); }
void doom_rt_condition_notify(void *condition, bool all) {
    if (all) WakeAllConditionVariable(condition);
    else WakeConditionVariable(condition);
}
#else
void doom_rt_yield(void) { sched_yield(); }
void *doom_rt_mutex_new(void) {
    pthread_mutex_t *mutex = malloc(sizeof *mutex);
    if (mutex) pthread_mutex_init(mutex, NULL);
    return mutex;
}
void doom_rt_mutex_free(void *mutex) {
    pthread_mutex_destroy(mutex);
    free(mutex);
}
void doom_rt_mutex_lock(void *mutex) { pthread_mutex_lock(mutex); }
void doom_rt_mutex_unlock(void *mutex) { pthread_mutex_unlock(mutex); }
void *doom_rt_condition_new(void) {
    pthread_cond_t *condition = malloc(sizeof *condition);
    if (condition) pthread_cond_init(condition, NULL);
    return condition;
}
void doom_rt_condition_free(void *condition) {
    pthread_cond_destroy(condition);
    free(condition);
}
void doom_rt_condition_wait(void *condition, void *mutex) { pthread_cond_wait(condition, mutex); }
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
#define BAD_SOCKET (-1)
#define close_socket close
static int64_t socket_status(void) { return status_of(errno); }
#endif

int64_t doom_rt_socket_blocking(int64_t socket_id, bool blocking);

// Connect within a time, or without a limit for zero. Returns whether it failed.
static bool connect_within(socket_type handle, const struct addrinfo *item, int64_t milliseconds, int64_t *status) {
    if (milliseconds <= 0) {
        if (!connect(handle, item->ai_addr, (int)item->ai_addrlen)) return false;
        *status = socket_status();
        return true;
    }
    *status = doom_rt_socket_blocking((int64_t)handle, false);
    if (*status < 0) return true;
    if (connect(handle, item->ai_addr, (int)item->ai_addrlen)) {
#if defined(_WIN32)
        bool started = WSAGetLastError() == WSAEWOULDBLOCK;
#else
        bool started = errno == EINPROGRESS || errno == EINTR;
#endif
        *status = socket_status();
        if (!started) return true;
        struct pollfd wait = {handle, POLLOUT, 0};
        int ready;
        do ready = poll(&wait, 1, milliseconds > INT_MAX ? INT_MAX : (int)milliseconds);
#if defined(_WIN32)
        while (false);
#else
        while (ready < 0 && errno == EINTR);
#endif
        if (ready <= 0) {
            *status = ready ? socket_status() : -RT_TIMED_OUT;
            return true;
        }
        int error = 0;
        socklen_t size = sizeof error;
        getsockopt(handle, SOL_SOCKET, SO_ERROR, (char *)&error, &size);
        if (error) {
#if defined(_WIN32)
            WSASetLastError(error);
#else
            errno = error;
#endif
            *status = socket_status();
            return true;
        }
    }
    *status = doom_rt_socket_blocking((int64_t)handle, true);
    return *status < 0;
}

// Mode bit 1 listens and bit 2 selects datagrams.
int64_t doom_rt_socket_open(const uint8_t *path, uintptr_t length, uint16_t port, uint32_t mode, int64_t milliseconds) {
#if defined(_WIN32)
    static bool ready;
    if (!ready) {
        WSADATA data;
        if (WSAStartup(0x0202, &data)) return -RT_OTHER;
        ready = true;
    }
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
            failed = connect_within(handle, item, milliseconds, &status);
            if (!failed && !(mode & 2)) setsockopt(handle, IPPROTO_TCP, TCP_NODELAY, (const char *)&on, sizeof on);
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
    DWORD wait = (DWORD)milliseconds;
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
    int ready = poll(list, (unsigned)count, (int)milliseconds);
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
static uint32_t events_interest(const event_socket *item) {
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
    item->waiters[index].interest = interest;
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
    memmove(own->ready.tokens, own->ready.tokens + done, own->ready.count * sizeof *tokens);
    events_lock(own);
    uintptr_t taken = 0;
    while (done < limit && taken < own->woken.count) tokens[done++] = own->woken.tokens[taken++];
    own->woken.count -= taken;
    memmove(own->woken.tokens, own->woken.tokens + taken, own->woken.count * sizeof *tokens);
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
// The library of the system does the work: Secure Transport on macOS, and
// OpenSSL elsewhere. Both are loaded by the first connection, so other
// programs do not need them.

void doom_rt_tls_close(void *connection);
#if defined(_WIN32) || defined(__wasi__)
int64_t doom_rt_tls_open(int64_t socket_id, const uint8_t *path, uintptr_t length, void **out) {
    (void)socket_id;
    (void)path;
    (void)length;
    (void)out;
    return -RT_UNSUPPORTED;
}
int64_t doom_rt_tls_read(void *connection, uint8_t *to, uintptr_t count) {
    (void)connection;
    (void)to;
    (void)count;
    return -RT_UNSUPPORTED;
}
int64_t doom_rt_tls_write(void *connection, const uint8_t *from, uintptr_t count) {
    (void)connection;
    (void)from;
    (void)count;
    return -RT_UNSUPPORTED;
}
void doom_rt_tls_close(void *connection) { (void)connection; }
#else
// Old C libraries keep `dlopen` in a library of its own, and programs
// without shared libraries lack it.
extern void *dlopen(const char *path, int mode) __attribute__((weak));
extern void *dlsym(void *library, const char *name) __attribute__((weak));

typedef struct {
    int64_t socket;
    void *session;
    // Last failure of the socket.
    int64_t status;
} tls_connection;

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

#if defined(__APPLE__)
enum { MAC_CREATE, MAC_IO, MAC_CONNECTION, MAC_NAME, MAC_MINIMUM, MAC_HANDSHAKE, MAC_READ, MAC_WRITE, MAC_CLOSE, MAC_COUNT };
static void *mac[MAC_COUNT];
static void (*mac_release)(const void *);

static void tls_prepare(void) {
    static const char *const libraries[] = {"/System/Library/Frameworks/Security.framework/Security", NULL};
    static const char *const names[MAC_COUNT] = {
        "SSLCreateContext", "SSLSetIOFuncs", "SSLSetConnection", "SSLSetPeerDomainName", "SSLSetProtocolVersionMin",
        "SSLHandshake", "SSLRead", "SSLWrite", "SSLClose",
    };
    static const char *const base[] = {"/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation", NULL};
    static const char *const release[] = {"CFRelease"};
    tls_ready = tls_load(libraries, names, mac, MAC_COUNT) && tls_load(base, release, (void **)&mac_release, 1);
}

#define MAC_WOULD_BLOCK (-9803)
#define MAC_CLOSED (-9805)
#define MAC_ABORTED (-9806)

static int32_t mac_receive(const void *connection, void *data, size_t *length) {
    tls_connection *own = (tls_connection *)connection;
    size_t done = 0;
    int32_t result = 0;
    while (done < *length) {
        int64_t count = doom_rt_socket_read(own->socket, (uint8_t *)data + done, *length - done);
        if (count <= 0) {
            own->status = count;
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
    case MAC_WOULD_BLOCK: return -RT_TIMED_OUT;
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

int64_t doom_rt_tls_open(int64_t socket_id, const uint8_t *path, uintptr_t length, void **out) {
    WITH_HOST(name);
    pthread_once(&tls_once, tls_prepare);
    if (!tls_ready) return -RT_UNSUPPORTED;
    tls_connection *own = calloc(1, sizeof *own);
    if (!own) return -RT_OTHER;
    own->socket = socket_id;
    // The client side of a stream.
    own->session = ((void *(*)(const void *, int, int))mac[MAC_CREATE])(NULL, 1, 0);
    *out = own;
    if (!own->session) {
        doom_rt_tls_close(own);
        return -RT_OTHER;
    }
    // At least TLS 1.2, which is also the newest version of this library.
    int32_t error = ((int32_t (*)(void *, void *, void *))mac[MAC_IO])(own->session, (void *)mac_receive, (void *)mac_send);
    if (!error) error = ((int32_t (*)(void *, const void *))mac[MAC_CONNECTION])(own->session, own);
    if (!error) error = ((int32_t (*)(void *, const char *, size_t))mac[MAC_NAME])(own->session, name, length);
    if (!error) error = ((int32_t (*)(void *, int))mac[MAC_MINIMUM])(own->session, 8);
    if (!error) error = ((int32_t (*)(void *))mac[MAC_HANDSHAKE])(own->session);
    if (!error) return 0;
    int64_t status = mac_status(own, error);
    doom_rt_tls_close(own);
    return status;
}
int64_t doom_rt_tls_read(void *connection, uint8_t *to, uintptr_t count) {
    tls_connection *own = connection;
    size_t done = 0;
    int32_t error = ((int32_t (*)(void *, void *, size_t, size_t *))mac[MAC_READ])(own->session, to, count, &done);
    if (done > 0) return (int64_t)done;
    return error == 0 || error == MAC_CLOSED ? 0 : mac_status(own, error);
}
int64_t doom_rt_tls_write(void *connection, const uint8_t *from, uintptr_t count) {
    tls_connection *own = connection;
    size_t done = 0;
    int32_t error = ((int32_t (*)(void *, const void *, size_t, size_t *))mac[MAC_WRITE])(own->session, from, count, &done);
    return error ? mac_status(own, error) : (int64_t)done;
}
void doom_rt_tls_close(void *connection) {
    tls_connection *own = connection;
    if (own->session) {
        ((int32_t (*)(void *))mac[MAC_CLOSE])(own->session);
        mac_release(own->session);
    }
    free(own);
}
#else
enum {
    SSL_METHOD_, SSL_CONTEXT, SSL_CONTEXT_CONTROL, SSL_PATHS, SSL_VERIFY, SSL_NEW_, SSL_SOCKET, SSL_CONTROL, SSL_HOST, SSL_PARAMETERS,
    SSL_CONNECT_, SSL_READ_, SSL_WRITE_, SSL_ERROR_, SSL_RESULT, SSL_SHUTDOWN_, SSL_FREE_, SSL_COUNT,
};
static void *ssl[SSL_COUNT];
static void *ssl_context;
// Functions of the library below it.
static int (*ssl_address)(void *, const char *);
static void (*ssl_clear)(void);

static void tls_prepare(void) {
    static const char *const libraries[] = {"libssl.so.3", "libssl.so.1.1", "libssl.so", NULL};
    static const char *const names[SSL_COUNT] = {
        "TLS_client_method", "SSL_CTX_new", "SSL_CTX_ctrl", "SSL_CTX_set_default_verify_paths", "SSL_CTX_set_verify", "SSL_new",
        "SSL_set_fd", "SSL_ctrl", "SSL_set1_host", "SSL_get0_param", "SSL_connect", "SSL_read", "SSL_write", "SSL_get_error",
        "SSL_get_verify_result", "SSL_shutdown", "SSL_free",
    };
    static const char *const base[] = {"libcrypto.so.3", "libcrypto.so.1.1", "libcrypto.so", NULL};
    static const char *const others[] = {"X509_VERIFY_PARAM_set1_ip_asc", "ERR_clear_error"};
    void *found[2];
    if (!tls_load(libraries, names, ssl, SSL_COUNT) || !tls_load(base, others, found, 2)) return;
    ssl_address = (int (*)(void *, const char *))found[0];
    ssl_clear = (void (*)(void))found[1];
    ssl_context = ((void *(*)(void *))ssl[SSL_CONTEXT])(((void *(*)(void))ssl[SSL_METHOD_])());
    if (!ssl_context) return;
    // At least TLS 1.2, with the certificates of the system.
    ((long (*)(void *, int, long, void *))ssl[SSL_CONTEXT_CONTROL])(ssl_context, 123, 0x0303, NULL);
    ((void (*)(void *, int, void *))ssl[SSL_VERIFY])(ssl_context, 1, NULL);
    tls_ready = ((int (*)(void *))ssl[SSL_PATHS])(ssl_context) == 1;
}
static int64_t ssl_status(const tls_connection *own, int result) {
    int saved = errno;
    switch (((int (*)(void *, int))ssl[SSL_ERROR_])(own->session, result)) {
    case 2:
    case 3: return -RT_TIMED_OUT;
    case 5: return saved ? status_of(saved) : -RT_RESET;
    case 6: return 0;
    default: return ((long (*)(void *))ssl[SSL_RESULT])(own->session) ? -RT_UNTRUSTED : -RT_INVALID_DATA;
    }
}

int64_t doom_rt_tls_open(int64_t socket_id, const uint8_t *path, uintptr_t length, void **out) {
    WITH_HOST(name);
    pthread_once(&tls_once, tls_prepare);
    if (!tls_ready) return -RT_UNSUPPORTED;
    tls_connection *own = calloc(1, sizeof *own);
    if (!own) return -RT_OTHER;
    own->socket = socket_id;
    own->session = ((void *(*)(void *))ssl[SSL_NEW_])(ssl_context);
    *out = own;
    if (!own->session) {
        free(own);
        return -RT_OTHER;
    }
    ssl_clear();
    struct in6_addr address;
    bool is_address = inet_pton(AF_INET, name, &address) == 1 || inet_pton(AF_INET6, name, &address) == 1;
    bool named = is_address
        ? ssl_address(((void *(*)(void *))ssl[SSL_PARAMETERS])(own->session), name) == 1
        : ((int (*)(void *, const char *))ssl[SSL_HOST])(own->session, name) == 1
            && ((long (*)(void *, int, long, void *))ssl[SSL_CONTROL])(own->session, 55, 0, name) == 1;
    int result = named && ((int (*)(void *, int))ssl[SSL_SOCKET])(own->session, (int)socket_id) == 1
        ? ((int (*)(void *))ssl[SSL_CONNECT_])(own->session) : 0;
    if (result == 1) return 0;
    int64_t status = named ? ssl_status(own, result) : -RT_INVALID;
    ((void (*)(void *))ssl[SSL_FREE_])(own->session);
    free(own);
    return status ? status : -RT_RESET;
}
int64_t doom_rt_tls_read(void *connection, uint8_t *to, uintptr_t count) {
    tls_connection *own = connection;
    ssl_clear();
    int done = ((int (*)(void *, void *, int))ssl[SSL_READ_])(own->session, to, count > 0x40000000 ? 0x40000000 : (int)count);
    return done > 0 ? done : ssl_status(own, done);
}
int64_t doom_rt_tls_write(void *connection, const uint8_t *from, uintptr_t count) {
    tls_connection *own = connection;
    ssl_clear();
    int done = ((int (*)(void *, const void *, int))ssl[SSL_WRITE_])(own->session, from, count > 0x40000000 ? 0x40000000 : (int)count);
    if (done > 0) return done;
    int64_t status = ssl_status(own, done);
    return status ? status : -RT_RESET;
}
void doom_rt_tls_close(void *connection) {
    tls_connection *own = connection;
    ssl_clear();
    ((int (*)(void *))ssl[SSL_SHUTDOWN_])(own->session);
    ((void (*)(void *))ssl[SSL_FREE_])(own->session);
    free(own);
}
#endif
#endif
