"""tinylid through its C API (the host dylib `setup.sh` builds from third-party/tinylid with c-api + accelerate), the
engine's SpeechTrim ported to numpy, WAV reading, and a disk cache of tinylid's answers keyed by the audio's hash.

Everything the harness makes or downloads lives in $DICTATION_LID_EVAL_DIR (default: $TMPDIR/dictation-lid-eval)."""
import ctypes, hashlib, json, os, wave
import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(os.path.dirname(HERE)))
ROOT = os.environ.get("DICTATION_LID_EVAL_DIR", os.path.join(os.environ.get("TMPDIR", "/tmp"), "dictation-lid-eval"))
LIB = os.path.join(ROOT, "build/target/release/libtinylid.dylib")
MODEL = os.path.join(ROOT, "model/tinylid.bin")
RATE = 16000

class TinyLID:
    def __init__(self):
        self.lib = ctypes.CDLL(LIB)
        L = self.lib
        L.tinylid_load.restype = ctypes.c_void_p
        L.tinylid_load.argtypes = [ctypes.c_char_p, ctypes.c_size_t]
        L.tinylid_num_languages.restype = ctypes.c_uint32
        L.tinylid_num_languages.argtypes = [ctypes.c_void_p]
        L.tinylid_language.restype = ctypes.c_char_p
        L.tinylid_language.argtypes = [ctypes.c_void_p, ctypes.c_uint32]
        L.tinylid_predict.restype = ctypes.c_int32
        L.tinylid_predict.argtypes = [ctypes.c_void_p, ctypes.c_void_p, ctypes.c_size_t, ctypes.c_uint32, ctypes.c_int32, ctypes.c_void_p]
        L.tinylid_restrict.restype = ctypes.c_int32
        L.tinylid_restrict.argtypes = [ctypes.c_void_p, ctypes.c_void_p, ctypes.c_char_p, ctypes.c_void_p]
        data = open(MODEL, "rb").read()
        self.m = L.tinylid_load(data, len(data))
        assert self.m
        n = L.tinylid_num_languages(self.m)
        self.langs = [L.tinylid_language(self.m, i).decode() for i in range(n)]
        self.cache_path = os.path.join(ROOT, "cache/lid-cache.json")
        os.makedirs(os.path.dirname(self.cache_path), exist_ok=True)
        try:
            self.cache = json.load(open(self.cache_path))
        except Exception:
            self.cache = {}
        self.calls = 0
        self.seconds = 0.0
        self.dirty = 0

    def predict(self, samples):
        """Raw probabilities (list in model order) for float32 mono 16 kHz samples, exact = 0."""
        a = np.ascontiguousarray(samples, dtype=np.float32)
        if len(a) == 0:
            return None
        key = hashlib.sha1(a.tobytes()).hexdigest()
        self.calls += 1
        self.seconds += len(a) / RATE
        hit = self.cache.get(key)
        if hit is not None:
            return hit
        out = np.zeros(len(self.langs), dtype=np.float32)
        st = self.lib.tinylid_predict(self.m, a.ctypes.data, len(a), RATE, 0, out.ctypes.data)
        assert st == 0
        probs = [float(x) for x in out]
        self.cache[key] = probs
        self.dirty += 1
        if self.dirty >= 500:
            self.save()
        return probs

    def restrict(self, probs, langs):
        if langs is None:
            return dict(zip(self.langs, probs))
        a = np.array(probs, dtype=np.float32)
        out = np.zeros(len(self.langs), dtype=np.float32)
        st = self.lib.tinylid_restrict(self.m, a.ctypes.data, ",".join(langs).encode(), out.ctypes.data)
        assert st == 0
        return dict(zip(self.langs, [float(x) for x in out]))

    def scores(self, samples, langs):
        p = self.predict(samples)
        if p is None:
            return None
        return self.restrict(p, langs)

    def save(self):
        tmp = self.cache_path + ".tmp"
        json.dump(self.cache, open(tmp, "w"))
        os.replace(tmp, self.cache_path)
        self.dirty = 0


def read_wav(path):
    """16-bit PCM or 32-bit float mono RIFF WAV (FLEURS is float32), resampled linearly to 16 kHz if needed."""
    import struct
    data = open(path, "rb").read()
    assert data[:4] == b"RIFF" and data[8:12] == b"WAVE", path
    pos = 12
    fmt = None
    pcm = None
    while pos + 8 <= len(data):
        cid = data[pos:pos + 4]
        size = struct.unpack("<I", data[pos + 4:pos + 8])[0]
        body = data[pos + 8:pos + 8 + size]
        if cid == b"fmt ":
            fmt = struct.unpack("<HHIIHH", body[:16])
        elif cid == b"data":
            pcm = body
        pos += 8 + size + (size & 1)
    tag, ch, rate, _, _, bits = fmt
    assert ch == 1, path
    if tag == 3 and bits == 32:
        a = np.frombuffer(pcm[: len(pcm) // 4 * 4], dtype="<f4").astype(np.float32)
    elif tag in (1, 0xFFFE) and bits == 16:
        a = np.frombuffer(pcm[: len(pcm) // 2 * 2], dtype="<i2").astype(np.float32) / 32768.0
    else:
        raise ValueError((path, tag, bits))
    if rate != RATE:
        n = int(len(a) * RATE / rate)
        a = np.interp(np.linspace(0, len(a) - 1, n), np.arange(len(a)), a).astype(np.float32)
    return a


class Trim:
    """SpeechTrim.swift, incremental: 30 ms frames, kept above the 10th-percentile energy + 12 dB (at least -55 dB),
    7 frames of margin each side, joined."""
    FRAME = 480
    MARGIN = 7

    def __init__(self):
        self.energies = []
        self.pending = np.zeros(0, dtype=np.float32)

    def append(self, samples):
        self.pending = np.concatenate([self.pending, samples])
        n = len(self.pending) // self.FRAME
        if n:
            frames = self.pending[: n * self.FRAME].astype(np.float64).reshape(n, self.FRAME)
            e = 10.0 * np.log10((frames * frames).sum(axis=1) / self.FRAME + 1e-12)
            self.energies.extend(e.tolist())
            self.pending = self.pending[n * self.FRAME:]
        self._cache = None

    def kept_ranges(self):
        if getattr(self, "_cache", None) is not None:
            return self._cache
        e = np.array(self.energies)
        if len(e) == 0:
            self._cache = []
            return []
        s = np.sort(e)
        quiet = s[int((len(s) - 1) * 0.10)]
        thr = max(quiet + 12.0, -55.0)
        above = e > thr
        kept = np.zeros(len(e), dtype=bool)
        idx = np.nonzero(above)[0]
        if len(idx):
            # dilate by MARGIN frames each side
            k = np.zeros(len(e) + 1, dtype=np.int32)
            lo = np.maximum(idx - self.MARGIN, 0)
            hi = np.minimum(idx + self.MARGIN, len(e) - 1) + 1
            np.add.at(k, lo, 1)
            np.add.at(k, hi, -1)
            kept = np.cumsum(k)[:-1] > 0
        padded = np.concatenate([[False], kept, [False]]).astype(np.int8)
        d = np.diff(padded)
        starts = np.nonzero(d == 1)[0]
        ends = np.nonzero(d == -1)[0]
        res = [(int(a) * self.FRAME, int(b) * self.FRAME) for a, b in zip(starts, ends)]
        self._cache = res
        return res

    def speech_seconds(self):
        return sum(b - a for a, b in self.kept_ranges()) / RATE

    def silence_after(self):
        r = self.kept_ranges()
        if not r:
            return None
        return (len(self.energies) * self.FRAME - r[-1][1]) / RATE


def latest(ranges, limit):
    rem = limit
    res = []
    for a, b in reversed(ranges):
        if rem <= 0:
            break
        if b - a <= rem:
            res.append((a, b))
            rem -= b - a
        else:
            res.append((b - rem, b))
            rem = 0
    return list(reversed(res))


def gather(capture, ranges):
    if not ranges:
        return np.zeros(0, dtype=np.float32)
    return np.concatenate([capture[a:b] for a, b in ranges])
