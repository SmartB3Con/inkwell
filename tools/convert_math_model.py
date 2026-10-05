"""
Converts the Texo / FormulaNet handwritten-maths-to-LaTeX model (alephpi/FormulaNet, AGPL-3.0)
from ONNX to Core ML so Inkwell can run it offline on the iPad's Neural Engine.

Runs on GitHub's macOS runners (see .github/workflows/convert-math-model.yml).
It also checks that Core ML gives the same LaTeX as the original ONNX model.

Output (build/MathModel):
  MathEncoder.mlmodelc   image [1,3,384,384] -> hidden states
  MathDecoder.mlmodelc   token ids [1,MAX_LEN] + hidden states -> logits [1,MAX_LEN,vocab]
  vocab.json             id -> token (WordLevel, tokens joined with spaces)
  math_model.json        preprocessing + decoding constants for the app
"""

import json
import os
import shutil
import subprocess
import sys

import numpy as np
import onnx
import onnxruntime as ort
import torch
import coremltools as ct
from huggingface_hub import hf_hub_download
from onnx2torch import convert
from PIL import Image

REPO = "alephpi/FormulaNet"
OUT = os.path.join("build", "MathModel")
SIZE = 384
MEAN = 0.7931
STD = 0.1738
MAX_LEN = int(os.environ.get("MATH_MAX_LEN", "200"))


def fetch(name):
    return hf_hub_download(REPO, name)


def alias_missing_converters(model):
    """onnx2torch has no converter for some newest op versions (e.g. Pad-18). For those, reuse the
    newest older converter. The numeric comparison against ONNX Runtime below catches any mismatch."""
    from onnx2torch.node_converters.registry import _CONVERTER_REGISTRY, OperationDescription

    opset = {imp.domain or "": imp.version for imp in model.opset_import}
    for node in model.graph.node:
        domain = node.domain or ""
        try:
            since = onnx.defs.get_schema(node.op_type, opset.get(domain, 18), domain).since_version
        except Exception:  # noqa: BLE001
            continue
        key = OperationDescription(domain=domain, operation_type=node.op_type, version=since)
        if key in _CONVERTER_REGISTRY:
            continue
        older = sorted(
            (k for k in _CONVERTER_REGISTRY if k.operation_type == node.op_type and k.domain == domain and k.version < since),
            key=lambda k: k.version,
        )
        if older:
            _CONVERTER_REGISTRY[key] = _CONVERTER_REGISTRY[older[-1]]
            print(f"   using {node.op_type}-{older[-1].version} converter for {node.op_type}-{since}")
    return model


def downgrade(model, path):
    return alias_missing_converters(model)


def register_missing_coreml_ops():
    """onnx2torch emits torch.less / greater / ... which coremltools doesn't map yet."""
    from coremltools.converters.mil import Builder as mb
    from coremltools.converters.mil.frontend.torch.ops import _get_inputs
    from coremltools.converters.mil.frontend.torch.torch_op_registry import register_torch_op
    try:
        from coremltools.converters.mil.mil.ops.defs._utils import promote_input_dtypes
    except Exception:  # noqa: BLE001
        promote_input_dtypes = None

    def make(name, builder):
        def convert_op(context, node):
            x, y = _get_inputs(context, node, expected=2)
            if promote_input_dtypes is not None:
                x, y = promote_input_dtypes([x, y])
            context.add(builder(x=x, y=y, name=node.name))
        convert_op.__name__ = name
        try:
            register_torch_op(convert_op)
            print(f"   registered Core ML op: {name}")
        except Exception as error:  # noqa: BLE001
            print(f"   skip {name}: {error}")

    make("less", mb.less)
    make("less_equal", mb.less_equal)
    make("greater", mb.greater)
    make("greater_equal", mb.greater_equal)
    make("not_equal", mb.not_equal)


def describe(path):
    model = onnx.load(path)
    print(f"== {os.path.basename(path)}")
    for i in model.graph.input:
        dims = [d.dim_param or d.dim_value for d in i.type.tensor_type.shape.dim]
        print(f"   in  {i.name} {dims} type={i.type.tensor_type.elem_type}")
    for o in model.graph.output:
        dims = [d.dim_param or d.dim_value for d in o.type.tensor_type.shape.dim]
        print(f"   out {o.name} {dims}")
    return model


# ---------------------------------------------------------------- preprocessing (same as Texo-web)

def preprocess(img: Image.Image) -> np.ndarray:
    grey = np.asarray(img.convert("L"), dtype=np.float32)
    if (grey < 200).sum() >= (grey >= 200).sum():       # white ink on black
        grey = 255.0 - grey
    lo, hi = grey.min(), grey.max()
    if hi > lo:
        norm = (grey - lo) / (hi - lo) * 255.0
        ys, xs = np.where(norm < 200)
        if len(xs):
            grey = grey[ys.min():ys.max(), xs.min():xs.max()]
    h, w = grey.shape
    scale = SIZE / min(h, w)
    nw, nh = round(w * scale), round(h * scale)
    if nw > SIZE or nh > SIZE:
        r = min(SIZE / nw, SIZE / nh)
        nw, nh = round(nw * r), round(nh * r)
    nw, nh = max(nw, 1), max(nh, 1)
    resized = np.asarray(Image.fromarray(grey.astype(np.uint8)).resize((nw, nh), Image.BILINEAR), dtype=np.float32)
    canvas = np.zeros((SIZE, SIZE), dtype=np.float32)
    px, py = (SIZE - nw) // 2, (SIZE - nh) // 2
    canvas[py:py + nh, px:px + nw] = resized
    canvas = (canvas / 255.0 - MEAN) / STD
    return np.repeat(canvas[None, None, :, :], 3, axis=1).astype(np.float32)


def test_image() -> Image.Image:
    import matplotlib
    matplotlib.use("Agg")
    import matplotlib.pyplot as plt
    fig = plt.figure(figsize=(4, 1.2), dpi=100)
    fig.text(0.05, 0.3, r"$x^{2}+\frac{1}{2}=y$", fontsize=36)
    path = "/tmp/math_test.png"
    fig.savefig(path, facecolor="white")
    plt.close(fig)
    return Image.open(path).convert("RGB")


# ---------------------------------------------------------------- main

def main():
    os.makedirs(OUT, exist_ok=True)
    enc_path = fetch("onnx/encoder_model.onnx")
    dec_path = fetch("onnx/decoder_model.onnx")
    tok = json.load(open(fetch("tokenizer.json"), encoding="utf-8"))
    gen = json.load(open(fetch("generation_config.json"), encoding="utf-8"))
    start, eos, pad = gen["decoder_start_token_id"], gen["eos_token_id"], gen["pad_token_id"]

    enc_onnx = describe(enc_path)
    dec_onnx = describe(dec_path)
    dec_input_names = [i.name for i in dec_onnx.graph.input]

    vocab = {v: k for k, v in tok["model"]["vocab"].items()}
    special = {a["id"] for a in tok.get("added_tokens", []) if a.get("special")}

    def decode(ids):
        return " ".join(vocab.get(i, "") for i in ids if i not in special)

    pixel = preprocess(test_image())

    # ---- reference: ONNX Runtime greedy decoding
    enc_sess = ort.InferenceSession(enc_path)
    dec_sess = ort.InferenceSession(dec_path)
    hidden = enc_sess.run(None, {enc_sess.get_inputs()[0].name: pixel})[0]
    print("encoder hidden", hidden.shape)

    def dec_feeds(ids_np, hidden_np):
        feeds = {}
        for name in dec_input_names:
            if "input_ids" in name:
                feeds[name] = ids_np
            elif "attention_mask" in name:
                feeds[name] = np.ones((1, hidden_np.shape[1]), dtype=np.int64)
            else:
                feeds[name] = hidden_np
        return feeds

    ids = [start]
    for _ in range(MAX_LEN - 1):
        logits = dec_sess.run(None, dec_feeds(np.array([ids], dtype=np.int64), hidden))[0]
        nxt = int(logits[0, -1].argmax())
        ids.append(nxt)
        if nxt == eos:
            break
    reference = decode(ids)
    print("ONNX  :", reference)

    # ---- ONNX -> PyTorch -> Core ML
    enc_torch = convert(downgrade(enc_onnx, enc_path)).eval()
    dec_torch = convert(downgrade(dec_onnx, dec_path)).eval()

    # Sanity check the PyTorch versions before going further.
    with torch.no_grad():
        torch_hidden = enc_torch(torch.from_numpy(pixel))
        torch_hidden = torch_hidden[0] if isinstance(torch_hidden, (tuple, list)) else torch_hidden
        print("torch vs onnx encoder max diff:", float(np.abs(torch_hidden.numpy() - hidden).max()))

    class Decoder(torch.nn.Module):
        """Fixed-length decoder: ids are padded to MAX_LEN; causal attention means padding
        after the current position never changes the logits we read."""

        def __init__(self, inner):
            super().__init__()
            self.inner = inner

        def forward(self, input_ids, encoder_hidden_states):
            ids64 = input_ids.to(torch.int64)
            args = []
            for name in dec_input_names:
                if "input_ids" in name:
                    args.append(ids64)
                elif "attention_mask" in name:
                    args.append(torch.ones((1, encoder_hidden_states.shape[1]), dtype=torch.int64))
                else:
                    args.append(encoder_hidden_states)
            out = self.inner(*args)
            return out[0] if isinstance(out, (tuple, list)) else out

    decoder = Decoder(dec_torch).eval()
    with torch.no_grad():
        traced_enc = torch.jit.trace(enc_torch, torch.from_numpy(pixel))
        example_ids = torch.full((1, MAX_LEN), pad, dtype=torch.int32)
        example_ids[0, 0] = start
        traced_dec = torch.jit.trace(decoder, (example_ids, torch.from_numpy(hidden)))

    register_missing_coreml_ops()
    ml_enc = ct.convert(
        traced_enc,
        inputs=[ct.TensorType(name="pixel_values", shape=pixel.shape, dtype=np.float32)],
        outputs=[ct.TensorType(name="hidden")],
        convert_to="mlprogram",
        minimum_deployment_target=ct.target.iOS16,
        compute_precision=ct.precision.FLOAT16,
    )
    ml_dec = ct.convert(
        traced_dec,
        inputs=[
            ct.TensorType(name="input_ids", shape=(1, MAX_LEN), dtype=np.int32),
            ct.TensorType(name="encoder_hidden_states", shape=hidden.shape, dtype=np.float32),
        ],
        outputs=[ct.TensorType(name="logits")],
        convert_to="mlprogram",
        minimum_deployment_target=ct.target.iOS16,
        compute_precision=ct.precision.FLOAT32,   # small model; keep decoding exact
    )

    # ---- check Core ML against ONNX
    ml_hidden = ml_enc.predict({"pixel_values": pixel})["hidden"].astype(np.float32)
    ids = [start]
    for _ in range(MAX_LEN - 1):
        padded = np.full((1, MAX_LEN), pad, dtype=np.int32)
        padded[0, :len(ids)] = ids
        logits = ml_dec.predict({"input_ids": padded, "encoder_hidden_states": ml_hidden})["logits"]
        nxt = int(logits[0, len(ids) - 1].argmax())
        ids.append(nxt)
        if nxt == eos or len(ids) >= MAX_LEN:
            break
    coreml = decode(ids)
    print("CoreML:", coreml)
    print("MATCH" if coreml == reference else "MISMATCH")

    # ---- save + compile
    for name, model in (("MathEncoder", ml_enc), ("MathDecoder", ml_dec)):
        package = os.path.join(OUT, f"{name}.mlpackage")
        model.save(package)
        subprocess.run(["xcrun", "coremlcompiler", "compile", package, OUT], check=True)
        shutil.rmtree(package)

    with open(os.path.join(OUT, "vocab.json"), "w", encoding="utf-8") as f:
        json.dump([vocab.get(i, "") for i in range(max(vocab) + 1)], f, ensure_ascii=False)
    with open(os.path.join(OUT, "math_model.json"), "w", encoding="utf-8") as f:
        json.dump({
            "imageSize": SIZE, "mean": MEAN, "std": STD,
            "maxLength": MAX_LEN, "startToken": start, "endToken": eos, "padToken": pad,
            "specialTokens": sorted(special),
            "hiddenShape": list(hidden.shape),
            "reference": reference, "coreml": coreml,
        }, f, ensure_ascii=False, indent=2)

    subprocess.run(["du", "-sh", OUT], check=False)
    if coreml != reference:
        print("WARNING: Core ML output differs from ONNX (see above).", file=sys.stderr)


if __name__ == "__main__":
    main()
