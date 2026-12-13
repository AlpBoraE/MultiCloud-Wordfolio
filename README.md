# Wordfolio

Sign in with Microsoft, upload a nonempty UTF-8 `.txt` file up to 1 MiB and select **Refresh** after a few seconds. Each user sees only their own word counts. A word is a run of non-whitespace characters.

## Architecture

```mermaid
flowchart LR
  subgraph Azure["Azure · Sweden Central"]
    Web[Static website]
    Entra[Microsoft Entra ID]
    HTTP[HTTP function]
    Blob[(Private uploads)]
    Q[Storage Queue]
    Worker[Queue function]
    DB[(Documents table)]
    KV[Key Vault]
    HTTP -->|Upload| Blob
    HTTP -->|Signed job| Q --> Worker
    Worker -->|Read file| Blob
    Worker -->|Upsert count| DB
    HTTP -->|List own history| DB
    KV -->|Sign| HTTP
    KV -->|Verify| Worker
  end
  subgraph AWS["AWS · Stockholm"]
    API[HTTP API + JWT authorizer]
    State[(Private S3 Terraform state)]
  end
  Web --> Browser
  Browser <-->|MSAL| Entra
  Browser -->|Bearer token| API
  API -->|HTTPS HTTP_PROXY| HTTP
  Browser -->|document_uploaded| GA4[Google Analytics 4]
  CI[GitHub Actions · OIDC] --> State
```

The existing AWS HTTP API in `eu-north-1` remains the public entry point. The Azure static website, Entra registrations and `Documents` table stay where they are. A single Linux Flex Consumption plan (FC1, Node.js 22, 512 MB, no always-ready instances) hosts both functions. A separate Standard LRS account isolates runtime data and deployment packages from the website.

- `GET /documents` and `POST /documents?filename=notes.txt` proxy to `https://<function-host>/api/documents`. Gateway preserves the authorization header, query and raw request body. CORS allows the existing website.
- API Gateway and the HTTP function independently verify access tokens. The function uses the tenant's public keys to check RS256, issuer, audience, lifetime and the exact delegated scope `Documents.Access`. Calling Azure directly still requires a valid access token. The verified object ID determines the blob prefix and table partition.
- POST stores the file in private Blob Storage, then enqueues a signed reference on `word-counts`. Only after both writes succeed does the API return 202 and the existing frontend emit `document_uploaded`. A queue failure returns 502 and can leave an unprocessed private blob.
- The worker verifies the message, counts words and upserts the original partition and row keys with `FileName`, `WordCount` and `UploadedAt`. Repeated deliveries do not duplicate rows. GET returns the user's history newest first.

### Credentials and permissions

The Functions user-assigned managed identity has blob ownership for host storage and deployment, queue access on the isolated account, table access scoped to `Documents`, and Key Vault secret access. A Key Vault reference supplies a 256-bit HMAC key to authenticate queue jobs. Terraform generates it ephemerally and writes it with a write-only argument. No application setting contains a plaintext secret. Do not rotate the key with jobs pending.

Bootstrap configures OIDC trust for separate PR and main identities. PRs have read access to the new resource group. Main can manage websites and plans in that group and attach the runtime identity. The identity has no CI role. On the original application group, the existing website and table deployment assignments are preserved. AWS deployment writes are scoped to the existing API's routes and integrations and the app state. Both jobs can use the S3 state lock. CI does not need access to bootstrap state or the Key Vault secret value.

## Deploy over the existing partial release

This is an **in-place migration**. Use the configured checkout with its existing ignored `infra/bootstrap/backend.tf` and `project.auto.tfvars`. The state keys remain `bootstrap/terraform.tfstate` and `app/terraform.tfstate` in the same versioned S3 bucket. Do not migrate or recreate the backend, change the original project name or run the original initial-release workflow.

**Prerequisites.** Keep budget alerts enabled in both accounts and verify remaining credits. Use the original AWS profile, Azure subscription and tenant, GitHub CLI, and Terraform 1.17.3. The bootstrap operator needs existing resource read rights, IAM policy updates, Azure provider registration, resource creation and role assignment permissions. Keep `GA_MEASUREMENT_ID` unchanged.

### 1. Update the existing bootstrap

Run from the repository root in PowerShell. Verify the account and subscription before continuing. If necessary, refresh the local CLI sessions. To check Flex regions, use `az functionapp list-flexconsumption-locations --runtime node -o table`. If subscription policy or quota excludes Sweden Central, set only `functions_location` in the ignored variables file to an allowed Flex region.

```powershell
aws sts get-caller-identity
az account show --query "{subscription:id, tenant:tenantId, name:name}"
$env:ARM_SUBSCRIPTION_ID = az account show --query id -o tsv
terraform -chdir=infra/bootstrap init -lockfile=readonly
terraform -chdir=infra/bootstrap plan -out=fallback.tfplan
```

Review the plan. Expect additions for the Functions group, identity, private storage, queue, vault and RBAC, plus changes to the GitHub role policies and public configuration. Stop on unexpected deletes, replacements or a new state bucket. Apply only the reviewed plan.

```powershell
terraform -chdir=infra/bootstrap apply fallback.tfplan
```

If Key Vault temporarily returns RBAC 403 after role creation, wait for propagation, then generate and review a **fresh** plan before retrying. After a successful apply, update the public Actions variable from the named output only.

```powershell
terraform -chdir=infra/bootstrap output -json cloud_config | gh variable set CLOUD_CONFIG
```

### 2. Open a PR and deploy

The configured release branch was already merged. Create a new branch from the same upstream tree. Check the staged list for unrelated files and credentials.

```powershell
git switch --no-track -c fallback/azure-functions origin/main
git add -A -- .github/workflows/deploy.yml README.md backend infra/app infra/bootstrap scripts/publish.sh
git diff --cached --stat
git commit -m "Run Wordfolio on Azure Functions Flex behind AWS HTTP API"
git push -u origin fallback/azure-functions
gh pr create --base main --fill
```

[GitHub Actions](.github/workflows/deploy.yml) runs application tests, build checks and mocked Terraform tests. Same-repository PRs also plan against the existing app state. Review the plan for FC1, the Function App, the proxy integration and two routes. Merge to `main` when checks pass. The workflow applies a new plan and [publishes](scripts/publish.sh) the Linux Node package through OneDeploy. Anonymous GET requests to the direct function and gateway must both return 401 before it uploads the unchanged frontend.

### Existing state and recovery

- The failed release reached function creation after provisioning the original infrastructure. The inactive S3 bucket, Secrets Manager container, IAM roles and log groups remain managed at their existing addresses in [legacy.tf](infra/app/legacy.tf). Nothing uploads to them or calls Lambda. The old archive provider stays locked to decode any previous archive data source.
- Before refresh, CI reads only the app state address list and stops if it finds any Lambda objects, an old S3 notification, or a missing gateway, authorizer or table. It also refuses plans containing deletions or replacements. No automated state edits are performed.
- Only if that guard reports **unexpected legacy trigger entries**, verify the backend and versioned backup. Initialize the same app state with the commands below. If the recorded operations failed before any remote object was created, the operator can detach just the stale addresses shown by the dry run. Never remove a real notification, gateway, IAM role, bucket, table or unrelated resource. Investigate uncertain ownership separately.

```powershell
$cfg = terraform -chdir=infra/bootstrap output -json cloud_config | ConvertFrom-Json
terraform -chdir=infra/app init "-backend-config=bucket=$($cfg.state_bucket)" "-backend-config=region=$($cfg.aws_region)"
terraform -chdir=infra/app state list
terraform -chdir=infra/app state rm -dry-run aws_lambda_function.function aws_lambda_permission.gateway aws_lambda_permission.uploads
```

If needed, repeat the last command without `-dry-run` **only for confirmed stale resources present in the list**. The normal migration needs no state removal. Do not use `-refresh=false` to hide a failed refresh.

## Local checks

Use a clean copy containing tracked sources and the new files. Leave out local backend files, state, plans, provider caches, variables and credentials. After the initial dependency and provider download these checks use no live services.

```powershell
foreach ($folder in "backend", "frontend") {
  npm.cmd --prefix $folder ci
  npm.cmd --prefix $folder test
  npm.cmd --prefix $folder run build
}
terraform fmt -check -recursive infra
foreach ($root in "infra/bootstrap", "infra/app") {
  terraform "-chdir=$root" init -backend=false -lockfile=readonly
  terraform "-chdir=$root" validate
  terraform "-chdir=$root" test
}
```

Node's backend build checks module loading. The Functions package warns about test mode outside the Azure host. Tests exercise signed JWTs, user isolation, upload validation, queue integrity, repeat processing, trigger registration and Terraform wiring.

## Submission

Account enrollment, budget alerts, tenant approvals, the GitHub repository and its variables are manual prerequisites because they establish billing and deployment access. The GA4 web stream is managed separately in Analytics. Terraform defines the cloud infrastructure and CI supplies the compiled website and production package.

**Estimated cost** is USD 0–5 for a short, low-traffic demo with credits. Verify coverage for Flex, Azure Storage operations, Key Vault, API Gateway, the retained AWS secret, logs, cross-cloud traffic and Actions. Use only free offers or student credits, keep the project under USD 30 and review both billing dashboards. Do not tear down the shared partial environment during migration. After recording, follow the course cleanup requirement only for resources approved for removal and review the destruction plan first.

Share the repository with the instructor. Record at most 10 minutes. Show the architecture, Entra login, an upload of `One two three`, the queue worker, a refreshed count of **3**, persistence after reload, and `document_uploaded` in GA4 Realtime. Show the Terraform PR plan, main deployment and Key Vault secret name with the value hidden. Finish with actual costs and one improvement.

| Evidence | Status |
| --- | --- |
| Billing screenshots | Add redacted AWS and Azure costs for the demo period. |
| Demo video | Add an accessible unlisted YouTube, OneDrive or Google Drive link. |
| Member contributions | Add each member's name and actual contribution. |
