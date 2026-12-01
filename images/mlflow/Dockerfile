# syntax=docker/dockerfile:1
# Slim MLflow server image. The official "-full" image ships every extra (~2x the size, more CVEs);
# this one has only what the server needs: Postgres driver, Azure Blob client, basic-auth app.
FROM python:3.12-slim AS build
RUN python -m venv /venv
COPY requirements.txt /tmp/requirements.txt
RUN /venv/bin/pip install --no-cache-dir -r /tmp/requirements.txt

FROM python:3.12-slim
ENV PATH="/venv/bin:$PATH" \
    PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    HOME=/tmp
RUN useradd --uid 10001 --no-create-home --shell /usr/sbin/nologin mlflow
COPY --from=build /venv /venv
USER 10001
EXPOSE 5000
ENTRYPOINT ["mlflow"]
CMD ["server", "--help"]
