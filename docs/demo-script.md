# PhotoVault — Demo video senaryosu

**Süre hedefi:** ~7 dk · **Anlatım dili:** İngilizce (README ile aynı) · **Canlı site:** https://wonderful-pebble-02d87031e.5.azurestaticapps.net

> Yönlendirmeler Türkçe, **söyleyeceğin cümleler İngilizce** (`>` ile başlayan satırlar).
> Kural: bir şeyi **söylerken ekranda o şey görünsün**. Ödevdeki 11 bileşenin her biri
> videoda hem söylenmeli hem görünmeli (en alttaki kontrol listesine bak).

---

## 0 · Kayıttan ÖNCE yapılacaklar

**A. CI'ı yeşile çevir ve siteyi aç.** Şu an GitHub Actions'taki deploy run'larının hepsi
kırmızı: Azure apply adımı, Key Vault rol atamalarında 403 alıyor. Site de kapalı (404).
Çözüm `HANDOFF.md` → "Suggested next step for CI" bölümünde: `photovault-ci`'a rol atama
yetkisi verilecek, Azure lokalde deploy SP ile apply edilecek, sonra push yapılacak.
**Başarılı bir deploy run'ı siteyi de otomatik olarak açar** (AWS CORS + front end yayını).

**B. Videoda göstermek için bir Pull Request aç.** Ödev "PR'da kontrol + terraform plan"
istiyor; bunu ekranda göstermenin tek yolu gerçek bir PR:
`git checkout -b demo-pr` → README'de küçük bir değişiklik → push → PR aç.
"Pull request checks" yeşil bitsin ve **terraform plan yorumu** PR'a düşsün. Sonra merge et,
"Deploy" run'ı da yeşil bitsin. İkisini de kayıttan önce yap; videoda sadece sonucu göster.

**C. Yeni adreste** giriş → yükleme → thumbnail akışını bir kez dene.

**D. Tarayıcı sekmelerini bu sırayla aç** (hepsine önceden giriş yap):

| # | Sekme | Tam olarak nerede durmalı |
|---|---|---|
| 1 | Canlı site | **Gizli pencerede**, giriş yapılmamış hâlde |
| 2 | GA4 | Reports → **Realtime** |
| 3 | AWS – S3 | `photovault-…` media bucket'ı → `originals/` klasörü |
| 4 | AWS – DynamoDB | Tables → `photovault-photos` → **Explore items** |
| 5 | AWS – Lambda | `thumbnailer` → **Configuration → Triggers** (S3 tetikleyicisi görünür) |
| 6 | AWS – API Gateway | HTTP API → **Authorization** (JWT authorizer'ın issuer ve audience değerleri görünür) |
| 7 | AWS – Systems Manager | **Parameter Store** → share-link anahtarı (tipi SecureString) |
| 8 | Azure Portal | Resource group `photovault-rg` (Static Web App + Key Vault listede) |
| 9 | Azure Portal | Key Vault → **Secrets** (`swa-deployment-token` listede, değerini açma) |
| 10 | Azure Portal | Entra ID → **App registrations** → PhotoVault uygulaması |
| 11 | GitHub repo | README'deki mimari diyagram (bölüm 2) |
| 12 | GitHub | B adımındaki **PR sayfası** (yeşil check'ler + plan yorumu görünür) |
| 13 | GitHub | **Actions** → merge sonrası yeşil **Deploy** run'ı (4 job: azure → aws → web → smoke) |

**E. VS Code'da bu dosyalar sekmede açık olsun:**

| Dosya | Satırlar | Ne görünüyor |
|---|---|---|
| `infra/` klasör ağacı | — | `bootstrap/`, `azure/`, `aws/` |
| `infra/aws/apigw.tf` | 41–50 | JWT authorizer (issuer + audience) |
| `infra/aws/s3.tf` | 83–90 | S3 → Lambda event bildirimi, `originals/` filtresi |
| `backend/api/app.py` | 173–184 | kullanıcı kimliği = token'daki `oid` |
| `.github/workflows/pr-checks.yml` | 26–66 | PR'da lint, build, test, terraform plan |
| `.github/workflows/deploy.yml` | 15–23, 193–222 | main'e push tetikleyicisi + OIDC izni; token'ın Key Vault'tan okunması |
| `infra/aws/cicd.tf` | 34–39 | OIDC güveni: PR → read-only rol, main → deploy rolü |

**F. Diğer:** 10 MB altı bir fotoğraf hazır · mikrofon/ekran kaydı testi · bildirimler kapalı ·
tarayıcı ve VS Code zoom'u %110–125 (yazılar videoda okunsun).

---

## 1 · Giriş — 0:00–0:30

**Ekran:** GitHub'da README'nin en üstü.

> "Hi, I'm Ömer Arda Zorlu, and this is PhotoVault, my CSE415 Cloud Computing term project. It's a multi-cloud photo gallery: you sign in with a Microsoft account, upload a photo, and a thumbnail appears. That one flow crosses two clouds, Azure and AWS, and touches every required component: a web front end, a backend, a database, an event-triggered serverless function, object storage, secrets, Entra ID authentication, Google Analytics, Terraform, and a GitHub Actions pipeline. I'll show it working first, then explain how it's built."

---

## 2 · Canlı demo — 0:30–2:15 (videonun en önemli kısmı)

**Ekran: Sekme 1 (canlı site, gizli pencere).**

> "The front end is a React app hosted on **Azure Static Web Apps**."

*Sign in'e bas → Microsoft giriş ekranı açılır.*

> "Sign-in goes to **Microsoft Entra ID**. There's no client secret: it's the authorization-code flow with PKCE, because any secret inside a JavaScript bundle would be public."

*Giriş yap → galeriye dön → fotoğrafı seç/yükle.*

> "When I upload, the browser first asks the **AWS API** for permission. It gets back a short-lived **presigned S3 URL** and uploads the file **directly to S3**, so the image bytes never pass through my backend."

*Thumbnail beklenirken (2–5 sn) konuşmaya devam et:*

> "The upload itself is an event. S3 fires an `ObjectCreated` notification, which triggers a **thumbnailer Lambda**. That's the non-HTTP trigger. It resizes the image and marks the record as ready, and the page picks it up…"

*Thumbnail görünür.*

> "…and there's the thumbnail."

**Ekran: Sekme 4 (DynamoDB → Explore items → Run/Refresh).** Yeni kaydı aç.

> "Here's the record in **DynamoDB**. Its status is `READY`, and it's partitioned by my user id, which comes from the verified token, not from the browser."

**Ekran: Sekme 3 (S3) → `originals/`, sonra `thumbs/`.**

> "In **S3**, the original is under `originals/` and the thumbnail under `thumbs/`. The bucket is completely private, with public access blocked."

**Ekran: Sekme 2 (GA4 Realtime).** Event count kartında `upload_photo`'yu göster.

> "And **Google Analytics 4** recorded my custom `upload_photo` event, with no user identifiers attached."

**Ekran: Sekme 1 → fotoğrafta Share → linki kopyala → yeni gizli sekmede aç.**

> "Finally, a share link. It's an HMAC-signed token with an expiry. Anyone with the link can see just this one photo through a fifteen-minute presigned URL, without an account, and editing the link breaks the signature."

---

## 3 · Mimari: iki bulut nerede buluşuyor — 2:15–3:30

**Ekran: Sekme 11 (README mimari diyagramı).** Anlatırken fareyle ilgili kutuyu göster.

> "Here's the architecture. On one side is **Azure**: Static Web Apps for hosting, Entra ID for identity, and Key Vault for a secret. On the other side is **AWS**: API Gateway, two Lambda functions, DynamoDB, S3 and Parameter Store."

> "The important part is where the two clouds talk to each other. Every API request carries a token issued by Entra ID, and the **API Gateway JWT authorizer** validates it against Microsoft's public keys: signature, issuer, audience, expiry and scope. That happens **before my Lambda runs at all**. So the backend really validates the Azure token on every request."

**Ekran: Sekme 6 (API Gateway → Authorization).** Issuer ve audience alanlarını göster.

> "Here it is in the console: a JWT authorizer whose issuer is my Entra tenant and whose audience is my app registration."

**Ekran: Sekme 5 (Lambda thumbnailer → Triggers).**

> "And here's the thumbnailer's trigger: S3, filtered to the `originals/` prefix. Its permissions only allow writing to `thumbs/`, so the function can never trigger itself."

**Ekran: Sekme 8 (Azure resource group) → Sekme 10 (App registration), 2–3 saniye.**

> "On Azure, there's the Static Web App, the Key Vault, and the Entra app registration that defines the API scope."

**Neden bu bölünme:**

> "Requiring Entra ID meant using Azure for identity, so I kept the hosting next to it. The backend is on AWS, where Lambda, DynamoDB and S3 have always-free tiers. The event-triggered function is in the same account as the bucket, so there's no cross-cloud traffic for every image."

---

## 4 · Terraform ve kod — 3:30–4:30

**Ekran: VS Code, `infra/` klasör ağacı.**

> "All of this is **Terraform**: one stack per cloud, with remote state in an S3 bucket. The AWS stack reads the Azure stack's outputs directly, so the authorizer's issuer and the allowed CORS origin can never drift from the app registration. The few things created by hand, like the cloud accounts, the state bucket and the GA4 property, are listed and justified in the README."

**Ekran: `infra/aws/apigw.tf` satır 41–50.**

> "This is the JWT authorizer in code. The issuer and audience come straight from the Azure stack."

**Ekran: `infra/aws/s3.tf` satır 83–90.**

> "This is the S3 event notification that connects uploads to the thumbnailer."

**Ekran: `backend/api/app.py` satır 173–184.**

> "In the API, the user id is the `oid` claim from the token API Gateway has already verified. There's no user-id parameter anywhere, so a client has nothing to tamper with, and asking for another user's photo just returns 404."

---

## 5 · CI/CD ve secrets — 4:30–6:00

**Ekran: `.github/workflows/pr-checks.yml` satır 26–66.**

> "**CI/CD** is GitHub Actions, with two workflows. On every pull request, this one lints and builds the front end, runs the backend test suite, and runs `terraform plan` for both clouds."

**Ekran: Sekme 12 (PR sayfası).** Yeşil check'leri göster, aşağı kaydırıp plan yorumunu göster.

> "Here's a real pull request: all checks passed, and the Terraform plans for Azure and AWS are posted as a comment, so the infrastructure change is reviewed before it's merged."

**Ekran: `.github/workflows/deploy.yml` satır 15–23.**

> "On a merge to `main`, the deploy workflow runs."

**Ekran: Sekme 13 (Actions → yeşil Deploy run'ı).** Job grafiğini göster.

> "It applies the Azure stack, then the AWS stack, builds the front end with the API URL AWS just produced, publishes it to Static Web Apps, and finishes with a smoke test."

**Ekran: `infra/aws/cicd.tf` satır 34–39.**

> "Cloud access goes through **OIDC**, so there are no stored cloud keys anywhere, not even as GitHub secrets. GitHub issues a short-lived token for each run, and the clouds only trust it for this repository. A pull request can only assume a read-only role; only `main` can assume the deploy role."

**Ekran: `deploy.yml` satır 193–222 → sonra Sekme 9 (Key Vault → Secrets).**

> "Secrets are never in code or in the repository. The Static Web Apps deployment token lives in **Azure Key Vault**, and the pipeline reads it at deploy time with its own federated identity. Here it is in the vault."

**Ekran: Sekme 7 (Parameter Store), 2–3 saniye.**

> "On the AWS side, the share-link signing key is stored in **Systems Manager Parameter Store** as an encrypted SecureString, and the API reads it when it starts."

---

## 6 · Maliyet ve kapanış — 6:00–7:00

**Ekran: README bölüm 6 "Cost" tablosu** (eklediysen `docs/cost-aws.png` / `docs/cost-azure.png`).

> "On cost: every compute component scales to zero. There are no VMs, no database servers and no NAT gateway. Lambda, DynamoDB and Parameter Store are in the always-free tier, and Static Web Apps is on the free plan. The actual bill is well under one dollar a month, against a thirty-dollar limit. There are guard rails too, all in Terraform: a five-dollar budget alert on each cloud, API throttling at twenty requests per second, a 30-day lifecycle rule on S3, and seven-day log retention."

**Ekran: README bölüm 3 "Which component runs where" tablosu.**

> "To recap: the web interface is on Azure Static Web Apps and the backend on API Gateway and Lambda. DynamoDB is the database, an S3-triggered Lambda makes the thumbnails, and photos sit in a private S3 bucket. Secrets are in Key Vault and Parameter Store, users sign in with Entra ID and the backend validates the token, and Google Analytics 4 records a custom event. Terraform creates everything with remote state, and GitHub Actions checks every pull request and deploys on merge through OIDC. Thanks for watching."

---

## Ödev bileşenleri: kontrol listesi

| Ödevdeki bileşen | Videoda nerede |
|---|---|
| Multi-cloud (iki sağlayıcı birbiriyle konuşuyor) | Bölüm 3: JWT authorizer, Entra token'ını doğruluyor (Sekme 6) |
| Web interface | Bölüm 2: canlı site (Sekme 1) |
| Backend | Bölüm 2–3: API Gateway + Lambda |
| Database | Bölüm 2: DynamoDB kaydı (Sekme 4) |
| Serverless function (HTTP dışı tetik) | Bölüm 2–3: S3 → thumbnailer (Sekme 5) |
| Object storage (private) | Bölüm 2: S3 `originals/` + `thumbs/` (Sekme 3) |
| Secrets | Bölüm 5: Key Vault (Sekme 9) + Parameter Store (Sekme 7) |
| Authentication (Entra + backend doğrulaması) | Bölüm 2 giriş + bölüm 3 authorizer + bölüm 4 `app.py` |
| Analytics (GA4 + custom event) | Bölüm 2: `upload_photo` Realtime'da (Sekme 2) |
| Infrastructure as code (remote state) | Bölüm 4: `infra/` + kod parçaları |
| CI/CD (PR'da kontrol + plan, main'de deploy, OIDC) | Bölüm 5: PR (Sekme 12), Deploy run'ı (Sekme 13), `cicd.tf` |

## İpuçları

- **Bir kez prova et.** En ikna edici kısım canlı demo. Thumbnail 2–5 sn sürer; o boşluğu yukarıdaki cümleyle doldur.
- **Konsollarda gezinme.** Her sekmede tek bir şey göster, geç. Hepsi önceden doğru sayfada açık olsun.
- **Kırmızı run gösterme.** Actions sayfasında sadece yeşil Deploy run'ını aç (Sekme 13).
- Takılırsan kaydı durdurma; sonra keserek düzeltirsin.
- Videoyu YouTube'a **Unlisted** yükle, linki README'deki "Demo video" satırına koy.
- Teslimden önce README'de öğrenci numarası (bölüm 9) ve maliyet ekran görüntüleri (bölüm 6) eksik.
