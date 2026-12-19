---
name: nextreader-flutter
description: Build and test NextReader Flutter screens, controls, themes and adaptive mobile layouts. Use for visual or interaction changes, including the browser preview.
---

# NextReader Flutter

Read DESIGN.md. Start with the smallest phone action and the state the user returns to. Check existing presentation components before adding a new control. Use the shared semantic palette and typography, respect system font scale, insets and reduced motion. Keep 48 logical pixels for targets.

Run the relevant test from app with flutter test test/widget_test.dart. Iterate with flutter run -d chrome and hot reload. Confirm a 320-wide phone and a wide window, including overflow, keyboard focus and back. Browser UI uses fixtures. Verify platform-specific behavior on Windows or Android.

Use typed AppStrings and production controls in both screens and isolated previews. Add playground examples for reusable controls and semantics, keyboard, text scaling and RTL tests for high-risk changes. Use the Windows-backed server for real storage and engine flows. Run native checks through tool/dev.ps1 native. For Android always pass -Device with a chosen test target so the isolated probe protects reader data.
