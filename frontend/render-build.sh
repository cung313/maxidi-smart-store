#!/usr/bin/env bash
set -e

if ! command -v flutter >/dev/null 2>&1; then
  if [ ! -d "/tmp/flutter" ]; then
    git clone --depth 1 -b stable https://github.com/flutter/flutter.git /tmp/flutter
  fi
  export PATH="/tmp/flutter/bin:$PATH"
fi

API_URL="${API_BASE_URL:-http://localhost:3000}"
if [[ "$API_URL" != http* ]]; then
  API_URL="https://$API_URL"
fi

cd frontend
flutter config --enable-web --no-analytics
flutter pub get
flutter build web --release --dart-define="API_BASE_URL=$API_URL"
