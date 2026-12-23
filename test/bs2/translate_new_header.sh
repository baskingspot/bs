#!/bin/sh
# translate-c uses a header that appears earlier in the search path than the
# one it included, beside the source for a quoted include, or where
# `__has_include` found none.
set -eu
bs2=$(realpath "$1")
cd "$2"
rm -rf ./*
mkdir first second
cat >api.h <<'EOF'
#include <angled.h>
#include "quoted.h"
#if __has_include(<asked.h>)
#define ASKED 100
#else
#define ASKED 0
#endif
enum { TOTAL = ANGLED + QUOTED + ASKED };
EOF
echo '#define ANGLED 1' >second/angled.h
echo '#define QUOTED 10' >second/quoted.h

expect() {
    # The second translation comes from the cache.
    for _ in 1 2; do
        "$bs2" translate-c -Ifirst -Isecond api.h --cache-dir cache >out.zig
        grep -q "TOTAL: c_int = $1;" out.zig || {
            echo "expected TOTAL to be $1:" >&2
            grep TOTAL out.zig >&2
            exit 1
        }
    done
}

expect 11
echo '#define ANGLED 2' >first/angled.h
expect 12
echo '#define QUOTED 20' >quoted.h
expect 22
: >first/asked.h
expect 122
