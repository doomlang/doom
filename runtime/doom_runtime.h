#ifndef DOOM_RUNTIME_H
#define DOOM_RUNTIME_H

#include <stdint.h>

struct doom_buffer;
extern void doom_m5_set_args(int32_t, char **);
extern struct doom_buffer *doom_m5_arg(int32_t);
extern int32_t doom_m5_arg_count(void);
extern int32_t doom_m5_println(const char *);
extern int32_t doom_m5_append_literal(struct doom_buffer *, const char *);
extern int32_t doom_m5_print_bytes(const struct doom_buffer *);
extern int32_t doom_m5_sha256_parts(const struct doom_buffer *, struct doom_buffer *);
extern int32_t doom_m5_sha256(const struct doom_buffer *, struct doom_buffer *);
extern int64_t doom_m5_stream_open(const struct doom_buffer *, int32_t);
extern int32_t doom_m5_stream_status(int64_t);
extern int32_t doom_m5_stream_read(int64_t, int32_t, struct doom_buffer *);
extern int32_t doom_m5_stream_write(int64_t, const struct doom_buffer *, int32_t, int32_t);
extern void doom_m5_stream_drop(int64_t);
extern int32_t doom_m5_try_create_dir(const struct doom_buffer *);
extern int32_t doom_m5_try_list_dir(const struct doom_buffer *, struct doom_buffer *);
extern int32_t doom_m5_try_canonical_path(const struct doom_buffer *, struct doom_buffer *);
extern int32_t doom_m5_try_read_file(const struct doom_buffer *, int32_t, struct doom_buffer *);
extern int32_t doom_m5_try_replace_file(const struct doom_buffer *, const struct doom_buffer *);
extern int32_t doom_m5_try_write_file(const struct doom_buffer *, const struct doom_buffer *);
extern struct doom_buffer *doom_m5_new(void);
extern void doom_m5_drop(struct doom_buffer *);
extern int32_t doom_m5_push(struct doom_buffer *, int32_t);
extern int32_t doom_m5_word(struct doom_buffer *, int32_t);
extern int32_t doom_m5_set_word(struct doom_buffer *, int32_t, int32_t);
extern int32_t doom_m5_truncate(struct doom_buffer *, int32_t);
extern int32_t doom_m5_at(const struct doom_buffer *, int32_t);
extern int32_t doom_m5_len(const struct doom_buffer *);
extern const char *doom_m5_path(const struct doom_buffer *);
extern struct doom_buffer *doom_m5_canonical(const struct doom_buffer *);

#endif
