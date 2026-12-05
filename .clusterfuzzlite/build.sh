#!/bin/bash -eu
# Build the libFuzzer target for parse.h (ClusterFuzzLite sets CC, CFLAGS, LIB_FUZZING_ENGINE, OUT).
$CC $CFLAGS fuzz/fuzz_parse.c -o "$OUT/fuzz_parse" $LIB_FUZZING_ENGINE
