#!/bin/sh
set -eu

log() {
  printf '%s %s\n' "$(date '+%H:%M:%S')" "$*"
}

require_var() {
  var_name="$1"
  eval "value=\${$var_name:-}"
  if [ -z "$value" ]; then
    log "Missing required environment variable: $var_name"
    exit 1
  fi
}

require_var GITLAB_CONTAINER_NAME
require_var RUNNER_CONTAINER_NAME
require_var GITLAB_EXTERNAL_URL
require_var GITLAB_BOOTSTRAP_PAT
require_var RUNNER_DESCRIPTION
require_var RUNNER_TAG_LIST
require_var CI_DOCKER_NETWORK
require_var GITLAB_INTERNAL_URL

DISABLE_AUTO_DEVOPS="${DISABLE_AUTO_DEVOPS:-true}"
GITLAB_API_URL="${GITLAB_API_URL:-$GITLAB_INTERNAL_URL}"

ensure_runner_config() {
  log "Ensuring runner uses internal GitLab clone URL: $GITLAB_INTERNAL_URL"
  docker exec \
    -e GITLAB_INTERNAL_URL="$GITLAB_INTERNAL_URL" \
    -e CI_DOCKER_NETWORK="$CI_DOCKER_NETWORK" \
    "$RUNNER_CONTAINER_NAME" \
    sh -eu -c '
      config=/etc/gitlab-runner/config.toml

      if grep -q "clone_url =" "$config"; then
        sed -i "s#^[[:space:]]*clone_url = .*#  clone_url = \"$GITLAB_INTERNAL_URL\"#" "$config"
      else
        sed -i "/^[[:space:]]*url = /a\  clone_url = \"$GITLAB_INTERNAL_URL\"" "$config"
      fi

      if grep -q "network_mode =" "$config"; then
        sed -i "s#^[[:space:]]*network_mode = .*#    network_mode = \"$CI_DOCKER_NETWORK\"#" "$config"
      else
        sed -i "/^[[:space:]]*privileged = /a\    network_mode = \"$CI_DOCKER_NETWORK\"" "$config"
      fi
    '
}

log "Waiting for GitLab Rails to become ready. First boot can take several minutes."
until docker exec "$GITLAB_CONTAINER_NAME" gitlab-rails runner "puts 'ready'" >/dev/null 2>&1; do
  sleep 15
done

if [ "$DISABLE_AUTO_DEVOPS" = "true" ]; then
  log "Disabling global Auto DevOps so demo projects use explicit .gitlab-ci.yml files."
  docker exec "$GITLAB_CONTAINER_NAME" gitlab-rails runner \
    "ApplicationSetting.current.update!(auto_devops_enabled: false)" >/dev/null
fi

if docker exec "$RUNNER_CONTAINER_NAME" test -s /etc/gitlab-runner/config.toml &&
  docker exec "$RUNNER_CONTAINER_NAME" grep -q 'token = "glrt-' /etc/gitlab-runner/config.toml; then
  log "GitLab Runner already has an authentication token; refreshing local executor settings."
  ensure_runner_config
  docker restart "$RUNNER_CONTAINER_NAME" >/dev/null
  exit 0
fi

log "Creating or refreshing bootstrap API token for root."
docker exec \
  -e GITLAB_BOOTSTRAP_PAT="$GITLAB_BOOTSTRAP_PAT" \
  "$GITLAB_CONTAINER_NAME" \
  gitlab-rails runner "
    token_value = ENV.fetch('GITLAB_BOOTSTRAP_PAT')
    token_digest = Gitlab::CryptoHelper.sha256(token_value)
    PersonalAccessToken.unscoped.where(token_digest: token_digest).delete_all

    user = User.find_by_username('root')
    token = user.personal_access_tokens.create!(
      scopes: ['api'],
      name: 'iast bootstrap runner token',
      expires_at: 365.days.from_now.to_date
    )
    token.set_token(token_value)
    token.save!
  " >/dev/null

log "Creating instance runner configuration through GitLab API."
runner_response="$(
  wget -qO- \
    --header "PRIVATE-TOKEN: $GITLAB_BOOTSTRAP_PAT" \
    --post-data "runner_type=instance_type&description=$RUNNER_DESCRIPTION&run_untagged=true&tag_list=$RUNNER_TAG_LIST" \
    "$GITLAB_API_URL/api/v4/user/runners"
)"

runner_token="$(printf '%s' "$runner_response" | sed -n 's/.*"token":"\([^"]*\)".*/\1/p')"
if [ -z "$runner_token" ]; then
  log "Could not extract runner token from GitLab API response:"
  printf '%s\n' "$runner_response"
  exit 1
fi

log "Registering Docker executor runner."
docker exec "$RUNNER_CONTAINER_NAME" gitlab-runner register \
  --non-interactive \
  --url "$GITLAB_EXTERNAL_URL" \
  --token "$runner_token" \
  --executor docker \
  --clone-url "$GITLAB_INTERNAL_URL" \
  --docker-image alpine:3.20 \
  --name "$RUNNER_DESCRIPTION" \
  --docker-network-mode "$CI_DOCKER_NETWORK" \
  --docker-privileged=true \
  --docker-volumes "/var/run/docker.sock:/var/run/docker.sock" \
  --docker-volumes "/cache"

log "Restarting runner container so it picks up the generated config."
docker restart "$RUNNER_CONTAINER_NAME" >/dev/null

log "Runner bootstrap completed."
