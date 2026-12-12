# PhotoVault — 5-minute demo video script

**Language:** English · **Target length:** ~5:00 · **Live app:** https://yellow-hill-0b1b9951e.5.azurestaticapps.net

The video earns the most by showing the **live end-to-end flow** and the **one place the two clouds meet** (the API Gateway JWT authorizer validating an Entra-issued token). Each required component is named out loud so a grader can tick every box.

---

## Pre-recording checklist

- [x] **GA4 configured** — measurement id `G-QVGJ60NM2V` is built into the deployed bundle; the `upload_photo` event fires after a successful upload.
- [ ] Open a **fresh/incognito browser window** (clean session, so sign-in is shown from scratch).
- [ ] Have **one image ready** (jpg/png, under 10 MB).
- [ ] Pre-open side tabs: **AWS Console** (Lambda, DynamoDB, S3), **Azure Portal** (Static Web App, Key Vault), and the **architecture diagram** in the README.
- [ ] (Optional) Open GA4 **Realtime** so the `upload_photo` event can be shown arriving live.
- [ ] Test screen recording + microphone. Do one dry run of sign-in → upload → thumbnail.

---

## Scene-by-scene

### 1 · Intro — 0:00–0:30
**Screen:** top of the README / project title.

> "This is PhotoVault, a multi-cloud photo gallery for the Cloud Computing term project. It does one thing end to end across two clouds: you sign in with a Microsoft account, upload a photo, and a thumbnail appears. That single flow exercises every required component — a web front end, authentication, a backend, a database, object storage, an event-triggered function, secrets, analytics, infrastructure-as-code and CI/CD."

### 2 · Live demo — 0:30–2:10  *(the heart of the video)*
**Screen:** live site → sign in → upload → thumbnail → share link.

> "The front end is hosted on **Azure Static Web Apps**. I click sign in — this redirects to **Microsoft Entra ID**, Azure's identity service." *(sign in)*
>
> "Now I'm signed in. I upload a photo." *(choose the file)*
>
> "The browser first asks our **AWS API** for permission, gets a presigned URL, and uploads the file **straight to S3** — the bytes never pass through our backend, which keeps a 10 MB image off the Lambda's payload limit and billed duration."
>
> "That upload is an event: S3 triggers a **thumbnailer Lambda** that resizes the image and marks it ready. The app polls, and… the thumbnail appears." *(thumbnail shows)*
>
> "That also fires our **Google Analytics 4** `upload_photo` event — here it is arriving in Realtime." *(optional: show GA4 Realtime)*
>
> "Finally, a share link — an expiring, HMAC-signed URL that lets someone with no account view just this one photo." *(open the share link)*

### 3 · Architecture: where the two clouds meet — 2:10–3:30
**Screen:** the architecture diagram in the README.

> "Here's why it's genuinely multi-cloud. The front end and identity live on **Azure**; the backend and data live on **AWS**. They meet at the **API Gateway JWT authorizer**: on every request, an AWS-managed service fetches Microsoft's signing keys and validates the **Azure-issued token** — its signature, issuer, audience, expiry and scope — before our Lambda ever runs. That's a server-to-server trust link between the clouds, not just a browser talking to two providers."
>
> "The backend never trusts the client about identity: it uses the verified `oid` claim as the database partition key, so there's no user-id parameter anywhere to tamper with."
>
> "The second key idea is the **event-driven trigger**: the thumbnailer runs because an object appeared in S3 — a non-HTTP trigger — not because of an API call."

### 4 · Design decisions & operations — 3:30–4:30
**Screen:** briefly the AWS/Azure consoles (resources visible), the `infra/` Terraform folders, GitHub Actions.

> "Everything is **Terraform**, two stacks — one per cloud — and the AWS stack reads the Azure stack's outputs, so the authorizer's issuer can never drift from the app registration."
>
> "CI/CD is **GitHub Actions over OIDC**: there are **no long-lived cloud credentials** anywhere — the pipeline assumes roles on both clouds through federated identity."
>
> "Secrets: the Static Web Apps deployment token lives in **Azure Key Vault**; the share-link signing key lives in **AWS Parameter Store**."
>
> "The bucket is **always private** — public access blocked at the bucket level; the browser only ever holds short-lived presigned URLs."
>
> "On **cost**: every compute component scales to zero — no VM, no NAT gateway, no database instance — so the real monthly bill is under a dollar."

### 5 · Wrap-up — 4:30–5:00
**Screen:** the "which component runs where" table in the README.

> "To recap the required pieces: a web interface on Azure Static Web Apps, authentication on Entra ID, a backend on API Gateway and Lambda, a DynamoDB database, private S3 object storage, an S3-triggered serverless function, secrets in Key Vault and Parameter Store, Google Analytics 4, Terraform infrastructure-as-code, and OIDC-based CI/CD — all with zero stored credentials and near-zero cost. Thanks for watching."

---

## Tips
- Rehearse the demo once — sign-in → upload → thumbnail is the most convincing part. The thumbnail takes a few seconds; fill that gap by talking through the architecture.
- Keep console navigation short; in 5 minutes, weight the demo and the cross-cloud architecture story.
- Custom GA4 events sent by the app: `upload_photo`, `share_photo`, `delete_photo`, `photo_ready` — none carry any user identifiers.
