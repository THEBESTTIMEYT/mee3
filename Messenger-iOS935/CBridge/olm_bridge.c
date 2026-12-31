#include "olm_bridge.h"

#include <olm/olm.h>
#include <openssl/rand.h>
#include <stdlib.h>
#include <string.h>

static void fill_random(void *buf, size_t len) {
    if (len > 0) {
        RAND_bytes((unsigned char *)buf, (int)len);
    }
}

/* ---- Account ---- */
void *olm_bridge_account_create(void) {
    void *mem = malloc(olm_account_size());
    if (!mem) {
        return NULL;
    }
    OlmAccount *acct = olm_account(mem);
    size_t rand_len = olm_create_account_random_length(acct);
    void *rand_buf = malloc(rand_len > 0 ? rand_len : 1);
    if (!rand_buf) {
        free(mem);
        return NULL;
    }
    fill_random(rand_buf, rand_len);
    size_t res = olm_create_account(acct, rand_buf, rand_len);
    free(rand_buf);
    if (res == olm_error()) {
        free(mem);
        return NULL;
    }
    return acct;
}

void *olm_bridge_account_unpickle(const char *pickle_b64, const char *passphrase) {
    if (!pickle_b64 || !passphrase) {
        return NULL;
    }
    void *mem = malloc(olm_account_size());
    if (!mem) {
        return NULL;
    }
    OlmAccount *acct = olm_account(mem);
    size_t pickle_len = strlen(pickle_b64);
    char *mutable_pickle = (char *)malloc(pickle_len + 1);
    if (!mutable_pickle) {
        free(mem);
        return NULL;
    }
    memcpy(mutable_pickle, pickle_b64, pickle_len + 1);
    size_t res = olm_unpickle_account(acct, passphrase, strlen(passphrase), mutable_pickle, pickle_len);
    free(mutable_pickle);
    if (res == olm_error()) {
        free(mem);
        return NULL;
    }
    return acct;
}

char *olm_bridge_account_pickle(void *account_handle, const char *passphrase) {
    if (!account_handle || !passphrase) {
        return NULL;
    }
    OlmAccount *acct = (OlmAccount *)account_handle;
    size_t len = olm_pickle_account_length(acct);
    char *buf = (char *)malloc(len + 1);
    if (!buf) {
        return NULL;
    }
    size_t res = olm_pickle_account(acct, passphrase, strlen(passphrase), buf, len);
    if (res == olm_error()) {
        free(buf);
        return NULL;
    }
    buf[res] = '\0';
    return buf;
}

void olm_bridge_account_free(void *account_handle) {
    if (!account_handle) {
        return;
    }
    olm_clear_account((OlmAccount *)account_handle);
    free(account_handle);
}

char *olm_bridge_account_identity_keys(void *account_handle) {
    if (!account_handle) {
        return NULL;
    }
    OlmAccount *acct = (OlmAccount *)account_handle;
    size_t len = olm_account_identity_keys_length(acct);
    char *buf = (char *)malloc(len + 1);
    if (!buf) {
        return NULL;
    }
    size_t res = olm_account_identity_keys(acct, buf, len);
    if (res == olm_error()) {
        free(buf);
        return NULL;
    }
    buf[res] = '\0';
    return buf;
}

void olm_bridge_account_generate_otks(void *account_handle, int32_t count) {
    if (!account_handle || count <= 0) {
        return;
    }
    OlmAccount *acct = (OlmAccount *)account_handle;
    size_t rand_len = olm_account_generate_one_time_keys_random_length(acct, (size_t)count);
    void *rand_buf = malloc(rand_len > 0 ? rand_len : 1);
    if (!rand_buf) {
        return;
    }
    fill_random(rand_buf, rand_len);
    olm_account_generate_one_time_keys(acct, (size_t)count, rand_buf, rand_len);
    free(rand_buf);
}

char *olm_bridge_account_one_time_keys(void *account_handle) {
    if (!account_handle) {
        return NULL;
    }
    OlmAccount *acct = (OlmAccount *)account_handle;
    size_t len = olm_account_one_time_keys_length(acct);
    char *buf = (char *)malloc(len + 1);
    if (!buf) {
        return NULL;
    }
    size_t res = olm_account_one_time_keys(acct, buf, len);
    if (res == olm_error()) {
        free(buf);
        return NULL;
    }
    buf[res] = '\0';
    return buf;
}

void olm_bridge_account_mark_keys_published(void *account_handle) {
    if (!account_handle) {
        return;
    }
    olm_account_mark_keys_as_published((OlmAccount *)account_handle);
}

char *olm_bridge_account_sign(void *account_handle, const char *message) {
    if (!account_handle || !message) {
        return NULL;
    }
    OlmAccount *acct = (OlmAccount *)account_handle;
    size_t sig_len = olm_account_signature_length(acct);
    char *sig_buf = (char *)malloc(sig_len + 1);
    if (!sig_buf) {
        return NULL;
    }
    size_t res = olm_account_sign(acct, message, strlen(message), sig_buf, sig_len);
    if (res == olm_error()) {
        free(sig_buf);
        return NULL;
    }
    sig_buf[res] = '\0';
    return sig_buf;
}

/* ---- 1-to-1 Olm Sessions ---- */
void *olm_bridge_create_outbound_session(
    void *account_handle,
    const char *their_identity_key,
    const char *their_one_time_key
) {
    if (!account_handle || !their_identity_key || !their_one_time_key) {
        return NULL;
    }
    OlmAccount *acct = (OlmAccount *)account_handle;
    void *mem = malloc(olm_session_size());
    if (!mem) {
        return NULL;
    }
    OlmSession *sess = olm_session(mem);
    size_t rand_len = olm_create_outbound_session_random_length(sess);
    void *rand_buf = malloc(rand_len > 0 ? rand_len : 1);
    if (!rand_buf) {
        free(mem);
        return NULL;
    }
    fill_random(rand_buf, rand_len);

    size_t res = olm_create_outbound_session(
        sess,
        acct,
        their_identity_key, strlen(their_identity_key),
        their_one_time_key, strlen(their_one_time_key),
        rand_buf, rand_len
    );
    free(rand_buf);
    if (res == olm_error()) {
        free(mem);
        return NULL;
    }
    return sess;
}

void olm_bridge_olm_session_free(void *session_handle) {
    if (!session_handle) {
        return;
    }
    olm_clear_session((OlmSession *)session_handle);
    free(session_handle);
}

char *olm_bridge_encrypt_olm(
    void *session_handle,
    const char *plaintext,
    int32_t *out_message_type
) {
    if (!session_handle || !plaintext || !out_message_type) {
        return NULL;
    }
    OlmSession *sess = (OlmSession *)session_handle;
    size_t msg_type = olm_encrypt_message_type(sess);
    size_t pt_len = strlen(plaintext);
    size_t out_len = olm_encrypt_message_length(sess, pt_len);
    size_t rand_len = olm_encrypt_random_length(sess);

    char *out_buf = (char *)malloc(out_len + 1);
    void *rand_buf = malloc(rand_len > 0 ? rand_len : 1);
    if (!out_buf || !rand_buf) {
        free(out_buf);
        free(rand_buf);
        return NULL;
    }
    fill_random(rand_buf, rand_len);

    size_t res = olm_encrypt(sess, plaintext, pt_len, rand_buf, rand_len, out_buf, out_len);
    free(rand_buf);
    if (res == olm_error()) {
        free(out_buf);
        return NULL;
    }
    out_buf[res] = '\0';
    *out_message_type = (int32_t)msg_type;
    return out_buf;
}

char *olm_bridge_decrypt_olm(
    void *account_handle,
    const char *their_identity_key,
    int32_t message_type,
    const char *ciphertext
) {
    if (!account_handle || !their_identity_key || !ciphertext) {
        return NULL;
    }
    OlmAccount *acct = (OlmAccount *)account_handle;
    void *mem = malloc(olm_session_size());
    if (!mem) {
        return NULL;
    }
    OlmSession *sess = olm_session(mem);

    size_t ct_len = strlen(ciphertext);
    char *ct_copy = (char *)malloc(ct_len + 1);
    if (!ct_copy) {
        free(mem);
        return NULL;
    }
    memcpy(ct_copy, ciphertext, ct_len + 1);

    size_t create_res = olm_create_inbound_session_from(
        sess,
        acct,
        their_identity_key, strlen(their_identity_key),
        ct_copy, ct_len
    );
    free(ct_copy);
    if (create_res == olm_error()) {
        olm_clear_session(sess);
        free(mem);
        return NULL;
    }

    olm_remove_one_time_keys(acct, sess);

    char *ct_copy2 = (char *)malloc(ct_len + 1);
    char *ct_copy3 = (char *)malloc(ct_len + 1);
    if (!ct_copy2 || !ct_copy3) {
        free(ct_copy2);
        free(ct_copy3);
        olm_clear_session(sess);
        free(mem);
        return NULL;
    }
    memcpy(ct_copy2, ciphertext, ct_len + 1);
    memcpy(ct_copy3, ciphertext, ct_len + 1);

    size_t max_pt = olm_decrypt_max_plaintext_length(sess, (size_t)message_type, ct_copy2, ct_len);
    free(ct_copy2);
    if (max_pt == olm_error()) {
        free(ct_copy3);
        olm_clear_session(sess);
        free(mem);
        return NULL;
    }

    char *pt_buf = (char *)malloc(max_pt + 1);
    if (!pt_buf) {
        free(ct_copy3);
        olm_clear_session(sess);
        free(mem);
        return NULL;
    }

    size_t pt_len = olm_decrypt(sess, (size_t)message_type, ct_copy3, ct_len, pt_buf, max_pt);
    free(ct_copy3);
    olm_clear_session(sess);
    free(mem);

    if (pt_len == olm_error()) {
        free(pt_buf);
        return NULL;
    }
    pt_buf[pt_len] = '\0';
    return pt_buf;
}

/* ---- Megolm Outbound Group Session ---- */
void *olm_bridge_outbound_group_create(void) {
    void *mem = malloc(olm_outbound_group_session_size());
    if (!mem) {
        return NULL;
    }
    OlmOutboundGroupSession *sess = olm_outbound_group_session(mem);
    size_t rand_len = olm_init_outbound_group_session_random_length(sess);
    void *rand_buf = malloc(rand_len > 0 ? rand_len : 1);
    if (!rand_buf) {
        free(mem);
        return NULL;
    }
    fill_random(rand_buf, rand_len);
    size_t res = olm_init_outbound_group_session(sess, rand_buf, rand_len);
    free(rand_buf);
    if (res == olm_error()) {
        free(mem);
        return NULL;
    }
    return sess;
}

void olm_bridge_outbound_group_free(void *group_handle) {
    if (!group_handle) {
        return;
    }
    olm_clear_outbound_group_session((OlmOutboundGroupSession *)group_handle);
    free(group_handle);
}

char *olm_bridge_outbound_group_id(void *group_handle) {
    if (!group_handle) {
        return NULL;
    }
    OlmOutboundGroupSession *sess = (OlmOutboundGroupSession *)group_handle;
    size_t len = olm_outbound_group_session_id_length(sess);
    char *buf = (char *)malloc(len + 1);
    if (!buf) {
        return NULL;
    }
    size_t res = olm_outbound_group_session_id(sess, (uint8_t *)buf, len);
    if (res == olm_error()) {
        free(buf);
        return NULL;
    }
    buf[res] = '\0';
    return buf;
}

char *olm_bridge_outbound_group_key(void *group_handle) {
    if (!group_handle) {
        return NULL;
    }
    OlmOutboundGroupSession *sess = (OlmOutboundGroupSession *)group_handle;
    size_t len = olm_outbound_group_session_key_length(sess);
    char *buf = (char *)malloc(len + 1);
    if (!buf) {
        return NULL;
    }
    size_t res = olm_outbound_group_session_key(sess, (uint8_t *)buf, len);
    if (res == olm_error()) {
        free(buf);
        return NULL;
    }
    buf[res] = '\0';
    return buf;
}

char *olm_bridge_group_encrypt(void *group_handle, const char *plaintext_json) {
    if (!group_handle || !plaintext_json) {
        return NULL;
    }
    OlmOutboundGroupSession *sess = (OlmOutboundGroupSession *)group_handle;
    size_t pt_len = strlen(plaintext_json);
    size_t ct_len = olm_group_encrypt_message_length(sess, pt_len);
    char *ct_buf = (char *)malloc(ct_len + 1);
    if (!ct_buf) {
        return NULL;
    }
    size_t res = olm_group_encrypt(sess, (const uint8_t *)plaintext_json, pt_len, (uint8_t *)ct_buf, ct_len);
    if (res == olm_error()) {
        free(ct_buf);
        return NULL;
    }
    ct_buf[res] = '\0';
    return ct_buf;
}

/* ---- Megolm Inbound Group Decryption ---- */
char *olm_bridge_decrypt_megolm(const char *session_key_b64, const char *ciphertext_b64) {
    if (!session_key_b64 || !ciphertext_b64) {
        return NULL;
    }
    void *mem = malloc(olm_inbound_group_session_size());
    if (!mem) {
        return NULL;
    }
    OlmInboundGroupSession *sess = olm_inbound_group_session(mem);
    size_t init_res = olm_init_inbound_group_session(
        sess,
        (const uint8_t *)session_key_b64,
        strlen(session_key_b64)
    );
    if (init_res == olm_error()) {
        /* Try backup import format (m.megolm_backup.v1) */
        init_res = olm_import_inbound_group_session(
            sess,
            (const uint8_t *)session_key_b64,
            strlen(session_key_b64)
        );
        if (init_res == olm_error()) {
            olm_clear_inbound_group_session(sess);
            free(mem);
            return NULL;
        }
    }

    size_t ct_len = strlen(ciphertext_b64);
    uint8_t *ct_copy1 = (uint8_t *)malloc(ct_len + 1);
    uint8_t *ct_copy2 = (uint8_t *)malloc(ct_len + 1);
    if (!ct_copy1 || !ct_copy2) {
        free(ct_copy1);
        free(ct_copy2);
        olm_clear_inbound_group_session(sess);
        free(mem);
        return NULL;
    }
    memcpy(ct_copy1, ciphertext_b64, ct_len + 1);
    memcpy(ct_copy2, ciphertext_b64, ct_len + 1);

    size_t max_pt = olm_group_decrypt_max_plaintext_length(sess, ct_copy1, ct_len);
    free(ct_copy1);
    if (max_pt == olm_error()) {
        free(ct_copy2);
        olm_clear_inbound_group_session(sess);
        free(mem);
        return NULL;
    }

    uint8_t *pt_buf = (uint8_t *)malloc(max_pt + 1);
    if (!pt_buf) {
        free(ct_copy2);
        olm_clear_inbound_group_session(sess);
        free(mem);
        return NULL;
    }

    uint32_t msg_index = 0;
    size_t pt_len = olm_group_decrypt(sess, ct_copy2, ct_len, pt_buf, max_pt, &msg_index);
    free(ct_copy2);
    olm_clear_inbound_group_session(sess);
    free(mem);

    if (pt_len == olm_error()) {
        free(pt_buf);
        return NULL;
    }
    pt_buf[pt_len] = '\0';
    return (char *)pt_buf;
}

void olm_bridge_free_string(char *str) {
    if (str) {
        free(str);
    }
}
