use super::*;

fn labels() -> SiteLabels {
    SiteLabels {
        back: "Zurück".into(),
        reload: "Neu laden".into(),
        confirm: "Weiter".into(),
        fetch: Some("Seite abrufen".into()),
        close: "Schließen".into(),
        consent: "Freigabe <nur hier> & jetzt".into(),
    }
}

#[test]
fn toolbar_loads_its_own_document_and_accepts_only_its_buttons() {
    let html = controls("https://reader.example", &labels(), true).expect("consent");
    let request = wry::http::Request::get(TOOLBAR_URI)
        .body(Vec::new())
        .expect("local toolbar");
    let reply = toolbar_response(&request, &html);
    assert_eq!(reply.status(), wry::http::StatusCode::OK);
    assert_eq!(reply.headers()["content-type"], "text/html; charset=utf-8");
    assert_eq!(reply.headers()["cache-control"], "no-store");
    assert_eq!(reply.body().as_ref(), html.as_bytes());
    assert!(html.contains("https://reader.example"));
    assert!(html.contains("Freigabe &lt;nur hier&gt; &amp; jetzt"));
    assert!(html.contains("event.isTrusted"));
    assert!(toolbar_navigation(TOOLBAR_PAGE));
    for (id, name, action) in [
        ("back", "Zurück", Action::Back),
        ("reload", "Neu laden", Action::Reload),
        ("continue", "Weiter", Action::Continue),
        ("close", "Schließen", Action::Close),
    ] {
        assert!(html.contains(&format!("id=\"{id}\"")));
        assert!(html.contains(name));
        assert_eq!(toolbar_action(TOOLBAR_PAGE, id), Some(action));
    }
    assert_eq!(toolbar_action(TOOLBAR_PAGE, "expected"), None);
    for other in [
        "about:blank",
        "data:text/html,untrusted",
        "https://reader.example/",
        "https://omnira-controls.localhost/toolbar.html?other",
        "https://omnira-controls.localhost.invalid/toolbar.html",
    ] {
        assert!(!toolbar_navigation(other));
        assert_eq!(toolbar_action(other, "continue"), None);
    }
}

#[test]
fn toolbar_refuses_unrelated_resources_and_escapes_client_copy() {
    let mut copy = labels();
    copy.close = "</button><script>alert(1)</script>".into();
    let html = controls("https://reader.example", &copy, false).expect("toolbar");
    assert!(!html.contains("Freigabe"));
    assert!(!html.contains("<script>alert(1)"));
    assert!(html.contains("&lt;/button&gt;"));
    for request in [
        wry::http::Request::get("omnira-controls://localhost/other.html"),
        wry::http::Request::get("omnira-controls://other/toolbar.html"),
        wry::http::Request::post(TOOLBAR_URI),
    ] {
        let request = request.body(Vec::new()).expect("other resource");
        let reply = toolbar_response(&request, &html);
        assert!(!reply.status().is_success());
        assert!(reply.body().is_empty());
    }
}

#[test]
fn session_consent_keeps_the_authorized_api_separate_from_the_visible_site() {
    let mut copy = labels();
    let site = "https://reader.example";
    let api = "https://api.reader.example:8443";
    let notice = "تأكيد الجلسة ".repeat(36);
    copy.consent = format!("{notice}\n{api}");
    let html = controls(site, &copy, true).expect("reviewed API");
    assert!(html.contains(&format!(r#"<strong dir="ltr">{site}</strong>"#)));
    assert!(html.contains(&notice));
    assert!(html.contains(&format!(r#"<bdi dir="ltr">{api}</bdi>"#)));
    assert_eq!(html.matches(api).count(), 1);
    assert!(!html.contains("href="));
    assert!(!same_origin(site, api));
    assert!(!controls(site, &copy, false).expect("visit").contains(api));
    for extra in [
        "file:///api.reader.example",
        "https://api.reader.example/login?token=private",
        "https://api.reader.example\nhttps://other.example",
    ] {
        copy.consent = format!("Review\n{extra}");
        assert!(controls(site, &copy, true).is_none());
    }
    copy.consent = "a".repeat(1025);
    assert!(controls(site, &copy, true).is_none());
}

#[test]
fn session_toolbar_bounds_leave_space_for_the_interactive_page() {
    assert_eq!(toolbar_height(480.0, false), 104.0);
    assert!(toolbar_height(480.0, true) <= 224.0);
    assert!(toolbar_height(800.0, true) > toolbar_height(480.0, true));
    assert!(toolbar_height(1800.0, true) <= 280.0);
}

#[test]
fn continue_returns_only_from_a_finished_page_on_the_reviewed_origin() {
    let requested = "https://reader.example/chapter/2?edition=a";
    let login = "https://reader.example/sign-in";
    assert_eq!(
        resume_step(requested, requested, Some(requested)),
        Resume::Check
    );
    assert_eq!(resume_step(requested, login, Some(login)), Resume::Return);
    assert_eq!(resume_step(requested, login, None), Resume::Wait);
    assert_eq!(resume_step(requested, login, Some(requested)), Resume::Wait);
    for address in [
        "http://reader.example/login",
        "https://reader.example.invalid/login",
        "https://reader.example:8443/login",
        "about:blank",
    ] {
        assert_eq!(resume_step(requested, address, Some(address)), Resume::Wait);
    }
}

#[test]
fn manual_fetch_is_html_only_and_bound_to_the_exact_selected_book() {
    let target = "https://example.org/book/1";
    let page = |url: &str, kind: &str| {
        serde_json::json!({
            "url": url, "contentType": kind, "html": "<p>Book</p>", "text":""
        })
        .to_string()
    };
    assert!(matches!(
        super::public_page(target, &page(target, "text/html")),
        Ok(super::SiteOutcome::Captured { .. })
    ));
    for invalid in [
        "pending".to_string(),
        page(target, "application/json"),
        page("https://example.org/book/2", "text/html"),
        page("https://example.org/login", "text/html"),
    ] {
        assert!(super::public_page(target, &invalid).is_err());
    }
}
