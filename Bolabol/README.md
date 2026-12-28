<p align="center">
  <img src="for GITHUB/BOLABOL_LOGO_WHITE.png#gh-dark-mode-only" width="160" alt="Bolabol logo">
  <img src="for GITHUB/BOLABOL_LOGO_BLACK.png#gh-light-mode-only" width="160" alt="Bolabol logo">
</p>

<h1 align="center">Bolabol</h1>

<p align="center">
  <strong>Your voice. Your words. Ready to use.</strong>
</p>

<p align="center">
  AI-powered voice input for your Mac.<br>
  Dictate, rewrite, translate, format, and insert polished text into any app — with local and cloud AI models.
</p>

<p align="center">
  <a href="https://github.com/Pavan-Gopa/BOLABOL/releases/latest"><img src="https://img.shields.io/github/v/release/Pavan-Gopa/BOLABOL?style=flat-square&label=release&color=2ea44f" alt="Release"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B%20Apple%20Silicon-111111?style=flat-square" alt="macOS 14+ Apple Silicon">
  <img src="https://img.shields.io/badge/Swift-SwiftUI-F05138?style=flat-square" alt="Swift / SwiftUI">
  <a href="../LICENSE"><img src="https://img.shields.io/badge/license-BSL%201.1-6f42c1?style=flat-square" alt="Business Source License 1.1"></a>
  <a href="../LICENSING.md"><img src="https://img.shields.io/badge/production-5%20humans%20free-2ea44f?style=flat-square" alt="Five active human users free"></a>
</p>

---

## Overview

**Bolabol** is a native Apple Silicon macOS application designed for effortless voice dictation, translation, and text polishing.

<p align="center">
  <img src="for GITHUB/Hud-demo.gif" width="600" alt="Bolabol HUD Demo">
</p>

### Key Features

- **Local & Offline Speech Recognition (ASR)**: Native support for WhisperKit, Parakeet/FluidAudio, Canary Core ML, and GigaAM Core ML on Apple Neural Engine.
- **Two-Stage Pipeline**: Keeps your exact raw transcript while generating polished variants.
- **Polishing & Translation**: Polish and translate dictated text into any target language using cloud LLMs (GigaChat, Gemini, OpenAI, OpenRouter) or local MLX models.
- **Floating HUD Overlay**: Dictate over any app using global hotkeys (`Option+S` for dictation, `Option+1` / `Option+2` for polishing and translation).
- **System-Wide Insertion**: Insert polished text directly into active text fields across macOS.
- **Privacy First**: Choose local models to keep audio and text completely on-device.

---

## Audio input

Click the microphone below **Record** or beside the record button in a note or translation window. Choose **System default** to follow macOS, or select a device to use only in Bolabol. The selection is saved for notes, hotkey dictation and translation. Matching device names are numbered.

For a stereo or multichannel device, open the microphone menu again and use the channel submenu. Choose one numbered channel to isolate a microphone, or **Mix all channels** for the original mono mix. Choosing a numbered channel pins the device. The meter follows the recorded signal.

Choose the input before recording. If a pinned device or channel is unavailable, reconnect it or choose another input. Bolabol will not silently substitute the system microphone. If an input disconnects during recording, press **Stop** to keep the captured portion.

---

## Offline speech and translation

Open **Settings → Local Models**. The two new Core ML speech models support Apple Silicon Macs running macOS 15 or later. Older macOS versions can keep using the existing models.

- **[GigaAM v4](https://huggingface.co/smkrv/gigaam-v4-e2e-rnnt-coreml)** (483 MB) handles Russian dictation with punctuation and capitalization. The app compiles the Core ML packages during installation.
- **[GigaAM Multilingual v2](https://huggingface.co/smkrv/gigaam-multilingual-v2-e2e-rnnt-int8-coreml)** (843 MB) uses 21 languages and starts in Auto. Choose a specific input language in Hotkey settings or right-click the language control in the Raw HUD. Click to cycle through Auto and supported languages from your speech pair. The selection is independent of the translation target.

Both models work on recordings and imported files. Longer audio is split at speech boundaries. Initial Core ML preparation may take several seconds. Speech recognition does not translate the text.

Under **Translation**, download **[Hy-MT2 1.8B · MLX](https://huggingface.co/mlx-community/Hy-MT2-1.8B-4bit)** (1.02 GB) and choose **Use**. The same option appears in the translation window's provider menu once installed. To translate English into Russian, select **Русский** as the target. A new request uses fresh context. Bolabol releases idle translation weights after three minutes. The limit per request is 4,096 input tokens including instructions. A failed Hy-MT2 request returns an error locally.

This selection covers full and quick translation and the translation-provider step in the output pipeline. Cloud dictation and polishing have separate settings. Choose local speech recognition and disable cloud polishing or use a local polishing model for an entirely offline workflow.

Downloads use pinned Hugging Face revisions with SHA-256 verification. Under the default model root `~/AI_LOCAL_MODELS`, speech models live in `whisperkit/gigaam/` and the translator in `translation/Hy-MT2-1.8B-4bit/`. The packages include their respective licenses (MIT for GigaAM and Apache-2.0 for Hy-MT2). Weights are not bundled with the application.

---

## Screenshots

### Main Interface
![Main Screen](<for GITHUB/Главный экран.png>)

### Floating HUD & Recording
| HUD over applications | Recording state | Processing state |
|:---:|:---:|:---:|
| ![HUD background](<for GITHUB/как это выглядит на фоне другого приложения.png>) | ![HUD recording](<for GITHUB/один из тех скинов HUD -запись.png>) | ![HUD processing](<for GITHUB/Ожидание - processing.png>) |

### Provider & Model Quick Switcher
![Provider switcher](<for GITHUB/выбор провайдера и модели через HUD.png>)

### Translation Windows
| Full Translation Window | Quick Translation |
|:---:|:---:|
| ![Full translation](<for GITHUB/окно полного экрана перевода.png>) | ![Quick translation](<for GITHUB/окно быстрого перевода .png>) |

---

## Installation

1. Download **`BOLABOL.dmg`** from the [Latest Release](https://github.com/Pavan-Gopa/BOLABOL/releases/latest).
2. Open the disk image and drag **Bolabol.app** to your **Applications** folder.
3. Launch Bolabol from Applications.

---

## Requirements

- **Mac with Apple Silicon** (M1/M2/M3/M4)
- **macOS 14.0** (Sonoma) or later

---

## Building from Source

```bash
git clone https://github.com/Pavan-Gopa/BOLABOL.git
cd BOLABOL/Bolabol
./script/build_and_run.sh
```

To build a notarized release DMG:
```bash
./script/build_release_dmg.sh --notarize
```

---

## License

BOLABOL uses **Business Source License 1.1** with a **Five-Person Grant**.

Up to **five active human users** in one organization may use BOLABOL in production for free. The **sixth active user** requires a commercial license. Certain OEM, resale, white-label, hosted/managed service, and embedded product uses require commercial terms regardless of team size.

Every specific BOLABOL version has a **three-year Freedom Clock** and automatically transitions to **GNU GPL v3 or later** three years after its first public distribution.

See the canonical [`LICENSE`](../LICENSE), the human-readable [`LICENSING.md`](../LICENSING.md), and [`COMMERCIAL.md`](../COMMERCIAL.md).
