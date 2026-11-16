#!/bin/sh
# Copyright 2025 Google LLC
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

set -e

ACTION=${1:-}

prep_assets() {
  echo "Preparing Web Demo assets..."
  cd cloud_simulation/web_demo || exit 1

  # Substitute environment variables into the app.yaml template
  # Note: Using a different delimiter for sed to avoid conflicts with URLs.
  CORS_ORIGIN="https://${_ENVIRONMENT}-dot-cloud-telemetry-simulation.ey.r.appspot.com"

  sed -i "s|__ENVIRONMENT__|${_ENVIRONMENT}|g; \
          s|__VPC_ACCESS_CONNECTOR__|$(cat /workspace/vpc_access_connector)|g; \
          s|__CORS_ORIGIN__|${CORS_ORIGIN}|g; \
          s|__CLOUD_FUNCTION_RECEIVE_REQUEST__|$(cat /workspace/receive_request_url)|g; \
          s|__CLOUD_FUNCTION_DELETE__|$(cat /workspace/delete_url)|g; \
          s|__OAUTH_CLIENT_ID__|${_WEB_CLIENT_ID}|g; \
          s|__SIMULATION_FILES_BUCKET_NAME__|$(cat /workspace/simulation_files_bucket_name)|g; \
          s|__PROJECT_ID__|${PROJECT_ID}|g" ./backend/app.yaml

  echo "--- Generated ./backend/app.yaml ---"
  cat ./backend/app.yaml
  echo "------------------------"

  sed -i "s|__ENVIRONMENT__|${_ENVIRONMENT}|g; \
          s|__VPC_ACCESS_CONNECTOR__|$(cat /workspace/vpc_access_connector)|g; \
          s|__CLOUD_FUNCTION_RECEIVE_REQUEST__|$(cat /workspace/receive_request_url)|g; \
          s|__CLOUD_FUNCTION_DELETE__|$(cat /workspace/delete_url)|g; \
          s|__OAUTH_CLIENT_ID__|${_WEB_CLIENT_ID}|g; \
          s|__SIMULATION_FILES_BUCKET_NAME__|$(cat /workspace/simulation_files_bucket_name)|g; \
          s|__PROJECT_ID__|${PROJECT_ID}|g" ./frontend/app.yaml

  echo "--- Generated ./frontend/app.yaml ---"
  cat ./frontend/app.yaml
  echo "------------------------"

  # Define the path to the assets directory for clarity
  ASSETS_DIR="./frontend/assets"

  if [ ! -f "$ASSETS_DIR/config.template.json" ]; then
    echo "Error: Template file not found at $ASSETS_DIR/config.template.json"
    exit 1
  fi

  sed "s|__WEB_CLIENT_ID__|${_WEB_CLIENT_ID}|g; \
       s|__DATABASE_ID__|$(cat /workspace/database_id)|g; \
       s|__BACKEND_URL__|${_APP_ENGINE_BACKEND_URL}|g; \
       s|__SIMULATION_FILES_BUCKET_NAME__|$(cat /workspace/simulation_files_bucket_name)|g" \
   "$ASSETS_DIR/config.template.json" > "$ASSETS_DIR/config.json"

  echo "--- Generated ./frontend/assets/config.json ---"
  cat "$ASSETS_DIR/config.json"
  echo "------------------------"
}

service_from_yaml() {
  sed -n '/^service:[[:space:]]*/{
    s/^service:[[:space:]]*//
    s/[[:space:]]*#.*$//
    s/[[:space:]]*$//
    s/^\(["'\'']\)\(.*\)\1$/\2/
    p
    q
  }' "$1"
}

prune_inactive_versions() {
  # Keep the 2 newest inactive versions per service before deploying so each
  # service retains at most 3 inactive versions once `gcloud app deploy`
  # demotes the currently active version. Listing without `--service` exits 0
  # with empty output when a target service has not been created yet.
  inactive_versions=$(gcloud app versions list \
    --filter="traffic_split=0.0" \
    --sort-by="~version.createTime" \
    --format="csv[no-heading](service,version.id)")

  for service in "$@"; do
    stale_versions=$(printf '%s\n' "$inactive_versions" | awk -F ',' -v svc="$service" '
      $1 == svc && $2 ~ /^[a-z0-9][a-z0-9-]*$/ { if (++n > 2) print $2 }
    ')
    if [ -n "$stale_versions" ]; then
      echo "Pruning inactive versions of App Engine service '$service'..."
      printf '%s\n' "$stale_versions" | xargs gcloud app versions delete --service="$service" --quiet
    fi
  done
}

deploy() {
  echo "Deploying Web Demo to App Engine..."
  cd cloud_simulation/web_demo || exit 1
  backend_service=$(service_from_yaml ./backend/app.yaml)
  frontend_service=$(service_from_yaml ./frontend/app.yaml)

  for service in "$backend_service" "$frontend_service"; do
    case "$service" in
      ""|-*|*-|*[!a-z0-9-]*)
        echo "Error: Invalid or unsubstituted service '$service' in app.yaml." >&2
        exit 1
        ;;
    esac
  done

  if [ "$backend_service" = "$frontend_service" ]; then
    echo "Error: backend and frontend app.yaml resolve to the same service '$backend_service'." >&2
    exit 1
  fi

  prune_inactive_versions "$backend_service" "$frontend_service"
  gcloud app deploy ./backend/app.yaml ./frontend/app.yaml --quiet
}

case "$ACTION" in
  prep_assets) prep_assets ;;
  deploy) deploy ;;
  *) echo "Invalid action: $ACTION. Use 'prep_assets' or 'deploy'." >&2; exit 1 ;;
esac
