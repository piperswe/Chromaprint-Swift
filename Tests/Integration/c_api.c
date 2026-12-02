/* Compile against the public header and run against each library separately. */
#include "chromaprint.h"
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#ifndef EXPECTS_RESAMPLING
#define EXPECTS_RESAMPLING 1
#endif

#define CHECK(expr) do { if (!(expr)) { \
    fprintf(stderr, "%s:%d: %s\n", __FILE__, __LINE__, #expr); return 1; \
} } while (0)

static int check_codec(const uint32_t *words, int count, int id, int base64) {
    char *encoded = NULL;
    int bytes = 0, items = -1, algorithm = -1;
    uint32_t *decoded = NULL;
    CHECK(chromaprint_encode_fingerprint(words, count, id, &encoded, &bytes, base64));
    CHECK(bytes >= 4 && encoded[bytes] == '\0');
    CHECK(chromaprint_decode_fingerprint_header(encoded, base64 ? 6 : 4, &items, &algorithm, base64));
    CHECK(items == count && algorithm == id);
    CHECK(chromaprint_decode_fingerprint(encoded, bytes, &decoded, &items, &algorithm, base64));
    CHECK(items == count && algorithm == id);
    CHECK(!count || !memcmp(words, decoded, (size_t)count * sizeof(*words)));
    chromaprint_dealloc(decoded);
    chromaprint_dealloc(encoded);
    return 0;
}

int main(void) {
    CHECK(!strcmp(chromaprint_get_version(), "1.6.2"));
    const uint32_t words[] = {0, 0x80000000, 0xffffffff, 1, 1, 0x40, 0x80, 0x100, 0};
    for (int base64 = 0; base64 <= 1; ++base64) {
        CHECK(!check_codec(words, 9, 55, base64));
        CHECK(!check_codec(words, 0, 4, base64));
    }
    const int hops[] = {1365, 1365, 4096, 1365, 1024};
    const int delays[] = {28666, 28666, 77824, 28666, 20480};
    int16_t pcm[1024];
    for (int i = 0; i < 1024; ++i) pcm[i] = (int16_t)((i * 73) % 16384);
    for (int id = 0; id < 5; ++id) {
        ChromaprintContext *ctx = chromaprint_new(id);
        CHECK(ctx && chromaprint_get_algorithm(ctx) == id);
        CHECK(chromaprint_get_num_channels(ctx) == 1 && chromaprint_get_sample_rate(ctx) == 11025);
        CHECK(chromaprint_get_item_duration(ctx) == hops[id] && chromaprint_get_delay(ctx) == delays[id]);
        CHECK(chromaprint_get_item_duration_ms(ctx) == hops[id] * 1000 / 11025);
        CHECK(chromaprint_get_delay_ms(ctx) == delays[id] * 1000 / 11025);
        CHECK(chromaprint_set_option(ctx, "silence_threshold", 25) == (id == 3));
        CHECK(!chromaprint_set_option(ctx, "unknown", 1));
        CHECK(chromaprint_start(ctx, 11025, 1));
        for (int i = 0; i < 110; ++i) CHECK(chromaprint_feed(ctx, pcm, 1024));
        CHECK(chromaprint_finish(ctx));
        int size = 0, count = 0;
        uint32_t hash, majority, *raw = NULL;
        char *text = NULL;
        CHECK(chromaprint_get_raw_fingerprint_size(ctx, &size) && size > 0);
        CHECK(chromaprint_get_raw_fingerprint(ctx, &raw, &count) && count == size);
        CHECK(chromaprint_get_fingerprint_hash(ctx, &hash));
        CHECK(chromaprint_hash_fingerprint(raw, count, &majority) && hash == majority);
        CHECK(chromaprint_get_fingerprint(ctx, &text));
        char *encoded = NULL;
        int bytes = 0;
        CHECK(chromaprint_encode_fingerprint(raw, count, id, &encoded, &bytes, 1));
        CHECK(!strcmp(text, encoded));
        chromaprint_dealloc(text);
        chromaprint_dealloc(encoded);
        chromaprint_dealloc(raw);
        CHECK(chromaprint_clear_fingerprint(ctx));
        CHECK(chromaprint_get_raw_fingerprint_size(ctx, &size) && size == 0);
        for (int i = 0; i < 8; ++i) CHECK(chromaprint_feed(ctx, pcm, 1024));
        CHECK(chromaprint_finish(ctx));
        CHECK(chromaprint_get_raw_fingerprint_size(ctx, &size) && size > 0);
        int previous_size = size;
        CHECK(chromaprint_start(ctx, 48000, 2) == EXPECTS_RESAMPLING);
        CHECK(chromaprint_get_raw_fingerprint_size(ctx, &size));
        CHECK(size == (EXPECTS_RESAMPLING ? 0 : previous_size));
        chromaprint_free(ctx);
    }
    puts("C consumer passed");
    return 0;
}
