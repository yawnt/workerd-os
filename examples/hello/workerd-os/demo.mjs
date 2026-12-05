export class Counter {
  constructor(state) {
    this.sql = state.storage.sql;
    this.sql.exec("CREATE TABLE IF NOT EXISTS hits (id INTEGER PRIMARY KEY, n INTEGER NOT NULL)");
    this.sql.exec("INSERT OR IGNORE INTO hits (id, n) VALUES (1, 0)");
  }

  async fetch() {
    this.sql.exec("UPDATE hits SET n = n + 1 WHERE id = 1");
    const row = this.sql.exec("SELECT n FROM hits WHERE id = 1").one();
    return Response.json({
      count: row.n,
      storage: "tmpfs (/var/lib/workerd)",
    });
  }
}

async function readCred(env, name) {
  const resp = await env.CREDS.fetch(`http://creds/${name}`);
  if (!resp.ok) return null;
  return (await resp.text()).trim();
}

async function sha256Hex(value) {
  const data = new TextEncoder().encode(value);
  const digest = await crypto.subtle.digest("SHA-256", data);
  return Array.from(new Uint8Array(digest), (b) => b.toString(16).padStart(2, "0")).join("");
}

function escapeHtml(s) {
  return String(s).replace(/[&<>"']/g, (c) => ({
    "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;",
  }[c]));
}

export default {
  async fetch(request, env) {
    const url = new URL(request.url);

    if (url.pathname === "/health") {
      return Response.json({
        ok: true,
        os: "workerd-os",
        runtime: "workerd",
        greeting: await readCred(env, "workerd.greeting"),
      });
    }

    if (url.pathname === "/do") {
      const id = env.COUNTER.idFromName("global");
      return env.COUNTER.get(id).fetch(request);
    }

    if (url.pathname === "/creds") {
      const [greeting, secret, clusterKey] = await Promise.all([
        readCred(env, "workerd.greeting"),
        readCred(env, "workerd.secret"),
        readCred(env, "workerd.cluster-key"),
      ]);
      return Response.json({
        greeting,
        secret: secret === null ? null : {
          present: true,
          length: secret.length,
          sha256: await sha256Hex(secret),
        },
        clusterKeyPresent: clusterKey !== null,
      });
    }

    if (url.pathname === "/https") {
      const resp = await fetch("https://example.com");
      const text = await resp.text();
      const titleMatch = text.match(/<title>([^<]+)<\/title>/i);
      return Response.json({
        status: resp.status,
        ok: resp.ok,
        title: titleMatch ? titleMatch[1] : null,
      });
    }

    if (url.pathname === "/") {
      const [greeting, secret, doResp] = await Promise.all([
        readCred(env, "workerd.greeting"),
        readCred(env, "workerd.secret"),
        env.COUNTER.get(env.COUNTER.idFromName("global")).fetch(request),
      ]);
      const { count } = await doResp.json();
      const secretSummary = secret
        ? `present (${secret.length} bytes, sha256: ${(await sha256Hex(secret)).slice(0, 16)}...)`
        : "not passed";

      const html = `<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width,initial-scale=1" />
  <title>workerd-os</title>
  <style>
    body { font-family: ui-monospace, SFMono-Regular, Menlo, monospace; background: #0b0d10; color: #e6edf3; max-width: 720px; margin: 3rem auto; padding: 0 1.25rem; line-height: 1.6; }
    h1 { color: #f6821f; margin-bottom: 0.25rem; }
    .sub { color: #8b949e; margin-top: 0; }
    .card { background: #161b22; border: 1px solid #30363d; border-radius: 8px; padding: 1rem 1.25rem; margin: 1.25rem 0; }
    dt { color: #8b949e; font-size: 0.85rem; }
    dd { margin: 0 0 0.75rem 0; color: #f0f6fc; }
    a { color: #58a6ff; text-decoration: none; margin-right: 1rem; }
    a:hover { text-decoration: underline; }
  </style>
</head>
<body>
  <h1>workerd-os</h1>
  <p class="sub">Diskless StageX Linux &mdash; systemd + workerd only</p>
  <div class="card">
    <dl>
      <dt>systemd credential (workerd.greeting)</dt>
      <dd>${escapeHtml(greeting || "not passed")}</dd>
      <dt>systemd secret credential (workerd.secret)</dt>
      <dd>${escapeHtml(secretSummary)}</dd>
      <dt>SQLite Durable Object hits (tmpfs /var/lib/workerd)</dt>
      <dd>${count}</dd>
    </dl>
  </div>
  <p>
    <a href="/health">/health</a>
    <a href="/do">/do</a>
    <a href="/creds">/creds</a>
    <a href="/https">/https</a>
  </p>
</body>
</html>`;
      return new Response(html, { headers: { "content-type": "text/html; charset=utf-8" } });
    }

    return new Response("not found", { status: 404 });
  },
};
