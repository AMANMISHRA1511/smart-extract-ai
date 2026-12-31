# SmartExtract AI — Final Project Architecture
**Product specification | Flutter + one Render backend + Supabase | Free-only design**

## 1. Objective and constraints
SmartExtract AI scans documents, improves degraded images, extracts multilingual text and structured fields, translates them to English, creates an editable JSON draft, and saves only user-approved data to the final database. It produces an English PDF and supports search, reporting and AI-assisted document questions.

- Deploy exactly one application backend (FastAPI) on Render.
- Use a single Supabase project for PostgreSQL, JSONB, pgvector, Auth and private file storage.
- No separate MongoDB, MySQL, Redis, GPU host, Ollama server, or dedicated worker.
- No manually started AI services: hosted AI is invoked automatically; on-device models initialize when needed.
- Strict free-only routing; never automatically upgrade to a paid plan or endpoint.
- No unconditional 24/7 processing guarantee: free hosting, cloud quotas, device constraints and unreadable images can require a delay or manual completion.
- Start on Android/iOS; web and desktop OCR require alternative platform integrations.

## 2. High-level architecture
```mermaid
flowchart TD
    A[Flutter scanner] --> B[Local image enhancement and OCR]
    B --> C[SQLite draft and checkpoint]
    C --> D{Cloud allowed and available?}
    D -->|Yes| E[Single Render FastAPI service]
    D -->|No| F[Offline extraction rules]
    E --> G[Capability-aware free AI router]
    G --> H[Gemini / Groq / Cloudflare / OpenRouter]
    H --> I[JSON response validation]
    I --> J[Local English translation and editable review]
    F --> J
    J --> K[Manual correction and missing fields]
    K --> L[Approve and Save]
    L --> M[PostgreSQL verified JSONB]
    L --> N[English PDF + private file storage]
    M --> O[Optional pgvector indexing]
    O --> P[Hybrid search and document Q&A]
```

## 3. Technology stack
| Layer | Selection |
|---|---|
| Mobile | Flutter, Dart, Riverpod, GoRouter |
| Camera/files | camera, image_picker, file_picker, image_cropper |
| Image processing | Dart Image; native OpenCV integration where supported |
| Offline OCR | Google ML Kit, Tesseract language packs |
| Translation/detection | ML Kit Translation and Language ID |
| Optional local inference | ONNX Runtime Mobile / compatible native runtime |
| API | FastAPI, Uvicorn, HTTPX, Pydantic |
| AI routing | Provider adapters, model registry, quota tracker, circuit breaker, Tenacity |
| Backend hosting | One Render Free web service |
| Main data | Supabase PostgreSQL + JSONB |
| Offline data | SQLite with migration and sync |
| Vector search | pgvector; PostgreSQL full-text search and exact filters |
| Embeddings | GTE-Small from Supabase Edge Runtime if eligible; optional on-device multilingual E5-Small in a separate embedding space |
| Auth and storage | Supabase Auth, private Storage buckets, RLS |
| Job recovery | Persistent PostgreSQL job/checkpoint rows plus SQLite outbox |
| PDF and exports | pdf, printing, excel, Dart JSON/CSV |
| Build/test | GitHub, Flutter Test, integration_test, Pytest |

## 4. AI model and provider registry

### Hosted AI (automatic, no local server)
| Provider | Candidate models | Use |
|---|---|---|
| Gemini | Eligible Flash / Flash-Lite variants with image input | Vision extraction, classification, translation |
| Groq | Qwen vision model when free for the account, eligible text LLMs | Image extraction or OCR-text-to-JSON |
| Cloudflare Workers AI | Llama 3.2 11B Vision, Mistral Small 3.1 24B, Llama 3.3 70B | Vision and structured text processing; the 70B is text-only |
| OpenRouter | Eligible free Gemma vision and other :free multimodal/text models | Backup model pool |
| BHASHINI (India) | Approved Indian-language APIs | Only enable after written access, quota and commercial-use terms confirm zero cost |
| Sarvam AI (India) | Document AI, translation | Trial adapter only; DISABLED in permanent free-only mode |

A model is enabled only if its account can access it without payment, it supports the needed modality and output, and its terms allow the document's data category. Free model names and availability change: refresh the registry, and never substitute a paid endpoint. Some free providers prohibit personal/confidential data or retain content for training. Do not route sensitive invoices to such endpoints. Cloud document processing requires explicit consent and compatible service terms.

### On-device and downloadable models
| Model | Function | Deployment |
|---|---|---|
| ML Kit OCR + Translation | Device OCR, language detection, translation | Default mobile runtime |
| Tesseract | Additional language scripts and backup OCR | Native integration |
| OpenCV | Blur score, crop, deskew, contrast, denoise | Default mobile preprocessing / optional native module |
| AI4Bharat IndicTrans2 Indic-En 200M | Indian-language translation | Optional mobile inference after conversion/testing |
| AI4Bharat IndicBERT | Indian language classification | Optional fine-tuned classifier |
| Bodhan AI / AI4Bharat IndicOCR | English and Indian document parsing / tables | Optional, verify model license and mobile resource compatibility |
| PaddleOCR, PaddleOCR-VL, PP-Structure | OCR and document layout/tables | Optional compatible runtime, not on free Render by default |
| Restormer | Deblurring | Optional mobile-capable conversion/runtime |
| Real-ESRGAN | Upscaling | Optional mobile-capable conversion/runtime |
| Qwen3-VL 2B/4B, SmolVLM2 | Local vision understanding | Optional on capable devices only |
| MADLAD-400 | Broad multilingual translation | Optional capable-device runtime |
| GTE-Small, multilingual E5-Small | Text embeddings | Choose and version each embedding space |

Open-weight models do not automatically come with unlimited hosted inference. They still require computing resources and license compliance. Do not install large PyTorch models in a small free Render service. Optional mobile models must initialize/download automatically with a user-visible download and resource controls, and be skipped if unsupported. AI4Bharat IndicTrans2 model weights are MIT-licensed; IndicOCR has a separate model license, so check redistribution and commercial conditions.

## 5. Processing and recovery state machine
1. Capture/import document and create UUID. Save original privately on device.
2. Calculate quality score, crop, rotate, denoise, contrast-adjust. Preserve original.
3. Run appropriate OCR on original and enhanced versions; record coordinates, confidence, source language and page number.
4. Extract JSON using local rules first; call eligible vision/text AI if consent and connectivity permit. Never fabricate missing fields.
5. Translate text labels and descriptions into English. Protect identifiers, amounts, dates, and currency from unwanted translation.
6. Validate typed fields, decimal arithmetic, tax totals, required fields and duplicates.
7. Open editable draft with source image, uncertainty flags and missing fields.
8. Add/edit/delete custom fields, invoice items, table rows and translations without rescanning.
9. Approve the exact draft revision. Commit verified JSONB and typed records transactionally, using a unique document/revision idempotency key.
10. Generate English PDF and sync its private file reference; do PDF and vector indexing independently, retrying when available.
11. Search only authorized approved records; use SQL for exact amounts and aggregation.

State names:
UPLOADED → ENHANCED → OCR_COMPLETE → EXTRACTED → TRANSLATED → PENDING_REVIEW → APPROVED → SAVED.
Additional flags: WAITING_FOR_NETWORK, WAITING_FOR_QUOTA, NEEDS_MANUAL_INPUT, SYNC_PENDING, PDF_PENDING, INDEX_PENDING.

Persist a checkpoint only after its data is durably saved. Retry transient errors with bounded exponential backoff, honor Retry-After, apply provider cooldowns, and use leases to prevent duplicate processing. Do not hold the full job in a single HTTP request. Resume on an app launch/foreground or eligible OS background task. A free sleeping Render service does not guarantee unattended background execution.

If all cloud APIs fail, keep local OCR and a partially populated draft editable. Manual completion must remain possible. If all extraction engines fail, preserve the original and let the user enter fields rather than silently output guessed values.

## 6. Data model and routing
| Table | Responsibility |
|---|---|
| profiles | User profile / account relation |
| master_documents | Document UUID, owner, type, language, status, latest revision |
| document_drafts | Optional synchronized pending JSONB; drafts are never verified records |
| verified_documents | Approved immutable version JSONB, reviewer, timestamp |
| document_versions | Original OCR, translation, changes, provenance |
| document_files | Private paths and checksums |
| invoices / invoice_items | Typed verified finance fields, NUMERIC money |
| utility_bills | Verified utility records |
| bank_transactions | Verified statement records |
| medical_bills | Verified medical billing records with restricted access |
| processing_jobs / checkpoints | Job stages, attempts, lease, errors and timestamps |
| sync_outbox | Idempotent pending synchronization |
| ai_provider_usage | Quota counters, reset/cooldown and provider metadata |
| document_chunks / document_embeddings | Approved chunks, vector, embedding model/version |
| audit_logs | Editing and approval audit trail |

A trusted server-side allowlist maps document category to the correct table/schema, never a model-generated arbitrary table name. Unknown types use flexible JSONB. PostgreSQL contains the master registry, structured and dynamic records. Local SQLite drafts are retained until approved/safely synchronized. Raw images, enhanced images and PDFs reside in private storage; temporary local copies and drafts are not final records. Store only necessary information and support deletion/retention.

## 7. Approved JSON example
```json
{
  "document_id": "DOC-000001",
  "document_type": "gst_invoice",
  "source_language": "mr",
  "output_language": "en",
  "invoice_number": "INV-1025",
  "vendor_name": "Sharma Traders",
  "currency": "INR",
  "items": [
    {
      "description": "Cement",
      "quantity": 10,
      "unit_price": "400.00",
      "amount": "4000.00"
    }
  ],
  "subtotal": "4000.00",
  "tax": "720.00",
  "total": "4720.00",
  "custom_fields": {"payment_method": "UPI"},
  "verification": {"status": "approved", "revision": 2}
}
```
Unknown fields remain null or explicitly marked unavailable. Preserve OCR source spans, edits and original translations in separate records. Use numeric/decimal arithmetic, not floating point for money.

## 8. User interface
- Login/register, dashboard, scan/upload, enhancement preview.
- Processing progress with recoverable status, not a fake progress percentage.
- Original image beside editable fields, table rows, missing-field button, translation editor and validation warnings.
- Local draft save and explicit Approve and Save.
- Document list/details, PDF preview, JSON/Excel/CSV exports.
- Hybrid search, related documents, document chatbot with source references.
- Settings: offline/consent controls, model download preferences, storage and backup.
- Brand: SmartExtract AI. Original app emblem: abstract document fold, scanning brackets and verification check integrated into one distinctive mark. Use navy and teal, high contrast, readable at launcher-icon size. Put generated master icon in mobile_app/assets/branding/app_logo.png; create platform launcher assets from it. Do not claim trademark clearance without a separate search.

## 9. Full project file structure
```text
SmartExtractAI/
├── README.md
├── render.yaml
├── .gitignore
├── docs/
│   ├── architecture.md
│   ├── api-contract.md
│   ├── ai-model-registry.md
│   └── privacy-and-recovery.md
├── mobile_app/
│   ├── android/
│   ├── ios/
│   ├── assets/
│   │   ├── branding/app_logo.png
│   │   ├── fonts/
│   │   └── model_manifest.json
│   ├── pubspec.yaml
│   ├── lib/
│   │   ├── main.dart
│   │   ├── app/
│   │   │   ├── app.dart
│   │   │   ├── router.dart
│   │   │   └── theme.dart
│   │   ├── core/
│   │   │   ├── config/
│   │   │   ├── network/
│   │   │   ├── sqlite/
│   │   │   ├── security/
│   │   │   └── utils/
│   │   ├── models/
│   │   │   ├── document.dart
│   │   │   ├── draft.dart
│   │   │   ├── document_field.dart
│   │   │   └── processing_job.dart
│   │   ├── services/
│   │   │   ├── scanner_service.dart
│   │   │   ├── image_quality_service.dart
│   │   │   ├── image_enhancement_service.dart
│   │   │   ├── ocr_service.dart
│   │   │   ├── tesseract_service.dart
│   │   │   ├── translation_service.dart
│   │   │   ├── language_detection_service.dart
│   │   │   ├── local_ai_service.dart
│   │   │   ├── model_download_service.dart
│   │   │   ├── cloud_ai_service.dart
│   │   │   ├── draft_service.dart
│   │   │   ├── validation_service.dart
│   │   │   ├── checkpoint_service.dart
│   │   │   ├── sync_service.dart
│   │   │   ├── pdf_service.dart
│   │   │   └── export_service.dart
│   │   ├── features/
│   │   │   ├── auth/
│   │   │   ├── dashboard/
│   │   │   ├── scanner/
│   │   │   ├── processing/
│   │   │   ├── editor/
│   │   │   ├── documents/
│   │   │   ├── exports/
│   │   │   ├── search/
│   │   │   ├── chatbot/
│   │   │   ├── reports/
│   │   │   └── settings/
│   │   └── widgets/
│   │       ├── document_card.dart
│   │       ├── editable_field.dart
│   │       ├── invoice_items_editor.dart
│   │       ├── image_comparison.dart
│   │       └── processing_progress.dart
│   ├── test/
│   └── integration_test/
├── backend/
│   ├── app/
│   │   ├── main.py
│   │   ├── config.py
│   │   ├── dependencies.py
│   │   ├── api/v1/
│   │   │   ├── health.py
│   │   │   ├── extraction.py
│   │   │   ├── translation.py
│   │   │   ├── documents.py
│   │   │   ├── verification.py
│   │   │   ├── jobs.py
│   │   │   ├── search.py
│   │   │   ├── chatbot.py
│   │   │   └── reports.py
│   │   ├── ai/
│   │   │   ├── router.py
│   │   │   ├── model_registry.py
│   │   │   ├── model_discovery.py
│   │   │   ├── quota_manager.py
│   │   │   ├── circuit_breaker.py
│   │   │   ├── privacy_guard.py
│   │   │   ├── cost_guard.py
│   │   │   └── providers/
│   │   │       ├── base.py
│   │   │       ├── gemini.py
│   │   │       ├── groq.py
│   │   │       ├── cloudflare.py
│   │   │       ├── openrouter.py
│   │   │       ├── bhashini_optional.py
│   │   │       └── sarvam_trial_disabled.py
│   │   ├── processing/
│   │   │   ├── pipeline.py
│   │   │   ├── job_manager.py
│   │   │   ├── checkpoint.py
│   │   │   └── recovery.py
│   │   ├── services/
│   │   │   ├── classifier.py
│   │   │   ├── extractor.py
│   │   │   ├── translator.py
│   │   │   ├── validator.py
│   │   │   ├── duplicate_detector.py
│   │   │   ├── approval.py
│   │   │   └── storage.py
│   │   ├── schemas/
│   │   │   ├── documents.py
│   │   │   ├── invoices.py
│   │   │   └── responses.py
│   │   ├── database/
│   │   │   ├── connection.py
│   │   │   ├── routing.py
│   │   │   └── repositories/
│   │   ├── vector/
│   │   │   ├── embeddings.py
│   │   │   ├── chunker.py
│   │   │   ├── hybrid_search.py
│   │   │   └── rag.py
│   │   └── security/
│   │       ├── auth.py
│   │       ├── access_control.py
│   │       └── file_validation.py
│   ├── tests/
│   ├── requirements.txt
│   ├── .env.example
│   └── Dockerfile
├── supabase/
│   ├── config.toml
│   ├── migrations/
│   │   ├── 001_extensions.sql
│   │   ├── 002_documents_and_drafts.sql
│   │   ├── 003_verified_records.sql
│   │   ├── 004_jobs_checkpoints_outbox.sql
│   │   ├── 005_vectors_and_search.sql
│   │   ├── 006_usage_and_audit.sql
│   │   └── 007_rls_and_storage.sql
│   └── functions/
│       └── generate-embeddings/index.ts
├── sample_documents/
├── scripts/
└── .github/workflows/
    ├── flutter-ci.yml
    └── backend-ci.yml
```

## 10. API contract
- GET /api/v1/health
- POST /api/v1/extract (authorized image or minimized OCR data)
- POST /api/v1/translate
- POST /api/v1/documents/draft (optional cloud draft)
- PATCH /api/v1/documents/{id}/draft
- GET /api/v1/jobs/{id}
- POST /api/v1/jobs/{id}/resume
- POST /api/v1/documents/{id}/validate
- POST /api/v1/documents/{id}/approve (revision and idempotency key)
- GET /api/v1/documents
- GET /api/v1/documents/{id}
- POST /api/v1/search
- POST /api/v1/chat
- GET /api/v1/reports
- DELETE /api/v1/documents/{id}

All endpoints verify the Supabase user identity and resource ownership. API keys remain in Render environment variables; the Supabase service-role key never goes into Flutter. Use RLS and private storage buckets. Avoid logging sensitive OCR or prompts.

## 11. Deployment configuration
```yaml
services:
  - type: web
    name: smart-extract-ai
    runtime: python
    plan: free
    rootDir: backend
    buildCommand: pip install -r requirements.txt
    startCommand: uvicorn app.main:app --host 0.0.0.0 --port $PORT
    healthCheckPath: /api/v1/health
```

Required environment variables: SUPABASE_URL, DATABASE_URL, SUPABASE_SERVICE_ROLE_KEY (server only), GEMINI_API_KEY, GROQ_API_KEY, OPENROUTER_API_KEY, CLOUDFLARE_API_TOKEN, CLOUDFLARE_ACCOUNT_ID. Optional Indian provider credentials only after free and usage terms verified.

Policy flags: FREE_ONLY=true, ALLOW_PAID_MODELS=false, ALLOW_CLOUD_DOCUMENTS=false, BHASHINI_ENABLED=false, SARVAM_TRIAL_ENABLED=false, REQUIRE_MANUAL_APPROVAL=true, EMBEDDING_MODEL=gte-small, AUTO_FAILOVER=true.

## 12. Cost and limitations
Target: ₹0/month for a small deployment within Render, Supabase and eligible AI provider free tiers. Supabase offers 500 MB database storage and 1 GB file storage on its free tier, with inactivity pausing. Render free web services sleep after inactivity and have an ephemeral filesystem. Avoid Render local data persistence and do not assume continuous background work. Google Play publication has a separate $25 one-time registration fee; APK distribution can be free within distribution platform limits.

## 13. Development and acceptance
1. Implement offline scanner, image quality checks, OCR, local draft and English translation.
2. Implement editor, dynamic JSON fields, validation and approval.
3. Integrate Supabase Auth, PostgreSQL, Storage and sync.
4. Implement one FastAPI backend and capability-aware AI router, test quota failures.
5. Generate PDF/JSON/Excel; add database routing.
6. Add vector search as independent nonblocking indexing stage.
7. Add optional Indian AI models only after license, size and device tests.
8. Test clean and blurred bills, Marathi/Hindi/English and more scripts, multipage files, missing fields, decimal totals, duplicate approval, privacy, interrupted jobs, model quota exhaustion and offline synchronization.

Acceptance criteria: user can review/edit any field, add missing data, approve once, see saved JSON and PDF; no final record exists before approval; duplicate retries do not create duplicate records; cloud outages preserve drafts; vector failure cannot block saving; no paid AI endpoint is called.

## 14. Official reference links
- Render free limits: https://render.com/docs/free
- Supabase free plan: https://supabase.com/pricing
- pgvector: https://supabase.com/docs/guides/database/extensions/pgvector
- Supabase embeddings: https://supabase.com/docs/guides/ai/quickstarts/generate-text-embeddings
- ML Kit OCR: https://developers.google.com/ml-kit/vision/text-recognition/v2
- ML Kit Translation: https://developers.google.com/ml-kit/language/translation
- Gemini rates: https://ai.google.dev/gemini-api/docs/rate-limits
- Groq vision: https://console.groq.com/docs/vision
- OpenRouter free models: https://openrouter.ai/collections/free-models/
- Cloudflare Workers AI free allocation: https://developers.cloudflare.com/workers-ai/platform/pricing/
- IndicTrans2: https://github.com/AI4Bharat/IndicTrans2
- IndicOCR: https://huggingface.co/bodhan-ai/indic-ocr
- Sarvam pricing: https://docs.sarvam.ai/doc-ai/resources/pricing

This is an implementation specification, not a running codebase. Model availability, licenses and free quotas must be rechecked before release.
