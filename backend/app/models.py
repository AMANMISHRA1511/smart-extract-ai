from __future__ import annotations
from decimal import Decimal, InvalidOperation
from typing import Any
from pydantic import BaseModel, Field
import re

def amount(value: Any) -> str | None:
    if value is None or isinstance(value,bool): return None
    try:
        s = re.sub(r"(?i)(?:USD|INR|EUR|GBP|CAD|AUD|NZD|JPY|AED|Rs\.?|US\$|[$₹€£]|,|\s)", "", str(value)).strip()
        d = Decimal(s)
        if not d.is_finite() or abs(d)>Decimal("999999999999.99"): return None
        return str(d.quantize(Decimal("0.01")))
    except (InvalidOperation, ValueError):
        return None

KNOWN_TYPES = {"gst_invoice","invoice","receipt","utility_bill","bank_statement","medical_bill","general_document"}

def normalize(fields: dict[str, Any]) -> dict[str, Any]:
    clone = dict(fields)
    if clone.get("document_type") not in KNOWN_TYPES: clone["document_type"] = "general_document"
    for key in ("subtotal","taxable_amount","tax","cgst","sgst","igst","discount","total","total_amount"):
        if key in clone and clone[key] not in (None,""):
            a=amount(clone[key])
            if a is not None: clone[key]=a
    return recalculate(clone)

def recalculate(fields: dict[str,Any]) -> dict[str,Any]:
    """Derive totals from verified candidates without changing printed values."""
    f=dict(fields)
    for k in ("calculated_subtotal","calculated_grand_total","total_quantity","tax_rate","total_difference","calculation_warning"):
        f.pop(k,None)
    items=f.get("items")
    totals=[];quantities=[];warnings=[]
    if isinstance(items,list):
        clean=[]
        for i,item in enumerate(items):
            if not isinstance(item,dict):clean.append(item);continue
            item=dict(item);q=item.get("quantity");p=amount(item.get("unit_price"));a=amount(item.get("amount"));item.pop("calculated_amount",None)
            try:
                qty=Decimal(str(q))
                if not qty.is_finite() or qty<=0 or p is None:raise InvalidOperation
                calc=(qty*Decimal(p)).quantize(Decimal(".01"));item["calculated_amount"]=str(calc);totals.append(calc);quantities.append(qty)
                if a is None:warnings.append(f"Item {i+1}: printed amount missing; calculated from quantity and unit price.")
                elif abs(calc-Decimal(a))>Decimal(".01"):warnings.append(f"Item {i+1}: printed amount differs from quantity × unit price.")
            except (InvalidOperation,TypeError,ValueError):warnings.append(f"Item {i+1}: quantity or unit price needs review.")
            clean.append(item)
        f["items"]=clean
        if clean and len(totals)==len(clean):
            f["calculated_subtotal"]=str(sum(totals,Decimal(0)).quantize(Decimal(".01")))
            f["total_quantity"]=format(sum(quantities,Decimal(0)).normalize(),"f")
    printed_subtotal=amount(f.get("subtotal")); line_subtotal=amount(f.get("calculated_subtotal"))
    if printed_subtotal is not None and line_subtotal is not None and abs(Decimal(printed_subtotal)-Decimal(line_subtotal))>Decimal(".01"):
        warnings.append("Printed subtotal differs from the sum of calculated line items.")
    a=line_subtotal or printed_subtotal
    t=amount(f.get("total",f.get("total_amount")))
    tax=amount(f.get("tax"))
    if tax is None and any(f.get(k) not in (None,"") for k in ("cgst","sgst","igst")):tax=str(sum((Decimal(amount(f.get(k)) or "0") for k in ("cgst","sgst","igst")),Decimal(0)))
    discount=amount(f.get("discount"))
    if a is not None and tax is not None:
        da=Decimal(a);dt=Decimal(tax)
        calc=(da+dt-Decimal(discount or "0")).quantize(Decimal(".01"))
        f["calculated_grand_total"]=str(calc)
        if da>0:f["tax_rate"]=str((dt/da*100).quantize(Decimal(".01")))
        if t is not None:
            delta=(calc-Decimal(t)).quantize(Decimal(".01"))
            f["total_difference"]=str(delta)
            if abs(delta)>Decimal(".01"):warnings.append("Printed invoice total differs from calculated subtotal plus tax minus discount; verify tax treatment.")
    if warnings:f["calculation_warning"]=" ".join(warnings)
    return f

def validate(fields: dict[str, Any]) -> list[str]:
    errors=[]
    if not fields.get("document_type"): errors.append("Document type is required.")
    if not any(str(v or "").strip() for k,v in fields.items() if k not in {"document_type","source_language","output_language"}):
        errors.append("Add at least one document field.")
    for k in ("subtotal","tax","cgst","sgst","igst","discount","total","total_amount"):
        if fields.get(k) not in (None,"") and amount(fields[k]) is None:
            errors.append(f"Invalid amount: {k}")
    a=amount(fields.get("subtotal")); t=amount(fields.get("total",fields.get("total_amount")))
    if a is not None and t is not None:
        tax=amount(fields.get("tax"))
        if tax is None:
            tax=str(sum((Decimal(amount(fields.get(k)) or "0") for k in ("cgst","sgst","igst")),Decimal(0)))
        if any(fields.get(k) not in (None,"") for k in ("tax","cgst","sgst","igst","discount")):
            if abs(Decimal(a)+Decimal(tax)-Decimal(amount(fields.get("discount")) or "0")-Decimal(t))>Decimal(".01") and fields.get("calculation_acknowledged") is not True:
                errors.append("Subtotal, tax and discount do not match the total.")
    gst=fields.get("gstin")
    if gst and not re.fullmatch(r"[0-9]{2}[A-Z]{5}[0-9]{4}[A-Z][1-9A-Z]Z[0-9A-Z]", str(gst).upper().strip()):
        errors.append("GSTIN format is invalid.")
    items=fields.get("items")
    if items is not None:
        if not isinstance(items,list): errors.append("Items must be a list.")
        else:
            for i,item in enumerate(items):
                if not isinstance(item,dict): errors.append(f"Item {i+1} is invalid."); continue
                q=item.get("quantity"); p=amount(item.get("unit_price")); total=amount(item.get("amount"))
                try:
                    if q is not None and p is not None and total is not None and abs(Decimal(str(q))*Decimal(p)-Decimal(total))>Decimal(".01") and fields.get("calculation_acknowledged") is not True:
                        errors.append(f"Item {i+1}: quantity × unit price does not match amount.")
                except InvalidOperation: errors.append(f"Item {i+1}: invalid quantity.")
    if fields.get("calculation_warning") and fields.get("calculation_acknowledged") is not True and not errors:
        errors.append("Review and acknowledge the documented calculation discrepancy.")
    return errors

class ExtractRequest(BaseModel):
    text: str = Field(max_length=150000)
    language: str = "auto"
    allow_cloud: bool = False
    image_base64: str | None = Field(default=None,max_length=12000000)

class ApproveRequest(BaseModel):
    fields: dict[str, Any]
    raw_text: str = Field(default="",max_length=150000)
    revision: int = Field(default=1,ge=1)
    confirm_review: bool = False
    learn_pattern: bool = False
    quality_bucket: str | None = None
    ocr_variant: str | None = None

class DraftRequest(BaseModel):
    fields: dict[str,Any] = Field(default_factory=dict)
    raw_text: str = Field(default="",max_length=150000)
    stage: str = "PENDING_REVIEW"
    provider: str = "local_rules"
    proposed_fields: dict[str,Any] = Field(default_factory=dict)
    revision: int = Field(default=1,ge=1)
