# PhotoVault - a multi-cloud photo gallery

[![Deploy](https://github.com/OmerArdaZorlu/photovault/actions/workflows/deploy.yml/badge.svg?branch=main)](https://github.com/OmerArdaZorlu/photovault/actions/workflows/deploy.yml)

CSE415 Cloud Computing term project.

PhotoVault is a small web app that does one thing end to end across two cloud
providers: you sign in with your Microsoft work or school account, upload a
photo, and a thumbnail appears. That single flow is what exercises every
required component, and it is deliberately not more than that - the interesting
part of this project is the architecture and the delivery pipeline, not the
feature list.

- **Live app:** https://blue-moss-0a294791e.4.azurestaticapps.net
- **Demo video:** https://www.youtube.com/watch?v=7SYAgQkoPIY

---

## 1. What happens when you upload a photo

Following one request through the system explains the architecture better than
a component list, because every boundary it crosses is a decision.

1. The browser loads the app from **Azure Static Web Apps**.
2. Clicking sign in sends you to **Microsoft Entra ID**. You come back with an
   ID token, and MSAL silently exchanges it for an access token scoped to our
   own API.
3. The app asks the **AWS** API for permission to upload. API Gateway's JWT
   authorizer fetches Microsoft's signing keys for the tenant, verifies the
   token's signature, issuer, audience, expiry and scope, and only then invokes
   the Lambda function. This is the server-to-server link between the two
   clouds: an AWS-managed service validating an Azure-issued credential on
   every request.
4. The Lambda function reads the verified `oid` claim, writes a `PENDING` row to
   **DynamoDB**, and returns a presigned **S3** URL.
5. The browser uploads the file **straight to S3**. The bytes never pass
   through the API, which keeps a 10 MB photo out of the Lambda payload limit
   and off its billed duration.
6. That upload is an event. S3 invokes the **thumbnailer Lambda**, which is the
   required non-HTTP trigger. It resizes the image, writes the thumbnail to a
   separate prefix, and flips the row to `READY`.
7. The browser polls, sees `READY`, and renders the thumbnail from a
   short-lived presigned URL. **Google Analytics 4** records the custom
   `upload_photo` event.

Nothing in the S3 bucket is ever public. The only way a photo leaves the
account is a share link, which is an HMAC-signed, expiring token redirecting to
a fifteen-minute presigned URL.

## 2. Architecture

```mermaid
flowchart TB
    subgraph browser["Browser"]
        SPA["React SPA<br/>MSAL.js + gtag"]
    end

    subgraph azure["Microsoft Azure"]
        SWA["Static Web Apps<br/><i>Free tier</i>"]
        ENTRA["Entra ID<br/>app registration"]
        KV["Key Vault<br/>SWA deployment token"]
    end

    subgraph aws["Amazon Web Services - eu-central-1"]
        APIGW["API Gateway HTTP API<br/>JWT authorizer"]
        LAPI["Lambda: api<br/>arm64, python3.12"]
        LTHUMB["Lambda: thumbnailer<br/>S3-triggered"]
        DDB[("DynamoDB<br/>photovault-photos")]
        S3[("S3 - private<br/>originals/ + thumbs/")]
        SSM["Parameter Store<br/>share-link HMAC key"]
    end

    GA4["Google Analytics 4"]
    GHA["GitHub Actions<br/>OIDC, no stored keys"]

    SWA -->|"serves the bundle"| SPA
    SPA -->|"1. sign in"| ENTRA
    SPA -->|"2. Bearer token"| APIGW
    APIGW -.->|"fetches JWKS,<br/>validates the token"| ENTRA
    APIGW --> LAPI
    LAPI --> DDB
    LAPI -->|"presigned URL"| S3
    LAPI -.->|"reads at cold start"| SSM
    SPA ==>|"3. uploads directly"| S3
    S3 ==>|"4. ObjectCreated event"| LTHUMB
    LTHUMB -->|"writes thumbnail"| S3
    LTHUMB -->|"marks READY"| DDB
    SPA -->|"upload_photo"| GA4

    GHA -->|"terraform apply"| aws
    GHA -->|"terraform apply"| azure
    GHA -.->|"reads token"| KV
    GHA -->|"publishes bundle"| SWA
```

The thick arrows are the event-driven path: the browser writes to S3, and S3 -
not the API - is what starts the next step.

## 3. Which component runs where, and why

| Mandatory component | Cloud | Service | Why there |
| --- | --- | --- | --- |
| Web interface | Azure | Static Web Apps (Free) | The only tier in this project that is free **permanently** rather than for twelve months, with managed TLS and a CDN. It also sits next to Entra ID, so sign-in and hosting share a provider and the redirect URI never crosses an account boundary. |
| Authentication | Azure | Entra ID app registration | Not a choice. Entra ID is Microsoft's identity service and cannot be provided by AWS or Google, so the moment the brief required it, Azure was required too. |
| Secrets | Azure | Key Vault | Holds the Static Web Apps deployment token, with a real consumer: the deploy workflow reads it at deploy time using its own federated identity, so the token is never a GitHub secret anyone has to paste or rotate. |
| Backend | AWS | API Gateway HTTP API + Lambda | HTTP API costs about a third of a REST API and has a built-in JWT authorizer, which means the Entra token is validated by managed infrastructure before any of our code runs. Lambda scales to zero, so an idle API is free. |
| Database | AWS | DynamoDB (on-demand) | 25 GB and 25 capacity units are free **forever**, not for a year. Azure SQL's free offer and Cosmos DB's free tier would both have worked, but on-demand DynamoDB has no idle cost at all. |
| Object storage | AWS | S3, private bucket | Next to the function that processes uploads, so the event notification is a local wiring decision rather than a cross-cloud one. Presigned URLs keep the bucket private while still letting the browser upload directly. |
| Serverless function (event-triggered) | AWS | Lambda on S3 `ObjectCreated` | The trigger is an upload, not an HTTP call, which is what the brief asks for. Keeping it in the same account as the bucket avoids paying for cross-cloud egress of every original image. |
| Secrets | AWS | SSM Parameter Store (SecureString) | The share-link signing key, read by the API at cold start. Parameter Store rather than Secrets Manager because Secrets Manager bills USD 0.40 per secret per month and its selling point is automatic rotation, which nothing here needs. |
| Analytics | - | Google Analytics 4 | Custom event `upload_photo`, plus `share_photo`, `delete_photo` and `photo_ready`. No user identifiers are sent. |
| Infrastructure as code | both | Terraform, two stacks, S3 remote state | One stack per provider, with native S3 state locking. |
| CI/CD | - | GitHub Actions with OIDC | Four roles across the two clouds, all assumed through OIDC. No long-lived cloud credentials exist anywhere in this project. |

### How the two clouds depend on each other

The dependency is one-directional, which is what makes it deployable:

```
infra/azure  ──outputs──▶  infra/aws  ──outputs──▶  frontend build
 tenant id                  API URL                   .env.production
 client id                  CORS origin
 audiences
 front-end URL
```

The AWS stack reads the Azure stack's outputs through a
`terraform_remote_state` data source rather than through copied-in variables.
That means the JWT authorizer's issuer and the single allowed CORS origin can
never drift out of step with the app registration, and it forces the apply
order to be correct by construction.

Going the other way would create a cycle: the Entra redirect URI needs the
front-end URL, and the front end needs the API URL. It is broken by putting the
redirect URI inside the Azure stack (where the Static Web App already lives)
and injecting the API URL at **build** time instead of at apply time.

## 4. Repository layout

```
.github/workflows/
  pr-checks.yml        lint, build, tests, and terraform plan on every PR
  deploy.yml           apply azure, apply aws, publish the front end, smoke test
infra/
  bootstrap/           the state bucket - run once, local state (see section 7)
  azure/               Static Web Apps, Entra ID, Key Vault, budget, CI identity
  aws/                 API Gateway, Lambda, DynamoDB, S3, Parameter Store, CI roles
backend/
  api/app.py           every HTTP route, no dependencies
  thumbnailer/app.py   the S3-triggered function, needs Pillow
  tests/               pytest suite, runs on every pull request
frontend/              React + Vite + MSAL, deployed to Static Web Apps
scripts/
  bootstrap.sh         creates the state bucket
  init.sh              points both stacks at it and runs terraform init
  build-lambda.sh      builds the thumbnailer package for arm64 Linux
```

## 5. How to deploy

### Prerequisites

| Tool | Version | Notes |
| --- | --- | --- |
| Terraform | >= 1.10 | 1.10 introduced native S3 state locking, which is why no DynamoDB lock table exists |
| AWS CLI | v2 | `aws configure` with a user that can create IAM roles |
| Azure CLI | current | `az login` |
| Node.js | >= 20.19 | required by Vite 8 |
| Python | 3.12 | matches the Lambda runtime |

You also need an AWS account and an Azure subscription. For the Azure side,
**Azure for Students** gives USD 100 of credit for twelve months and does not
ask for a card. Every Azure service used here is free anyway, so the credit is
a safety margin rather than a requirement.

> **If your university blocks app registrations.** Azure for Students puts the
> subscription in your university's Entra tenant, and some universities turn
> off "users can register applications". If `terraform apply` fails on
> `azuread_application`, you cannot fix it from your side. The way out is to
> create your own Entra tenant from the Azure portal (Manage tenants, Create),
> which makes you its Global Administrator, and run the whole project in that
> tenant with its own free subscription. Identity and resources have to stay in
> the same tenant, because an Azure role assignment will not accept a service
> principal from a different one.

### First run, from your laptop

CI cannot do the first apply, because the roles CI assumes are themselves
created by Terraform. Breaking that circle is a one-time manual step.

```bash
# 1. Sign in to both clouds
aws configure            # or aws sso login
az login

# 2. Create the remote state bucket.
#    This is the only Terraform that runs with local state, and the only thing
#    it creates is an S3 bucket holding a few kilobytes - there is no spend to
#    guard against yet, which is why the budgets come in the next step.
bash scripts/bootstrap.sh

# 3. Point both stacks at that bucket and initialise them
bash scripts/init.sh

# 4. Fill in your values
cp infra/azure/example.tfvars infra/azure/terraform.tfvars
cp infra/aws/example.tfvars   infra/aws/terraform.tfvars
$EDITOR infra/azure/terraform.tfvars infra/aws/terraform.tfvars

# 5. Azure first: it owns the identity that AWS validates against.
#    This also creates the Azure budget alert.
terraform -chdir=infra/azure apply -var-file=terraform.tfvars

# 6. Build the Lambda package, then apply AWS.
#    The build has to happen first: Terraform hashes dist/thumbnailer to decide
#    whether the function changed, so a plan without it fails.
bash scripts/build-lambda.sh
terraform -chdir=infra/aws apply -var-file=terraform.tfvars
```

### Google Analytics

GA4 cannot be created by Terraform (there is no resource for provisioning a
property and reading back its measurement id), so this part is done in the
console:

1. In Google Analytics, create a property, then a **Web** data stream pointing
   at your Static Web Apps URL.
2. Copy the measurement id (`G-XXXXXXXXXX`).
3. In **Admin, Events, Create event** - or simply let them arrive - the custom
   events this app sends are `upload_photo`, `share_photo`, `delete_photo` and
   `photo_ready`.

### Hand over to CI

Everything CI needs is a **repository variable**, not a secret. That is the
point of OIDC: there is nothing secret to store.

```bash
cd infra/azure && AZ=$(terraform output -json) && cd ../aws && AW=$(terraform output -json) && cd ../..

gh variable set AWS_REGION            --body "eu-central-1"
gh variable set TF_STATE_BUCKET       --body "$(terraform -chdir=infra/bootstrap output -raw state_bucket)"
gh variable set AWS_PLAN_ROLE_ARN     --body "$(terraform -chdir=infra/aws output -raw ci_plan_role_arn)"
gh variable set AWS_DEPLOY_ROLE_ARN   --body "$(terraform -chdir=infra/aws output -raw ci_deploy_role_arn)"
gh variable set AZURE_CLIENT_ID       --body "$(terraform -chdir=infra/azure output -raw ci_client_id)"
gh variable set AZURE_TENANT_ID       --body "$(terraform -chdir=infra/azure output -raw ci_tenant_id)"
gh variable set AZURE_SUBSCRIPTION_ID --body "$(terraform -chdir=infra/azure output -raw ci_subscription_id)"
gh variable set ALERT_EMAIL           --body "you@example.com"
gh variable set GA4_MEASUREMENT_ID    --body "G-XXXXXXXXXX"
```

From then on: a pull request runs lint, the test suite and `terraform plan` for
both stacks, and posts the plans as a comment. A merge to `main` applies both
stacks, builds the front end with the API URL that AWS just produced, publishes
it to Static Web Apps using the token read out of Key Vault, and then smoke
tests the result.

### Running the front end locally

```bash
cd frontend
cp .env.example .env.local
# fill it from: terraform -chdir=../infra/aws output -json frontend_env
npm install
npm run dev     # http://localhost:5173 - already a registered redirect URI
```

### Tearing it down

```bash
terraform -chdir=infra/aws   destroy -var-file=terraform.tfvars
terraform -chdir=infra/azure destroy -var-file=terraform.tfvars
# The state bucket has prevent_destroy set, so remove it by hand if you want it gone.
```

Destroy the AWS stack first: it reads the Azure stack's state, so destroying
Azure first would leave the AWS stack unable to plan.

## 6. Cost

The design target was zero, and the structural reason it is reachable is that
**every compute component scales to zero**. There is no NAT gateway, no managed
Kubernetes, no always-on App Service plan, no database instance and no VM -
those are the four or five line items that turn a student project into a real
bill, and none of them is needed here.

### Estimate per month, at demo traffic

| Service | Free allowance | What this project uses | Cost |
| --- | --- | --- | --- |
| Azure Static Web Apps | Free tier, no expiry | one site, well under 100 GB egress | **0.00** |
| Azure Entra ID | free tier | 2 app registrations, a handful of sign-ins | **0.00** |
| Azure Key Vault | none; ~USD 0.03 per 10,000 operations | a few dozen reads | **~0.01** |
| AWS Lambda | 1M requests + 400,000 GB-s per month, no expiry | a few thousand invocations | **0.00** |
| AWS API Gateway HTTP API | 1M calls/month for 12 months | a few thousand | **0.00** |
| AWS DynamoDB on-demand | 25 GB + 25 capacity units, no expiry | kilobytes | **0.00** |
| AWS S3 | 5 GB for 12 months | well under 1 GB, deleted after 30 days | **~0.02** |
| AWS Parameter Store | standard tier is free | 1 SecureString | **0.00** |
| AWS CloudWatch Logs | 5 GB ingestion/month | 7-day retention | **0.00** |
| Google Analytics 4 | free | - | **0.00** |
| GitHub Actions | 2,000 minutes/month on free plans | a few minutes per merge | **0.00** |
| | | **Total** | **well under USD 1** |

Against the USD 30 ceiling that is roughly a 30x margin, and the margin is
structural rather than lucky.

Three figures above are worth checking rather than trusting:

- **AWS changed its free tier in mid-2025.** Accounts opened since then get
  credits over six months instead of the twelve-month allowances. The
  *always-free* items - Lambda, DynamoDB, Parameter Store - are unaffected,
  which is deliberately where the load sits.
- **eu-central-1 pricing** for S3 is around USD 0.024 per GB per month once any
  free storage is used up.
- **Key Vault** has no free tier at all. It is pennies, but it is not zero,
  which is why it is the only non-zero line in the Azure column.

### What the bill actually said

Screenshots taken on 2026-12-13, with the stack live and in use:

- **AWS** (Cost Explorer, grouped by service): the net bill is **USD 0.00**.
  The account is on the AWS free plan, so the small usage charges (S3, Lambda,
  API Gateway, DynamoDB) are covered by free-plan credits.
- **Azure** (Cost analysis, `photovault-rg`, Services view): December 2026
  total **< USD 0.01**. The only line is **Key Vault**, exactly as predicted
  above. Static Web Apps (Free) and Entra ID cost nothing.

![AWS actual cost](docs/cost-aws.png)

![Azure actual cost](docs/cost-azure.png)

### Guard rails that are in the code

- A **USD 5 monthly budget** on each provider, created by Terraform, alerting
  at 50 / 80 / 100 percent of actual spend and at 100 percent of Azure's and
  AWS's own *forecast*. The forecast alert is the only one that warns you
  before the money is gone.
- **API Gateway throttling** at 20 requests per second, so a runaway loop in a
  browser tab cannot generate traffic charges.
- **A 30-day S3 lifecycle rule**, with a matching DynamoDB TTL so rows never
  outlive the objects they describe.
- **7-day CloudWatch log retention.** Logs are the one thing in a serverless
  project that silently accumulates cost forever if left alone.
- **A 10 MB upload limit**, enforced before the presigned URL is issued.

## 7. Everything that was not created by Terraform

The brief asks for this list, and keeping it short was a design goal.

| Created by hand | Why it could not be Terraform |
| --- | --- |
| The AWS account and the Azure subscription | Terraform needs an account to authenticate to before it can create anything. |
| The S3 state bucket | Created by `infra/bootstrap`, which *is* Terraform, but with local state: a backend cannot store state in a bucket that does not exist yet. This is the only stack whose state is not remote. |
| The GitHub repository | Creating it with the `github` provider needs a personal access token, which is a long-lived secret. Clicking "New repository" avoids introducing one. |
| GitHub repository variables | Same reason. They are also all non-secret, so there is nothing gained by automating them. |
| The GA4 property and data stream | There is no Terraform resource that provisions a GA4 property and returns a usable measurement id. |
| Admin consent for the Microsoft Graph permissions | Terraform creates the app role assignment, but a tenant administrator has to approve it. If you cannot, set `grant_entra_management_to_ci = false` and apply the Azure stack locally. |
| A service principal for local Azure applies (`photovault-deploy`), with Owner on the subscription | Azure enforces MFA for every resource-management write, and a personal Microsoft account that is a guest in its own tenant never gets an MFA claim into an `az login` token, so local `terraform apply` on the Azure stack is rejected. A service principal is exempt from user MFA. It has to exist before Terraform can run as it, so it was created once from the Azure portal Cloud Shell. CI does not use it; CI has its own OIDC identity, which *is* in Terraform. |
| AWS Free Tier usage alerts (optional) | A billing-preferences setting with no API or Terraform resource. The USD 5 budget, which *is* in Terraform, covers the same ground. |

Everything else - every bucket, table, function, route, role, policy, app
registration, vault, secret and budget - is in `infra/`.

## 8. Security notes

Points that a reviewer is likely to ask about, and the answers:

- **There is no client secret.** The front end is a public client using the
  authorization code flow with PKCE. A secret shipped in a JavaScript bundle is
  readable by anyone who opens the developer tools, so the flow that needs one
  is simply the wrong flow.
- **There are no long-lived cloud credentials.** GitHub Actions assumes roles
  through OIDC on both providers, and the trust policies pin the `sub` claim to
  this repository and to a specific trigger: a token minted for a pull request
  cannot assume the deploy role.
- **The backend never trusts the client about identity.** The partition key is
  the `oid` claim from the token API Gateway already verified. There is no user
  id parameter anywhere in the API, so there is nothing to tamper with.
- **Why `oid` and not `sub`.** `sub` is pairwise - Entra issues a different
  value for the same person per application - so it would break as soon as a
  second client was registered.
- **The bucket is private, always.** Public access is blocked at the bucket
  level and the browser only ever holds presigned URLs that expire in minutes.
- **The thumbnailer cannot trigger itself.** The event filter covers only
  `originals/`, and its IAM policy allows writes only under `thumbs/`. Either
  one alone would be enough; having both means neither is a single point of
  failure.
- **Share links are capability tokens.** They carry an expiry and an HMAC over
  the payload, compared with `hmac.compare_digest` so the comparison is not
  timing-dependent. Editing a photo id inside a link invalidates the signature,
  which is what the test suite checks.
- **The API returns 404, not 403, for another user's photo.** Both are scoped
  to the caller's own partition, so there is no way to tell "does not exist"
  from "is not yours" - and saying so would leak that difference.
- **Analytics carries no identifiers.** No object id, no email, no file name is
  sent to Google: only content type, size and timings.

## 9. Who did what


| Member | Student number | Contribution |
| --- | --- | --- |
| Ömer Arda Zorlu | 20240808047 | The entire project: `infra/aws` and `infra/azure`, both Lambda functions and the test suite, the React front end with MSAL and GA4, the CI/CD workflows, and this README |

## 10. What I would improve

Honest limitations, in the order I would address them:

1. **Polling for the thumbnail is a compromise.** The browser asks every two
   seconds whether processing has finished. The clean fix is a push channel,
   but WebSockets or a subscription mean an always-on component, which is the
   one thing the cost design rules out. A middle path would be to have the
   thumbnailer write to an SQS queue and expose a long-poll endpoint.
2. **CI uses one Azure identity for both plan and apply.** AWS has two roles, a
   read-only one for pull requests and a write one for merges. Azure has one,
   because splitting it would double the number of Microsoft Graph permissions
   needing admin consent. Given a tenant I fully controlled, I would split it.
3. **`iam:*` and `apigateway:*` are scoped by resource, not by action.** Every
   statement is pinned to ARNs carrying the project prefix, so the blast radius
   is the project - but the action lists are wildcards. Narrowing them is
   mechanical work that a real deployment should do.
4. **No Content Security Policy.** The static site sets the other security
   headers, but a CSP tight enough to be useful and loose enough not to break
   the MSAL redirect needs testing time this project did not have.
5. **No reserved concurrency on the functions.** It would cap the blast radius
   of a runaway loop, but reserving concurrency fails outright on accounts with
   a low concurrency limit, and a deploy that breaks during a demo is worse
   than the risk it prevents.
6. **Single region, no replication.** Appropriate for the assignment, wrong for
   anything real.
