/* Linux-only test shim for Apple crypto API shapes. Not linked into Kelvin. */
#include <openssl/evp.h>
#include <openssl/hmac.h>
#include <openssl/rand.h>
#include <openssl/sha.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
int32_t kid_rand(uint8_t *out, int n) { return RAND_bytes(out,n)==1 ? 0 : -1; }
int32_t kid_pbkdf(const char *p,int pn,const uint8_t *s,int sn,int rounds,uint8_t *out,int n) {return PKCS5_PBKDF2_HMAC(p,pn,s,sn,rounds,EVP_sha256(),n,out)==1?0:-1;}
void kid_sha(const uint8_t *p,int n,uint8_t *out){SHA256(p,n,out);}
void kid_hmac(const uint8_t *k,int kn,const uint8_t *p,int pn,uint8_t *out){unsigned int n=0;HMAC(EVP_sha256(),k,kn,p,pn,out,&n);}
int32_t kid_gcm(int enc,const uint8_t *key,const uint8_t *nonce,const uint8_t *aad,int an,const uint8_t *in,int n,uint8_t *out,uint8_t *tag){
 EVP_CIPHER_CTX *ctx=EVP_CIPHER_CTX_new(); if(!ctx)return -1;int z=0,total=0,ok=0;
 if(EVP_CipherInit_ex(ctx,EVP_aes_256_gcm(),NULL,NULL,NULL,enc)!=1)goto done;
 if(EVP_CIPHER_CTX_ctrl(ctx,EVP_CTRL_GCM_SET_IVLEN,12,NULL)!=1)goto done;
 if(EVP_CipherInit_ex(ctx,NULL,NULL,key,nonce,enc)!=1)goto done;
 if(an&&EVP_CipherUpdate(ctx,NULL,&z,aad,an)!=1)goto done;
 if(n&&EVP_CipherUpdate(ctx,out,&z,in,n)!=1)goto done;total=n?z:0;
 if(!enc&&EVP_CIPHER_CTX_ctrl(ctx,EVP_CTRL_GCM_SET_TAG,16,tag)!=1)goto done;
 if(EVP_CipherFinal_ex(ctx,out+total,&z)!=1)goto done;
 if(enc&&EVP_CIPHER_CTX_ctrl(ctx,EVP_CTRL_GCM_GET_TAG,16,tag)!=1)goto done;
 ok=1;
 done:EVP_CIPHER_CTX_free(ctx);return ok?0:-1;
}
