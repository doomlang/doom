#define _XOPEN_SOURCE 700
#include <stdint.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>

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
