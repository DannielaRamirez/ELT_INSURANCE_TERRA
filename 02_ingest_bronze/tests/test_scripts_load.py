"""Every numbered script must load, which proves that each name it imports from common.py exists."""
import importlib.util
import sys
from pathlib import Path

import pytest

STAGE_DIR = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(STAGE_DIR))

SCRIPTS = [
    '0.1__dev_put_stage.py',
    '0.2__load_bronze.py',
    '0.3__reconcile_bronze.py',
    '0.4__cleanup_dev_stage.py',
]


@pytest.mark.parametrize('filename', SCRIPTS)
def test_script_loads_and_has_a_main(filename):
    spec = importlib.util.spec_from_file_location('script_under_test', STAGE_DIR / filename)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)  # raises ImportError if common.py lacks a name the script imports
    assert callable(module.main)
