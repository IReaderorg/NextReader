use super::*;

fn select(id: &str, values: &[&str]) -> FilterDef {
    FilterDef::Select {
        id: id.into(),
        label: "النوع".into(),
        options: values.iter().map(|value| (*value).into()).collect(),
    }
}

fn choice(id: &str, value: &str) -> WasmFilterValue {
    WasmFilterValue {
        id: id.into(),
        value: value.into(),
    }
}

#[test]
fn discovery_preserves_order_and_only_advertises_supported_options() {
    let offered = choices(vec![
        FilterDef::Text {
            id: "phrase".into(),
            label: "Search".into(),
        },
        select("genre", &["همه", "تاریخی"]),
        FilterDef::Toggle {
            id: "ended".into(),
            label: "Ended".into(),
            default: false,
        },
        select("style", &["A", "B"]),
    ])
    .expect("known select types");
    assert_eq!(offered.len(), 2);
    assert_eq!(offered[0].label, "النوع");
    assert_eq!(offered[0].options, ["همه", "تاریخی"]);
    let selected = validate(
        &offered,
        vec![choice("style", "B"), choice("genre", "تاریخی")],
    )
    .expect("choices");
    assert_eq!(selected[0].id, "genre");
    assert_eq!(selected[0].value, "تاریخی");
    assert_eq!(selected[1].value, "B");
    for invalid in [
        vec![],
        vec![choice("style", "b")],
        vec![choice("style", "B"), choice("style", "A")],
        vec![choice("phrase", "private")],
        vec![choice("other", "B")],
    ] {
        assert_eq!(
            validate(&offered, invalid).expect_err("not in this schema"),
            INVALID
        );
    }
}

#[test]
fn values_are_bounded_before_looking_up_a_guest_or_opening_a_session() {
    assert_eq!(
        check_filter_values(&[choice("bad=id", "A")]).expect_err("ID"),
        INVALID
    );
    for invalid in ["one\u{2028}two", "one\u{2029}two"] {
        assert_eq!(
            check_filter_values(&[choice("genre", invalid)]).expect_err("unprintable choice"),
            INVALID
        );
    }
    assert_eq!(
        check_filter_values(&[choice("x", "A"), choice("x", "B")]).expect_err("duplicate"),
        INVALID
    );
    assert_eq!(
        check_filter_values(&[choice("language", &"ژ".repeat(129))]).expect_err("bytes"),
        LIMIT
    );
    assert_eq!(
        check_filter_values(&vec![choice("a", "A"); MAX_FILTERS + 1]).expect_err("count"),
        LIMIT
    );
}

#[test]
fn identifiers_labels_and_total_bytes_are_bounded_before_publication() {
    let malformed = [
        vec![select("", &["A"])],
        vec![select("x", &[])],
        vec![select("x", &["a", "a"])],
        vec![select("x", &["A"]), select("x", &["B"])],
        vec![select("x", &["one\ntwo"])],
        vec![select("x", &["one\u{2028}two"])],
        vec![select("x", &["one\u{2029}two"])],
        vec![select("x", &["bad\u{202e}label"])],
        vec![
            select("x", &["A"]),
            FilterDef::Text {
                id: "x".into(),
                label: "duplicate".into(),
            },
        ],
    ];
    for definitions in malformed {
        assert_eq!(choices(definitions).expect_err("invalid"), INVALID);
    }
    let many = (0..=MAX_FILTERS)
        .map(|id| select(&format!("f{id}"), &["A"]))
        .collect();
    assert_eq!(choices(many).expect_err("count"), LIMIT);
    let options = (0..MAX_OPTIONS)
        .map(|n| format!("{}-{n}", "a".repeat(165)))
        .collect::<Vec<_>>();
    let large = (0..MAX_FILTERS)
        .map(|index| FilterDef::Select {
            id: format!("group{index}"),
            label: "Category".into(),
            options: options.clone(),
        })
        .collect();
    assert_eq!(choices(large).expect_err("aggregate"), LIMIT);
}
