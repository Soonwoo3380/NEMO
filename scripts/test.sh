#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
export LANGCHAIN_TRACING=false LANGCHAIN_TRACING_V2=false LANGSMITH_TRACING=false
unset OPENAI_API_KEY NEMO_GOOGLE_VISION_KEY
swiftc -parse-as-library -swift-version 5 -module-cache-path .build/modules Native/StatusGlyph.swift scripts/motion.swift -o .build/motion
export TMPDIR="$PWD/.build"
.venv/bin/python -m unittest discover -s Tests -v 2>&1 | tee .build/test.txt
.venv/bin/python -IB scripts/replay.py --check
네모.app/Contents/MacOS/Nemo --check | tee .build/mac-test.txt
.venv/bin/python -c 'import subprocess; subprocess.run(["네모.app/Contents/MacOS/Nemo","--check-lifecycle"],timeout=9,check=True)' | tee .build/lifecycle-test.txt
.build/motion
