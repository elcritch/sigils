#include "adapter.h"

EVP_PKEY *sigils_key(const unsigned char *data, long len) {
    const unsigned char *p = data;
    EVP_PKEY *key = d2i_AutoPrivateKey(NULL, &p, len);
    if (p != data + len) {
        EVP_PKEY_free(key);
        return NULL;
    }
    return key;
}

X509 *sigils_cert(const unsigned char *data, long len) {
    const unsigned char *p = data;
    X509 *cert = d2i_X509(NULL, &p, len);
    if (p != data + len) {
        X509_free(cert);
        return NULL;
    }
    return cert;
}

/* Chronos NoVerifyHost relaxes issuer trust, independently of peer identity. */
static int allow_unknown_issuer(int ok, X509_STORE_CTX *store) {
    if (ok) return 1;
    switch (X509_STORE_CTX_get_error(store)) {
    case X509_V_ERR_DEPTH_ZERO_SELF_SIGNED_CERT:
    case X509_V_ERR_SELF_SIGNED_CERT_IN_CHAIN:
    case X509_V_ERR_UNABLE_TO_GET_ISSUER_CERT_LOCALLY:
    case X509_V_ERR_UNABLE_TO_GET_ISSUER_CERT:
    case X509_V_ERR_UNABLE_TO_VERIFY_LEAF_SIGNATURE:
        return 1;
    default:
        return 0;
    }
}

int sigils_verify(SSL_CTX *ctx, const char *file, const char *dir,
                  int custom, int skip_issuer) {
    SSL_CTX_set_verify(ctx, SSL_VERIFY_PEER, skip_issuer ? allow_unknown_issuer : NULL);
    if (custom || skip_issuer) return 1;
    if (file || dir) return SSL_CTX_load_verify_locations(ctx, file, dir);
#if defined(__APPLE__)
    return SSL_CTX_load_verify_file(ctx, "/etc/ssl/cert.pem");
#elif defined(_WIN32) && OPENSSL_VERSION_NUMBER >= 0x30200000L
    return SSL_CTX_load_verify_store(ctx, "org.openssl.winstore:");
#else
    return SSL_CTX_set_default_verify_paths(ctx);
#endif
}

int sigils_options(SSL_CTX *ctx, int min, int max, int server, int prefer, long sessions) {
    if (!SSL_CTX_set_min_proto_version(ctx, min) ||
        !SSL_CTX_set_max_proto_version(ctx, max)) return 0;
    SSL_CTX_set_options(ctx, SSL_OP_NO_RENEGOTIATION |
        (prefer ? SSL_OP_CIPHER_SERVER_PREFERENCE : 0));
    if (server) {
        /* Use stateful TLS 1.3 tickets only when a cache was requested. */
        SSL_CTX_set_options(ctx, SSL_OP_NO_TICKET);
        if (!SSL_CTX_set_num_tickets(ctx, sessions > 0 ? 1 : 0)) return 0;
        if (sessions > 0) {
            static const unsigned char id[] = "sigils";
            if (!SSL_CTX_set_session_id_context(ctx, id, sizeof(id))) return 0;
            SSL_CTX_sess_set_cache_size(ctx, sessions);
        } else {
            SSL_CTX_set_session_cache_mode(ctx, SSL_SESS_CACHE_OFF);
        }
    }
    return 1;
}

static int choose_protocol(SSL *ssl, const unsigned char **out, unsigned char *len,
                           const unsigned char *in, unsigned int n, void *arg) {
    (void)ssl;
    /* The context owns [fail on mismatch, encoded size (2), ALPN list]. */
    unsigned char *protos = arg;
    unsigned int size = (protos[1] << 8) | protos[2];
    unsigned char *selected;
    if (SSL_select_next_proto(&selected, len, protos + 3, size, in, n) ==
        OPENSSL_NPN_NEGOTIATED) {
        *out = selected;
        return SSL_TLSEXT_ERR_OK;
    }
    return protos[0] ? SSL_TLSEXT_ERR_ALERT_FATAL : SSL_TLSEXT_ERR_NOACK;
}

int sigils_alpn(SSL_CTX *ctx, unsigned char *protos, int server) {
    if (server) SSL_CTX_set_alpn_select_cb(ctx, choose_protocol, protos);
    else if (SSL_CTX_set_alpn_protos(ctx, protos + 3, (protos[1] << 8) | protos[2]))
        return 0;
    return 1;
}

SSL *sigils_session(SSL_CTX *ctx, int server, const char *host, int ip) {
    SSL *s = SSL_new(ctx);
    if (!s) return NULL;
    BIO *in = BIO_new(BIO_s_mem()), *out = BIO_new(BIO_s_mem());
    if (!in || !out) {
        BIO_free(in);
        BIO_free(out);
        SSL_free(s);
        return NULL;
    }
    SSL_set_bio(s, in, out); /* SSL_free owns both from here. */
    if (server) SSL_set_accept_state(s);
    else SSL_set_connect_state(s);
    if (host) {
        SSL_set_hostflags(s, X509_CHECK_FLAG_NO_PARTIAL_WILDCARDS);
        if (ip ? !X509_VERIFY_PARAM_set1_ip_asc(SSL_get0_param(s), host)
               : (!SSL_set_tlsext_host_name(s, host) || !X509_VERIFY_PARAM_set1_host(SSL_get0_param(s), host, 0))) {
            SSL_free(s);
            return NULL;
        }
    }
    return s;
}
