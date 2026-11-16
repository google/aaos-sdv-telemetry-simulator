#!/bin/sh
# Copyright 2026 Google LLC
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

set -eu

WEB_DEPLOY="$(cd "$(dirname "$0")" && pwd)/web_deploy.sh"

if [ -n "${TEST_TMPDIR:-}" ]; then
  WORK_ROOT="$TEST_TMPDIR"
else
  WORK_ROOT=$(mktemp -d)
  trap 'rm -rf "$WORK_ROOT"' EXIT
fi

mkdir -p "$WORK_ROOT/bin"
cat > "$WORK_ROOT/bin/gcloud" << 'EOF'
#!/bin/sh
set -eu
printf '%s\n' "$*" >> "$GCLOUD_LOG"
if [ "${1:-}" = "app" ] && [ "${2:-}" = "versions" ] && [ "${3:-}" = "list" ]; then
  if [ -n "${GCLOUD_ERR:-}" ]; then
    printf '%s\n' "$GCLOUD_ERR" >&2
    exit 1
  fi
  if [ -n "${GCLOUD_VERSIONS:-}" ]; then
    printf '%s\n' "$GCLOUD_VERSIONS"
  fi
fi
EOF
chmod +x "$WORK_ROOT/bin/gcloud"

run_deploy() {
  ws="$WORK_ROOT/$1"
  mkdir -p "$ws/cloud_simulation/web_demo/backend" "$ws/cloud_simulation/web_demo/frontend"
  printf '%s\n' "$2" > "$ws/cloud_simulation/web_demo/backend/app.yaml"
  printf '%s\n' "$3" > "$ws/cloud_simulation/web_demo/frontend/app.yaml"
  : > "$ws/gcloud.log"
  (
    cd "$ws"
    PATH="$WORK_ROOT/bin:$PATH" \
    GCLOUD_LOG="$ws/gcloud.log" \
    GCLOUD_VERSIONS="${4:-}" \
    GCLOUD_ERR="${5:-}" \
    sh "$WEB_DEPLOY" deploy
  )
}

assert_equal() {
  if [ "$2" != "$3" ]; then
    printf '%s mismatch!\nExpected:\n%s\nActual:\n%s\n' "$1" "$2" "$3" >&2
    exit 1
  fi
}

# Case 1: Prunes >2 inactive versions on target services, skips services with <=2
# inactive versions, ignores unrelated services in the project, and parses quotes/comments.
versions_csv="prod,p5
backend-staging,b4
staging,s2
backend-staging,b3
prod,p4
backend-staging,b2
staging,s1
backend-staging,b1
prod,p3"

run_deploy "prune" "service: backend-staging" 'service: "staging" # frontend' "$versions_csv"
assert_equal "prune" \
"app versions list --filter=traffic_split=0.0 --sort-by=~version.createTime --format=csv[no-heading](service,version.id)
app versions delete --service=backend-staging --quiet b2 b1
app deploy ./backend/app.yaml ./frontend/app.yaml --quiet" \
"$(cat "$WORK_ROOT/prune/gcloud.log")"

# Case 2: Brand-new project (no existing services/versions) deploys without deleting.
run_deploy "empty_project" "service: 'backend-staging'" "service: staging" ""
assert_equal "empty_project" \
"app versions list --filter=traffic_split=0.0 --sort-by=~version.createTime --format=csv[no-heading](service,version.id)
app deploy ./backend/app.yaml ./frontend/app.yaml --quiet" \
"$(cat "$WORK_ROOT/empty_project/gcloud.log")"

# Parameterized failure cases: must exit non-zero, print expected diagnostic, and never deploy.
while IFS='|' read -r name backend_yaml frontend_yaml gcloud_err expected_err; do
  [ -n "$name" ] || continue
  err_log="$WORK_ROOT/${name}.err"
  if run_deploy "$name" "$backend_yaml" "$frontend_yaml" "" "$gcloud_err" 2>"$err_log"; then
    echo "Case '$name' unexpectedly succeeded" >&2
    exit 1
  fi
  grep -qF "$expected_err" "$err_log" || {
    printf "Case '%s' stderr missing '%s':\n%s\n" "$name" "$expected_err" "$(cat "$err_log")" >&2
    exit 1
  }
  if grep -q '^app deploy' "$WORK_ROOT/$name/gcloud.log"; then
    echo "Case '$name' ran app deploy despite failure" >&2
    exit 1
  fi
done << 'EOF'
perm_denied|service: backend-staging|service: staging|ERROR: PERMISSION_DENIED|PERMISSION_DENIED
unsubstituted|service: backend-__ENVIRONMENT__|service: staging||Invalid or unsubstituted service
internal_space|service: "my service"|service: staging||Invalid or unsubstituted service
mismatched_quote|service: "backend-staging'|service: staging||Invalid or unsubstituted service
missing_service|runtime: python313|service: staging||Invalid or unsubstituted service
leading_hyphen|service: -backend|service: staging||Invalid or unsubstituted service
duplicate_service|service: staging|service: staging||same service
EOF

# Invalid CLI action fails closed.
if sh "$WEB_DEPLOY" unknown 2>"$WORK_ROOT/invalid_action.err"; then
  echo "Invalid action unexpectedly succeeded" >&2
  exit 1
fi
grep -qF "Invalid action: unknown" "$WORK_ROOT/invalid_action.err"
