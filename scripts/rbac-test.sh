#!/bin/bash
# Проверка RBAC: создаём пользователя, меняем ему роль и права, смотрим, что разрешено.
cd "$(dirname "$0")/.."
docker compose exec -T api1 python - <<'END'
import json
import os
import urllib.error
import urllib.request

failed = False


def call(method, path, body=None, cookie=""):
    request = urllib.request.Request("http://localhost:8000" + path, method=method,
                                     data=json.dumps(body).encode() if body else None,
                                     headers={"Content-Type": "application/json", "Cookie": cookie})
    try:
        response = urllib.request.urlopen(request)
    except urllib.error.HTTPError as e:
        response = e
    return response.status, response.headers.get("Set-Cookie", "").split(";")[0], json.loads(response.read())


def show(expected, text, *args, **kwargs):
    global failed
    status, _, data = call(*args, **kwargs)
    failed = failed or status != expected
    print("OK   " if status == expected else "FAIL ", status, text)
    return data


link = {"url": "https://www.hse.ru/"}
_, admin, _ = call("POST", "/api/login", {"login": "admin", "password": os.environ["ADMIN_PASSWORD"]})
call("DELETE", "/api/users/student", cookie=admin)

show(401, "без входа список ссылок недоступен", "GET", "/api/links")
show(201, "admin создаёт пользователя student с ролью viewer", "POST", "/api/users",
     {"login": "student", "password": "student_pass", "role": "viewer"}, cookie=admin)
_, student, _ = call("POST", "/api/login", {"login": "student", "password": "student_pass"})
show(200, "viewer смотрит ссылки", "GET", "/api/links", cookie=student)
show(403, "viewer не может создать ссылку", "POST", "/api/links", link, cookie=student)
show(403, "viewer не может управлять пользователями", "GET", "/api/users", cookie=student)

show(200, "admin меняет роль на editor", "PATCH", "/api/users/student", {"role": "editor"}, cookie=admin)
code = show(201, "editor создаёт ссылку", "POST", "/api/links", link, cookie=student)["code"]
show(403, "editor не может удалить ссылку", "DELETE", f"/api/links/{code}", cookie=student)

show(200, "admin создаёт роль cleaner: чтение и удаление", "PUT", "/api/roles/cleaner",
     {"permissions": ["links.read", "links.delete"]}, cookie=admin)
show(200, "admin выдаёт роль cleaner", "PATCH", "/api/users/student", {"role": "cleaner"}, cookie=admin)
show(200, "cleaner удаляет ссылку", "DELETE", f"/api/links/{code}", cookie=student)

show(200, "admin удаляет пользователя", "DELETE", "/api/users/student", cookie=admin)
show(401, "старая сессия удалённого пользователя не работает", "GET", "/api/links", cookie=student)
raise SystemExit(failed)
END
