# Verification record

- Flutter 3.50.4 web release compiled successfully. Dart analysis had informational style
  warnings but no errors.
- Three Dart unit tests passed: invoice arithmetic, student pattern retrieval of a new value,
  and insufficient/opt-out examples not learning.
- FastAPI integration tests: see backend-test-results.txt.
- Browser preview: actual Tesseract.js image extraction from the bundled synthetic invoice;
  invoice INV-1025, GSTIN 27ABCDE1234F1Z5, subtotal 4000.00, tax 720.00 and total 4720.00
  correctly appeared. Added payment_method = Bank transfer manually, confirmed the review box,
  saved verified JSON to browser storage. Learning centre showed 1 approved example, 5 learned
  mappings and 1 retrievable layout. That preview exercised the pre-polish UI; final web build
  fixes selected navigation contrast and defaults learning consent off.
- Mocked provider test verifies HTTP 429 switch-over from Gemini to Groq; live provider keys,
  quota status and model availability were not verified.
- Supabase migration and Render configuration supplied; cloud deployment/SQL not exercised.
- Native Android bridge provided; no Android SDK or physical device here. iOS scaffold only.
- Optional neural fine-tuning script supplied, not executed.
- Accuracy claims are limited to these fixtures, not a broad benchmark.
