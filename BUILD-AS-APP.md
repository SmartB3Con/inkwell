# Make Inkwell a real app on your iPad – free, from Windows

This turns Inkwell into a normal app with its own home-screen icon. It also shows up as
**"Inkwell" in other apps' share sheets** (PDFs, images, .inkwell notes), and its notes folder appears in the Files app.

It costs nothing. You need:
- a free GitHub account, which builds the app on GitHub's Mac computers
- your normal Apple ID
- a USB cable for the first install

**The one catch:** apps signed with a free Apple ID stop opening after **7 days**. Re-installing takes a minute and **keeps your notes**. AltStore can do this for you automatically (see step 4).

---

## 1. Put this folder on GitHub (once)

1. Make a free account at **github.com**.
2. Top-right **+ → New repository**. Name it `inkwell`. Pick **Public**, so the Mac builds are unlimited and free. Then click **Create repository**.
3. On the new repo page, click **"uploading an existing file"**.
4. Open your `Desktop\Inkwell` folder and drag **everything inside it** into the browser:
   - `Inkwell.swiftpm`
   - `.github`
   - `AppResources`
   - `project.yml`
   - the `.md` files

   Then click **Commit changes**.
   - The `.github` folder must be included; it holds the build recipe.

   *(Prefer an app? **GitHub Desktop** (free) works too: File → Add local repository → `Desktop\Inkwell` → Publish.)*

## 2. Build the app

1. In your repo, open the **Actions** tab. If asked, click **"I understand my workflows, go ahead and enable them"**.
2. Click **Build Inkwell app (.ipa)** → **Run workflow** → **Run workflow**.
3. Wait about 5–10 minutes for the green tick.
4. Click the finished run. Under **Artifacts**, download **Inkwell-ipa** and unzip it to get **`Inkwell.ipa`**.

If the run fails with a red ✗, open it, copy the error lines, and paste them to Claude.

Every time you upload updated code, it builds again automatically.

## 3. Prepare the iPad (once)

- **Settings → Privacy & Security → Developer Mode → On**, then restart.
  - The option appears after the first install attempt if it isn't there yet.

## 4. Install

### Option A – Sideloadly (simplest)
1. On your PC, install **iTunes** and **iCloud**. Download both from **apple.com**, not the Microsoft Store.
2. Install **Sideloadly** from **sideloadly.io**.
3. Plug the iPad in with USB and tap **Trust** on the iPad.
4. In Sideloadly, drag in `Inkwell.ipa`, type your Apple ID, and click **Start**.
5. On the iPad: **Settings → General → VPN & Device Management →** your Apple ID → **Trust**.
6. Inkwell is now on your home screen.

**Every 7 days:** plug in and press Start again with the same `Inkwell.ipa`. Your notes stay.

### Option B – AltStore (refreshes by itself)
1. Install **AltServer** for Windows from **altstore.io** (it also needs iTunes and iCloud from apple.com).
2. Use AltServer to install **AltStore** on the iPad.
3. Open `Inkwell.ipa` with AltStore (**My Apps → +**).
4. While the PC is on and on the same Wi-Fi, AltStore re-signs Inkwell in the background before the 7 days run out.

Free Apple IDs can have up to 3 sideloaded apps at a time.

---

## Moving your notes from the Swift Playgrounds version

1. In the Playgrounds version, long-press a note → **Share → Inkwell Note**, then **Save to Files**.
2. In the new app, tap **Import → Import from Files…** and pick the `.inkwell` file.

## Sharing into Inkwell from other apps

| | Swift Playgrounds version | Installed app (this guide) |
|---|---|---|
| Share sheet → Inkwell | ✗ (Playgrounds apps can't register) | ✓ PDFs, images, .inkwell |
| Copy in another app, then **Import → Paste PDF or Image** | ✓ | ✓ |
| Drag files in from Files, Safari or Photos (Split View) | ✓ | ✓ |
| Import from Files | ✓ | ✓ |

## Just want a home-screen shortcut, no install?

The Shortcuts app can make an icon that opens **Swift Playgrounds**:
1. Shortcuts → **+** → **Add Action** → **Open App** → **Swift Playgrounds**.
2. Tap the shortcut's name → **Add to Home Screen**. Call it "Inkwell" and choose `AppIcon.png` as the picture (save it to Photos first).

It opens Playgrounds; tap Inkwell and ▶. That's the closest you can get without installing the app.
