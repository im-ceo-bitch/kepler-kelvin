#ifndef SPYDER_LIGHT_NODE_H
#define SPYDER_LIGHT_NODE_H
#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
/* Caller owns buffers. Inputs and output must not overlap. Returns required
 * byte count, writes only if capacity suffices; no NUL. -1 invalid boundary,
 * -2 panic. Parse JSON `ok` (positive byte count is not proof success).
 * TRUSTED INPUT MUST originate from the local OS, never a network response. */
intptr_t spyder_identitykit_verify_v1(const uint8_t *trusted, size_t trusted_len,
    const uint8_t *untrusted, size_t untrusted_len,
    uint8_t *output, size_t output_capacity);
#ifdef __cplusplus
}
#endif
#endif
