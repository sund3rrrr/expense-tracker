# ---------- Образ БД PostgreSQL з початковою схемою ----------
FROM postgres:16-alpine

# Скрипти з /docker-entrypoint-initdb.d виконуються ОДИН раз —
# лише коли каталог даних (volume) порожній.
COPY init.sql /docker-entrypoint-initdb.d/01-init.sql

# Тут PostgreSQL зберігає файли БД — сюди монтується іменований volume
VOLUME ["/var/lib/postgresql/data"]
EXPOSE 5432
