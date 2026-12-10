# Menu bar icons

Source artwork for the menu bar icons. Every icon is a vector **template image**:
pure black with alpha only, so macOS tints it for light/dark mode, the wallpaper
and the pressed state.

## Files

| File | State |
| --- | --- |
| `VPNDisconnected.svg` | not connected (the app dims it with `appearsDisabled`) |
| `VPNConnecting00–11.svg` | connecting, 12 animation frames |
| `VPNConnected.svg` | connected (padlock badge) |
| `VPNError.svg` | connect failed or tunnel dropped (`!` badge) |
| `Preview.png` | all states side by side |

The app ships the PDF exports of these in `Resources/MenuBar/`; `build.sh`
copies them into the bundle.

## Spec

- 18 × 18 pt, drawn on a 24-unit grid; fits the 24 pt menu bar
- Black only, opacity carries the shading; the gap around each badge is a real
  cutout, no stacked masks
- Connecting frames use 30% / 55% / 100% opacity, which template images support
- No red for the error state: template images drop colour, so the `!` badge
  carries the meaning
- The connecting animation steps every 0.1 s and slows down when Reduce Motion
  is on
