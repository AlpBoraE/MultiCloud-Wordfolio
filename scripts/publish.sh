#!/usr/bin/env bash
set -euo pipefail

account=$(jq -er .storage_account <<< "$TF_VAR_cloud")
website=$(jq -er .website_url <<< "$TF_VAR_cloud")
api=$(terraform -chdir=infra/app output -raw api_url)
app=$(terraform -chdir=infra/app output -raw function_app_name)
group=$(terraform -chdir=infra/app output -raw function_resource_group)
function_url=$(terraform -chdir=infra/app output -raw function_url)

# Flex Consumption uses OneDeploy. Keep host.json at the archive root and
# include the production dependencies installed on the Linux runner.
package_dir=$(mktemp -d "${RUNNER_TEMP:-/tmp}/wordfolio.XXXXXX")
package="$package_dir/function.zip"
(
  cd backend
  zip -q -r -MM "$package" host.json package*.json *.mjs node_modules
)
az functionapp deployment source config-zip --resource-group "$group" --name "$app" \
  --src "$package" --build-remote false --timeout 600 --output none

# Check both routes before publishing the UI. A cold host can briefly return
# 404 or 503, but it must never serve documents to an anonymous request.
deadline=$((SECONDS + 120))
for url in "$function_url" "${api%/}/documents"; do
  status="no response"
  while (( SECONDS < deadline )); do
    remaining=$((deadline - SECONDS))
    status=$(curl -sS --max-time "$((remaining < 10 ? remaining : 10))" \
      -o /dev/null -w '%{http_code}' "$url") || status="network error"
    case "$status" in
      401|2??|3??) break ;;
    esac
    remaining=$((deadline - SECONDS))
    if (( remaining > 0 )); then sleep "$((remaining < 5 ? remaining : 5))"; fi
  done
  if [[ "$status" != 401 ]]; then
    echo "Expected anonymous GET $url to return 401, got $status" >&2
    exit 1
  fi
done

jq --arg url "$api" --arg ga "$GA_MEASUREMENT_ID" '{
  tenantId: .tenant_id, clientId: .spa_client_id,
  apiScope: ("api://" + .api_client_id + "/Documents.Access"),
  apiUrl: $url, gaMeasurementId: $ga
}' <<< "$TF_VAR_cloud" > frontend/dist/config.json

az storage blob upload-batch --auth-mode login --account-name "$account" \
  --source frontend/dist --destination '$web' --overwrite true --no-progress \
  --content-cache-control no-cache --output none

curl -fsS --retry 4 --retry-all-errors "${website}config.json" | jq -e --arg api "$api" '.apiUrl == $api' >/dev/null
echo "Deployed $website"
