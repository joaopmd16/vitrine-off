#!/usr/bin/env python3
"""Makes VitrineBeat.mlmodelc, the model that hears a song's beats and bars for the stem mode (Shared/Sing/SGSingBeatModel.h).

    python3 scripts/beat-model.py out/VitrineBeat.mlmodelc

It is Beat This! (Francesco Foscarin, Jan Schlüter and Gerhard Widmer, ISMIR 2024, https://github.com/CPJKU/beat_this; the code
and the weights are MIT). No weights are kept in this repository: they are read from the ONNX export in
https://github.com/mosynthkey/beat_this_cpp (MIT) at a fixed commit, checked by their SHA-256, put into the authors' own network
and converted for Core ML with thirty seconds at a time and 8-bit weights. What comes out is compared with the ONNX export
before it is kept.

Needs a Mac with Xcode, and torch, coremltools, onnx, onnxruntime, einops and rotary-embedding-torch.
"""
import hashlib
import os
import shutil
import subprocess
import sys
import tempfile

import numpy as np

NETWORK = ("https://github.com/CPJKU/beat_this", "b95c8ab0c58c2d9fcfd40508ae8dffbc05ac4f5c")
WEIGHTS = ("https://github.com/mosynthkey/beat_this_cpp", "07ab790a9ec2eda8093d52d249e3ec4f0510ee72")
SHA256 = "c5c1466e08abdb03fdeb50668a06f244b787d564c212490482231a9cfbe9ccbd"
FRAMES, BANDS = 1500, 128


def fetch(source, into):
    url, commit = source
    subprocess.run(["git", "init", "-q", into], check=True)
    subprocess.run(["git", "-C", into, "fetch", "-q", "--depth", "1", url, commit], check=True)
    subprocess.run(["git", "-C", into, "checkout", "-q", "FETCH_HEAD"], check=True)


def network(folder, weights):
    """The authors' network with the export's weights: its matrices are named by the node that uses them."""
    import onnx
    from onnx import numpy_helper
    import torch
    sys.path.insert(0, folder)
    from beat_this.model.beat_tracker import BeatThis

    model = BeatThis().eval()
    graph = onnx.load(weights).graph
    values = {i.name: numpy_helper.to_array(i) for i in graph.initializer}
    modules, left = dict(model.named_modules()), {name for name, _ in model.named_parameters()}

    def module(node):
        # "/frontend/blocks/blocks.0/partial/ffF/net/net.1/MatMul": each step repeats the name of the one before it.
        path = []
        for step in node.name.split("/")[1:-1]:
            path = path[:-1] + [step] if path and step.startswith(path[-1] + ".") else path + [step]
        return ".".join(path)

    with torch.no_grad():
        for name, value in values.items():
            if name.startswith("onnx::"):
                continue
            slot = dict(model.named_parameters()).get(name)
            slot = dict(model.named_buffers()).get(name) if slot is None else slot
            slot.copy_(torch.from_numpy(value.copy()))
            left.discard(name)
        for node in graph.node:
            named = [i for i in node.input if i.startswith("onnx::") and i in values]
            if node.op_type == "MatMul" and named:
                where = module(node)
                modules[where].weight.copy_(torch.from_numpy(values[named[0]].T.copy()))
                left.discard(where + ".weight")
            elif node.op_type == "Conv" and named:
                # Its batch norm is folded in: the convolution has a bias, and the norm does nothing.
                where = module(node)
                parent, own = where.rsplit(".", 1)
                old = modules[where]
                new = torch.nn.Conv2d(old.in_channels, old.out_channels, old.kernel_size, old.stride, old.padding)
                new.weight.copy_(torch.from_numpy(values[named[0]].copy()))
                new.bias.copy_(torch.from_numpy(values[named[1]].copy()))
                setattr(modules[parent], own, new)
                norm = "bn2d" if hasattr(modules[parent], "bn2d") else "norm"
                setattr(modules[parent], norm, torch.nn.Identity())
                left = {name for name in left if not name.startswith((where, f"{parent}.{norm}"))}
    left = {name for name in left if "rotary" not in name}
    assert not left, f"no weights for {sorted(left)}"
    return model.eval()


def sounds():
    """A few made-up spectrograms, whole and followed by nothing, with beats in them."""
    random = np.random.default_rng(1)
    for beat, length in ((25, 1500), (31, 1500), (22, 300)):
        x = np.abs(random.normal(0.6, 0.3, (1, FRAMES, BANDS))).astype(np.float32)
        for at in range(3, FRAMES, beat):
            x[:, at:at + 3, :40 if (at // beat) % 4 == 0 else 90] += 2.5
        x[:, length:] = 0
        yield x


def compare(package, asked):
    import coremltools as ct
    model, given = ct.models.MLModel(package, compute_units=ct.ComputeUnit.CPU_ONLY), np.load(asked)
    for x, theirs in zip(given["x"], given["y"]):
        ours = model.predict({"spectrogram": x})
        ours = np.concatenate([ours["beat"].ravel(), ours["downbeat"].ravel()])
        off = np.abs(1 / (1 + np.exp(-theirs)) - 1 / (1 + np.exp(-ours)))
        print(f"beat model: Core ML is off the export by {off.max():.3f} at most, {off.mean():.4f} on average", flush=True)
        assert off.mean() < 0.02


def main():
    import coremltools as ct
    import coremltools.optimize.coreml as cto
    import onnxruntime
    import torch
    out = os.path.abspath(sys.argv[1])
    assert out.endswith(".mlmodelc")
    with tempfile.TemporaryDirectory() as room:
        code, export = os.path.join(room, "code"), os.path.join(room, "export")
        fetch(NETWORK, code)
        fetch(WEIGHTS, export)
        weights = os.path.join(export, "onnx", "beat_this.onnx")
        assert hashlib.sha256(open(weights, "rb").read()).hexdigest() == SHA256, "the weights are not the ones checked"

        class Both(torch.nn.Module):
            def __init__(self, inner):
                super().__init__()
                self.inner = inner

            def forward(self, spectrogram):
                heard = self.inner(spectrogram)
                return heard["beat"], heard["downbeat"]

        model = Both(network(code, weights)).eval()
        reference = onnxruntime.InferenceSession(weights, providers=["CPUExecutionProvider"])
        with torch.no_grad():
            for x in sounds():
                theirs = reference.run(None, {"input_spectrogram": x})
                ours = [y.numpy() for y in model(torch.from_numpy(x))]
                off = max(np.abs(a.ravel() - b.ravel()).max() for a, b in zip(theirs, ours))
                print(f"beat model: the network is off its export by {off:.4f} at most")
                assert off < 0.05
            traced = torch.jit.trace(model, torch.zeros(1, FRAMES, BANDS))
        converted = ct.convert(traced, inputs=[ct.TensorType(name="spectrogram", shape=(1, FRAMES, BANDS), dtype=np.float32)],
                               outputs=[ct.TensorType(name="beat", dtype=np.float32), ct.TensorType(name="downbeat", dtype=np.float32)],
                               minimum_deployment_target=ct.target.iOS16, compute_precision=ct.precision.FLOAT32,
                               compute_units=ct.ComputeUnit.CPU_ONLY)
        # The matrices alone: the tables the attention turns by have rows of nothing, which have no scale.
        each = cto.OpLinearQuantizerConfig(mode="linear_symmetric", weight_threshold=2048)
        converted = cto.linear_quantize_weights(converted, config=cto.OptimizationConfig(op_type_configs={"linear": each, "conv": each}))
        package, asked = os.path.join(room, "VitrineBeat.mlpackage"), os.path.join(room, "asked.npz")
        converted.author = "Foscarin, Schlüter, Widmer (Beat This!, MIT)"
        converted.save(package)
        xs = list(sounds())
        answers = [np.concatenate([y.ravel() for y in reference.run(None, {"input_spectrogram": x})]) for x in xs]
        np.savez(asked, x=np.stack(xs), y=np.stack(answers))
        # In a process with neither PyTorch nor ONNX Runtime in it, whose threads Core ML's can trip over.
        subprocess.run([sys.executable, os.path.abspath(__file__), "--compare", package, asked], check=True)
        subprocess.run(["xcrun", "coremlcompiler", "compile", package, room], check=True, stdout=subprocess.DEVNULL)
        shutil.rmtree(out, ignore_errors=True)
        os.makedirs(os.path.dirname(out), exist_ok=True)
        shutil.move(os.path.join(room, "VitrineBeat.mlmodelc"), out)
    size = sum(os.path.getsize(os.path.join(d, f)) for d, _, files in os.walk(out) for f in files)
    print(f"beat model: {out}, {size / 1e6:.1f} MB")


if __name__ == "__main__":
    compare(*sys.argv[2:4]) if sys.argv[1] == "--compare" else main()
