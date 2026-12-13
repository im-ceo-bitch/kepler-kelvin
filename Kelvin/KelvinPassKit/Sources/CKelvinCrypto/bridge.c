#include "CKelvinCrypto.h"
#include <limits.h>
#include <string.h>
#if defined(__APPLE__)
#include <CommonCrypto/CommonCryptoError.h>
#include <CommonCrypto/CommonKeyDerivation.h>
#if __has_include("argon2.h")
#include "argon2.h"
#define KELVIN_HAS_ARGON2 1
#endif
#else
#include <dlfcn.h>
#include <openssl/evp.h>
#endif
void kelvin_clear(void *ptr, size_t len) {
    volatile unsigned char *p = (volatile unsigned char *)ptr;
    while (len--) *p++ = 0;
}
int kelvin_argon2_available(void) {
#if defined(KELVIN_HAS_ARGON2)
    return 1;
#elif defined(__linux__)
    void *lib = dlopen("libargon2.so.1", RTLD_NOW | RTLD_LOCAL);
    if (!lib) return 0;
    int ok = dlsym(lib, "argon2id_hash_raw") != NULL; dlclose(lib); return ok;
#else
    return 0;
#endif
}
int kelvin_argon2id(uint32_t t, uint32_t m, uint32_t p, const uint8_t *password, size_t password_len, const uint8_t *salt, size_t salt_len, uint8_t *out) {
#if defined(KELVIN_HAS_ARGON2)
    return argon2id_hash_raw(t, m, p, password, password_len, salt, salt_len, out, 32);
#elif defined(__linux__)
    typedef int (*hash_fn)(uint32_t,uint32_t,uint32_t,const void*,size_t,const void*,size_t,void*,size_t);
    void *lib = dlopen("libargon2.so.1", RTLD_NOW | RTLD_LOCAL);
    if (!lib) return -1;
    hash_fn hash = (hash_fn)dlsym(lib, "argon2id_hash_raw");
    int result = hash ? hash(t,m,p,password,password_len,salt,salt_len,out,32) : -1;
    dlclose(lib); return result;
#else
    return -1;
#endif
}
int kelvin_pbkdf2(uint32_t iterations, const uint8_t *password, size_t password_len, const uint8_t *salt, size_t salt_len, uint8_t *out) {
#if defined(__APPLE__)
    return CCKeyDerivationPBKDF(kCCPBKDF2, (const char *)password, password_len, salt, salt_len, kCCPRFHmacAlgSHA256, iterations, out, 32) == kCCSuccess;
#else
    if (password_len > INT_MAX || salt_len > INT_MAX || iterations > INT_MAX) return 0;
    return PKCS5_PBKDF2_HMAC((const char *)password, (int)password_len, salt, (int)salt_len, (int)iterations, EVP_sha256(), 32, out) == 1;
#endif
}
#if defined(__linux__)
#include <openssl/evp.h>
#include <openssl/rand.h>
#include <openssl/hmac.h>
int kelvin_random(uint8_t *out, size_t len) { return len <= INT_MAX && RAND_bytes(out, (int)len) == 1; }
int kelvin_gcm_seal(const uint8_t *key, const uint8_t *nonce, const uint8_t *aad, size_t aad_len, const uint8_t *in, size_t len, uint8_t *out, uint8_t *tag) {
    if (aad_len > INT_MAX || len > INT_MAX || !len) return 0;
    EVP_CIPHER_CTX *ctx = EVP_CIPHER_CTX_new();
    if (!ctx) return 0;
    int n=0, written=0, final=0; unsigned char tail[16];
    int ok = EVP_EncryptInit_ex(ctx, EVP_aes_256_gcm(), NULL, NULL, NULL) == 1 &&
        EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_GCM_SET_IVLEN, 12, NULL) == 1 &&
        EVP_EncryptInit_ex(ctx, NULL, NULL, key, nonce) == 1 &&
        (!aad_len || EVP_EncryptUpdate(ctx, NULL, &n, aad, (int)aad_len) == 1) &&
        EVP_EncryptUpdate(ctx, out, &written, in, (int)len) == 1 && written == (int)len &&
        EVP_EncryptFinal_ex(ctx, tail, &final) == 1 && final == 0 &&
        EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_GCM_GET_TAG, 16, tag) == 1;
    EVP_CIPHER_CTX_free(ctx); kelvin_clear(tail, sizeof(tail));
    if (!ok) { kelvin_clear(out, len); kelvin_clear(tag, 16); } return ok;
}
int kelvin_gcm_open(const uint8_t *key, const uint8_t *nonce, const uint8_t *aad, size_t aad_len, const uint8_t *in, size_t len, uint8_t *out, const uint8_t *tag) {
    if (aad_len > INT_MAX || len > INT_MAX || !len) return 0;
    EVP_CIPHER_CTX *ctx = EVP_CIPHER_CTX_new();
    if (!ctx) return 0;
    int n=0, written=0, final=0; unsigned char tail[16];
    int ok = EVP_DecryptInit_ex(ctx, EVP_aes_256_gcm(), NULL, NULL, NULL) == 1 &&
        EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_GCM_SET_IVLEN, 12, NULL) == 1 &&
        EVP_DecryptInit_ex(ctx, NULL, NULL, key, nonce) == 1 &&
        (!aad_len || EVP_DecryptUpdate(ctx, NULL, &n, aad, (int)aad_len) == 1) &&
        EVP_DecryptUpdate(ctx, out, &written, in, (int)len) == 1 && written == (int)len &&
        EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_GCM_SET_TAG, 16, (void *)tag) == 1 &&
        EVP_DecryptFinal_ex(ctx, tail, &final) == 1 && final == 0;
    EVP_CIPHER_CTX_free(ctx); kelvin_clear(tail, sizeof(tail));
    if (!ok) kelvin_clear(out, len); return ok;
}
int kelvin_hmac_sha256(const uint8_t *key, size_t key_len, const uint8_t *data, size_t len, uint8_t *out) {
    unsigned int n=0;
    return key_len <= INT_MAX && HMAC(EVP_sha256(), key, (int)key_len, data, len, out, &n) != NULL && n == 32;
}
#endif
