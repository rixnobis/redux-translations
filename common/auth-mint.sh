#!/bin/sh
# Makes a translator token and appends its digest to the server's tokens file.
#   common/auth-mint.sh <name> <tokens-file>
# Prints the token once. Only its SHA-256 is stored, so a lost token is
# replaced by minting a new one and deleting the old line.
set -eu
name=${1:?name}
file=${2:?tokens file}
case "$name" in *[!A-Za-z0-9._-]*) echo "name: letters, digits, . _ - only" >&2; exit 1;; esac
token=$(od -An -N24 -tx1 /dev/urandom | tr -d ' \n')
digest=$(printf '%s' "$token" | sha256sum | cut -d' ' -f1)
if [ ${#token} -ne 48 ] || [ ${#digest} -ne 64 ]; then echo "token generation failed" >&2; exit 1; fi
umask 077
# A file whose last line has no newline would merge with the new entry.
if [ -s "$file" ] && [ "$(tail -c 1 "$file" | od -An -c | tr -d ' ')" != '\n' ]; then echo >> "$file"; fi
printf '%s %s\n' "$name" "$digest" >> "$file"
echo "$token"
