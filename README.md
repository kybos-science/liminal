<img src="ios/Liminal/Assets.xcassets/AppIcon.appiconset/AppIcon.png" alt="Liminal app icon" width="96">

# Kybos Liminal

**Explore the improbable.**

Hold a thought in your mind. Let quantum noise choose a destination. Explore the strange coincidences that may lie between the two.

Liminal maps 2,048 points from one QREG-2000 draw. The instrument uses
quantum avalanche noise from two diodes.

| Feature | iPhone | Web |
| --- | --- | --- |
| Connect a QREG-2000 | Core Bluetooth | Web Bluetooth in Chrome on Android |
| Use Remote with or without an invitation | Yes | Same-origin HTTPS |
| Explore a destination | MapKit | Google Maps link |
| Plan a walk within a time budget | Walkable | — |

## Getting started

### Web

Open Liminal in a regular Chrome tab on Android. If you have an invitation, open it in the same browser to upgrade access. You don’t need an account. If Chrome offers **Install Liminal**, you can add it to your home screen.

Choose **Remote** for a free or invited draw or **QREG-2000** for nearby hardware over Bluetooth. Picture something you’d like to encounter. Tap **Generate my point** to start a fresh draw and keep the image in mind as the circles breathe. Allow location access or enter coordinates manually. Try latitude 41.38, longitude 2.17 and a 500 m radius. Choose a mode before drawing. Once you have a point, **Get walking directions** opens Google Maps. **Back to setup** keeps your settings and refreshes GPS unless you entered coordinates manually.

Access is saved in this browser’s local storage. Use a private device and avoid private browsing for persistent access. Clearing site data or choosing **Browser access → Forget access** removes the credential locally. Only the host can revoke it on the server.

To host the client, serve `web/` at the root of a dedicated HTTPS origin alongside `POST /redeem`, `POST /access` and `POST /draw`. Keep third-party scripts and other applications off this origin. The web client strips an invitation fragment from the address bar before sending the secret in a request body. Returning browsers check their credential without requesting a draw. The [Liminal server](https://github.com/kybos-science/liminal-server) serves these files and manages access to a USB-connected QREG-2000. Run `./scripts/check-web` for offline tests with simulated server responses.

### iPhone

Open `ios/Liminal.xcodeproj` in Xcode, choose an iOS 17 or newer simulator and press ⌘R. If you decline location access, choose **Explore Barcelona**. For a recorded test draw, launch the Debug simulator with the `-demo` argument.

For a physical phone, select your Apple development team and a unique bundle identifier in Signing & Capabilities. The official build uses `science.kybos.liminal`. Bluetooth works without a server.

### Optional Remote server

Create `ios/Local.xcconfig` (ignored by Git) before building Debug or Release. Use a bare DNS hostname without a scheme, port or path.

```xcconfig
KYBOS_HOST = shared.example.org
// Enable only with Associated Domains provisioning and a matching site association file
CODE_SIGN_ENTITLEMENTS = Liminal/Liminal.entitlements
```

Omit the second setting for pasted invitations only. CI can pass `KYBOS_HOST` directly to xcodebuild. An empty host disables Remote requests. The configured hostname is visible in the built app.

## Live draws

- **QREG-2000** — Hold the QREG-2000 button for three seconds to advertise. Select QREG-2000 on iPhone or choose the Kybos device in the browser's Bluetooth picker.
- **Remote** — Both clients offer two free draws per UTC day. The free quota uses a random token in Keychain or browser storage, replaced on the first guest draw each UTC day. Guest requests mark the bearer token with `X-Liminal-Guest: 1`. Each draw still uses all 8,192 bytes from the hardware. On iPhone, you can optionally open an invitation or paste it into the invitation screen. The app stores the device credential in Keychain. Friends & Family is lifetime access on the invited device until revoked or the credential is lost. After revocation, the next request can use the free allowance. The client connects only to the configured host for Remote draws and computes destinations locally. The host can set a cooldown and hourly limit for each invitation.

### After a draw on iPhone

**Get walking directions** opens the destination in Apple Maps. Swipe right from the left edge or tap **Back to setup** to clear the result and return to draw setup. In Point mode, tap the point type to compare results from the same draw.

Liminal does not track you. Kybos uses existing quota counters to calculate anonymous daily Remote draw totals. It never sends location, destinations or routes to Kybos. Apple Maps processes map areas and route endpoints on iPhone. The web app only sends a target to Google Maps when opening a preview or directions.

## How a point is chosen

Each draw produces 2,048 points. Each pair of little-endian 16-bit integers gives an angle and a radial sample. A square-root transform spreads the points uniformly by area. Eight rings and sixteen sectors divide the disk into 128 equal-area cells, with an expected 16 points per cell.

**Attractor** picks the densest cell, **Void** the sparsest and **Power** the largest absolute departure from 16, favouring the denser cell on a tie. **Blind Spot** takes the first point. Clusters and gaps arise naturally by chance.

Choosing **Walkable** sets the time budget without requesting a destination. For a live walk, tap **Prepare to draw**, hold a thought in mind, then tap **Generate my walk**. Only after that fresh draw completes does Liminal search for a route.

Liminal checks up to five coordinates from the draw in rank order. It keeps the first one with walking routes out and back that fit the budget. Apple Maps estimates both legs. It does not choose a landmark or replace the pin. Routes can end up to 30 metres from the coordinates. It budgets a 20% time margin and a five-minute stop. Route times are estimates. Check access and conditions before setting out.

[Privacy](https://kybos.science/liminal-privacy.html) · [Apache 2.0 license](LICENSE) · [Notices](NOTICE)

## Run the checks

```sh
./scripts/check-web  # Node.js, tested with v24
./scripts/check-ios  # macOS with Xcode
```

The checks cover the recorded draw, cross-client parity, simulated Bluetooth transfers, invitation handling and walking budgets. No live device or invitation is required.
