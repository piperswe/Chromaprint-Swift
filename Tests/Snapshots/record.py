"""Print a candidate snapshot file from an independently built upstream 1.6.2."""
import argparse
import hashlib
import json
from pathlib import Path

from verify import FIX, Native, observe

if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("upstream_library", type=Path)
    parser.add_argument("upstream_fpcalc", type=Path)
    args = parser.parse_args()
    result = observe(Native(args.upstream_library), args.upstream_fpcalc.resolve(strict=True))
    for name, record in result["cli"].items():
        if record["status"] != (2 if name == "too-short" else 0):
            raise ValueError(f"Unexpected upstream exit status for {name}: {record}")
    result["inputs"] = {p.name: hashlib.sha256(p.read_bytes()).hexdigest() for p in sorted(FIX.iterdir())
                        if p.suffix in {".wav", ".mp3", ".ac3", ".raw"}}
    print(json.dumps(result, indent=2))
