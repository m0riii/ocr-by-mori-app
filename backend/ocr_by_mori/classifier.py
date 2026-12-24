"""Offline document-type classifier (v1.0.2).

100% local keyword/regex scoring on extracted ``page_text`` — no model
download, no network, no new dependency. It tags each indexed file with
one of five common Persian office document types so the archive can be
grouped, filtered and badged in the UI:

    electricity_bill  قبض برق
    utility_bill      قبض (آب، گاز، مخابرات، همراه اول / ایرانسل …)
    invoice           فاکتور
    contract          قرارداد
    bank_receipt      رسید بانکی / فیش واریزی

Callers store the returned code in ``files.doc_type``. A score below
``MIN_SCORE`` returns ``None`` ("no confident match"), so unrelated
documents stay untagged instead of being mislabelled.
"""

from __future__ import annotations

import re

DOC_TYPES: tuple[str, ...] = (
    "electricity_bill",
    "utility_bill",
    "invoice",
    "contract",
    "bank_receipt",
)

# Human labels (UI shows its own local chooser; these are handy for
# logs, tests and any non-Flutter caller).
LABELS_FA = {
    "electricity_bill": "قبض برق",
    "utility_bill": "قبض",
    "invoice": "فاکتور",
    "contract": "قرارداد",
    "bank_receipt": "رسید بانکی",
}
LABELS_EN = {
    "electricity_bill": "Electricity bill",
    "utility_bill": "Utility bill",
    "invoice": "Invoice",
    "contract": "Contract",
    "bank_receipt": "Bank receipt",
}

# Minimum weighted score to assign a tag.
MIN_SCORE = 3

# Arabic yeh/kaf + alef variants that OCR output mixes.
_NORM = str.maketrans(
    {
        "ي": "ی",
        "ك": "ک",
        "ة": "ه",
        "أ": "ا",
        "إ": "ا",
        "آ": "ا",
        "\u200c": " ",  # ZWNJ -> space so "شناسه‌قبض" still matches
        "\u00a0": " ",
    }
)


def normalize(text: str) -> str:
    text = (text or "").translate(_NORM)
    # Collapse whitespace so multi-word keywords match across line breaks.
    return re.sub(r"\s+", " ", text)


# (pattern, weight). Patterns are applied to the normalised, lower-cased
# text. Word boundaries are unnecessary for Persian; for Latin tokens
# (IR, IBAN) we add \b guards.
_RULES: dict[str, list[tuple[re.Pattern[str], int]]] = {
    "electricity_bill": [
        (re.compile(r"شناسه ?قبض"), 3),
        (re.compile(r"شناسه ?پرداخت"), 2),
        (re.compile(r"توزیع نیروی برق|برق منطقه"), 4),
        (re.compile(r"کیلو ?وات"), 3),
        (re.compile(r"مصرف برق|بهای برق|مبلغ برق"), 3),
        (re.compile(r"قبض برق|صورتحساب برق"), 4),
        (re.compile(r"توانیر|شرکت برق"), 3),
        (re.compile(r"رمز رایانه|دوره صورتحساب"), 1),
        (re.compile(r"مصرف دوره"), 1),
    ],
    "utility_bill": [
        (re.compile(r"ابفا|آبفا"), 4),
        (re.compile(r"قبض آب|شرکت آب و فاضلاب|آب و فاضلاب"), 4),
        (re.compile(r"شماره اشتراک آب"), 3),
        (re.compile(r"قبض گاز|شرکت گاز|گاز شهری"), 4),
        (re.compile(r"مخابرات|تلفن ثابت"), 2),
        (re.compile(r"همراه اول|ایرانسل|رایتل|شاتل|مبین نت"), 3),
        (re.compile(r"قبض"), 2),
        (re.compile(r"شماره اشتراک|دوره مصرف|کد پستی"), 1),
    ],
    "invoice": [
        (re.compile(r"شماره ?فاکتور"), 4),
        (re.compile(r"فاکتور رسمی|فاکتور فروش|فاکتور خرید|صورتحساب فروش"), 4),
        (re.compile(r"پیش ?فاکتور"), 4),
        (re.compile(r"فاکتور"), 3),
        (re.compile(r"جمع ?کل"), 3),
        (re.compile(r"مبلغ قابل پرداخت|قابل پرداخت"), 2),
        (re.compile(r"ارزش افزوده|مالیات بر ارزش افزوده"), 3),
        (re.compile(r"خریدار|فروشنده"), 2),
        (re.compile(r"شرح کالا|شرح خدمات|تعداد|فی"), 1),
        (re.compile(r"هزینه حمل|تخفیف|جمع ناخالص"), 1),
    ],
    "contract": [
        (re.compile(r"طرفین قرارداد"), 4),
        (re.compile(r"موضوع قرارداد"), 3),
        (re.compile(r"قرارداد"), 3),
        (re.compile(r"امضا ?ی?(?: طرفین)?"), 2),
        (re.compile(r"کارفرما|پیمانکار|مجری"), 2),
        (re.compile(r"ماده ?[0-9۰-۹]+|ماده [یکدوسهچهارپنج]+"), 1),
        (re.compile(r"تبصره"), 1),
        (re.compile(r"مدت قرارداد|فسخ قرارداد|تعهدات"), 2),
        (re.compile(r"نسخه ?[0-9۰-۹]+"), 1),
    ],
    "bank_receipt": [
        (re.compile(r"\bshaba\b|شبا"), 4),
        (re.compile(r"\bIR\s?\d{2}\s?[\d ]{16,30}"), 4),
        (re.compile(r"کارت ?به ?کارت"), 4),
        (re.compile(r"شماره پیگیری"), 3),
        (re.compile(r"صیاد|چکاوک"), 4),
        (re.compile(r"شماره چک|چک"), 1),
        (re.compile(r"بانک"), 1),
        (re.compile(r"انتقال وجه|واریز|برداشت"), 2),
        (re.compile(r"مانده|گردش حساب"), 1),
        (re.compile(r"پایا|ساتنا"), 2),
        (re.compile(r"رسید"), 2),
        (re.compile(r"شماره حساب|شماره کارت"), 2),
    ],
}

# When two types end on the same score, the more specific one wins
# (an electricity bill also matches the generic «قبض» utility rule).
_TIE_PRIORITY = ("electricity_bill", "invoice", "contract", "bank_receipt", "utility_bill")


def classify_scores(text: str) -> dict[str, int]:
    norm = normalize(text).lower()
    scores: dict[str, int] = {}
    for doc_type, rules in _RULES.items():
        total = 0
        for pattern, weight in rules:
            if pattern.search(norm):
                total += weight
        scores[doc_type] = total
    return scores


def classify_text(text: str) -> str | None:
    """Best document type for one block of text, or None."""
    scores = classify_scores(text)
    best_type: str | None = None
    best_score = 0
    for doc_type in _TIE_PRIORITY:
        score = scores.get(doc_type, 0)
        if score > best_score:
            best_type, best_score = doc_type, score
    if best_score < MIN_SCORE:
        return None
    return best_type


def classify_pages(page_texts: list[str], max_pages: int = 5, max_chars: int = 24000) -> str | None:
    """Classify a document from its page texts.

    Each of the first few non-empty pages is scored, then the document is
    classified from the combined text of those pages (capped so a huge
    book stays fast). Single page documents work identically.
    """
    chunks: list[str] = []
    size = 0
    for text in page_texts or []:
        text = (text or "").strip()
        if not text:
            continue
        chunks.append(text[: max(0, max_chars - size)])
        size += len(text)
        if len(chunks) >= max_pages or size >= max_chars:
            break
    if not chunks:
        return None
    return classify_text("\n".join(chunks))
