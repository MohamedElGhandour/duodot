#!/bin/sh
# Fails if a view uses a raw font size, spacing, padding, corner radius or color
# instead of a token from app/Tokens.swift. Run: mac/scripts/check-tokens.sh
cd "$(dirname "$0")/.." || exit 1
bad=$(grep -n -E \
  -e 'size: [0-9]' \
  -e 'spacing: [1-9]' \
  -e 'padding\((\.[a-z]+, )?[0-9]' \
  -e 'cornerRadius: [0-9]' \
  -e 'Color\(' -e 'Color\.(white|black|red|green|blue|gray|orange)' \
  -e '\.(white|black|red|green|blue|gray|orange)\)' \
  -e '\.opacity\(' \
  $(ls app/*.swift | grep -v Tokens.swift))
if [ -n "$bad" ]; then
  echo "Raw design values found; use a token from app/Tokens.swift:"
  echo "$bad"
  exit 1
fi
echo "tokens ok"
