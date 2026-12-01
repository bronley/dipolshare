#!/bin/sh
set -eu

test_directory=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
project_directory=$(dirname -- "$(dirname -- "$test_directory")")
temporary_directory=$(mktemp -d "${TMPDIR:-/tmp}/localsend-receiver-tests.XXXXXX")
trap 'rm -rf "$temporary_directory"' EXIT HUP INT TERM

clang -DDIPOLSHARE_DEV_TESTING="${DEV_TESTING:-0}" -fno-objc-arc -fblocks -g -fsanitize=address,undefined \
    -Wall -Wextra -Wno-unused-parameter -Wno-deprecated-declarations \
    -I "$project_directory/Sources/Receiving" \
    -I "$project_directory/Sources/Networking" \
    -I "$project_directory/Sources/Security" \
    -I "$project_directory/Sources/Shared" \
    -I "$project_directory/Vendor/JSONKit" \
    "$test_directory/receiver_storage_tests.m" \
    "$test_directory/receiver_tests.m" \
    "$test_directory/ReceiverTestSupport.m" \
    "$project_directory/Sources/Shared/JSON.m" \
    "$project_directory/Vendor/JSONKit/JSONKit.m" \
    -framework Foundation -framework Security \
    -o "$temporary_directory/receiver_tests"

"$temporary_directory/receiver_tests" "$temporary_directory/data"
