# Working on Inkwell

Inkwell is a Notability-style note app for iPad, written in Swift (Swift 5 language mode, iOS 16 minimum).

- **Sources** live in `Inkwell.swiftpm/` (a Swift Playgrounds app package). The folders are App, Editor, Ink, Library, Model and Services.
- **Read `REQUIREMENTS.md` first.** It lists every instruction from the owner. Add new instructions to it and keep the status markers current.
- **You can't build iOS apps on Linux.** Push to `main` and the GitHub Actions workflow "Build Inkwell app (.ipa)" compiles it on macOS.
  - Watch the build with `gh run watch`.
  - Show compile errors with `gh run view <id> --log-failed | grep error:`.
  - Download the app with `gh release download latest-build -p Inkwell.ipa --clobber` (each build replaces it; builds only run when the app changes).
- **Rules:**
  - Free only: no API keys, no paid services, no SaaS. ChatGPT features use the chatgpt.com web pane or the share sheet, never the OpenAI API.
  - Guard iOS 17+ APIs with `#available`.
  - New resources go in `Inkwell.swiftpm/Resources/`. Declare them in `Package.swift`, and in `project.yml` as folder references.
  - Match the surrounding code style.
