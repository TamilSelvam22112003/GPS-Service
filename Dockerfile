FROM python:3.12-slim AS runtime

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PIP_NO_CACHE_DIR=1

WORKDIR /app
COPY pyproject.toml README.md ./
COPY src ./src
COPY migrations ./migrations
RUN pip install --no-cache-dir .

RUN useradd --system --uid 10001 --create-home gps
USER 10001

EXPOSE 8000/tcp 5023/tcp
CMD ["uvicorn", "gps_service.main:app", "--host", "0.0.0.0", "--port", "8000"]
