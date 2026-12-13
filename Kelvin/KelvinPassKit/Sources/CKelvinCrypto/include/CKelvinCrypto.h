#ifndef KELVIN_CRYPTO_H
#define KELVIN_CRYPTO_H
#include <stdint.h>
#include <stddef.h>
int kelvin_argon2_available(void);
int kelvin_pbkdf2(uint32_t iterations, const uint8_t *password, size_t password_len, const uint8_t *salt, size_t salt_len, uint8_t *out);
int kelvin_argon2id(uint32_t t, uint32_t m, uint32_t p, const uint8_t *password, size_t password_len, const uint8_t *salt, size_t salt_len, uint8_t *out);
#if defined(__linux__)
int kelvin_random(uint8_t *out, size_t len);
int kelvin_gcm_seal(const uint8_t *key, const uint8_t *nonce, const uint8_t *aad, size_t aad_len, const uint8_t *in, size_t len, uint8_t *out, uint8_t *tag);
int kelvin_gcm_open(const uint8_t *key, const uint8_t *nonce, const uint8_t *aad, size_t aad_len, const uint8_t *in, size_t len, uint8_t *out, const uint8_t *tag);
int kelvin_hmac_sha256(const uint8_t *key, size_t key_len, const uint8_t *data, size_t len, uint8_t *out);
#endif
void kelvin_clear(void *ptr, size_t len);
#endif
