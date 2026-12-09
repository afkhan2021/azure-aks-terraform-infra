#!/bin/sh
set -eu

case "${APP_NAMESPACE:-}" in
  3tirewebapp-dev) environment=dev ;;
  3tirewebapp-test) environment=test ;;
  3tirewebapp-prod) environment=prod ;;
  "") environment=local ;;
  *)
    echo "Unsupported application namespace: $APP_NAMESPACE" >&2
    exit 1
    ;;
esac

printf 'window.APP_ENVIRONMENT = "%s";\n' "$environment" \
  > /usr/share/nginx/html/environment.js
