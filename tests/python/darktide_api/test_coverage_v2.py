"""SYP-738: the API adapter refuses worksets without document-proof v2 coverage before any paid call."""

import ast
import json
from pathlib import Path

import pytest

import darktide_translate
from claude_runner import transport_anthropic
from claude_runner.client import FakeTransport
from test_run import Run, scripted
from workset import WorksetError, require_coverage_v2

REPO_ROOT = Path(__file__).resolve().parents[3]
SHARED_FIXTURES = REPO_ROOT / "tests/fixtures/coverage-v2"
PACKAGE = REPO_ROOT / "packages/darktide-translate"
LEGACY_FIELDS = (("old", "coverage"), ("new", "coverage"), ("new", "coverageInputBase64"), ("new", "zhTwSurvival"))


# Scenario: One shared fixture set is read by both the PowerShell and the Python suites.
# Purpose: require_coverage_v2 gives exactly the accept/refuse decision that Assert-LocalizationWorksetCoverageV2 gives.
def test_UnitT738_shared_fixtures_match_the_expected_decision():
    expected = json.loads((SHARED_FIXTURES / "expected.json").read_text(encoding="utf-8"))["cases"]
    names = sorted(path.name for path in SHARED_FIXTURES.glob("*.json") if path.name != "expected.json")
    assert names == sorted(expected)
    for required in ("v2.json", "legacy-no-coverage.json", "version-1.json",
                     "missing-coverage-input-base64.json", "missing-zhtw-survival.json"):
        assert required in names
    for name in names:
        document = json.loads((SHARED_FIXTURES / name).read_text(encoding="utf-8"))
        try:
            require_coverage_v2(document)
            decision = "accept"
        except WorksetError as error:
            assert "regenerate the workset" in str(error)
            decision = "refuse"
        assert decision == expected[name], name


class Counter:
    def __init__(self, target):
        self.target, self.calls = target, 0

    def __call__(self, *args, **kwargs):
        self.calls += 1
        return self.target(*args, **kwargs)


def strip_coverage(doc):
    for side, field in LEGACY_FIELDS:
        doc[side].pop(field, None)


# Scenario: A legacy workset (the four coverage fields stripped) or a version-1 workset reaches the adapter.
# Purpose: It is refused with exit 4 and a regenerate message; no client or transport is constructed and no paid call is made.
@pytest.mark.parametrize("variant", ["legacy", "version-1"])
@pytest.mark.parametrize("injected", [True, False])
def test_UnitT738_legacy_workset_makes_no_paid_call(tmp_path, monkeypatch, capsys, variant, injected):
    job = Run(tmp_path)
    if variant == "legacy":
        strip_coverage(job.doc)
    else:
        job.doc["old"]["coverage"]["version"] = job.doc["new"]["coverage"]["version"] = 1
    job.save()
    before = job.workset.read_bytes()
    client = Counter(darktide_translate.Client)
    monkeypatch.setattr(darktide_translate, "Client", client)
    anthropic = Counter(lambda *args, **kwargs: pytest.fail("a network transport was constructed"))
    monkeypatch.setattr(transport_anthropic, "AnthropicTransport", anthropic)
    monkeypatch.setenv("ANTHROPIC_API_KEY", "sk-ant-TEST-DO-NOT-LOG-0000")
    transport = FakeTransport([scripted(), scripted()]) if injected else None

    assert job.run(transport) == 4
    assert "regenerate the workset" in capsys.readouterr().err
    assert client.calls == 0
    assert anthropic.calls == 0
    if transport is not None:
        assert transport.requests == []
    assert job.workset.read_bytes() == before
    assert not job.state.exists()


# Scenario: The same job with its v2 coverage intact.
# Purpose: Positive control - the client is constructed and paid calls happen, so the refusal above is the coverage check.
def test_UnitT738_v2_workset_reaches_the_client(tmp_path, monkeypatch):
    job = Run(tmp_path)
    job.save()
    client = Counter(darktide_translate.Client)
    monkeypatch.setattr(darktide_translate, "Client", client)
    transport = FakeTransport([scripted(), scripted()])

    assert job.run(transport) == 0
    assert client.calls == 1
    assert [request.role for request in transport.requests] == ["translator", "reviewer"]


def parse(name):
    return ast.parse((PACKAGE / name).read_text(encoding="utf-8"), filename=name)


def calls(tree, name):
    return [node for node in ast.walk(tree) if isinstance(node, ast.Call)
            and ((isinstance(node.func, ast.Name) and node.func.id == name)
                 or (isinstance(node.func, ast.Attribute) and node.func.attr == name))]


# Scenario: The adapter package is read statically.
# Purpose: One helper; the workset is read only by Workset, which calls the helper right after parsing; every client or
# transport is built in run() after Workset(args.workset), so nothing reads a workset and calls the API around the helper.
def test_UnitT738_single_helper_guards_every_workset_read():
    trees = {path.name: parse(path.name) for path in PACKAGE.glob("*.py")}
    definitions = [name for name, tree in trees.items() for node in ast.walk(tree)
                   if isinstance(node, ast.FunctionDef) and node.name == "require_coverage_v2"]
    assert definitions == ["workset.py"]

    workset_class = next(node for node in trees["workset.py"].body if isinstance(node, ast.ClassDef) and node.name == "Workset")
    init = next(node for node in workset_class.body if isinstance(node, ast.FunctionDef) and node.name == "__init__")
    statements = [ast.unparse(node) for node in init.body]
    parsed = statements.index("self.document = json.loads(self.text)")
    assert statements[parsed + 1] == "require_coverage_v2(self.document)"
    assert all("read_bytes" not in text and "json.load" not in text for text in statements[parsed + 1:])

    for name, tree in trees.items():
        constructions = calls(tree, "Workset")
        if name != "darktide_translate.py":
            assert constructions == [], name
    main = trees["darktide_translate.py"]
    run = next(node for node in main.body if isinstance(node, ast.FunctionDef) and node.name == "run")
    constructions = calls(main, "Workset")
    assert len(constructions) == 1 and ast.unparse(constructions[0]) == "Workset(args.workset)"
    assert constructions[0] in list(ast.walk(run))
    uses = [node for node in ast.walk(main) if isinstance(node, ast.Attribute) and node.attr == "workset"
            and isinstance(node.value, ast.Name) and node.value.id == "args"]
    # args.workset is only passed to Workset and to the distinct-path check, which only resolves paths.
    assert len(uses) == 2
    workset_line = constructions[0].lineno
    for name in ("Client", "AnthropicTransport"):
        sites = calls(main, name)
        assert sites, name
        for site in sites:
            assert site in list(ast.walk(run)) and site.lineno > workset_line, name
