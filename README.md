<img src="ios/Liminal/Assets.xcassets/AppIcon.appiconset/AppIcon.png" alt="Liminal app icon" width="96">

# Kybos Liminal

**Explore the improbable.** Hold a thought in mind, choose a radius and let a draw from a Kybos QREG-2000 suggest a destination. What catches your eye on the way?

| Feature | iPhone | Web |
| --- | --- | --- |
| Replay a recorded draw | Yes | Yes |
| Connect a QREG-2000 Rev B | Core Bluetooth | Web Bluetooth in Chrome on Android |
| Use an invitation to a shared device | Yes | Same-origin HTTPS |
| Explore a destination | MapKit | Google Maps link |
| Plan a walk within a time budget | Walkable | — |

## Try Replay first

Replay uses the same 8,192 recorded bytes on both platforms. No hardware, account or invitation is required. Keep the centre, radius and mode fixed to reproduce a destination.

### Web

Run this from the repository root and open [localhost:8000](http://localhost:8000).

```sh
python3 -m http.server 8000 --bind 127.0.0.1 --directory web
```

Choose **Replay**. Allow location access or enter coordinates manually. Try latitude 41.38, longitude 2.17 and a 500 m radius. Switch between Attractor and Void to compare two places in the same draw.

For a phone, serve the contents of `web/` over HTTPS. Web Bluetooth requires a secure context. No build step or package installation is needed.

For shared draws, serve the web files from the same dedicated HTTPS origin as the invitation and draw endpoints. In Chrome on Android, follow the invitation into the browser or paste the full link under **Have an invitation?** Check the server and choose **Accept invitation**. Tap **Draw from shared Kybos** to get a new point cloud.

Access is saved in this browser’s local storage. Use a private device and avoid private browsing for persistent access. Clearing site data or choosing **Forget access** removes the credential locally. Only the host can revoke it on the server. Keep third-party scripts and other applications off this origin.

### iPhone

Open `ios/Liminal.xcodeproj` in Xcode, choose an iOS 17 or newer simulator and press ⌘R. If you decline location access, choose **Explore Barcelona**. The default build starts in **Replay**.

For a physical phone, select your Apple development team and a unique bundle identifier in Signing & Capabilities. The official build uses `science.kybos.liminal`. Bluetooth and Replay work without a server.

### Optional shared server

Create `ios/Local.xcconfig` (ignored by Git) before building Debug or Release. Use a bare DNS hostname without a scheme, port or path.

```xcconfig
KYBOS_HOST = shared.example.org
// Enable only with Associated Domains provisioning and a matching site association file
CODE_SIGN_ENTITLEMENTS = Liminal/Liminal.entitlements
```

Omit the second setting for pasted invitations only. CI can pass `KYBOS_HOST` directly to xcodebuild. An empty host disables shared requests. The configured hostname is visible in the built app.

## Live draws

- **Nearby device** — Hold the QREG-2000 button for three seconds to advertise. Select Rev B on iPhone or choose the Kybos device in the browser's Bluetooth picker.
- **Shared device** — On iPhone, open an invitation or paste it into the invitation screen. The app stores the device credential in Keychain. Access continues until revoked or the credential is lost. The client connects only to the configured host for shared draws and computes destinations locally. This repository contains the two clients only.

## How a point is chosen

Each draw produces 2,048 points. Each pair of little-endian 16-bit integers gives an angle and a radial sample. A square-root transform spreads the points uniformly by area. Eight rings and sixteen sectors divide the disk into 128 equal-area cells, with an expected 16 points per cell.

**Attractor** picks the densest cell, **Void** the sparsest and **Power** the largest absolute departure from 16, favouring the denser cell on a tie. **Blind Spot** takes the first point. Clusters and gaps arise naturally by chance.

**Walkable** checks up to five candidates against separate Apple Maps walking routes out and back. It budgets a 20% time margin and a five-minute stop. Route times are estimates. Check access and conditions before setting out.

[Privacy](https://kybos.science/liminal-privacy.html) · [Apache 2.0 license](LICENSE) · [Notices](NOTICE)

## Run the checks

```sh
./scripts/check-web  # Node.js, tested with v24
./scripts/check-ios  # macOS with Xcode
```

The checks cover the recorded draw, cross-client parity, simulated Bluetooth transfers, invitation handling and walking budgets. No live device or invitation is required.
