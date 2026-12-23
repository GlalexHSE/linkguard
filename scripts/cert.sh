#!/bin/bash
# Сертификаты: cert.sh init | show | check | renew | revoke
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
CA="openssl ca -config waf/openssl.cnf -batch -notext"

issue() {
  openssl req -config waf/openssl.cnf -new -newkey rsa:2048 -nodes \
    -keyout certs/server/server.key -out certs/ca/server.csr 2>/dev/null
  $CA -in certs/ca/server.csr -out certs/server/server.crt 2>/dev/null
}

publish_crl() {
  $CA -gencrl -out certs/server/ca.crl 2>/dev/null
}

case "${1:-}" in
  init)
    [ -f certs/server/server.crt ] && exit 0
    mkdir -p certs/ca certs/server backups
    touch certs/ca/index.txt
    echo 1000 > certs/ca/serial
    echo 1000 > certs/ca/crlnumber
    openssl req -x509 -config waf/openssl.cnf -extensions root -newkey rsa:2048 -nodes -days 3650 \
      -subj "/CN=LinkGuard CA" -keyout certs/ca/ca.key -out certs/ca/ca.crt 2>/dev/null
    cp certs/ca/ca.crt certs/server/ca.crt
    issue
    publish_crl
    echo "CA и сертификат сервера выпущены"
    ;;
  show)
    openssl x509 -in certs/server/server.crt -noout -subject -issuer -serial -dates
    echo "Журнал CA (V - действует, R - отозван):"
    cat certs/ca/index.txt
    ;;
  check)
    echo | openssl s_client -connect localhost:8443 -CAfile certs/server/ca.crt \
      -CRL certs/server/ca.crl -crl_check 2>/dev/null | grep -E "^ *Protocol|New, TLS|Verify return code" | sort -u
    ;;
  renew)
    issue
    docker compose exec -T waf apachectl graceful
    echo "Выпущен новый сертификат $(openssl x509 -in certs/server/server.crt -noout -serial), WAF перечитал его"
    ;;
  revoke)
    $CA -revoke certs/server/server.crt -crl_reason keyCompromise 2>/dev/null
    publish_crl
    echo "Сертификат $(openssl x509 -in certs/server/server.crt -noout -serial) отозван, CRL обновлён. Теперь: cert.sh renew"
    ;;
  *)
    echo "cert.sh init | show | check | renew | revoke"
    exit 1
    ;;
esac
