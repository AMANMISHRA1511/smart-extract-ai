import asyncio, json, os, tempfile, unittest, uuid
from pathlib import Path
from unittest.mock import patch
import httpx
from fastapi.testclient import TestClient
from app.main import app
from app.learning import train,decode,retrieve,preferred_variant
from app.ai_router import route,COOLDOWN,HEALTH

class Workflow(unittest.TestCase):

 def test_foobar_labs_gst_invoice_extraction(self):
  raw="""Invoice
Invoice# 004
Invoice Date JUN 19, 2019
Due Date JUN 28, 2019
Billed by
Foobar Labs
46, Raghuveer Dham Society
Bengaluru, Karnataka, India - 560054
GSTIN 29ABCED1234F2Z5
PAN ABCED1234F
Billed to
Wox Studio
305, 3rd Floor Orion mall, Bengaluru,
Karnataka, India - 560055
GSTIN 29VGCED1234K2Z6
PAN VGCED1234K
Place of Supply Karnataka
Country of Supply India
Item #/Item description HSN Qty. GST Taxable Amount SGST CGST Amount
1. Basic Web Development 02 10 9% ₹ 10,000.00 ₹900 ₹900 ₹11,800.00
2. Logo Design 06 1 9% ₹ 10,000.00 ₹900 ₹900 ₹11,800.00
3. Web Design 06 1 9% ₹ 10,000.00 ₹900 ₹900 ₹11,800.00
3. Full Stack Web development 06 1 9% ₹ 10,000.00 ₹900 ₹900 ₹11,800.00
Sub Total ₹40,000
Discount(10%) - ₹4000
Taxable Amount ₹36,000
CGST ₹3,240
SGST ₹3,240
Total ₹42,480
Invoice Total (in words) Forty-Two Thousand Four Hundred And Eighty Rupees Only
EarlyPay Discount ₹200
EarlyPay Amount ₹42,280"""
  response=self.client.post("/api/v1/extract",json={"text":raw,"language":"eng"})
  self.assertEqual(response.status_code,200,response.text)
  fields=response.json()["fields"]
  self.assertEqual(fields["invoice_number"],"004")
  self.assertEqual(fields["invoice_date"],"JUN 19, 2019")
  self.assertEqual(fields["due_date"],"JUN 28, 2019")
  self.assertEqual(fields["vendor_name"],"Foobar Labs")
  self.assertEqual(fields["customer_name"],"Wox Studio")
  self.assertEqual(fields["currency"],"INR")
  self.assertEqual(fields["subtotal"],"40000.00")
  self.assertEqual(fields["taxable_amount"],"36000.00")
  self.assertEqual(fields["discount"],"4000.00")
  self.assertEqual(fields["cgst"],"3240.00")
  self.assertEqual(fields["sgst"],"3240.00")
  self.assertEqual(fields["tax"],"6480.00")
  self.assertEqual(fields["total"],"42480.00")
  self.assertEqual(fields["calculated_grand_total"],"42480.00")
  self.assertEqual(len(fields["items"]),4)
  self.assertEqual(fields["items"][0]["quantity"],"10")
  self.assertEqual(fields["items"][0]["unit_price"],"1000.00")
  self.assertEqual(fields["items"][0]["amount"],"10000.00")
  self.assertEqual(fields["items"][0]["printed_amount"],"11800.00")
  self.assertEqual(fields["items"][0]["hsn_code"],"02")

 def setUp(self):
  self.temp=tempfile.TemporaryDirectory()
  self.env=patch.dict(os.environ,{"LOCAL_DB_PATH":self.temp.name+"/test.db","SUPABASE_URL":"","SUPABASE_SERVICE_ROLE_KEY":"","APP_ENV":"development","ALLOW_CLOUD_DOCUMENTS":"false"})
  self.env.start();self.client=TestClient(app)
 def tearDown(self):self.env.stop();self.temp.cleanup()
 def approve(self,n,code,learn=True):
  raw=f"Tax Invoice\nDispatch Ref: {code}\nVendor: Example Ltd\nInvoice No: INV-{n}\nTotal: INR 500.00"
  fields={"document_type":"gst_invoice","dispatch_number":code,"vendor_name":"Example Ltd","invoice_number":f"INV-{n}","total":"500.00"}
  d=self.client.post("/api/v1/documents/draft",json={"fields":fields,"raw_text":raw,"provider":"gemini","proposed_fields":{"dispatch_number":"wrong","vendor_name":"Example Ltd"}}).json()
  r=self.client.post(f"/api/v1/documents/{d['id']}/approve",json={"fields":fields,"raw_text":raw,"learn_pattern":learn,"quality_bucket":"normal","ocr_variant":"enhanced","confirm_review":True})
  self.assertEqual(r.status_code,200,r.text);return r.json()
 def test_real_ocr_review_export(self):
  p=Path(__file__).resolve().parents[2]/"mobile_app/assets/samples/invoice.png"
  r=self.client.post("/api/v1/ocr",files={"file":("invoice.png",p.read_bytes(),"image/png")},data={"language":"eng"})
  self.assertEqual(r.status_code,200,r.text);raw=r.json()["text"];self.assertIn("INV-1025",raw)
  e=self.client.post("/api/v1/extract",json={"text":raw,"language":"eng"}).json();f=e["fields"]
  self.assertEqual(f["total"],"4720.00");self.assertEqual(f["gstin"],"27ABCDE1234F1Z5")
  d=self.client.post("/api/v1/documents/draft",json={"fields":f,"raw_text":raw}).json();id=d["id"]
  self.assertEqual(self.client.get("/api/v1/documents").json(),[])
  self.assertEqual(self.client.post(f"/api/v1/documents/{id}/approve",json={"fields":f}).status_code,400)
  bad=dict(f,total="1");self.assertEqual(self.client.post(f"/api/v1/documents/{id}/approve",json={"fields":bad,"confirm_review":True}).status_code,422)
  f["payment_method"]="Bank transfer"
  body={"fields":f,"raw_text":raw,"confirm_review":True}
  self.assertEqual(self.client.post(f"/api/v1/documents/{id}/approve",json=body).status_code,200)
  self.assertEqual(self.client.post(f"/api/v1/documents/{id}/approve",json=body).status_code,200)
  self.assertEqual(len(self.client.get("/api/v1/documents").json()),1)
  self.assertEqual(self.client.get(f"/api/v1/documents/{id}/pdf").content[:5],b"%PDF-")
  self.assertEqual(len(self.client.post("/api/v1/search",json={"query":"Bank transfer"}).json()),1)
  self.assertEqual(self.client.get("/api/v1/reports").json()["totals_by_currency"]["INR"],"4720.00")
 def test_invoice_table_calculation_and_review(self):
  from app.extractor import extract_rules
  from app.models import validate, normalize
  raw="INVOICE\nAcme Stationery, Boston, MA\nDate 01/08/2026 Prepared for Example Academy\nInvoice No. A-42 Customer code: X-7\nDescription Qty Unit Price Total\nNotebooks 3 $12.50 $37.50\nPens 4 $315 $12.60\nTAX $5.01\nTOTAL $50.10"
  f=extract_rules(raw,"eng")
  self.assertEqual(f["invoice_number"],"A-42")
  self.assertEqual(f["invoice_date"],"01/08/2026")
  self.assertEqual(f["customer_name"],"Example Academy")
  self.assertEqual(f["currency"],"USD")
  self.assertEqual(len(f["items"]),2)
  self.assertEqual(f["items"][1]["unit_price"],"3.15")
  self.assertEqual(f["calculated_subtotal"],"50.10")
  self.assertEqual(f["total_quantity"],"7")
  self.assertEqual(f["tax_rate"],"10.00")
  self.assertEqual(f["calculated_grand_total"],"55.11")
  self.assertEqual(f["total"],"50.10")
  self.assertEqual(f["total_difference"],"5.01")
  self.assertTrue(validate(f))
  self.assertFalse(validate(normalize(dict(f,calculation_acknowledged=True))))
  f["items"][0]["quantity"]="4"
  self.assertEqual(normalize(f)["calculated_subtotal"],"62.60")
 def test_ocr_timeout_is_recoverable(self):
  from app.ocr import run_ocr
  from PIL import Image
  import subprocess
  with patch("app.ocr.subprocess.run",side_effect=subprocess.TimeoutExpired("tesseract",1)):
   self.assertEqual(run_ocr(Image.new("RGB",(16,16)),"eng"),("",0))

 def test_split_cell_ocr_table_is_reconstructed(self):
  from app.extractor import extract_rules
  raw="""INVOICE
Vendor: Dunder Mifflin, Scranton, PA
Invoice No. 908756701
Description Qty Unit Price Total
Copy Paper
30
$3.70
$111.00
Recycled paper
23
$33.95
$780.85
Watermarked paper
13
$52.45
$681.85
TAX $257.45
TOTAL $1831.15"""
  fields=extract_rules(raw,"eng")
  self.assertEqual([i["description"] for i in fields["items"]],["Copy Paper","Recycled paper","Watermarked paper"])
  self.assertEqual(fields["calculated_subtotal"],"1573.70")
  self.assertEqual(fields["total"],"1831.15")
  self.assertEqual(fields["calculated_grand_total"],"1831.15")

 def test_blurred_low_contrast(self):
  from PIL import Image,ImageFilter,ImageEnhance
  from io import BytesIO
  p=Path(__file__).resolve().parents[2]/"mobile_app/assets/samples/invoice.png"
  im=ImageEnhance.Contrast(Image.open(p).filter(ImageFilter.GaussianBlur(1.8))).enhance(.42)
  b=BytesIO();im.save(b,format="PNG")
  r=self.client.post("/api/v1/ocr",files={"file":("blur.png",b.getvalue(),"image/png")},data={"language":"eng"})
  self.assertEqual(r.status_code,200,r.text)
  e=self.client.post("/api/v1/extract",json={"text":r.json()["text"]}).json()
  self.assertEqual(e["fields"]["total"],"4720.00")
 def test_rag_student_learns_new_value_only(self):
  self.approve(1,"A-123");self.approve(2,"B-456")
  raw="Tax Invoice\nDispatch Ref: C-789\nVendor: Example Ltd\nInvoice No: INV-3"
  r=self.client.post("/api/v1/extract",json={"text":raw}).json()
  self.assertEqual(r["fields"]["dispatch_number"],"C-789");self.assertGreater(r["retrieved_templates"],0)
  self.assertEqual(r["learned_suggestions"][0]["field"],"dispatch_number")
  self.assertNotIn("A-123",json.dumps(r["fields"]))
  model=self.client.get("/api/v1/learning").json();self.assertEqual(model["approved_training_examples"],2)
  self.assertEqual(model["provider_quality"]["gemini"],{"accepted":2,"compared":4})
  self.assertEqual(preferred_variant(train(self.client.get("/api/v1/documents").json()),"normal"),"enhanced")
 def test_no_learning_without_consent(self):
  self.approve(1,"A-123",False);self.approve(2,"B-456",False)
  r=self.client.post("/api/v1/extract",json={"text":"Dispatch Ref: C-789"}).json()
  self.assertNotIn("dispatch_number",r["fields"])
 def test_quota_fallback(self):
  COOLDOWN.clear();HEALTH.clear()
  def handler(req):
   if "googleapis" in str(req.url):return httpx.Response(429,headers={"Retry-After":"60"})
   return httpx.Response(200,json={"choices":[{"message":{"content":'{"vendor_name":"Example","document_type":"invoice"}'}}]})
  factory=lambda **kwargs:httpx.AsyncClient(transport=httpx.MockTransport(handler),**kwargs)
  with patch.dict(os.environ,{"VERIFIED_FREE_PROVIDERS":"gemini,groq","ALLOW_CLOUD_DOCUMENTS":"true","GEMINI_API_KEY":"test","GEMINI_FREE_MODEL":"test-model","GROQ_API_KEY":"test","GROQ_FREE_MODEL":"test-model"}):
   f,p,trail=asyncio.run(route("Vendor: Example",allow_cloud=True,client_factory=factory))
   self.assertEqual(p,"groq");self.assertEqual(trail,["gemini: quota"]);self.assertEqual(HEALTH["gemini"]["quota"],1)
  COOLDOWN.clear();HEALTH.clear()
 def test_vendor_username_password_sessions(self):
  created=self.client.post("/api/v1/auth/register",json={"username":"small_vendor","password":"correct-horse-9"})
  self.assertEqual(created.status_code,200,created.text)
  token=created.json()["access_token"]
  self.assertTrue(token)
  identity=self.client.get("/api/v1/auth/me",headers={"Authorization":"Bearer "+token})
  self.assertEqual(identity.status_code,200,identity.text)
  self.assertEqual(identity.json()["username"],"small_vendor")
  self.assertEqual(self.client.get("/api/v1/documents",headers={"Authorization":"Bearer "+token}).status_code,200)
  duplicate=self.client.post("/api/v1/auth/register",json={"username":"small_vendor","password":"correct-horse-9"})
  self.assertEqual(duplicate.status_code,409)
  denied=self.client.post("/api/v1/auth/login",json={"username":"small_vendor","password":"wrong-password"})
  self.assertEqual(denied.status_code,401)
  login=self.client.post("/api/v1/auth/login",json={"username":"small_vendor","password":"correct-horse-9"})
  self.assertEqual(login.status_code,200,login.text)
  login_token=login.json()["access_token"]
  self.assertEqual(self.client.post("/api/v1/auth/logout",headers={"Authorization":"Bearer "+login_token}).status_code,200)
  self.assertEqual(self.client.get("/api/v1/documents",headers={"Authorization":"Bearer "+login_token}).status_code,401)

 def test_approval_conflict(self):
  d=self.approve(1,"AA");self.assertEqual(self.client.post(f"/api/v1/documents/{d['id']}/approve",json={"fields":{"document_type":"invoice","vendor_name":"Different"},"confirm_review":True}).status_code,409)
if __name__=="__main__":unittest.main()
