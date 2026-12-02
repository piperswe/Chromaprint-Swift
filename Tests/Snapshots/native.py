"""Read-only bindings used to observe the public 1.6.2 C ABI of either library."""
import ctypes as c
from pathlib import Path

Int = c.c_int
Handle = c.c_void_p
Word = c.c_uint32
Sample = c.c_int16


class Native:
    def __init__(self, path):
        self.library = c.CDLL(str(Path(path).resolve(strict=True)))
        signatures = {
            "get_version": (c.c_char_p,),
            "new": (Handle, Int),
            "start": (Int, Handle, Int, Int),
            "feed": (Int, Handle, c.POINTER(Sample), Int),
            "finish": (Int, Handle),
            "get_fingerprint": (Int, Handle, c.POINTER(Handle)),
            "get_raw_fingerprint": (Int, Handle, c.POINTER(c.POINTER(Word)), c.POINTER(Int)),
            "get_fingerprint_hash": (Int, Handle, c.POINTER(Word)),
            "free": (None, Handle),
            "dealloc": (None, Handle),
        }
        for name, (result, *arguments) in signatures.items():
            function = getattr(self.library, "chromaprint_" + name)
            function.restype, function.argtypes = result, arguments
            setattr(self, name, function)
        if self.get_version() != b"1.6.2":
            raise ValueError(f"Expected Chromaprint 1.6.2 at {path}")

    def fingerprint(self, pcm, rate, channels, algorithm):
        samples = (Sample * len(pcm)).from_buffer(pcm)
        ctx = self.new(algorithm)
        if not ctx:
            raise RuntimeError("chromaprint_new failed")
        encoded, words, count, majority = Handle(), c.POINTER(Word)(), Int(), Word()

        def check(status, operation):
            if status != 1:
                raise RuntimeError(f"chromaprint_{operation} failed")

        try:
            check(self.start(ctx, rate, channels), "start")
            offset = 0
            for size in (1, 0, 2, 13, 511, 32767):
                size = min(len(pcm) - offset, size)
                check(self.feed(ctx, c.cast(c.byref(samples, 2 * offset), c.POINTER(Sample)), size), "feed")
                offset += size
            while offset < len(pcm):
                size = min(8191, len(pcm) - offset)
                check(self.feed(ctx, c.cast(c.byref(samples, 2 * offset), c.POINTER(Sample)), size), "feed")
                offset += size
            check(self.finish(ctx), "finish")
            check(self.get_fingerprint(ctx, c.byref(encoded)), "get_fingerprint")
            check(self.get_raw_fingerprint(ctx, c.byref(words), c.byref(count)), "get_raw_fingerprint")
            check(self.get_fingerprint_hash(ctx, c.byref(majority)), "get_fingerprint_hash")
            return dict(encoded=c.string_at(encoded).decode("ascii"), raw=words[:count.value],
                        similarityHash=majority.value)
        finally:
            self.dealloc(encoded)
            self.dealloc(words)
            self.free(ctx)
