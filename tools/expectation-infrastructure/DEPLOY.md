# Deploying this, from cold

Everything below is one sitting, maybe fifteen minutes. Nothing here has been done yet —
the code is committed but the Render service does not exist.

## 1. Push

```bash
cd "$HOME/Library/CloudStorage/GoogleDrive-kristian@thisisrupture.com/My Drive/Rupture/Rupture Assets/my-website"
git push
```

One commit goes up. Nothing deploys yet, because no service is watching this folder.

## 2. Create the Render service

Render → **New** → **Web Service** → connect **`thisisrupture/my-website`**.

| field | value |
|---|---|
| Name | `expectation-infrastructure` |
| Branch | `main` |
| **Root Directory** | **`tools/expectation-infrastructure`** |
| Runtime | Python 3 |
| Build command | `pip install -r requirements.txt` |
| Start command | `uvicorn app.main:app --host 0.0.0.0 --port $PORT` |
| Region | Frankfurt |
| Instance | Starter |
| Health check path | `/healthz` |

**Root Directory is the one that matters.** Leave it blank and Render tries to build the
Astro website instead of this app. It is also what stops a website commit triggering a
pointless redeploy of this tool.

This is the same arrangement as `tools/sameness-index`, whose service is `rupture-tools`.
Copy its settings if in doubt.

## 3. Paste the five secrets

Environment tab. The values are in your local `.env`, which is gitignored and stays that
way.

| key | where it comes from |
|---|---|
| `DATABASE_URL` | Supabase → **Rupture Tools** → Settings → Database → Connection string → URI, **session pooler** (not the direct connection — Render will exhaust its limit) |
| `ANTHROPIC_API_KEY` | console.anthropic.com → API keys |
| `ANTHROPIC_MODEL` | the current model id you want running interviews |
| `CONSOLE_USER` | your choice |
| `CONSOLE_PASSWORD` | your choice — **without it the console refuses to serve at all**, by design |

`PYTHON_VERSION` is set to `3.12` in `render.yaml`; set it here too if Render picks
something else.

## 4. Check it came up

- `https://<service>.onrender.com/healthz` returns `{"ok": true}` — the database
  connection is good.
- `/console` prompts for the Basic auth credentials you just set.
- Create a client. It now asks for an **email domain**, which is required: it is how
  people, mail and documents are matched to that client, and without one everybody with
  an email address reads as external.

## If it fails

In likelihood order:

1. **Wrong `ANTHROPIC_MODEL`.** Fails only when an interview starts, not at boot.
2. **Direct Postgres URI instead of the session pooler.** Fails at `/healthz`.
3. **Root Directory blank.** The build log will be full of Astro, not pip.
4. **`CONSOLE_PASSWORD` missing.** `/console` returns 500 with a plain explanation.

## Left deliberately alone

`requirements.txt` uses version floors rather than pins, and its own comment says to pin
them once a working combination is known. One is now known — `anthropic 1.0.0`,
`fastapi 0.141.1`, `psycopg 3.3.4` on Python 3.14 locally — but pinning is a change, and
changing versions in the same sitting as a first deploy means two variables instead of
one. Deploy first on the floors, then pin what Render actually resolved.

Local is Python 3.14; Render is pinned to 3.12. Worth closing that gap eventually, not
before the first deploy.
