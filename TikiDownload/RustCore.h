#ifndef TIKI_RUST_CORE_H
#define TIKI_RUST_CORE_H
#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
/* 0 success, -1 ordinary input/IO failure, -2 Rust panic or unavailable.
 * The caller owns all pointers, output buffers and the lifetime of callbacks. */
typedef int (*td_rust_progress)(void *, uint64_t, int);
int td_rust_extract(const char **paths, const char *root, const char *password,
                    td_rust_progress progress, void *context, char *error, size_t error_size);
int td_rust_append(const char *input, const char *output, uint64_t offset, uint64_t length,
                   td_rust_progress progress, void *context);
int td_rust_sha256(const void *data, size_t length, unsigned char *out);
int td_rust_sha256_file(const char *path, unsigned char *out);
void *td_rust_hash_new(int bits);
int td_rust_hash_update(void *state, const void *data, size_t length);
int td_rust_hash_finish(void *state, unsigned char *out);
void td_rust_hash_free(void *state);
#ifdef __cplusplus
}
#endif
#endif
