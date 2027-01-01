#ifndef CURL_BRIDGE_H
#define CURL_BRIDGE_H

#include <stddef.h>
#include <stdint.h>

typedef struct {
    int32_t http_status;
    int32_t curl_code;
    char *body;
    size_t body_len;
    char *error_msg;
} CurlHttpResponse;

void curl_bridge_global_init(void);
void curl_bridge_global_cleanup(void);

int32_t curl_http_request(
    const char *method,
    const char *url,
    const char *bearer_token,
    const char *json_body,
    int32_t timeout_seconds,
    CurlHttpResponse *out_response
);

int32_t curl_http_upload_bytes(
    const char *url,
    const char *bearer_token,
    const char *content_type,
    const uint8_t *data,
    size_t data_len,
    int32_t timeout_seconds,
    CurlHttpResponse *out_response
);

void curl_http_response_free(CurlHttpResponse *response);

/* ---- Native RFC 3261 SIP + RTP (PCMU/PCMA) + VoiceProcessingIO Engine ---- */
typedef struct {
    int32_t reg_state;          /* 0=idle, 1=registering, 2=registered, 3=error */
    int32_t call_state;         /* 0=idle, 1=calling, 2=ringing_out, 3=ringing_in, 4=connected, 5=ended */
    int32_t is_muted;
    int32_t call_duration_sec;
    int32_t rx_packets;
    int32_t tx_packets;
    char remote_uri[256];
    char status_text[256];
} SipCallStatus;

void sip_engine_configure(
    const char *username,
    const char *password,
    const char *domain,
    const char *proxy_host,
    int32_t port
);
void sip_engine_stop(void);
int32_t sip_engine_start_call(const char *target_sip_uri);
int32_t sip_engine_answer_call(void);
void sip_engine_hangup_or_decline(void);
void sip_engine_set_muted(int32_t muted);
void sip_engine_get_status(SipCallStatus *out_status);

/* ---- Cloud Browser TLS WebSocket Live PCM Audio Engine ---- */
typedef struct {
    int32_t state;      /* 0=idle, 1=connecting, 2=connected, 3=error */
    int32_t is_muted;
    int32_t rx_frames;
    int32_t tx_frames;
    char status_text[256];
} CloudAudioStatus;

int32_t cloud_audio_start(const char *base_url, const char *token);
void cloud_audio_stop(void);
void cloud_audio_set_muted(int32_t muted);
void cloud_audio_get_status(CloudAudioStatus *out_status);

#endif /* CURL_BRIDGE_H */

