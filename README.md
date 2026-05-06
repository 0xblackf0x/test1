# IAST GitLab VPS Stand

Docker Compose стенд для GitLab CE, GitLab Runner с Docker executor и nginx reverse proxy. Он нужен, чтобы гонять IAST overhead pipelines для:

- OWASP Benchmark Java: `benchmark.<domain>`
- Vulnerable Bank: `bank.<domain>`
- Vulnerable Django App: `django.<domain>`
- GitLab UI: `gitlab.<domain>`

## 1. Требования

На VPS нужны:

- Linux host с Docker Engine и Docker Compose plugin
- открытые входящие порты `80/tcp` и `2222/tcp`
- DNS A-записи на IP VPS:

```text
gitlab.example.com    A  <VPS_IP>
benchmark.example.com A  <VPS_IP>
bank.example.com      A  <VPS_IP>
django.example.com    A  <VPS_IP>
```

В примерах ниже замени `example.com` на свой домен.

## 2. Настройка `.env`

```sh
cp .env.example .env
```

Минимально поменяй:

```dotenv
PUBLIC_DOMAIN=example.com
GITLAB_HOSTNAME=gitlab.example.com
GITLAB_EXTERNAL_URL=http://gitlab.example.com
GITLAB_API_URL=http://gitlab:8929

GITLAB_ROOT_PASSWORD=<strong-root-password>
GITLAB_BOOTSTRAP_PAT=<long-random-token>
```

Порты приложений после IAST pipeline:

```dotenv
BENCHMARK_APP_PORT=18080
BANK_APP_PORT=15000
DJANGO_APP_PORT=18085
```

GitLab HTTP порт `8929` привязан к `127.0.0.1`; наружу GitLab идет через nginx на `80`. Nginx запущен в host network, поэтому он проксирует GitLab и keepalive-приложения через локальные host-порты. Git over SSH доступен как `ssh://git@gitlab.example.com:2222/...`.

## 3. Запуск стенда

```sh
docker compose up -d
docker compose logs -f bootstrap-runner
```

Первый старт GitLab долгий. Bootstrap контейнер ждет Rails, отключает global Auto DevOps, создает instance runner и регистрирует Docker executor.

Проверка:

```sh
docker compose ps
docker compose exec gitlab-runner gitlab-runner list
docker compose exec gitlab-runner gitlab-runner verify
```

Открыть GitLab:

```text
http://gitlab.example.com
```

Логин:

```text
user: root
password: значение GITLAB_ROOT_PASSWORD из .env
```

## 4. IAST secrets в GitLab

В каждом проекте открой **Settings > CI/CD > Variables** и добавь:

```text
IAST_SERVER_URL=http://<iast-server>
IAST_AUTH_TOKEN=<token>
```

Переменные должны быть доступны pipeline. Если ветка не protected, не ставь `Protected`, иначе job их не увидит. Если токена нет, `iast-agent` должен падать красным.

Опционально:

```text
IAST_TEMPLATE_ID=1
IAST_AGENT_LANGUAGE=java      # для BenchmarkJava
IAST_AGENT_LANGUAGE=python    # для bank/django
IAST_PYTHON_ABI=cp39          # для bank/django images на Python 3.9
IAST_PYTHON_PLATFORM=manylinux_2_28_x86_64
```

Для Python pipeline скачивает wheel вида `immunity_python_agent-<cpXY>-<platform>.whl`, ставит его через `pip`, а приложения подключают middleware при `IAST_ENABLED=true`.

## 5. Проекты и пайплайны

Залей в GitLab три репозитория:

- `BenchmarkJava`
- `vuln-bank`
- `vulnerable-django-app`

У каждого проекта уже должен быть `.gitlab-ci.yml` с одинаковой схемой:

```text
build -> baseline crawl -> iast-agent -> iast build -> iast crawl -> overhead report
```

Что делает pipeline:

- собирает обычный образ приложения и crawler
- прогоняет baseline crawler
- снимает `docker stats` под нагрузкой
- скачивает IAST agent
- пересобирает/запускает приложение с IAST
- снова прогоняет crawler и метрики
- кладет markdown overhead report в artifacts
- по умолчанию оставляет IAST-приложение поднятым для ручной проверки

## 6. Адреса после pipeline

После успешного `iast-crawl` nginx маршрутизирует:

```text
http://benchmark.example.com -> BenchmarkJava IAST app, host port 18080
http://bank.example.com      -> Vulnerable Bank IAST app, host port 15000
http://django.example.com    -> Vulnerable Django App IAST app, host port 18085
```

В artifacts job `iast-crawl` также есть `keepalive.env` с `APP_URL` и `STOP_COMMAND`.

Важно: если меняешь keepalive-порты в CI, синхронно поменяй `BENCHMARK_APP_PORT`, `BANK_APP_PORT`, `DJANGO_APP_PORT` в `.env` стенда и пересоздай nginx:

```sh
docker compose up -d --force-recreate nginx
```

## 7. Перезапуск overhead теста

В GitLab UI:

1. Открой проект.
2. Перейди в **Build > Pipelines**.
3. Нажми **Run pipeline**.
4. Выбери ветку.
5. Запусти pipeline.

Через API:

```sh
curl --request POST \
  --form token=<trigger-token> \
  --form ref=master \
  http://gitlab.example.com/api/v4/projects/<project-id>/trigger/pipeline
```

Остановить оставленное после pipeline приложение можно командой из `artifacts/iast/keepalive.env`.

## 8. Полезные команды стенда

```sh
docker compose logs -f nginx
docker compose logs -f gitlab
docker compose logs -f gitlab-runner
docker compose exec gitlab gitlab-ctl status
docker compose exec gitlab-runner gitlab-runner verify
```

Перезапустить только nginx после изменения домена или портов:

```sh
docker compose up -d --force-recreate nginx
```

Полный сброс стенда с удалением GitLab data и runner config:

```sh
docker compose down -v
docker compose up -d
```

## 9. HTTPS

Сейчас nginx настроен на HTTP, чтобы стенд был максимально простым и не зависел от ACME. Для публичного долгоживущего VPS лучше поставить TLS перед этим nginx, например через внешний Caddy/Traefik/cloud load balancer, либо расширить текущий nginx certbot/ACME слоем.

Если включишь HTTPS, поменяй:

```dotenv
GITLAB_EXTERNAL_URL=https://gitlab.example.com
```

и пересоздай GitLab:

```sh
docker compose up -d --force-recreate gitlab nginx bootstrap-runner
```
