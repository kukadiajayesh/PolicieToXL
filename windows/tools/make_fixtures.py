"""Golden outputs from the Python app, for the C# port's parity tests.

Run from the repo root with the old app's venv:
    .venv/bin/python windows/tools/make_fixtures.py

Writes windows/tests/PdfXl.Core.Tests/Fixtures/python.json. Delete this script
together with the Python sources once the port is signed off.
"""
from __future__ import annotations

import glob
import json
import os
import re
import sys

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
sys.path.insert(0, ROOT)
os.chdir(ROOT)

import pdfplumber  # noqa: E402

import extract_policies as ep  # noqa: E402

OUT = os.path.join(ROOT, "windows", "tests", "PdfXl.Core.Tests", "Fixtures", "python.json")


def pick_targets(path: str) -> dict:
    """A few printed lines per document, used as stand-in field values."""
    targets = {}
    with pdfplumber.open(path) as pdf:
        for pno, page in enumerate(pdf.pages[:2]):
            # Upright text only: pdfplumber reads vertical margin text reversed,
            # which no real field value would ever match.
            upright = page.filter(lambda o: o.get("object_type") != "char" or o.get("upright", True))
            lines = [ln.strip() for ln in (upright.extract_text() or "").splitlines()]
            lines = [ln for ln in lines if 8 <= len(ep._norm_token(ln)) <= 40]
            for ln in lines[1:: max(1, len(lines) // 3)][:3]:
                targets[f"p{pno}-{len(targets)}"] = ln
    return targets


def documents() -> list[dict]:
    pdfs = sorted(glob.glob("PDFs/Insurance/*.pdf") + glob.glob("PDFs/Insurance/*.PDF"))[:10]
    pdfs += sorted(glob.glob("PDFs/Vehical Fitness/*.pdf"))[:4]
    out = []
    for path in pdfs:
        text, pages_words = ep.read_document(path)
        targets = pick_targets(path)
        out.append({
            "path": path.replace(os.sep, "/"),
            "text_chars": len(text.strip()),
            "text_poor": ep._is_text_poor(text),
            "pages": len(pages_words),
            "words_per_page": [len(w) for w in pages_words],
            "targets": targets,
            "locations": ep.locate_fields(path, targets, pages_words=pages_words),
        })
    return out


LLM_CASES = [
    '{"Party Name": "  A B C  ", "Premium": 12345}',
    '```json\n{"Policy No.": "P 12 34", "NCB (applied this yr)": "25%"}\n```',
    'Sure! Here it is: {"Document Type": "Vehicle Fitness", "Vehicle No": "GJ03AB1234"} hope that helps',
    '[1, 2, 3]',
    '"just a string"',
    'not json at all',
    '',
    '{"Premium": 12.5, "Reg Number": null, "Date": true, "Start Date": false}',
    '{"Party Name": "x", "Party Name": "y"}',
    '{"broken": ',
]

MODEL_LISTS = [
    ["gemini-2.5-flash", "gemini-2.5-pro", "gemini-3-flash-preview", "gemini-2.5-flash-lite"],
    ["gemini-3-pro-preview", "gemini-3-flash-preview", "gemini-2.5-flash"],
    ["gemini-3.1-flash", "gemini-3.1-flash-001", "gemini-3.1-pro"],
    ["gemini-flash-latest", "gemini-pro-latest"],
    ["gemini-pro-latest", "gemini-exp-1206"],
    ["gemma-3-27b-it"],
    [],
]

USABLE = [
    "gemini-2.5-flash", "gemini-2.0-flash", "gemini-1.5-pro", "gemini-flash-latest",
    "gemini-2.5-flash-preview-tts", "gemini-2.5-flash-image", "gemini-3-pro-preview",
    "gemini-robotics-er-1.5-preview", "gemini-2.5-computer-use-preview", "gemini-10-flash",
]

RATE_LIMIT = {
    "error": {
        "code": 429,
        "details": [
            {"@type": "type.googleapis.com/google.rpc.QuotaFailure", "violations": [
                {"quotaMetric": "generativelanguage.googleapis.com/generate_content_free_tier_requests",
                 "quotaId": "GenerateRequestsPerDayPerProjectPerModel-FreeTier",
                 "quotaDimensions": {"location": "global", "model": "gemini-2.5-pro"}, "quotaValue": "50"},
                {"quotaMetric": "generativelanguage.googleapis.com/generate_content_free_tier_input_token_count",
                 "quotaId": "GenerateContentInputTokensPerModelPerMinute-FreeTier", "quotaValue": "250000"},
            ]},
            {"@type": "type.googleapis.com/google.rpc.RetryInfo", "retryDelay": "17s"},
        ],
    }
}


def main() -> None:
    import gemini_usage

    data = {
        "documents": documents(),
        "llm_json": [
            {"raw": raw, "parsed": ep._parse_llm_json(raw), "normalized": ep._normalize_llm_fields(ep._parse_llm_json(raw))}
            for raw in LLM_CASES
        ],
        "recommended": [{"names": names, "expected": ep._recommended_gemini(names)} for names in MODEL_LISTS],
        "usable": {n: ep._gemini_usable(n) for n in USABLE},
        "limit_kind": [
            {"quota_id": q, "metric": m, "expected": gemini_usage._limit_kind(q, m)}
            for q, m in [
                ("GenerateRequestsPerDayPerProjectPerModel-FreeTier", "x/requests"),
                ("GenerateContentInputTokensPerModelPerMinute-FreeTier", "x/input_token_count"),
                ("GenerateRequestsPerMinutePerProjectPerModel", ""),
                ("SomethingElse", "per_day_tokens"),
                ("Unknown", "metric"),
            ]
        ],
        "rate_limit_body": RATE_LIMIT,
    }
    with open(OUT, "w", encoding="utf-8") as f:
        json.dump(data, f, indent=1, ensure_ascii=False, default=str)
    print(f"wrote {OUT}: {len(data['documents'])} documents")


if __name__ == "__main__":
    main()
