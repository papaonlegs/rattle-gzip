#!/bin/sh
# Fetch a real release asset and the reference decompression of it, so the suite
# can check this crate's output byte-for-byte against the system gzip's.
set -e
dir="${1:-/tmp/rattle-gzip-fixtures}"
mkdir -p "$dir"
url=https://github.com/papaonlegs/rattle-crypto/releases/download/v0.3.0/rattle-crypto-0.3.0.tar.gz
curl -fsSL "$url" -o "$dir/rattle-crypto-0.3.0.tar.gz"
gzip -dc "$dir/rattle-crypto-0.3.0.tar.gz" > "$dir/release.tar"
echo "fixtures in $dir"
