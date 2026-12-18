#!/bin/sh
# Makes a translator token and appends its digest to the server's tokens file.
#   common/auth-mint.sh <name> <tokens-file>
# Prints the token once. Only its SHA-256 is stored, so a lost token is
# replaced by minting a new one and deleting the old line.
set -eu
name=${1:?name}
file=${2:?tokens file}
case "$name" in *[!A-Za-z0-9._-]*) echo "name: letters, digits, . _ - only" >&2; exit 1;; esac
token=$(head -c 24 /dev/urandom | od -An -tx1 | tr -d ' \n')
digest=$(printf '%s' "$token" | sha256sum | cut -d' ' -f1)
umask 077
printf '%s %s\n' "$name" "$digest" >> "$file"
echo "$token"
