# SmartExtract AI

Flutter document processing workspace and a single FastAPI backend. Free local OCR and a
tenant-scoped adaptive student extractor are the default. No paid API is called by default.

## Billing dashboard

New invoice records sales separately from scans. Add products, apply the fixed discount before percentage tax, enter receipts, and approve the sale. The ledger groups customers by name and currency. Record subsequent payments from a sale or its in-app reminder. Only unpaid and partially paid balances appear in reminders for the selected currency. These are in-app alerts while open, without push delivery.

Stock is shared across currencies by product name. Add opening quantities and unit costs under Stock. Enable stock deduction on a sale to subtract quantities when approved. Deleting a record reverses its local movements. Data is stored in local browser storage. Export important records before clearing storage.

## Invoice calculation and review

Invoice extraction supports document identifiers, customer, currency, item descriptions,
quantities, unit prices, printed line totals, tax, discount and printed invoice total.
The app independently calculates each line, line-item subtotal, quantity, effective tax
rate and grand total when sufficient evidence exists. It shows arithmetic discrepancies
and missing OCR cells instead of silently replacing printed amounts, exposes structured
editable line items and exports them as a JSON array and in the PDF. A user must review
and acknowledge the original document before saving. Blurred OCR may still require manual
correction. The server and browser use overlapping high-resolution OCR bands to help read
small invoice tables.

## Run the Flutter web application

Use Flutter 3.50 or newer (Dart 3.8+ package constraint). The browser build bundles Tesseract.js
OCR weights for English, Hindi and Marathi, and processes images inside the browser.
```
cd mobile_app
flutter pub get
flutter run -d chrome
# production static build
flutter build web --release --no-web-resources-cdn
```

Use "Try sample invoice", then "Enhance & extract". Check the values, edit or add fields,
optionally opt in to learning, confirm review, and save. Verified records remain on the device;
PDF and JSON exports are available. Local browser data is eraseable and storage-limited.

Android application source includes a native document picker, bundled ML Kit Latin/Devanagari
OCR, contrast enhancement, on-demand translation support, and native PDF/JSON export.
Build with Android Studio/SDK and Flutter: `flutter build apk --debug`. Native Android code was
not compiled/device-tested in this environment. iOS is a generated scaffold; it still requires
an implementation of the native method channel and device testing.

## One backend

Python 3.12 and Tesseract 5 with language packs. On Linux/Windows install Tesseract and
ensure the tesseract executable is in PATH. Docker installs OCR languages.
```
cd backend
python -m venv .venv
# Windows: .venv\Scripts\activate  | Linux: source .venv/bin/activate
pip install -r requirements.txt
python -m uvicorn app.main:app --reload
```
Use `http://127.0.0.1:8000/docs` for API testing. Development SQLite is not an internet-ready
multi-user deployment. Production requires configuration as described below.

## Render + Neon + Google OAuth

The SmartExtract FastAPI service runs on Render and uses Neon Postgres with pgvector.
Set `DATABASE_URL` to the Neon pooled connection string in Render. Keep it private.
The Neon schema is `backend/migrations/001_pgvector.sql` and is already applied to
the SmartExtract Neon database.

For direct Google sign-in, create a Google OAuth Web application client and set its
client ID as `GOOGLE_OAUTH_CLIENT_ID` in Render. Create an Android OAuth client for
package `com.smartextract.smart_extract_ai` and register the SHA-1 certificate for
each build type. Flutter gets the Web client ID as `GOOGLE_SERVER_CLIENT_ID`:

```
cd mobile_app
flutter pub get
flutter build apk --release \
  --dart-define=API_BASE_URL=https://smart-extract-ai-fr8l.onrender.com \
  --dart-define=GOOGLE_SERVER_CLIENT_ID=<Google-Web-client-ID>
```

The backend validates Google's signed ID token and uses its stable subject ID as
the owner key. No Supabase Auth project or OAuth client secret is needed.
Set `CORS_ORIGINS` only when using Flutter Web, with exact app origins.

Cloud teachers are disabled by default. Configure only models/accounts that currently
   qualify for no-billing usage and acceptable retention; use the backend.env.example variable
   names (actual file: backend/.env.example). Models/providers change. Gemini, Groq,
   Cloudflare Workers AI and OpenRouter adapters are provided. For OpenRouter, the model must
   be explicitly free. Add allowed names in VERIFIED_FREE_PROVIDERS and ALLOW_CLOUD_DOCUMENTS=true
   only after checking account status. Enable the per-document Flutter consent as well.

The free-only router observes success, quota, errors and review quality. No API request is
made when the provider is unconfigured or in cooldown. A failure returns to local rules and
RAG. No service or free quota guarantees unlimited availability. Local processing avoids a
backend cold start. The Render API is deployed; Google OAuth still requires the client IDs
described above, and native device builds must be tested with the matching signing keys.

## Adaptive model architecture

```
Image -> quality features -> preprocessing candidates -> OCR
  -> label encoder + nearest approved layout retrieval
  -> optionally configured free teacher model with retrieved hints
  -> evidence-only adaptive student decoder -> validation -> manual review -> verified JSON
  -> approved opt-in examples -> label/vision/provider feedback -> next extraction
```

The custom **smart-pattern-1** student is a light trainable pattern system, not a newly
pretrained neural LLM. Its browser and Python implementations use local hashed character
vectors, cosine similarity and repeat-supported label mappings. Approved data remains
owner-scoped. At least two consistent examples support a new mapping, and values must come
from the new OCR text. The backend's Supabase schema supports pgvector retrieval with a
local fallback, but cloud SQL execution has not been exercised here. Optional local LoRA
training and approved-data export scripts are under training/. Fine-tuning requires compute
and a compatible pretrained model; it is not automatically deployed.
Indian language packs are bundled; Indian cloud AI services are not represented as unlimited
or integrated without verified credentials and terms. Translation relies on on-device browser
or Android model availability (downloads may be needed); untranslatable fields stay for manual
review. Browser PDF is ASCII oriented; JSON preserves Unicode. Very blurry or missing pixels
cannot be recovered reliably, and OCR accuracy is not guaranteed for every document.

## Tests
```
cd backend
python -m unittest discover -s tests -v
cd ../mobile_app
flutter test
```
See docs/backend-test-results.txt, docs/flutter-test-results.txt and docs/verification.md.
The browser workflow was manually verified with a synthetic invoice. No external paid provider,
production database, native device or neural training run was tested.

## Project structure

- mobile_app/lib: Flutter UI, adaptive engine and platform bridges
- mobile_app/web: local browser OCR and PDF/JSON export
- mobile_app/android: native Android bridge and Flutter project
- mobile_app/ios: iOS scaffold
- backend/app: FastAPI, image enhancement/OCR, AI router, rules, adaptive RAG, storage
- backend/tests: real OCR and use-case/API tests
- supabase/migrations: PostgreSQL JSONB, RLS, pgvector, transactional approval
- training: verified dataset export and experimental LoRA student fine-tuning
- docs: architecture and verification notes
