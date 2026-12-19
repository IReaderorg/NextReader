"""Run with python -B tool/verification from any checkout."""
from pathlib import Path
import sys

if not __package__:
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from verification.cli import main

raise SystemExit(main())
