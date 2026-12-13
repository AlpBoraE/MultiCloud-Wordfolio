# Wordfolio

Sign in with Microsoft, upload a nonempty UTF-8 `.txt` file up to 1 MiB, then select **Refresh** after a few seconds to see its word count. Each user sees their own history. A word is a run of non-whitespace characters.

## Architecture

```mermaid
flowchart LR
  subgraph Azure
    Web[Blob static website]
    Auth[Microsoft Entra ID]
    Table[(Table Storage · Documents)]
  end
  subgraph AWS
    Gateway[HTTP API · JWT authorizer]
    API[API Lambda]
    Bucket[(Private S3 uploads)]
    Worker[Word count Lambda]
    Vault[Secrets Manager]
    State[(Private S3 state)]
    Gateway --> API
    API -->|PutObject| Bucket
    Bucket -->|ObjectCreated| Worker
    API -->|Read credential| Vault
    Worker -->|Read credential| Vault
  end
  Web --> Browser
  Browser <-->|MSAL sign-in| Auth
  Browser -->|Access token| Gateway
  Browser -->|document_uploaded| GA4[Google Analytics 4]
  API -->|Read user history| Table
  Worker -->|Upsert count| Table
  CI[GitHub Actions · OIDC] -->|Terraform| State
```

- Azure hosts the static HTML, CSS and JavaScript without an application server. The same storage account provides a small NoSQL table. Entra registers the browser and API separately in one tenant.
- AWS API Gateway verifies the Entra v2 access token's signature, tenant issuer, audience, lifetime and `Documents.Access` scope. Both routes require authorization. The backend uses the verified `oid` as the owner.
- `POST /documents?filename=notes.txt` sends raw text bytes. The API Lambda saves the file under `owner/documentId` in private S3 and returns HTTP 202. An S3 event invokes the second Lambda, which counts words and writes the result to Azure. Repeated notifications replace the same row.
- `GET /documents` reads only the caller's Azure partition. This direct AWS-to-Azure traffic is the cross-cloud integration. Only the website assets are public. The frontend sends GA4 a custom event when the API accepts the upload.
- Both Node.js 22 Lambdas use the runtime AWS SDK and fetch the table credential from Secrets Manager. Deployment issues a seven-day HTTPS-only Azure table SAS with read, add and update permissions. Rerun the latest successful `main` deployment to renew it before expiry if still needed.

## Check locally without cloud accounts

Use Node.js 22, npm and Terraform 1.17.3. Run from the repository root in PowerShell. The first install downloads dependencies and providers. The tests mock cloud services and never create real resources.

```powershell
npm.cmd --prefix frontend ci
npm.cmd --prefix frontend test
npm.cmd --prefix frontend run build
npm.cmd --prefix backend test
terraform fmt -check -recursive infra
foreach ($root in "infra/bootstrap", "infra/app") {
  terraform "-chdir=$root" init -backend=false -lockfile=readonly
  terraform "-chdir=$root" validate
  terraform "-chdir=$root" test
}
```

The build produces `frontend/dist`. The deployment job supplies its public `config.json`. Opening the HTML file by itself cannot complete an Entra login.

## Before deploying

1. Use only free offers, free tiers or student credits. **Create a budget alert on every account first**, for example USD 5 each in AWS Budgets and Azure Cost Management. Verify coverage and notification addresses. Alerts do not cap charges. Keep total spending under USD 30.
2. Use a dedicated AWS account and Azure subscription where possible. The initial operator needs AWS IAM/OIDC and S3 administration, Azure resource group, storage, identity, provider registration and role assignment rights, and Entra application and service principal creation rights. Tenant restrictions may require an administrator. The deployment role manages HTTP APIs in the chosen AWS region.
3. Prepare a GitHub repository with a `main` branch and Actions enabled. Make it public or give the instructor access. Use branches inside the repository for the graded PR. Use a GA4 web stream with a `G-...` measurement ID.
4. Install Azure CLI and AWS CLI v2. Sign in with a temporary AWS session and Azure CLI. Use an unsynced working copy for real deployments because Terraform may write credentials into local state or backups. Never put keys, tokens, state or saved plans into Git.

## One-time setup

Use PowerShell with the intended AWS profile and Azure subscription selected. Verify both identities before applying anything.

```powershell
aws sts get-caller-identity
az login
az account show --query "{subscription:id, tenant:tenantId, name:name}"
$env:ARM_SUBSCRIPTION_ID = az account show --query id -o tsv
```

Create the ignored file `infra/bootstrap/project.auto.tfvars`. Replace both example values. Use a unique 3–16 character lowercase alphanumeric prefix. The storage account name will be that prefix followed by `docs`.

```hcl
project           = "wordfolio42"
github_repository = "OWNER@123456/REPO@789012"
```

Match the exact repository segment of [GitHub's OIDC subject](https://docs.github.com/en/actions/reference/security/oidc#immutable-subject-claims). For immutable subjects, obtain the two numeric IDs with `gh api repos/OWNER/REPO --jq '[.owner.id, .id]'` or the GitHub repository API. Legacy subjects use `OWNER/REPO`. If GitHub OIDC already exists in AWS, set `existing_oidc_provider_arn` to its ARN instead of creating a duplicate. Defaults are AWS `eu-central-1` and Azure `westeurope`.

Create only the protected state bucket first. This initial targeted apply solves the dependency on a bucket that does not exist yet. Review each plan. Copy the backend template once, then confirm migration when prompted.

```powershell
terraform -chdir=infra/bootstrap init
terraform -chdir=infra/bootstrap apply `
  "-target=aws_s3_bucket_policy.tls" `
  "-target=aws_s3_bucket_versioning.state" `
  "-target=aws_s3_bucket_server_side_encryption_configuration.state"
$bucket = terraform -chdir=infra/bootstrap output -raw state_bucket
Copy-Item infra/bootstrap/backend.s3 infra/bootstrap/backend.tf
terraform -chdir=infra/bootstrap init -migrate-state "-backend-config=bucket=$bucket" "-backend-config=region=eu-central-1"
terraform -chdir=infra/bootstrap apply
terraform -chdir=infra/bootstrap output -json cloud_config
```

Use the actual AWS region if overriding the default. On another checkout, restore `backend.tf` from the template and initialize with the same bucket and region before any bootstrap operation. The bootstrap state holds sensitive provider values. Only the operator needs access. The application state uses a separate key in the encrypted, private, versioned bucket. Both use native S3 locking.

The full bootstrap reserves the website hostname, registers the SPA root and `/redirect.html`, creates the Entra API scope and configures separate GitHub OIDC identities for PR plans and main deployments. Changes to these foundations require rerunning the operator's bootstrap apply. CI has no Entra application administration privileges.

## Deployment

Set two **repository variables** under Settings → Secrets and variables → Actions → Variables.

| Name | Value |
| --- | --- |
| `CLOUD_CONFIG` | Entire JSON from the named `cloud_config` output above, containing public identifiers only |
| `GA_MEASUREMENT_ID` | GA4 measurement ID for the website URL in that JSON |

Push the project to a branch, open a PR into `main` and review the checks and application plan. Merge to deploy. [GitHub Actions](.github/workflows/deploy.yml) runs tests and a build, uses OIDC for both providers, applies a fresh plan on `main`, updates the vault and publishes the website. Fork PRs run offline checks only. Protect `main` to require a PR because any push to it runs deployment.

The [publish script](scripts/publish.sh) checks the published API address and verifies that an anonymous request receives HTTP 401. Open the website URL printed by the job. Allow time for new IAM and Entra assignments to propagate.

### Manual setup and reasons

Account enrollment, credits, budget alerts and tenant approvals are account-level prerequisites. The repository, its access settings and variables establish trust before the pipeline runs. The GA4 property and stream are managed in Google Analytics. Terraform provisions AWS and Azure infrastructure. CI uploads built site files and supplies the runtime secret separately to keep its value out of application state. No cloud access keys are needed in GitHub.

## Demo and submission

Use harmless sample text. Record **at most 10 minutes** and show the following in order.

1. Explain the diagram and provider choices.
2. Sign in, upload a file containing `One two three`, show the S3 event and Lambda invocation, then refresh and verify the count is **3**. Reload to show persistent history. Show `document_uploaded` in GA4 Realtime and sign out.
3. Show Terraform, the PR plan, deployment after merge, and the secret's existence with its value hidden.
4. Show actual costs and one improvement. Include a link that the instructor can open.

**Estimate** — USD 0–5 for a short student demo with fewer than 100 small uploads, light requests, credits and prompt teardown. This is a planning allowance. Secrets Manager, storage, logs, API calls, data transfer between clouds and Actions beyond included minutes may incur charges. Verify account-specific coverage before provisioning.

| Required submission evidence | Status |
| --- | --- |
| Actual cost screenshots | Pending deployment. Add AWS and Azure billing screenshots with the relevant date range and unrelated account details redacted. |
| Demo video | Pending recording. Replace this cell with the unlisted YouTube, OneDrive or Google Drive link. |
| Member contributions | Pending team details. List each person's name and actual work here. |

## Teardown

Run `terraform destroy` while the environment is idle and after recording. Keep the operator signed in to both clouds, restore the bootstrap backend if needed and wait for CI to finish. This removes uploaded documents, their history and the runtime secret. Save evidence first.

```powershell
$env:TF_VAR_cloud = terraform -chdir=infra/bootstrap output -json cloud_config | Out-String
$cloud = $env:TF_VAR_cloud | ConvertFrom-Json
$env:ARM_SUBSCRIPTION_ID = $cloud.subscription_id
terraform -chdir=infra/app init "-backend-config=bucket=$($cloud.state_bucket)" "-backend-config=region=$($cloud.aws_region)"
terraform -chdir=infra/app destroy
```

For final cleanup, stop further pushes to `main`. Migrate the bootstrap state back to a protected local copy before removing its bucket.

```powershell
Rename-Item -LiteralPath infra/bootstrap/backend.tf -NewName backend.tf.disabled
terraform -chdir=infra/bootstrap init -migrate-state
terraform -chdir=infra/bootstrap state list
```

Confirm that the local state lists the expected bootstrap resources. Empty **only** this project's state bucket, including object versions and delete markers, through the S3 console. Run `terraform -chdir=infra/bootstrap destroy` and review both billing dashboards. Keep local state and backups private. Remove stale GitHub variables after teardown.

## Deployment Regions

- AWS: eu-north-1 (Stockholm)
- Azure: swedencentral (Sweden Central)
