#!/bin/bash
set -eu
umask 077
test "$#" -eq 2 || { echo 'Usage: bash split_web.sh http|https INSTALLED_DEMO'; exit 2; }
case "$1" in http|https) ;; *) exit 2 ;; esac
base=$(cd -- "$(dirname -- "$0")" && pwd -P)
exec timeout -k 2s 43s python3 -I -B -u "$base/split_web.py" "$1" "$2"
