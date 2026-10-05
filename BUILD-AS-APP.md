# Make Inkwell a real app on your iPad – free

The installed app gets:
- its own home-screen icon
- an entry in other apps' share sheets: **"Inkwell"** for PDFs, images and .inkwell notes
- a notes folder in the Files app

**The one catch:** apps signed with a free Apple ID stop opening after **7 days**. Re-installing takes a minute and keeps your notes, and AltStore can do it for you automatically.

There are two ways to get the `.ipa` file. **Way 1 is the easiest.**

---

## Way 1 – Export it from Swift Playgrounds (no GitHub, no PC build)

1. Open `Inkwell.swiftpm` in Swift Playgrounds on the iPad and tap ▶.
2. In Inkwell, open **Settings** (the gear in the library, or **••• → Settings** in a note).
3. Tap **Export Inkwell.ipa**.
4. Choose **Save to Files**, or **AirDrop** it to a Mac or PC.
5. Install it with one of the options in "Installing the .ipa" below.

*This method comes from Riley Testut (the AltStore developer). It copies the app Swift Playgrounds built and zips it up as an .ipa.*

## Way 2 – GitHub builds it for you

This is already set up at **github.com/bond-anant32/inkwell** (private).

1. Open the repo → **Actions** tab → **Build Inkwell app (.ipa)**.
2. Open the latest run with a green ✓. Under **Artifacts**, download **Inkwell-ipa**, then unzip it to get `Inkwell.ipa`.
3. To rebuild after changing code, use **Run workflow**, or just push. Each push builds automatically.

Private repos get about 200 free Mac build-minutes a month, which is roughly 20 builds.

---

## Installing the .ipa

**First, once:** turn on **Settings → Privacy & Security → Developer Mode**, then restart the iPad.
- The option appears after your first install attempt.

### Option A – Sideloadly (Windows PC)
1. Install **iTunes** and **iCloud** from **apple.com**. Don't use the Microsoft Store versions.
2. Install **Sideloadly** from **sideloadly.io**.
3. Plug the iPad in with USB and tap **Trust**.
4. Drag `Inkwell.ipa` into Sideloadly, enter your Apple ID, and click **Start**.
5. On the iPad: **Settings → General → VPN & Device Management →** your Apple ID → **Trust**.

**Every 7 days:** press Start again with the same file. Your notes stay.

### Option B – AltStore (refreshes by itself)
1. Install **AltServer** on your PC from **altstore.io**. It also needs iTunes and iCloud from apple.com.
2. Use AltServer to put **AltStore** on the iPad.
3. In AltStore, go to **My Apps → +** and pick `Inkwell.ipa` from Files.
4. Keep the PC on and on the same Wi-Fi. AltStore re-signs Inkwell before the 7 days run out.

Free Apple IDs can have up to 3 sideloaded apps at a time.

---

## Moving notes from the Swift Playgrounds version

1. In the Playgrounds version, long-press a note → **Share → Inkwell Note**, then **Save to Files**.
2. In the installed app, tap **Import → Import from Files…** and pick the `.inkwell` file.

## Sharing into Inkwell from other apps

| | Swift Playgrounds version | Installed app |
|---|---|---|
| Share sheet → Inkwell | ✗ (Playgrounds apps can't register) | ✓ PDFs, images, .inkwell |
| Copy in another app, then **Import → Paste PDF or Image** | ✓ | ✓ |
| Drag files in from Files, Safari or Photos (Split View) | ✓ | ✓ |
| Import from Files | ✓ | ✓ |

## Just want a home-screen shortcut, no install?

The Shortcuts app can make an icon that opens Swift Playgrounds:
1. Shortcuts → **+** → **Open App** → **Swift Playgrounds**.
2. Tap the shortcut's name → **Add to Home Screen**. Use `AppIcon.png` as the picture.

It opens Playgrounds; tap Inkwell and ▶.
