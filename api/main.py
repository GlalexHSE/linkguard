import hashlib
import json
import logging
import os
import secrets
import threading
import time
from urllib.parse import urlparse

import pika
import psycopg
import redis
from fastapi import Depends, FastAPI, HTTPException, Request, Response
from fastapi.responses import HTMLResponse, JSONResponse, PlainTextResponse, RedirectResponse
from psycopg.rows import dict_row
from pydantic import BaseModel, Field

logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
logging.getLogger("pika").setLevel(logging.WARNING)
log = logging.getLogger("api")

PG_DSN = os.environ["PG_DSN"]
AMQP_HOSTS = os.environ["AMQP_HOSTS"].split(",")
AMQP_CREDS = pika.PlainCredentials(os.environ["AMQP_USER"], os.environ["AMQP_PASSWORD"])
SCAN_QUEUE = "links.scan"
RESULT_QUEUE = "links.scan_results"
CACHE_TTL = 300
SESSION_TTL = 3600
PERMISSIONS = {"links.read", "links.create", "links.edit", "links.delete", "users.manage"}

cache = redis.Redis(host=os.environ["REDIS_HOST"], decode_responses=True,
                    socket_timeout=2, socket_connect_timeout=2)
app = FastAPI(title="LinkGuard API", docs_url=None, redoc_url=None, openapi_url=None)


class LinkIn(BaseModel):
    url: str


class LoginIn(BaseModel):
    login: str
    password: str


class UserIn(BaseModel):
    login: str = Field(pattern=r"^[A-Za-z0-9_.-]{3,32}$")
    password: str = Field(min_length=8, max_length=128)
    role: str


class UserRoleIn(BaseModel):
    role: str


class RoleIn(BaseModel):
    permissions: list[str]


def db():
    return psycopg.connect(PG_DSN, autocommit=True, row_factory=dict_row)


# Метрики для Prometheus

metrics = {
    "linkguard_login_failed_total": 0,
    "linkguard_access_denied_total": 0,
    "linkguard_links_created_total": 0,
}
metrics_lock = threading.Lock()


def inc(name, value=1):
    with metrics_lock:
        metrics[name] = metrics.get(name, 0) + value


@app.middleware("http")
async def count_requests(request: Request, call_next):
    started = time.time()
    response = await call_next(request)
    if request.url.path != "/metrics":
        inc(f'linkguard_http_requests_total{{status="{response.status_code}"}}')
        inc("linkguard_http_request_seconds_sum", time.time() - started)
        inc("linkguard_http_request_seconds_count")
    return response


@app.get("/metrics")
def show_metrics():
    with metrics_lock:
        lines = [f"{name} {value}" for name, value in sorted(metrics.items())]
    return PlainTextResponse("\n".join(lines) + "\n")


# Пользователи и права (RBAC)

def hash_password(password, salt=None):
    salt = salt or secrets.token_hex(16)
    digest = hashlib.scrypt(password.encode(), salt=salt.encode(), n=2**14, r=8, p=1).hex()
    return f"{salt}${digest}"


def check_password(password, stored):
    salt = stored.split("$")[0]
    return secrets.compare_digest(hash_password(password, salt), stored)


def load_permissions(conn, role):
    rows = conn.execute("SELECT permission FROM role_permissions WHERE role=%s", (role,)).fetchall()
    return sorted(r["permission"] for r in rows)


def client_ip(request: Request):
    return request.headers.get("x-forwarded-for", request.client.host)


def require(permission):
    def check(request: Request):
        login = cache.get("session:" + request.cookies.get("session", ""))
        if not login:
            raise HTTPException(401, "нужно войти")
        with db() as c:
            user = c.execute("SELECT login, role FROM users WHERE login=%s", (login,)).fetchone()
            if not user:
                raise HTTPException(401, "пользователь удалён")
            if permission not in load_permissions(c, user["role"]):
                inc("linkguard_access_denied_total")
                log.warning("access denied user=%s role=%s permission=%s ip=%s",
                            login, user["role"], permission, client_ip(request))
                raise HTTPException(403, f"нет права {permission}")
        return user
    return check


@app.post("/api/login")
def login(body: LoginIn, request: Request, response: Response):
    with db() as c:
        user = c.execute("SELECT * FROM users WHERE login=%s", (body.login,)).fetchone()
        if not user or not check_password(body.password, user["password_hash"]):
            inc("linkguard_login_failed_total")
            log.warning("login failed user=%r ip=%s", body.login, client_ip(request))
            raise HTTPException(401, "неверный логин или пароль")
        permissions = load_permissions(c, user["role"])
    token = secrets.token_urlsafe(32)
    cache.set("session:" + token, user["login"], ex=SESSION_TTL)  # сессия в Redis: её видят все три api
    response.set_cookie("session", token, max_age=SESSION_TTL, httponly=True, secure=True, samesite="strict")
    log.info("login ok user=%s ip=%s", user["login"], client_ip(request))
    return {"login": user["login"], "role": user["role"], "permissions": permissions}


@app.post("/api/logout")
def logout(request: Request, response: Response):
    cache.delete("session:" + request.cookies.get("session", ""))
    response.delete_cookie("session")
    return {"ok": True}


@app.get("/api/users")
def list_users(_user=Depends(require("users.manage"))):
    with db() as c:
        return c.execute("SELECT login, role FROM users ORDER BY login").fetchall()


@app.post("/api/users", status_code=201)
def create_user(body: UserIn, user=Depends(require("users.manage"))):
    try:
        with db() as c:
            c.execute("INSERT INTO users VALUES (%s, %s, %s)",
                      (body.login, hash_password(body.password), body.role))
    except psycopg.errors.UniqueViolation:
        raise HTTPException(409, "такой логин уже есть")
    except psycopg.errors.ForeignKeyViolation:
        raise HTTPException(422, "нет такой роли")
    log.info("user created login=%s role=%s by=%s", body.login, body.role, user["login"])
    return {"login": body.login, "role": body.role}


@app.patch("/api/users/{login}")
def change_role(login: str, body: UserRoleIn, user=Depends(require("users.manage"))):
    if login == "admin":
        raise HTTPException(400, "роль admin менять нельзя")
    try:
        with db() as c:
            changed = c.execute("UPDATE users SET role=%s WHERE login=%s", (body.role, login)).rowcount
    except psycopg.errors.ForeignKeyViolation:
        raise HTTPException(422, "нет такой роли")
    if not changed:
        raise HTTPException(404, "нет такого пользователя")
    log.info("user role changed login=%s role=%s by=%s", login, body.role, user["login"])
    return {"login": login, "role": body.role}


@app.delete("/api/users/{login}")
def delete_user(login: str, user=Depends(require("users.manage"))):
    if login == "admin":
        raise HTTPException(400, "admin удалить нельзя")
    with db() as c:
        deleted = c.execute("DELETE FROM users WHERE login=%s", (login,)).rowcount
    if not deleted:
        raise HTTPException(404, "нет такого пользователя")
    log.info("user deleted login=%s by=%s", login, user["login"])
    return {"deleted": login}


@app.get("/api/roles")
def list_roles(_user=Depends(require("users.manage"))):
    with db() as c:
        roles = [r["name"] for r in c.execute("SELECT name FROM roles ORDER BY name").fetchall()]
        return {role: load_permissions(c, role) for role in roles}


@app.put("/api/roles/{name}")
def save_role(name: str, body: RoleIn, user=Depends(require("users.manage"))):
    if name == "admin":
        raise HTTPException(400, "роль admin менять нельзя")
    if len(name) > 32 or not set(body.permissions) <= PERMISSIONS:
        raise HTTPException(422, "права бывают только такие: " + ", ".join(sorted(PERMISSIONS)))
    with db() as c, c.transaction():
        c.execute("INSERT INTO roles VALUES (%s) ON CONFLICT DO NOTHING", (name,))
        c.execute("DELETE FROM role_permissions WHERE role=%s", (name,))
        for permission in set(body.permissions):
            c.execute("INSERT INTO role_permissions VALUES (%s, %s)", (name, permission))
    log.info("role saved name=%r permissions=%s by=%s", name, body.permissions, user["login"])
    return {name: sorted(set(body.permissions))}


# Брокер сообщений

def amqp_connect():
    params = [pika.ConnectionParameters(host=h, credentials=AMQP_CREDS, connection_attempts=1,
                                        socket_timeout=2, blocked_connection_timeout=5, heartbeat=30)
              for h in AMQP_HOSTS]
    conn = pika.BlockingConnection(params)  # pika перебирает узлы по порядку: rabbit1 упал -> rabbit2
    ch = conn.channel()
    for q in (SCAN_QUEUE, RESULT_QUEUE):
        ch.queue_declare(q, durable=True, arguments={"x-queue-type": "quorum"})
    return conn, ch


def publish_scan(code, url):
    try:
        conn, ch = amqp_connect()
        ch.confirm_delivery()
        ch.basic_publish("", SCAN_QUEUE, json.dumps({"code": code, "url": url}),
                         pika.BasicProperties(delivery_mode=2, content_type="application/json"))
        conn.close()
        return True
    except pika.exceptions.AMQPError as e:
        log.error("publish failed: %r", e)
        return False


def on_result(channel, method, _props, body):
    r = json.loads(body)
    with db() as c:
        c.execute("UPDATE links SET status=%s, verdict=%s, checked_at=now() WHERE code=%s",
                  (r["status"], r["verdict"], r["code"]))
    cache.delete(f"link:{r['code']}")
    channel.basic_ack(method.delivery_tag)
    log.info("scan result %s -> %s (%s)", r["code"], r["status"], r["verdict"])


def results_consumer():
    while True:
        try:
            conn, ch = amqp_connect()
            ch.basic_qos(prefetch_count=10)
            ch.basic_consume(RESULT_QUEUE, on_result)
            log.info("results consumer connected to %s", conn._impl.params.host)
            ch.start_consuming()
        except Exception as e:
            log.warning("results consumer error: %r, reconnecting in 2s", e)
            time.sleep(2)


@app.on_event("startup")
def startup():
    with db() as c:
        c.execute("INSERT INTO users VALUES ('admin', %s, 'admin') ON CONFLICT DO NOTHING",
                  (hash_password(os.environ["ADMIN_PASSWORD"]),))
    threading.Thread(target=results_consumer, daemon=True).start()


@app.exception_handler(psycopg.OperationalError)
def db_down(_req, e):
    log.error("database unavailable: %r", e)
    return JSONResponse({"detail": "database unavailable"}, status_code=503)


@app.exception_handler(redis.RedisError)
def cache_down(_req, e):
    log.error("cache unavailable: %r", e)
    return JSONResponse({"detail": "cache unavailable"}, status_code=503)


# Ссылки

def validate_url(url):
    url = url.strip()
    p = urlparse(url)
    if p.scheme not in ("http", "https") or not p.netloc or len(url) > 2048:
        raise HTTPException(422, "нужен адрес http(s) не длиннее 2048 символов")
    return url


@app.get("/api/hello")
def hello():
    return {"message": "Hello from LinkGuard api!"}


@app.get("/api/health")
def health():
    result = {}
    try:
        with db() as c:
            row = c.execute("SELECT host(inet_server_addr()) AS addr").fetchone()
        result["postgres"] = {"ok": True, "master": row["addr"]}
    except psycopg.Error:
        result["postgres"] = {"ok": False}
    try:
        result["redis"] = {"ok": cache.ping()}
    except redis.RedisError:
        result["redis"] = {"ok": False}
    try:
        conn, _ = amqp_connect()
        result["rabbitmq"] = {"ok": True, "node": conn._impl.params.host}
        conn.close()
    except pika.exceptions.AMQPError:
        result["rabbitmq"] = {"ok": False}
    return result


@app.get("/api/links")
def list_links(_user=Depends(require("links.read"))):
    with db() as c:
        links = c.execute("SELECT * FROM links ORDER BY id DESC LIMIT 100").fetchall()
    for link in links:
        link["clicks"] = int(cache.get(f"clicks:{link['code']}") or 0)
    return links


@app.post("/api/links", status_code=201)
def create_link(body: LinkIn, _user=Depends(require("links.create"))):
    url = validate_url(body.url)
    code = secrets.token_hex(3)
    with db() as c:
        link = c.execute("INSERT INTO links (code, target_url) VALUES (%s, %s) RETURNING *",
                         (code, url)).fetchone()
    link["scan_queued"] = publish_scan(code, url)
    inc("linkguard_links_created_total")
    return link


@app.patch("/api/links/{code}")
def update_link(code: str, body: LinkIn, _user=Depends(require("links.edit"))):
    url = validate_url(body.url)
    with db() as c:
        link = c.execute("UPDATE links SET target_url=%s, status='pending', verdict=NULL, checked_at=NULL "
                         "WHERE code=%s RETURNING *", (url, code)).fetchone()
    if not link:
        raise HTTPException(404, "ссылка не найдена")
    cache.delete(f"link:{code}")
    link["scan_queued"] = publish_scan(code, url)
    return link


@app.delete("/api/links/{code}")
def delete_link(code: str, _user=Depends(require("links.delete"))):
    with db() as c:
        deleted = c.execute("DELETE FROM links WHERE code=%s", (code,)).rowcount
    if not deleted:
        raise HTTPException(404, "ссылка не найдена")
    cache.delete(f"link:{code}", f"clicks:{code}")
    return {"deleted": code}


PAGE = """<!doctype html><html lang="ru"><head><meta charset="utf-8"><title>LinkGuard</title></head>
<body><h1>{title}</h1><p>{text}</p></body></html>"""


@app.get("/s/{code}")
def follow(code: str):
    key = f"link:{code}"
    cached = cache.get(key)
    if cached:
        link = json.loads(cached)
        source = "HIT"
    else:
        with db() as c:
            link = c.execute("SELECT target_url, status, verdict FROM links WHERE code=%s", (code,)).fetchone()
        if not link:
            raise HTTPException(404, "ссылка не найдена")
        cache.set(key, json.dumps(link, ensure_ascii=False), ex=CACHE_TTL)
        source = "MISS"
    cache.incr(f"clicks:{code}")
    inc(f'linkguard_cache_total{{result="{source.lower()}"}}')
    inc(f'linkguard_redirects_total{{status="{link["status"]}"}}')
    headers = {"X-Cache": source}

    if link["status"] == "clean":
        return RedirectResponse(link["target_url"], status_code=302, headers=headers)
    if link["status"] == "malicious":
        page = PAGE.format(title="Опасная ссылка", text="Переход заблокирован: " + link["verdict"])
        return HTMLResponse(page, status_code=403, headers=headers)
    page = PAGE.format(title="Ссылка проверяется", text="Обновите страницу через пару секунд.")
    return HTMLResponse(page, status_code=202, headers=headers)
