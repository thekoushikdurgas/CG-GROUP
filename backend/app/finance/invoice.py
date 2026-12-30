"""Private English invoice preview from an immutable, authorized billing snapshot."""
from datetime import datetime, timedelta, timezone
from io import BytesIO

from reportlab.lib.pagesizes import A4
from reportlab.pdfgen.canvas import Canvas

from . import paise


def inr(value: int) -> str:
    whole, part = divmod(paise(value, 0), 100)
    return f"INR {whole:,}.{part:02d}"


def preview(number: str, customer: str, issued_at: datetime, items: list[tuple[str, int]],
            total_paise: int, status: str) -> bytes:
    if not 1 <= len(items) <= 100 or sum(paise(v, 0) for _, v in items) != paise(total_paise):
        raise ValueError("Invoice does not reconcile")
    if issued_at.utcoffset() is None or status not in {"Unpaid", "Partial", "Paid"}:
        raise ValueError("Invalid invoice snapshot")
    stamp = issued_at.astimezone(timezone(timedelta(hours=5, minutes=30))).strftime("%d %b %Y %H:%M IST")
    output = BytesIO()
    pdf = Canvas(output, pagesize=A4, invariant=True)
    pdf.setTitle("CG Transports invoice preview")

    def label(x, y, text, size=11, width=340, bold=False):
        font = "Helvetica-Bold" if bold else "Helvetica"
        if not text.strip() or not text.isascii() or not text.isprintable() or pdf.stringWidth(text, font, size) > width:
            raise ValueError("Unsupported label for English preview")
        pdf.setFont(font, size)
        pdf.drawString(x, y, text)

    for start in range(0, len(items), 20):
        pdf.setFillColorRGB(0.07, 0.07, 0.07)
        pdf.rect(0, 750, A4[0], 92, fill=1, stroke=0)
        pdf.setFillColorRGB(0.83, 0.69, 0.22)
        label(40, 784, "CG TRANSPORTS", 19, bold=True)
        pdf.setFillColorRGB(1, 1, 1)
        label(408, 785, "INVOICE PREVIEW", 12, bold=True)
        pdf.setFillColorRGB(0.09, 0.09, 0.09)
        label(40, 706, number, 16, bold=True)
        label(408, 706, stamp, 10)
        label(40, 675, customer, 12)
        label(408, 675, status, 11, bold=True)
        label(40, 631, "Description", bold=True)
        pdf.drawRightString(555, 631, "Amount")
        pdf.setStrokeColorRGB(0.83, 0.69, 0.22)
        pdf.line(40, 620, 555, 620)
        for index, (description, amount) in enumerate(items[start:start + 20]):
            y = 597 - index * 24
            label(40, y, description)
            pdf.drawRightString(555, y, inr(amount))
        if start + 20 >= len(items):
            pdf.line(40, 119, 555, 119)
            label(40, 93, "Invoice total", 13, bold=True)
            pdf.drawRightString(555, 93, inr(total_paise))
        label(40, 44, "Local preview only. Not a tax invoice.", 10)
        pdf.drawRightString(555, 44, f"Page {start // 20 + 1} of {(len(items) + 19) // 20}")
        pdf.showPage()
    pdf.save()
    return output.getvalue()
