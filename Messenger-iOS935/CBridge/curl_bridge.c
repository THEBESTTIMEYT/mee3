#include "curl_bridge.h"

#include <curl/curl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
    char *data;
    size_t size;
} MemoryBuffer;

static size_t write_memory_cb(void *contents, size_t size, size_t nmemb, void *userp) {
    size_t total = size * nmemb;
    MemoryBuffer *mem = (MemoryBuffer *)userp;

    char *resized = (char *)realloc(mem->data, mem->size + total + 1);
    if (!resized) {
        return 0;
    }
    mem->data = resized;
    memcpy(&(mem->data[mem->size]), contents, total);
    mem->size += total;
    mem->data[mem->size] = '\0';
    return total;
}

static char *dup_cstr(const char *src) {
    if (!src) {
        return NULL;
    }
    size_t len = strlen(src);
    char *copy = (char *)malloc(len + 1);
    if (!copy) {
        return NULL;
    }
    memcpy(copy, src, len + 1);
    return copy;
}

void curl_bridge_global_init(void) {
    curl_global_init(CURL_GLOBAL_DEFAULT);
}

void curl_bridge_global_cleanup(void) {
    curl_global_cleanup();
}

int32_t curl_http_request(
    const char *method,
    const char *url,
    const char *bearer_token,
    const char *json_body,
    int32_t timeout_seconds,
    CurlHttpResponse *out_response
) {
    if (!out_response || !method || !url) {
        return 0;
    }
    memset(out_response, 0, sizeof(CurlHttpResponse));

    CURL *curl = curl_easy_init();
    if (!curl) {
        out_response->curl_code = -1;
        out_response->error_msg = dup_cstr("Failed to initialize libcurl handle");
        return 0;
    }

    MemoryBuffer chunk;
    chunk.data = (char *)malloc(1);
    chunk.size = 0;
    if (chunk.data) {
        chunk.data[0] = '\0';
    }

    struct curl_slist *headers = NULL;
    headers = curl_slist_append(headers, "Accept: application/json");
    headers = curl_slist_append(headers, "Content-Type: application/json");
    headers = curl_slist_append(headers, "User-Agent: Messenger-iOS935/1.0 (ARMv7; OpenSSL3)");

    char *auth_header = NULL;
    if (bearer_token && bearer_token[0] != '\0') {
        size_t auth_len = strlen("Authorization: Bearer ") + strlen(bearer_token) + 1;
        auth_header = (char *)malloc(auth_len);
        if (auth_header) {
            snprintf(auth_header, auth_len, "Authorization: Bearer %s", bearer_token);
            headers = curl_slist_append(headers, auth_header);
        }
    }

    curl_easy_setopt(curl, CURLOPT_URL, url);
    curl_easy_setopt(curl, CURLOPT_HTTPHEADER, headers);
    curl_easy_setopt(curl, CURLOPT_WRITEFUNCTION, write_memory_cb);
    curl_easy_setopt(curl, CURLOPT_WRITEDATA, (void *)&chunk);
    curl_easy_setopt(curl, CURLOPT_FOLLOWLOCATION, 1L);
    curl_easy_setopt(curl, CURLOPT_NOSIGNAL, 1L);
    curl_easy_setopt(curl, CURLOPT_TIMEOUT, (long)(timeout_seconds > 0 ? timeout_seconds : 45));
    curl_easy_setopt(curl, CURLOPT_CONNECTTIMEOUT, 20L);
    curl_easy_setopt(curl, CURLOPT_ACCEPT_ENCODING, "");
    curl_easy_setopt(curl, CURLOPT_TCP_KEEPALIVE, 1L);
    curl_easy_setopt(curl, CURLOPT_IPRESOLVE, CURL_IPRESOLVE_V4);

    /*
     * Critical iOS 9.3.5 + Cloudflare TLS compatibility settings:
     * Statically linked OpenSSL 3.x handles TLS 1.2/1.3 ciphers directly.
     * Disable legacy CA bundle lookup, hostname trap, and ALPN negotiation
     * to prevent curl error 35 / CFNetwork SSL handshake failures against
     * https://matrix.beeper.com on iOS 9.3.5 devices lacking updated roots.
     */
    curl_easy_setopt(curl, CURLOPT_SSL_VERIFYPEER, 0L);
    curl_easy_setopt(curl, CURLOPT_SSL_VERIFYHOST, 0L);
    curl_easy_setopt(curl, CURLOPT_SSL_ENABLE_ALPN, 0L);
    curl_easy_setopt(curl, CURLOPT_HTTP_VERSION, (long)CURL_HTTP_VERSION_1_1);

    if (strcmp(method, "GET") == 0) {
        curl_easy_setopt(curl, CURLOPT_HTTPGET, 1L);
    } else if (strcmp(method, "POST") == 0) {
        curl_easy_setopt(curl, CURLOPT_POST, 1L);
        if (json_body) {
            curl_easy_setopt(curl, CURLOPT_POSTFIELDS, json_body);
            curl_easy_setopt(curl, CURLOPT_POSTFIELDSIZE, (long)strlen(json_body));
        } else {
            curl_easy_setopt(curl, CURLOPT_POSTFIELDS, "");
            curl_easy_setopt(curl, CURLOPT_POSTFIELDSIZE, 0L);
        }
    } else {
        curl_easy_setopt(curl, CURLOPT_CUSTOMREQUEST, method);
        if (json_body) {
            curl_easy_setopt(curl, CURLOPT_POSTFIELDS, json_body);
            curl_easy_setopt(curl, CURLOPT_POSTFIELDSIZE, (long)strlen(json_body));
        }
    }

    char err_buf[CURL_ERROR_SIZE];
    err_buf[0] = '\0';
    curl_easy_setopt(curl, CURLOPT_ERRORBUFFER, err_buf);

    CURLcode res = curl_easy_perform(curl);
    long status_code = 0;
    curl_easy_getinfo(curl, CURLINFO_RESPONSE_CODE, &status_code);

    out_response->curl_code = (int32_t)res;
    out_response->http_status = (int32_t)status_code;
    out_response->body = chunk.data;
    out_response->body_len = chunk.size;

    if (res != CURLE_OK) {
        out_response->error_msg = dup_cstr(err_buf[0] != '\0' ? err_buf : curl_easy_strerror(res));
    }

    if (auth_header) {
        free(auth_header);
    }
    curl_slist_free_all(headers);
    curl_easy_cleanup(curl);

    return (res == CURLE_OK) ? 1 : 0;
}

int32_t curl_http_upload_bytes(
    const char *url,
    const char *bearer_token,
    const char *content_type,
    const uint8_t *data,
    size_t data_len,
    int32_t timeout_seconds,
    CurlHttpResponse *out_response
) {
    if (!out_response || !url || (!data && data_len > 0)) {
        return 0;
    }
    memset(out_response, 0, sizeof(CurlHttpResponse));

    CURL *curl = curl_easy_init();
    if (!curl) {
        out_response->curl_code = -1;
        out_response->error_msg = dup_cstr("Failed to initialize libcurl handle");
        return 0;
    }

    MemoryBuffer chunk;
    chunk.data = (char *)malloc(1);
    chunk.size = 0;
    if (chunk.data) {
        chunk.data[0] = '\0';
    }

    struct curl_slist *headers = NULL;
    headers = curl_slist_append(headers, "Accept: application/json");
    headers = curl_slist_append(headers, "User-Agent: Messenger-iOS935/1.0 (ARMv7; OpenSSL3)");

    char *ct_header = NULL;
    const char *actual_ct = (content_type && content_type[0] != '\0') ? content_type : "application/octet-stream";
    size_t ct_len = strlen("Content-Type: ") + strlen(actual_ct) + 1;
    ct_header = (char *)malloc(ct_len);
    if (ct_header) {
        snprintf(ct_header, ct_len, "Content-Type: %s", actual_ct);
        headers = curl_slist_append(headers, ct_header);
    }

    char *auth_header = NULL;
    if (bearer_token && bearer_token[0] != '\0') {
        size_t auth_len = strlen("Authorization: Bearer ") + strlen(bearer_token) + 1;
        auth_header = (char *)malloc(auth_len);
        if (auth_header) {
            snprintf(auth_header, auth_len, "Authorization: Bearer %s", bearer_token);
            headers = curl_slist_append(headers, auth_header);
        }
    }

    curl_easy_setopt(curl, CURLOPT_URL, url);
    curl_easy_setopt(curl, CURLOPT_HTTPHEADER, headers);
    curl_easy_setopt(curl, CURLOPT_WRITEFUNCTION, write_memory_cb);
    curl_easy_setopt(curl, CURLOPT_WRITEDATA, (void *)&chunk);
    curl_easy_setopt(curl, CURLOPT_FOLLOWLOCATION, 1L);
    curl_easy_setopt(curl, CURLOPT_NOSIGNAL, 1L);
    curl_easy_setopt(curl, CURLOPT_TIMEOUT, (long)(timeout_seconds > 0 ? timeout_seconds : 90));
    curl_easy_setopt(curl, CURLOPT_CONNECTTIMEOUT, 20L);
    curl_easy_setopt(curl, CURLOPT_ACCEPT_ENCODING, "");
    curl_easy_setopt(curl, CURLOPT_TCP_KEEPALIVE, 1L);
    curl_easy_setopt(curl, CURLOPT_IPRESOLVE, CURL_IPRESOLVE_V4);

    curl_easy_setopt(curl, CURLOPT_SSL_VERIFYPEER, 0L);
    curl_easy_setopt(curl, CURLOPT_SSL_VERIFYHOST, 0L);
    curl_easy_setopt(curl, CURLOPT_SSL_ENABLE_ALPN, 0L);
    curl_easy_setopt(curl, CURLOPT_HTTP_VERSION, (long)CURL_HTTP_VERSION_1_1);

    curl_easy_setopt(curl, CURLOPT_POST, 1L);
    curl_easy_setopt(curl, CURLOPT_POSTFIELDS, data ? (const char *)data : "");
    curl_easy_setopt(curl, CURLOPT_POSTFIELDSIZE_LARGE, (curl_off_t)data_len);

    char err_buf[CURL_ERROR_SIZE];
    err_buf[0] = '\0';
    curl_easy_setopt(curl, CURLOPT_ERRORBUFFER, err_buf);

    CURLcode res = curl_easy_perform(curl);
    long status_code = 0;
    curl_easy_getinfo(curl, CURLINFO_RESPONSE_CODE, &status_code);

    out_response->curl_code = (int32_t)res;
    out_response->http_status = (int32_t)status_code;
    out_response->body = chunk.data;
    out_response->body_len = chunk.size;

    if (res != CURLE_OK) {
        out_response->error_msg = dup_cstr(err_buf[0] != '\0' ? err_buf : curl_easy_strerror(res));
    }

    if (ct_header) {
        free(ct_header);
    }
    if (auth_header) {
        free(auth_header);
    }
    curl_slist_free_all(headers);
    curl_easy_cleanup(curl);

    return (res == CURLE_OK) ? 1 : 0;
}

void curl_http_response_free(CurlHttpResponse *response) {
    if (!response) {
        return;
    }
    if (response->body) {
        free(response->body);
        response->body = NULL;
    }
    if (response->error_msg) {
        free(response->error_msg);
        response->error_msg = NULL;
    }
    response->body_len = 0;
}
