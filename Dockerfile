# ---------- Образ REST API "Expense Tracker" ----------
FROM python:3.12-slim

LABEL org.opencontainers.image.title="expense-tracker-api" \
      org.opencontainers.image.description="REST API для обліку витрат (ЛР-1)"

# Не створювати .pyc, одразу виводити логи у stdout
ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PORT=8080 \
    DATA_DIR=/data

WORKDIR /srv/app

# Спочатку лише залежності — цей шар кешується, доки requirements.txt не зміниться
COPY app/requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

# Код додатку
COPY app/app.py .

# Непривілейований користувач + каталог для даних (точка монтування volume)
RUN useradd --system --uid 10001 appuser \
 && mkdir -p /data && chown appuser /data
USER appuser

VOLUME ["/data"]
EXPOSE 8080

# Docker сам перевіряє, що API відповідає
HEALTHCHECK --interval=15s --timeout=3s --start-period=10s --retries=3 \
  CMD python -c "import urllib.request,os; urllib.request.urlopen(f'http://127.0.0.1:{os.environ[\"PORT\"]}/api/health')" || exit 1

CMD ["sh", "-c", "gunicorn --bind 0.0.0.0:${PORT} --workers 2 --access-logfile - app:app"]
