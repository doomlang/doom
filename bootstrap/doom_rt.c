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

// Process state

static int argument_count;
static char **arguments;

void doom_rt_start(int argc, char **argv) {
    argument_count = argc;
    arguments = argv;
#if defined(_WIN32)
    _setmode(0, _O_BINARY);
    _setmode(1, _O_BINARY);
    _setmode(2, _O_BINARY);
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

// Path of the running program.
int64_t doom_rt_executable(uint8_t *to, uintptr_t limit) {
#if defined(_WIN32)
    DWORD count = GetModuleFileNameA(NULL, (char *)to, (DWORD)limit);
    return count == 0 || count >= limit ? -RT_OTHER : (int64_t)count;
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
// caller can skip a test that stopped the program and continue after it.
int32_t doom_rt_run_tests(const doom_test *tests, uintptr_t count) {
    uintptr_t start = argument_count > 1 ? strtoul(arguments[1], NULL, 10) : 0;
    FILE *progress = argument_count > 2 ? fopen(arguments[2], "ab") : NULL;
    for (uintptr_t i = start; i < count; i++) {
        printf("test %s ... ", tests[i].name);
        fflush(stdout);
        tests[i].run();
        puts("ok");
        if (progress) {
            fputc('.', progress);
            fflush(progress);
        }
    }
    if (progress) fclose(progress);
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

// Memory. Sizes and alignments travel with every call.

void *doom_rt_allocate(uintptr_t size, uintptr_t align) {
    if (size == 0) return (void *)align;
    if (align <= 16) return malloc(size);
#if defined(_WIN32)
    return _aligned_malloc(size, align);
#else
    return aligned_alloc(align, (size + align - 1) / align * align);
#endif
}

void doom_rt_release(void *pointer, uintptr_t size, uintptr_t align) {
    if (size == 0) return;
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

void *doom_rt_reallocate(void *pointer, uintptr_t old_size, uintptr_t size, uintptr_t align) {
    if (old_size == 0) return doom_rt_allocate(size, align);
    if (size == 0) {
        doom_rt_release(pointer, old_size, align);
        return (void *)align;
    }
    if (align <= 16) return realloc(pointer, size);
    void *grown = doom_rt_allocate(size, align);
    if (!grown) return NULL;
    memcpy(grown, pointer, old_size < size ? old_size : size);
    doom_rt_release(pointer, old_size, align);
    return grown;
}

// Files

#define PATH_LIMIT 4096

static int c_path(char *out, const uint8_t *path, uintptr_t length) {
    if (length == 0 || length >= PATH_LIMIT || memchr(path, 0, length)) return 0;
    memcpy(out, path, length);
    out[length] = 0;
    return 1;
}
#define WITH_PATH(name)      \
    char name[PATH_LIMIT];   \
    if (!c_path(name, path, length)) return -RT_INVALID

// Mode bits: 1 read, 2 write, 4 create, 8 truncate, 16 exclusive, 32 append.
int64_t doom_rt_open(const uint8_t *path, uintptr_t length, uint32_t mode) {
    WITH_PATH(name);
    int flags = O_BINARY | O_CLOEXEC;
    flags |= (mode & 3) == 3 ? O_RDWR : (mode & 2) ? O_WRONLY : O_RDONLY;
    if (mode & 4) flags |= O_CREAT;
    if (mode & 8) flags |= O_TRUNC;
    if (mode & 16) flags |= O_EXCL;
    if (mode & 32) flags |= O_APPEND;
    int file = open(name, flags, 0666);
    return file < 0 ? status_of(errno) : file;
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
    struct __stat64 info;
    (void)follow;
    if (_stat64(name, &info) < 0) return status_of(errno);
    out[0] = (info.st_mode & _S_IFDIR) ? 2 : (info.st_mode & _S_IFREG) ? 1 : 4;
    out[2] = (int64_t)info.st_mtime * 1000000000;
#else
    struct stat info;
    if ((follow ? stat(name, &info) : lstat(name, &info)) < 0) return status_of(errno);
    out[0] = S_ISREG(info.st_mode) ? 1 : S_ISDIR(info.st_mode) ? 2 : S_ISLNK(info.st_mode) ? 3 : 4;
#if defined(__APPLE__)
    out[2] = (int64_t)info.st_mtimespec.tv_sec * 1000000000 + info.st_mtimespec.tv_nsec;
#else
    out[2] = (int64_t)info.st_mtim.tv_sec * 1000000000 + info.st_mtim.tv_nsec;
#endif
#endif
    out[1] = (int64_t)info.st_size;
    out[3] = (int64_t)(info.st_mode & 07777);
    return 0;
}
int64_t doom_rt_set_mode(const uint8_t *path, uintptr_t length, uint32_t mode) {
    WITH_PATH(name);
#if defined(__wasi__)
    (void)mode;
    return -RT_UNSUPPORTED;
#else
    return chmod(name, (int)mode) < 0 ? status_of(errno) : 0;
#endif
}
int64_t doom_rt_make_directory(const uint8_t *path, uintptr_t length) {
    WITH_PATH(name);
#if defined(_WIN32)
    return _mkdir(name) < 0 ? status_of(errno) : 0;
#else
    return mkdir(name, 0777) < 0 ? status_of(errno) : 0;
#endif
}
int64_t doom_rt_remove(const uint8_t *path, uintptr_t length, bool directory) {
    WITH_PATH(name);
    return (directory ? rmdir(name) : unlink(name)) < 0 ? status_of(errno) : 0;
}
int64_t doom_rt_rename(const uint8_t *path, uintptr_t length, const uint8_t *target, uintptr_t target_length) {
    WITH_PATH(name);
    char to[PATH_LIMIT];
    if (!c_path(to, target, target_length)) return -RT_INVALID;
#if defined(_WIN32)
    if (MoveFileExA(name, to, MOVEFILE_REPLACE_EXISTING)) return 0;
    return GetLastError() == ERROR_FILE_NOT_FOUND ? -RT_NOT_FOUND : -RT_OTHER;
#else
    return rename(name, to) < 0 ? status_of(errno) : 0;
#endif
}

// Paths larger than the caller's buffer report an invalid argument.
static int64_t copy_text(const char *text, uint8_t *to, uintptr_t limit) {
    uintptr_t count = strlen(text);
    if (count > limit) return -RT_INVALID;
    memcpy(to, text, count);
    return (int64_t)count;
}
int64_t doom_rt_canonical(const uint8_t *path, uintptr_t length, uint8_t *to, uintptr_t limit) {
    WITH_PATH(name);
#if defined(_WIN32)
    char full[PATH_LIMIT];
    if (_access(name, 0) < 0) return status_of(errno);
    if (!_fullpath(full, name, PATH_LIMIT)) return -RT_INVALID;
    for (char *at = full; *at; at++)
        if (*at == '\\') *at = '/';
    return copy_text(full, to, limit);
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
    char name[PATH_LIMIT];
    if (!getcwd(name, sizeof name)) return status_of(errno);
#if defined(_WIN32)
    for (char *at = name; *at; at++)
        if (*at == '\\') *at = '/';
#endif
    return copy_text(name, to, limit);
}
int64_t doom_rt_change_directory(const uint8_t *path, uintptr_t length) {
    WITH_PATH(name);
    return chdir(name) < 0 ? status_of(errno) : 0;
}

#if defined(_WIN32)
typedef struct {
    HANDLE handle;
    WIN32_FIND_DATAA entry;
    bool ready;
} directory;
#endif

int64_t doom_rt_directory_open(const uint8_t *path, uintptr_t length, void **out) {
#if defined(_WIN32)
    char pattern[PATH_LIMIT];
    if (length + 3 >= PATH_LIMIT || !c_path(pattern, path, length)) return -RT_INVALID;
    strcat(pattern, "/*");
    directory *state = malloc(sizeof *state);
    if (!state) return -RT_OTHER;
    state->handle = FindFirstFileA(pattern, &state->entry);
    if (state->handle == INVALID_HANDLE_VALUE) {
        free(state);
        return -RT_NOT_FOUND;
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
        if (!entries->ready && !FindNextFileA(entries->handle, &entries->entry)) return 0;
        entries->ready = false;
        const char *name = entries->entry.cFileName;
#else
    for (;;) {
        errno = 0;
        struct dirent *entry = readdir(state);
        if (!entry) return errno ? status_of(errno) : 0;
        const char *name = entry->d_name;
#endif
        if (strcmp(name, ".") == 0 || strcmp(name, "..") == 0) continue;
        return copy_text(name, to, limit);
    }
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
    char name[PATH_LIMIT];
    if (!c_path(name, path, length)) return NULL;
    return (const uint8_t *)getenv(name);
}
int64_t doom_rt_time(bool monotonic) {
#if defined(_WIN32)
    if (monotonic) {
        LARGE_INTEGER rate, count;
        QueryPerformanceFrequency(&rate);
        QueryPerformanceCounter(&count);
        return (int64_t)((double)count.QuadPart * 1e9 / (double)rate.QuadPart);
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
#if defined(__APPLE__) || defined(__wasi__)
    while (count > 0) {
        uintptr_t chunk = count < 256 ? count : 256;
        if (getentropy(to, chunk) < 0) return status_of(errno);
        to += chunk;
        count -= chunk;
    }
    return 0;
#elif defined(_WIN32)
    BOOLEAN(NTAPI * fill)(PVOID, ULONG) =
        (BOOLEAN(NTAPI *)(PVOID, ULONG))(void *)GetProcAddress(LoadLibraryA("advapi32.dll"), "SystemFunction036");
    return fill && fill(to, (ULONG)count) ? 0 : -RT_OTHER;
#else
    int file = open("/dev/urandom", O_RDONLY | O_CLOEXEC);
    if (file < 0) return status_of(errno);
    while (count > 0) {
        int64_t done = doom_rt_read(file, to, count);
        if (done <= 0) {
            close(file);
            return done < 0 ? done : -RT_OTHER;
        }
        to += done;
        count -= (uintptr_t)done;
    }
    close(file);
    return 0;
#endif
}

// Shortest decimal text that reads back as the same value.
int32_t doom_rt_format_f64(double value, uint8_t *to, bool single) {
    char text[40];
    if (isnan(value)) return (int32_t)copy_text("NaN", to, 40);
    if (isinf(value)) return (int32_t)copy_text(value < 0 ? "-Infinity" : "Infinity", to, 40);
    double size = fabs(value);
    bool plain = size == 0 || (size >= 1e-5 && size < 1e17);
    for (int digits = 1; digits <= 17; digits++) {
        snprintf(text, sizeof text, "%.*g", digits, value);
        double back = strtod(text, NULL);
        if (single ? (float)back == (float)value : back == value) {
            if (plain) {
                int exponent = size == 0 ? 0 : (int)floor(log10(size));
                int places = digits - 1 - exponent;
                if (places < 1) places = 1;
                for (;;) {
                    snprintf(text, sizeof text, "%.*f", places, value);
                    back = strtod(text, NULL);
                    if ((single ? (float)back == (float)value : back == value) || places >= 25) break;
                    places++;
                }
            }
            break;
        }
    }
    return (int32_t)copy_text(text, to, 40);
}
int32_t doom_rt_format_fixed(double value, int32_t places, uint8_t *to, uintptr_t limit) {
    int count = snprintf((char *)to, limit, "%.*f", places, value);
    return count < 0 || (uintptr_t)count >= limit ? -1 : count;
}
// The text has already been validated as a decimal float.
double doom_rt_parse_f64(const uint8_t *text, uintptr_t length) {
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
        command[at++] = '"';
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
        for (; slashes > 0; slashes--) command[at++] = '\\';
        command[at++] = '"';
    }
    command[at] = 0;
    STARTUPINFOA startup = {0};
    startup.cb = sizeof startup;
    startup.dwFlags = STARTF_USESTDHANDLES;
    HANDLE child[3];
    SECURITY_ATTRIBUTES inherit = {sizeof inherit, NULL, TRUE};
    for (int index = 0; index < 3; index++) {
        DWORD ids[] = {STD_INPUT_HANDLE, STD_OUTPUT_HANDLE, STD_ERROR_HANDLE};
        child[index] = GetStdHandle(ids[index]);
        if (streams[index] == -2) {
            child[index] = CreateFileA("NUL", index ? GENERIC_WRITE : GENERIC_READ, 3, &inherit, OPEN_EXISTING, 0, NULL);
        } else if (streams[index] == -3) {
            HANDLE read_end, write_end;
            if (!CreatePipe(&read_end, &write_end, &inherit, 0)) return -RT_OTHER;
            HANDLE parent = index ? read_end : write_end;
            child[index] = index ? write_end : read_end;
            SetHandleInformation(parent, HANDLE_FLAG_INHERIT, 0);
            streams[index] = _open_osfhandle((intptr_t)parent, index ? _O_RDONLY | _O_BINARY : _O_BINARY);
        }
    }
    startup.hStdInput = child[0];
    startup.hStdOutput = child[1];
    startup.hStdError = child[2];
    // Windows takes the variables as one block of terminated strings.
    char *block = NULL;
    if (changes[0]) {
        char **variables = changed_environment(_environ, changes);
        size_t size = 1;
        for (size_t index = 0; variables && variables[index]; index++) size += strlen(variables[index]) + 1;
        block = variables ? malloc(size) : NULL;
        char *end = block;
        for (size_t index = 0; block && variables[index]; index++) {
            size_t length = strlen(variables[index]) + 1;
            memcpy(end, variables[index], length);
            end += length;
        }
        if (end) *end = 0;
        free(variables);
    }
    PROCESS_INFORMATION process;
    BOOL started = CreateProcessA(NULL, command, NULL, NULL, TRUE, 0, block, (const char *)directory_path, &startup, &process);
    DWORD failure = GetLastError();
    free(block);
    for (int index = 0; index < 3; index++) {
        DWORD ids[] = {STD_INPUT_HANDLE, STD_OUTPUT_HANDLE, STD_ERROR_HANDLE};
        if (child[index] != GetStdHandle(ids[index])) CloseHandle(child[index]);
    }
    if (!started) return failure == ERROR_FILE_NOT_FOUND ? -RT_NOT_FOUND : -RT_OTHER;
    CloseHandle(process.hThread);
    return (int64_t)(intptr_t)process.hProcess;
#else
    int report[2];
    int pipes[3][2];
    if (pipe(report) < 0) return status_of(errno);
    fcntl(report[1], F_SETFD, FD_CLOEXEC);
    fcntl(report[0], F_SETFD, FD_CLOEXEC);
    for (int index = 0; index < 3; index++) {
        pipes[index][0] = pipes[index][1] = -1;
        if (streams[index] == -2) {
            pipes[index][index == 0 ? 0 : 1] = open("/dev/null", (index ? O_WRONLY : O_RDONLY) | O_CLOEXEC);
        } else if (streams[index] == -3) {
            if (pipe(pipes[index]) < 0) return status_of(errno);
            fcntl(pipes[index][0], F_SETFD, FD_CLOEXEC);
            fcntl(pipes[index][1], F_SETFD, FD_CLOEXEC);
        }
    }
    // Only plain system calls are safe in the child, so memory comes first.
    char **variables = changes[0] ? changed_environment(environ, changes) : NULL;
    fflush(NULL);
    pid_t child = fork();
    if (child != 0) free(variables);
    if (child < 0) return status_of(errno);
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
        state->handle = (HANDLE)_beginthreadex(NULL, 0, thread_main, task, 0, NULL);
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

#if defined(__wasi__)
int64_t doom_rt_socket_open(const uint8_t *path, uintptr_t length, uint16_t port, uint32_t mode) {
    (void)path;
    (void)length;
    (void)port;
    (void)mode;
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

// Mode bit 1 listens and bit 2 selects datagrams.
int64_t doom_rt_socket_open(const uint8_t *path, uintptr_t length, uint16_t port, uint32_t mode) {
#if defined(_WIN32)
    static bool ready;
    if (!ready) {
        WSADATA data;
        if (WSAStartup(0x0202, &data)) return -RT_OTHER;
        ready = true;
    }
#endif
    WITH_PATH(name);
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
        int failed;
        if (mode & 1) {
            setsockopt(handle, SOL_SOCKET, SO_REUSEADDR, (const char *)&on, sizeof on);
            failed = bind(handle, item->ai_addr, (int)item->ai_addrlen);
            if (!failed && !(mode & 2)) failed = listen(handle, 128);
        } else {
            failed = connect(handle, item->ai_addr, (int)item->ai_addrlen);
            if (!failed && !(mode & 2)) setsockopt(handle, IPPROTO_TCP, TCP_NODELAY, (const char *)&on, sizeof on);
        }
        if (!failed) {
#if !defined(_WIN32)
            fcntl(handle, F_SETFD, FD_CLOEXEC);
#endif
            freeaddrinfo(found);
            return (int64_t)handle;
        }
        status = socket_status();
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
    WITH_PATH(name);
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
