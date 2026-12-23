const $ = (id) => document.getElementById(id);
const STATUS = { clean: "безопасна", malicious: "опасна", pending: "проверяется" };
let me = JSON.parse(sessionStorage.getItem("me") || "null");

async function api(method, path, body) {
  const res = await fetch(path, {
    method,
    headers: { "Content-Type": "application/json" },
    body: body && JSON.stringify(body),
  });
  if (res.status === 429) throw new Error("WAF: больше 10 запросов в минуту, подождите");
  const data = await res.json().catch(() => ({}));
  if (res.status === 401) setMe(null);
  if (!res.ok) throw new Error(typeof data.detail === "string" ? data.detail : "ошибка " + res.status);
  return data;
}

async function run(fn) {
  $("msg").textContent = "";
  try { await fn(); } catch (e) { $("msg").textContent = e.message; }
}

function can(permission) {
  return me.permissions.includes(permission);
}

function setMe(user) {
  me = user;
  if (me) sessionStorage.setItem("me", JSON.stringify(me)); else sessionStorage.removeItem("me");
  $("login-form").hidden = Boolean(me);
  $("login-form").style.display = me ? "none" : "";
  $("work").hidden = !me;
  if (!me) return;
  $("who").textContent = `${me.login} (${me.role})`;
  $("link-form").style.display = can("links.create") ? "" : "none";
  $("admin").hidden = !can("users.manage");
}

function addRow(table, cells) {
  const tr = document.createElement("tr");
  for (const c of cells) {
    const td = document.createElement("td");
    td.append(c);
    tr.append(td);
  }
  table.append(tr);
}

function button(text, fn) {
  const b = document.createElement("button");
  b.textContent = text;
  b.onclick = () => run(fn);
  return b;
}

async function loadLinks() {
  const links = await api("GET", "/api/links");
  $("links").replaceChildren();
  for (const l of links) {
    const a = document.createElement("a");
    a.href = "/s/" + l.code;
    a.target = "_blank";
    a.textContent = "/s/" + l.code;
    const status = document.createElement("span");
    status.className = l.status;
    status.textContent = STATUS[l.status] + (l.verdict ? ": " + l.verdict : "");
    const actions = document.createElement("span");
    if (can("links.edit")) actions.append(button("Изменить", async () => {
      const url = prompt("Новый адрес", l.target_url);
      if (!url) return;
      await api("PATCH", "/api/links/" + l.code, { url });
      setTimeout(() => run(loadLinks), 3000);
    }));
    if (can("links.delete")) actions.append(button("Удалить", async () => {
      await api("DELETE", "/api/links/" + l.code);
      await loadLinks();
    }));
    addRow($("links"), [a, l.target_url, status, String(l.clicks), actions]);
  }
}

async function loadUsers() {
  const users = await api("GET", "/api/users");
  $("users").replaceChildren();
  for (const u of users) {
    addRow($("users"), [u.login, u.role, u.login === "admin" ? "" : button("Удалить", async () => {
      await api("DELETE", "/api/users/" + u.login);
      await loadUsers();
    })]);
  }
}

$("login-form").onsubmit = (e) => {
  e.preventDefault();
  run(async () => {
    setMe(await api("POST", "/api/login", { login: $("login").value, password: $("password").value }));
    $("password").value = "";
    await loadLinks();
  });
};

$("link-form").onsubmit = (e) => {
  e.preventDefault();
  run(async () => {
    await api("POST", "/api/links", { url: $("url").value });
    $("url").value = "";
    setTimeout(() => run(loadLinks), 3000);
  });
};

$("user-form").onsubmit = (e) => {
  e.preventDefault();
  run(async () => {
    await api("POST", "/api/users",
      { login: $("new-login").value, password: $("new-password").value, role: $("new-role").value });
    e.target.reset();
    await loadUsers();
  });
};

$("logout").onclick = () => run(async () => { await api("POST", "/api/logout"); setMe(null); });
$("refresh").onclick = () => run(loadLinks);
$("show-users").onclick = () => run(loadUsers);

setMe(me);
if (me) run(loadLinks);
