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

#endif /* CURL_BRIDGE_H */
