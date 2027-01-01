#include "crypto_4s.h"

#include <openssl/crypto.h>
#include <openssl/evp.h>
#include <openssl/hmac.h>
#include <openssl/kdf.h>
#include <stdlib.h>
#include <string.h>

static const char *BASE58_ALPHABET = "123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz";

static int base58_char_value(char c) {
    const char *p = strchr(BASE58_ALPHABET, c);
    if (!p) {
        return -1;
    }
    return (int)(p - BASE58_ALPHABET);
}

static int b64_decode_raw(const char *input, uint8_t **out_buf, size_t *out_len) {
    if (!input || !out_buf || !out_len) {
        return 0;
    }
    size_t in_len = strlen(input);
    /* Strip whitespace & normalize URL-safe alphabet */
    char *padded = (char *)malloc(in_len + 5);
    if (!padded) {
        return 0;
    }
    size_t j = 0;
    for (size_t i = 0; i < in_len; i++) {
        char c = input[i];
        if (c == ' ' || c == '\n' || c == '\r' || c == '\t') {
            continue;
        }
        if (c == '-') c = '+';
        else if (c == '_') c = '/';
        padded[j++] = c;
    }
    while (j % 4 != 0) {
        padded[j++] = '=';
    }
    padded[j] = '\0';

    size_t max_out = (j / 4) * 3;
    uint8_t *buf = (uint8_t *)malloc(max_out + 1);
    if (!buf) {
        free(padded);
        return 0;
    }
    int decoded = EVP_DecodeBlock(buf, (const unsigned char *)padded, (int)j);
    free(padded);
    if (decoded < 0) {
        free(buf);
        return 0;
    }
    /* Compute exact padding from non-whitespace, non-padding character count */
    size_t pad_count = 0;
    size_t raw_len = strlen(input);
    size_t non_ws = 0;
    for (size_t i = 0; i < raw_len; i++) {
        char c = input[i];
        if (c != ' ' && c != '\n' && c != '\r' && c != '\t' && c != '=') {
            non_ws++;
        }
    }
    size_t mod = non_ws % 4;
    if (mod == 2) pad_count = 2;
    else if (mod == 3) pad_count = 1;

    if ((size_t)decoded < pad_count) {
        free(buf);
        return 0;
    }
    *out_buf = buf;
    *out_len = (size_t)decoded - pad_count;
    return 1;
}

int32_t crypto_4s_decode_recovery_key(
    const char *recovery_key_base58,
    uint8_t *out_key,
    size_t out_key_len
) {
    if (!recovery_key_base58 || !out_key || out_key_len < 32) {
        return 0;
    }

    uint8_t raw[64];
    memset(raw, 0, sizeof(raw));
    size_t raw_len = 0;

    for (const char *p = recovery_key_base58; *p != '\0'; p++) {
        if (*p == ' ' || *p == '\t' || *p == '\n' || *p == '\r') {
            continue;
        }
        int val = base58_char_value(*p);
        if (val < 0) {
            return 0;
        }
        int carry = val;
        for (size_t i = 0; i < raw_len; i++) {
            carry += 58 * raw[i];
            raw[i] = (uint8_t)(carry & 0xFF);
            carry >>= 8;
        }
        while (carry > 0) {
            if (raw_len >= sizeof(raw)) {
                return 0;
            }
            raw[raw_len++] = (uint8_t)(carry & 0xFF);
            carry >>= 8;
        }
    }

    /* Reverse little-endian buffer into big-endian bytes */
    uint8_t bytes[64];
    if (raw_len != 35) {
        return 0;
    }
    for (size_t i = 0; i < raw_len; i++) {
        bytes[i] = raw[raw_len - 1 - i];
    }

    /* Matrix spec: prefix [0x8B, 0x01] + 32-byte key + 1-byte XOR parity */
    if (bytes[0] != 0x8B || bytes[1] != 0x01) {
        return 0;
    }
    uint8_t parity = 0;
    for (size_t i = 0; i < 34; i++) {
        parity ^= bytes[i];
    }
    if (parity != bytes[34]) {
        return 0;
    }

    memcpy(out_key, bytes + 2, 32);
    return 1;
}

int32_t crypto_4s_hkdf_sha256(
    const uint8_t *ikm, size_t ikm_len,
    const uint8_t *salt, size_t salt_len,
    const uint8_t *info, size_t info_len,
    uint8_t *out_okm, size_t out_okm_len
) {
    if (!ikm || !out_okm || out_okm_len == 0) {
        return 0;
    }

    EVP_PKEY_CTX *pctx = EVP_PKEY_CTX_new_id(EVP_PKEY_HKDF, NULL);
    if (!pctx) {
        return 0;
    }

    int ok = 0;
    if (EVP_PKEY_derive_init(pctx) <= 0) {
        goto cleanup;
    }
    if (EVP_PKEY_CTX_set_hkdf_md(pctx, EVP_sha256()) <= 0) {
        goto cleanup;
    }

    /*
     * CRITICAL OpenSSL 1.1.1 / 3.x ordering requirement:
     * EVP_PKEY_CTX_set1_hkdf_salt MUST be called BEFORE EVP_PKEY_CTX_set1_hkdf_key
     * so OpenSSL does not clear or reset the key buffer during parameter setup.
     */
    static const uint8_t zero_salt[32] = {0};
    const uint8_t *actual_salt = (salt && salt_len > 0) ? salt : zero_salt;
    size_t actual_salt_len = (salt && salt_len > 0) ? salt_len : 32;

    if (EVP_PKEY_CTX_set1_hkdf_salt(pctx, actual_salt, (int)actual_salt_len) <= 0) {
        goto cleanup;
    }
    if (EVP_PKEY_CTX_set1_hkdf_key(pctx, ikm, (int)ikm_len) <= 0) {
        goto cleanup;
    }
    if (info && info_len > 0) {
        if (EVP_PKEY_CTX_add1_hkdf_info(pctx, info, (int)info_len) <= 0) {
            goto cleanup;
        }
    }

    size_t derived_len = out_okm_len;
    if (EVP_PKEY_derive(pctx, out_okm, &derived_len) <= 0) {
        goto cleanup;
    }
    ok = (derived_len == out_okm_len) ? 1 : 0;

cleanup:
    EVP_PKEY_CTX_free(pctx);
    return ok;
}

static int verify_hmac_and_decrypt_cipher(
    const EVP_CIPHER *cipher,
    size_t required_mac_len,
    int mac_empty_string_primary,
    const uint8_t *aes_key,
    const uint8_t *mac_key,
    const uint8_t *iv, size_t iv_len,
    const uint8_t *ciphertext, size_t ct_len,
    const uint8_t *expected_mac, size_t expected_mac_len,
    char **out_plaintext,
    int32_t *out_stage
) {
    if (!cipher || iv_len != 16 || expected_mac_len != required_mac_len || required_mac_len > 32 || !out_plaintext) {
        if (out_stage) *out_stage = 9;
        return 0;
    }

    unsigned char computed_mac[32];
    unsigned int computed_len = 0;
    int mac_ok = 0;

    if (mac_empty_string_primary) {
        /*
         * Official Matrix m.megolm_backup.v1.curve25519-aes-sha2 quirk (libolm/vodozemac):
         * HMAC-SHA-256 is computed over the empty string "" rather than the ciphertext bytes.
         */
        if (HMAC(EVP_sha256(), mac_key, 32, (const unsigned char *)"", 0, computed_mac, &computed_len) &&
            computed_len >= required_mac_len &&
            CRYPTO_memcmp(computed_mac, expected_mac, required_mac_len) == 0) {
            mac_ok = 1;
        } else {
            /* Fallback in case a newer implementation computes HMAC over raw ciphertext (MSC4048). */
            computed_len = 0;
            if (HMAC(EVP_sha256(), mac_key, 32, ciphertext, ct_len, computed_mac, &computed_len) &&
                computed_len >= required_mac_len &&
                CRYPTO_memcmp(computed_mac, expected_mac, required_mac_len) == 0) {
                mac_ok = 1;
            }
        }
    } else {
        if (HMAC(EVP_sha256(), mac_key, 32, ciphertext, ct_len, computed_mac, &computed_len) &&
            computed_len >= required_mac_len &&
            CRYPTO_memcmp(computed_mac, expected_mac, required_mac_len) == 0) {
            mac_ok = 1;
        }
    }

    if (!mac_ok) {
        if (out_stage) *out_stage = 10;
        return 0;
    }

    EVP_CIPHER_CTX *ctx = EVP_CIPHER_CTX_new();
    if (!ctx) {
        if (out_stage) *out_stage = 11;
        return 0;
    }

    uint8_t *plain = (uint8_t *)malloc(ct_len + 32);
    if (!plain) {
        EVP_CIPHER_CTX_free(ctx);
        if (out_stage) *out_stage = 11;
        return 0;
    }

    int len1 = 0;
    int len2 = 0;
    int ok = 0;
    if (EVP_DecryptInit_ex(ctx, cipher, NULL, aes_key, iv) == 1 &&
        EVP_DecryptUpdate(ctx, plain, &len1, ciphertext, (int)ct_len) == 1 &&
        EVP_DecryptFinal_ex(ctx, plain + len1, &len2) == 1) {
        plain[len1 + len2] = '\0';
        *out_plaintext = (char *)plain;
        ok = 1;
        if (out_stage) *out_stage = 0;
    } else {
        free(plain);
        if (out_stage) *out_stage = 11;
    }

    EVP_CIPHER_CTX_free(ctx);
    return ok;
}

char *crypto_4s_decrypt_secret(
    const uint8_t *raw_4s_key,
    const char *secret_name,
    const char *iv_b64,
    const char *ciphertext_b64,
    const char *mac_b64
) {
    if (!raw_4s_key || !secret_name || !iv_b64 || !ciphertext_b64 || !mac_b64) {
        return NULL;
    }

    uint8_t okm[64];
    if (!crypto_4s_hkdf_sha256(
            raw_4s_key, 32,
            NULL, 0,
            (const uint8_t *)secret_name, strlen(secret_name),
            okm, sizeof(okm))) {
        return NULL;
    }

    const uint8_t *aes_key = okm;
    const uint8_t *mac_key = okm + 32;

    uint8_t *iv = NULL, *ct = NULL, *mac = NULL;
    size_t iv_len = 0, ct_len = 0, mac_len = 0;
    char *plaintext = NULL;

    if (b64_decode_raw(iv_b64, &iv, &iv_len) &&
        b64_decode_raw(ciphertext_b64, &ct, &ct_len) &&
        b64_decode_raw(mac_b64, &mac, &mac_len)) {
        /* Matrix m.secret_storage.v1.aes-hmac-sha2: AES-256-CTR + 32-byte HMAC-SHA-256 over ciphertext */
        verify_hmac_and_decrypt_cipher(
            EVP_aes_256_ctr(),
            32,
            0,
            aes_key, mac_key,
            iv, iv_len,
            ct, ct_len,
            mac, mac_len,
            &plaintext,
            NULL
        );
    }

    OPENSSL_cleanse(okm, sizeof(okm));
    free(iv);
    free(ct);
    free(mac);
    return plaintext;
}

char *crypto_4s_decrypt_backup_session_diag(
    const char *backup_private_key_b64,
    const char *ephemeral_public_key_b64,
    const char *ciphertext_b64,
    const char *mac_b64,
    int32_t *out_stage
) {
    if (out_stage) *out_stage = 1;
    if (!backup_private_key_b64 || !ephemeral_public_key_b64 || !ciphertext_b64 || !mac_b64) {
        return NULL;
    }

    uint8_t *priv_raw = NULL, *eph_raw = NULL, *ct = NULL, *mac = NULL;
    size_t priv_len = 0, eph_len = 0, ct_len = 0, mac_len = 0;
    char *plaintext = NULL;

    if (!b64_decode_raw(backup_private_key_b64, &priv_raw, &priv_len) || priv_len != 32) {
        if (out_stage) *out_stage = 2;
        goto cleanup;
    }
    if (!b64_decode_raw(ephemeral_public_key_b64, &eph_raw, &eph_len) || eph_len != 32) {
        if (out_stage) *out_stage = 3;
        goto cleanup;
    }
    if (!b64_decode_raw(ciphertext_b64, &ct, &ct_len)) {
        if (out_stage) *out_stage = 4;
        goto cleanup;
    }
    if (!b64_decode_raw(mac_b64, &mac, &mac_len) || mac_len != 8) {
        if (out_stage) *out_stage = 5;
        goto cleanup;
    }

    /* Perform X25519 Diffie-Hellman key agreement via OpenSSL 3.x EVP_PKEY */
    EVP_PKEY *priv_pkey = EVP_PKEY_new_raw_private_key(EVP_PKEY_X25519, NULL, priv_raw, 32);
    EVP_PKEY *peer_pkey = EVP_PKEY_new_raw_public_key(EVP_PKEY_X25519, NULL, eph_raw, 32);
    if (!priv_pkey || !peer_pkey) {
        EVP_PKEY_free(priv_pkey);
        EVP_PKEY_free(peer_pkey);
        if (out_stage) *out_stage = 6;
        goto cleanup;
    }

    EVP_PKEY_CTX *dh_ctx = EVP_PKEY_CTX_new(priv_pkey, NULL);
    uint8_t shared_secret[32];
    size_t shared_len = sizeof(shared_secret);
    int dh_ok = 0;
    if (dh_ctx &&
        EVP_PKEY_derive_init(dh_ctx) > 0 &&
        EVP_PKEY_derive_set_peer(dh_ctx, peer_pkey) > 0 &&
        EVP_PKEY_derive(dh_ctx, shared_secret, &shared_len) > 0 &&
        shared_len == 32) {
        dh_ok = 1;
    }
    EVP_PKEY_CTX_free(dh_ctx);
    EVP_PKEY_free(priv_pkey);
    EVP_PKEY_free(peer_pkey);

    if (!dh_ok) {
        if (out_stage) *out_stage = 7;
        goto cleanup;
    }

    /* Derive 80 bytes: 32-byte AES key + 32-byte HMAC key + 16-byte IV */
    uint8_t okm[80];
    if (crypto_4s_hkdf_sha256(shared_secret, 32, NULL, 0, NULL, 0, okm, sizeof(okm))) {
        /* Matrix m.megolm_backup.v1.curve25519-aes-sha2: AES-256-CBC (PKCS#7) + first 8 bytes of HMAC-SHA-256("") */
        verify_hmac_and_decrypt_cipher(
            EVP_aes_256_cbc(),
            8,
            1,
            okm,        /* AES-256-CBC key */
            okm + 32,   /* HMAC-SHA256 key */
            okm + 64,   /* IV (16 bytes)   */
            16,
            ct, ct_len,
            mac, mac_len,
            &plaintext,
            out_stage
        );
    } else if (out_stage) {
        *out_stage = 8;
    }

    OPENSSL_cleanse(shared_secret, sizeof(shared_secret));
    OPENSSL_cleanse(okm, sizeof(okm));

cleanup:
    free(priv_raw);
    free(eph_raw);
    free(ct);
    free(mac);
    return plaintext;
}

char *crypto_4s_decrypt_backup_session(
    const char *backup_private_key_b64,
    const char *ephemeral_public_key_b64,
    const char *ciphertext_b64,
    const char *mac_b64
) {
    return crypto_4s_decrypt_backup_session_diag(
        backup_private_key_b64,
        ephemeral_public_key_b64,
        ciphertext_b64,
        mac_b64,
        NULL
    );
}

static char *b64_encode_unpadded(const uint8_t *in_buf, size_t in_len) {
    if (!in_buf || in_len == 0) {
        return NULL;
    }
    size_t max_len = ((in_len + 2) / 3) * 4;
    char *out = (char *)malloc(max_len + 1);
    if (!out) {
        return NULL;
    }
    int encoded = EVP_EncodeBlock((unsigned char *)out, in_buf, (int)in_len);
    if (encoded < 0) {
        free(out);
        return NULL;
    }
    while (encoded > 0 && out[encoded - 1] == '=') {
        encoded--;
    }
    out[encoded] = '\0';
    return out;
}

char *crypto_4s_ed25519_sign_b64(
    const char *seed_b64,
    const char *message,
    char **out_pubkey_b64
) {
    if (out_pubkey_b64) {
        *out_pubkey_b64 = NULL;
    }
    if (!seed_b64 || !message) {
        return NULL;
    }

    uint8_t *seed_raw = NULL;
    size_t seed_len = 0;
    if (!b64_decode_raw(seed_b64, &seed_raw, &seed_len) || (seed_len != 32 && seed_len != 64)) {
        if (seed_raw) {
            OPENSSL_cleanse(seed_raw, seed_len);
        }
        free(seed_raw);
        return NULL;
    }

    EVP_PKEY *pkey = EVP_PKEY_new_raw_private_key(EVP_PKEY_ED25519, NULL, seed_raw, 32);
    OPENSSL_cleanse(seed_raw, seed_len);
    free(seed_raw);
    if (!pkey) {
        return NULL;
    }

    char *sig_b64 = NULL;
    char *pub_b64 = NULL;
    EVP_MD_CTX *mdctx = NULL;

    uint8_t pub_raw[32];
    size_t pub_len = sizeof(pub_raw);
    if (EVP_PKEY_get_raw_public_key(pkey, pub_raw, &pub_len) != 1 || pub_len != 32) {
        goto cleanup;
    }
    pub_b64 = b64_encode_unpadded(pub_raw, 32);
    if (!pub_b64) {
        goto cleanup;
    }

    mdctx = EVP_MD_CTX_new();
    if (!mdctx) {
        goto cleanup;
    }

    size_t msg_len = strlen(message);
    uint8_t sig_raw[64];
    size_t sig_len = sizeof(sig_raw);
    if (EVP_DigestSignInit(mdctx, NULL, NULL, NULL, pkey) == 1 &&
        EVP_DigestSign(mdctx, sig_raw, &sig_len, (const unsigned char *)message, msg_len) == 1 &&
        sig_len == 64) {
        sig_b64 = b64_encode_unpadded(sig_raw, 64);
    }

cleanup:
    if (mdctx) {
        EVP_MD_CTX_free(mdctx);
    }
    EVP_PKEY_free(pkey);
    if (sig_b64) {
        if (out_pubkey_b64) {
            *out_pubkey_b64 = pub_b64;
        } else {
            free(pub_b64);
        }
    } else {
        free(pub_b64);
    }
    return sig_b64;
}

void crypto_4s_free_string(char *str) {
    if (str) {
        free(str);
    }
}
