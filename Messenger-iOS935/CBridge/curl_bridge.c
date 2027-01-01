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

/* ============================================================================
 * Built-in RFC 3261 SIP + RTP (PCMU/PCMA) + VoiceProcessingIO Audio Engine
 * Zero phone number required; works over UDP 5060 with sip2sip.info / iptel.org
 * ============================================================================ */
#include <AudioToolbox/AudioToolbox.h>
#include <openssl/evp.h>
#include <openssl/ssl.h>
#include <openssl/err.h>
#include <strings.h>
#include <pthread.h>
#include <unistd.h>
#include <fcntl.h>
#include <errno.h>
#include <time.h>
#include <ctype.h>
#include <sys/types.h>
#include <sys/socket.h>
#include <sys/select.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <arpa/inet.h>
#include <netdb.h>
#include <ifaddrs.h>

enum {
    SIP_REG_IDLE = 0,
    SIP_REG_REGISTERING = 1,
    SIP_REG_REGISTERED = 2,
    SIP_REG_ERROR = 3
};

enum {
    SIP_CALL_IDLE = 0,
    SIP_CALL_CALLING = 1,
    SIP_CALL_RINGING_OUT = 2,
    SIP_CALL_RINGING_IN = 3,
    SIP_CALL_CONNECTED = 4,
    SIP_CALL_ENDED = 5
};

#define RTP_RING_CAPACITY 16000 /* 2.0s @ 8000 Hz mono */

static pthread_mutex_t g_sip_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_mutex_t g_ring_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_mutex_t g_tx_lock = PTHREAD_MUTEX_INITIALIZER;

static int g_sip_running = 0;
static pthread_t g_sip_thread;
static int g_sip_sock = -1;
static struct sockaddr_in g_proxy_addr;
static int g_has_proxy_addr = 0;

static char g_cfg_user[128] = "";
static char g_cfg_pass[128] = "";
static char g_cfg_domain[128] = "";
static char g_cfg_proxy[128] = "";
static int32_t g_cfg_port = 5060;

static char g_local_ip[64] = "0.0.0.0";
static uint16_t g_local_port = 0;
static char g_public_ip[64] = "";
static uint16_t g_public_port = 0;

static int32_t g_reg_state = SIP_REG_IDLE;
static int32_t g_call_state = SIP_CALL_IDLE;
static int32_t g_is_muted = 0;
static char g_status_text[256] = "";

static uint32_t g_reg_cseq = 1;
static char g_reg_call_id[128] = "";
static char g_reg_from_tag[64] = "";
static time_t g_last_reg_sent = 0;
static time_t g_last_keepalive_sent = 0;

/* Active call dialog state */
static char g_call_id[128] = "";
static char g_from_tag[64] = "";
static char g_to_tag[64] = "";
static char g_remote_uri[256] = "";
static char g_remote_contact[256] = "";
static char g_remote_from_hdr[384] = "";
static char g_remote_to_hdr[384] = "";
static char g_in_via_hdr[1024] = "";
static char g_in_cseq_hdr[128] = "";
static char g_record_route_hdrs[1024] = "";
static char g_route_hdrs[1024] = "";
static char g_last_branch[128] = "";
static uint32_t g_invite_cseq = 100;
static int g_call_is_incoming = 0;
static int g_auth_retries = 0;
static time_t g_call_connect_time = 0;

/* RTP & Audio state */
static int g_media_active = 0;
static pthread_t g_rtp_thread;
static int g_rtp_sock = -1;
static uint16_t g_rtp_local_port = 0;
static char g_remote_rtp_ip[64] = "";
static uint16_t g_remote_rtp_port = 0;
static int g_rtp_payload_type = 0; /* 0 = PCMU, 8 = PCMA */
static uint16_t g_rtp_tx_seq = 1;
static uint32_t g_rtp_tx_ts = 160;
static uint32_t g_rtp_ssrc = 0x12345678u;
static int32_t g_rx_packets = 0;
static int32_t g_tx_packets = 0;

static AudioComponentInstance g_audio_unit = NULL;
static int16_t g_rx_ring[RTP_RING_CAPACITY];
static uint32_t g_rx_head = 0;
static uint32_t g_rx_tail = 0;
static uint32_t g_rx_count = 0;

static int16_t g_tx_accum[160];
static int g_tx_accum_len = 0;

/* Cloud Browser TLS WebSocket Audio state */
#define CLOUD_TX_RING_CAP 3200 /* 400ms @ 8kHz */
static pthread_mutex_t g_cloud_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_mutex_t g_cloud_tx_lock = PTHREAD_MUTEX_INITIALIZER;
static int g_cloud_active = 0;
static int g_cloud_state = 0; /* 0=idle, 1=connecting, 2=connected, 3=error */
static int g_cloud_muted = 0;
static int32_t g_cloud_rx_frames = 0;
static int32_t g_cloud_tx_frames = 0;
static char g_cloud_status_text[256] = "";
static char g_cloud_url[512] = "";
static char g_cloud_token[256] = "";
static pthread_t g_cloud_thread;
static int g_cloud_sock = -1;
static uint32_t g_cloud_gen = 0;
static int16_t g_cloud_tx_ring[CLOUD_TX_RING_CAP];
static uint32_t g_cloud_tx_head = 0;
static uint32_t g_cloud_tx_tail = 0;
static uint32_t g_cloud_tx_count = 0;

static void safe_copy(char *dst, size_t dst_sz, const char *src) {
    if (!dst || dst_sz == 0) return;
    if (!src) {
        dst[0] = '\0';
        return;
    }
    snprintf(dst, dst_sz, "%s", src);
}

static void md5_hex_lower(const char *input, char out_hex[33]) {
    unsigned char digest[EVP_MAX_MD_SIZE];
    unsigned int dlen = 0;
    memset(out_hex, 0, 33);
    EVP_MD_CTX *ctx = EVP_MD_CTX_new();
    if (!ctx) return;
    if (EVP_DigestInit_ex(ctx, EVP_md5(), NULL) == 1 &&
        EVP_DigestUpdate(ctx, input, strlen(input)) == 1 &&
        EVP_DigestFinal_ex(ctx, digest, &dlen) == 1) {
        for (unsigned int i = 0; i < 16 && i < dlen; i++) {
            snprintf(out_hex + (i * 2), 3, "%02x", digest[i]);
        }
        out_hex[32] = '\0';
    }
    EVP_MD_CTX_free(ctx);
}

static void gen_hex_id(char *out, size_t out_sz, int bytes) {
    static uint32_t seq = 1;
    uint32_t t = (uint32_t)time(NULL);
    uint32_t r = (uint32_t)rand() ^ (t * 2654435761u) ^ (seq++ * 2246822519u);
    char raw[64];
    snprintf(raw, sizeof(raw), "%u_%u_%u", (unsigned)t, (unsigned)r, (unsigned)seq);
    char h[33];
    md5_hex_lower(raw, h);
    size_t max_chars = (size_t)(bytes * 2);
    if (max_chars >= out_sz) max_chars = out_sz - 1;
    memcpy(out, h, max_chars);
    out[max_chars] = '\0';
}

/* ---- G.711 PCMU (u-law) & PCMA (A-law) Codec ---- */
static uint8_t linear_to_ulaw(int16_t pcm_val) {
    int mask;
    int seg;
    uint8_t uval;
    static const int16_t seg_end[8] = {0xFF, 0x1FF, 0x3FF, 0x7FF, 0xFFF, 0x1FFF, 0x3FFF, 0x7FFF};

    int sample = pcm_val;
    if (sample < 0) {
        sample = -sample;
        mask = 0x7F;
    } else {
        mask = 0xFF;
    }
    if (sample > 32635) sample = 32635;
    sample += 0x84;

    for (seg = 0; seg < 8; seg++) {
        if (sample <= seg_end[seg]) break;
    }
    if (seg >= 8) {
        return (uint8_t)(0x7F ^ mask);
    }
    uval = (uint8_t)((seg << 4) | ((sample >> (seg + 3)) & 0xF));
    return (uint8_t)(uval ^ mask);
}

static int16_t ulaw_to_linear(uint8_t u_val) {
    u_val = (uint8_t)(~u_val);
    int t = ((u_val & 0x0F) << 3) + 0x84;
    t <<= ((u_val & 0x70) >> 4);
    return (int16_t)((u_val & 0x80) ? (0x84 - t) : (t - 0x84));
}

static uint8_t linear_to_alaw(int16_t pcm_val) {
    int mask;
    int seg;
    uint8_t aval;
    static const int16_t seg_aend[8] = {0x1F, 0x3F, 0x7F, 0xFF, 0x1FF, 0x3FF, 0x7FF, 0xFFF};

    int sample = pcm_val >> 3;
    if (sample >= 0) {
        mask = 0xD5;
    } else {
        mask = 0x55;
        sample = -sample - 1;
    }
    for (seg = 0; seg < 8; seg++) {
        if (sample <= seg_aend[seg]) break;
    }
    if (seg >= 8) {
        return (uint8_t)(0x7F ^ mask);
    }
    aval = (uint8_t)(seg << 4);
    if (seg < 2) {
        aval |= (uint8_t)((sample >> 1) & 0x0F);
    } else {
        aval |= (uint8_t)((sample >> seg) & 0x0F);
    }
    return (uint8_t)(aval ^ mask);
}

static int16_t alaw_to_linear(uint8_t a_val) {
    a_val ^= 0x55;
    int t = (a_val & 0x0F) << 4;
    int seg = ((unsigned)a_val & 0x70) >> 4;
    switch (seg) {
        case 0: t += 8; break;
        case 1: t += 0x108; break;
        default: t += 0x108; t <<= (seg - 1); break;
    }
    return (int16_t)((a_val & 0x80) ? t : -t);
}

/* ---- Local IP Discovery & Host Resolution ---- */
static void detect_local_ip(void) {
    struct ifaddrs *ifaddr = NULL;
    if (getifaddrs(&ifaddr) != 0 || !ifaddr) {
        safe_copy(g_local_ip, sizeof(g_local_ip), "127.0.0.1");
        return;
    }
    const char *fallback = NULL;
    for (struct ifaddrs *ifa = ifaddr; ifa != NULL; ifa = ifa->ifa_next) {
        if (!ifa->ifa_addr || ifa->ifa_addr->sa_family != AF_INET) continue;
        struct sockaddr_in *sa = (struct sockaddr_in *)ifa->ifa_addr;
        char buf[64];
        if (!inet_ntop(AF_INET, &sa->sin_addr, buf, sizeof(buf))) continue;
        if (strcmp(buf, "127.0.0.1") == 0) continue;
        if (ifa->ifa_name && strncmp(ifa->ifa_name, "en", 2) == 0) {
            safe_copy(g_local_ip, sizeof(g_local_ip), buf);
            freeifaddrs(ifaddr);
            return;
        }
        fallback = buf;
    }
    if (fallback) {
        safe_copy(g_local_ip, sizeof(g_local_ip), fallback);
    } else {
        safe_copy(g_local_ip, sizeof(g_local_ip), "127.0.0.1");
    }
    freeifaddrs(ifaddr);
}

static int resolve_sip_proxy(void) {
    const char *host = (g_cfg_proxy[0] != '\0') ? g_cfg_proxy : g_cfg_domain;
    if (host[0] == '\0') return 0;

    char port_str[16];
    snprintf(port_str, sizeof(port_str), "%d", g_cfg_port > 0 ? g_cfg_port : 5060);

    struct addrinfo hints;
    struct addrinfo *res = NULL;
    memset(&hints, 0, sizeof(hints));
    hints.ai_family = AF_INET;
    hints.ai_socktype = SOCK_DGRAM;

    if (getaddrinfo(host, port_str, &hints, &res) != 0 || !res) {
        return 0;
    }
    memcpy(&g_proxy_addr, res->ai_addr, sizeof(struct sockaddr_in));
    g_has_proxy_addr = 1;
    freeaddrinfo(res);
    return 1;
}

static void effective_contact_addr(char *out_ip, size_t ip_sz, uint16_t *out_port) {
    safe_copy(out_ip, ip_sz, (g_public_ip[0] != '\0') ? g_public_ip : g_local_ip);
    *out_port = (g_public_port > 0) ? g_public_port : g_local_port;
}

/* ---- AudioUnit VoiceProcessingIO + RTP Thread ---- */
static OSStatus sip_audio_render_cb(
    void *inRefCon,
    AudioUnitRenderActionFlags *ioActionFlags,
    const AudioTimeStamp *inTimeStamp,
    UInt32 inBusNumber,
    UInt32 inNumberFrames,
    AudioBufferList *ioData
) {
    (void)inRefCon;
    (void)ioActionFlags;
    (void)inTimeStamp;
    (void)inBusNumber;

    if (!ioData || ioData->mNumberBuffers < 1 || !ioData->mBuffers[0].mData) {
        return noErr;
    }
    int16_t *out = (int16_t *)ioData->mBuffers[0].mData;
    uint32_t needed = inNumberFrames;

    pthread_mutex_lock(&g_ring_lock);
    uint32_t avail = g_rx_count;
    uint32_t to_copy = (avail < needed) ? avail : needed;
    for (uint32_t i = 0; i < to_copy; i++) {
        out[i] = g_rx_ring[g_rx_tail];
        g_rx_tail = (g_rx_tail + 1) % RTP_RING_CAPACITY;
    }
    g_rx_count -= to_copy;
    pthread_mutex_unlock(&g_ring_lock);

    for (uint32_t i = to_copy; i < needed; i++) {
        out[i] = 0;
    }
    return noErr;
}

static void send_rtp_frame_160(const int16_t *samples, int muted, int pt, int sock, const struct sockaddr_in *dst) {
    if (sock < 0 || dst->sin_port == 0) return;
    uint8_t pkt[12 + 160];
    pkt[0] = 0x80;
    pkt[1] = (uint8_t)(pt & 0x7F);
    uint16_t seq = htons(g_rtp_tx_seq++);
    uint32_t ts = htonl(g_rtp_tx_ts);
    uint32_t ssrc = htonl(g_rtp_ssrc);
    g_rtp_tx_ts += 160;
    memcpy(pkt + 2, &seq, 2);
    memcpy(pkt + 4, &ts, 4);
    memcpy(pkt + 8, &ssrc, 4);

    for (int i = 0; i < 160; i++) {
        int16_t s = muted ? 0 : samples[i];
        pkt[12 + i] = (pt == 8) ? linear_to_alaw(s) : linear_to_ulaw(s);
    }
    sendto(sock, pkt, sizeof(pkt), 0, (const struct sockaddr *)dst, sizeof(struct sockaddr_in));
    g_tx_packets++;
}

static void cloud_push_tx_160(const int16_t *samples, int muted) {
    pthread_mutex_lock(&g_cloud_tx_lock);
    if (g_cloud_tx_count + 160 > CLOUD_TX_RING_CAP) {
        uint32_t drop = (g_cloud_tx_count + 160) - CLOUD_TX_RING_CAP;
        if (drop > g_cloud_tx_count) drop = g_cloud_tx_count;
        g_cloud_tx_tail = (g_cloud_tx_tail + drop) % CLOUD_TX_RING_CAP;
        g_cloud_tx_count -= drop;
    }
    for (int i = 0; i < 160; i++) {
        g_cloud_tx_ring[g_cloud_tx_head] = muted ? 0 : samples[i];
        g_cloud_tx_head = (g_cloud_tx_head + 1) % CLOUD_TX_RING_CAP;
        g_cloud_tx_count++;
    }
    pthread_mutex_unlock(&g_cloud_tx_lock);
}

static OSStatus sip_audio_input_cb(
    void *inRefCon,
    AudioUnitRenderActionFlags *ioActionFlags,
    const AudioTimeStamp *inTimeStamp,
    UInt32 inBusNumber,
    UInt32 inNumberFrames,
    AudioBufferList *ioData
) {
    (void)inRefCon;
    (void)ioData;

    if (!g_audio_unit || inNumberFrames == 0 || inNumberFrames > 2048) {
        return noErr;
    }
    int16_t pcm_buf[2048];
    AudioBufferList abl;
    abl.mNumberBuffers = 1;
    abl.mBuffers[0].mNumberChannels = 1;
    abl.mBuffers[0].mDataByteSize = inNumberFrames * (UInt32)sizeof(int16_t);
    abl.mBuffers[0].mData = pcm_buf;

    OSStatus st = AudioUnitRender(g_audio_unit, ioActionFlags, inTimeStamp, inBusNumber, inNumberFrames, &abl);
    if (st != noErr) {
        return st;
    }

    int cloud_on = 0;
    int cloud_muted = 0;
    pthread_mutex_lock(&g_cloud_lock);
    cloud_on = (g_cloud_active && g_cloud_state == 2) ? 1 : 0;
    cloud_muted = g_cloud_muted;
    pthread_mutex_unlock(&g_cloud_lock);

    if (cloud_on) {
        pthread_mutex_lock(&g_tx_lock);
        for (UInt32 i = 0; i < inNumberFrames; i++) {
            g_tx_accum[g_tx_accum_len++] = pcm_buf[i];
            if (g_tx_accum_len >= 160) {
                cloud_push_tx_160(g_tx_accum, cloud_muted);
                g_tx_accum_len = 0;
            }
        }
        pthread_mutex_unlock(&g_tx_lock);
        return noErr;
    }

    int muted = 0;
    int pt = 0;
    int sock = -1;
    struct sockaddr_in dst;
    memset(&dst, 0, sizeof(dst));

    pthread_mutex_lock(&g_sip_lock);
    muted = g_is_muted;
    pt = g_rtp_payload_type;
    sock = g_rtp_sock;
    if (g_remote_rtp_ip[0] != '\0' && g_remote_rtp_port > 0) {
        dst.sin_family = AF_INET;
        dst.sin_port = htons(g_remote_rtp_port);
        inet_pton(AF_INET, g_remote_rtp_ip, &dst.sin_addr);
    }
    pthread_mutex_unlock(&g_sip_lock);

    pthread_mutex_lock(&g_tx_lock);
    for (UInt32 i = 0; i < inNumberFrames; i++) {
        g_tx_accum[g_tx_accum_len++] = pcm_buf[i];
        if (g_tx_accum_len >= 160) {
            send_rtp_frame_160(g_tx_accum, muted, pt, sock, &dst);
            g_tx_accum_len = 0;
        }
    }
    pthread_mutex_unlock(&g_tx_lock);
    return noErr;
}

static void *rtp_rx_worker(void *arg) {
    (void)arg;
    uint8_t buf[2048];
    while (1) {
        int active = 0;
        int sock = -1;
        pthread_mutex_lock(&g_sip_lock);
        active = g_media_active;
        sock = g_rtp_sock;
        pthread_mutex_unlock(&g_sip_lock);
        if (!active || sock < 0) break;

        fd_set fds;
        FD_ZERO(&fds);
        FD_SET(sock, &fds);
        struct timeval tv;
        tv.tv_sec = 0;
        tv.tv_usec = 100000;
        int rc = select(sock + 1, &fds, NULL, NULL, &tv);
        if (rc <= 0) continue;

        struct sockaddr_in from;
        socklen_t flen = sizeof(from);
        ssize_t n = recvfrom(sock, buf, sizeof(buf), 0, (struct sockaddr *)&from, &flen);
        if (n < 12) continue;

        uint8_t version = (buf[0] >> 6) & 0x03;
        if (version != 2) continue;
        uint8_t cc = buf[0] & 0x0F;
        int has_ext = (buf[0] >> 4) & 0x01;
        uint8_t pt = buf[1] & 0x7F;
        ssize_t hdr_len = 12 + (ssize_t)(cc * 4);
        if (has_ext && n >= hdr_len + 4) {
            uint16_t ext_words = 0;
            memcpy(&ext_words, buf + hdr_len + 2, 2);
            hdr_len += 4 + (ssize_t)(ntohs(ext_words) * 4);
        }
        if (n <= hdr_len) continue;
        if (pt != 0 && pt != 8) continue;

        pthread_mutex_lock(&g_sip_lock);
        g_rx_packets++;
        pthread_mutex_unlock(&g_sip_lock);

        ssize_t payload_len = n - hdr_len;
        const uint8_t *payload = buf + hdr_len;

        pthread_mutex_lock(&g_ring_lock);
        if (g_rx_count + (uint32_t)payload_len > RTP_RING_CAPACITY) {
            /* Drop oldest frames to stay low-latency */
            uint32_t drop = (g_rx_count + (uint32_t)payload_len) - RTP_RING_CAPACITY;
            if (drop > g_rx_count) drop = g_rx_count;
            g_rx_tail = (g_rx_tail + drop) % RTP_RING_CAPACITY;
            g_rx_count -= drop;
        }
        for (ssize_t i = 0; i < payload_len; i++) {
            int16_t sample = (pt == 8) ? alaw_to_linear(payload[i]) : ulaw_to_linear(payload[i]);
            g_rx_ring[g_rx_head] = sample;
            g_rx_head = (g_rx_head + 1) % RTP_RING_CAPACITY;
            g_rx_count++;
        }
        pthread_mutex_unlock(&g_ring_lock);
    }
    return NULL;
}

static int ensure_rtp_socket_bound(void) {
    if (g_rtp_sock >= 0) return 1;
    int s = socket(AF_INET, SOCK_DGRAM, 0);
    if (s < 0) return 0;

    struct sockaddr_in bind_addr;
    memset(&bind_addr, 0, sizeof(bind_addr));
    bind_addr.sin_family = AF_INET;
    bind_addr.sin_addr.s_addr = INADDR_ANY;
    bind_addr.sin_port = 0;
    if (bind(s, (struct sockaddr *)&bind_addr, sizeof(bind_addr)) != 0) {
        close(s);
        return 0;
    }
    socklen_t alen = sizeof(bind_addr);
    if (getsockname(s, (struct sockaddr *)&bind_addr, &alen) == 0) {
        g_rtp_local_port = ntohs(bind_addr.sin_port);
    }
    g_rtp_sock = s;
    return 1;
}

static void start_audio_unit_if_needed(void) {
    if (g_audio_unit != NULL) return;
    AudioComponentDescription desc;
    memset(&desc, 0, sizeof(desc));
    desc.componentType = kAudioUnitType_Output;
    desc.componentSubType = kAudioUnitSubType_VoiceProcessingIO;
    desc.componentManufacturer = kAudioUnitManufacturer_Apple;

    AudioComponent comp = AudioComponentFindNext(NULL, &desc);
    if (comp) {
        AudioComponentInstance unit = NULL;
        if (AudioComponentInstanceNew(comp, &unit) == noErr && unit) {
            UInt32 one = 1;
            AudioUnitSetProperty(unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1, &one, sizeof(one));
            AudioUnitSetProperty(unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Output, 0, &one, sizeof(one));

            AudioStreamBasicDescription asbd;
            memset(&asbd, 0, sizeof(asbd));
            asbd.mSampleRate = 8000.0;
            asbd.mFormatID = kAudioFormatLinearPCM;
            asbd.mFormatFlags = kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked;
            asbd.mFramesPerPacket = 1;
            asbd.mChannelsPerFrame = 1;
            asbd.mBitsPerChannel = 16;
            asbd.mBytesPerFrame = 2;
            asbd.mBytesPerPacket = 2;

            AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 1, &asbd, sizeof(asbd));
            AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &asbd, sizeof(asbd));

            AURenderCallbackStruct in_cb;
            in_cb.inputProc = sip_audio_input_cb;
            in_cb.inputProcRefCon = NULL;
            AudioUnitSetProperty(unit, kAudioOutputUnitProperty_SetInputCallback, kAudioUnitScope_Global, 1, &in_cb, sizeof(in_cb));

            AURenderCallbackStruct out_cb;
            out_cb.inputProc = sip_audio_render_cb;
            out_cb.inputProcRefCon = NULL;
            AudioUnitSetProperty(unit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &out_cb, sizeof(out_cb));

            g_audio_unit = unit;
            if (AudioUnitInitialize(unit) == noErr) {
                AudioOutputUnitStart(unit);
            }
        }
    }
}

static void stop_audio_unit_only(void) {
    AudioComponentInstance unit = g_audio_unit;
    g_audio_unit = NULL;
    if (unit) {
        AudioOutputUnitStop(unit);
        AudioUnitUninitialize(unit);
        AudioComponentInstanceDispose(unit);
    }
}

static void start_media_session(void) {
    cloud_audio_stop();
    int already = 0;
    pthread_mutex_lock(&g_sip_lock);
    already = g_media_active;
    if (!already) {
        g_media_active = 1;
        g_rx_packets = 0;
        g_tx_packets = 0;
        g_rtp_tx_seq = 1;
        g_rtp_tx_ts = 160;
        g_rtp_ssrc = (uint32_t)rand() ^ (uint32_t)time(NULL);
        ensure_rtp_socket_bound();
    }
    int sock = g_rtp_sock;
    int pt = g_rtp_payload_type;
    struct sockaddr_in dst;
    memset(&dst, 0, sizeof(dst));
    if (g_remote_rtp_ip[0] != '\0' && g_remote_rtp_port > 0) {
        dst.sin_family = AF_INET;
        dst.sin_port = htons(g_remote_rtp_port);
        inet_pton(AF_INET, g_remote_rtp_ip, &dst.sin_addr);
    }
    pthread_mutex_unlock(&g_sip_lock);

    if (already) return;

    pthread_mutex_lock(&g_ring_lock);
    g_rx_head = 0;
    g_rx_tail = 0;
    g_rx_count = 0;
    pthread_mutex_unlock(&g_ring_lock);

    pthread_mutex_lock(&g_tx_lock);
    g_tx_accum_len = 0;
    pthread_mutex_unlock(&g_tx_lock);

    int16_t zeros[160];
    memset(zeros, 0, sizeof(zeros));
    for (int k = 0; k < 3; k++) {
        send_rtp_frame_160(zeros, 1, pt, sock, &dst);
    }

    pthread_create(&g_rtp_thread, NULL, rtp_rx_worker, NULL);
    start_audio_unit_if_needed();
}

static void stop_media_session(void) {
    int was_active = 0;
    pthread_t rtp_t;
    int rtp_fd = -1;

    pthread_mutex_lock(&g_sip_lock);
    was_active = g_media_active;
    g_media_active = 0;
    rtp_t = g_rtp_thread;
    rtp_fd = g_rtp_sock;
    g_rtp_sock = -1;
    g_rtp_local_port = 0;
    pthread_mutex_unlock(&g_sip_lock);

    if (was_active) {
        stop_audio_unit_only();
    }
    if (rtp_fd >= 0) {
        close(rtp_fd);
    }
    if (was_active) {
        pthread_join(rtp_t, NULL);
    }
}

/* ---- SIP Header & Auth Parsing Helpers ---- */
static void trim_ws(char *s) {
    if (!s) return;
    size_t len = strlen(s);
    while (len > 0 && (s[len - 1] == ' ' || s[len - 1] == '\t' || s[len - 1] == '\r' || s[len - 1] == '\n')) {
        s[--len] = '\0';
    }
    char *start = s;
    while (*start == ' ' || *start == '\t') start++;
    if (start != s) {
        memmove(s, start, strlen(start) + 1);
    }
}

static int find_sip_header(const char *msg, const char *hdr_name, char *out, size_t out_sz) {
    if (!msg || !hdr_name || !out || out_sz == 0) return 0;
    out[0] = '\0';
    size_t name_len = strlen(hdr_name);
    const char *p = msg;
    while (*p) {
        const char *eol = strstr(p, "\r\n");
        size_t line_len = eol ? (size_t)(eol - p) : strlen(p);
        if (line_len == 0) break; /* end of headers */
        if (line_len > name_len && strncasecmp(p, hdr_name, name_len) == 0) {
            const char *colon = p + name_len;
            while (colon < p + line_len && (*colon == ' ' || *colon == '\t')) colon++;
            if (colon < p + line_len && *colon == ':') {
                colon++;
                size_t vlen = (size_t)((p + line_len) - colon);
                if (vlen >= out_sz) vlen = out_sz - 1;
                memcpy(out, colon, vlen);
                out[vlen] = '\0';
                trim_ws(out);
                return 1;
            }
        }
        if (!eol) break;
        p = eol + 2;
    }
    return 0;
}

static void collect_all_headers(const char *msg, const char *hdr_name, char *out, size_t out_sz, int reverse) {
    char lines[8][384];
    int count = 0;
    size_t name_len = strlen(hdr_name);
    const char *p = msg;
    out[0] = '\0';

    while (*p && count < 8) {
        const char *eol = strstr(p, "\r\n");
        size_t line_len = eol ? (size_t)(eol - p) : strlen(p);
        if (line_len == 0) break;
        if (line_len > name_len && strncasecmp(p, hdr_name, name_len) == 0) {
            const char *colon = p + name_len;
            while (colon < p + line_len && (*colon == ' ' || *colon == '\t')) colon++;
            if (colon < p + line_len && *colon == ':') {
                colon++;
                size_t vlen = (size_t)((p + line_len) - colon);
                if (vlen >= sizeof(lines[0])) vlen = sizeof(lines[0]) - 1;
                memcpy(lines[count], colon, vlen);
                lines[count][vlen] = '\0';
                trim_ws(lines[count]);
                count++;
            }
        }
        if (!eol) break;
        p = eol + 2;
    }

    size_t pos = 0;
    if (reverse == 1) {
        for (int i = count - 1; i >= 0; i--) {
            int w = snprintf(out + pos, out_sz - pos, "Route: %s\r\n", lines[i]);
            if (w > 0 && pos + (size_t)w < out_sz) pos += (size_t)w;
        }
    } else if (reverse == 2) {
        for (int i = 0; i < count; i++) {
            int w = snprintf(out + pos, out_sz - pos, "Route: %s\r\n", lines[i]);
            if (w > 0 && pos + (size_t)w < out_sz) pos += (size_t)w;
        }
    } else {
        for (int i = 0; i < count; i++) {
            int w = snprintf(out + pos, out_sz - pos, "%s: %s\r\n", hdr_name, lines[i]);
            if (w > 0 && pos + (size_t)w < out_sz) pos += (size_t)w;
        }
    }
}

static void extract_sip_uri(const char *hdr_val, char *out, size_t out_sz) {
    out[0] = '\0';
    if (!hdr_val) return;
    const char *lt = strchr(hdr_val, '<');
    const char *gt = lt ? strchr(lt + 1, '>') : NULL;
    if (lt && gt && gt > lt + 1) {
        size_t len = (size_t)(gt - (lt + 1));
        if (len >= out_sz) len = out_sz - 1;
        memcpy(out, lt + 1, len);
        out[len] = '\0';
        return;
    }
    safe_copy(out, out_sz, hdr_val);
    char *semi = strchr(out, ';');
    if (semi) *semi = '\0';
    trim_ws(out);
}

static void extract_param(const char *src, const char *key, char *out, size_t out_sz) {
    out[0] = '\0';
    if (!src || !key) return;
    size_t klen = strlen(key);
    const char *p = src;
    while (*p) {
        while (*p == ' ' || *p == '\t' || *p == ',' || *p == ';') p++;
        if (strncasecmp(p, key, klen) == 0 && p[klen] == '=') {
            const char *v = p + klen + 1;
            if (*v == '"') {
                v++;
                const char *endq = strchr(v, '"');
                size_t len = endq ? (size_t)(endq - v) : strlen(v);
                if (len >= out_sz) len = out_sz - 1;
                memcpy(out, v, len);
                out[len] = '\0';
                return;
            } else {
                const char *end = v;
                while (*end && *end != ',' && *end != ';' && *end != ' ' && *end != '\r' && *end != '\n') end++;
                size_t len = (size_t)(end - v);
                if (len >= out_sz) len = out_sz - 1;
                memcpy(out, v, len);
                out[len] = '\0';
                return;
            }
        }
        while (*p && *p != ',' && *p != ';') {
            if (*p == '"') {
                p++;
                while (*p && *p != '"') p++;
                if (*p == '"') p++;
            } else {
                p++;
            }
        }
    }
}

static void build_digest_header(
    const char *hdr_name,
    const char *method,
    const char *uri,
    const char *challenge,
    char *out_hdr_line,
    size_t out_sz
) {
    char realm[128], nonce[256], qop[64], opaque[128];
    extract_param(challenge, "realm", realm, sizeof(realm));
    extract_param(challenge, "nonce", nonce, sizeof(nonce));
    extract_param(challenge, "qop", qop, sizeof(qop));
    extract_param(challenge, "opaque", opaque, sizeof(opaque));

    char a1_in[384], a2_in[384], ha1[33], ha2[33], resp_in[768], resp_hex[33];
    snprintf(a1_in, sizeof(a1_in), "%s:%s:%s", g_cfg_user, realm, g_cfg_pass);
    snprintf(a2_in, sizeof(a2_in), "%s:%s", method, uri);
    md5_hex_lower(a1_in, ha1);
    md5_hex_lower(a2_in, ha2);

    int use_qop = (strstr(qop, "auth") != NULL);
    if (use_qop) {
        char cnonce[33];
        gen_hex_id(cnonce, sizeof(cnonce), 8);
        snprintf(resp_in, sizeof(resp_in), "%s:%s:00000001:%s:auth:%s", ha1, nonce, cnonce, ha2);
        md5_hex_lower(resp_in, resp_hex);
        if (opaque[0] != '\0') {
            snprintf(
                out_hdr_line,
                out_sz,
                "%s: Digest username=\"%s\", realm=\"%s\", nonce=\"%s\", uri=\"%s\", algorithm=MD5, response=\"%s\", qop=auth, nc=00000001, cnonce=\"%s\", opaque=\"%s\"\r\n",
                hdr_name, g_cfg_user, realm, nonce, uri, resp_hex, cnonce, opaque
            );
        } else {
            snprintf(
                out_hdr_line,
                out_sz,
                "%s: Digest username=\"%s\", realm=\"%s\", nonce=\"%s\", uri=\"%s\", algorithm=MD5, response=\"%s\", qop=auth, nc=00000001, cnonce=\"%s\"\r\n",
                hdr_name, g_cfg_user, realm, nonce, uri, resp_hex, cnonce
            );
        }
    } else {
        snprintf(resp_in, sizeof(resp_in), "%s:%s:%s", ha1, nonce, ha2);
        md5_hex_lower(resp_in, resp_hex);
        if (opaque[0] != '\0') {
            snprintf(
                out_hdr_line,
                out_sz,
                "%s: Digest username=\"%s\", realm=\"%s\", nonce=\"%s\", uri=\"%s\", algorithm=MD5, response=\"%s\", opaque=\"%s\"\r\n",
                hdr_name, g_cfg_user, realm, nonce, uri, resp_hex, opaque
            );
        } else {
            snprintf(
                out_hdr_line,
                out_sz,
                "%s: Digest username=\"%s\", realm=\"%s\", nonce=\"%s\", uri=\"%s\", algorithm=MD5, response=\"%s\"\r\n",
                hdr_name, g_cfg_user, realm, nonce, uri, resp_hex
            );
        }
    }
}

static void parse_sdp(const char *msg) {
    const char *body = strstr(msg, "\r\n\r\n");
    if (!body) return;
    body += 4;

    char ip[64] = "";
    uint16_t port = 0;
    int pt = 0;
    int found_pt = 0;

    const char *p = body;
    while (*p) {
        const char *eol = strchr(p, '\n');
        size_t len = eol ? (size_t)(eol - p) : strlen(p);
        char line[256];
        if (len >= sizeof(line)) len = sizeof(line) - 1;
        memcpy(line, p, len);
        line[len] = '\0';
        trim_ws(line);

        if (strncmp(line, "c=IN IP4 ", 9) == 0) {
            safe_copy(ip, sizeof(ip), line + 9);
            char *sp = strchr(ip, '/');
            if (sp) *sp = '\0';
        } else if (strncmp(line, "m=audio ", 8) == 0) {
            int parsed_port = 0;
            char rest[128] = "";
            if (sscanf(line + 8, "%d %*s %127[^\r\n]", &parsed_port, rest) >= 1 && parsed_port > 0) {
                port = (uint16_t)parsed_port;
                /* Prefer PCMU (0) if offered, else PCMA (8) */
                char *tok = strtok(rest, " ");
                while (tok) {
                    int val = atoi(tok);
                    if (val == 0) {
                        pt = 0;
                        found_pt = 1;
                        break;
                    }
                    if (val == 8 && !found_pt) {
                        pt = 8;
                        found_pt = 1;
                    }
                    tok = strtok(NULL, " ");
                }
            }
        }
        if (!eol) break;
        p = eol + 1;
    }

    if (ip[0] != '\0' && port > 0) {
        safe_copy(g_remote_rtp_ip, sizeof(g_remote_rtp_ip), ip);
        g_remote_rtp_port = port;
        g_rtp_payload_type = pt;
    }
}

static void build_local_sdp(char *out, size_t out_sz) {
    char cip[64];
    uint16_t cport = 0;
    effective_contact_addr(cip, sizeof(cip), &cport);
    uint32_t sid = (uint32_t)time(NULL);
    snprintf(
        out,
        out_sz,
        "v=0\r\n"
        "o=%s %u %u IN IP4 %s\r\n"
        "s=MessengerCall\r\n"
        "c=IN IP4 %s\r\n"
        "t=0 0\r\n"
        "m=audio %u RTP/AVP 0 8 101\r\n"
        "a=rtpmap:0 PCMU/8000\r\n"
        "a=rtpmap:8 PCMA/8000\r\n"
        "a=rtpmap:101 telephone-event/8000\r\n"
        "a=fmtp:101 0-15\r\n"
        "a=ptime:20\r\n"
        "a=sendrecv\r\n",
        g_cfg_user[0] ? g_cfg_user : "user",
        (unsigned)sid,
        (unsigned)sid,
        cip,
        cip,
        (unsigned)g_rtp_local_port
    );
}

static void send_sip_udp(const char *packet) {
    if (g_sip_sock < 0 || !g_has_proxy_addr || !packet) return;
    sendto(
        g_sip_sock,
        packet,
        strlen(packet),
        0,
        (const struct sockaddr *)&g_proxy_addr,
        sizeof(struct sockaddr_in)
    );
}

static void send_sip_register(const char *auth_header_line) {
    char cip[64];
    uint16_t cport = 0;
    effective_contact_addr(cip, sizeof(cip), &cport);
    char branch[64];
    gen_hex_id(branch, sizeof(branch), 8);

    char pkt[2048];
    snprintf(
        pkt,
        sizeof(pkt),
        "REGISTER sip:%s SIP/2.0\r\n"
        "Via: SIP/2.0/UDP %s:%u;rport;branch=z9hG4bK%s\r\n"
        "Max-Forwards: 70\r\n"
        "From: <sip:%s@%s>;tag=%s\r\n"
        "To: <sip:%s@%s>\r\n"
        "Call-ID: %s\r\n"
        "CSeq: %u REGISTER\r\n"
        "Contact: <sip:%s@%s:%u>;expires=300\r\n"
        "Expires: 300\r\n"
        "User-Agent: Messenger-iOS935/1.0\r\n"
        "%s"
        "Content-Length: 0\r\n\r\n",
        g_cfg_domain,
        g_local_ip, (unsigned)g_local_port, branch,
        g_cfg_user, g_cfg_domain, g_reg_from_tag,
        g_cfg_user, g_cfg_domain,
        g_reg_call_id,
        (unsigned)g_reg_cseq++,
        g_cfg_user, cip, (unsigned)cport,
        auth_header_line ? auth_header_line : ""
    );
    g_last_reg_sent = time(NULL);
    send_sip_udp(pkt);
}

static void send_sip_invite(const char *auth_header_line) {
    char cip[64];
    uint16_t cport = 0;
    effective_contact_addr(cip, sizeof(cip), &cport);
    char branch[64];
    gen_hex_id(branch, sizeof(branch), 8);
    safe_copy(g_last_branch, sizeof(g_last_branch), branch);

    char sdp[1024];
    build_local_sdp(sdp, sizeof(sdp));

    char pkt[3072];
    snprintf(
        pkt,
        sizeof(pkt),
        "INVITE %s SIP/2.0\r\n"
        "Via: SIP/2.0/UDP %s:%u;rport;branch=z9hG4bK%s\r\n"
        "Max-Forwards: 70\r\n"
        "From: <sip:%s@%s>;tag=%s\r\n"
        "To: <%s>\r\n"
        "Call-ID: %s\r\n"
        "CSeq: %u INVITE\r\n"
        "Contact: <sip:%s@%s:%u>\r\n"
        "User-Agent: Messenger-iOS935/1.0\r\n"
        "Allow: INVITE, ACK, CANCEL, BYE, OPTIONS\r\n"
        "%s"
        "Content-Type: application/sdp\r\n"
        "Content-Length: %u\r\n\r\n%s",
        g_remote_uri,
        g_local_ip, (unsigned)g_local_port, branch,
        g_cfg_user, g_cfg_domain, g_from_tag,
        g_remote_uri,
        g_call_id,
        (unsigned)g_invite_cseq,
        g_cfg_user, cip, (unsigned)cport,
        auth_header_line ? auth_header_line : "",
        (unsigned)strlen(sdp),
        sdp
    );
    send_sip_udp(pkt);
}

static void send_sip_ack(const char *target_uri, uint32_t cseq, const char *via_branch_override, const char *routes) {
    char branch[64];
    if (via_branch_override && via_branch_override[0] != '\0') {
        safe_copy(branch, sizeof(branch), via_branch_override);
    } else {
        gen_hex_id(branch, sizeof(branch), 8);
    }
    char to_line[384];
    if (g_to_tag[0] != '\0') {
        snprintf(to_line, sizeof(to_line), "<%s>;tag=%s", g_remote_uri, g_to_tag);
    } else {
        snprintf(to_line, sizeof(to_line), "<%s>", g_remote_uri);
    }
    char pkt[2048];
    snprintf(
        pkt,
        sizeof(pkt),
        "ACK %s SIP/2.0\r\n"
        "Via: SIP/2.0/UDP %s:%u;rport;branch=z9hG4bK%s\r\n"
        "Max-Forwards: 70\r\n"
        "%s"
        "From: <sip:%s@%s>;tag=%s\r\n"
        "To: %s\r\n"
        "Call-ID: %s\r\n"
        "CSeq: %u ACK\r\n"
        "User-Agent: Messenger-iOS935/1.0\r\n"
        "Content-Length: 0\r\n\r\n",
        target_uri,
        g_local_ip, (unsigned)g_local_port, branch,
        routes ? routes : "",
        g_cfg_user, g_cfg_domain, g_from_tag,
        to_line,
        g_call_id,
        (unsigned)cseq
    );
    send_sip_udp(pkt);
}

static void send_sip_bye_or_cancel(int is_cancel) {
    char branch[64];
    if (is_cancel && g_last_branch[0] != '\0') {
        safe_copy(branch, sizeof(branch), g_last_branch);
    } else {
        gen_hex_id(branch, sizeof(branch), 8);
    }

    const char *method = is_cancel ? "CANCEL" : "BYE";
    const char *target = (!is_cancel && g_remote_contact[0] != '\0') ? g_remote_contact : g_remote_uri;
    uint32_t seq = is_cancel ? g_invite_cseq : (++g_invite_cseq);

    char pkt[2048];
    if (g_call_is_incoming && !is_cancel) {
        snprintf(
            pkt,
            sizeof(pkt),
            "BYE %s SIP/2.0\r\n"
            "Via: SIP/2.0/UDP %s:%u;rport;branch=z9hG4bK%s\r\n"
            "Max-Forwards: 70\r\n"
            "%s"
            "From: %s\r\n"
            "To: %s\r\n"
            "Call-ID: %s\r\n"
            "CSeq: %u BYE\r\n"
            "Content-Length: 0\r\n\r\n",
            target,
            g_local_ip, (unsigned)g_local_port, branch,
            g_route_hdrs,
            g_remote_to_hdr,
            g_remote_from_hdr,
            g_call_id,
            (unsigned)seq
        );
    } else {
        char to_line[384];
        if (g_to_tag[0] != '\0' && !is_cancel) {
            snprintf(to_line, sizeof(to_line), "<%s>;tag=%s", g_remote_uri, g_to_tag);
        } else {
            snprintf(to_line, sizeof(to_line), "<%s>", g_remote_uri);
        }
        snprintf(
            pkt,
            sizeof(pkt),
            "%s %s SIP/2.0\r\n"
            "Via: SIP/2.0/UDP %s:%u;rport;branch=z9hG4bK%s\r\n"
            "Max-Forwards: 70\r\n"
            "%s"
            "From: <sip:%s@%s>;tag=%s\r\n"
            "To: %s\r\n"
            "Call-ID: %s\r\n"
            "CSeq: %u %s\r\n"
            "Content-Length: 0\r\n\r\n",
            method, target,
            g_local_ip, (unsigned)g_local_port, branch,
            is_cancel ? "" : g_route_hdrs,
            g_cfg_user, g_cfg_domain, g_from_tag,
            to_line,
            g_call_id,
            (unsigned)seq, method
        );
    }
    send_sip_udp(pkt);
}

static void handle_sip_message(const char *msg) {
    char first_line[256] = "";
    const char *eol = strstr(msg, "\r\n");
    size_t flen = eol ? (size_t)(eol - msg) : strlen(msg);
    if (flen >= sizeof(first_line)) flen = sizeof(first_line) - 1;
    memcpy(first_line, msg, flen);
    first_line[flen] = '\0';

    /* Learn NAT public IP:port from Via received= / rport= */
    char via_val[512];
    if (find_sip_header(msg, "Via", via_val, sizeof(via_val))) {
        char rcv[64], rp[16];
        extract_param(via_val, "received", rcv, sizeof(rcv));
        extract_param(via_val, "rport", rp, sizeof(rp));
        if (rcv[0] != '\0') safe_copy(g_public_ip, sizeof(g_public_ip), rcv);
        if (rp[0] != '\0' && atoi(rp) > 0) g_public_port = (uint16_t)atoi(rp);
    }

    if (strncmp(first_line, "SIP/2.0 ", 8) == 0) {
        int code = atoi(first_line + 8);
        char cseq_hdr[128] = "";
        find_sip_header(msg, "CSeq", cseq_hdr, sizeof(cseq_hdr));
        uint32_t cseq_num = (uint32_t)strtoul(cseq_hdr, NULL, 10);

        if (strstr(cseq_hdr, "REGISTER") != NULL) {
            if (code == 200) {
                g_reg_state = SIP_REG_REGISTERED;
                g_auth_retries = 0;
                if (g_call_state == SIP_CALL_IDLE) {
                    snprintf(g_status_text, sizeof(g_status_text), "Connected (%s@%s)", g_cfg_user, g_cfg_domain);
                }
            } else if ((code == 401 || code == 407) && g_auth_retries < 2) {
                char chal[512];
                const char *hdr_in = (code == 407) ? "Proxy-Authenticate" : "WWW-Authenticate";
                const char *hdr_out = (code == 407) ? "Proxy-Authorization" : "Authorization";
                if (find_sip_header(msg, hdr_in, chal, sizeof(chal))) {
                    char reg_uri[160];
                    snprintf(reg_uri, sizeof(reg_uri), "sip:%s", g_cfg_domain);
                    char auth_line[768];
                    build_digest_header(hdr_out, "REGISTER", reg_uri, chal, auth_line, sizeof(auth_line));
                    g_auth_retries++;
                    send_sip_register(auth_line);
                }
            } else if (code >= 400) {
                g_reg_state = SIP_REG_ERROR;
                g_auth_retries = 0;
                snprintf(g_status_text, sizeof(g_status_text), "SIP Error %d", code);
            }
            return;
        }

        if (strstr(cseq_hdr, "INVITE") != NULL) {
            char cid[128] = "";
            find_sip_header(msg, "Call-ID", cid, sizeof(cid));
            if (strcmp(cid, g_call_id) != 0) return;

            char to_hdr[384] = "";
            if (find_sip_header(msg, "To", to_hdr, sizeof(to_hdr))) {
                extract_param(to_hdr, "tag", g_to_tag, sizeof(g_to_tag));
            }

            if (code == 100) {
                snprintf(g_status_text, sizeof(g_status_text), "Calling...");
            } else if (code == 180 || code == 183) {
                g_call_state = SIP_CALL_RINGING_OUT;
                snprintf(g_status_text, sizeof(g_status_text), "Ringing...");
                parse_sdp(msg);
            } else if (code == 200) {
                char contact_hdr[256] = "";
                if (find_sip_header(msg, "Contact", contact_hdr, sizeof(contact_hdr))) {
                    extract_sip_uri(contact_hdr, g_remote_contact, sizeof(g_remote_contact));
                }
                collect_all_headers(msg, "Record-Route", g_route_hdrs, sizeof(g_route_hdrs), 1);
                parse_sdp(msg);
                const char *ack_target = (g_remote_contact[0] != '\0') ? g_remote_contact : g_remote_uri;
                send_sip_ack(ack_target, cseq_num, NULL, g_route_hdrs);
                g_call_state = SIP_CALL_CONNECTED;
                g_call_connect_time = time(NULL);
                g_auth_retries = 0;
                snprintf(g_status_text, sizeof(g_status_text), "Connected");
                pthread_mutex_unlock(&g_sip_lock);
                start_media_session();
                pthread_mutex_lock(&g_sip_lock);
            } else if ((code == 401 || code == 407) && g_auth_retries < 2) {
                send_sip_ack(g_remote_uri, cseq_num, g_last_branch, NULL);
                char chal[512];
                const char *hdr_in = (code == 407) ? "Proxy-Authenticate" : "WWW-Authenticate";
                const char *hdr_out = (code == 407) ? "Proxy-Authorization" : "Authorization";
                if (find_sip_header(msg, hdr_in, chal, sizeof(chal))) {
                    char auth_line[768];
                    build_digest_header(hdr_out, "INVITE", g_remote_uri, chal, auth_line, sizeof(auth_line));
                    g_auth_retries++;
                    g_invite_cseq++;
                    send_sip_invite(auth_line);
                }
            } else if (code >= 400) {
                send_sip_ack(g_remote_uri, cseq_num, g_last_branch, NULL);
                g_call_state = SIP_CALL_ENDED;
                g_auth_retries = 0;
                snprintf(g_status_text, sizeof(g_status_text), "Call failed (%d)", code);
                pthread_mutex_unlock(&g_sip_lock);
                stop_media_session();
                pthread_mutex_lock(&g_sip_lock);
            }
        }
        return;
    }

    /* Incoming SIP Request */
    if (strncmp(first_line, "INVITE ", 7) == 0) {
        char vias[1024] = "", from_h[384] = "", to_h[384] = "", cid[128] = "", cseq_h[128] = "";
        collect_all_headers(msg, "Via", vias, sizeof(vias), 0);
        find_sip_header(msg, "From", from_h, sizeof(from_h));
        find_sip_header(msg, "To", to_h, sizeof(to_h));
        find_sip_header(msg, "Call-ID", cid, sizeof(cid));
        find_sip_header(msg, "CSeq", cseq_h, sizeof(cseq_h));

        if (g_call_state != SIP_CALL_IDLE && g_call_state != SIP_CALL_ENDED && strcmp(cid, g_call_id) != 0) {
            char busy[1536];
            snprintf(
                busy, sizeof(busy),
                "SIP/2.0 486 Busy Here\r\n%sFrom: %s\r\nTo: %s\r\nCall-ID: %s\r\nCSeq: %s\r\nContent-Length: 0\r\n\r\n",
                vias, from_h, to_h, cid, cseq_h
            );
            send_sip_udp(busy);
            return;
        }

        g_call_is_incoming = 1;
        g_call_state = SIP_CALL_RINGING_IN;
        safe_copy(g_call_id, sizeof(g_call_id), cid);
        safe_copy(g_in_via_hdr, sizeof(g_in_via_hdr), vias);
        safe_copy(g_in_cseq_hdr, sizeof(g_in_cseq_hdr), cseq_h);
        safe_copy(g_remote_from_hdr, sizeof(g_remote_from_hdr), from_h);
        gen_hex_id(g_from_tag, sizeof(g_from_tag), 6);
        if (strstr(to_h, ";tag=") == NULL) {
            snprintf(g_remote_to_hdr, sizeof(g_remote_to_hdr), "%s;tag=%s", to_h, g_from_tag);
        } else {
            safe_copy(g_remote_to_hdr, sizeof(g_remote_to_hdr), to_h);
        }
        extract_sip_uri(from_h, g_remote_uri, sizeof(g_remote_uri));

        char contact_h[256] = "";
        if (find_sip_header(msg, "Contact", contact_h, sizeof(contact_h))) {
            extract_sip_uri(contact_h, g_remote_contact, sizeof(g_remote_contact));
        } else {
            safe_copy(g_remote_contact, sizeof(g_remote_contact), g_remote_uri);
        }
        collect_all_headers(msg, "Record-Route", g_record_route_hdrs, sizeof(g_record_route_hdrs), 0);
        collect_all_headers(msg, "Record-Route", g_route_hdrs, sizeof(g_route_hdrs), 2);
        parse_sdp(msg);
        snprintf(g_status_text, sizeof(g_status_text), "Incoming call");

        char cip[64];
        uint16_t cport = 0;
        effective_contact_addr(cip, sizeof(cip), &cport);

        char resp[2048];
        snprintf(
            resp, sizeof(resp),
            "SIP/2.0 180 Ringing\r\n%sFrom: %s\r\nTo: %s\r\nCall-ID: %s\r\nCSeq: %s\r\nContact: <sip:%s@%s:%u>\r\nContent-Length: 0\r\n\r\n",
            vias, from_h, g_remote_to_hdr, cid, cseq_h, g_cfg_user, cip, (unsigned)cport
        );
        send_sip_udp(resp);
    } else if (strncmp(first_line, "BYE ", 4) == 0) {
        char vias[1024] = "", from_h[384] = "", to_h[384] = "", cid[128] = "", cseq_h[128] = "";
        collect_all_headers(msg, "Via", vias, sizeof(vias), 0);
        find_sip_header(msg, "From", from_h, sizeof(from_h));
        find_sip_header(msg, "To", to_h, sizeof(to_h));
        find_sip_header(msg, "Call-ID", cid, sizeof(cid));
        find_sip_header(msg, "CSeq", cseq_h, sizeof(cseq_h));
        char ok[1536];
        snprintf(
            ok, sizeof(ok),
            "SIP/2.0 200 OK\r\n%sFrom: %s\r\nTo: %s\r\nCall-ID: %s\r\nCSeq: %s\r\nContent-Length: 0\r\n\r\n",
            vias, from_h, to_h, cid, cseq_h
        );
        send_sip_udp(ok);
        if (strcmp(cid, g_call_id) == 0) {
            g_call_state = SIP_CALL_ENDED;
            snprintf(g_status_text, sizeof(g_status_text), "Call ended");
            pthread_mutex_unlock(&g_sip_lock);
            stop_media_session();
            pthread_mutex_lock(&g_sip_lock);
        }
    } else if (strncmp(first_line, "CANCEL ", 7) == 0) {
        char vias[1024] = "", from_h[384] = "", to_h[384] = "", cid[128] = "", cseq_h[128] = "";
        collect_all_headers(msg, "Via", vias, sizeof(vias), 0);
        find_sip_header(msg, "From", from_h, sizeof(from_h));
        find_sip_header(msg, "To", to_h, sizeof(to_h));
        find_sip_header(msg, "Call-ID", cid, sizeof(cid));
        find_sip_header(msg, "CSeq", cseq_h, sizeof(cseq_h));
        char ok[1536];
        snprintf(
            ok, sizeof(ok),
            "SIP/2.0 200 OK\r\n%sFrom: %s\r\nTo: %s\r\nCall-ID: %s\r\nCSeq: %s\r\nContent-Length: 0\r\n\r\n",
            vias, from_h, to_h, cid, cseq_h
        );
        send_sip_udp(ok);
        if (strcmp(cid, g_call_id) == 0 && g_call_state == SIP_CALL_RINGING_IN) {
            char term[1536];
            snprintf(
                term, sizeof(term),
                "SIP/2.0 487 Request Terminated\r\n%sFrom: %s\r\nTo: %s\r\nCall-ID: %s\r\nCSeq: %s\r\nContent-Length: 0\r\n\r\n",
                g_in_via_hdr, g_remote_from_hdr, g_remote_to_hdr, g_call_id, g_in_cseq_hdr
            );
            send_sip_udp(term);
            g_call_state = SIP_CALL_ENDED;
            snprintf(g_status_text, sizeof(g_status_text), "Missed call");
        }
    } else if (strncmp(first_line, "OPTIONS ", 8) == 0) {
        char vias[1024] = "", from_h[384] = "", to_h[384] = "", cid[128] = "", cseq_h[128] = "";
        collect_all_headers(msg, "Via", vias, sizeof(vias), 0);
        find_sip_header(msg, "From", from_h, sizeof(from_h));
        find_sip_header(msg, "To", to_h, sizeof(to_h));
        find_sip_header(msg, "Call-ID", cid, sizeof(cid));
        find_sip_header(msg, "CSeq", cseq_h, sizeof(cseq_h));
        char ok[1536];
        snprintf(
            ok, sizeof(ok),
            "SIP/2.0 200 OK\r\n%sFrom: %s\r\nTo: %s\r\nCall-ID: %s\r\nCSeq: %s\r\nAllow: INVITE, ACK, CANCEL, BYE, OPTIONS\r\nContent-Length: 0\r\n\r\n",
            vias, from_h, to_h, cid, cseq_h
        );
        send_sip_udp(ok);
    }
}

static void *sip_worker_loop(void *arg) {
    (void)arg;
    char buf[4096];

    pthread_mutex_lock(&g_sip_lock);
    detect_local_ip();
    if (!resolve_sip_proxy()) {
        g_reg_state = SIP_REG_ERROR;
        snprintf(g_status_text, sizeof(g_status_text), "DNS failed for %s", g_cfg_domain);
        pthread_mutex_unlock(&g_sip_lock);
        return NULL;
    }
    send_sip_register(NULL);
    g_last_keepalive_sent = time(NULL);
    pthread_mutex_unlock(&g_sip_lock);

    while (1) {
        int running = 0;
        int sock = -1;
        pthread_mutex_lock(&g_sip_lock);
        running = g_sip_running;
        sock = g_sip_sock;
        if (running && sock >= 0) {
            time_t now = time(NULL);
            if (now - g_last_reg_sent >= 120) {
                g_auth_retries = 0;
                send_sip_register(NULL);
            } else if (now - g_last_keepalive_sent >= 25 && g_has_proxy_addr) {
                sendto(sock, "\r\n\r\n", 4, 0, (const struct sockaddr *)&g_proxy_addr, sizeof(struct sockaddr_in));
                g_last_keepalive_sent = now;
            }
        }
        pthread_mutex_unlock(&g_sip_lock);

        if (!running || sock < 0) break;

        fd_set fds;
        FD_ZERO(&fds);
        FD_SET(sock, &fds);
        struct timeval tv;
        tv.tv_sec = 0;
        tv.tv_usec = 150000;
        int rc = select(sock + 1, &fds, NULL, NULL, &tv);
        if (rc > 0) {
            struct sockaddr_in from;
            socklen_t flen = sizeof(from);
            ssize_t n = recvfrom(sock, buf, sizeof(buf) - 1, 0, (struct sockaddr *)&from, &flen);
            if (n > 8) {
                buf[n] = '\0';
                pthread_mutex_lock(&g_sip_lock);
                handle_sip_message(buf);
                pthread_mutex_unlock(&g_sip_lock);
            }
        }
    }
    return NULL;
}

void sip_engine_configure(
    const char *username,
    const char *password,
    const char *domain,
    const char *proxy_host,
    int32_t port
) {
    sip_engine_stop();
    if (!username || username[0] == '\0' || !password || password[0] == '\0' || !domain || domain[0] == '\0') {
        return;
    }

    int s = socket(AF_INET, SOCK_DGRAM, 0);
    if (s < 0) return;

    struct sockaddr_in sa;
    memset(&sa, 0, sizeof(sa));
    sa.sin_family = AF_INET;
    sa.sin_addr.s_addr = INADDR_ANY;
    sa.sin_port = 0;
    if (bind(s, (struct sockaddr *)&sa, sizeof(sa)) != 0) {
        close(s);
        return;
    }
    socklen_t slen = sizeof(sa);
    uint16_t bound_port = 5060;
    if (getsockname(s, (struct sockaddr *)&sa, &slen) == 0) {
        bound_port = ntohs(sa.sin_port);
    }

    pthread_mutex_lock(&g_sip_lock);
    safe_copy(g_cfg_user, sizeof(g_cfg_user), username);
    safe_copy(g_cfg_pass, sizeof(g_cfg_pass), password);
    safe_copy(g_cfg_domain, sizeof(g_cfg_domain), domain);
    safe_copy(g_cfg_proxy, sizeof(g_cfg_proxy), proxy_host ? proxy_host : "");
    g_cfg_port = (port > 0) ? port : 5060;
    g_local_port = bound_port;
    g_public_ip[0] = '\0';
    g_public_port = 0;
    g_sip_sock = s;
    g_sip_running = 1;
    g_reg_state = SIP_REG_REGISTERING;
    g_call_state = SIP_CALL_IDLE;
    g_auth_retries = 0;
    g_reg_cseq = 1;
    gen_hex_id(g_reg_call_id, sizeof(g_reg_call_id), 12);
    gen_hex_id(g_reg_from_tag, sizeof(g_reg_from_tag), 6);
    snprintf(g_status_text, sizeof(g_status_text), "Connecting...");
    pthread_mutex_unlock(&g_sip_lock);

    pthread_create(&g_sip_thread, NULL, sip_worker_loop, NULL);
}

void sip_engine_stop(void) {
    stop_media_session();

    int was_running = 0;
    pthread_t sip_t;
    int s = -1;

    pthread_mutex_lock(&g_sip_lock);
    was_running = g_sip_running;
    g_sip_running = 0;
    sip_t = g_sip_thread;
    s = g_sip_sock;
    g_sip_sock = -1;
    g_reg_state = SIP_REG_IDLE;
    g_call_state = SIP_CALL_IDLE;
    g_status_text[0] = '\0';
    pthread_mutex_unlock(&g_sip_lock);

    if (s >= 0) {
        close(s);
    }
    if (was_running) {
        pthread_join(sip_t, NULL);
    }
}

int32_t sip_engine_start_call(const char *target_sip_uri) {
    if (!target_sip_uri || target_sip_uri[0] == '\0') return 0;

    pthread_mutex_lock(&g_sip_lock);
    if (!g_sip_running || g_sip_sock < 0) {
        pthread_mutex_unlock(&g_sip_lock);
        return 0;
    }
    if (!g_has_proxy_addr && !resolve_sip_proxy()) {
        pthread_mutex_unlock(&g_sip_lock);
        return 0;
    }

    char clean[256];
    safe_copy(clean, sizeof(clean), target_sip_uri);
    trim_ws(clean);
    if (strncmp(clean, "sip:", 4) == 0) {
        snprintf(g_remote_uri, sizeof(g_remote_uri), "%s", clean);
    } else if (strchr(clean, '@') != NULL) {
        snprintf(g_remote_uri, sizeof(g_remote_uri), "sip:%s", clean);
    } else {
        snprintf(g_remote_uri, sizeof(g_remote_uri), "sip:%s@%s", clean, g_cfg_domain);
    }

    if (!ensure_rtp_socket_bound()) {
        pthread_mutex_unlock(&g_sip_lock);
        return 0;
    }

    g_call_is_incoming = 0;
    g_call_state = SIP_CALL_CALLING;
    g_is_muted = 0;
    g_auth_retries = 0;
    g_invite_cseq = 100;
    g_to_tag[0] = '\0';
    g_remote_contact[0] = '\0';
    g_record_route_hdrs[0] = '\0';
    g_route_hdrs[0] = '\0';
    g_remote_rtp_ip[0] = '\0';
    g_remote_rtp_port = 0;
    g_call_connect_time = 0;
    gen_hex_id(g_call_id, sizeof(g_call_id), 12);
    gen_hex_id(g_from_tag, sizeof(g_from_tag), 6);
    snprintf(g_status_text, sizeof(g_status_text), "Calling...");
    send_sip_invite(NULL);
    pthread_mutex_unlock(&g_sip_lock);
    return 1;
}

int32_t sip_engine_answer_call(void) {
    pthread_mutex_lock(&g_sip_lock);
    if (g_call_state != SIP_CALL_RINGING_IN || !g_sip_running) {
        pthread_mutex_unlock(&g_sip_lock);
        return 0;
    }
    if (!ensure_rtp_socket_bound()) {
        pthread_mutex_unlock(&g_sip_lock);
        return 0;
    }

    char cip[64];
    uint16_t cport = 0;
    effective_contact_addr(cip, sizeof(cip), &cport);

    char sdp[1024];
    build_local_sdp(sdp, sizeof(sdp));

    char ok[3072];
    snprintf(
        ok, sizeof(ok),
        "SIP/2.0 200 OK\r\n%s%sFrom: %s\r\nTo: %s\r\nCall-ID: %s\r\nCSeq: %s\r\nContact: <sip:%s@%s:%u>\r\nAllow: INVITE, ACK, CANCEL, BYE, OPTIONS\r\nContent-Type: application/sdp\r\nContent-Length: %u\r\n\r\n%s",
        g_in_via_hdr,
        g_record_route_hdrs,
        g_remote_from_hdr,
        g_remote_to_hdr,
        g_call_id,
        g_in_cseq_hdr,
        g_cfg_user, cip, (unsigned)cport,
        (unsigned)strlen(sdp),
        sdp
    );
    send_sip_udp(ok);
    g_call_state = SIP_CALL_CONNECTED;
    g_call_connect_time = time(NULL);
    g_is_muted = 0;
    snprintf(g_status_text, sizeof(g_status_text), "Connected");
    pthread_mutex_unlock(&g_sip_lock);

    start_media_session();
    return 1;
}

void sip_engine_hangup_or_decline(void) {
    pthread_mutex_lock(&g_sip_lock);
    int st = g_call_state;
    if (st == SIP_CALL_CONNECTED) {
        send_sip_bye_or_cancel(0);
    } else if (st == SIP_CALL_CALLING || st == SIP_CALL_RINGING_OUT) {
        send_sip_bye_or_cancel(1);
    } else if (st == SIP_CALL_RINGING_IN) {
        char busy[1536];
        snprintf(
            busy, sizeof(busy),
            "SIP/2.0 486 Busy Here\r\n%sFrom: %s\r\nTo: %s\r\nCall-ID: %s\r\nCSeq: %s\r\nContent-Length: 0\r\n\r\n",
            g_in_via_hdr, g_remote_from_hdr, g_remote_to_hdr, g_call_id, g_in_cseq_hdr
        );
        send_sip_udp(busy);
    }
    g_call_state = SIP_CALL_IDLE;
    g_call_connect_time = 0;
    g_status_text[0] = '\0';
    pthread_mutex_unlock(&g_sip_lock);

    stop_media_session();
}

void sip_engine_set_muted(int32_t muted) {
    pthread_mutex_lock(&g_sip_lock);
    g_is_muted = muted ? 1 : 0;
    pthread_mutex_unlock(&g_sip_lock);
}

void sip_engine_get_status(SipCallStatus *out_status) {
    if (!out_status) return;
    memset(out_status, 0, sizeof(SipCallStatus));

    pthread_mutex_lock(&g_sip_lock);
    out_status->reg_state = g_reg_state;
    out_status->call_state = g_call_state;
    out_status->is_muted = g_is_muted;
    out_status->rx_packets = g_rx_packets;
    out_status->tx_packets = g_tx_packets;
    if (g_call_state == SIP_CALL_CONNECTED && g_call_connect_time > 0) {
        time_t diff = time(NULL) - g_call_connect_time;
        out_status->call_duration_sec = (diff > 0) ? (int32_t)diff : 0;
    }
    safe_copy(out_status->remote_uri, sizeof(out_status->remote_uri), g_remote_uri);
    safe_copy(out_status->status_text, sizeof(out_status->status_text), g_status_text);
    pthread_mutex_unlock(&g_sip_lock);
}

/* ============================================================================
 * Cloud Browser TLS WebSocket Live PCM Audio Client (Port 443 / OpenSSL 3)
 * ============================================================================ */
static void b64_encode_16(const uint8_t in[16], char out[25]) {
    static const char tbl[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    int j = 0;
    for (int i = 0; i < 16; i += 3) {
        uint32_t b0 = in[i];
        uint32_t b1 = (i + 1 < 16) ? in[i + 1] : 0;
        uint32_t b2 = (i + 2 < 16) ? in[i + 2] : 0;
        uint32_t triple = (b0 << 16) | (b1 << 8) | b2;
        out[j++] = tbl[(triple >> 18) & 0x3F];
        out[j++] = tbl[(triple >> 12) & 0x3F];
        out[j++] = (i + 1 < 16) ? tbl[(triple >> 6) & 0x3F] : '=';
        out[j++] = (i + 2 < 16) ? tbl[triple & 0x3F] : '=';
    }
    out[j] = '\0';
}

static int parse_ws_url(const char *raw_url, int *out_use_tls, char *out_host, size_t host_sz, int *out_port, char *out_base_path, size_t path_sz) {
    *out_use_tls = 1;
    *out_port = 443;
    out_host[0] = '\0';
    out_base_path[0] = '\0';
    if (!raw_url) return 0;

    const char *p = raw_url;
    if (strncmp(p, "https://", 8) == 0 || strncmp(p, "wss://", 6) == 0) {
        *out_use_tls = 1;
        *out_port = 443;
        p = strstr(p, "://") + 3;
    } else if (strncmp(p, "http://", 7) == 0 || strncmp(p, "ws://", 5) == 0) {
        *out_use_tls = 0;
        *out_port = 80;
        p = strstr(p, "://") + 3;
    }

    const char *slash = strchr(p, '/');
    size_t hostport_len = slash ? (size_t)(slash - p) : strlen(p);
    if (hostport_len == 0 || hostport_len >= host_sz) return 0;

    char hostport[256];
    if (hostport_len >= sizeof(hostport)) return 0;
    memcpy(hostport, p, hostport_len);
    hostport[hostport_len] = '\0';

    char *colon = strchr(hostport, ':');
    if (colon) {
        *colon = '\0';
        int parsed_p = atoi(colon + 1);
        if (parsed_p > 0) *out_port = parsed_p;
    }
    safe_copy(out_host, host_sz, hostport);

    if (slash) {
        safe_copy(out_base_path, path_sz, slash);
        size_t blen = strlen(out_base_path);
        while (blen > 0 && out_base_path[blen - 1] == '/') {
            out_base_path[--blen] = '\0';
        }
    }
    return (out_host[0] != '\0');
}

static int io_write_all(int sock, SSL *ssl, const uint8_t *data, size_t len) {
    size_t sent = 0;
    int retries = 0;
    while (sent < len && retries < 40) {
        int n = 0;
        if (ssl) {
            n = SSL_write(ssl, data + sent, (int)(len - sent));
            if (n <= 0) {
                int err = SSL_get_error(ssl, n);
                if (err == SSL_ERROR_WANT_WRITE || err == SSL_ERROR_WANT_READ) {
                    usleep(2000);
                    retries++;
                    continue;
                }
                return -1;
            }
        } else {
            n = (int)send(sock, data + sent, len - sent, 0);
            if (n <= 0) {
                if (errno == EAGAIN || errno == EWOULDBLOCK) {
                    usleep(2000);
                    retries++;
                    continue;
                }
                return -1;
            }
        }
        sent += (size_t)n;
    }
    return (sent == len) ? 0 : -1;
}

static void send_ws_masked_frame(int sock, SSL *ssl, uint8_t opcode, const uint8_t *payload, size_t plen) {
    uint8_t hdr[14];
    size_t hlen = 0;
    hdr[0] = (uint8_t)(0x80 | (opcode & 0x0F));
    if (plen < 126) {
        hdr[1] = (uint8_t)(0x80 | plen);
        hlen = 2;
    } else {
        hdr[1] = (uint8_t)(0x80 | 126);
        hdr[2] = (uint8_t)((plen >> 8) & 0xFF);
        hdr[3] = (uint8_t)(plen & 0xFF);
        hlen = 4;
    }
    uint8_t mask[4] = {0x3A, 0x71, 0xC9, 0x54};
    memcpy(hdr + hlen, mask, 4);
    hlen += 4;

    uint8_t frame[512];
    if (hlen + plen <= sizeof(frame)) {
        memcpy(frame, hdr, hlen);
        for (size_t i = 0; i < plen; i++) {
            frame[hlen + i] = payload[i] ^ mask[i & 3];
        }
        io_write_all(sock, ssl, frame, hlen + plen);
    }
}

static void *cloud_audio_worker(void *arg) {
    uint32_t my_gen = (uint32_t)(uintptr_t)arg;
    char url_copy[512], token_copy[256];
    pthread_mutex_lock(&g_cloud_lock);
    if (my_gen != g_cloud_gen || !g_cloud_active) {
        pthread_mutex_unlock(&g_cloud_lock);
        return NULL;
    }
    safe_copy(url_copy, sizeof(url_copy), g_cloud_url);
    safe_copy(token_copy, sizeof(token_copy), g_cloud_token);
    pthread_mutex_unlock(&g_cloud_lock);

    int use_tls = 1, port = 443;
    char host[256], base_path[256];
    if (!parse_ws_url(url_copy, &use_tls, host, sizeof(host), &port, base_path, sizeof(base_path))) {
        pthread_mutex_lock(&g_cloud_lock);
        if (my_gen == g_cloud_gen) {
            g_cloud_state = 3;
            snprintf(g_cloud_status_text, sizeof(g_cloud_status_text), "Invalid Cloud URL");
        }
        pthread_mutex_unlock(&g_cloud_lock);
        return NULL;
    }

    char port_str[16];
    snprintf(port_str, sizeof(port_str), "%d", port);
    struct addrinfo hints, *res = NULL;
    memset(&hints, 0, sizeof(hints));
    hints.ai_family = AF_INET;
    hints.ai_socktype = SOCK_STREAM;
    if (getaddrinfo(host, port_str, &hints, &res) != 0 || !res) {
        pthread_mutex_lock(&g_cloud_lock);
        if (my_gen == g_cloud_gen) {
            g_cloud_state = 3;
            snprintf(g_cloud_status_text, sizeof(g_cloud_status_text), "DNS failed for %s", host);
        }
        pthread_mutex_unlock(&g_cloud_lock);
        return NULL;
    }

    pthread_mutex_lock(&g_cloud_lock);
    int still_valid = (my_gen == g_cloud_gen && g_cloud_active);
    pthread_mutex_unlock(&g_cloud_lock);
    if (!still_valid) {
        freeaddrinfo(res);
        return NULL;
    }

    int sock = socket(AF_INET, SOCK_STREAM, 0);
    if (sock < 0) {
        freeaddrinfo(res);
        pthread_mutex_lock(&g_cloud_lock);
        if (my_gen == g_cloud_gen) {
            g_cloud_state = 3;
            snprintf(g_cloud_status_text, sizeof(g_cloud_status_text), "Socket error");
        }
        pthread_mutex_unlock(&g_cloud_lock);
        return NULL;
    }

    /* Non-blocking connect with 5s bounded wait so stop() aborts instantly */
    int orig_flags = fcntl(sock, F_GETFL, 0);
    if (orig_flags >= 0) fcntl(sock, F_SETFL, orig_flags | O_NONBLOCK);
    int conn_rc = connect(sock, res->ai_addr, res->ai_addrlen);
    freeaddrinfo(res);
    int conn_ok = (conn_rc == 0);
    if (!conn_ok && errno == EINPROGRESS) {
        for (int tries = 0; tries < 25; tries++) {
            pthread_mutex_lock(&g_cloud_lock);
            still_valid = (my_gen == g_cloud_gen && g_cloud_active);
            pthread_mutex_unlock(&g_cloud_lock);
            if (!still_valid) break;
            fd_set wfds;
            FD_ZERO(&wfds);
            FD_SET(sock, &wfds);
            struct timeval ctv;
            ctv.tv_sec = 0;
            ctv.tv_usec = 200000;
            int sel = select(sock + 1, NULL, &wfds, NULL, &ctv);
            if (sel > 0) {
                int so_err = 0;
                socklen_t slen = sizeof(so_err);
                if (getsockopt(sock, SOL_SOCKET, SO_ERROR, &so_err, &slen) == 0 && so_err == 0) {
                    conn_ok = 1;
                }
                break;
            } else if (sel < 0 && errno != EINTR) {
                break;
            }
        }
    }
    if (!conn_ok) {
        close(sock);
        pthread_mutex_lock(&g_cloud_lock);
        if (my_gen == g_cloud_gen && g_cloud_active) {
            g_cloud_state = 3;
            snprintf(g_cloud_status_text, sizeof(g_cloud_status_text), "Connect timeout (%s:%d)", host, port);
        }
        pthread_mutex_unlock(&g_cloud_lock);
        return NULL;
    }

    if (orig_flags >= 0) fcntl(sock, F_SETFL, orig_flags & ~O_NONBLOCK);
    struct timeval io_tv;
    io_tv.tv_sec = 5;
    io_tv.tv_usec = 0;
    setsockopt(sock, SOL_SOCKET, SO_RCVTIMEO, &io_tv, sizeof(io_tv));
    setsockopt(sock, SOL_SOCKET, SO_SNDTIMEO, &io_tv, sizeof(io_tv));
    int nodelay = 1;
    setsockopt(sock, IPPROTO_TCP, TCP_NODELAY, &nodelay, sizeof(nodelay));
#ifdef SO_NOSIGPIPE
    int nosig = 1;
    setsockopt(sock, SOL_SOCKET, SO_NOSIGPIPE, &nosig, sizeof(nosig));
#endif

    pthread_mutex_lock(&g_cloud_lock);
    if (my_gen != g_cloud_gen || !g_cloud_active) {
        pthread_mutex_unlock(&g_cloud_lock);
        close(sock);
        return NULL;
    }
    g_cloud_sock = sock;
    pthread_mutex_unlock(&g_cloud_lock);

    SSL_CTX *ctx = NULL;
    SSL *ssl = NULL;
    if (use_tls) {
        ctx = SSL_CTX_new(TLS_client_method());
        if (!ctx) {
            pthread_mutex_lock(&g_cloud_lock);
            if (my_gen == g_cloud_gen) {
                g_cloud_sock = -1;
                g_cloud_state = 3;
                snprintf(g_cloud_status_text, sizeof(g_cloud_status_text), "TLS init failed");
            }
            pthread_mutex_unlock(&g_cloud_lock);
            close(sock);
            return NULL;
        }
        ssl = SSL_new(ctx);
        SSL_set_tlsext_host_name(ssl, host);
        SSL_set_fd(ssl, sock);
        if (SSL_connect(ssl) != 1) {
            SSL_free(ssl);
            SSL_CTX_free(ctx);
            pthread_mutex_lock(&g_cloud_lock);
            if (my_gen == g_cloud_gen) {
                g_cloud_sock = -1;
                if (g_cloud_active) {
                    g_cloud_state = 3;
                    snprintf(g_cloud_status_text, sizeof(g_cloud_status_text), "TLS handshake failed");
                }
            }
            pthread_mutex_unlock(&g_cloud_lock);
            close(sock);
            return NULL;
        }
    }

    uint8_t rnd[16];
    for (int i = 0; i < 16; i++) rnd[i] = (uint8_t)(rand() ^ (int)time(NULL));
    char ws_key[25];
    b64_encode_16(rnd, ws_key);

    char req[1024];
    if (token_copy[0] != '\0') {
        snprintf(
            req, sizeof(req),
            "GET %s/audio?token=%s HTTP/1.1\r\n"
            "Host: %s\r\n"
            "Upgrade: websocket\r\n"
            "Connection: Upgrade\r\n"
            "Sec-WebSocket-Key: %s\r\n"
            "Sec-WebSocket-Version: 13\r\n\r\n",
            base_path, token_copy, host, ws_key
        );
    } else {
        snprintf(
            req, sizeof(req),
            "GET %s/audio HTTP/1.1\r\n"
            "Host: %s\r\n"
            "Upgrade: websocket\r\n"
            "Connection: Upgrade\r\n"
            "Sec-WebSocket-Key: %s\r\n"
            "Sec-WebSocket-Version: 13\r\n\r\n",
            base_path, host, ws_key
        );
    }

    if (io_write_all(sock, ssl, (const uint8_t *)req, strlen(req)) != 0) {
        if (ssl) { SSL_free(ssl); SSL_CTX_free(ctx); }
        pthread_mutex_lock(&g_cloud_lock);
        if (my_gen == g_cloud_gen) {
            g_cloud_sock = -1;
            if (g_cloud_active) {
                g_cloud_state = 3;
                snprintf(g_cloud_status_text, sizeof(g_cloud_status_text), "WS upgrade send failed");
            }
        }
        pthread_mutex_unlock(&g_cloud_lock);
        close(sock);
        return NULL;
    }

    char hdr_buf[1024];
    size_t hdr_len = 0;
    int got_101 = 0;
    while (hdr_len < sizeof(hdr_buf) - 1) {
        pthread_mutex_lock(&g_cloud_lock);
        int active_hdr = (my_gen == g_cloud_gen && g_cloud_active);
        pthread_mutex_unlock(&g_cloud_lock);
        if (!active_hdr) break;
        int r = ssl
            ? SSL_read(ssl, hdr_buf + hdr_len, (int)(sizeof(hdr_buf) - 1 - hdr_len))
            : (int)recv(sock, hdr_buf + hdr_len, sizeof(hdr_buf) - 1 - hdr_len, 0);
        if (r <= 0) break;
        hdr_len += (size_t)r;
        hdr_buf[hdr_len] = '\0';
        if (strstr(hdr_buf, "\r\n\r\n") != NULL) {
            got_101 = (strstr(hdr_buf, "101") != NULL);
            break;
        }
    }

    if (!got_101) {
        if (ssl) { SSL_free(ssl); SSL_CTX_free(ctx); }
        pthread_mutex_lock(&g_cloud_lock);
        if (my_gen == g_cloud_gen) {
            g_cloud_sock = -1;
            if (g_cloud_active) {
                g_cloud_state = 3;
                if (strstr(hdr_buf, " 401 ") != NULL) {
                    snprintf(g_cloud_status_text, sizeof(g_cloud_status_text), "Auth rejected (401 token mismatch)");
                } else {
                    snprintf(g_cloud_status_text, sizeof(g_cloud_status_text), "Server not ready / WS rejected");
                }
            }
        }
        pthread_mutex_unlock(&g_cloud_lock);
        close(sock);
        return NULL;
    }

    /* Non-blocking socket so single I/O loop multiplexes RX & TX cleanly on one SSL* */
    int flags = fcntl(sock, F_GETFL, 0);
    if (flags >= 0) fcntl(sock, F_SETFL, flags | O_NONBLOCK);

    pthread_mutex_lock(&g_ring_lock);
    g_rx_head = 0; g_rx_tail = 0; g_rx_count = 0;
    pthread_mutex_unlock(&g_ring_lock);

    pthread_mutex_lock(&g_cloud_tx_lock);
    g_cloud_tx_head = 0; g_cloud_tx_tail = 0; g_cloud_tx_count = 0;
    pthread_mutex_unlock(&g_cloud_tx_lock);

    pthread_mutex_lock(&g_tx_lock);
    g_tx_accum_len = 0;
    pthread_mutex_unlock(&g_tx_lock);

    pthread_mutex_lock(&g_cloud_lock);
    g_cloud_state = 2;
    snprintf(g_cloud_status_text, sizeof(g_cloud_status_text), "Live Voice Active");
    pthread_mutex_unlock(&g_cloud_lock);

    start_audio_unit_if_needed();

    uint8_t ws_buf[8192];
    size_t ws_len = 0;
    const char *hdr_end = strstr(hdr_buf, "\r\n\r\n");
    if (hdr_end) {
        size_t leftover = hdr_len - (size_t)((hdr_end + 4) - hdr_buf);
        if (leftover > 0 && leftover < sizeof(ws_buf)) {
            memcpy(ws_buf, hdr_end + 4, leftover);
            ws_len = leftover;
        }
    }

    while (1) {
        int active = 0;
        pthread_mutex_lock(&g_cloud_lock);
        active = (my_gen == g_cloud_gen && g_cloud_active);
        pthread_mutex_unlock(&g_cloud_lock);
        if (!active) break;

        /* 1. Flush any captured 20ms mic chunks to the cloud container */
        while (1) {
            int16_t chunk160[160];
            int have_chunk = 0;
            pthread_mutex_lock(&g_cloud_tx_lock);
            if (g_cloud_tx_count >= 160) {
                for (int i = 0; i < 160; i++) {
                    chunk160[i] = g_cloud_tx_ring[g_cloud_tx_tail];
                    g_cloud_tx_tail = (g_cloud_tx_tail + 1) % CLOUD_TX_RING_CAP;
                }
                g_cloud_tx_count -= 160;
                have_chunk = 1;
            }
            pthread_mutex_unlock(&g_cloud_tx_lock);
            if (!have_chunk) break;

            send_ws_masked_frame(sock, ssl, 0x02, (const uint8_t *)chunk160, 320);
            pthread_mutex_lock(&g_cloud_lock);
            g_cloud_tx_frames++;
            pthread_mutex_unlock(&g_cloud_lock);
        }

        /* 2. Wait briefly for incoming audio frames from Messenger */
        fd_set rfds;
        FD_ZERO(&rfds);
        FD_SET(sock, &rfds);
        struct timeval tv;
        tv.tv_sec = 0;
        tv.tv_usec = 12000;
        int rc = (ssl && SSL_pending(ssl) > 0) ? 1 : select(sock + 1, &rfds, NULL, NULL, &tv);
        if (rc > 0) {
            while (ws_len < sizeof(ws_buf)) {
                int r = ssl
                    ? SSL_read(ssl, ws_buf + ws_len, (int)(sizeof(ws_buf) - ws_len))
                    : (int)recv(sock, ws_buf + ws_len, sizeof(ws_buf) - ws_len, 0);
                if (r > 0) {
                    ws_len += (size_t)r;
                    if (!ssl || SSL_pending(ssl) <= 0) break;
                } else if (ssl) {
                    int err = SSL_get_error(ssl, r);
                    if (err == SSL_ERROR_WANT_READ || err == SSL_ERROR_WANT_WRITE) break;
                    goto ws_done;
                } else {
                    if (errno == EAGAIN || errno == EWOULDBLOCK) break;
                    goto ws_done;
                }
            }

            while (ws_len >= 2) {
                uint8_t opcode = ws_buf[0] & 0x0F;
                uint64_t plen = ws_buf[1] & 0x7F;
                size_t offset = 2;
                if (plen == 126) {
                    if (ws_len < 4) break;
                    plen = ((uint64_t)ws_buf[2] << 8) | ws_buf[3];
                    offset = 4;
                } else if (plen == 127) {
                    if (ws_len < 10) break;
                    plen = 0;
                    for (int k = 0; k < 8; k++) plen = (plen << 8) | ws_buf[2 + k];
                    offset = 10;
                }
                if (ws_len < offset + plen) break;

                const uint8_t *payload = ws_buf + offset;
                if (opcode == 0x08) {
                    goto ws_done;
                } else if (opcode == 0x09 && plen <= 125) {
                    send_ws_masked_frame(sock, ssl, 0x0A, payload, (size_t)plen);
                } else if (opcode == 0x02 && plen >= 2) {
                    uint32_t samples = (uint32_t)(plen / 2);
                    pthread_mutex_lock(&g_ring_lock);
                    if (g_rx_count + samples > RTP_RING_CAPACITY) {
                        uint32_t drop = (g_rx_count + samples) - RTP_RING_CAPACITY;
                        if (drop > g_rx_count) drop = g_rx_count;
                        g_rx_tail = (g_rx_tail + drop) % RTP_RING_CAPACITY;
                        g_rx_count -= drop;
                    }
                    for (uint32_t i = 0; i < samples; i++) {
                        int16_t s = (int16_t)((uint16_t)payload[i * 2] | ((uint16_t)payload[i * 2 + 1] << 8));
                        g_rx_ring[g_rx_head] = s;
                        g_rx_head = (g_rx_head + 1) % RTP_RING_CAPACITY;
                        g_rx_count++;
                    }
                    pthread_mutex_unlock(&g_ring_lock);
                    pthread_mutex_lock(&g_cloud_lock);
                    g_cloud_rx_frames++;
                    pthread_mutex_unlock(&g_cloud_lock);
                }

                size_t total = offset + (size_t)plen;
                if (ws_len > total) {
                    memmove(ws_buf, ws_buf + total, ws_len - total);
                }
                ws_len -= total;
            }
        }
    }

ws_done:
    pthread_mutex_lock(&g_cloud_lock);
    int is_curr = (my_gen == g_cloud_gen);
    if (is_curr) g_cloud_sock = -1;
    pthread_mutex_unlock(&g_cloud_lock);

    if (is_curr) stop_audio_unit_only();
    if (ssl) {
        SSL_shutdown(ssl);
        SSL_free(ssl);
        SSL_CTX_free(ctx);
    }
    close(sock);

    pthread_mutex_lock(&g_cloud_lock);
    if (my_gen == g_cloud_gen && g_cloud_active) {
        g_cloud_state = 0;
        snprintf(g_cloud_status_text, sizeof(g_cloud_status_text), "Audio Disconnected");
    }
    pthread_mutex_unlock(&g_cloud_lock);
    return NULL;
}

int32_t cloud_audio_start(const char *base_url, const char *token) {
    cloud_audio_stop();
    stop_media_session();
    if (!base_url || base_url[0] == '\0') return 0;

    pthread_mutex_lock(&g_cloud_lock);
    g_cloud_gen++;
    uint32_t gen = g_cloud_gen;
    g_cloud_active = 1;
    g_cloud_state = 1;
    g_cloud_muted = 0;
    g_cloud_rx_frames = 0;
    g_cloud_tx_frames = 0;
    safe_copy(g_cloud_url, sizeof(g_cloud_url), base_url);
    safe_copy(g_cloud_token, sizeof(g_cloud_token), token ? token : "");
    snprintf(g_cloud_status_text, sizeof(g_cloud_status_text), "Connecting Audio...");
    pthread_mutex_unlock(&g_cloud_lock);

    if (pthread_create(&g_cloud_thread, NULL, cloud_audio_worker, (void *)(uintptr_t)gen) != 0) {
        pthread_mutex_lock(&g_cloud_lock);
        if (g_cloud_gen == gen) {
            g_cloud_active = 0;
            g_cloud_state = 3;
            snprintf(g_cloud_status_text, sizeof(g_cloud_status_text), "Thread Error");
        }
        pthread_mutex_unlock(&g_cloud_lock);
        return 0;
    }
    pthread_detach(g_cloud_thread);
    return 1;
}

void cloud_audio_stop(void) {
    int sock_to_abort = -1;
    pthread_mutex_lock(&g_cloud_lock);
    g_cloud_gen++;
    g_cloud_active = 0;
    g_cloud_state = 0;
    g_cloud_status_text[0] = '\0';
    sock_to_abort = g_cloud_sock;
    g_cloud_sock = -1;
    pthread_mutex_unlock(&g_cloud_lock);

    if (sock_to_abort >= 0) {
        shutdown(sock_to_abort, SHUT_RDWR);
    }
}

void cloud_audio_set_muted(int32_t muted) {
    pthread_mutex_lock(&g_cloud_lock);
    g_cloud_muted = muted ? 1 : 0;
    pthread_mutex_unlock(&g_cloud_lock);
}

void cloud_audio_get_status(CloudAudioStatus *out_status) {
    if (!out_status) return;
    memset(out_status, 0, sizeof(CloudAudioStatus));
    pthread_mutex_lock(&g_cloud_lock);
    out_status->state = g_cloud_state;
    out_status->is_muted = g_cloud_muted;
    out_status->rx_frames = g_cloud_rx_frames;
    out_status->tx_frames = g_cloud_tx_frames;
    safe_copy(out_status->status_text, sizeof(out_status->status_text), g_cloud_status_text);
    pthread_mutex_unlock(&g_cloud_lock);
}


