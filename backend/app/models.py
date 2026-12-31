from __future__ import annotations
from decimal import Decimal, InvalidOperation
from typing import Any
from pydantic import BaseModel, Field
import re

def amount(value: Any) -> str | None:
    if value is None or isinstance(value,bool): return None
    try:
        s = str(value).strip().replace(",", "").replace("₹", "").replace("INR", "").strip()
        d = Decimal(s)
        if not d.is_finite() or abs(d)>Decimal("999999999999.99"): return None
        return str(d.quantize(Decimal("0.01")))
    except (InvalidOperation, ValueError):
        return None

KNOWN_TYPES = {"gst_invoice","invoice","receipt","utility_bill","bank_statement","medical_bill","general_document"}

def normalize(fields: dict[str, Any]) -> dict[str, Any]:
    clone = dict(fields)
    if clone.get("document_type") not in KNOWN_TYPES: clone["document_type"] = "general_document"
    for key in ("subtotal","tax","cgst","sgst","igst","discount","total","total_amount"):
        if key in clone and clone[key] not in (None,""):
            a=amount(clone[key])
            if a is not None: clone[key]=a
    return clone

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
            if abs(Decimal(a)+Decimal(tax)-Decimal(amount(fields.get("discount")) or "0")-Decimal(t))>Decimal(".01"):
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
                    if q is not None and p is not None and total is not None and abs(Decimal(str(q))*Decimal(p)-Decimal(total))>Decimal(".01"):
                        errors.append(f"Item {i+1}: quantity × unit price does not match amount.")
                except InvalidOperation: errors.append(f"Item {i+1}: invalid quantity.")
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
