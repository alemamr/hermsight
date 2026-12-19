"""Runs one test file and leaves the moment it has its answer.

    python bridge/tests/run.py bridge/tests/test_phone.py

The plugin keeps worker threads going in the background. Python, shutting down the ordinary way, can die waiting for
one of them to let go of the error stream ("could not acquire lock ... at interpreter shutdown"), and a run in which
every test passed is then reported as failed. That happened on Linux on 2026-12-19. Here the result is taken and the
process ends at once, without the long goodbye.
"""
import os
import runpy
import sys

path = sys.argv[1]
sys.argv = [path, *sys.argv[2:]]
sys.path.insert(0, os.path.dirname(os.path.abspath(path)))
code = 0
try:
    runpy.run_path(path, run_name="__main__")
except SystemExit as stop:
    code = stop.code if isinstance(stop.code, int) else int(bool(stop.code))
except BaseException:
    import traceback
    traceback.print_exc()
    code = 1
sys.stdout.flush()
sys.stderr.flush()
os._exit(code)
