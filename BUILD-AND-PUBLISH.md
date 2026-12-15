# Build and publish from Windows

Double-click Build-Inkwell.cmd or run it from Command Prompt. It uses Git,
GitHub CLI (gh), and Python 3.9 or newer. Sign in once with
`gh auth login --hostname github.com --scopes repo,workflow,gist`.
The default account is SmartB3Con. Set INKWELL_GH_USER to use a different
login with access to the configured private repository and Gist.

The command pushes changes from release-work-toolbar to SmartB3Con/inkwell,
waits for the IPA build and simulator checks, validates the IPA, publishes
the existing SideStore source, and saves Inkwell.ipa here. It does not need
a Codex session. GitHub Actions availability and account quotas still apply.

Edit source files in release-work-toolbar for the latest version. The command
also picks up edits in the outer workspace where the original files match
the release checkout. If they differ, it stops and names the conflicting files.
Use `Build-Inkwell.cmd --checkout-only` to publish only the release checkout.
The initial workspace baseline is stored in .inkwell-release-state.json.
If it is missing, run `Build-Inkwell.cmd --init-baseline` before making
workspace edits. This records the current files without uploading them.

Runner capacity failures are retried twice. The IPA build and simulator checks
run on Intel Macs. If the native Codex sources and build settings are unchanged,
the IPA build reuses the tested engine. Changes to the engine require a separate
native build. Network reads are retried.
Compile errors, billing limits, authentication errors and mismatched releases
stop the process. Failure logs are saved under .inkwell-builds. Fix the issue
and run the command again. Existing SideStore updates remain in place until
both builds pass and the IPA is verified.

After fixing an external problem, run `Build-Inkwell.cmd --retry` to retry
a failed GitHub run without making a new commit. This does not bypass quotas.
