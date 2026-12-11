# iPhone transcription offload

Goal: let an iPhone 17 Pro Max transcribe podsum's nightly podcast batch (after midnight, while charging),
with the Mac mini as fallback. Step 1 is **Offload Bench**, a small app that measures how fast the iPhone
transcribes compared with the Mac mini (faster-whisper `small.en`, RTF 0.54).

## What the benchmark does

1. Takes the newest episode of an RSS feed (or a direct audio URL) and downloads it.
2. Cuts the first 5 min (or 30 min, or uses the full episode).
3. Transcribes it with each engine and shows the speed:
   - **Apple SpeechAnalyzer** (iOS 26, on-device)
   - **WhisperKit small.en** (same model as the Mac mini)
   - **WhisperKit large-v3-turbo** (more accurate, too slow for the Mac mini)
4. "Copy results" puts a text summary on the clipboard. Transcripts are saved and visible in
   Files → On My iPhone → Offload Bench.

Model downloads on first run: ~500 MB (small.en) and ~1.5 GB (turbo). The first run also compiles the
model for the Neural Engine, which can take a few minutes; the "load" time shows that separately.

## Build

GitHub Actions (`.github/workflows/build.yml`) builds an **unsigned** `.ipa` on every push to `main` and
publishes it as the release **latest**. The Xcode project is generated from `project.yml` with XcodeGen.

## Install with SideStore (free Apple ID)

One-time setup (needs a computer once):

1. On the iPhone: Settings → Privacy & Security → **Developer Mode** → on (restart required).
2. Install SideStore following https://docs.sidestore.io (it needs a pairing file made on a computer once,
   and the LocalDevVPN app, used to refresh apps on the phone itself).

Each new build:

1. On the iPhone, open https://github.com/davidtvrdon/iphone-app-offload/releases/tag/latest in Safari
   and download `OffloadBench.ipa`.
2. SideStore → My Apps → **+** → pick `OffloadBench.ipa` from Downloads.
3. Open SideStore at least once a week (or let its background refresh run) so the 7-day signature renews.

Free Apple ID limits: 3 sideloaded apps at a time (SideStore counts as one), 7-day signatures.
