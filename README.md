# Wordfolio

Wordfolio counts the words in a text file and saves the result in a private upload history.

**[Watch the demo video](https://youtu.be/rJrO8e-tzSU)** · [Open the live application](https://wordfolio1495docs.z1.web.core.windows.net/)

The [multi-cloud deployment](#deployment) succeeded on 13 December 2026. After AWS suspended the project, we temporarily connected the [live demo](#current-azure-only-demo) directly to Azure Functions.

| Version | How a document request reaches the backend |
| --- | --- |
| Original multi-cloud release | Browser → AWS API Gateway `/documents` → Azure Functions `/api/documents` |
| Current Azure-only live demo | Browser → Azure Functions `/api/documents` directly |

## Using Wordfolio

1. Sign in with a Microsoft account in the project's Microsoft Entra ID tenant.
2. Choose a nonempty UTF-8 `.txt` file up to 1 MiB and select **Upload**.
3. Wait a few seconds, then select **Refresh**. Only your own results appear. Each run of non-whitespace characters counts as one word.

## Verified demo

During the original multi-cloud deployment on 13 December 2026, Wordfolio displayed **8 words** for `demo.txt` in the signed-in user's upload history. Google Analytics 4 (GA4) Realtime recorded **one `document_uploaded` event**. The event confirms that the API accepted the upload. The history entry confirms that the queue worker finished counting and saved the result.

![Wordfolio upload history showing 8 words for demo.txt](docs/screenshots/Application_Success.png)

<details>
<summary>GA4 Realtime event counts</summary>

![GA4 Realtime showing one document_uploaded event](docs/screenshots/GA4_Success.png)

</details>

## Original multi-cloud architecture

The diagram shows the AWS and Azure services used before the suspension.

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

In this release, the AWS HTTP API in `eu-north-1` served as the public entry point and checked Entra tokens before forwarding requests to Azure. Azure hosted the static website and kept processing close to the private storage and the `Documents` table. A single Linux Flex Consumption plan (FC1, Node.js 22, 512 MB, no always-ready instances) hosts both functions. A separate Standard LRS account isolates runtime data and deployment packages from the website.

- `GET /documents` and `POST /documents?filename=notes.txt` proxy to `https://<function-host>/api/documents`. Gateway preserves the authorization header, query and raw request body. CORS allows the existing website.
- API Gateway and the HTTP function independently verify access tokens. The function uses the tenant's public keys to check RS256, issuer, audience, lifetime and the exact delegated scope `Documents.Access`. Calling Azure directly still requires a valid access token. The verified object ID determines the blob prefix and table partition.
- POST stores the file in private Blob Storage, then enqueues a signed reference on `word-counts`. Only after both writes succeed does the API return 202 and the existing frontend emit `document_uploaded`. A queue failure returns 502 and can leave an unprocessed private blob.
- The worker verifies the message, counts words and upserts the original partition and row keys with `FileName`, `WordCount` and `UploadedAt`. Repeated deliveries do not duplicate rows. GET returns the user's history newest first.

### Credentials and permissions

The Functions user-assigned managed identity has blob ownership for host storage and deployment, queue access on the isolated account, table access scoped to `Documents`, and Key Vault secret access. A Key Vault reference supplies a 256-bit HMAC key to authenticate queue jobs. Terraform generates it ephemerally and writes it with a write-only argument. No application setting contains a plaintext secret. Do not rotate the key with jobs pending.

Bootstrap configures OIDC trust for separate PR and main identities. The PR identity has read access to the Functions resource group. The main branch deployment identity can manage websites and plans in that group and attach the runtime identity. The runtime identity has no CI role. On the original application group, the existing website and table deployment assignments are preserved. AWS deployment writes are scoped to the existing API's routes and integrations and the app state. Both jobs can use the S3 state lock. CI does not need access to bootstrap state or the Key Vault secret value.

## Deployment

### Successful multi-cloud release on 13 December 2026

During the first deployment attempt, AWS account verification was pending. Lambda operations returned HTTP 403, including in the AWS Console. API Gateway and S3 remained available at that stage. We moved the HTTP handler and queue worker to **Azure Functions Flex Consumption** and kept AWS API Gateway as the public API. The release preserved the browser's API contract, Entra sign-in and the existing `Documents` table. It made no Lambda API calls.

| Stage | Verified result |
| --- | --- |
| [PR #2](https://github.com/AlpBoraE/MultiCloud-Wordfolio/pull/2) | [Application checks and the Terraform plan](https://github.com/AlpBoraE/MultiCloud-Wordfolio/actions/runs/49151437936) passed. `fallback/azure-functions` merged into `main` as `1fa2ef6`. |
| [Deployment run 49151659732](https://github.com/AlpBoraE/MultiCloud-Wordfolio/actions/runs/49151659732) | Terraform imported 1 resource, added 5, changed 1 and destroyed 0. Both functions and the static website deployed successfully. |

<details>
<summary>Pull request and deployment screenshots</summary>

![PR 2 merged into main after both checks passed](docs/screenshots/PR_Success.png)

![GitHub Actions deployment succeeded for merge commit 1fa2ef6](docs/screenshots/Deployment_Success.png)

</details>

## Current Azure-only demo

After the AWS project suspension, we configured the website to call the same HTTP function directly. Entra sign-in, private blobs, the queue worker, Key Vault, the `Documents` table and the GA4 event stayed in place. The Azure function still validates the bearer token and uses the verified `oid` to isolate each user's data.

### Manual changes for the demo

| Change | Scope and reason |
| --- | --- |
| Function App CORS | Allowed the website origin `https://wordfolio1495docs.z1.web.core.windows.net` on the Function App so the browser can send authenticated GET and POST requests directly to Azure. |
| Azure RBAC | Assigned **Storage Blob Data Contributor** to the publishing user at the `wordfolio1495docs` storage account's `$web` container. This allowed the user to publish the frontend with Entra credentials. The assignment covers only the website container and is separate from the Functions managed identity. |
| Frontend configuration | Set `apiUrl` in the published [config.json](https://wordfolio1495docs.z1.web.core.windows.net/config.json) to `https://wordfolio1495-functions.azurewebsites.net/api`. The normal release script gets this value from the AWS gateway output. |

[The frontend](frontend/documents.js) previously resolved `/documents` from the host root, dropping the `/api` prefix. It now ensures the base ends in `/` and appends the relative path `documents`. History requests reach `GET /api/documents` and uploads reach `POST /api/documents?filename=demo.txt`. A gateway base without a path still resolves to `/documents`.

During verification, CORS preflights for GET and POST returned HTTP 204 with the website origin. The upload preflight allowed the `Authorization` and `Content-Type` headers. An anonymous GET to `/api/documents` returned HTTP 401.

We made these temporary changes outside Terraform and GitHub Actions. The original pipeline still depends on AWS for OIDC, S3 state and API Gateway. A successful publish from `main` would overwrite the direct Azure URL with the gateway URL.

## Updating the original multi-cloud deployment

This workflow requires restored access to the original AWS account, the Azure subscription, the Entra tenant and the existing remote Terraform state. The [bootstrap configuration](infra/bootstrap) looks up the existing `<project>-documents` HTTP API in the configured AWS region. A new account with empty state cannot run this deployment unchanged.

1. Create a branch from the latest `main` and run the [local checks](#local-checks). Check the diff for credentials and local Terraform files, then push the branch and open a pull request in this repository.
2. [GitHub Actions](.github/workflows/deploy.yml) tests and builds the backend and frontend, checks the publish script and runs Terraform formatting, validation and mocked tests. Same-repository PRs also use OIDC to plan [the application infrastructure](infra/app). Fork PRs run only the checks.
3. Review the plan before merging. Every push to `main`, including a documentation update, triggers the deployment workflow. After the checks pass and AWS access succeeds, it creates and applies a fresh application plan. CI rejects plans that delete or replace resources.
4. The [publish script](scripts/publish.sh) deploys a Linux Node.js 22 package with OneDeploy. Anonymous GET requests to both the direct function and API Gateway must return HTTP 401 before the script uploads the frontend to `$web`. It then checks that the live `config.json` points to the deployed API.
5. Confirm the workflow succeeded, then sign in and repeat the [upload check](#verified-demo). Check the event in GA4 Realtime.

### Manual prerequisites

Account enrollment, budget alerts and tenant approvals require account-owner access. The GitHub repository and its Actions variables establish the deployment configuration. `CLOUD_CONFIG` holds the public Terraform bootstrap output. `GA_MEASUREMENT_ID` comes from the web stream managed separately in Google Analytics. Keep credentials and state files out of Git.

<details>
<summary>PowerShell instructions for bootstrap maintenance</summary>

Routine application updates use the existing bootstrap. For changes to the bootstrap configuration, an authorized operator needs AWS CLI, Azure CLI, GitHub CLI and Terraform 1.17.3, with permissions to read existing resources, manage IAM policies and Entra registrations, register Azure providers, provision resources and assign roles.

Run PowerShell from the repository root in the configured checkout. Keep the original project inputs in `infra/bootstrap/project.auto.tfvars` and the S3 backend in `infra/bootstrap/backend.tf`. Both files are ignored. [backend.s3](infra/bootstrap/backend.s3) is the backend template. Use the existing bucket and region. Verify the CLI accounts before planning.

```powershell
aws sts get-caller-identity
az account show --query "{subscription:id, tenant:tenantId, name:name}"
gh auth status
```

```powershell
$subscription = az account show --query id -o tsv
if ($LASTEXITCODE -ne 0 -or -not $subscription) { throw "Check the Azure subscription." }
$env:ARM_SUBSCRIPTION_ID = $subscription
terraform "-chdir=infra/bootstrap" init "-lockfile=readonly"
if ($LASTEXITCODE -ne 0) { throw "Bootstrap initialization failed." }
terraform "-chdir=infra/bootstrap" plan "-out=bootstrap.tfplan"
```

Review the saved plan. Stop if it proposes a new state bucket, deletion or replacement. For an approved change, run `terraform "-chdir=infra/bootstrap" apply "bootstrap.tfplan"`. If Key Vault returns 403 immediately after role assignment, allow time for RBAC propagation and review a fresh plan before retrying. To check regional availability, use `az functionapp list-flexconsumption-locations --runtime node -o table`. The deployed Functions region is Sweden Central (`functions_location`).

Only after a successful bootstrap update, refresh `CLOUD_CONFIG` if its value changed. Check that GitHub CLI targets this repository.

```powershell
$config = terraform "-chdir=infra/bootstrap" output -json cloud_config
if ($LASTEXITCODE -ne 0 -or -not $config) { throw "Could not read cloud_config." }
$config | gh variable set CLOUD_CONFIG
```

</details>

### Existing state and recovery

- The private, versioned S3 bucket keeps `bootstrap/terraform.tfstate` and `app/terraform.tfstate` under separate keys with locking. Keep the original project name and backend.
- [The table migration](infra/app/main.tf) uses `removed` with `destroy = false` and `import` to move the existing `Documents` table from `azurerm_storage_table.documents` to `azapi_resource.documents` without deleting its data. AzAPI reads through Azure Resource Manager, so the PR identity needs no `listKeys` permission. The table has `prevent_destroy` enabled.
- [legacy.tf](infra/app/legacy.tf) retains the inactive S3 upload bucket, Secrets Manager container, IAM roles and log groups at their original addresses. The archive provider remains locked to decode earlier archive state.
- Before refreshing resources, CI checks for the gateway, authorizer and exactly one of the two table addresses. It stops on Lambda resources or the old S3 upload notification. If this check fails, verify the AWS account, region, bucket and state key. Ask the deployment owner to compare `terraform "-chdir=infra/app" state list` in the initialized app checkout against the last known good S3 version. Do not remove state entries, bypass refresh or recreate the backend.

## Local checks

Use a clean checkout with Node.js 22 and Terraform 1.17.3. Leave out local backend files, state, plans, provider caches, variable files and credentials. Dependency and provider downloads need network access. The tests use mocks and require no cloud sign-in. Run from the repository root in PowerShell.

```powershell
foreach ($folder in "backend", "frontend") {
  npm.cmd --prefix $folder ci
  if ($LASTEXITCODE -ne 0) { throw "Install failed in $folder" }
  npm.cmd --prefix $folder test
  if ($LASTEXITCODE -ne 0) { throw "Tests failed in $folder" }
  npm.cmd --prefix $folder run build
  if ($LASTEXITCODE -ne 0) { throw "Build failed in $folder" }
}
terraform fmt -check -recursive infra
if ($LASTEXITCODE -ne 0) { throw "Terraform formatting check failed." }
foreach ($root in "infra/bootstrap", "infra/app") {
  terraform "-chdir=$root" init "-backend=false" "-lockfile=readonly"
  if ($LASTEXITCODE -ne 0) { throw "Initialization failed in $root" }
  terraform "-chdir=$root" validate
  if ($LASTEXITCODE -ne 0) { throw "Validation failed in $root" }
  terraform "-chdir=$root" test
  if ($LASTEXITCODE -ne 0) { throw "Tests failed in $root" }
}
```

The [frontend regression test](frontend/documents.test.js) covers history and uploads with both `/api` and `/api/` base paths. Run just the frontend tests with `npm.cmd --prefix frontend test`.

Node's backend build checks module loading. The Functions package warns about test mode outside the Azure host. Tests exercise signed JWTs, user isolation, upload validation, queue integrity, repeat processing, trigger registration and Terraform wiring.

## Budgets and billing

At deployment, AWS and Azure each had a **$5 monthly budget** named `Wordfolio-Budget`. The budgets track spending and provide alerts. Charges can exceed the alert thresholds.

| Provider | Monthly budget | Cost dashboard at capture |
| --- | --- | --- |
| AWS | USD 5 | Cost Explorer displayed USD 0.00. |
| Azure | USD 5 | Cost Analysis had no reported cost for December 2026. |

**Billing data may be delayed.** The screenshots show what each dashboard reported at capture time. The final charges and any free-tier or student credit coverage remain unconfirmed.

| AWS | Azure |
| --- | --- |
| ![AWS Budgets showing the USD 5 Wordfolio budget](docs/screenshots/AWS_Budget.png) | ![Azure Budgets showing the monthly USD 5 Wordfolio budget](docs/screenshots/Azure_Budget.png) |
| ![AWS Cost Explorer showing USD 0.00 at capture](docs/screenshots/AWS_Cost.png) | ![Azure Cost Analysis showing no reported cost for December 2026](docs/screenshots/Azure_Cost.png) |

The original **cost estimate** of USD 0–5 for a short, low-traffic demo assumed eligible credits. Verify eligibility and posted usage for Functions, storage and transactions, Key Vault, API Gateway, the retained AWS secret, logs, cross-cloud traffic and GitHub Actions. The course requires using only free offers or student credits and keeping the project below USD 30.

Cleanup through Terraform requires access to the S3 backend. When access is restored, review the destruction plan with the environment owner before cleaning up approved resources. Account for the protected `Documents` table and the remote state bucket.

## Member contributions

| Member | Contribution |
| --- | --- |
| **TODO — Full name** | **TODO — Describe this member's work. Add one row per team member.** |
