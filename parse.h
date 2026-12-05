/*
 * parse.h - the text parsers kiyoctl and kiyo-sharp share: camera ids, --roi and profile lines.
 * Plain C library calls only (no Apple frameworks), so the fuzzer in fuzz/ builds them on Linux.
 *
 * Copyright (c) 2026 Mauricio Alonso Moya Tapia. MIT License, see LICENSE.
 */
#ifndef KIYO_PARSE_H
#define KIYO_PARSE_H

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* "VVVV:PPPP" in hex. Returns how many of the two were read; the others keep their value. */
static inline int kiyo_parse_vidpid(const char *s, unsigned *vid, unsigned *pid) {
    return sscanf(s, "%x:%x", vid, pid);
}

/* "left,top,right,bottom" as fractions 0 to 1, left < right and top < bottom. 0 when it is not. */
static inline int kiyo_parse_roi(const char *s, double r[4]) {
    double t[4];
    if (sscanf(s, "%lf,%lf,%lf,%lf", &t[0], &t[1], &t[2], &t[3]) != 4) return 0;
    if (!(t[0] >= 0 && t[1] >= 0 && t[2] <= 1 && t[3] <= 1 && t[0] < t[2] && t[1] < t[3])) return 0;
    memcpy(r, t, sizeof t);
    return 1;
}

/* One profile line "key=value": cuts it at '=', points *key at the key, *rest after the '='
   and reads the value. 0 for a comment or a line with no '='. */
static inline int kiyo_profile_line(char *line, char **key, char **rest, long *value) {
    char *eq = strchr(line, '=');
    if (line[0] == '#' || !eq) return 0;
    *eq = 0;
    *key = line;
    *rest = eq + 1;
    *value = strtol(eq + 1, NULL, 10);
    return 1;
}

#endif
