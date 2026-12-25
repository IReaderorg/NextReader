use super::*;

fn rule(id: &str, kind: RuleKind, source: &str, target: &str) -> TextRule {
    TextRule {
        id: id.into(),
        kind,
        source: source.into(),
        target: target.into(),
        enabled: true,
        match_case: false,
        is_regex: false,
        book_id: None,
        term_type: TermType::Custom,
        note: String::new(),
    }
}

#[test]
fn repeated_matches_only_move_exact_image_boundaries() {
    let rules = [
        rule("first", RuleKind::Replacement, "ab", "x"),
        rule("second", RuleKind::Replacement, "/", "水"),
    ];
    let text = "🐚ab/ab";
    let mut positions = [0, 4, 5, 6, 6, 7, 8, 9].map(Some);
    let display = apply_with_offsets(&rules, 1, text, false, &mut positions).expect("mapped");
    assert_eq!(display, "🐚x水x");
    assert_eq!(display, apply(&rules, 1, text, false).expect("ordinary"));
    assert_eq!(
        positions,
        [
            Some(0),
            Some(4),
            None,
            Some(5),
            Some(5),
            Some(8),
            None,
            Some(9)
        ]
    );
}

#[test]
fn line_removal_trim_and_collapsed_blanks_keep_only_retained_spans() {
    let rules = [rule("ad", RuleKind::Filter, "ad", "")];
    let text = "  水\nad\n\n\n\n🐚  ";
    let mut positions = [0, 2, 5, 7, 9, 12, 16, 18].map(Some);
    let display = apply_with_offsets(&rules, 1, text, false, &mut positions).expect("filtered");
    assert_eq!(display, "水\n\n🐚");
    assert_eq!(display, apply(&rules, 1, text, false).expect("ordinary"));
    assert_eq!(
        positions,
        [None, Some(0), Some(3), None, None, Some(5), Some(9), None]
    );
}

#[test]
fn a_byte_identical_match_does_not_invalidate_an_interior_boundary() {
    let rules = [
        rule("same", RuleKind::Replacement, "ab", "ab"),
        rule("longer", RuleKind::Replacement, "Q", "QQ"),
    ];
    let mut positions = [Some(1), None, Some(2), Some(3)];
    let display = apply_with_offsets(&rules, 1, "abQ", false, &mut positions).expect("mapped");
    assert_eq!(display, "abQQ");
    assert_eq!(positions, [Some(1), None, Some(2), Some(4)]);
}

#[test]
fn text_only_chapters_keep_their_earlier_json_shape() {
    let old = serde_json::json!({"title":"Heading","original":"Plain","display":null});
    let value: PreparedChapter = serde_json::from_value(old.clone()).expect("earlier response");
    assert!(value.images.is_none());
    assert_eq!(serde_json::to_value(value).expect("unchanged"), old);
}

#[test]
fn filters_run_first_replacements_in_order_then_one_longest_glossary_pass() {
    use RuleKind::*;
    let rules = [
        rule("a", Replacement, "Xi", "Azure"),
        rule("b", Glossary, "Azure", "Sky"),
        rule("c", Glossary, "Azure Palace", "Citadel"),
        rule("d", Glossary, "Citadel", "Castle"),
        TextRule {
            book_id: Some(4),
            ..rule("e", Glossary, "Azure", "Ocean")
        },
        rule("f", Filter, "Ads", ""),
    ];
    let text = "Xi Palace, Xi\nAdS";
    assert_eq!(
        apply(&rules, 4, text, false).expect("reading"),
        "Azure Palace, Azure"
    );
    assert_eq!(
        apply(&rules, 4, text, true).expect("translation"),
        "Citadel, Ocean"
    );
    assert_eq!(
        apply(&rules, 5, text, true).expect("global"),
        "Citadel, Sky"
    );
}

fn pattern(id: &str, source: &str) -> TextRule {
    TextRule {
        is_regex: true,
        ..rule(id, RuleKind::Filter, source, "")
    }
}

#[test]
fn literal_deletion_case_matching_and_order_preserve_replacement_text_verbatim() {
    use RuleKind::Replacement as R;
    let rules = [
        rule("1", R, "Ad.*", ""),
        rule("2", R, "sun", "moon"),
        rule("3", R, "moon", "star"),
        TextRule {
            match_case: true,
            ..rule("4", R, "A.B", "Exact")
        },
        TextRule {
            enabled: false,
            ..rule("5", R, "wrong", "ignore")
        },
        rule("6", R, "ÉLÈVE", "$0\\$1"),
        rule("7", R, "Σ", "sigma"),
    ];
    assert_eq!(
        apply(&rules, 5, "Ad.*SUN A.B a.b wrong élève ςσΣ", false).expect("literal"),
        "star Exact a.b wrong $0\\$1 sigmasigmasigma"
    );
}

#[test]
fn enabled_local_overrides_and_nonmatching_scopes_do_not_break_global_first_order() {
    use RuleKind::Replacement as R;
    let rules = [
        TextRule {
            book_id: Some(2),
            ..rule("b", R, "World", "Earth")
        },
        rule("a", R, "Town", "World"),
        TextRule {
            book_id: Some(8),
            ..rule("c", R, "TOWN", "Village")
        },
        TextRule {
            book_id: Some(4),
            enabled: false,
            ..rule("d", R, "town", "never")
        },
    ];
    for (id, expected) in [(2, "Earth"), (8, "Village"), (4, "World")] {
        assert_eq!(apply(&rules, id, "TOWN", false).expect("scope"), expected);
    }
}

#[test]
fn line_filters_match_without_terminators_and_only_collapse_after_removing_lines() {
    let rules = [
        rule("literal", RuleKind::Filter, "Read latest chapters at", ""),
        pattern("note", r"^\[TN:.*\]$"),
        rule("after", RuleKind::Replacement, "hero", "Elena"),
    ];
    let chapter = "  The hero walked in.\r\n\r\nRead LATEST chapters at spam.example\r\n\n[tn: editor note here]\n\nThe hero smiled. \n";
    assert_eq!(
        apply(&rules, 1, chapter, false).expect("filter"),
        "The Elena walked in.\n\nThe Elena smiled."
    );
    let raw = "  Kept \r\n\r\n\n[other]\n\n";
    assert_eq!(apply(&rules, 1, raw, false).expect("unchanged"), raw);
    assert_eq!(
        apply(&rules, 1, "\n\r\n[tn:a]\r\n", false).expect("all"),
        ""
    );
    assert_eq!(
        apply(&rules, 1, "a\r\n[tn:a]\r\nb", false).expect("keep crlf"),
        "a\r\nb"
    );
}

#[test]
fn duplicate_keys_include_book_kind_and_matching_options_but_disabled_rows_reserve_their_key() {
    use RuleKind::*;
    let first = rule("a", Replacement, "Sun", "Moon");
    let second = rule("b", Replacement, "sUN", "Star");
    let exact = TextRule {
        match_case: true,
        ..second.clone()
    };
    let local = TextRule {
        book_id: Some(9),
        id: "c".to_owned(),
        ..second.clone()
    };
    validate(&[
        first.clone(),
        exact,
        local,
        rule("d", Glossary, "SUN", "Sol"),
    ])
    .expect("separate keys");
    assert_eq!(
        validate(&[
            first.clone(),
            TextRule {
                enabled: false,
                ..second
            }
        ])
        .expect_err("duplicate key"),
        "rules.duplicate"
    );
    assert_eq!(
        validate(&[first.clone(), rule("a", Filter, "other", "")]).expect_err("duplicate id"),
        "rules.duplicate"
    );
    assert_eq!(
        validate(&vec![first; MAX_RULES + 1]).expect_err("limit"),
        "rules.limit"
    );
}

#[test]
fn legacy_json_and_disabled_unsupported_patterns_are_recoverable_without_running_them() {
    let mut old: TextRule = serde_json::from_str(
        r#"{
            "id":"r1", "kind":"filter", "source":"(?=x)", "target":"",
            "enabled":true, "matchCase":false, "isRegex":true,
            "type":"custom", "book":9, "note":""
        }"#,
    )
    .expect("legacy");
    assert_eq!(old.book_id, Some(9));
    assert_eq!(old.term_type, TermType::Custom);
    assert_eq!(validate_edit(&old).expect_err("lookahead"), "rules.pattern");
    sanitize_legacy(&mut old).expect("recover");
    assert!(!old.enabled);
    assert_eq!(old.source, "(?=x)");
    validate(std::slice::from_ref(&old)).expect("can list");
    assert_eq!(
        validate_edit(&old).expect_err("cannot add disabled lookahead"),
        "rules.pattern"
    );
    assert_eq!(
        apply(std::slice::from_ref(&old), 9, "x", false).expect("safe"),
        "x"
    );
    let simple: TextRule = serde_json::from_str(
        r#"{
            "id":"r2", "kind":"glossary", "source":"sun", "target":"star",
            "enabled":true, "matchCase":false, "type":"item", "book":null, "note":""
        }"#,
    )
    .expect("old literal");
    assert!(!simple.is_regex);
    let wire = serde_json::to_value(&simple).expect("serialize");
    assert_eq!(wire["termType"], "item");
    assert!(wire.get("type").is_none());
}

#[test]
fn moves_skip_other_scopes_and_kinds_and_boundary_moves_are_no_ops() {
    use RuleKind::*;
    let mut rules = [
        rule("a", Replacement, "A", "B"),
        rule("b", Filter, "B", ""),
        TextRule {
            book_id: Some(1),
            ..rule("c", Replacement, "C", "D")
        },
        rule("d", Replacement, "D", "A"),
    ];
    move_rule(&mut rules, "a", 1).expect("down");
    assert_eq!(
        rules.each_ref().map(|r| r.id.as_str()),
        ["d", "b", "c", "a"]
    );
    move_rule(&mut rules, "d", -1).expect("first");
    move_rule(&mut rules, "a", 1).expect("last");
    assert_eq!(
        rules.each_ref().map(|r| r.id.as_str()),
        ["d", "b", "c", "a"]
    );
    move_rule(&mut rules, "a", -1).expect("up");
    assert_eq!(
        rules.each_ref().map(|r| r.id.as_str()),
        ["a", "b", "c", "d"]
    );
}

#[test]
fn rejects_blank_fields_incompatible_kinds_bad_regex_and_bounded_repeat_explosion() {
    use RuleKind::*;
    for invalid in [
        rule("a", Replacement, " \u{feff} ", ""),
        rule("a", Glossary, "A", "  "),
        rule("a", Filter, "ignored", "target"),
        TextRule {
            match_case: true,
            ..rule("a", Glossary, "A", "A")
        },
        TextRule {
            is_regex: true,
            ..rule("a", Glossary, "A", "regex")
        },
        rule("a", Replacement, &"🌕".repeat(129), ""),
        rule("a", Replacement, "M", &"🌕".repeat(257)),
    ] {
        assert_eq!(
            validate_edit(&invalid).expect_err("structure"),
            "rules.invalid"
        );
    }
    let mut replacement = TextRule {
        is_regex: true,
        ..rule("replacement", Replacement, r"Sea [0-9]+", "Bay")
    };
    validate_edit(&replacement).expect("regex replacements are supported");
    assert_eq!(
        apply(
            std::slice::from_ref(&replacement),
            4,
            "Sea 3 and Sea 7",
            false
        )
        .expect("replace both matches"),
        "Bay and Bay"
    );
    replacement.source = "(".into();
    assert_eq!(
        validate_edit(&replacement).expect_err("invalid replacement"),
        "rules.pattern"
    );
    for source in [r"(", r"(?<=abc)x", r"(cat)\1"] {
        assert_eq!(
            validate_edit(&pattern("a", source)).expect_err("pattern"),
            "rules.pattern"
        );
    }
    assert_eq!(
        validate_edit(&pattern("a", r"(?:x{1000}){1000}")).expect_err("budget"),
        "rules.complexity"
    );
}

#[test]
fn both_input_and_intermediate_expansion_use_the_utf16_budget() {
    let exact = "😀".repeat(MAX_CHARACTERS / 2);
    assert_eq!(
        apply(&[], 1, &exact, false).expect("exact").len(),
        exact.len()
    );
    assert_eq!(
        apply(&[], 1, &format!("{exact}a"), false).expect_err("oversize"),
        "rules.tooLong"
    );
    let add = rule("a", RuleKind::Replacement, "x", &"😀".repeat(256));
    let shrink = rule("b", RuleKind::Replacement, "😀", "");
    assert_eq!(
        apply(&[add, shrink], 1, &"x".repeat(10_000), false).expect_err("intermediate"),
        "rules.expansion"
    );
    let add = rule("g", RuleKind::Glossary, "ß", "longer");
    assert_eq!(
        apply(
            &[add],
            1,
            &format!("ß{}", "a".repeat(MAX_CHARACTERS - 1)),
            true
        )
        .expect_err("tail"),
        "rules.expansion"
    );
}

#[test]
fn excessive_passes_and_aggregate_compilation_fail_early() {
    let filters: Vec<_> = (0..MAX_RULES)
        .map(|i| rule(&i.to_string(), RuleKind::Filter, &format!("absent-{i}"), ""))
        .collect();
    assert_eq!(
        apply(&filters, 1, &"x".repeat(MAX_CHARACTERS), false).expect_err("work"),
        "rules.complexity"
    );
    let patterns: Vec<_> = (0..90)
        .map(|i| pattern(&i.to_string(), &format!(r"\p{{Letter}}{{2}}{i}")))
        .collect();
    validate_edit(&patterns[0]).expect("one compiled filter");
    assert_eq!(
        validate(&patterns).expect_err("total compiled size"),
        "rules.complexity"
    );
}

#[test]
fn nested_repetition_uses_bounded_matching_on_a_large_chapter() {
    let rule = pattern("a", r"^(a+)+$");
    let input = format!("{}!\naa", "a".repeat(MAX_CHARACTERS - 4));
    let start = std::time::Instant::now();
    let output = apply(&[rule], 3, &input, false).expect("linear filter");
    assert_eq!(output.len(), MAX_CHARACTERS - 3);
    assert!(output.ends_with('!'));
    eprintln!(
        "two million characters, nested repetition: {:?}",
        start.elapsed()
    );
}

#[test]
fn oversized_legacy_expressions_remain_editable_until_corrected() {
    let mut old = pattern("r", &"x".repeat(129));
    assert_eq!(
        validate(std::slice::from_ref(&old)).expect_err("active"),
        "rules.pattern"
    );
    sanitize_legacy(&mut old).expect("salvage");
    assert!(!old.enabled);
    assert_eq!(old.source.len(), 129);
    validate(std::slice::from_ref(&old)).expect("list");
    assert_eq!(
        validate_edit(&old).expect_err("new disabled pattern"),
        "rules.pattern"
    );
    old.source.truncate(128);
    old.enabled = true;
    validate_edit(&old).expect("fixed");
    old.source = "x".repeat(257);
    assert_eq!(
        sanitize_legacy(&mut old).expect_err("storage limit"),
        "rules.invalid"
    );
}

#[test]
fn line_patterns_keep_dart_shorthand_and_boundary_semantics_for_unicode_books() {
    // A broad Unicode \w or \d would silently drop entire non-Latin lines.
    for (source, input, expected) in [
        (r"^\w+$", "海\naz_07\nموج\nK", "海\nموج"),
        (r"^[\d.]+$", "23.4\n۵۶\n九", "۵۶\n九"),
        (r"^\D+$", "23.4\n۵۶\n九", "23.4"),
        (r"^\W+$", "a_b\n海\nموج", "a_b"),
        (r"^X\sY$", "X\u{feff}Y\nX\u{85}Y", "X\u{85}Y"),
        (r"^X\SY$", "X\u{feff}Y\nX\u{85}Y", "X\u{feff}Y"),
        (r"\bads\b", "海Ads海\nroads\nads", "roads"),
        (r"\Bads\B", "海Ads海\nroadsign\nads", "海Ads海\nads"),
        (r"^a.b$", "a\u{2028}b\na.b\na\rb", "a\u{2028}b\na\rb"),
        (r"^\\d\.$", "\\d.\n3.\n\\da", "3.\n\\da"),
    ] {
        assert_eq!(
            apply(&[pattern("1", source)], 1, input, false).expect("supported filter"),
            expected,
            "{source}"
        );
    }
}

#[test]
fn a_full_glossary_applies_as_one_pass_over_a_chapter() {
    let terms: Vec<_> = (0..MAX_RULES)
        .map(|i| {
            rule(
                &i.to_string(),
                RuleKind::Glossary,
                &format!("Unit {i}"),
                &format!("Unit {}", i + 1),
            )
        })
        .collect();
    let source = "UNIT 511, Unit 0, unit 42. ".repeat(2048);
    let start = std::time::Instant::now();
    let result = apply(&terms, 1, &source, true).expect("full glossary");
    assert_eq!(result, "Unit 512, Unit 1, Unit 43. ".repeat(2048));
    eprintln!("512 terms, {} bytes: {:?}", source.len(), start.elapsed());
}
