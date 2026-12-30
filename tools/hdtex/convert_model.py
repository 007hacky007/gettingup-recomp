"""convert_model.py <model.pth> <out>: Real-ESRGAN's compact models (SRVGGNetCompact, 4x) for the
ncnn runner, as <out>.param and <out>.bin. realesr-general-x4v3 is published only as a PyTorch file;
this reads it without PyTorch, taking nothing from the pickle but tensors.
"""
import collections
import pickle
import struct
import sys
import zipfile


Tensor = collections.namedtuple("Tensor", "storage offset size stride")


class Reader(pickle.Unpickler):
    def find_class(self, module, name):
        allowed = {
            ("torch._utils", "_rebuild_tensor_v2"): lambda st, off, size, stride, *_: Tensor(st, off, size, stride),
            ("collections", "OrderedDict"): collections.OrderedDict,
            ("torch", "FloatStorage"): "float32",
        }
        if (module, name) not in allowed:
            raise pickle.UnpicklingError(f"unexpected {module}.{name}")
        return allowed[module, name]

    def persistent_load(self, pid):  # ("storage", type, key, device, count)
        return pid[2]


def main(src, out):
    z = zipfile.ZipFile(src)
    root = z.namelist()[0].split("/")[0]
    net = Reader(z.open(f"{root}/data.pkl")).load()
    net = net.get("params", net)

    def raw(t):
        count = 1
        for n, step in zip(reversed(t.size), reversed(t.stride)):
            assert step == count or n == 1, "not contiguous"
            count *= n
        return z.read(f"{root}/data/{t.storage}")[t.offset * 4:(t.offset + count) * 4]

    layers, data, last = [], b"", "in1"
    for i in sorted({int(k.split(".")[1]) for k in net}):
        w = net[f"body.{i}.weight"]
        if len(w.size) == 4:
            n_out, n_in, k, _ = w.size
            layers.append(f"Convolution conv{i} 1 1 {last} b{i} 0={n_out} 1={k} 4=1 5=1 6={n_out * n_in * k * k}")
            data += struct.pack("<I", 0) + raw(w) + raw(net[f"body.{i}.bias"])  # 0: plain float32
        else:
            layers.append(f"PReLU prelu{i} 1 1 {last} b{i} 0={w.size[0]}")
            data += raw(w)
        last = f"b{i}"
    layers = (["Input data 0 1 data", "Split split 1 2 data in0 in1"] + layers +
              [f"PixelShuffle shuffle 1 1 {last} shuffle 0=4", "Interp nearest 1 1 in0 nearest 0=1 1=4.0 2=4.0",
               "BinaryOp add 2 1 shuffle nearest output"])
    blobs = set()
    for layer in layers:
        f = layer.split()
        blobs.update(f[4:4 + int(f[2]) + int(f[3])])
    with open(out + ".param", "w") as f:
        f.write(f"7767517\n{len(layers)} {len(blobs)}\n" + "\n".join(layers) + "\n")
    with open(out + ".bin", "wb") as f:
        f.write(data)


if __name__ == "__main__":
    main(*sys.argv[1:3])
