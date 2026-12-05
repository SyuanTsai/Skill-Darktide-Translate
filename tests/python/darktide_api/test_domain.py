import io
import sys
import json
import os
from pathlib import Path
from types import SimpleNamespace

import pytest

from checks import Luac, strip_unexpected_outer_quotes, validate
from glossary import Glossary
from lua_template import ComplexExpression, Template, decode_string, tokenize
from summary import write_summary


@pytest.mark.parametrize("value", ['"', "\\", "]]", '" .. os.execute("x") .. "', "\r", "\0"])
def test_4_5_lua_special_inputs(value):
    template = Template.parse('"one" .. identifier')
    if value in ("\r", "\0"):
        with pytest.raises(ValueError):
            template.render({"s1": value})
    else:
        tokens = tokenize(template.render({"s1": value}))
        assert decode_string(tokens[0].text) == value
        assert [token.text for token in tokens[1:]] == ["..", "identifier"]


@pytest.mark.parametrize("expression", [
    'some_variable', 'Localize("key") .. "sentence"', '"a" .. lookup("key")',
    '"a" .. helper(1, "key")', '"unclosed', '"a" @ "b"', '"a"; doSomething()',
    '"a" ..', '"a" "b"', 'lookup "key" .. "sentence"',
])
def test_4_5_complex_expressions(expression):
    with pytest.raises(ComplexExpression):
        Template.parse(expression)


@pytest.mark.parametrize("expression", [
    'lookup["weapon_name"] .. " damage"',
    '{ ["key"] = "text" }',
    'lookup[format("%s", name)] .. " text"',
    'lookup[format("%s", k)] .. " x"',
    '{ [format("%s", name)] = "text" }',
    'Localize(prefix .. "weapon_name")',
    'Localize(("k"))',
    'Localize(format("%s", name)) .. " text"',
    'Localize(string.format("%s_key", x))',
    'string.format("%s", Localize("k"))',
    'f(a, b .. "k")',
    'f{ name = "k" }',
])
def test_lookup_keys_and_unknown_call_strings_are_complex(expression):
    with pytest.raises(ComplexExpression):
        Template.parse(expression)


@pytest.mark.parametrize(("expression", "expected"), [
    ('{ name = "text" }', {"s1": "text"}),
    ('Localize(x) .. " text"', {"s1": " text"}),
    ('string.format("%s", name) .. " text"', {"s1": "%s", "s2": " text"}),
])
def test_translatable_strings_follow_call_context(expression, expected):
    assert Template.parse(expression).segments == expected


@pytest.mark.parametrize(("expression", "groups"), [
    ('string.format(("a %s" .. " b %d"), name, count) .. format "%i"',
     (("s1", "s2"), ("s3",))),
    ('("a %s" .. " b %d"):format(name, count) .. " text"', (("s1", "s2"),)),
    ('format("%s", format("%d", count)) .. " text"', (("s1",), ("s2",))),
])
def test_format_groups_survive_render(expression, groups):
    template = Template.parse(expression)
    assert template.format_groups == groups
    rendered = template.render({key: f"new {value}" for key, value in template.segments.items()})
    assert Template.parse(rendered).format_groups == groups


def test_format_placeholders_stay_in_their_call(terms):
    template = Template.parse('string.format("%s", name) .. string.format("%d", count)')
    _, issues = validate(template, {"s1": "%s %d", "s2": ""}, terms, Luac(None))
    assert issues == ["format_order_mismatch"]
    assert validate(template, {"s1": "Name %s", "s2": " Count %d"}, terms, Luac(None))[1] == []


def test_format_placeholders_can_move_within_a_concatenated_argument(terms):
    template = Template.parse('format(("a %s" .. " b %d"), name, count) .. format("%i", total)')
    within = {"s1": "a", "s2": " %s %d", "s3": "%i"}
    across = {"s1": "a", "s2": " %s", "s3": "%d %i"}
    assert validate(template, within, terms, Luac(None))[1] == []
    assert validate(template, across, terms, Luac(None))[1] == ["format_order_mismatch"]


def test_format_placeholders_can_move_into_a_parenthesized_literal(terms):
    template = Template.parse('format("a %s" .. (" b %d"), name, count)')
    assert template.format_groups == (("s1", "s2"),)
    assert validate(template, {"s1": "甲", "s2": " %s %d"}, terms, Luac(None)) == (
        'format("甲" .. (" %s %d"), name, count)', [],
    )


# Scenario: A translation edits printf arguments in a literal or an explicit format call.
# Purpose: Protect argument types and order, including strings formatted outside the expression.
@pytest.mark.parametrize(("expression", "segments", "expected"), [
    ('" text"', {"s1": " text %d"}, True),
    ('" text %d"', {"s1": " text"}, True),
    ('" text %s %d"', {"s1": " text %d %s"}, True),
    ('" text"', {"s1": " text %%"}, False),
    ('format("%s", name) .. " text"', {"s1": "", "s2": "%s text"}, True),
    ('format("%s", " text")', {"s1": "", "s2": "%s text"}, True),
    ('("%s %d"):format(name, count)', {"s1": "%d %s"}, True),
])
def test_UnitT25_printf_changes_outside_format_and_in_method_receivers(expression, segments, expected, terms):
    _, issues = validate(Template.parse(expression), segments, terms, Luac(None))
    assert issues.count("format_order_mismatch") == int(expected)


def test_4_5_long_strings_and_format():
    template = Template.parse("string.format([=[Hello %s]=], user) .. [[!]] .. 'ok'")
    assert template.segments == {"s1": "Hello %s", "s2": "!", "s3": "ok"}
    assert template.render({"s1": "你好 %s", "s2": "！", "s3": "好"}) == (
        'string.format("你好 %s", user) .. "！" .. "好"')


def test_4_5_scanner_number_tokens_and_original_trivia():
    raw = '"Speed" -- comment\r\n .. string.format("%s", 1e-3)'
    template = Template.parse(raw)
    assert [token.text for token in tokenize(raw)][-4:] == ["1e", "-", "3", ")"]
    assert template.render({"s1": "速度", "s2": "%s"}) == (
        '"速度" -- comment\r\n .. string.format("%s", 1e-3)')


@pytest.fixture
def terms():
    return Glossary.parse((Path(__file__).parent / "fixtures/terms.md").read_text(encoding="utf-8"))


# Scenario: One wrapper spans translated segments on both sides of a Lua variable.
# Purpose: Remove just the extra quotes while preserving whitespace and token structure.
def test_UnitT10_outer_quote_removal_preserves_lua_segments(terms):
    template = Template.parse('" " .. "Gain " .. amount .. " now" .. " "')
    segments = {"s4": " ", "s3": "現在” ", "s2": " “增加", "s1": " "}

    normalized, warnings = strip_unexpected_outer_quotes(template, segments)

    assert warnings == ["unexpected_outer_double_quotes"]
    assert normalized == {"s1": " ", "s2": " 增加", "s3": "現在 ", "s4": " "}
    assert segments["s2"] == " “增加" and segments["s3"] == "現在” "
    assert validate(template, normalized, terms, Luac(None)) == ('" " .. " 增加" .. amount .. "現在 " .. " "', [])


def test_ac3_exact_glossary_and_scoped_checks(terms):
    assert "glossary_term_missing" in validate(Template.parse('"Weakspot"'), {"s1": "弱處"}, terms, Luac(None))[1]
    assert validate(Template.parse('"Finesse"'), {"s1": "靈巧傷害"}, terms, Luac(None))[1] == []


# Scenario: Lua segments contain pure or mixed private-use text and receive candidate translations.
# Purpose: Require exact icon-only values and preserve the glyph sequence in each Lua segment.
@pytest.mark.parametrize(("source", "segments", "issues"), [
    ('" \ue000\ue001\ue000 "', {"s1": " \ue000\ue001\ue000 "}, []),
    ('" \ue000 "', {"s1": "\ue000"}, ["glyph_mismatch"]),
    ('"\ue000 \ue001"', {"s1": "\ue000\ue001"}, ["glyph_mismatch"]),
    ('"\ue000"', {"s1": "圖示\ue000"}, ["glyph_mismatch"]),
    ('"\ue000"', {"s1": ""}, ["glyph_mismatch"]),
    ('"Label \ue000"', {"s1": "標籤\ue000"}, []),
    ('"Label \ue000"', {"s1": "標籤"}, ["glyph_mismatch"]),
    ('"Label"', {"s1": "標籤\ue000"}, ["glyph_mismatch"]),
    ('"Label \ue000"', {"s1": "標籤\ue001"}, ["glyph_mismatch"]),
    ('"Label \ue000\ue000"', {"s1": "標籤\ue000"}, ["glyph_mismatch"]),
    ('"Label \ue000\ue001\ue000"', {"s1": "標籤\ue000\ue000\ue001"}, ["glyph_mismatch"]),
    ('"Label \U000f0000\U0010fffd"', {"s1": "標籤\U000f0000\U0010fffd"}, []),
    ('"Label \U000f0000\U0010fffd"', {"s1": "標籤\U000f0000"}, ["glyph_mismatch"]),
    ('"\ue000" .. amount .. " Label"', {"s1": "\ue000", "s2": " 標籤"}, []),
    ('"\ue000" .. amount .. " Label"', {"s1": "", "s2": "\ue000 標籤"}, ["glyph_mismatch"]),
    ('"\ue000" .. amount .. ""', {"s1": "\ue000前", "s2": "後"}, []),
    ('("\ue000")()', {"s1": "\ue000前"}, []),
    ('"Weakspot \ue000"', {"s1": "弱處\ue000"}, ["glossary_term_missing"]),
])
def test_UnitT30_private_use_glyphs_stay_unchanged_in_their_lua_segments(source, segments, issues, terms):
    template = Template.parse(source)

    rendered, actual = validate(template, segments, terms, Luac(None))

    assert actual == issues
    if not issues:
        assert Template.parse(rendered).segments == segments


def assert_reference_terms(glossary):
    for text, count in {"Finesse": 2, "Flamer": 2, "Damage vs Maniacs": 3,
                        "Damage vs Groaners and Poxwalkers": 3, "Run 'n' Gun": 1,
                        "Run and Gun": 1, "Perils of the Warp": 2}.items():
        entries = glossary.match(text)
        assert len(entries) == count, (text, entries)
    assert all(entry.translation != "反噬" for entry in glossary.match("Perils of the Warp"))
    assert {entry.translation for entry in glossary.match("PERILS")} == {"反噬"}


def test_4_6_glossary_cases(terms):
    assert_reference_terms(terms)
    assert len(terms.match("Companion")) == 2
    assert not terms.match("superfinesse")


def test_4_6_live_glossary_smoke():
    root = os.environ.get("DARKTIDE_MODS_ROOT")
    if not root:
        pytest.skip("需設定 DARKTIDE_MODS_ROOT")
    glossary = Glossary.parse((Path(root) / "Referneces/Translation.md").read_text(encoding="utf-8-sig"))
    assert len(glossary.entries) > 1000
    assert_reference_terms(glossary)


@pytest.mark.parametrize(("changed", "reason"), [
    ("{name}", "placeholder_mismatch"), ("{name:%s}", "placeholder_mismatch"),
    ("{name:%d}", "placeholder_mismatch"), ("%s", "placeholder_mismatch"),
    ("%d", "placeholder_mismatch"), ("%i", "placeholder_mismatch"),
    ("%.1f", "placeholder_mismatch"), ("%%", "placeholder_mismatch"),
    ("{#color(255,0,0)}", "markup_mismatch"), ("{#reset()}", "markup_mismatch"),
    ("\n", "newline_mismatch"), ("-2.5%", "number_mismatch"),
])
def test_ac4_structure(changed, reason, terms):
    text = "{name} {name:%s} {name:%d} %s %d %i %.1f %% {#color(255,0,0)}x{#reset()}\n -2.5% {damage:%s}{damage:%s}"
    template = Template.parse('"' + text.replace("\n", "\\n") + '"')
    assert validate(template, {"s1": text}, terms, Luac(None))[1] == []
    assert reason in validate(template, {"s1": text.replace(changed, "", 1)}, terms, Luac(None))[1]


def test_unpaired_source_markup_preserves_token_sequence(terms):
    template = Template.parse('"{#color(255,0,0)}English"')
    assert validate(template, {"s1": "{#color(255,0,0)}譯文"}, terms, Luac(None))[1] == []


def test_4_4_format_order_controls_and_numbers(terms):
    assert "format_order_mismatch" in validate(Template.parse('string.format("%s %d", a,b)'),
                                              {"s1": "%d %s"}, terms, Luac(None))[1]
    assert "invalid_control_character" in validate(Template.parse('"A"'),
                                                    {"s1": "甲\x85"}, terms, Luac(None))[1]
    assert validate(Template.parse('"x2"'), {"s1": "2 倍"}, terms, Luac(None))[1] == []


@pytest.mark.parametrize("available", [True, False])
def test_4_5_optional_luac(available, terms):
    calls = []
    def runner(argv, **kwargs):
        assert argv[1] == "-p"
        calls.append(Path(argv[2]).read_text(encoding="utf-8"))
        return type("Result", (), {"returncode": 1})()

    luac = Luac("luac" if available else None, runner)
    _, issues = validate(Template.parse('"one"'), {"s1": "一"}, terms, luac)
    assert luac.available == available
    assert calls == (['return { x = "一" }\n'] if available else [])
    assert ("luac_syntax_error" in issues) == available


# Scenario: Two BLOCKED records are summarized in insertion order, with only A carrying a failed fallback candidate.
# Purpose: Keep the candidate and its last failure under A while preserving JSON order and completed stdout diagnostics.
@pytest.mark.parametrize("encoding", [None, "utf-8", "cp1252"])
def test_UnitT40_blocked_markdown_keeps_details_with_own_item(tmp_path, capsys, monkeypatch, encoding):
    # Given
    summary_path = tmp_path / "summary.json"
    candidate = {
        "expression": "A candidate",
        "status": "not_approved",
        "lastFailure": [{"category": "lookup_text_missing", "detail": "A last failure"}],
    }
    records = {
        "A": {"status": "blocked", "blockedReason": "lookup_text_missing", "fallbackCandidate": candidate},
        "B": {"status": "blocked", "blockedReason": "needs_lookup_definition"},
    }
    usage_row = {
        "requests": 0,
        "retries": 0,
        "input_tokens": 0,
        "output_tokens": 0,
        "cache_creation_input_tokens": 0,
        "cache_read_input_tokens": 0,
    }
    usage = SimpleNamespace(
        data={"translator": usage_row.copy(), "reviewer": usage_row.copy()},
        cost=lambda prices: 0.0,
    )
    report = {
        "status": "completed",
        "mode": "synthetic",
        "model": "synthetic",
        "rulesSha256": "rules",
        "glossarySha256": "glossary",
        "apiItemCount": 2,
        "batchCount": 1,
        "maxItems": 10,
        "maxItemsOverride": None,
        "estimate": {"input_tokens": 0, "output_tokens": 0, "estimatedUsd": 0.0},
        "nonAiCount": 0,
        "luacAvailable": False,
        "rulesManifest": [],
    }

    # When
    write_summary(summary_path, report, records, usage, {})
    captured = capsys.readouterr()

    # Then
    markdown = summary_path.with_suffix(".md").read_text(encoding="utf-8")
    blocked_lines = markdown.split("### BLOCKED 項目\n\n", 1)[1].split("\n\n", 1)[0].splitlines()
    assert blocked_lines == [
        "- A — 缺少查詞譯文（lookup_text_missing）",
        "  - A：未通過，僅供參考 — A candidate",
        "    - 最後一次失敗：lookup\\_text\\_missing：A last failure",
        "- B — 需要 lookup 定義（needs_lookup_definition）",
    ]
    saved_report = json.loads(summary_path.read_text(encoding="utf-8"))
    assert [(item["unitId"], item["reason"]) for item in saved_report["blocked"]] == [
        ("A", "lookup_text_missing"),
        ("B", "needs_lookup_definition"),
    ]
    assert saved_report["blocked"][0]["fallbackCandidate"] == candidate
    assert "fallbackCandidate" not in saved_report["blocked"][1]
    assert captured.out == "  - A：未通過，僅供參考 — A candidate\n"
    assert captured.err == ""

    if encoding is None:
        return

    # When: write the same report through a real strict encoded stream.
    encoded_path = tmp_path / encoding / "summary.json"
    encoded_path.parent.mkdir()
    buffer = io.BytesIO()
    stream = io.TextIOWrapper(buffer, encoding=encoding, errors="strict", newline="\n")
    with monkeypatch.context() as patch:
        patch.setattr(sys, "stdout", stream)
        write_summary(encoded_path, report, records, usage, {})
        stream.flush()
    raw = buffer.getvalue()
    stream.detach()

    # Then: only unrepresentable stdout characters are escaped; report bytes are unchanged.
    expected = captured.out.encode(encoding, errors="backslashreplace")
    assert raw == expected
    if encoding == "cp1252":
        assert b"\\u" in raw and "—".encode(encoding) in raw
    assert encoded_path.read_bytes() == summary_path.read_bytes()
    assert encoded_path.with_suffix(".md").read_bytes() == summary_path.with_suffix(".md").read_bytes()


# Scenario: A completed BLOCKED candidate contains a single non-whitespace control character.
# Purpose: Escape only stdout controls while retaining report data and the encoded visible text.
@pytest.mark.parametrize("encoding", ["utf-8", "cp1252"])
@pytest.mark.parametrize("status,has_candidate", [("completed", True), ("dry-run", True), ("completed", False)])
def test_UnitT41_blocked_diagnostic_escapes_controls_only_on_stdout(monkeypatch, encoding, status, has_candidate):
    # Given
    import summary

    control = chr(1)
    candidate = {"expression": "before" + control + "after\\literal", "status": "not_approved",
                 "lastFailure": [{"category": "failure", "detail": "detail" + control}]}
    record = {"status": "blocked", "blockedReason": "lookup_text_missing"}
    if has_candidate:
        record["fallbackCandidate"] = candidate
    row = dict.fromkeys(("requests", "retries", "input_tokens", "output_tokens",
                         "cache_creation_input_tokens", "cache_read_input_tokens"), 0)
    usage = SimpleNamespace(data={"translator": row.copy(), "reviewer": row.copy()}, cost=lambda _: 0.0)
    report = {"status": status, "mode": "synthetic", "model": "synthetic", "rulesSha256": "rules",
              "glossarySha256": "glossary", "apiItemCount": 1, "batchCount": 1, "maxItems": 10,
              "maxItemsOverride": None, "estimate": {"input_tokens": 0, "output_tokens": 0,
              "estimatedUsd": 0.0}, "nonAiCount": 0, "luacAvailable": False, "rulesManifest": []}
    saved = {}
    buffer = io.BytesIO()
    stream = io.TextIOWrapper(buffer, encoding=encoding, errors="strict", newline="\n")

    # When
    with monkeypatch.context() as patch:
        patch.setattr(summary, "atomic_json", lambda path, value: saved.update(json=json.dumps(value, ensure_ascii=False).encode("utf-8")))
        patch.setattr(summary, "atomic_text", lambda path, value: saved.update(markdown=value.encode("utf-8")))
        patch.setattr(sys, "stdout", stream)
        write_summary(Path("summary.json"), report, {"A": record}, usage, {})
        stream.flush()
    raw = buffer.getvalue()
    stream.detach()

    # Then: Boolean assertions prevent raw control data appearing in failure diagnostics.
    expected = ("  - A：未通過，僅供參考 — before\\x01after\\\\literal\n"
                .encode(encoding, errors="backslashreplace")) if status == "completed" and has_candidate else b""
    assert (raw == expected) is True
    assert (control.encode() not in raw) is True
    decoded = json.loads(saved["json"].decode("utf-8"))
    assert (decoded["blocked"][0].get("fallbackCandidate") == (candidate if has_candidate else None)) is True
    if has_candidate:
        assert (candidate["expression"].replace("\\", "\\\\").encode("utf-8") in saved["markdown"]) is True
        assert (("detail" + control).encode("utf-8") in saved["markdown"]) is True
