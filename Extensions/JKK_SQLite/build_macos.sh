#!/bin/sh
set -eu
cd "$(dirname "$0")"
mkdir -p bin test/out
build_dir=$(mktemp -d)
trap 'rm -rf "$build_dir"' EXIT

build_slice() {
    target=$1
    clang -target "$target" -O2 -fvisibility=hidden \
        -DSQLITE_ENABLE_FTS5 -DSQLITE_THREADSAFE=1 -DSQLITE_DEFAULT_FOREIGN_KEYS=1 \
        -DSQLITE_OMIT_LOAD_EXTENSION -DSQLITE_ENABLE_DBSTAT_VTAB -DSQLITE_ENABLE_MATH_FUNCTIONS \
        -c src/sqlite3.c -o "$build_dir/sqlite3.o"
    clang++ -target "$target" -O2 -std=c++17 -fvisibility=hidden \
        -DJKK_SQLITE_AMALGAMATION -dynamiclib src/jkk_sqlite.cpp "$build_dir/sqlite3.o" \
        -o "$build_dir/$target.dylib"
}

build_slice x86_64-apple-macos10.13
build_slice arm64-apple-macos11
plugin=bin/reaper_jkk_sqlite.dylib
lipo -create -output "$plugin" "$build_dir/x86_64-apple-macos10.13.dylib" "$build_dir/arm64-apple-macos11.dylib"
codesign --force --sign - "$plugin"
lipo "$plugin" -verify_arch x86_64 arm64
codesign --verify "$plugin"
clang++ -O2 -std=c++17 test/test_ext.cpp -o test/out/test_ext
test/out/test_ext "$plugin" "$build_dir/sqlite-test.sqlite3"
