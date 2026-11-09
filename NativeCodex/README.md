# Native Codex component

Inkwell calls the pinned open-source Codex in-process server through the C interface in
`include/InkwellCodex.h`. Swift copies callback strings immediately, correlates requests
with responses, opens ChatGPT sign-in inside the app, and classifies questions using a
bounded structured-output contract. The model runs remotely on the user's Codex allowance;
there is no local model or API-key authentication.

The wrapper accepts only account/login, account/read, account/logout, thread/start and
turn/start, plus read-only model/list discovery. It enforces ephemeral read-only threads, disables interactive tools and rejects
server tool requests. Shutdown has its own signal and cannot be blocked by a full request
queue. Swift stops the engine on backgrounding, cancels failed work, and releases the
session after a short idle period. Auth files live in protected, backup-excluded app support.

`build-ipa.yml` calls `native-codex.yml` before compiling the app. An archive is reused only
when the wrapper/workflow source key and archive SHA-256 match. Compiled libraries are
cached separately; the current simulator smoke test always runs. The simulator
must exercise startup, an account request, forbidden command rejection, shutdown under
queue pressure and restart. The IPA then links that exact verified static XCFramework.
Swift Playgrounds builds keep the local/manual topic features without the native binary.

Status: Rust/Swift compilation and native simulator startup, account read, command
rejection, shutdown under queue pressure and restart passed; model discovery also passed
on 9 November 2026 (GitHub run 42654932203). Included in IPA 3.1.9 (1009).
Physical-iPad ChatGPT sign-in/classification and memory/battery measurements remain pending;
the requested memory budget is not yet verified.
