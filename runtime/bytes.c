#if defined(__APPLE__)
#define _DARWIN_C_SOURCE
#endif
#define _XOPEN_SOURCE 700
#include <dirent.h>
#include <errno.h>
#include <sys/stat.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

#include "doom_runtime.h"

enum { max_bytes = 1024 * 1024 };

struct doom_buffer {
    unsigned char *data;
    size_t length;
    size_t capacity;
};

static int32_t argc;
static char **argv;

void doom_m5_set_args(int32_t count, char **values) {
    argc = count;
    argv = values;
}

int32_t doom_m5_arg_count(void) {
    return argc > 0 ? argc - 1 : 0;
}

int32_t doom_m5_println(const char *text) {
    return puts(text) == EOF || fflush(stdout) == EOF ? -1 : 0;
}

int32_t doom_m5_print_bytes(const struct doom_buffer *buffer) {
    if (buffer->length && fwrite(buffer->data, 1, buffer->length, stdout) != buffer->length) {
        return -1;
    }
    return fflush(stdout) == EOF ? -1 : 0;
}

static int valid_utf8(const unsigned char *bytes, size_t length) {
    size_t pos = 0;
    while (pos < length) {
        unsigned char first = bytes[pos++];
        if (first < 128) {
            continue;
        }
        size_t extra;
        unsigned char lower = 128;
        unsigned char upper = 191;
        if (first >= 194 && first <= 223) {
            extra = 1;
        } else if (first >= 224 && first <= 239) {
            extra = 2;
            if (first == 224) lower = 160;
            if (first == 237) upper = 159;
        } else if (first >= 240 && first <= 244) {
            extra = 3;
            if (first == 240) lower = 144;
            if (first == 244) upper = 143;
        } else {
            return 0;
        }
        if (length - pos < extra || bytes[pos] < lower || bytes[pos] > upper) {
            return 0;
        }
        ++pos;
        for (size_t i = 1; i < extra; ++i) {
            if (bytes[pos] < 128 || bytes[pos] > 191) return 0;
            ++pos;
        }
    }
    return 1;
}

struct doom_buffer *doom_m5_new(void) {
    return calloc(1, sizeof(struct doom_buffer));
}

void doom_m5_drop(struct doom_buffer *buffer) {
    free(buffer->data);
    free(buffer);
}

static int reserve(struct doom_buffer *buffer, size_t length) {
    if (length <= buffer->capacity) return 1;
    if (length > max_bytes) return 0;
    size_t capacity = buffer->capacity ? buffer->capacity : 16;
    while (capacity < length) capacity *= 2;
    unsigned char *data = realloc(buffer->data, capacity + 1);
    if (!data) return 0;
    buffer->data = data;
    buffer->capacity = capacity;
    return 1;
}

int32_t doom_m5_append_literal(struct doom_buffer *buffer, const char *text) {
    size_t length = strlen(text);
    if (!length) return 1;
    if (!reserve(buffer, buffer->length + length)) return 0;
    memcpy(buffer->data + buffer->length, text, length + 1);
    buffer->length += length;
    return 1;
}

int32_t doom_m5_push(struct doom_buffer *buffer, int32_t byte) {
    if (byte < 0 || byte > 255 || !reserve(buffer, buffer->length + 1)) return -1;
    buffer->data[buffer->length++] = (unsigned char)byte;
    buffer->data[buffer->length] = 0;
    return 0;
}

int32_t doom_m5_at(const struct doom_buffer *buffer, int32_t index) {
    if (index < 0 || (size_t)index >= buffer->length) return -1;
    return buffer->data[index];
}

int32_t doom_m5_len(const struct doom_buffer *buffer) {
    return (int32_t)buffer->length;
}

const char *doom_m5_path(const struct doom_buffer *buffer) {
    if (!buffer->length || buffer->length > 4096 ||
        memchr(buffer->data, 0, buffer->length) ||
        !valid_utf8(buffer->data, buffer->length)) {
        return NULL;
    }
    return (const char *)buffer->data;
}

struct doom_buffer *doom_m5_arg(int32_t index) {
    if (index < 0 || index >= argc - 1) return NULL;
    const unsigned char *bytes = (const unsigned char *)argv[index + 1];
    size_t length = strlen((const char *)bytes);
    if (length > max_bytes || !valid_utf8(bytes, length)) return NULL;
    struct doom_buffer *buffer = doom_m5_new();
    if (!buffer) return NULL;
    if (length) {
        if (!reserve(buffer, length)) {
            doom_m5_drop(buffer);
            return NULL;
        }
        memcpy(buffer->data, bytes, length + 1);
        buffer->length = length;
    }
    return buffer;
}

int32_t doom_m5_word(struct doom_buffer *buffer, int32_t value) {
    if (!reserve(buffer, buffer->length + 4)) return -1;
    uint32_t bits = (uint32_t)value;
    for (unsigned i = 0; i < 4; ++i) {
        buffer->data[buffer->length++] = (unsigned char)(bits & 255);
        bits >>= 8;
    }
    buffer->data[buffer->length] = 0;
    return 0;
}

int32_t doom_m5_set_word(struct doom_buffer *buffer, int32_t offset, int32_t value) {
    if (offset < 0 || (size_t)offset > buffer->length ||
        buffer->length - (size_t)offset < 4) return -1;
    uint32_t bits = (uint32_t)value;
    for (unsigned i = 0; i < 4; ++i) {
        buffer->data[(size_t)offset + i] = (unsigned char)(bits & 255);
        bits >>= 8;
    }
    return 0;
}

int32_t doom_m5_truncate(struct doom_buffer *buffer, int32_t length) {
    if (length < 0 || (size_t)length > buffer->length) return -1;
    buffer->length = (size_t)length;
    if (buffer->data) buffer->data[buffer->length] = 0;
    return 0;
}

struct doom_buffer *doom_m5_canonical(const struct doom_buffer *source) {
    const char *path = doom_m5_path(source);
    if (!path) return NULL;
    unsigned char *resolved = (unsigned char *)realpath(path, NULL);
    if (!resolved) return NULL;
    size_t length = strlen((const char *)resolved);
    if (length > 4096 || !valid_utf8(resolved, length)) {
        free(resolved);
        return NULL;
    }
    struct doom_buffer *buffer = doom_m5_new();
    if (!buffer) {
        free(resolved);
        return NULL;
    }
    buffer->data = resolved;
    buffer->length = length;
    buffer->capacity = length;
    return buffer;
}

// These values are shared with the VM and the public std/files interface.
enum file_status {
    file_ok = 0,
    file_not_found = 1,
    file_exists = 2,
    file_denied = 3,
    file_invalid = 4,
    file_limit = 5,
    file_io = 6,
};

static enum file_status file_error(int code) {
    switch (code) {
        case ENOENT: return file_not_found;
        case EEXIST: return file_exists;
        case EACCES:
        case EPERM: return file_denied;
        default: return file_io;
    }
}

// A positive stream token represents an open descriptor plus one. Failed
// opens preserve their status in a negative token with no descriptor to drop.
int64_t doom_m5_stream_open(const struct doom_buffer *path, int32_t write_mode) {
    const char *name = doom_m5_path(path);
    if (!name) return -file_invalid;
    int flags = write_mode ? O_WRONLY | O_CREAT | O_EXCL : O_RDONLY;
    int fd;
    do { fd = open(name, flags | O_CLOEXEC, 0666); } while (fd < 0 && errno == EINTR);
    if (fd < 0) return -(int64_t)file_error(errno);
    return (int64_t)fd + 1;
}

int32_t doom_m5_stream_status(int64_t stream) {
    return stream > 0 ? file_ok : (int32_t)-stream;
}

int32_t doom_m5_stream_read(int64_t stream, int32_t limit, struct doom_buffer *output) {
    if (stream < 0) return (int32_t)stream;
    if (limit <= 0 || (size_t)limit > max_bytes - output->length) return -file_invalid;
    if (!reserve(output, output->length + (size_t)limit)) return -file_io;
    ssize_t count;
    do {
        count = read((int)(stream - 1), output->data + output->length, (size_t)limit);
    } while (count < 0 && errno == EINTR);
    if (count < 0) {
        output->data[output->length] = 0;
        return -file_error(errno);
    }
    output->length += (size_t)count;
    output->data[output->length] = 0;
    return (int32_t)count;
}

int32_t doom_m5_stream_write(int64_t stream, const struct doom_buffer *input, int32_t start, int32_t end) {
    if (stream < 0) return (int32_t)stream;
    if (start < 0 || end <= start || (size_t)end > input->length) return -file_invalid;
    ssize_t count;
    do {
        count = write((int)(stream - 1), input->data + start, (size_t)(end - start));
    } while (count < 0 && errno == EINTR);
    if (count < 0) return -file_error(errno);
    return count == 0 ? -file_io : (int32_t)count;
}

void doom_m5_stream_drop(int64_t stream) {
    if (stream > 0) (void)close((int)(stream - 1));
}

int32_t doom_m5_try_read_file(const struct doom_buffer *path, int32_t limit,
                              struct doom_buffer *output) {
    const char *name = doom_m5_path(path);
    if (!name || limit < 0 || (size_t)limit > max_bytes - output->length) {
        return file_invalid;
    }
    int fd;
    do { fd = open(name, O_RDONLY); } while (fd < 0 && errno == EINTR);
    if (fd < 0) return file_error(errno);

    const size_t start = output->length;
    enum file_status status = file_ok;
    unsigned char chunk[8192];
    for (;;) {
        size_t remaining = (size_t)limit - (output->length - start);
        size_t request = remaining < sizeof(chunk) ? remaining + 1 : sizeof(chunk);
        ssize_t count = read(fd, chunk, request);
        if (count < 0) {
            if (errno == EINTR) continue;
            status = file_error(errno);
            break;
        }
        if (count == 0) break;
        if ((size_t)count > remaining) {
            status = file_limit;
            break;
        }
        if (!reserve(output, output->length + (size_t)count)) {
            status = file_io;
            break;
        }
        memcpy(output->data + output->length, chunk, (size_t)count);
        output->length += (size_t)count;
    }
    if (close(fd) < 0 && status == file_ok) status = file_error(errno);
    if (status != file_ok) output->length = start;
    if (output->data) output->data[output->length] = 0;
    return status;
}

static enum file_status write_file_contents(int fd, const struct doom_buffer *input) {
    enum file_status status = file_ok;
    size_t written = 0;
    while (written < input->length) {
        ssize_t count = write(fd, input->data + written, input->length - written);
        if (count < 0 && errno == EINTR) continue;
        if (count <= 0) {
            status = count < 0 ? file_error(errno) : file_io;
            break;
        }
        written += (size_t)count;
    }
    if (close(fd) < 0 && status == file_ok) status = file_error(errno);
    return status;
}

int32_t doom_m5_try_write_file(const struct doom_buffer *path,
                               const struct doom_buffer *input) {
    const char *name = doom_m5_path(path);
    if (!name) return file_invalid;
    int fd;
    do { fd = open(name, O_WRONLY | O_CREAT | O_EXCL, 0666); } while (fd < 0 && errno == EINTR);
    if (fd < 0) return file_error(errno);

    return write_file_contents(fd, input);
}

int32_t doom_m5_try_replace_file(const struct doom_buffer *path,
                                 const struct doom_buffer *input) {
    const char *name = doom_m5_path(path);
    if (!name) return file_invalid;
    const char *slash = strrchr(name, '/');
    const size_t parent = slash ? (size_t)(slash - name) + 1 : 0;
    const char suffix[] = ".doom-write-XXXXXX";
    char staged[4096 + sizeof(suffix)];
    memcpy(staged, name, parent);
    memcpy(staged + parent, suffix, sizeof(suffix));
    int fd = mkstemp(staged);
    if (fd < 0) return file_error(errno);

    enum file_status status = write_file_contents(fd, input);
    if (status == file_ok && rename(staged, name) < 0) status = file_error(errno);
    if (status != file_ok) unlink(staged);
    return status;
}

int32_t doom_m5_try_canonical_path(const struct doom_buffer *path,
                                  struct doom_buffer *output) {
    const char *name = doom_m5_path(path);
    if (!name) return file_invalid;
    unsigned char *resolved = (unsigned char *)realpath(name, NULL);
    if (!resolved) return file_error(errno);

    size_t length = strlen((const char *)resolved);
    enum file_status status = file_ok;
    if (length > 4096 || !valid_utf8(resolved, length)) {
        status = file_invalid;
    } else if (length > max_bytes - output->length) {
        status = file_limit;
    } else if (!reserve(output, output->length + length)) {
        status = file_io;
    } else {
        memcpy(output->data + output->length, resolved, length + 1);
        output->length += length;
    }
    free(resolved);
    return status;
}

#ifdef DOOM_SHA256
#if defined(__APPLE__)
#include <CommonCrypto/CommonDigest.h>
#else
#include <openssl/sha.h>
#endif

int32_t doom_m5_sha256(const struct doom_buffer *input, struct doom_buffer *output) {
    if (output->length > max_bytes - 32) return file_limit;
    unsigned char digest[32];
    const unsigned char *data = input->length ? input->data : (const unsigned char *)"";
#if defined(__APPLE__)
    if (!CC_SHA256(data, (CC_LONG)input->length, digest)) return file_io;
#else
    if (!SHA256(data, input->length, digest)) return file_io;
#endif
    if (!reserve(output, output->length + sizeof(digest))) return file_io;
    memcpy(output->data + output->length, digest, sizeof(digest));
    output->length += sizeof(digest);
    output->data[output->length] = 0;
    return file_ok;
}
#endif

int32_t doom_m5_try_list_dir(const struct doom_buffer *path,
                             struct doom_buffer *output) {
    const char *name = doom_m5_path(path);
    if (!name) return file_invalid;
    DIR *directory = opendir(name);
    if (!directory) return file_error(errno);
    const size_t start = output->length;
    enum file_status status = file_ok;
    for (;;) {
        errno = 0;
        struct dirent *entry = readdir(directory);
        if (!entry) {
            if (errno) status = file_error(errno);
            break;
        }
        const char *leaf = entry->d_name;
        if (strcmp(leaf, ".") == 0 || strcmp(leaf, "..") == 0) continue;
        size_t length = strlen(leaf);
        if (!valid_utf8((const unsigned char *)leaf, length)) {
            status = file_invalid;
            break;
        }
        struct stat info;
        if (fstatat(dirfd(directory), leaf, &info, AT_SYMLINK_NOFOLLOW) < 0) {
            status = file_error(errno);
            break;
        }
        if (length + 5 > max_bytes - output->length) {
            status = file_limit;
            break;
        }
        if (!reserve(output, output->length + length + 5)) {
            status = file_io;
            break;
        }
        unsigned char tag = S_ISREG(info.st_mode) ? 1 : S_ISDIR(info.st_mode) ? 2 : S_ISLNK(info.st_mode) ? 3 : 4;
        output->data[output->length++] = tag;
        for (unsigned i = 0; i < 4; ++i) {
            output->data[output->length++] = (unsigned char)((uint32_t)length >> (i * 8));
        }
        memcpy(output->data + output->length, leaf, length);
        output->length += length;
    }
    if (closedir(directory) < 0 && status == file_ok) status = file_error(errno);
    if (status != file_ok) output->length = start;
    if (output->data) output->data[output->length] = 0;
    return status;
}

#ifdef DOOM_SHA256
#if defined(__APPLE__)
typedef CC_SHA256_CTX *doom_digest;
#define digest_update(ctx, data, size) CC_SHA256_Update(ctx, data, (CC_LONG)(size))
#else
#include <openssl/evp.h>
typedef EVP_MD_CTX *doom_digest;
#define digest_update(ctx, data, size) EVP_DigestUpdate(ctx, data, size)
#endif

static enum file_status digest_file(doom_digest ctx, const char *name, int framed,
                                    size_t *remaining) {
    int fd;
    do { fd = open(name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK); } while (fd < 0 && errno == EINTR);
    if (fd < 0) return file_error(errno);
    struct stat info;
    enum file_status status = file_ok;
    if (fstat(fd, &info) < 0) status = file_error(errno);
    else if (!S_ISREG(info.st_mode) || info.st_size < 0) status = file_invalid;
    else if ((uint64_t)info.st_size > *remaining || (framed && info.st_size > max_bytes)) status = file_limit;
    if (status == file_ok) {
        size_t left = (size_t)info.st_size;
        *remaining -= left;
        if (framed) {
            unsigned char length[8];
            for (unsigned i = 0; i < 8; ++i) length[i] = (unsigned char)((uint64_t)left >> (8 * i));
            if (!digest_update(ctx, length, sizeof(length))) status = file_io;
        }
        unsigned char bytes[8192];
        while (status == file_ok) {
            size_t request = left < sizeof(bytes) ? left : sizeof(bytes);
            ssize_t count = read(fd, bytes, request ? request : 1);
            if (count < 0 && errno == EINTR) continue;
            if (count < 0) { status = file_error(errno); break; }
            if (!request || count == 0) {
                if (left != 0 || count != 0) status = file_io;
                break;
            }
            if (!digest_update(ctx, bytes, (size_t)count)) { status = file_io; break; }
            left -= (size_t)count;
        }
    }
    if (close(fd) < 0 && status == file_ok) status = file_error(errno);
    return status;
}

int32_t doom_m5_sha256_parts(const struct doom_buffer *input, struct doom_buffer *output) {
    if (output->length > max_bytes - 32) return file_limit;
#if defined(__APPLE__)
    CC_SHA256_CTX state;
    doom_digest ctx = &state;
    if (!CC_SHA256_Init(ctx)) return file_io;
#else
    doom_digest ctx = EVP_MD_CTX_new();
    if (!ctx) return file_io;
    if (!EVP_DigestInit_ex(ctx, EVP_sha256(), NULL)) {
        EVP_MD_CTX_free(ctx);
        return file_io;
    }
#endif
    size_t cursor = 0;
    size_t remaining = 16 * max_bytes;
    enum file_status status = file_ok;
    while (cursor < input->length && status == file_ok) {
        if (input->length - cursor < 5) { status = file_invalid; break; }
        unsigned tag = input->data[cursor++];
        uint32_t size = 0;
        for (unsigned i = 0; i < 4; ++i) size |= (uint32_t)input->data[cursor++] << (8 * i);
        if (size > input->length - cursor) { status = file_invalid; break; }
        const unsigned char *data = input->data + cursor;
        if (tag == 1) {
            if (!digest_update(ctx, data, size)) status = file_io;
        } else if ((tag == 2 || tag == 3) && size && size <= 4096 &&
                   !memchr(data, 0, size) && valid_utf8(data, size)) {
            char name[4097];
            memcpy(name, data, size);
            name[size] = 0;
            status = digest_file(ctx, name, tag == 3, &remaining);
        } else {
            status = file_invalid;
        }
        cursor += size;
    }
    unsigned char digest[32];
    if (status == file_ok) {
#if defined(__APPLE__)
        if (!CC_SHA256_Final(digest, ctx)) status = file_io;
#else
        if (!EVP_DigestFinal_ex(ctx, digest, NULL)) status = file_io;
#endif
    }
#if !defined(__APPLE__)
    EVP_MD_CTX_free(ctx);
#endif
    if (status == file_ok) {
        if (!reserve(output, output->length + sizeof(digest))) return file_io;
        memcpy(output->data + output->length, digest, sizeof(digest));
        output->length += sizeof(digest);
        output->data[output->length] = 0;
    }
    return status;
}
#endif

int32_t doom_m5_try_create_dir(const struct doom_buffer *path) {
    const char *name = doom_m5_path(path);
    if (!name) return file_invalid;
    return mkdir(name, 0777) == 0 ? file_ok : file_error(errno);
}
