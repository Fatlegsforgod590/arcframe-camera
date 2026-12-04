# ArcFrame Camera — iPhone & iPad `.ipa` Build Kit (for Sideloadly)

Compiles the native **AVFoundation** `ArcFrame Camera` iOS app into an unsigned **`ArcFrameCamera.ipa`** using free **GitHub Actions** (no Mac needed!), ready to drag-and-drop straight into **Sideloadly** on Windows!

## 4-Step Setup (Free, ~3 Minutes Total)
1. Create a free repository on **GitHub** (e.g. `arcframe-camera`) and upload the contents of this folder (including `.github/workflows/build_ipa.yml`, `project.yml`, and `Sources/`).
2. Open the **Actions** tab on GitHub — the **Build ArcFrame Camera IPA (for Sideloadly)** workflow runs automatically (~2 minutes).
3. Click the finished workflow run and download **`ArcFrameCamera-IPA`** (contains **`ArcFrameCamera.ipa`**).
4. Open **Sideloadly** (`https://sideloadly.io`) on your Windows PC:
   - Plug in your **iPhone or iPad** via USB (make sure iTunes/Apple Devices sees it).
   - Drag **`ArcFrameCamera.ipa`** into Sideloadly, enter your Apple ID, and click **Start**!
   - On your iPhone/iPad, go to **Settings → General → VPN & Device Management** → tap your Apple ID → **Trust**, and launch **ArcFrame Camera**!
