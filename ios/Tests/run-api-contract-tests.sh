#!/bin/sh
set -eu

PROJECT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
TEST_DIR=$(mktemp -d "${TMPDIR:-/tmp}/nuitcomic-api-tests.XXXXXX")
trap 'rm -rf "$TEST_DIR"' EXIT

xcrun swiftc -swift-version 5 \
    "$PROJECT_DIR/nuitcomic/Models/Mapping/Comic.swift" \
    "$PROJECT_DIR/nuitcomic/Models/Mapping/Chapter.swift" \
    "$PROJECT_DIR/nuitcomic/Models/Mapping/HomeComic.swift" \
    "$PROJECT_DIR/nuitcomic/Models/Mapping/ComicPage.swift" \
    "$PROJECT_DIR/nuitcomic/Models/Store/StoredComic.swift" \
    "$PROJECT_DIR/nuitcomic/Models/Store/ChapterCache.swift" \
    "$PROJECT_DIR/nuitcomic/Models/State/ReaderState.swift" \
    "$PROJECT_DIR/nuitcomic/Fetchers/APIResponse.swift" \
    "$PROJECT_DIR/nuitcomic/Fetchers/ComicClient.swift" \
    "$PROJECT_DIR/nuitcomic/Fetchers/ChapterFetcher.swift" \
    "$PROJECT_DIR/nuitcomic/Fetchers/HomeComicFetcher.swift" \
    "$PROJECT_DIR/nuitcomic/Utils/Utils.swift" \
    "$PROJECT_DIR/Tests/ReaderImagePrefetcherDouble.swift" \
    "$PROJECT_DIR/Tests/APIContractRegressionTests.swift" \
    -o "$TEST_DIR/api-contract-tests"

ulimit -c 0
"$TEST_DIR/api-contract-tests" "$@"
