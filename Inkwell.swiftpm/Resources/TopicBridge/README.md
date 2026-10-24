# Inkwell's personal Codex bridge

Experimental iPad-only host: [iSH-AOK TestFlight](https://testflight.apple.com/join/X1flyiqE),
using an **ARM64 Linux** filesystem and the current official Codex Linux ARM64 binary.
This is a candidate to test, not verified official iOS support. Normal iSH uses i386;
a-Shell's general WASM commands cannot provide the required sockets/process model.

Codex signs in with the user's ChatGPT account. Its model runs remotely; no LLM weights
are installed on the iPad and no paid OpenAI API key is used. Account limits still apply.
The CLI/emulator's actual peak RAM, CPU, battery use and startup latency must be measured
on the iPad before claiming it meets the requested 1 GB budget.

The included Python 3.10+ program needs no third-party Python packages. It exposes only
`/health` and `/classify`, binds to loopback, generates a bridge access token, accepts
bounded question text and cropped diagrams, and runs one Codex request at a time.
The token is separate from the ChatGPT login and is entered in Inkwell's Classifier
Settings together with `http://localhost:8765`. Inkwell keeps it in Keychain.
Command execution, plugins, user config, browser and subagent tools are disabled for the
classifier. Images/data are temporary; no paper or authorization header is logged.

Codex's schema output is validated before saving. Manual corrections are preserved;
unknown/incomplete answers cannot replace the existing index. M2's catalog is based on
Pearson's syllabus. For other modules, a discovered catalog is a draft for review.

## Device setup and validation (for the agent helping with setup)

1. The user installs the beta on the physical iPad and selects an ARM64 Linux root.
2. With authorised terminal access, install the official ARM64 CLI and Python, complete
   Codex's ChatGPT device-code login, and verify a bounded structured-output request.
3. Export `inkwell_topic_bridge.py` from Inkwell and put it in the terminal's filesystem.
   Start it with Python. It prints its localhost address and its own bridge token.
4. Save that connection in Inkwell. Keep both apps visible while indexing a paper.
   iPadOS can suspend the terminal in the background; it is not an always-on daemon.
5. Verify a mixed centres-of-mass/equilibrium question is listed under both topics,
   correction persistence, cancellation, offline cached browsing, reconnect after
   suspension, peak memory and battery use. The desktop/iOS simulator cannot validate
   this physical-terminal round trip.

The optional `--stdio` mode accepts one request JSON and returns one result JSON. It is
available for experimenting with a foreground Shortcuts job instead of an idle server;
the app's automatic Shortcuts request/response handoff is not implemented yet.

Sources: [iSH-AOK](https://github.com/emkey1/ish-AOK),
[its Shortcuts limits](https://github.com/emkey1/ish-AOK/blob/working/opt/AOK/docs/shortcuts.md),
[Codex non-interactive mode](https://learn.chatgpt.com/docs/non-interactive-mode),
[Codex authentication](https://learn.chatgpt.com/docs/auth).
