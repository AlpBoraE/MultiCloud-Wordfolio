#!/usr/bin/env bash
set -euo pipefail

account=$(jq -er .storage_account <<< "$TF_VAR_cloud")
group=$(jq -er '.project + "-app"' <<< "$TF_VAR_cloud")
website=$(jq -er .website_url <<< "$TF_VAR_cloud")
api=$(terraform -chdir=infra/app output -raw api_url)
table=$(terraform -chdir=infra/app output -raw table_name)
secret=$(terraform -chdir=infra/app output -raw table_secret_arn)

# Limit discovery to the app resource group. Pass the signing key only to the
# command that generates the seven-day, single-table credential.
key=$(az storage account keys list --account-name "$account" --resource-group "$group" \
  --query '[0].value' --output tsv)
test -n "$key"
echo "::add-mask::$key"
sas=$(AZURE_STORAGE_KEY="$key" az storage table generate-sas --account-name "$account" --name "$table" \
  --permissions rau --https-only --expiry "$(date -u -d '+7 days' +%Y-%m-%dT%H:%MZ)" \
  --only-show-errors --output tsv)
unset key
test -n "$sas"
echo "::add-mask::$sas"
aws secretsmanager put-secret-value --secret-id "$secret" --secret-string "$sas" >/dev/null
unset sas

jq --arg url "$api" --arg ga "$GA_MEASUREMENT_ID" '{
  tenantId: .tenant_id, clientId: .spa_client_id,
  apiScope: ("api://" + .api_client_id + "/Documents.Access"),
  apiUrl: $url, gaMeasurementId: $ga
}' <<< "$TF_VAR_cloud" > frontend/dist/config.json

az storage blob upload-batch --auth-mode login --account-name "$account" \
  --source frontend/dist --destination '$web' --overwrite true --no-progress \
  --content-cache-control no-cache --output none

curl -fsS --retry 4 --retry-all-errors "${website}config.json" | jq -e --arg api "$api" '.apiUrl == $api' >/dev/null
status=$(curl -sS -o /dev/null -w '%{http_code}' "$api/documents")
test "$status" = 401 || { echo "Expected unauthenticated API request to return 401, got $status"; exit 1; }
echo "Deployed $website"
