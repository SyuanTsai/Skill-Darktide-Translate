import io
import sys
import copy
import hashlib
import json
from pathlib import Path
import subprocess

import pytest

from claude_runner.client import FakeTransport, FatalApiError, Response, RetryableApiError
from claude_runner.state import State
from checks import Luac
from darktide_translate import main
from gameplay_context import lua_path
from rules import SKILL_ROOT, load_config, load_rules, relative_path

FIXTURES = Path(__file__).parent / "fixtures"
WORDS = "sk-ant-TEST-DO-NOT-LOG-0000"
MODEL = "claude-sonnet-5-5"
PRODUCTION_MOD = "Warhammer 40,000 DARKTIDE/mods/ChatBlock"


def read(path):
    return json.loads(path.read_text(encoding="utf-8"))


class Run:
    def __init__(self, path):
        self.path = path
        self.workset = path / "localization-workset.json"
        self.state = path / "api-state.json"
        self.summary = path / "api-summary.json"
        self.cache = path / "cache"
        self.mods = path / "mods-root"
        self.doc = read(FIXTURES / "workset.json")
        self.base = copy.deepcopy(self.doc["units"][0])
        for spec in read(SKILL_ROOT / "assets/api-rules-manifest.json")["files"]:
            if spec["repo"] == "mods":
                target = self.mods / spec["path"]
                target.parent.mkdir(parents=True, exist_ok=True)
                target.write_bytes(b"Sample rules\r\n")
        glossary = self.mods / "Referneces/Translation.md"
        glossary.parent.mkdir()
        glossary.write_bytes((FIXTURES / "terms.md").read_bytes())
        self.doc["translationBinding"] = load_rules(self.mods, "update", "mods/TestMod").binding

    def add(self, index, english):
        unit = copy.deepcopy(self.base)
        for item in (unit, unit["old"], unit["new"]):
            item["unitId"] += str(index)
            item["key"] += str(index)
        unit["new"]["sourceExpression"]["raw"] = english
        self.doc["units"].append(unit)

    def save(self):
        self.workset.write_text(json.dumps(self.doc, ensure_ascii=False, indent=2), encoding="utf-8")

    def run(self, transport, *flags, luac=None):
        argv = ["run", "--workset", str(self.workset), "--state", str(self.state),
                "--summary-out", str(self.summary), "--cache-dir", str(self.cache),
                "--mods-root", str(self.mods), *flags]
        return main(argv, transport=transport, sleeper=lambda _: None, luac=luac or Luac(None))


@pytest.fixture
def job(tmp_path):
    return Run(tmp_path)


def scripted(translation="增加15%", *, model=MODEL, issues=(), unknown=(), lookup=False, reject=False):
    def respond(request):
        units = request.user["units"]
        if request.role == "translator":
            items = [{"unitId": unit["unitId"], "segments": {"s1": translation},
                      "unknownTerms": list(unknown), "needsLookupDefinition": lookup}
                     for unit in units]
        else:
            items = [{"unitId": unit["unitId"], "verdict": "fail" if issues or reject else "pass",
                      "issues": list(issues)} for unit in units]
        return Response(json.dumps({"items": items}), model=model, stop_reason="end_turn", usage={
            "input_tokens": 40, "output_tokens": 20,
            "cache_creation_input_tokens": 50, "cache_read_input_tokens": 100})
    return respond


def mods_git(job, *args, input=None):
    return subprocess.run(["git", "-C", str(job.mods), *args], check=True, input=input,
                          capture_output=True, text=True).stdout.strip()


@pytest.fixture
def gameplay(job, request):
    key = "auto_melee_swap_wait_for_reload_tooltip"
    parameter = getattr(request, "param", PRODUCTION_MOD)
    mod = parameter if isinstance(parameter, str) else PRODUCTION_MOD
    localization = f"{mod}/scripts/mods/ChatBlock/ChatBlock_localization.lua"
    runtime = localization.replace("_localization.lua", ".lua")
    source = ('"If Auto Swap to Melee triggers during reload, finish the reload then swap. '
              'If you return to the game before the reload ends, keep your ranged weapon."')
    if isinstance(parameter, dict):
        source = parameter["source"]
    prefix = f"return {{ {key} = {{ en = ".encode()
    blob = prefix + source.encode() + b" } }\n"
    unit = job.doc["units"][0]
    for item in (unit, unit["new"], unit["old"]):
        item.update(key=key, unitId=f"chatblock :: $ :: {key} :: 1")
    unit["new"]["sourceExpression"].update(raw=source, startByte=len(prefix), lengthByte=len(source.encode()))
    job.doc.update(modRelativePath=mod, new={"sha256": hashlib.sha256(blob).hexdigest()})
    job.doc["translationBinding"] = load_rules(job.mods, "update", mod).binding
    # Synthetic control flow for the supplied #379 behavior. These lines are data only.
    lines = [
        "local function unrelated() return 'excluded' end",
        "local function focus_lost() return not windows_focus() or steam_overlay() end",
        "local function ranged_reload_active() return ranged() and reloading() end",
        "local function auto_melee_swap_on_blocked(blocked)",
        "  if not blocked then pending, deferred = false, false; return end",
        "  if ranged_reload_active() then pending, deferred = true, true; return end",
        "  if pending then swap_to_melee() end",
        "end",
        'mod:hook(HumanGameplay, "_input_active", function(input_active, self)',
        "  local blocked = chat_open() or menu_open() or focus_lost()",
        "  auto_melee_swap_on_blocked(blocked)",
        "  return input_active(self) and not blocked",
        "end)",
        "local function also_unrelated() return 'excluded' end",
    ]
    (job.mods / localization).parent.mkdir(parents=True)
    (job.mods / localization).write_bytes(blob)
    (job.mods / runtime).write_bytes(("\n".join(lines) + "\n").encode())
    other_runtime = (job.mods / mod).parent / "ChatBlockOther" / "ChatBlock.lua"
    other_runtime.parent.mkdir()
    other_runtime.write_bytes((job.mods / runtime).read_bytes())
    mods_git(job, "init", "--quiet")
    mods_git(job, "-c", "core.autocrlf=false", "add", "--", ".")
    evidence = {
        "version": 1, "candidateOid": mods_git(job, "write-tree"), "localizationPath": localization,
        "units": {unit["unitId"]: {"key": key, "references": [
            {"path": runtime, "startLine": 2, "endLine": 13},
        ]}},
    }
    sidecar = job.path / "gameplay-context.json"
    return unit, evidence, sidecar, lines


# Scenario: Any input block is lifted during reload in the production ChatBlock layout.
# Purpose: The reviewer receives the applicable predicate, cancellation branch, and exact paths.
@pytest.mark.parametrize("condition", ["chat_open()", "menu_open()", "not windows_focus()", "steam_overlay()"])
def test_UnitT10_gameplay_review_receives_bounded_input_and_reload_evidence(job, gameplay, condition):
    unit, evidence, sidecar, lines = gameplay
    job.save()
    sidecar.write_text(json.dumps(evidence), encoding="utf-8")
    transport = FakeTransport([scripted("範例譯文"), scripted()])
    assert job.run(transport, "--gameplay-context", str(sidecar)) == 0
    translator, reviewer = transport.requests
    assert "gameplayContext" not in translator.user["units"][0]
    payload = reviewer.user["units"][0]
    assert (payload["unitId"], payload["key"]) == (unit["unitId"], unit["key"])
    context = payload["gameplayContext"]
    assert context["candidateOid"] == evidence["candidateOid"]
    assert context["localizationSha256"] == job.doc["new"]["sha256"]
    assert context["localizationPath"] == f"{PRODUCTION_MOD}/scripts/mods/ChatBlock/ChatBlock_localization.lua"
    assert context["references"][0]["path"] == f"{PRODUCTION_MOD}/scripts/mods/ChatBlock/ChatBlock.lua"
    excerpt = context["references"][0]["excerpt"]
    assert excerpt == "\n".join(lines[1:13])
    assert condition in "\n".join((lines[1], lines[9]))
    assert "auto_melee_swap_on_blocked(blocked)" in excerpt
    assert "if not blocked then pending, deferred = false, false; return end" in excerpt
    assert read(job.workset)["units"][0]["reviewStatus"] == "approved"
    for path in (job.state, job.summary, *job.cache.rglob("*.json")):
        assert "auto_melee_swap_on_blocked(blocked)" not in path.read_text(encoding="utf-8")


# Scenario: Reload completes while input is blocked, using the production or short MOD layout.
# Purpose: Both layouts supply the deferred swap and eventual swap branches to the reviewer.
@pytest.mark.parametrize("gameplay", [PRODUCTION_MOD, "mods/ChatBlock"], indirect=True, ids=["production", "short"])
def test_UnitT15_gameplay_review_receives_still_blocked_swap_after_reload(job, gameplay):
    _, evidence, sidecar, _ = gameplay
    sidecar.write_text(json.dumps(evidence), encoding="utf-8")
    job.save()
    transport = FakeTransport([scripted("範例譯文"), scripted()])
    assert job.run(transport, "--gameplay-context", str(sidecar)) == 0
    excerpt = transport.requests[1].user["units"][0]["gameplayContext"]["references"][0]["excerpt"]
    assert excerpt.index("if not blocked then") < excerpt.index("if ranged_reload_active()")
    assert excerpt.index("if ranged_reload_active() then pending, deferred = true, true; return end") < (
        excerpt.index("if pending then swap_to_melee() end"))


# Scenario: Required context is absent or fails its candidate, unit, path or excerpt checks.
# Purpose: A bound context error remains pending and leaves the workset untouched.
@pytest.mark.parametrize(("fault", "reason"), [
    ("absent", "gameplay_context_missing"), ("empty", "gameplay_context_missing"),
    ("candidate", "gameplay_context_invalid"), ("source_hash", "gameplay_context_invalid"),
    ("source", "gameplay_context_invalid"),
    ("key", "gameplay_context_invalid"), ("foreign", "gameplay_context_invalid"),
    ("traversal", "gameplay_context_invalid"), ("symlink", "gameplay_context_invalid"),
    ("full_file", "gameplay_context_invalid"),
    ("full_file_split", "gameplay_context_invalid"),
])
def test_UnitT20_required_gameplay_evidence_blocks_before_transport(job, gameplay, fault, reason):
    unit, evidence, sidecar, lines = gameplay
    row = evidence["units"][unit["unitId"]]
    reference = row["references"][0]
    if fault == "empty":
        row["references"] = []
    elif fault == "candidate":
        evidence["candidateOid"] = "0" * 40
    elif fault == "source_hash":
        job.doc["new"]["sha256"] = "0" * 64
    elif fault == "source":
        unit["new"]["sourceExpression"]["startByte"] += 1
    elif fault == "key":
        row["key"] = "neighboring_key"
    elif fault == "foreign":
        reference["path"] = f"{PRODUCTION_MOD}Other/ChatBlock.lua"
    elif fault == "traversal":
        reference["path"] = f"{PRODUCTION_MOD}/../ChatBlockOther/ChatBlock.lua"
    elif fault == "symlink":
        link_blob = mods_git(job, "hash-object", "-w", "--stdin", input="../../../../ChatBlockOther/ChatBlock.lua")
        mods_git(job, "update-index", "--cacheinfo", "120000", link_blob, reference["path"])
        evidence["candidateOid"] = mods_git(job, "write-tree")
    elif fault == "full_file":
        reference.update(startLine=1, endLine=len(lines))
    elif fault == "full_file_split":
        row["references"] = [{**reference, "startLine": 1, "endLine": 2},
                             {**reference, "startLine": 3, "endLine": len(lines)}]
    job.save()
    flags = []
    if fault != "absent":
        sidecar.write_text(json.dumps(evidence), encoding="utf-8")
        flags = ["--gameplay-context", str(sidecar)]
    previous = job.workset.read_bytes()
    transport = FakeTransport([])
    assert job.run(transport, *flags) == 0
    assert not transport.requests
    assert job.workset.read_bytes() == previous
    assert read(job.summary)["blocked"] == [{"unitId": unit["unitId"], "reason": reason}]


# Scenario: A reference is beneath a directory presented as the selected MOD.
# Purpose: Only the two supported MOD root shapes can authorize Lua paths.
@pytest.mark.parametrize("mod", [
    "unrelated/ChatBlock",
    "unrelated/mods/ChatBlock",
    "mods/ChatBlock/nested",
    f"{PRODUCTION_MOD}/nested",
    "Warhammer 40,000 DARKTIDE/other/ChatBlock",
])
def test_UnitT25_rejects_unsupported_mod_roots(mod):
    with pytest.raises(ValueError, match="Lua path outside the MOD"):
        lua_path(f"{mod}/ChatBlock.lua", relative_path(mod))


# Scenario: A valid excerpt fails to establish gameplay or a legacy neutral string needs no excerpt.
# Purpose: Insufficiency stops correction and fallback, while neutral review retains its payload.
@pytest.mark.parametrize("contextual", [True, False])
def test_UnitT30_review_disposition_uses_evidence_requirement(job, request, contextual):
    flags, issues = [], []
    if contextual:
        unit, evidence, sidecar, _ = request.getfixturevalue("gameplay")
        evidence["units"][unit["unitId"]]["references"][0].update(startLine=2, endLine=2)
        sidecar.write_text(json.dumps(evidence), encoding="utf-8")
        flags = ["--gameplay-context", str(sidecar)]
        issues = [{"category": "gameplay_context", "detail": "The excerpt omits reload behavior."}]
    job.save()
    transport = FakeTransport([scripted("範例譯文" if contextual else "增加15%", lookup=contextual),
                               scripted(issues=issues)])
    assert job.run(transport, *flags) == 0
    if contextual:
        assert read(job.summary)["blocked"] == [
            {"unitId": unit["unitId"], "reason": "gameplay_context_insufficient"},
        ]
        assert read(job.workset)["units"][0]["reviewStatus"] == "pending"
        assert not list(job.cache.rglob("*.json"))
    else:
        assert set(transport.requests[1].user["units"][0]) == {"unitId", "source", "translation"}
        assert read(job.workset)["units"][0]["reviewStatus"] == "approved"


# Scenario: Review keeps rejecting a translation that requires gameplay evidence.
# Purpose: The exhausted unit stays pending on the first run and on resume.
def test_gameplay_review_exhaustion_cannot_fall_back_on_resume(job, gameplay):
    unit, evidence, sidecar, _ = gameplay
    sidecar.write_text(json.dumps(evidence), encoding="utf-8")
    job.save()
    previous = job.workset.read_bytes()
    flags = ["--gameplay-context", str(sidecar)]
    translate = scripted("範例譯文")
    review = scripted(issues=[{"category": "meaning", "detail": "The action is mistranslated."}])
    attempts = load_config()["maxCorrectionsPerItem"] + 1

    for replies in ([translate, review] * attempts, []):
        transport = FakeTransport(replies)
        assert job.run(transport, *flags) == 0
        assert len(transport.requests) == len(replies)
        assert job.workset.read_bytes() == previous
        summary = read(job.summary)
        assert summary["blocked"] == [{"unitId": unit["unitId"], "reason": "max_corrections_reached"}]
        assert summary["termReviews"] == []
    assert not list(job.cache.rglob("*.json"))


# Scenario: A pending input is retried with a change to the review evidence.
# Purpose: Both old persisted approvals and cache entries are isolated from the new evidence.
def test_UnitT40_changed_gameplay_evidence_cannot_reuse_state_or_cache(job, gameplay):
    unit, evidence, sidecar, _ = gameplay
    job.save()
    pending = job.workset.read_bytes()
    sidecar.write_text(json.dumps(evidence), encoding="utf-8")
    flags = ["--gameplay-context", str(sidecar)]
    assert job.run(FakeTransport([scripted("範例譯文"), scripted()]), *flags) == 0
    job.workset.write_bytes(pending)
    evidence["units"][unit["unitId"]]["references"][0]["endLine"] = 12
    sidecar.write_text(json.dumps(evidence), encoding="utf-8")
    transport = FakeTransport([])
    assert job.run(transport, *flags) == 4
    assert not transport.requests
    job.state = job.path / "new-state.json"
    transport = FakeTransport([scripted("範例譯文"), scripted()])
    assert job.run(transport, *flags) == 0
    assert [request.role for request in transport.requests] == ["translator", "reviewer"]
    assert read(job.summary)["cacheHitCount"] == 0


@pytest.mark.parametrize("action", ["RESTORE_OLD_ZH_TW", "NONE"])
def test_ac1_keep_unchanged_unit(job, action):
    unit = job.doc["units"][0]
    unit["new"]["sourceExpression"] = unit["old"]["sourceExpression"]
    unit.update(action=action, reviewStatus="not-required")
    job.save()
    previous = job.workset.read_bytes()
    transport = FakeTransport([])
    assert job.run(transport) == 0
    assert job.workset.read_bytes() == previous
    assert not transport.requests
    assert read(job.summary)["nonAiCount"] == 1


def test_ac1_preserves_other_unit_bytes_with_bom_and_crlf(job):
    job.add(2, '"Gain 15%"')
    job.doc["units"][1].update(action="RESTORE_OLD_ZH_TW", reviewStatus="not-required")
    previous = json.dumps(job.doc, ensure_ascii=True, indent=4).replace("\n", "\r\n").encode("utf-8-sig")
    job.workset.write_bytes(previous)
    assert job.run(FakeTransport([scripted(), scripted()])) == 0
    assert job.workset.read_bytes() == previous.replace(
        b'"reviewStatus": "pending",\r\n            "suggestedZhTwExpression": null',
        '"reviewStatus": "approved",\r\n            "suggestedZhTwExpression": "\\"增加15%\\""'.encode("utf-8"),
        1,
    )


def test_ac2_and_4_3_structure_then_semantic_correction(job):
    job.save()
    transport = FakeTransport([
        scripted("增加10%"), scripted(),
        scripted(issues=[{"category": "negation", "detail": "應保留否定"}]),
        scripted(), scripted(),
    ])
    assert job.run(transport) == 0
    requests = transport.requests
    assert [r.role for r in requests] == ["translator", "translator", "reviewer", "translator", "reviewer"]
    assert "number_mismatch" in str(requests[1].user["units"][0]["feedback"])
    assert "negation" in str(requests[3].user["units"][0]["feedback"])
    assert set(requests[2].user["units"][0]) == {"unitId", "source", "translation"}
    original = copy.deepcopy(job.doc)
    original["units"][0].update(reviewStatus="approved", suggestedZhTwExpression='"增加15%"')
    rewritten = read(job.workset)
    assert rewritten == original and list(rewritten) == list(original)
    record = next(iter(read(job.state)["units"].values()))
    assert record["corrections"] == 2
    assert record["attempts"] == 3


def test_ac3_and_4_2_batches_and_term_slices(job):
    job.doc["units"].clear()
    for index in range(120):
        job.add(index, '"Finesse"')
    job.save()
    transport = FakeTransport([scripted("靈巧")] * 6)
    assert job.run(transport) == 0
    translators = transport.requests[::2]
    assert [len(r.user["units"]) for r in translators] == [50, 50, 20]
    assert [u["unitId"] for r in translators for u in r.user["units"]] == [
        u["unitId"] for u in job.doc["units"]]
    assert translators[0].user["glossary"] == translators[1].user["glossary"] == translators[2].user["glossary"]
    assert "範圍：" in str(translators[0].user["glossary"])
    assert "Flamer" not in str(translators[0].user["glossary"])
    assert len({r.system for r in translators}) == 1


@pytest.mark.parametrize("field,value", [("status", "blocked"), ("schemaVersion", 2),
                                         ("workflowSchemaVersion", 14)])
def test_4_2_cannot_read_wrong_workset(job, field, value):
    job.doc[field] = value
    job.save()
    assert job.run(FakeTransport([])) == 4


@pytest.mark.parametrize("key", ["mode", "modelId", "rulesSha256", "glossarySha256", "rulesManifest", None])
def test_4_11_binding_required_and_matches(job, key):
    if key is None:
        del job.doc["translationBinding"]
    else:
        job.doc["translationBinding"][key] = "wrong"
    job.save()
    assert job.run(FakeTransport([])) == 4


def test_v2_run_uses_base_blobs_when_checkout_bytes_differ(job, capsys):
    def git(*args):
        return subprocess.run(["git", "-C", str(job.mods), *args], check=True,
                              capture_output=True).stdout.decode("ascii").strip()

    git("init", "--quiet")
    git("-c", "core.autocrlf=false", "add", "--", ".")
    job.doc["baseOid"] = git("write-tree")
    job.doc["generatorVersion"] = 2
    glossary = job.mods / "Referneces/Translation.md"
    glossary.write_bytes(b"Different checkout bytes\r\n")
    job.save()

    assert job.run(FakeTransport([]), "--dry-run") == 0
    capsys.readouterr()
    assert main(["binding", "--mods-root", str(job.mods), "--mod-relative-path", "mods/TestMod",
                 "--base-oid", job.doc["baseOid"]]) == 0
    assert json.loads(capsys.readouterr().out) == job.doc["translationBinding"]


def test_4_11_manifest_digest_and_ed_filter(job, capsys):
    for mode, path in [("update", "mods/TestMod"), ("improve", "mods/Enhanced_descriptions")]:
        assert main(["binding", "--mode", mode, "--mod-relative-path", path,
                     "--mods-root", str(job.mods)]) == 0
        binding = json.loads(capsys.readouterr().out)
        rows = binding["rulesManifest"]
        assert rows == sorted(rows, key=lambda row: (row["repo"], row["path"]))
        data = "".join(f"{r['repo']}\t{r['path']}\t{r['sha256']}\n" for r in rows).encode()
        assert hashlib.sha256(data).hexdigest() == binding["rulesSha256"]
        assert hashlib.sha256((job.mods / "Referneces/Translation.md").read_bytes()).hexdigest() == binding["glossarySha256"]
        paths = str(rows)
        assert ("enhanced_descriptions" in paths) == (mode == "improve")
        assert ("zh-tw_initial_translation_rules.md" in paths) == (mode == "update")
        assert ("zh-tw_revision_rules.md" in paths) == (mode == "improve")


# Scenario: API replies are invalid, truncated, or missing the requested unit.
# Purpose: Exhaust retries without approving, writing back, or caching the item.
@pytest.mark.parametrize("failure", ["schema", "max_tokens", "unit_id"])
def test_InterT06_invalid_api_response_cannot_write_back(job, failure):
    job.save()
    def invalid(request):
        unit_id = request.user["units"][0]["unitId"]
        item = {"unitId": unit_id, "segments": {"s1": "增加15%"}, "unknownTerms": [], "needsLookupDefinition": False}
        if failure == "schema":
            item.pop("segments")
        elif failure == "unit_id":
            item.pop("unitId")
        return Response(json.dumps({"items": [item]}), model=MODEL,
                        stop_reason="max_tokens" if failure == "max_tokens" else "end_turn")
    transport = FakeTransport([invalid] * 4)
    assert job.run(transport) == 3
    assert len(transport.requests) == 4
    unit = read(job.workset)["units"][0]
    assert (unit["reviewStatus"], unit["suggestedZhTwExpression"]) == ("pending", None)
    assert read(job.state)["units"][unit["unitId"]]["blockedReason"] == "api_failed"
    assert read(job.summary)["status"] == "api-failed"
    assert list(job.cache.rglob("*.json")) == []


# Scenario: The transport raises a non-API error.
# Purpose: Return input failure without writing an approval, cache, or stale summary.
def test_InterT07_transport_value_error_cannot_write_back(job):
    job.save()
    assert job.run(FakeTransport([ValueError("failure")])) == 4
    unit = read(job.workset)["units"][0]
    assert (unit["reviewStatus"], unit["suggestedZhTwExpression"]) == ("pending", None)
    assert not job.summary.exists()
    assert list(job.cache.rglob("*.json")) == []


# Scenario: A batch partially succeeds before API retries are exhausted.
# Purpose: Preserve the approved item and resume the failed item without losing progress.
def test_InterT05_partial_progress_and_resume(job):
    job.add(2, '"Next 20%"')
    job.save()

    def translate_both(request):
        return Response(json.dumps({"items": [
            {"unitId": unit["unitId"], "segments": {"s1": text}, "unknownTerms": [],
             "needsLookupDefinition": False}
            for unit, text in zip(request.user["units"], ["增加15%", "下一項10%"])
        ]}), model=MODEL, stop_reason="end_turn")

    transport = FakeTransport([translate_both, scripted(), *[RetryableApiError("overloaded")] * 4])
    assert job.run(transport) == 3
    first, second = read(job.workset)["units"]
    assert first["reviewStatus"] == "approved"
    assert second["reviewStatus"] == "pending" and second["suggestedZhTwExpression"] is None
    assert read(job.summary)["blocked"][0]["reason"] == "api_failed"
    assert read(job.state)["units"][first["unitId"]]["status"] == "approved"
    resumed = FakeTransport([scripted("下一項20%"), scripted()])
    assert job.run(resumed) == 0
    assert all(r.user["units"][0]["unitId"] == second["unitId"] for r in resumed.requests)
    assert all(u["reviewStatus"] == "approved" for u in read(job.workset)["units"])


def test_ac5_reviewer_failure_stops_prompt_and_can_resume(job):
    job.save()
    transport = FakeTransport([scripted(), FatalApiError("spend_limit")])
    assert job.run(transport) == 3
    assert read(job.summary)["message"] == "帳戶花費上限已到"
    assert "帳戶花費上限已到" in job.summary.with_suffix(".md").read_text(encoding="utf-8")
    assert len(transport.requests) == 2
    assert read(job.workset)["units"][0]["reviewStatus"] == "pending"
    assert not list(job.cache.rglob("*.json"))
    assert job.run(FakeTransport([scripted(), scripted()])) == 0


@pytest.mark.parametrize("key", ["worksetSha256", "rulesSha", "glossarySha", "mode", "model"])
def test_4_9_resume_rejects_different_identity(job, key):
    job.save()
    assert job.run(FakeTransport([scripted(), scripted()])) == 0
    state = read(job.state)
    state[key] = "wrong"
    job.state.write_text(json.dumps(state), encoding="utf-8")
    assert job.run(FakeTransport([])) == 4


@pytest.mark.parametrize("model", [MODEL, "other-model"])
def test_ac6_and_4_10_zero_api_cache_hit_and_model_guard(job, model):
    job.save()
    assert job.run(FakeTransport([scripted(model=model), scripted()])) == 0
    job.state.unlink()
    job.save()
    transport = FakeTransport([] if model == MODEL else [scripted(), scripted()])
    assert job.run(transport) == 0
    assert len(transport.requests) == (0 if model == MODEL else 2)
    assert read(job.summary)["cacheHitCount"] == (1 if model == MODEL else 0)


# Scenario: Another workset supplies different previous English or upstream zh-tw for the same new text.
# Purpose: Re-review candidates when their source history or translation context changes.
@pytest.mark.parametrize(("side", "field", "value"), [
    ("old", "sourceExpression", '"Raise by 10%"'),
    ("new", "zhTwExpression", '"提高15%"'),
])
def test_InterT08_cache_isolated_by_candidate_context(job, side, field, value):
    job.save()
    assert job.run(FakeTransport([scripted(), scripted()])) == 0

    unit = job.doc["units"][0]
    unit[side][field]["raw"] = value
    job.doc["immutableContractSha256"] = "b" * 64
    job.save()
    assert job.run(FakeTransport([])) == 4
    job.state.unlink()
    transport = FakeTransport([scripted("提高15%"), scripted()])

    assert job.run(transport) == 0
    assert [request.role for request in transport.requests] == ["translator", "reviewer"]
    assert read(job.summary)["cacheHitCount"] == 0
    assert read(job.workset)["units"][0]["suggestedZhTwExpression"] == '"提高15%"'


# Scenario: A fresh workset changes its new English, bound rules, or requested model.
# Purpose: Keep the adapter from resuming or reusing an approval across these boundaries.
@pytest.mark.parametrize("changed", ["source", "rules", "model"])
def test_InterT09_workset_change_isolates_state_and_cache(job, monkeypatch, changed):
    job.save()
    assert job.run(FakeTransport([scripted(), scripted()])) == 0

    config = load_config()
    if changed == "source":
        job.doc["units"][0]["new"]["sourceExpression"]["raw"] = '"Boost 15%"'
    elif changed == "rules":
        rule = next(row for row in job.doc["translationBinding"]["rulesManifest"] if row["repo"] == "mods")
        (job.mods / rule["path"]).write_bytes(b"Changed sample rules\r\n")
    else:
        config["model"] = "mock-replacement-model"
        monkeypatch.setattr("darktide_translate.load_config", lambda: config)
    job.doc["translationBinding"] = load_rules(job.mods, "update", "mods/TestMod", config).binding
    job.doc["immutableContractSha256"] = "b" * 64
    job.save()

    assert job.run(FakeTransport([])) == 4
    job.state.unlink()
    reply = scripted("提高15%", model=config["model"])
    transport = FakeTransport([reply, reply])
    assert job.run(transport) == 0
    assert [request.role for request in transport.requests] == ["translator", "reviewer"]
    assert read(job.summary)["cacheHitCount"] == 0
    assert read(job.workset)["units"][0]["suggestedZhTwExpression"] == '"提高15%"'


# Scenario: The translator flags terms in a translation that passes both checks.
# Purpose: Keep the adopted text and terms available after API, resume, and cache paths.
def test_InterT10_unknown_terms_follow_the_approved_translation(job):
    unit = job.doc["units"][0]
    unit["new"]["sourceExpression"]["raw"] = '"Shot Recovery"'
    job.save()
    flagged = ["Shot Recovery"]
    expected = {"unitId": unit["unitId"], "key": unit["key"], "source": '"Shot Recovery"',
                "terms": flagged, "translation": '"射擊恢復"'}

    assert job.run(FakeTransport([scripted("射擊恢復", unknown=flagged), scripted()])) == 0
    record = read(job.state)["units"][unit["unitId"]]
    assert record["status"] == "approved"
    assert record["unknownTerms"] == flagged
    assert record["key"] == expected["key"] and record["source"] == expected["source"]
    assert record["expression"] == expected["translation"]
    assert read(job.workset)["units"][0]["suggestedZhTwExpression"] == expected["translation"]
    assert read(job.summary)["unknownTerms"] == [expected]
    assert read(job.summary)["blocked"] == []
    markdown = job.summary.with_suffix(".md").read_text(encoding="utf-8")
    assert "### 待確認術語\n\n- demo — Shot Recovery" in markdown
    assert "### BLOCKED 項目" not in markdown

    job.save()
    assert job.run(FakeTransport([])) == 0
    assert read(job.summary)["unknownTerms"] == [expected]

    job.state.unlink()
    unit.update(unitId="testmod :: $ :: cached :: 1", key="cached")
    job.save()
    assert job.run(FakeTransport([])) == 0
    assert read(job.summary)["cacheHitCount"] == 1
    assert read(job.summary)["unknownTerms"] == [{**expected, "unitId": unit["unitId"], "key": unit["key"]}]


# Scenario: The model returns straight or curly double quotes around its text.
# Purpose: Send corrected text to the reviewer and writeback while preserving source quotes.
@pytest.mark.parametrize(("source", "translation", "adopted", "warned"), [
    ('"Gain 15%"', '"增加15%"', "增加15%", True),
    ('"Gain 15%"', '“增加15%”', "增加15%", True),
    ('"Gain 15%"', ' ＂增加15%＂ ', " 增加15% ", True),
    (r'"\"Gain 15%\""', '"增加15%"', '"增加15%"', False),
    ('"“Gain 15%”"', '"增加15%"', '"增加15%"', False),
    ('"Gain 15%"', '"增加" "15%"', '"增加" "15%"', False),
])
def test_InterT20_unexpected_outer_double_quotes_are_removed_before_review(job, source, translation, adopted, warned):
    unit = job.doc["units"][0]
    unit["new"]["sourceExpression"]["raw"] = source
    job.save()
    transport = FakeTransport([scripted(translation), scripted()])

    assert job.run(transport) == 0
    assert transport.requests[1].user["units"][0]["translation"] == {"s1": adopted}
    record = read(job.state)["units"][unit["unitId"]]
    output = read(job.workset)["units"][0]
    assert output["reviewStatus"] == "approved"
    assert output["suggestedZhTwExpression"] == json.dumps(adopted, ensure_ascii=False)
    warning = "unexpected_outer_double_quotes"
    assert record["warnings"] == ([warning] if warned else [])
    report = read(job.summary)
    assert report["warnings"] == ([{"unitId": unit["unitId"], "code": warning}] if warned else [])
    assert report["blocked"] == []
    assert (warning in job.summary.with_suffix(".md").read_text(encoding="utf-8")) == warned


# Scenario: A flagged translation has extra quotes and changes an English placeholder.
# Purpose: Required structural checks still block the item after exhausting corrections.
def test_InterT30_placeholder_mismatch_still_blocks_a_flagged_translation(job):
    unit = job.doc["units"][0]
    unit["new"]["sourceExpression"]["raw"] = '"Gain {amount}"'
    job.save()
    bad_translation = scripted('"增加{other}"', unknown=["Gain"])

    assert job.run(FakeTransport([bad_translation] * 3)) == 0
    record = read(job.state)["units"][unit["unitId"]]
    assert record["feedback"] == ["placeholder_mismatch"]
    report = read(job.summary)
    assert report["blocked"] == [{"unitId": unit["unitId"], "reason": "max_corrections_reached"}]
    assert report["unknownTerms"] == []
    assert read(job.workset)["units"][0]["reviewStatus"] == "pending"


# Scenario: An empty lookup result cannot be approved, even with a compatible fallback.
# Purpose: Keep the item pending and retain the candidate only as blocked report metadata.
@pytest.mark.parametrize("translation", ["", "Gain 15%"])
def test_InterT31_lookup_missing_is_blocked_with_report_candidate(job, capsys, translation):
    job.save()
    transport = FakeTransport([scripted(translation, lookup=True, unknown=["Gain"])])
    assert job.run(transport) == 0
    unit = read(job.workset)["units"][0]
    assert (unit["reviewStatus"], unit["suggestedZhTwExpression"]) == ("pending", None)
    record = read(job.state)["units"][unit["unitId"]]
    assert (record["status"], record["blockedReason"], record["expression"]) == ("blocked", "lookup_text_missing", None)
    candidate = read(job.summary)["blocked"][0]["fallbackCandidate"]
    assert candidate == {"expression": '"Gain 15%"', "adoption": "english_fallback", "lastFailure": ["lookup_text_missing"], "status": "not_approved"}
    assert read(job.summary)["termReviews"] == []
    assert "未通過，僅供參考" in capsys.readouterr().out
    assert list(job.cache.rglob("*.json")) == []
    assert len(transport.requests) == 1
    assert job.run(FakeTransport([])) == 0


# Scenario: One item passes review while another exhausts corrections in the same batch.
# Purpose: Preserve approved work and cache while keeping the blocked candidate out of both.
def test_InterT32_mixed_approved_and_blocked_resume(job):
    job.add(2, '"Next 20%"')
    job.save()
    transport = FakeTransport([scripted("增加15%"), scripted(), scripted("下一項10%"), scripted("下一項10%")])
    assert job.run(transport) == 0
    first, second = read(job.workset)["units"]
    assert (first["reviewStatus"], first["suggestedZhTwExpression"]) == ("approved", '"增加15%"')
    assert (second["reviewStatus"], second["suggestedZhTwExpression"]) == ("pending", None)
    records = read(job.state)["units"]
    assert records[first["unitId"]]["status"] == "approved"
    assert records[second["unitId"]]["status"] == "blocked"
    cached = [read(path) for path in job.cache.rglob("*.json")]
    assert len(cached) == 1 and cached[0]["result"]["expression"] == '"增加15%"'
    job.save()
    resume = FakeTransport([])
    assert job.run(resume) == 0
    assert resume.requests == []
    assert read(job.workset)["units"][0]["suggestedZhTwExpression"] == '"增加15%"'


# Scenario: All corrections fail a deterministic number check.
# Purpose: Never approve the fallback after exhaustion, including on resume.
def test_InterT33_exhaustion_is_blocked_with_report_candidate(job):
    job.save()
    assert job.run(FakeTransport([scripted("增加10%")] * 3)) == 0
    unit = read(job.workset)["units"][0]
    assert (unit["reviewStatus"], unit["suggestedZhTwExpression"]) == ("pending", None)
    record = read(job.state)["units"][unit["unitId"]]
    assert (record["status"], record["blockedReason"], record["expression"]) == ("blocked", "max_corrections_reached", None)
    assert read(job.summary)["blocked"][0]["fallbackCandidate"]["lastFailure"] == ["number_mismatch"]
    assert list(job.cache.rglob("*.json")) == []
    assert job.run(FakeTransport([])) == 0


# Scenario: A v0.7.0 approved fallback is resumed under the same immutable binding.
# Purpose: Preserve the stored record and accepted bytes without another request.
@pytest.mark.parametrize("adoption", ["existing_zh_tw", "english_fallback"])
def test_InterT34_legacy_approved_fallback_resumes_unchanged(job, adoption):
    unit = job.doc["units"][0]
    raw = '"現有15%"' if adoption == "existing_zh_tw" else '"Gain 15%"'
    if adoption == "existing_zh_tw":
        unit["new"]["zhTwExpression"] = {"raw": raw}
    job.save()
    binding = job.doc["translationBinding"]
    identity = {"worksetSha256": job.doc["immutableContractSha256"], "rulesSha": binding["rulesSha256"],
                "glossarySha": binding["glossarySha256"], "mode": binding["mode"], "model": binding["modelId"]}
    record = {"status": "approved", "expression": raw, "segments": None,
              "termReview": {"reason": "max_corrections_reached", "adoption": adoption, "terms": []},
              "key": unit["key"], "source": '"Gain 15%"'}
    State(job.state, identity).set_unit(unit["unitId"], record)
    transport = FakeTransport([])
    assert job.run(transport) == 0
    assert transport.requests == []
    assert read(job.state)["units"][unit["unitId"]] == record
    assert read(job.workset)["units"][0]["suggestedZhTwExpression"] == raw


# Scenario: A lookup-marked reply passes review, has no usable text, or only fails term review.
# Purpose: Adopt reviewed text and keep failed candidates only in blocked reports.
@pytest.mark.parametrize(("candidate", "previous", "translation", "review_issue", "adopted", "adoption"), [
    (None, None, "替代貼花%s\n{#color(1,2,3)}%d{#reset()}", None,
     r'"替代貼花%s\n{#color(1,2,3)}%d{#reset()}"', "translation"),
    (r"'現有貼花%s\n{#color(1,2,3)}%d{#reset()}'", None, "", None,
     r"'現有貼花%s\n{#color(1,2,3)}%d{#reset()}'", "existing_zh_tw"),
    ('""', r'"舊譯%d\n{#color(1,2,3)}%s{#reset()}"', "", None,
     r'"Alt decal%s\n{#color(1,2,3)}%d{#reset()}"', "english_fallback"),
    ('""', r'"舊版貼花%s\n{#color(1,2,3)}%d{#reset()}"', "", None,
     r'"舊版貼花%s\n{#color(1,2,3)}%d{#reset()}"', "existing_zh_tw"),
    (None, None, "替代貼花%s\n{#color(1,2,3)}%d{#reset()}", "term",
     r'"Alt decal%s\n{#color(1,2,3)}%d{#reset()}"', "english_fallback"),
])
def test_InterT35_lookup_uses_safe_adoption(job, candidate, previous, translation, review_issue, adopted, adoption):
    unit = job.doc["units"][0]
    source = r'"Alt decal%s\n{#color(1,2,3)}%d{#reset()}"'
    unit["new"]["sourceExpression"]["raw"] = source
    for side, existing in (("new", candidate), ("old", previous)):
        unit[side]["zhTwExpression"] = {"raw": existing} if existing is not None else None
    job.save()
    translate = scripted(translation, lookup=True, unknown=["Alt decal"])
    review = scripted(issues=[{"category": review_issue, "detail": "Alt decal"}] if review_issue else [])
    replies = [translate] if not translation else [translate, review] * (3 if review_issue else 1)
    transport = FakeTransport(replies)

    assert job.run(transport) == 0
    report = read(job.summary)
    if adoption != "translation":
        output = read(job.workset)["units"][0]
        assert (output["reviewStatus"], output["suggestedZhTwExpression"]) == ("pending", None)
        blocked, = report["blocked"]
        assert blocked["reason"] == ("max_corrections_reached" if review_issue else "lookup_text_missing")
        assert blocked["fallbackCandidate"]["expression"] == adopted
        assert blocked["fallbackCandidate"]["adoption"] == adoption
        assert blocked["fallbackCandidate"]["status"] == "not_approved"
        assert report["termReviews"] == []
        assert list(job.cache.rglob("*.json")) == []
        assert job.run(FakeTransport([])) == 0
        return
    assert read(job.workset)["units"][0]["suggestedZhTwExpression"] == adopted
    assert report["blocked"] == []
    reason = "max_corrections_reached" if review_issue else "needs_lookup_definition"
    expected = {"unitId": unit["unitId"], "key": unit["key"], "source": source,
                "terms": ["Alt decal"], "translation": adopted, "reason": reason, "adoption": adoption}
    if review_issue:
        expected["lastFailure"] = [{"category": review_issue, "detail": "Alt decal"}]
    assert report["termReviews"] == [expected]
    markdown = job.summary.with_suffix(".md").read_text(encoding="utf-8")
    assert reason in markdown and "Alt decal" in markdown
    job.save()
    assert job.run(FakeTransport([])) == 0
    assert read(job.workset)["units"][0]["suggestedZhTwExpression"] == adopted


# Scenario: An opaque call contains text that the adapter cannot safely rewrite.
# Purpose: Record the untranslated fragment and leave the upstream field bytes alone.
@pytest.mark.parametrize("existing", [None, '"上游譯文"'])
def test_InterT36_opaque_lua_expression_is_preserved(job, existing):
    unit = job.doc["units"][0]
    source = 'Localize("loc_zone_expeditions") .. helper(" Expedition: %s")'
    unit["new"]["sourceExpression"]["raw"] = source
    unit["new"]["zhTwExpression"] = {"raw": existing} if existing else None
    job.save()

    assert job.run(FakeTransport([])) == 0
    output = read(job.workset)["units"][0]
    assert output["reviewStatus"] == "preserved"
    assert output["suggestedZhTwExpression"] is None
    report = read(job.summary)
    assert report["blocked"] == []
    assert report["termReviews"] == [{"unitId": unit["unitId"], "key": unit["key"], "source": source,
                                      "terms": ["Expedition: %s"], "translation": existing or source,
                                      "reason": "complex_expression", "adoption": "preserved_expression"}]


# Scenario: Five synthetic icon-only values have empty zh-tw fields.
# Purpose: Apply the exact source Lua without sending icon-only units to the translator.
def test_InterT37_icon_only_values_are_applied_locally(job):
    sources = ["' \ue000 '", '"\ue001\ue001"', '"\U000f0000"', '"\U0010fffd"',
               r'(" " .. "\u{E002}") .. [[ ]]']
    job.doc["units"].clear()
    for index, source in enumerate(sources):
        job.add(index, source)
        job.doc["units"][-1]["new"]["zhTwExpression"] = {"raw": '""'}
    job.save()
    transport = FakeTransport([])

    assert job.run(transport) == 0
    assert transport.requests == []
    assert read(job.summary)["apiItemCount"] == 0
    assert read(job.summary)["approvedCount"] == 5
    units = read(job.workset)["units"]
    assert [unit["reviewStatus"] for unit in units] == ["approved"] * 5
    assert [unit["suggestedZhTwExpression"] for unit in units] == sources

    job.save()
    assert job.run(FakeTransport([])) == 0
    assert [unit["suggestedZhTwExpression"] for unit in read(job.workset)["units"]] == sources


# Scenario: A translator omits 44 synthetic glyph occurrences from a mixed label.
# Purpose: Give structural feedback before review and write back only the corrected label.
def test_InterT38_mixed_label_is_corrected_before_review_and_writeback(job):
    glyphs = "\ue000\ue001" * 22
    unit = job.doc["units"][0]
    unit["new"]["sourceExpression"]["raw"] = f'"Label {glyphs}"'
    job.save()
    corrected = f"標籤 {glyphs}"
    transport = FakeTransport([scripted("標籤"), scripted(corrected), scripted()])

    assert job.run(transport) == 0
    assert [request.role for request in transport.requests] == ["translator", "translator", "reviewer"]
    assert transport.requests[1].user["units"][0]["feedback"] == ["glyph_mismatch"]
    assert transport.requests[2].user["units"][0]["translation"] == {"s1": corrected}
    assert read(job.workset)["units"][0]["suggestedZhTwExpression"] == f'"{corrected}"'


# Scenario: A lookup returns blank and the current zh-tw is missing the source glyph.
# Purpose: Reject that fallback and retain the previous glyph-compatible zh-tw.
def test_InterT39_lookup_fallback_requires_glyph_compatibility(job):
    unit = job.doc["units"][0]
    unit["new"]["sourceExpression"]["raw"] = '"Label \ue000"'
    unit["new"]["zhTwExpression"] = {"raw": '"標籤"'}
    previous = '"舊標籤 \ue000"'
    unit["old"]["zhTwExpression"] = {"raw": previous}
    job.save()

    assert job.run(FakeTransport([scripted("", lookup=True, unknown=["Label"])])) == 0
    assert read(job.workset)["units"][0]["suggestedZhTwExpression"] is None
    candidate = read(job.summary)["blocked"][0]["fallbackCandidate"]
    assert candidate["adoption"] == "existing_zh_tw"
    assert candidate["expression"] == previous


# Scenario: The proposed text repeatedly changes a literal gameplay value.
# Purpose: Keep the item pending and expose the deterministic failure in the blocked report.
def test_InterT37_exhausted_numeric_text_mismatch_is_reported(job):
    job.save()
    assert job.run(FakeTransport([scripted("增加10%")] * 3)) == 0
    report = read(job.summary)
    assert report["blocked"][0]["fallbackCandidate"]["lastFailure"] == ["number_mismatch"]
    assert report["termReviews"] == []
    assert read(job.workset)["units"][0]["suggestedZhTwExpression"] is None


# Scenario: Corrections end with a semantic rejection, including a previously blocked state.
# Purpose: Report a compatible unapproved candidate and the last failure without caching.
@pytest.mark.parametrize(("existing", "adoption"), [
    (r"'現有貼花{amount}%s\n{#color(1,2,3)}%d{#reset()}'", "existing_zh_tw"),
    (r'"舊版貼花{amount}%d\n{#color(1,2,3)}%s{#reset()}"', "english_fallback"),
])
@pytest.mark.parametrize("legacy", [False, True])
def test_InterT38_exhausted_text_corrections_use_safe_fallback(job, existing, adoption, legacy):
    unit = job.doc["units"][0]
    unit_id = unit["unitId"]
    source = r'"Alt decal{amount}%s\n{#color(1,2,3)}%d{#reset()}"'
    adopted = existing if adoption == "existing_zh_tw" else source
    unit["new"]["sourceExpression"]["raw"] = source
    unit["new"]["zhTwExpression"] = None
    unit["old"]["zhTwExpression"] = {"raw": existing}
    feedback = [{"category": "meaning", "detail": "貼花功能的語意有誤"}]
    translation = scripted("替代貼花{amount}%s\n{#color(1,2,3)}%d{#reset()}")
    review = scripted(issues=feedback)
    job.save()
    if legacy:
        # Seed a v0.7.0 terminal state with the same immutable workset binding.
        binding = job.doc["translationBinding"]
        identity = {"worksetSha256": job.doc["immutableContractSha256"],
                    "rulesSha": binding["rulesSha256"], "glossarySha": binding["glossarySha256"],
                    "mode": binding["mode"], "model": binding["modelId"]}
        State(job.state, identity).set_unit(unit_id, {
            "status": "blocked", "blockedReason": "max_corrections_reached",
            "attempts": 3, "corrections": 2, "feedback": feedback,
        })
        legacy_record = read(job.state)["units"][unit_id]

    transport = FakeTransport([] if legacy else [translation, review] * 3)
    assert job.run(transport) == 0
    output = read(job.workset)["units"][0]
    assert (output["reviewStatus"], output["suggestedZhTwExpression"]) == ("pending", None)
    report = read(job.summary)
    assert report["blocked"] == [{"unitId": unit_id, "reason": "max_corrections_reached",
                                  "fallbackCandidate": {"expression": adopted, "adoption": adoption,
                                                        "lastFailure": feedback, "status": "not_approved"}}]
    assert report["termReviews"] == []
    if legacy:
        assert read(job.state)["units"][unit_id] == legacy_record
    assert "貼花功能的語意有誤" in job.summary.with_suffix(".md").read_text(encoding="utf-8")
    assert list(job.cache.rglob("*.json")) == []
    assert len(transport.requests) == (0 if legacy else 6)
    job.save()
    assert job.run(FakeTransport([])) == 0
    assert read(job.summary)["blocked"] == report["blocked"]


# Scenario: The reviewer rejects structurally valid text without supplying issues.
# Purpose: Keep the candidate blocked and identify the missing reviewer detail in the summary.
def test_InterT39_review_rejection_without_detail_is_reported(job):
    job.save()
    assert job.run(FakeTransport([scripted(), scripted(reject=True)] * 3)) == 0
    report = read(job.summary)
    assert report["blocked"][0]["fallbackCandidate"]["lastFailure"] == ["review_rejected_without_detail"]
    assert report["termReviews"] == []
    assert read(job.workset)["units"][0]["suggestedZhTwExpression"] is None


# Scenario: Source Lua is invalid, or a candidate still violates a structural check.
# Purpose: Leave invalid items pending even when the model marks them as needing lookup.
@pytest.mark.parametrize(("source", "translation", "issue"), [
    ('"Gain %d"', "增加%s", "format_order_mismatch"),
    ('Localize("key") ..', None, "invalid_lua_expression"),
])
def test_InterT40_blocked_remains_pending(job, source, translation, issue):
    unit = job.doc["units"][0]
    unit["new"]["sourceExpression"]["raw"] = source
    job.save()
    replies = [scripted(translation, lookup=True)] * 3 if translation else []
    assert job.run(FakeTransport(replies)) == 0
    report = read(job.summary)
    record = read(job.state)["units"][unit["unitId"]]
    if translation:
        assert issue in record["feedback"]
    assert report["blocked"][0]["reason"] == ("max_corrections_reached" if translation else issue)
    assert report["termReviews"] == []
    assert read(job.workset)["units"][0]["reviewStatus"] == "pending"
    assert list(job.cache.rglob("*.json")) == []
    assert job.run(FakeTransport([])) == 0
    assert read(job.summary)["blocked"] == report["blocked"]


@pytest.mark.parametrize("dry", [True, False])
def test_4_12_budget_and_explicit_override(job, dry):
    for index in range(500):
        job.add(index, '"Gain 15%"')
    job.save()
    flags = ["--dry-run"] if dry else []
    assert job.run(FakeTransport([]), *flags) == 2
    summary = read(job.summary)
    assert summary["status"] == "needs-confirmation"
    assert summary["apiItemCount"] == 501 and summary["estimate"]["estimatedUsd"] > 0
    assert job.run(FakeTransport([scripted()] * 22), "--max-items", "800", *flags) == 0
    assert read(job.summary)["maxItemsOverride"] == 800
    assert ("上限經人工覆寫為 800" in job.summary.with_suffix(".md").read_text(encoding="utf-8"))


# Scenario: A changed English source with existing zh-tw is sent for translation and review.
# Purpose: Verify the two roles receive their own prompt, schema and inputs, with usage recorded separately.
def test_InterT50_translation_and_review_request_shape_and_usage(job):
    job.save()
    transport = FakeTransport([scripted(), scripted()])
    assert job.run(transport) == 0
    translator, reviewer = transport.requests
    assert (translator.role, reviewer.role) == ("translator", "reviewer")
    unit = job.doc["units"][0]
    shared = {"mode": "update", "glossarySha256": job.doc["translationBinding"]["glossarySha256"],
              "glossary": []}
    source = {"unitId": unit["unitId"], "source": {"s1": "Gain 15%"}}
    assert translator.user == {**shared, "units": [{**source, "key": unit["key"],
        "containerPath": unit["containerPath"], "previousEnglish": '"Gain 10%"',
        "previousZhTw": '"增加10%"', "candidateZhTw": '"增加10%"', "feedback": []}]}
    assert reviewer.user == {**shared, "units": [{**source, "translation": {"s1": "增加15%"}}]}
    assert {"unitId", "segments", "unknownTerms", "needsLookupDefinition"} == set(
        translator.schema["properties"]["items"]["items"]["required"])
    assert {"unitId", "verdict", "issues"} == set(reviewer.schema["properties"]["items"]["items"]["required"])
    for request in transport.requests:
        assert request.model == MODEL and request.effort == "medium"
        assert request.max_tokens == 32000
        assert "Sample rules" in request.system
        prompt = SKILL_ROOT / f"assets/api-{request.role}-prompt.md"
        assert request.system.startswith(prompt.read_text(encoding="utf-8-sig").strip())
        assert request.schema["properties"]["items"]["type"] == "array"
    summary = read(job.summary)
    for role in ("translator", "reviewer"):
        assert summary["usage"][role]["cache_creation_input_tokens"] == 50
        assert summary["usage"][role]["requests"] == 1
    assert summary["estimatedUsageUsd"] == pytest.approx(0.00083)
    assert str(job.path) not in job.summary.with_suffix(".md").read_text(encoding="utf-8")
    assert summary["luacAvailable"] is False


def test_4_14_fake_key_never_written_or_logged(job, monkeypatch, capsys, caplog):
    monkeypatch.setenv("ANTHROPIC_API_KEY", WORDS)
    job.save()
    assert job.run(FakeTransport([scripted(), scripted()])) == 0
    job.state.unlink()
    job.add(2, '"Next 20%"')
    job.save()
    assert job.run(FakeTransport([FatalApiError(WORDS)])) == 3
    for path in [job.state, job.summary, job.summary.with_suffix(".md"), *job.cache.rglob("*.json")]:
        assert WORDS not in path.read_text(encoding="utf-8")
    captured = capsys.readouterr()
    assert WORDS not in captured.err + captured.out + caplog.text


def test_4_14_missing_key_and_offline_dry_run(job, monkeypatch):
    monkeypatch.delenv("ANTHROPIC_API_KEY", raising=False)
    job.save()
    assert job.run(None) == 5
    assert job.run(None, "--dry-run") == 0
    assert not job.state.exists()
    assert not job.cache.exists()
    assert read(job.workset)["units"][0]["reviewStatus"] == "pending"

# Scenario: A pure glyph has a valid sidecar and reviewer pass, rejection or API failure.
# Purpose: Only reviewer pass may adopt the exact raw source, with zero translation attempts.
@pytest.mark.parametrize('gameplay', [{'source': r'''(' ' .. "\u{E002}") .. [[ ]]'''}], indirect=True)
@pytest.mark.parametrize('disposition', ['pass', 'context', 'reject', 'api'])
def test_InterT40_contextual_icons_require_review(job, gameplay, disposition):
    unit, evidence, sidecar, lines = gameplay
    sidecar.write_text(json.dumps(evidence), encoding='utf-8')
    job.save()
    source = unit['new']['sourceExpression']['raw']
    issues = ([{'category': 'gameplay_context', 'detail': 'Missing evidence.'}]
              if disposition == 'context' else [])
    answer = (FatalApiError('offline') if disposition == 'api' else
              scripted(issues=issues, reject=disposition == 'reject'))
    transport = FakeTransport([answer])

    assert job.run(transport, '--gameplay-context', str(sidecar)) == (3 if disposition == 'api' else 0)
    assert [r.role for r in transport.requests] == ['reviewer']
    payload = transport.requests[0].user['units'][0]
    assert payload['source'] == payload['translation']
    assert payload['gameplayContext']['references'][0]['excerpt'] == '\n'.join(lines[1:13])
    result = read(job.workset)['units'][0]
    if disposition == 'pass':
        assert result['reviewStatus'] == 'approved'
        assert result['suggestedZhTwExpression'] == source
        assert len(list(job.cache.rglob('*.json'))) == 1
    else:
        reason = {'context': 'gameplay_context_insufficient', 'reject': 'max_corrections_reached',
                  'api': 'api_failed'}[disposition]
        assert result['reviewStatus'] == 'pending'
        assert result['suggestedZhTwExpression'] is None
        assert read(job.summary)['blocked'] == [{'unitId': unit['unitId'], 'reason': reason}]
        assert not list(job.cache.rglob('*.json'))


# Scenario: A contextual glyph and a neutral label exceed a one-item limit or run offline.
# Purpose: Count reviewer-only items in budget and estimate, without transport or writeback.
@pytest.mark.parametrize('gameplay', [{'source': '"\ue000"'}], indirect=True)
@pytest.mark.parametrize('flags,code', [(['--max-items', '1'], 2), (['--dry-run'], 0)])
def test_InterT41_contextual_icon_budget_and_dry_run(job, gameplay, flags, code):
    _, evidence, sidecar, _ = gameplay
    job.add(2, '"Gain 15%"')
    sidecar.write_text(json.dumps(evidence), encoding='utf-8')
    job.save()
    before = job.workset.read_bytes()
    transport = FakeTransport([])

    assert job.run(transport, '--gameplay-context', str(sidecar), *flags) == code
    assert transport.requests == []
    assert job.workset.read_bytes() == before
    assert not job.state.exists()
    assert not list(job.cache.rglob('*.json'))
    summary = read(job.summary)
    assert summary['apiItemCount'] == 2
    assert summary['estimate']['output_tokens'] == 270  # 150 translator + two 60 reviewer


# Scenario: A contextual glyph has a persisted approval or cache from a prior run.
# Purpose: Require review evidence and exact raw source, retaining same-context reuse only.
@pytest.mark.parametrize('gameplay', [{'source': r'''(' ' .. "\u{E002}") .. [[ ]]'''}], indirect=True)
@pytest.mark.parametrize('reuse', ['resume', 'cache', 'legacy', 'changed', 'altered', 'segments'])
def test_InterT42_contextual_icon_reuse_requires_review(job, gameplay, reuse):
    unit, evidence, sidecar, _ = gameplay
    sidecar.write_text(json.dumps(evidence), encoding='utf-8')
    job.save()
    pending = job.workset.read_bytes()
    assert job.run(FakeTransport([scripted()]), '--gameplay-context', str(sidecar)) == 0
    job.workset.write_bytes(pending)
    if reuse in ('legacy', 'altered', 'segments'):
        state = read(job.state)
        record = state['units'][unit['unitId']]
        if reuse == 'legacy':
            record['review'] = None
            record['origin'] = 'icon_only'
        elif reuse == 'altered':
            record['expression'] = '"\ue002"'
        else:
            record['segments'] = {'s1': 'different'}
        job.state.write_text(json.dumps(state), encoding='utf-8')
    if reuse == 'changed':
        evidence['units'][unit['unitId']]['references'][0]['endLine'] = 12
        sidecar.write_text(json.dumps(evidence), encoding='utf-8')
    if reuse == 'cache':
        job.state = job.path / 'fresh-state.json'
    transport = FakeTransport([])

    assert job.run(transport, '--gameplay-context', str(sidecar)) == (4 if reuse in ('legacy', 'changed', 'altered', 'segments') else 0)
    assert transport.requests == []
    if reuse in ('legacy', 'changed', 'altered', 'segments'):
        assert job.workset.read_bytes() == pending
    else:
        assert read(job.workset)['units'][0]['suggestedZhTwExpression'] == unit['new']['sourceExpression']['raw']
    if reuse == 'changed':
        job.state = job.path / 'changed-state.json'
        transport = FakeTransport([scripted()])
        assert job.run(transport, '--gameplay-context', str(sidecar)) == 0
        assert [r.role for r in transport.requests] == ['reviewer']
        assert read(job.summary)['cacheHitCount'] == 0

# Scenario: A reviewed contextual glyph containing a Lua carriage-return escape is reused.
# Purpose: Resume and cache preserve the exact approved expression without another request.
@pytest.mark.parametrize('gameplay', [{'source': '"\ue000' + r'\r"'}], indirect=True)
@pytest.mark.parametrize('reuse', ['resume', 'cache'])
def test_InterT42_contextual_icon_escaped_cr_reuses_approval(job, gameplay, reuse):
    # Given
    unit, evidence, sidecar, _ = gameplay
    sidecar.write_text(json.dumps(evidence), encoding='utf-8')
    job.save()
    pending = job.workset.read_bytes()
    initial = FakeTransport([scripted()])
    assert job.run(initial, '--gameplay-context', str(sidecar)) == 0
    assert [request.role for request in initial.requests] == ['reviewer']
    assert read(job.workset)['units'][0]['suggestedZhTwExpression'] == unit['new']['sourceExpression']['raw']

    # When
    job.workset.write_bytes(pending)
    if reuse == 'cache':
        job.state = job.path / 'fresh-state.json'
    transport = FakeTransport([])

    # Then
    assert job.run(transport, '--gameplay-context', str(sidecar)) == 0
    assert transport.requests == []
    assert read(job.workset)['units'][0]['suggestedZhTwExpression'] == unit['new']['sourceExpression']['raw']
    if reuse == 'cache':
        assert read(job.summary)['cacheHitCount'] == 1


# Scenario: A mixed batch contains a contextual glyph and a normal translation.
# Purpose: Preserve ordinary translator routing while reviewing the glyph exactly once.
@pytest.mark.parametrize('gameplay', [{'source': '"\ue000"'}], indirect=True)
def test_InterT43_contextual_icon_keeps_mixed_batch_routes(job, gameplay):
    _, evidence, sidecar, _ = gameplay
    job.add(2, '"Gain 15%"')
    sidecar.write_text(json.dumps(evidence), encoding='utf-8')
    job.save()
    transport = FakeTransport([scripted(), scripted(), scripted()])

    assert job.run(transport, '--gameplay-context', str(sidecar)) == 0
    assert [r.role for r in transport.requests] == ['reviewer', 'translator', 'reviewer']
    assert [len(r.user['units']) for r in transport.requests] == [1, 1, 1]
    units = read(job.workset)['units']
    assert [u['suggestedZhTwExpression'] for u in units] == ['"\ue000"', '"增加15%"']


# Scenario: An unreviewed or altered contextual glyph cache entry is encountered.
# Purpose: Ignore invalid cache evidence and obtain a fresh reviewer pass.
@pytest.mark.parametrize('gameplay', [{'source': r'''(' ' .. "\u{E002}") .. [[ ]]'''}], indirect=True)
@pytest.mark.parametrize('fault', ['legacy', 'altered', 'segments'])
def test_InterT44_contextual_icon_invalid_cache_is_reviewed(job, gameplay, fault):
    unit, evidence, sidecar, _ = gameplay
    sidecar.write_text(json.dumps(evidence), encoding='utf-8')
    job.save()
    pending = job.workset.read_bytes()
    assert job.run(FakeTransport([scripted()]), '--gameplay-context', str(sidecar)) == 0
    cached, = job.cache.rglob('*.json')
    document = read(cached)
    if fault == 'legacy':
        document['result']['review'] = None
    elif fault == 'altered':
        document['result']['expression'] = '"\ue002"'
    else:
        document['result']['segments'] = {'s1': 'different'}
    cached.write_text(json.dumps(document), encoding='utf-8')
    job.state = job.path / 'fresh-state.json'
    job.workset.write_bytes(pending)
    transport = FakeTransport([scripted()])

    assert job.run(transport, '--gameplay-context', str(sidecar)) == 0
    assert [r.role for r in transport.requests] == ['reviewer']
    assert read(job.summary)['cacheHitCount'] == 0
    assert read(job.workset)['units'][0]['suggestedZhTwExpression'] == unit['new']['sourceExpression']['raw']

# Scenario: A contextual glyph has missing/invalid evidence or fails Lua validation.
# Purpose: Deterministic blockers take precedence over reviewer-only dispatch.
@pytest.mark.parametrize('gameplay', [{'source': '"\ue000"'}], indirect=True)
@pytest.mark.parametrize('fault,reason', [('absent', 'gameplay_context_missing'),
                                         ('source', 'gameplay_context_invalid'),
                                         ('lua', 'invalid_lua_expression')])
def test_InterT45_contextual_icon_preflight_blocks_transport(job, gameplay, monkeypatch, fault, reason):
    unit, evidence, sidecar, _ = gameplay
    if fault == 'source':
        unit['new']['sourceExpression']['startByte'] += 1
    sidecar.write_text(json.dumps(evidence), encoding='utf-8')
    job.save()
    previous = job.workset.read_bytes()
    luac = Luac(None)
    if fault == 'lua':
        monkeypatch.setattr(luac, 'accepts', lambda _: False)
    flags = [] if fault == 'absent' else ['--gameplay-context', str(sidecar)]
    transport = FakeTransport([])

    assert job.run(transport, *flags, luac=luac) == 0
    assert transport.requests == []
    assert job.workset.read_bytes() == previous
    assert read(job.summary)['blocked'] == [{'unitId': unit['unitId'], 'reason': reason}]

# Scenario: A dry-run mixes reviewer-only and translator/reviewer units in one batch.
# Purpose: Estimate both actual reviewer envelopes rather than one combined request.
@pytest.mark.parametrize('gameplay', [{'source': '"\ue000"'}], indirect=True)
def test_InterT46_contextual_icon_estimate_matches_split_requests(job, gameplay):
    _, evidence, sidecar, _ = gameplay
    sidecar.write_text(json.dumps(evidence), encoding='utf-8')
    job.add(2, '"Gain 15%"')
    job.save()
    pending = job.workset.read_bytes()
    transport = FakeTransport([scripted(), scripted(), scripted()])
    assert job.run(transport, '--gameplay-context', str(sidecar)) == 0
    expected = 0
    for request in transport.requests:
        payload = copy.deepcopy(request.user)
        if request.role == 'reviewer':
            for row in payload['units']:
                row['translation'] = row['source']
        expected += (len((request.system + json.dumps(payload, ensure_ascii=False)).encode('utf-8')) + 3) // 4
    job.workset.write_bytes(pending)
    job.state = job.path / 'preview-state.json'
    job.cache = job.path / 'preview-cache'

    assert job.run(FakeTransport([]), '--gameplay-context', str(sidecar), '--dry-run') == 0
    assert read(job.summary)['estimate']['input_tokens'] == expected


# Scenario: A completed blocked lookup writes its candidate to strict cp1252 stdout and resumes.
# Purpose: Preserve the completed report and pending state even when stdout cannot encode Chinese.
def test_InterT47_blocked_summary_survives_strict_cp1252_stdout(job, monkeypatch):
    # Given
    job.save()
    markdown = job.summary.with_suffix(".md")
    markdown.write_text("sentinel", encoding="utf-8")
    transport = FakeTransport([scripted("", lookup=True, unknown=["Gain"])])
    buffer = io.BytesIO()
    stream = io.TextIOWrapper(buffer, encoding="cp1252", errors="strict", newline="\n")

    # When
    with monkeypatch.context() as patch:
        patch.setattr(sys, "stdout", stream)
        result = job.run(transport)
        stream.flush()
    raw = buffer.getvalue()
    stream.detach()

    # Then
    assert result == 0
    report = read(job.summary)
    assert report["status"] == "completed"
    candidate = report["blocked"][0]["fallbackCandidate"]
    unit = read(job.workset)["units"][0]
    diagnostic = f"  - {unit['unitId']}：未通過，僅供參考 — {candidate['expression']}\n"
    assert raw == diagnostic.encode("cp1252", errors="backslashreplace")
    assert b"\\u" in raw
    assert diagnostic.rstrip() in markdown.read_text(encoding="utf-8")
    assert (unit["reviewStatus"], unit["suggestedZhTwExpression"]) == ("pending", None)
    record = read(job.state)["units"][unit["unitId"]]
    assert (record["status"], record["blockedReason"], record["expression"]) == ("blocked", "lookup_text_missing", None)
    assert list(job.cache.rglob("*.json")) == []
    resume = FakeTransport([])
    with monkeypatch.context() as patch:
        patch.setattr(sys, "stdout", io.StringIO())
        assert job.run(resume) == 0
    assert resume.requests == []
