#ifndef OLM_BRIDGE_H
#define OLM_BRIDGE_H

#include <stdint.h>

/* Account lifecycle & pickling */
void *olm_bridge_account_create(void);
void *olm_bridge_account_unpickle(const char *pickle_b64, const char *passphrase);
char *olm_bridge_account_pickle(void *account_handle, const char *passphrase);
void olm_bridge_account_free(void *account_handle);

char *olm_bridge_account_identity_keys(void *account_handle);
void olm_bridge_account_generate_otks(void *account_handle, int32_t count);
char *olm_bridge_account_one_time_keys(void *account_handle);
void olm_bridge_account_mark_keys_published(void *account_handle);
char *olm_bridge_account_sign(void *account_handle, const char *message);

/* 1-to-1 Olm sessions (for m.room_key exchange) */
void *olm_bridge_create_outbound_session(
    void *account_handle,
    const char *their_identity_key,
    const char *their_one_time_key
);
void olm_bridge_olm_session_free(void *session_handle);

char *olm_bridge_encrypt_olm(
    void *session_handle,
    const char *plaintext,
    int32_t *out_message_type
);
char *olm_bridge_decrypt_olm(
    void *account_handle,
    const char *their_identity_key,
    int32_t message_type,
    const char *ciphertext
);

/* Megolm inbound & outbound group sessions */
void *olm_bridge_outbound_group_create(void);
void olm_bridge_outbound_group_free(void *group_handle);
char *olm_bridge_outbound_group_id(void *group_handle);
char *olm_bridge_outbound_group_key(void *group_handle);
char *olm_bridge_group_encrypt(void *group_handle, const char *plaintext_json);

char *olm_bridge_decrypt_megolm(const char *session_key_b64, const char *ciphertext_b64);

void olm_bridge_free_string(char *str);

#endif /* OLM_BRIDGE_H */
