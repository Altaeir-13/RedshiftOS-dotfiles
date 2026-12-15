"""Opt-in timing markers for the isolated display lab."""

import os
import sys
import time

PROFILE = os.environ.get("REDSHIFT_DISPLAY_PROFILE") == "1"


def mark(phase):
    if PROFILE:
        print(f"RD_PROFILE {time.time_ns() // 1000} {phase} {os.getpid()}", file=sys.stderr, flush=True)
