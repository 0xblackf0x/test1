COMPOSE ?= docker compose

.PHONY: up ps logs nginx-logs gitlab-logs runner-logs password verify restart-nginx down reset

up:
	$(COMPOSE) up -d

ps:
	$(COMPOSE) ps

logs:
	$(COMPOSE) logs -f bootstrap-runner

nginx-logs:
	$(COMPOSE) logs -f nginx

gitlab-logs:
	$(COMPOSE) logs -f gitlab

runner-logs:
	$(COMPOSE) logs -f gitlab-runner

password:
	@file=".env"; \
	if [ ! -f "$$file" ]; then file=".env.example"; fi; \
	awk -F= '/^GITLAB_ROOT_PASSWORD=/ { sub(/^[^=]*=/, ""); print; found=1 } END { if (!found) print "ChangeMe12345678!" }' "$$file" 2>/dev/null || \
		printf '%s\n' "ChangeMe12345678!"

verify:
	$(COMPOSE) exec gitlab-runner gitlab-runner list
	$(COMPOSE) exec gitlab-runner gitlab-runner verify

restart-nginx:
	$(COMPOSE) up -d --force-recreate nginx

down:
	$(COMPOSE) down -v
