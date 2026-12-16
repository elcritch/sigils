#pragma once
#include <openssl/ssl.h>
#include <openssl/err.h>
#include <openssl/x509v3.h>
#if OPENSSL_VERSION_NUMBER < 0x30000000L || defined(LIBRESSL_VERSION_NUMBER)
#error "Sigils requires OpenSSL 3 or later for -d:chronosOpenSSL"
#endif

#ifdef __cplusplus
extern "C" {
#endif

#define sigils_context() SSL_CTX_new(TLS_method())
static inline const char *sigils_selected(SSL *ssl, unsigned int *len) {
    const unsigned char *data = NULL;
    SSL_get0_alpn_selected(ssl, &data, len);
    return (const char *)data;
}

EVP_PKEY *sigils_key(const unsigned char *, long);
X509 *sigils_cert(const unsigned char *, long);
int sigils_verify(SSL_CTX *, const char *, const char *, int, int);
int sigils_options(SSL_CTX *, int, int, int, int, long);
int sigils_alpn(SSL_CTX *, unsigned char *, int);
SSL *sigils_session(SSL_CTX *, int, const char *, int);
#define sigils_pem_end() (ERR_GET_REASON(ERR_peek_last_error()) == PEM_R_NO_START_LINE)

#ifdef __cplusplus
}
#endif
