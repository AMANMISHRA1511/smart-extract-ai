import re
from .models import normalize

def extract_rules(text: str, language: str="auto") -> dict:
    """Deterministic extraction; no invented values, numbers preserved."""
    fields={"document_type":"general_document","source_language":language,"output_language":"en"}
    lower=text.lower()
    if "gstin" in lower or "tax invoice" in lower: fields["document_type"]="gst_invoice"
    elif "invoice" in lower: fields["document_type"]="invoice"
    elif "electricity" in lower or "water bill" in lower or "consumer no" in lower: fields["document_type"]="utility_bill"
    elif "hospital" in lower or "medical bill" in lower: fields["document_type"]="medical_bill"
    elif "bank statement" in lower: fields["document_type"]="bank_statement"
    elif "receipt" in lower: fields["document_type"]="receipt"
    labels={
      "invoice_number":r"(?im)^\s*(?:invoice|bill|receipt)\s*(?:no\.?|number|#|नंबर|क्रमांक)\s*[:#-]?\s*([^\n]+)",
      "vendor_name":r"(?im)^\s*(?:vendor|seller|supplier|company|merchant|विक्रेता|कंपनी)\s*[:\-]\s*([^\n]+)",
      "invoice_date":r"(?im)^\s*(?:invoice\s*date|bill\s*date|date|दिनांक|तारीख)\s*[:\-]?\s*([^\n]+)",
      "gstin":r"(?i)\bGSTIN\s*[:\-]?\s*([0-9A-Z]{15})\b",
      "subtotal":r"(?im)^\s*(?:sub\s*total|taxable\s*(?:value|amount)|उपयोग|उप\s*कुल)\s*[:\-]?\s*(?:INR|Rs\.?|₹)?\s*([0-9,]+(?:\.[0-9]{1,2})?)",
      "tax":r"(?im)^\s*(?:total\s*tax|tax|GST|कर)\s*[:\-]?\s*(?:INR|Rs\.?|₹)?\s*([0-9,]+(?:\.[0-9]{1,2})?)",
      "cgst":r"(?im)^\s*CGST\s*[:\-]?\s*(?:INR|Rs\.?|₹)?\s*([0-9,]+(?:\.[0-9]{1,2})?)",
      "sgst":r"(?im)^\s*SGST\s*[:\-]?\s*(?:INR|Rs\.?|₹)?\s*([0-9,]+(?:\.[0-9]{1,2})?)",
      "igst":r"(?im)^\s*IGST\s*[:\-]?\s*(?:INR|Rs\.?|₹)?\s*([0-9,]+(?:\.[0-9]{1,2})?)",
      "discount":r"(?im)^\s*discount\s*[:\-]?\s*(?:INR|Rs\.?|₹)?\s*([0-9,]+(?:\.[0-9]{1,2})?)",
      "total":r"(?im)^\s*(?:grand\s*total|total\s*amount|amount\s*payable|total|कुल\s*राशि|एकूण\s*रक्कम)\s*[:\-]?\s*(?:INR|Rs\.?|₹)?\s*([0-9,]+(?:\.[0-9]{1,2})?)",
    }
    for key,pattern in labels.items():
        m=re.search(pattern,text)
        if m: fields[key]=m.group(1).strip()
    if re.search(r"(?:₹|\bINR\b|\bRs\.)",text,re.I): fields["currency"]="INR"
    if "vendor_name" not in fields:
        for line in text.splitlines():
            s=line.strip()
            if len(s)>3 and len(s)<100 and not re.search(r"invoice|receipt|bill|date|GSTIN|\d{4}",s,re.I):
                fields["vendor_name"]=s;break
    fields["raw_text"]=text
    return normalize(fields)
