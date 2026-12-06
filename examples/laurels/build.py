#!/usr/bin/env python3
"""Source-checkout entry point for the laurel pack bundled in StoreScreens."""
from pathlib import Path
import runpy

PACK = Path(__file__).resolve().parents[2] / "Sources/storescreens-cli/Resources/Laurels"
module = runpy.run_path(str(PACK / "build.py"))
ROOT = module["ROOT"]
build = module["build"]
load_config = module["load_config"]

if __name__ == "__main__":
    module["main"]()
