/*
 * libFuzzer target for parse.h: camera ids, --roi and profile lines, the text kiyoctl and
 * kiyo-sharp read from the command line and profile files.
 * Build (ClusterFuzzLite does this): clang -fsanitize=fuzzer,address -I.. fuzz_parse.c
 *
 * Copyright (c) 2026 Mauricio Alonso Moya Tapia. MIT License, see LICENSE.
 */
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include "../parse.h"

int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size) {
    if (size > 4096) return 0;
    /* a NUL-terminated copy, as fgets and argv give it */
    char *line = (char *)malloc(size + 1);
    if (!line) return 0;
    memcpy(line, data, size);
    line[size] = 0;

    unsigned v = 0x1532, p = 0x0E03;
    int got = kiyo_parse_vidpid(line, &v, &p);
    if (got > 2) abort();

    double r[4] = {0, 0, 1, 1};
    if (kiyo_parse_roi(line, r) && !(r[0] >= 0 && r[0] < r[2] && r[2] <= 1 && r[1] >= 0 && r[1] < r[3] && r[3] <= 1))
        abort(); /* an accepted --roi must be inside the picture */

    char *key, *rest;
    long val;
    if (kiyo_profile_line(line, &key, &rest, &val) && (strchr(key, '=') || rest != key + strlen(key) + 1))
        abort(); /* the key stops at the first '=' and the value starts right after it */
    free(line);
    return 0;
}
