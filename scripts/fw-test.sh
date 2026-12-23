#!/bin/bash
# Матрица проверок: из контейнера-источника пытаемся открыть TCP-соединение к адресу назначения.
cd "$(dirname "$0")/.."

checks=(
  "allow waf      172.30.1.6:80    WAF -> HAProxy"
  "allow api1     172.30.2.31:5432 api -> PostgreSQL pg1"
  "allow api2     172.30.2.40:6379 api -> Redis"
  "allow api3     172.30.3.11:5672 api -> RabbitMQ rabbit1"
  "allow scanner  172.30.3.12:5672 сканер -> RabbitMQ rabbit2"
  "allow pg2      172.30.2.31:5432 репликация pg2 -> pg1"
  "allow backup   172.30.2.31:5432 бэкап -> PostgreSQL"
  "deny  waf      172.30.1.21:8000 WAF -> api в обход HAProxy (тот же сегмент edge)"
  "deny  frontend 172.30.2.31:5432 фронт -> БД (другой сегмент)"
  "deny  scanner  172.30.2.31:5432 сканер -> БД (другой сегмент)"
  "deny  scanner  172.30.3.21:8000 сканер -> api (тот же сегмент broker)"
  "deny  backup   172.30.2.40:6379 бэкап -> Redis (тот же сегмент data)"
  "deny  redis    172.30.2.31:5432 Redis -> БД (тот же сегмент data)"
)

run() {
  read -r expect src dst desc <<<"$1"
  if docker compose exec -T "$src" timeout 2 bash -c "</dev/tcp/${dst%:*}/${dst#*:}" 2>/dev/null; then got=allow; else got=deny; fi
  if [ "$got" = "$expect" ]; then mark=OK; else mark=FAIL; fi
  printf "%-4s ожидалось %-5s факт %-5s %-8s -> %-17s %s\n" "$mark" "$expect" "$got" "$src" "$dst" "$desc"
}

result=$(for c in "${checks[@]}"; do run "$c" & done; wait)
sort -k3,3 -k6,6 <<<"$result"
! grep -q FAIL <<<"$result"
