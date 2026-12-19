// Interface du moteur Rust (core/src/ffi.rs). À garder synchronisée à la main.
#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef struct LucarneIndex LucarneIndex;

int32_t lucarne_score(const uint8_t *q, size_t q_len, const uint8_t *name, size_t name_len);
const LucarneIndex *lucarne_index_new(const uint8_t *roots, size_t roots_len, const uint8_t *home, size_t home_len);
void lucarne_index_free(const LucarneIndex *index);
size_t lucarne_index_count(const LucarneIndex *index);
void lucarne_index_scan(const LucarneIndex *index, void *ctx, void (*done)(void *));
void lucarne_index_changed(const LucarneIndex *index, const uint8_t *paths, size_t len);
void lucarne_index_search(const LucarneIndex *index, const uint8_t *q, size_t q_len, size_t limit, uint8_t kind, void *ctx,
                          void (*each)(void *, const uint8_t *, size_t, bool, int32_t));
/// Type d'un fichier d'après son nom.
uint8_t lucarne_kind(const uint8_t *name, size_t len);
