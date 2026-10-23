# Inkwell on your iPad, kept alive by SideStore (free)

After this one-time setup, **SideStore renews Inkwell on the iPad by itself**. No PC is needed afterwards.

Time needed: about 20 minutes.

You need:
- the iPad and its **USB cable**
- your **Apple ID**
- this PC
- **`Inkwell.ipa`**, which is already in this folder (`Desktop\Inkwell`)

---

## Part 1 – On the iPad

1. **Install LocalDevVPN** from the App Store (free): https://apps.apple.com/app/localdevvpn/id6755608044
   - Open it → **Connect** → **Allow** the VPN configuration → enter your passcode.
   - This VPN only talks to the iPad itself; it's how SideStore renews apps without a computer.
2. Make sure the iPad has a **passcode** set (Settings → Face ID/Touch ID & Passcode).

## Part 2 – On this PC

3. **iTunes:** this PC already has the Microsoft Store version of iTunes and the Apple Devices app, which usually works.
   - If iloader can't see the iPad in step 6, uninstall the Store iTunes and install the one from Apple instead: https://www.apple.com/itunes/download/win64
4. **Install iloader**, the SideStore installer:
   - Download: https://github.com/nab138/iloader/releases/latest/download/iloader-windows-x64.msi
   - Double-click it and keep clicking **Next**. Then open **iloader**.

## Part 3 – Install SideStore

5. Plug the iPad into the PC. On the iPad, tap **Trust** and enter your passcode.
6. In iloader, click **Refresh** under Devices. Your iPad should appear; click it.
   - If the iPad asks to **Trust** again, tap Trust and wait until the device name turns blue.
7. In iloader, click **Add Account**, sign in with your Apple ID, and enter the code that pops up on the iPad.
8. Under Installers, click **SideStore (Stable)** and wait for **"SideStore Installed!"**.
   - iloader also puts the **pairing file** on the iPad. SideStore needs it to renew apps without the PC.

## Part 4 – Switch it on (on the iPad)

9. **Settings → General → VPN & Device Management** → under Developer App tap your Apple ID → **Trust**.
10. **Settings → Privacy & Security → Developer Mode → On.**
    - The iPad restarts. After it boots, tap **Turn On** and enter your passcode.
11. Open **LocalDevVPN** and tap **Connect**.
12. Open **SideStore** → allow notifications and local network → **Settings → Sign in** with your Apple ID.
    - If it asks for the pairing file: Files → **On My iPad → SideStore → ALTPairingFile.mobiledevicepairing**.

You can unplug the iPad now.

## Part 5 – Install Inkwell through SideStore

13. Get `Inkwell.ipa` onto the iPad. Any of these works:
    - **OneDrive app** on the iPad: it's in **Desktop → Inkwell** (this folder syncs).
    - Email it to yourself and save the attachment to Files.
    - Or skip the PC: in the Swift Playgrounds version, go to **Settings → Export Inkwell.ipa → Save to Files**.
14. In SideStore: **My Apps → +** → pick `Inkwell.ipa`.
    - Inkwell appears on your home screen 🎉

## Part 6 – Make renewing automatic (recommended)

SideStore must renew Inkwell at least once every 7 days, with LocalDevVPN connected.
- **Easy way:** open SideStore once a week and tap **Refresh All** (keep LocalDevVPN on).
- **Hands-off way:**
  1. Open **Shortcuts → Automation → + → Time of Day**, set it to daily, and choose **Run Immediately**.
  2. Add the actions **LocalDevVPN: Connect** (if offered), then **SideStore: Refresh All Apps**.
  3. If the iPad is used now and then, Inkwell never expires.

If you ever see "app no longer available", just open SideStore and tap **Refresh All**. Your notes are safe as long as you don't delete the app.

---

## Good to know
- **Limits:** free Apple IDs allow **3 sideloaded apps** at once. SideStore and Inkwell use 2 of them.
- **New versions of Inkwell, in one tap:** add Inkwell's source to SideStore once, then updates show up there.
  1. SideStore → **Sources** → **+** → paste `https://gist.githubusercontent.com/SmartB3Con/2e3db10bb675dc614b18160b52364d4f/raw/source.json`
  2. Whenever there's a new build: **My Apps** → **Update** on Inkwell. It installs over the old one and keeps your notes.
  - If you added the old `bond-anant32` source, remove that source and add this replacement once. Keep using this new URL for future updates. Anyone with it can download the app; the app's source-code repository stays private. Your personal notes are stored on your iPad and aren't part of the download.
  - Each build is put there with `python tools/publish-update.py Inkwell.ipa "what's new"`.
- **Or by hand:** download the new `Inkwell.ipa`, then in SideStore tap **+** and pick it again. It installs over the old one and keeps your notes.
  - The private build release is at github.com/SmartB3Con/inkwell → Releases → Latest build (sign-in required). The SideStore source above works without signing in.
- **After an iPadOS update**, SideStore may say the pairing file is invalid. Plug into the PC and run iloader again (step 6 onwards) to make a fresh one.
- **Moving notes from the Swift Playgrounds version:**
  1. In Playgrounds, long-press a note → Share → **Inkwell Note** → Save to Files.
  2. In the installed app, tap **Import**.

Stuck? Tell Claude which step and what you see on the screen.
