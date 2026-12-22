# Expense Tracker — ЛР-1 «Контейнеризація додатку»

REST API для обліку особистих витрат (Python / Flask) та PostgreSQL у Docker-контейнері
з постійним зберіганням даних у **volume**.

## Структура

```
expense-tracker/
├── app/
│   ├── app.py              # REST API (Flask), SQLite або PostgreSQL
│   └── requirements.txt    # залежності Python
├── db/
│   ├── Dockerfile          # образ PostgreSQL 16 зі схемою
│   └── init.sql            # схема + демо-дані (виконується при порожньому volume)
├── Dockerfile              # образ REST API
├── .dockerignore
└── deploy.sh               # bash-скрипт розгортання
```

## Вимоги

* Docker 20+ (Docker Desktop на Windows/macOS або Docker Engine на Linux)
* Python 3.10+ (для запуску API на хості)
* bash і curl (на Windows — Git Bash)

## Швидкий старт

```bash
chmod +x deploy.sh

# Початковий рівень
./deploy.sh local            # API на хості, http://localhost:8080
./deploy.sh container        # API в контейнері, http://localhost:8081
./deploy.sh demo http://localhost:8081

# Середній рівень: API на хості ↔ PostgreSQL у контейнері (volume expense_pg_data)
./deploy.sh host             # термінал 1 — залишається відкритим
./deploy.sh demo             # термінал 2
./deploy.sh persist-test     # видалити контейнер БД, створити заново, перевірити дані
./deploy.sh status
```

## Endpoint'и

| Метод  | URL                         | Опис                                  |
|--------|-----------------------------|---------------------------------------|
| GET    | `/api/health`               | стан сервісу та тип сховища           |
| GET    | `/api/expenses[?category=]` | список витрат (з фільтром)            |
| GET    | `/api/expenses/{id}`        | одна витрата                          |
| POST   | `/api/expenses`             | додати `{title, amount, category, spent_on}` |
| PUT    | `/api/expenses/{id}`        | змінити поля                          |
| DELETE | `/api/expenses/{id}`        | видалити                              |
| GET    | `/api/stats`                | суми за категоріями                   |

Категорії: `food, transport, housing, health, fun, education, other`.
