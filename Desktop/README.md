# Inkwell on PC

Local Windows note viewer and link sender. Uses Python/Tk, PDFium (through
pypdfium2) and Pillow. No cloud relay or subscription.

Open **Inkwell on PC** from the desktop or Start menu. Click **Pair iPad** and enter
the shown address and single-use code in Inkwell's **PC & Links** screen. Allow the
iPad's Local Network permission. Both devices must be on the same Wi-Fi.

In a note, tap the computer button (**Send to PC**). All pages, handwriting,
images and text are exported as a PDF snapshot. The viewer opens the received note
automatically. Re-sending the same note updates its saved copy. The most recently
received note opens when the viewer is reopened. This is viewing, not editing or
two-way note synchronization.

Paste an HTTP(S) link into the PC's link box and click **Send link**. The iPad's
**PC & Links → Links from PC** section fetches it when opened, on refresh, and
every ten seconds while visible and active. Tap a link to open it. Received links
are cached on iPad; the PC keeps the latest 200 links.

Keep the PC program open or minimized to receive notes and serve links. Closing
the window stops the receiver. Notes remain saved under `%LOCALAPPDATA%\InkwellPC`.
The program is installed under `%LOCALAPPDATA%\Programs\InkwellPC`.

The receiver listens on TCP 8766. Pairing expires in five minutes, is rate limited
and generates a device token stored in the iPad Keychain. PC storage contains token
hashes. The HTTP connection is restricted to private LAN addresses; use trusted
Wi-Fi. It accepts no browser origins, provides no file downloads or shell commands,
and only renders uploaded PDFs. Notes are limited to 150 MB each. Incomplete or
invalid uploads keep the previous saved copy. No links are opened automatically.

If Windows blocks incoming connections, the installer uses a narrowly scoped rule
for this program, TCP 8766 and the local Wi-Fi subnet. It does not change your
network profile. No router port forwarding is required.

`install.ps1` installs shortcuts and uses the existing Python interpreter. It can
install the free dependencies if missing. The viewer and protocol tests are in
this folder. Third-party notices are installed alongside the program: PDFium and
pypdfium2 use permissive licenses, as does Pillow; their bundled license files
remain in the installed Python packages.
