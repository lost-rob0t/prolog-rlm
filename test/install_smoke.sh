#!/bin/sh
# Verify `make install` produces a path-free CLI and loadable SWI pack outside
# the source checkout.
set -eu

root=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
stage=$(mktemp -d "${TMPDIR:-/tmp}/prolog-rlm-install.XXXXXX")
trap 'rm -rf "$stage"' EXIT HUP INT TERM

make -C "$root" install DESTDIR="$stage" PREFIX=/usr >/dev/null

export SWIPL_PACK_PATH="$stage/usr/share/swi-prolog/pack"
cd "$stage"
"$stage/usr/bin/prolog-rlm" help >/dev/null
"$stage/usr/bin/prolog-rlm" demo context --json >/dev/null
"$stage/usr/bin/prolog-rlm-zara" --help 2>&1 | grep -F "Usage: prolog-rlm-zara" >/dev/null

swipl -q -g "use_module(library(rlm)),rlm:rlm_ready,halt"
# swipl <app> dispatch was added in SWI-Prolog 9.1.18.
if swipl -q -g "current_prolog_flag(version_data, swi(M,N,P,_)), (M>9; M=:=9,(N>1; N=:=1,P>=18)), !, halt(0) ; halt(1)"; then
    swipl -q prolog-rlm help | grep -F "prolog-rlm demo" >/dev/null
fi

echo INSTALL_SMOKE_OK
