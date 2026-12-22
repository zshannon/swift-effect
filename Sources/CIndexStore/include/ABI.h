#ifndef EFFECT_SWIFT_INDEXSTORE_ABI_H
#define EFFECT_SWIFT_INDEXSTORE_ABI_H

// The string type from llvm-project's clang/include/indexstore/indexstore.h.
// Functions are bound with dlsym from the selected toolchain's libIndexStore.
#include <stddef.h>

typedef struct {
    const char *data;
    size_t length;
} indexstore_string_ref_t;

#endif
