"""Opt-in only. Use approved external artifacts. No network downloads."""

import hashlib
import os
from pathlib import Path

from ..pant_schedule.module import WEIGHTS
from .power import ROOT


def check(path, sha):
    if not path.is_file() or hashlib.sha256(path.read_bytes()).hexdigest() != sha:
        raise RuntimeError(f"Missing or incompatible research file: {path.name}")


def load_encoder():
    from .embed import CEDEmbedder

    if not os.environ.get("COLLAR_CED"):
        raise RuntimeError("Set COLLAR_CED to the authorized models/ced-tiny directory")
    manifest = ROOT / "weights_manifest.json"
    check(manifest, "fc05221416619574ade84df7616bde51bd9e053e1c9e89a7fcfb7dc330b5edfe")
    for line in (ROOT / "pant_schedule/weights.sha256").read_text().splitlines():
        digest, name = line.split()
        check(WEIGHTS / Path(name).name, digest)
    encoder = CEDEmbedder(str(Path(os.environ["COLLAR_CED"]).resolve()), str(manifest))
    encoder._torch.set_num_threads(1)
    return encoder.embed_window
