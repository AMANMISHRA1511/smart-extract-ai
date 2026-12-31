import re
from decimal import Decimal
from .models import normalize, amount

MONEY=r"(?:(?:USD|INR|EUR|GBP|CAD|AUD|Rs\.?|US\$|[$₹€£])\s*)?[-+]?(?:\d{1,3}(?:,\d{3})+|\d+)(?:\.\d{1,3})?"
ID=r"[A-Z0-9][A-Z0-9./_-]*"
DATE=r"(?:\d{4}[-/]\d{1,2}[-/]\d{1,2}|\d{1,2}[-/.]\d{1,2}[-/.]\d{2,4}|\d{1,2}\s+[A-Za-z]{3,9}\s+\d{4}|[A-Za-z]{3,9}\s+\d{1,2},?\s+\d{4})"
BOUNDARY=r"(?=\s+(?:prepared\s+for|customer\s+code|booking\s+reference|bill\s+to|invoice\s+(?:no\.?|number)|date)\b|$)"
ROW=re.compile(r"^\s*(?P<description>[A-Za-z\u0900-\u097f][^\n]*?)\s*[|\t ]+\s*(?P<quantity>\d+(?:\.\d+)?)\s*[|\t ]+\s*(?P<unit_price>"+MONEY+r")\s*[|\t ]+\s*(?P<amount>"+MONEY+r")\s*\|?\s*$",re.I)
PARTIAL_ROW=re.compile(r"^\s*(?P<description>[A-Za-z\u0900-\u097f][^\n]*?)\s+[| ]*\s*(?P<quantity>\d+(?:\.\d+)?)\s+[| ]*\s*(?P<unit_price>"+MONEY+r")\s+(?P<unreadable>\S+)\s*\|?\s*$",re.I)
def extract_rules(text: str, language: str="auto") -> dict:
    """Extract evidence only; preserve the printed total and calculate separately."""
    fields={"document_type":"general_document","source_language":language,"output_language":"en"}
    lower=text.lower()
    if "gstin" in lower:fields["document_type"]="gst_invoice"
    elif "invoice" in lower or "चालान" in lower or "चलन" in lower:fields["document_type"]="invoice"
    elif "electricity" in lower or "water bill" in lower or "consumer no" in lower:fields["document_type"]="utility_bill"
    elif "hospital" in lower or "medical bill" in lower:fields["document_type"]="medical_bill"
    elif "bank statement" in lower:fields["document_type"]="bank_statement"
    elif "receipt" in lower:fields["document_type"]="receipt"
    def get(key,pattern,flags=re.I|re.M):
        m=re.search(pattern,text,flags)
        if m:fields[key]=m.group(1).strip(" \t|")
    get("invoice_number",r"\b(?:invoice|inv\.?|bill|receipt)\s*(?:no\.?|number|#|नंबर|क्रमांक)\s*[:#-]?\s*("+ID+r")")
    get("invoice_date",r"\b(?:invoice\s*date|bill\s*date|date|दिनांक|तारीख)\s*:?[\t ]*("+DATE+r")")
    get("vendor_name",r"^\s*(?:vendor|seller|supplier|company|merchant|विक्रेता|कंपनी)\s*[:\-]\s*([^\n]+)")
    get("customer_name",r"\b(?:prepared\s+for|bill\s+to|billed\s+to|customer\s+name|buyer)\s*:?[\t ]*([^\n]+?)"+BOUNDARY)
    get("customer_code",r"\b(?:customer\s+(?:code|id|no\.?))\s*[:#-]?\s*("+ID+r")")
    get("booking_reference",r"\b(?:booking\s+reference|order\s+(?:number|no\.?)|reference\s+no\.?)\s*[:#-]?\s*("+ID+r")")
    get("payment_terms",r"\b(?:payment\s+terms|terms\s+of\s+payment)\s*:?[\t ]*\n?[\t ]*(\d+\s*(?:days?|months?)|net\s*\d+|due\s+on\s+receipt)")
    get("gstin",r"\bGSTIN\s*[:\-]?\s*([0-9A-Z]{15})\b")
    labels={
      "subtotal":r"sub\s*total|taxable\s*(?:value|amount)|उप\s*कुल",
      "tax":r"total\s*tax|sales\s*tax|tax|GST|VAT|कर",
      "cgst":r"CGST","sgst":r"SGST","igst":r"IGST","discount":r"discount",
      "total":r"grand\s*total|invoice\s*total|total\s*amount|amount\s*(?:payable|due)|balance\s*due|total|कुल\s*राशि|एकूण\s*रक्कम",
    }
    for key,label in labels.items():
        # Only a numeric summary row, never a table header.
        candidates=list(re.finditer(r"(?im)^\s*(?:"+label+r")\s*[:\-]?\s*(?:\(?\d+(?:\.\d+)?\s*%\)?\s*)?("+MONEY+r")\s*\|?\s*$",text))
        if candidates:fields[key]=candidates[-1].group(1).strip()
    currency=re.search(r"\b(USD|INR|EUR|GBP|CAD|AUD|NZD|JPY|AED)\b",text,re.I)
    if currency:fields["currency"]=currency.group(1).upper()
    elif re.search(r"₹|\bRs\.",text,re.I):fields["currency"]="INR"
    elif "$" in text:fields["currency"]="USD"
    elif "€" in text:fields["currency"]="EUR"
    elif "£" in text:fields["currency"]="GBP"
    if "vendor_name" not in fields:
        lines=[s.strip() for s in text.splitlines() if s.strip()]
        start=next((i+1 for i,l in enumerate(lines) if re.fullmatch(r"(?:tax\s+)?invoice",l,re.I)),0)
        for s in lines[start:]:
            if 3<len(s)<100 and not s.endswith("?") and not re.search(r"invoice|receipt|bill|date|GSTIN|\d{4}|prepared for|customer|description|unit price|total|tax|^\W|[:|]",s,re.I):
                fields["vendor_name"]=s;break
    # Parse table rows only when a line-item heading is present. Do not parse random IDs as prices.
    table=False;rows={};incomplete=False
    for line in text.splitlines():
        if re.search(r"(?:description|item|product|particulars)\b.*(?:qty|quantity|unit\s*price|rate|price|amount|total)",line,re.I):
            table=True;continue
        if re.match(r"^\s*(?:sub\s*total|total|grand total|tax|payment terms|notes|address)\b",line,re.I):
            table=False;continue
        if not table:continue
        m=ROW.match(line) or PARTIAL_ROW.match(line)
        if not m:
            if re.search(r"\d.*[$₹€£]|[$₹€£].*\d",line):incomplete=True
            continue
        d=m.groupdict();q=Decimal(d["quantity"]);p=amount(d["unit_price"]);a=amount(d.get("amount"))
        if p is None:incomplete=True;continue
        desc=d["description"].strip(" |")
        # A missing decimal can be recovered only if the other printed cell proves it.
        price_evidence=re.sub(r"[^0-9.]", "", d["unit_price"])
        if "." not in price_evidence and a is not None and q>0:
            candidate=(Decimal(p)/100).quantize(Decimal(".01"))
            if abs(candidate*q-Decimal(a))<=Decimal(".01") and abs(Decimal(p)*q-Decimal(a))>Decimal(".01"):
                p=str(candidate);incomplete=True
        item={"description":desc,"quantity":str(q),"unit_price":p,"amount":a}
        if a is None:incomplete=True
        # Prefer a reading that satisfies the arithmetic over conflicting duplicate OCR rows.
        score=2 if a is not None and abs(q*Decimal(p)-Decimal(a))<=Decimal(".01") else 1 if a is not None else 0
        key=re.sub(r"\W+","",desc.lower())
        if key not in rows or score>rows[key][0]:rows[key]=(score,item)
    if rows:
        fields["items"]=[r[1] for r in rows.values()]
        if incomplete:fields["ocr_review_note"]="Some table cells could not be read reliably; compare all items to the original."
    elif re.search(r"(?:description|item|product|particulars)\b.*(?:qty|quantity|unit\s*price|rate|price|amount|total)",text,re.I):
        fields["ocr_review_note"]="Line-item table detected but not fully readable. Enter the missing rows manually."
    fields["raw_text"]=text
    return normalize(fields)
