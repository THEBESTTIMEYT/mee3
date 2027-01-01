#ifndef CRYPTO_4S_H
#define CRYPTO_4S_H

#include <stddef.h>
#include <stdint.h>

/*
 * Decodes Beeper/Matrix 48-character Base58 Recovery Key (e.g., "EsTD ...")
 * Verifies prefix bytes [0x8B, 0x01] and XOR parity checksum.
 * Returns 1 on success and writes 32 raw bytes to out_key.
 */
int32_t crypto_4s_decode_recovery_key(
    const char *recovery_key_base58,
    uint8_t *out_key,
    size_t out_key_len
);

/*
 * Matrix 4S HKDF-SHA256 derivation wrapper (OpenSSL 3.x EVP_PKEY_HKDF).
 * IMPORTANT: Calls EVP_PKEY_CTX_set1_hkdf_salt BEFORE EVP_PKEY_CTX_set1_hkdf_key!
 */
int32_t crypto_4s_hkdf_sha256(
    const uint8_t *ikm, size_t ikm_len,
    const uint8_t *salt, size_t salt_len,
    const uint8_t *info, size_t info_len,
    uint8_t *out_okm, size_t out_okm_len
);

/*
 * Decrypts a Matrix m.secret_storage.v1.aes-hmac-sha2 secret (e.g., m.megolm_backup.v1).
 * Returns newly allocated UTF-8 plaintext (caller frees with crypto_4s_free_string) or NULL.
 */
char *crypto_4s_decrypt_secret(
    const uint8_t *raw_4s_key,
    const char *secret_name,
    const char *iv_b64,
    const char *ciphertext_b64,
    const char *mac_b64
);

/*
 * Decrypts a single m.megolm_backup.v1.curve25519-aes-sha2 session entry.
 * Returns newly allocated JSON string containing session_key or NULL.
 */
char *crypto_4s_decrypt_backup_session(
    const char *backup_private_key_b64,
    const char *ephemeral_public_key_b64,
    const char *ciphertext_b64,
    const char *mac_b64
);

/*
 * Same as crypto_4s_decrypt_backup_session, also writing a stage error code:
 * 0=ok, 1=null_arg, 2=priv_b64, 3=eph_b64, 4=ct_b64, 5=mac_b64,
 * 6=x25519_key, 7=x25519_derive, 8=hkdf, 9=params, 10=mac_mismatch, 11=aes_cbc.
 */
char *crypto_4s_decrypt_backup_session_diag(
    const char *backup_private_key_b64,
    const char *ephemeral_public_key_b64,
    const char *ciphertext_b64,
    const char *mac_b64,
    int32_t *out_stage
);

/*
 * Signs a canonical JSON UTF-8 message using a Base64-encoded 32-byte Ed25519 seed
 * (e.g., decrypted m.cross_signing.self_signing private key).
 * Writes newly allocated unpadded Base64 public key to *out_pubkey_b64 (if non-NULL)
 * and returns newly allocated unpadded Base64 64-byte signature, or NULL on error.
 * Caller frees both returned strings with crypto_4s_free_string.
 */
char *crypto_4s_ed25519_sign_b64(
    const char *seed_b64,
    const char *message,
    char **out_pubkey_b64
);

void crypto_4s_free_string(char *str);
void crypto_4s_free_bytes(uint8_t *buf);

/*
 * Decrypts a Matrix v2 encrypted attachment (AES-256-CTR + SHA-256 check).
 * Returns 1 on success and writes allocated buffer to *out_plaintext / *out_plaintext_len.
 * Caller frees *out_plaintext with crypto_4s_free_bytes.
 */
int32_t crypto_4s_decrypt_attachment(
    const uint8_t *ciphertext,
    size_t ciphertext_len,
    const char *key_b64url,
    const char *iv_b64,
    const char *expected_sha256_b64,
    uint8_t **out_plaintext,
    size_t *out_plaintext_len
);

/*
 * Encrypts a Matrix v2 attachment with random 256-bit AES-CTR key & 64-bit nonce IV.
 * Returns 1 on success. Caller frees outputs with crypto_4s_free_bytes / crypto_4s_free_string.
 */
int32_t crypto_4s_encrypt_attachment(
    const uint8_t *plaintext,
    size_t plaintext_len,
    uint8_t **out_ciphertext,
    size_t *out_ciphertext_len,
    char **out_key_b64url,
    char **out_iv_b64,
    char **out_sha256_b64
);

#endif /* CRYPTO_4S_H */
