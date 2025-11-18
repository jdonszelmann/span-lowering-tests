#!/usr/bin/env bash

set -ex
SCRIPT_DIR="$(dirname "$(readlink -f "$0")")"

GIT_URL="https://github.com/jdonszelmann/rust"
BEFORE_CHECKOUT="before"
AFTER_CHECKOUT="after"
BEFORE_COMMIT="b65966b6586f39eda21fe74d6133d3aa8a974f04"
AFTER_COMMIT="6eebed08ab4c5524e999d0f5bbc21bd6d6a225a3"


if ! command -v summarize >/dev/null 2>&1
then
    cargo install --git https://github.com/rust-lang/measureme --branch stable summarize
fi

function reset () {
    cd $SCRIPT_DIR
}

trap reset EXIT INT HUP

function build-rustc () {
    x build compiler library --stage=1
    rustup toolchain link $1 build/host/stage1
}

function init () {
    mkdir -p "$SCRIPT_DIR"/"$1"
    cd "$SCRIPT_DIR"/"$1"

    if [ ! -e "./.git" ]; then
        git init
        git remote add origin "$GIT_URL"
    fi

    git fetch origin $2
    git checkout $2

    build-rustc $1

    reset
}

function incremental-test () {
    ARGS="-Z query-dep-graph -Z dump-dep-graph -Z self-profile -Z self-profile-events=query-cache-hit,generic-activity,query-provider,query-blocked,incr-cache-load,incr-result-hashing,artifact-sizes,query-cache-hit-count"

    for FILE in $SCRIPT_DIR/tests/*.rs; do
        TESTDIR="$FILE-res"
        mkdir -p $TESTDIR
        cd $TESTDIR
        cp "$FILE" "$TESTDIR/$1-mutable.rs"
        RUST_DEP_GRAPH="$TESTDIR/$1-unchanged" \
        rustc +$1 -Cincremental="$TESTDIR/$1-incr" $ARGS --crate-type=lib "$TESTDIR/$1-mutable.rs"
        mv *.mm_profdata prof-$1-unchanged

        echo '// comment at start for spans to move' | cat - $FILE > temp && mv temp "$TESTDIR/$1-mutable.rs"
        RUST_DEP_GRAPH="$TESTDIR/$1-changed" \
        rustc +$1 -Cincremental="$TESTDIR/$1-incr" $ARGS --crate-type=lib "$TESTDIR/$1-mutable.rs"
        mv *.mm_profdata prof-$1-changed


        mv "$TESTDIR/prof-$1-unchanged" "$TESTDIR/prof-$1-unchanged.mm_profdata"
        mv "$TESTDIR/prof-$1-changed" "$TESTDIR/prof-$1-changed.mm_profdata"
        summarize diff "$TESTDIR/prof-$1-unchanged.mm_profdata" "$TESTDIR/prof-$1-changed.mm_profdata" --json
        # summarize summarize "$TESTDIR/prof-$1-unchanged.mm_profdata"
        # summarize summarize "$TESTDIR/prof-$1-changed.mm_profdata"

        cat "$TESTDIR/prof-$1-changed.json" | jq -c '.query_data[] | [.label, .invocation_count, .number_of_cache_hits]' | sort >> "$TESTDIR/prof-$1-diff"

        rm *.dot
        rm *.rlib
        rm *.rs
        rm *.mm_profdata
        rm -rf *-incr
        rm *.json

        cd $SCRIPT_DIR
    done
}

function make-diff () {
    for CHECKOUT in $@; do
        echo "running tests on rustc +$CHECKOUT"
        incremental-test $CHECKOUT
        diffs="$diffs:"
    done

    for FILE in $SCRIPT_DIR/tests/*-res; do
        DIFFS=""

        for CHECKOUT in $@; do
            DIFFS="$DIFFS $FILE/prof-$CHECKOUT-diff"
        done

        BN=$(basename $FILE)
        # difft --width 1000 $DIFFS > "diff-${BN%.rs-res}"
        # difft --width 1000 --color=always --context=10000 $DIFFS > "diff-${BN%.rs-res}"
        if cmp $DIFFS > /dev/null ; then
            DIFFS=($DIFFS)
            bat --paging=never -f -l JSON ${DIFFS[0]}
        else
            difft --width 1000 --color=always --context 10000 $DIFFS
        fi;
    done;
}

rm -rf tests/*-res

init $BEFORE_CHECKOUT $BEFORE_COMMIT
init $AFTER_CHECKOUT $AFTER_COMMIT

make-diff $BEFORE_CHECKOUT $AFTER_CHECKOUT
