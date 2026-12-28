"""The Terraform tests must run on the defaults in variables.tf, not on a local terraform.tfvars."""

import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
INPUTS = dict(re.findall(r'^variable "(\w+)" \{\n(.*?)^\}', (ROOT / "variables.tf").read_text(), re.MULTILINE | re.DOTALL))


def test_every_input_is_reset_to_its_default():
    tests = (ROOT / "tests/main.tftest.hcl").read_text()
    top = re.search(r"^variables \{\n(.*?)^\}", tests, re.MULTILINE | re.DOTALL).group(1)
    assert set(re.findall(r"^  (\w+)\s*= null$", top, re.MULTILINE)) == set(INPUTS)


def test_null_means_the_default():
    # Terraform turns null into the default only for nullable = false.
    assert [n for n, body in INPUTS.items() if not re.search(r"(?m)^  nullable\s*= false$", body)] == []
