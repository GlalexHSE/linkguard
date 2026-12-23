# LinkGuard: сокращатель ссылок с антифишинговой проверкой

Итоговый проект по курсу «Безопасность вычислительных систем».
Выполнил: Глухов Александр Сергеевич, БИБ233.

Пользователь входит в систему и сокращает длинную ссылку. Сервис-сканер проверяет адрес на признаки фишинга. Безопасная короткая ссылка работает как обычный переход, опасная вместо перехода показывает предупреждение. Это нужно потому, что короткие ссылки скрывают настоящий адрес и часто встречаются в фишинговых рассылках.

## Быстрый деплой

```bash
git clone https://github.com/GlalexHSE/linkguard.git && cd linkguard
bash scripts/deploy.sh           # первый запуск или обновление
bash scripts/deploy.sh --clean   # то же самое, но с чистой базой: удаляет контейнеры и данные
```

Нужны `docker` с Compose v2, `openssl`, `jq`, `curl`, около 6 ГБ памяти и 8 ГБ диска. В WSL память задаётся в файле `C:\Users\<имя>\.wslconfig`:

```
[wsl2]
memory=6GB
swap=4GB
```

Скрипт создаёт `.env` из шаблона, выпускает сертификаты, собирает и запускает контейнеры, настраивает Kibana и в конце проверяет стенд. Когда образы уже скачаны, это занимает около полутора минут. Повторить только проверку: `bash scripts/check.sh`.

После перезагрузки компьютера выполните `bash scripts/deploy.sh` (без `--clean`, данные сохранятся). Docker запускает контейнеры сам, но если диск с проектом подключится позже Docker, часть контейнеров не найдёт свои конфиги и останется выключенной.

| Что | Адрес | Вход |
| :--- | :--- | :--- |
| Приложение | https://localhost:8443 | admin, `ADMIN_PASSWORD` из `.env` |
| HAProxy | http://localhost:8404 | без пароля |
| Grafana | http://localhost:3000/d/linkguard | admin, `GRAFANA_PASSWORD` |
| Prometheus | http://localhost:9090/targets | без пароля |
| Kibana | http://localhost:5601/app/discover | elastic, `ELASTIC_PASSWORD` |
| RabbitMQ | http://localhost:15672 | links, `RABBITMQ_PASSWORD` |

Браузер предупредит о сертификате, потому что он выпущен своим центром сертификации. Чтобы предупреждения не было, нужно импортировать `certs/server/ca.crt` в доверенные корневые центры. Панели управления открыты только с самого компьютера (127.0.0.1).

## Путь запроса

1. Браузер обращается к **waf** по HTTPS. WAF расшифровывает трафик, проверяет адрес клиента и правила защиты.
2. **haproxy** отдаёт запрос одному из трёх **api** по очереди, а запрос страницы отправляет на **frontend**.
3. **api** проверяет сессию в Redis и право пользователя в PostgreSQL.
4. Новая ссылка записывается в PostgreSQL со статусом `pending`, задача уходит в очередь RabbitMQ `links.scan`.
5. **scanner** проверяет адрес и отправляет вердикт в очередь `links.scan_results`. api обновляет статус в БД и удаляет ссылку из кеша.
6. Переход `/s/<код>` сначала ищется в Redis (`X-Cache: HIT`), при промахе берётся из БД и кладётся в кеш на 5 минут (`MISS`).

## Показ по этапам

### Этап 2. Микросервисы

```bash
docker compose ps
docker compose exec api1 python -c "import urllib.request as u; print(u.urlopen('http://localhost:8000/api/hello').read())"
```

### Этап 3. БД, кеш, брокер

В браузере войти и сократить `https://www.hse.ru/education/` и `https://paypa1.com/signin`. Через 3 секунды у ссылок появится статус. Дальше `КОД` нужно заменить кодом ссылки из таблицы.

```bash
docker compose exec pg1 psql -U links -d links -c "\d links" -c "SELECT code, status, verdict, target_url FROM links"
curl -sk -o /dev/null -D - https://localhost:8443/s/КОД | grep -iE "HTTP|x-cache|x-backend"
docker compose exec redis redis-cli GET link:КОД
docker compose exec rabbit1 rabbitmqctl list_queues -q name type messages consumers leader online
docker compose logs --no-log-prefix scanner | grep scanned
```

Кнопки «Изменить» и «Удалить» в таблице выполняют UPDATE и DELETE. Схема БД лежит в `db/schema.sql`.

### Этап 4. Сегментация и firewall

| Сегмент | Подсеть | Кто внутри |
| :--- | :--- | :--- |
| edge | 172.30.1.0/24 | waf .5, haproxy .6, frontend .10, api .21-.23 |
| data | 172.30.2.0/24 | api .21-.23, pg1 .31, pg2 .32, redis .40, pg-watchdog .50, backup .60 |
| broker | 172.30.3.0/24 | rabbit1-3 .11-.13, api .21-.23, scanner .30 |
| monitoring | 172.30.4.0/24 | prometheus .70, grafana .80, node-exporter .81, elasticsearch .82, kibana .83, filebeat .84 |

Prometheus подключён ко всем сегментам с адресом .70, экспортеры имеют адреса .71-.73. Разрешённые потоки перечислены в `firewall/rules.conf`, всё остальное между контейнерами запрещено.

```bash
bash scripts/fw.sh show             # все правила со счётчиками пакетов
bash scripts/fw-test.sh             # разрешённые соединения проходят, запрещённые нет
bash scripts/fw.sh deny api-redis   # запрет нужного правила: вход и переходы отвечают 503
bash scripts/fw.sh apply            # вернуть правила
docker compose logs firewall        # отброшенные пакеты
```

### Этап 5. Надёжность

```bash
docker compose kill pg1                                     # авария master
docker compose logs --no-log-prefix pg-watchdog | tail -5   # FAILOVER: promoted pg2 to master
bash scripts/pg-rejoin.sh                                   # pg1 возвращается как standby

docker compose exec rabbit1 rabbitmqctl list_queues -q name leader online
docker compose kill rabbit1                                 # выключать узел из колонки leader
docker compose exec rabbit2 rabbitmqctl list_queues -q name leader online
docker compose up -d --no-deps --wait rabbit1

docker compose exec backup bash /opt/backup/backup.sh
docker compose exec pg2 psql -U links -d links -c "DELETE FROM links"
docker compose exec backup bash /opt/backup/restore.sh
docker compose exec pg2 psql -U links -d links -c "SELECT count(*) FROM links"
```

После failover master находится на pg2, поэтому SQL выполняется там. Обычное включение старого master (`docker compose start pg1`) не сработает: он увидит, что master уже есть, и откажется запускаться. Так не получится двух master с разными данными.

| Параметр | Значение | Обоснование |
| :--- | :--- | :--- |
| SLO доступности | 99,5 % в месяц (около 3,6 ч простоя) | Учебный сервис без дежурной смены, отказ одного узла закрывается автоматически |
| SLO задержки | 95 % переходов быстрее 100 мс | Ссылки отдаются из Redis. Проверяется нагрузочным тестом |
| RPO | около 0 при отказе master, до 1 ч при восстановлении из копии | Потоковая асинхронная репликация и копия раз в час |
| RTO | до 30 с при отказе master, до 15 мин из копии | На проверке запись вернулась через 14 с |
| MTBF узла | около 720 ч | Оценка: один сбой в месяц, стенд работает на ноутбуке |
| MTTR | 30 с автоматически, 15 мин вручную | Доступность в худшем случае: 720 / (720 + 0,25) = 99,97 %, это выше SLO |

### Этап 6. Балансировка и нагрузка

```bash
bash scripts/load-test.sh           # k6, 35 секунд, 20 пользователей
docker compose kill api2            # HAProxy исключит экземпляр, сервис продолжит работать
docker compose start api2
```

Три экземпляра api получают запросы по очереди (roundrobin), на http://localhost:8404 видно, сколько досталось каждому. Каждый экземпляр ограничен половиной ядра и 256 МБ памяти. Сессии хранятся в Redis, поэтому пользователю всё равно, какой api ответит. Тест отправляет запросы сразу на HAProxy, потому что WAF пропустил бы только 10 в минуту.

### Этап 7. RBAC, ACL, TLS

```bash
bash scripts/rbac-test.sh
bash scripts/acl-test.sh
bash scripts/acl.sh block 172.30.1.66     # или unblock, show
bash scripts/cert.sh check
```

| Роль | Права |
| :--- | :--- |
| viewer | links.read |
| editor | links.read, links.create, links.edit |
| admin | все права editor, а также links.delete и users.manage |

Роли и права лежат в таблицах `roles`, `role_permissions` и `users`. Новую роль можно создать запросом `PUT /api/roles/<имя>`. Права читаются из БД при каждом запросе, поэтому изменения действуют сразу.

ACL состоит из двух списков: `waf/blocked_ips.txt` (этим адресам отказано во всём) и `waf/admin_ips.txt` (только с этих адресов доступно управление пользователями).

**Плановая замена сертификата.** Сертификат действует 90 дней, менять его стоит за 2 недели до конца срока (`cert.sh show` покажет даты):

```bash
bash scripts/cert.sh renew    # новый ключ и сертификат, WAF перечитает их без остановки
bash scripts/cert.sh check    # Verify return code: 0 (ok)
```

**Отзыв, если ключ украден:**

```bash
bash scripts/cert.sh revoke   # сертификат попадает в список отозванных certs/server/ca.crl
bash scripts/cert.sh check    # Verify return code: 23 (certificate revoked)
bash scripts/cert.sh renew    # выпустить замену
bash scripts/cert.sh check    # Verify return code: 0 (ok)
```

Список отозванных действует 30 дней, и клиенты должны получить его новую версию. Браузеры не проверяют CRL своего центра сертификации сами, поэтому главное при краже ключа это быстрая замена. Если украден ключ самого центра (`certs/ca/ca.key`), нужно удалить папку `certs`, снова запустить `deploy.sh` и заменить `ca.crt` у клиентов.

### Этап 8. WAF

```bash
bash scripts/waf-test.sh
docker compose logs --no-log-prefix waf | grep ModSecurity | tail -5
```

| Правило в `waf/rules.conf` | Ответ |
| :--- | :--- |
| Больше 10 запросов в минуту с одного адреса | 429 |
| Сканеры уязвимостей по User-Agent (sqlmap, nikto, nmap и другие) | 403 |
| SQL-инъекции и XSS в параметрах, адресе и теле запроса | 403 |

Лимит действует и на браузер: вход, создание ссылки и пользователя укладываются в 10 запросов. Если он мешает показывать другие этапы, в `.env` можно временно поставить `WAF_LIMIT=100` и выполнить `docker compose up -d waf`.

### Этап 9. Prometheus и Grafana

Все источники метрик видны на http://localhost:9090/targets, дашборд открывается на http://localhost:3000/d/linkguard. Приложение само отдаёт метрики на `/metrics` (снаружи этот адрес недоступен):

`linkguard_http_requests_total`, `linkguard_http_request_seconds`, `linkguard_links_created_total`, `linkguard_redirects_total`, `linkguard_cache_total`, `linkguard_login_failed_total`, `linkguard_access_denied_total`.

### Этап 10. Мониторинг ИБ

Filebeat собирает журналы всех контейнеров в Elasticsearch, смотреть их удобно в Kibana (Discover, «Журналы LinkGuard»). Примеры поиска: `message: "login failed"`, `message: "ModSecurity"`, `message: "FW-DROP"`, `container.name: "linkguard-waf-1"`.

Grafana раз в 20 секунд ищет в этих журналах события за последние 5 минут:

| Оповещение | Когда срабатывает | Как вызвать |
| :--- | :--- | :--- |
| АЛЕРТ: сбой базы данных | В журналах есть потеря master или недоступность БД | `docker compose kill pg1` |
| ВАРНИНГ: подбор пароля | 5 и больше неудачных входов | 5 раз ввести неверный пароль |

Оповещения видны вверху дашборда и на http://localhost:3000/alerting/list. Каждое также записывается в индекс Elasticsearch `linkguard-alerts`.

## Известные ограничения

- pg-watchdog, WAF, HAProxy и Redis работают в одном экземпляре. В настоящей системе их тоже нужно дублировать.
- Внутри docker-сетей трафик не шифруется, TLS закрывает только вход.
- Сканер смотрит только на адрес ссылки и не открывает страницу.
