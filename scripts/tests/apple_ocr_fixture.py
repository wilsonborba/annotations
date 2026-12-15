#!/usr/bin/env python3
"""Generate a tiny synthetic CTC model. This is an ABI fixture, not trained OCR."""
import base64
import gzip
import io
import json
from pathlib import Path
import struct
import tarfile


def varint(value):
    out = bytearray()
    while value > 127:
        out.append((value & 127) | 128)
        value >>= 7
    return bytes(out + bytes([value]))


def number(field, value):
    return varint(field << 3) + varint(value)


def data(field, value):
    value = value.encode() if isinstance(value, str) else value
    return varint((field << 3) | 2) + varint(len(value)) + value


def value_info(name, dims):
    shape = b''.join(data(1, number(1, d) if isinstance(d, int) else data(2, d)) for d in dims)
    return data(1, name) + data(2, data(1, number(1, 1) + data(2, shape)))


def model():
    values = [1.0 if i == t + 1 else 0.0 for t in range(3) for i in range(5)]
    tensor = b''.join(number(1, d) for d in [1, 3, 5]) + number(2, 1) + data(8, 'golden') + data(9, struct.pack('<15f', *values))
    attribute = data(1, 'value') + data(5, tensor) + number(20, 4)
    node = data(2, 'prediction') + data(4, 'Constant') + data(5, attribute)
    graph = data(1, node) + data(2, 'synthetic-ctc-abi') + data(11, value_info('image', [1, 3, 48, 'width'])) + data(12, value_info('prediction', [1, 3, 5]))
    return number(1, 8) + data(2, 'Annotations ABI fixture') + data(7, graph) + data(8, number(2, 13))


def archive():
    out = io.BytesIO()
    with gzip.GzipFile(fileobj=out, mode='wb', mtime=0) as compressed, tarfile.open(fileobj=compressed, mode='w') as tar:
        files = {'manifest.json': json.dumps({'version': 'synthetic-abi-only'}).encode()}
        for language, alphabet in [('latin', ['a', 'b', 'c']), ('thai', ['ก', 'ข', 'ค'])]:
            files[language + '/recognizer.onnx'] = model()
            files[language + '/config.json'] = json.dumps({'PostProcess': {'character_dict': alphabet}}, ensure_ascii=False).encode()
        for name, content in files.items():
            item = tarfile.TarInfo(name);item.size = len(content);item.mtime = 0
            tar.addfile(item, io.BytesIO(content))
    return out.getvalue()


if __name__ == '__main__':
    root = Path(__file__).resolve().parents[2]
    target = root / 'apps/local/integration_test/apple_ocr_fixture.dart'
    target.write_text('// Synthetic Constant/CTC ABI fixture. Not a trained recognition model.\nconst syntheticAppleOcrArchive =\n    "' + base64.b64encode(archive()).decode() + '";\n')
