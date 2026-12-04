# GPU-box shootout — Indic-OCR v7 vs PaddleOCR-VL-1.6 vs Unlimited-OCR-2

Which model (if any) can read Bengali e-paper boxes well enough (**≥95% word
accuracy**) to turn them into semantic HTML instead of raster pictures?

## One-tap run

[![Open In Colab](https://colab.research.google.com/assets/colab-badge.svg)](https://colab.research.google.com/github/yesit6690000-crypto/recon-pipeline/blob/main/shootout/gpu-box-shootout.ipynb)

1. Open the link above.
2. **Runtime → Change runtime type → Hardware accelerator = T4 GPU** → Save.
3. Add your Hugging Face token as a Colab Secret named **HF_TOKEN** (left panel,
   key icon → Secrets). Needed only for the gated Indic-OCR repo — the token
   never leaves Colab.
4. **Runtime → Run all.** Takes ~15–25 min (about 10.5 GB of model weights +
   two environments).

Copy the comparison table + verdict from the last cell back to the chat.

## Files

| File | What it is | md5 |
|---|---|---|
| `gpu-box-shootout.ipynb` | The notebook (Run-All, no manual edits except the HF_TOKEN secret) | — |
| `weather_box.jpg` | Weather box crop, Prothom Alo 4 Dec 2026 p.2 (580×54) | `ac4f4bbe011b4968d78cc4aa8ba8caa5` |
| `weather_ground_truth.txt` | Its ground truth: 47 tokens + 3 icons | `8d442296524713fd4d7e5705bb134c19` |
| `box_p22_written_exam_table.png` | Written-exam table crop, Prothom Alo 4 Dec 2026 p.22 | `fe4fa126f93c36c733e7b1975dac7ece` |
| `table_ground_truth.txt` | Its ground truth: 29 tokens, 16 cells | `4856d8affa0023cc0d0fc34c2cd442fc` |
| `box_table_semantic.html` | Hand-built semantic `<table>` for the exam box — epubveri VALID, 1.41 KB vs 9.21 KB raster (6.5× smaller). The bar the models must clear. | `d482f967207527b3e14d6d24d8afd301` |

## Baselines to beat

- Unlimited-OCR-2 on VM CPU: 11/47 = **23.4%** (122.9 s/box).
- Tesseract `ben`: 7/29 = **24.1%** (exam table, 0/16 cells).

## Model notes (verified 2026-12-04)

- **Indic-OCR v7** (`bodhan-ai/indic-ocr`, pinned `cd50d301…`): gated repo,
  12 of 13 code files verified clean; `idp_contract.py` was unverified from the
  VM — the notebook re-greps the snapshot before running. No
  `trust_remote_code`.
- **PaddleOCR-VL-1.6** (`PaddlePaddle/PaddleOCR-VL-1.6`, pinned `132c45f5…`):
  spy-clean; `trust_remote_code=True` required (the card omits it).
- **Unlimited-OCR-2** (`baidu/Unlimited-OCR-2`, pinned `cb16b920…`): CAUTION —
  reachable `eval()` on model output at `modeling_unlimitedocr.py:120`; the
  notebook patches it to `ast.literal_eval` before running and uses
  `save_results=False`.

Full package report (models, pins, spy verdicts, scoring rules, what was
verified on the VM vs what only Colab can prove):
`~/workspace/documents/gpu-shootout/SHOOTOUT-PACKAGE-REPORT.md` (not in this repo).
