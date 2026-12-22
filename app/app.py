"""
Expense Tracker REST API.

Невеликий клієнт-серверний додаток для обліку особистих витрат.
Сховище обирається змінною оточення DATABASE_URL:
  * postgresql://user:pass@host:port/db  -> PostgreSQL (у контейнері, дані у volume)
  * не задано                            -> SQLite-файл (DATA_DIR/expenses.db)
"""
import os
import socket
import sqlite3
import time
from datetime import date, datetime, timezone

from flask import Flask, jsonify, request

APP_VERSION = "1.0.0"
DATABASE_URL = os.getenv("DATABASE_URL", "")
DATA_DIR = os.getenv("DATA_DIR", os.path.join(os.path.dirname(__file__), "data"))
USE_PG = DATABASE_URL.startswith("postgres")

if USE_PG:
    # pg8000 — драйвер PostgreSQL на чистому Python (без нативних DLL),
    # тому однаково працює і на хості (Windows/Linux), і в контейнері.
    from urllib.parse import unquote, urlparse

    import pg8000.dbapi

    _pg = urlparse(DATABASE_URL)
    PG_PARAMS = dict(
        user=unquote(_pg.username or "postgres"),
        password=unquote(_pg.password or ""),
        host=_pg.hostname or "localhost",
        port=_pg.port or 5432,
        database=_pg.path.lstrip("/") or "postgres",
        timeout=5,
    )

CATEGORIES = {"food", "transport", "housing", "health", "fun", "education", "other"}

app = Flask(__name__)
app.json.ensure_ascii = False  # кирилиця у JSON без \uXXXX


# ---------------------------------------------------------------- storage ---
def get_conn():
    if USE_PG:
        return pg8000.dbapi.connect(**PG_PARAMS)
    os.makedirs(DATA_DIR, exist_ok=True)
    return sqlite3.connect(os.path.join(DATA_DIR, "expenses.db"))


def q(sql):
    """SQL пишемо з '?', для PostgreSQL замінюємо на '%s'."""
    return sql.replace("?", "%s") if USE_PG else sql


def run(sql, params=(), fetch=None):
    conn = get_conn()
    try:
        cur = conn.cursor()
        cur.execute(q(sql), params)
        result = None
        if fetch:
            cols = [d[0] for d in cur.description]
            rows = cur.fetchall() if fetch == "all" else cur.fetchmany(1)
            rows = [dict(zip(cols, r)) for r in rows]
            result = rows if fetch == "all" else (rows[0] if rows else None)
        conn.commit()
        return result
    finally:
        conn.close()


def init_db():
    id_col = "SERIAL PRIMARY KEY" if USE_PG else "INTEGER PRIMARY KEY AUTOINCREMENT"
    run(f"""
        CREATE TABLE IF NOT EXISTS expenses (
            id          {id_col},
            title       VARCHAR(120) NOT NULL,
            amount      NUMERIC(10,2) NOT NULL CHECK (amount > 0),
            category    VARCHAR(30)  NOT NULL,
            spent_on    DATE         NOT NULL,
            created_at  TIMESTAMP    NOT NULL
        )
    """)


def serialize(row):
    row = dict(row)
    row["amount"] = float(row["amount"])
    for key in ("spent_on", "created_at"):
        if isinstance(row.get(key), (date, datetime)):
            row[key] = row[key].isoformat()
    return row


def validate(payload, partial=False):
    errors = {}
    data = {}
    if not partial or "title" in payload:
        title = str(payload.get("title", "")).strip()
        if not title:
            errors["title"] = "required"
        data["title"] = title[:120]
    if not partial or "amount" in payload:
        try:
            amount = round(float(payload.get("amount")), 2)
            if amount <= 0:
                raise ValueError
            data["amount"] = amount
        except (TypeError, ValueError):
            errors["amount"] = "must be a positive number"
    if not partial or "category" in payload:
        category = str(payload.get("category", "other")).lower()
        if category not in CATEGORIES:
            errors["category"] = f"one of {sorted(CATEGORIES)}"
        data["category"] = category
    if not partial or "spent_on" in payload:
        raw = payload.get("spent_on") or date.today().isoformat()
        try:
            data["spent_on"] = date.fromisoformat(str(raw)).isoformat()
        except ValueError:
            errors["spent_on"] = "format YYYY-MM-DD"
    return data, errors


# ------------------------------------------------------------- endpoints ---
@app.get("/api/health")
def health():
    try:
        run("SELECT 1", fetch="one")
        db_ok = True
    except Exception as exc:  # noqa: BLE001
        app.logger.error("DB check failed: %s", exc)
        db_ok = False
    return jsonify(
        status="ok" if db_ok else "degraded",
        storage="postgresql" if USE_PG else "sqlite",
        hostname=socket.gethostname(),
        version=APP_VERSION,
    ), (200 if db_ok else 503)


@app.get("/api/expenses")
def list_expenses():
    sql = "SELECT * FROM expenses"
    params = []
    category = request.args.get("category")
    if category:
        sql += " WHERE category = ?"
        params.append(category.lower())
    sql += " ORDER BY spent_on DESC, id DESC"
    rows = run(sql, tuple(params), fetch="all")
    return jsonify([serialize(r) for r in rows])


@app.get("/api/expenses/<int:expense_id>")
def get_expense(expense_id):
    row = run("SELECT * FROM expenses WHERE id = ?", (expense_id,), fetch="one")
    if not row:
        return jsonify(error="not found"), 404
    return jsonify(serialize(row))


@app.post("/api/expenses")
def create_expense():
    payload = request.get_json(silent=True)
    if not isinstance(payload, dict):
        return jsonify(error="body must be a JSON object (UTF-8)"), 400
    data, errors = validate(payload)
    if errors:
        return jsonify(errors=errors), 400
    now = datetime.now(timezone.utc).replace(tzinfo=None).isoformat(timespec="seconds")
    params = (data["title"], data["amount"], data["category"], data["spent_on"], now)
    if USE_PG:
        row = run(
            "INSERT INTO expenses (title, amount, category, spent_on, created_at) "
            "VALUES (?, ?, ?, ?, ?) RETURNING *", params, fetch="one")
    else:
        run("INSERT INTO expenses (title, amount, category, spent_on, created_at) "
            "VALUES (?, ?, ?, ?, ?)", params)
        row = run("SELECT * FROM expenses ORDER BY id DESC LIMIT 1", fetch="one")
    return jsonify(serialize(row)), 201


@app.put("/api/expenses/<int:expense_id>")
def update_expense(expense_id):
    if not run("SELECT id FROM expenses WHERE id = ?", (expense_id,), fetch="one"):
        return jsonify(error="not found"), 404
    payload = request.get_json(silent=True)
    if not isinstance(payload, dict):
        return jsonify(error="body must be a JSON object (UTF-8)"), 400
    data, errors = validate(payload, partial=True)
    if errors:
        return jsonify(errors=errors), 400
    if data:
        sets = ", ".join(f"{k} = ?" for k in data)
        run(f"UPDATE expenses SET {sets} WHERE id = ?", (*data.values(), expense_id))
    return get_expense(expense_id)


@app.delete("/api/expenses/<int:expense_id>")
def delete_expense(expense_id):
    if not run("SELECT id FROM expenses WHERE id = ?", (expense_id,), fetch="one"):
        return jsonify(error="not found"), 404
    run("DELETE FROM expenses WHERE id = ?", (expense_id,))
    return "", 204


@app.get("/api/stats")
def stats():
    rows = run(
        "SELECT category, COUNT(*) AS cnt, SUM(amount) AS total "
        "FROM expenses GROUP BY category ORDER BY total DESC", fetch="all")
    by_category = {r["category"]: {"count": int(r["cnt"]), "total": float(r["total"])} for r in rows}
    return jsonify(
        total=round(sum(c["total"] for c in by_category.values()), 2),
        count=sum(c["count"] for c in by_category.values()),
        by_category=by_category,
    )


def init_db_with_retry(attempts=15, delay=2):
    """БД у контейнері може стартувати повільніше за додаток — чекаємо її."""
    for i in range(1, attempts + 1):
        try:
            init_db()
            return
        except Exception as exc:  # noqa: BLE001
            print(f"[init] DB not ready ({i}/{attempts}): {exc}")
            time.sleep(delay)
    raise SystemExit("Database is unavailable")


init_db_with_retry()

if __name__ == "__main__":
    port = int(os.getenv("PORT", "8080"))
    print(f"Expense Tracker {APP_VERSION} | storage={'postgresql' if USE_PG else 'sqlite'} | port={port}")
    app.run(host="0.0.0.0", port=port)
