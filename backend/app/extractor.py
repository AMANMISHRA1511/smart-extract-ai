import re
from decimal import Decimal
from .models import normalize, amount

MONEY=r"(?:(?:USD|INR|EUR|GBP|CAD|AUD|Rs\.?|US\$|[$₹€£])\s*)?[-+]?(?:\d{1,3}(?:,\d{3})+|\d+)(?:\.\d{1,3})?"
ID=r"[A-Z0-9][A-Z0-9./_-]*"
DATE=r"(?:\d{4}[-/]\d{1,2}[-/]\d{1,2}|\d{1,2}[-/.]\d{1,2}[-/.]\d{2,4}|\d{1,2}\s+[A-Za-z]{3,9}\s+\d{4}|[A-Za-z]{3,9}\s+\d{1,2},?\s+\d{4})"
BOUNDARY=r"(?=\s+(?:prepared\s+for|customer\s+code|booking\s+reference|bill\s+to|invoice\s+(?:no\.?|number)|date)\b|$)"
ROW=re.compile(r"^\s*(?P<description>[A-Za-z\u0900-\u097f][^\n]*?)\s*[|\t ]+\s*(?P<quantity>\d+(?:\.\d+)?)\s*[|\t ]+\s*(?P<unit_price>"+MONEY+r")\s*[|\t ]+\s*(?P<amount>"+MONEY+r")\s*\|?\s*$",re.I)
PARTIAL_ROW=re.compile(r"^\s*(?P<description>[A-Za-z\u0900-\u097f][^\n]*?)\s+[| ]*\s*(?P<quantity>\d+(?:\.\d+)?)\s+[| ]*\s*(?P<unit_price>"+MONEY+r")\s+(?P<unreadable>\S+)\s*\|?\s*$",re.I)
GST_ROW=re.compile(
    r"^\s*(?:\d{1,3}[.)]?\s+)?(?P<description>[A-Za-z\u0900-\u097f][^\n]*?)\s+"
    r"(?P<hsn>\d{2,8})\s+(?P<quantity>\d+(?:\.\d+)?)\s+"
    r"(?P<gst_rate>\d+(?:\.\d+)?\s*%)\s+(?P<taxable>"+MONEY+r")\s+"
    r"(?P<sgst>"+MONEY+r")\s+(?P<cgst>"+MONEY+r")\s+(?P<printed_amount>"+MONEY+r")\s*$",re.I)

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
    get("due_date",r"\bdue\s*date\s*:?[\t ]*("+DATE+r")")
    get("vendor_name",r"^\s*(?:vendor|seller|supplier|company|merchant|billed\s+by|विक्रेता|कंपनी)\s*[:\-]?\s*([^\n]+)",re.I|re.M)
    get("customer_name",r"\b(?:prepared\s+for|bill\s+to|billed\s+to|customer\s+name|buyer)\s*:?[\t ]*\n?[\t ]*([^\n]+?)"+BOUNDARY)
    for label,key in ((r"billed\s+by","vendor_name"),(r"billed\s+to","customer_name")):
        m=re.search(r"(?im)^\s*"+label+r"\s*:?\s*\n\s*([^\n]+)",text)
        if m:fields[key]=m.group(1).strip()

    get("customer_code",r"\b(?:customer\s+(?:code|id|no\.?))\s*[:#-]?\s*("+ID+r")")
    get("booking_reference",r"\b(?:booking\s+reference|order\s+(?:number|no\.?)|reference\s+no\.?)\s*[:#-]?\s*("+ID+r")")
    get("payment_terms",r"\b(?:payment\s+terms|terms\s+of\s+payment)\s*:?[\t ]*\n?[\t ]*(\d+\s*(?:days?|months?)|net\s*\d+|due\s+on\s+receipt)")
    get("gstin",r"\bGSTIN\s*[:\-]?\s*([0-9A-Z]{15})\b")
    labels={
      "subtotal":r"sub\s*total|subtotal|उप\s*कुल",
      "taxable_amount":r"taxable\s*(?:value|amount)",
      "tax":r"total\s*tax|sales\s*tax|tax|GST|VAT|कर",
      "cgst":r"CGST","sgst":r"SGST","igst":r"IGST","discount":r"discount",
      "total":r"grand\s*total|invoice\s*total|total\s*amount|amount\s*(?:payable|due)|balance\s*due|total|कुल\s*राशि|एकूण\s*रक्कम",
    }
    for key,label in labels.items():
        # Only a numeric summary row, never a table header.
        candidates=list(re.finditer(r"(?im)^\s*(?:"+label+r")\s*[:\-]?\s*(?:\(?\d+(?:\.\d+)?\s*%\)?\s*)?("+MONEY+r")\s*\|?\s*$",text))
        if candidates:fields[key]=candidates[-1].group(1).strip()
    discount=re.search(r"(?im)^\s*discount(?:\s*\([^)]*\))?\s*[:=]?\s*[-−]?\s*("+MONEY+r")\s*$",text)
    if discount:
        parsed=amount(discount.group(1))
        if parsed is not None:fields["discount"]=parsed
    if any(fields.get(k) for k in ("cgst","sgst","igst")) and not fields.get("tax"):
        fields["tax"]=str(sum((Decimal(amount(fields.get(k)) or "0") for k in ("cgst","sgst","igst")),Decimal("0")).quantize(Decimal(".01")))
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
    # Parse line items from both normal OCR rows and OCR output that puts each
    # table cell on its own line (common with narrow invoices and PDFs).
    table=False;rows={};incomplete=False
    pending_desc="";pending_nums=[]
    money_cell=re.compile(r"(?i)(?:USD|INR|EUR|GBP|CAD|AUD|NZD|JPY|AED|Rs\.?|US\$|[$₹€£])?\s*\(?[-+]?(?:\d{1,3}(?:,\d{3})+|\d+)(?:[.,]\d{1,3})?\)?")
    def add_row(desc,qv,pv,av=None,derived=False):
        nonlocal incomplete
        desc=desc.strip(" |:.-")
        try:
            q=Decimal(str(qv).replace(",",""))
            p=amount(pv);a=amount(av)
            if not desc or q<=0 or p is None:return False
            if derived and a is None:
                a=str((q*Decimal(p)).quantize(Decimal(".01")));incomplete=True
            # Repair a dropped decimal only when the printed extension proves it.
            price_evidence=re.sub(r"[^0-9.]", "", str(pv))
            if "." not in price_evidence and a is not None:
                candidate=(Decimal(p)/100).quantize(Decimal(".01"))
                if abs(candidate*q-Decimal(a))<=Decimal(".01") and abs(Decimal(p)*q-Decimal(a))>Decimal(".01"):
                    p=str(candidate);incomplete=True
            item={"description":desc,"quantity":str(q),"unit_price":p,"amount":a}
            if a is None:incomplete=True
            score=2 if a is not None and abs(q*Decimal(p)-Decimal(a))<=Decimal(".01") else 1 if a is not None else 0
            key=re.sub(r"\W+","",desc.lower())
            if key and (key not in rows or score>rows[key][0]):rows[key]=(score,item)
            return True
        except (ValueError,TypeError,ArithmeticError):return False
    for line in text.splitlines():
        if re.search(r"(?:description|item|product|particulars)\b.*(?:qty|quantity|unit\s*price|rate|price|amount|total)",line,re.I):
            table=True;pending_desc="";pending_nums=[];continue
        if re.match(r"^\s*(?:sub\s*total|total|grand total|tax|payment terms|notes|address)\b",line,re.I):
            table=False;pending_desc="";pending_nums=[];continue
        gst=GST_ROW.match(line)
        if gst:
            d=gst.groupdict()
            try:
                q=Decimal(d["quantity"])
                taxable=amount(d["taxable"])
                if q<=0 or taxable is None:raise ValueError("invalid GST row")
                unit=(Decimal(taxable)/q).quantize(Decimal(".01"))
                if add_row(d["description"],str(q),str(unit),taxable):
                    key=re.sub(r"\W+","",d["description"].lower())
                    item=rows[key][1]
                    item.update({
                        "hsn_code":d["hsn"],
                        "gst_rate":d["gst_rate"].replace(" ",""),
                        "taxable_amount":taxable,
                        "sgst":amount(d["sgst"]) or "",
                        "cgst":amount(d["cgst"]) or "",
                        "printed_amount":amount(d["printed_amount"]) or "",
                    })
                else:incomplete=True
            except (ValueError,TypeError,ArithmeticError):incomplete=True
            continue
        m=ROW.match(line) or PARTIAL_ROW.match(line)
        # OCR often drops table headers or currency symbols. A complete
        # quantity/price/amount row is still valid evidence on its own.
        if not table and m is None:continue
        if m:
            d=m.groupdict()
            if add_row(d["description"],d["quantity"],d["unit_price"],d.get("amount")):
                pending_desc="";pending_nums=[]
            else:incomplete=True
            continue
        # Find numeric cells and retain nonnumeric text as the item description.
        cells=[]
        for cell in money_cell.finditer(line):
            raw=cell.group(0).strip()
            if not re.search(r"\d",raw):continue
            cells.append((cell.start(),cell.end(),raw))
        letters=re.sub(r"[\W\d_]+","",line,flags=re.UNICODE)
        if letters and not cells:
            pending_desc=line.strip(" |:.-");pending_nums=[]
        elif letters and cells:
            desc=line[:cells[0][0]].strip(" |:.-")
            if not desc:desc=pending_desc
            vals=[c[2] for c in cells]
            if desc and len(vals)>=2:
                qv,pv=vals[0],vals[1]
                av=vals[2] if len(vals)>=3 else None
                if av is None:
                    try:av=str((Decimal(amount(qv))*Decimal(amount(pv))).quantize(Decimal(".01")));incomplete=True
                    except Exception:av=None
                if add_row(desc,qv,pv,av):pending_desc="";pending_nums=[]
                else:incomplete=True
            elif desc:
                pending_desc=desc;pending_nums=vals
            elif pending_desc:
                pending_nums.extend(vals)
        elif cells and pending_desc:
            pending_nums.extend(c[2] for c in cells)
            if len(pending_nums)>=3:
                if add_row(pending_desc,pending_nums[0],pending_nums[1],pending_nums[2]):
                    pending_desc="";pending_nums=[]
                else:
                    pending_nums=pending_nums[:3];incomplete=True
    if rows:
        fields["items"]=[r[1] for r in rows.values()]
        if incomplete:fields["ocr_review_note"]="Some table cells could not be read reliably; compare all items to the original."
    elif re.search(r"(?:description|item|product|particulars)\b.*(?:qty|quantity|unit\s*price|rate|price|amount|total)",text,re.I):
        fields["ocr_review_note"]="Line-item table detected but not fully readable. Enter the missing rows manually."
    fields["raw_text"]=text
    return normalize(fields)
