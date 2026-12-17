# Voxa

**Dictate on your Mac. Improve your English as you go.**

Voxa turns your voice into text in the app you’re using. Press a shortcut, speak,
and paste your words into messages, emails, notes, and more. Optional English
coaching helps you learn from what you say while you work.

## Speak instead of typing

- **Dictate from any app.** Start from the menu bar or a customizable shortcut.
  Finish or discard a recording from the compact floating bar.
- **Put your words where you need them.** Paste into the active app, copy to the
  clipboard, or copy the result later. Automatic pasting restores your previous
  clipboard when safe.
- **Finish and send.** Use a separate shortcut to paste and press Return in the
  same app—handy for sending a message.
- **See your words as you speak.** With Mistral’s live model, the dictation window
  writes what you say while you say it, and pastes it as soon as you stop. Other
  models show your voice and write the text at the end.
- **Stay in your flow.** The window sits above the Dock and becomes your English
  feedback. Drag it anywhere, or shrink it to a small pill. Voxa remembers both.

<img src="assets/screenshots/dictation.png" alt="Voxa dictation window with three lines of text being written as it is spoken, the elapsed time, and Stop, Send and Cancel buttons with their shortcuts" width="488">

Audio cues mark recording events.
Choose **Model**, **Output**, and **Max Recording** directly in the menu bar.
Changes made during dictation apply to the next recording.

## An English coach in your dictation

Turn on **English feedback** to get coaching after dictation. Your words are
pasted as dictated; suggestions appear separately for you to review.

- **Watch your mistakes fix themselves.** You see only the few words that were wrong.
  They turn red, move into place, and what changed ends up highlighted. Three mistakes take
  a second and a half, and there is nothing long to read.
- **Hear it.** Click a mistake to hear it said right, or press ⌘D for your whole dictation
  the way a fluent speaker would say it.
- **No mistakes, no window.** A clean dictation gets a short “No mistakes” and is gone.
- **Work on one habit at a time.** Voxa names the mistakes you repeat, such as “Word
  order in questions”, and picks one as your focus. Five clean dictations in a row and
  you move on to the next.
- **See whether you're improving.** Mistakes per 100 words, week by week, and each
  habit's trend.

<img src="assets/screenshots/english-feedback.png" alt="Voxa English feedback in a dark window: How can we avoid, We use a hash map and discussed the change in large type, with the corrected words on a lime highlight and the words that were said crossed out in red above them" width="488">

*Voxa’s feedback window, shown with sample text.*

Feedback opens in the same floating window after your text is delivered. It stays
open until you close it or start a new recording; clicking elsewhere
leaves it open. **Coach → Show Latest Feedback** reopens the latest
available review.

Enable **Coach → English feedback** in the menu bar.

## Your Mac workspace

- **Coach.** Open **Coach → Open Coach…** for **Today** (your focus habit and
  a topic to speak freely about), **Habits** (every habit with its last ten dictations,
  examples and search) and **Progress**.
- **Focused Settings.** In the same look, a searchable sidebar organizes **General**, **Shortcuts**,
  **Privacy**, and **API Keys**. General manages Mac permissions. Privacy contains
  nearby-text app exclusions and data details; everyday dictation and coaching
  controls are in the menu bar.
- **Fits your screen.** The Coach window resizes, and the floating review grows
  with its contents and scrolls when needed. Views follow the system light or dark
  appearance and accessibility preferences.

<img src="assets/screenshots/english-learning.png" alt="Voxa Coach showing the focus habit Word order in questions with an example, three of five clean dictations in a row, a topic to speak freely about, and the habits up next" width="900">

*The Coach window, shown with sample habits.*
[See Settings → Shortcuts](assets/screenshots/settings.png).

## Get started

You’ll need **macOS 13 or later**, an **OpenAI API key**, and an internet connection.
OpenAI API usage is billed separately. To transcribe with Mistral instead, also add a
**Mistral API key** and choose a model under **Model** in the menu bar: **Voxtral Mini
Realtime 3** writes while you speak, **Voxtral Small Transcribe 3** after you stop. English feedback uses OpenAI, or Claude with an Anthropic API key.

Voxa currently installs from source and requires Swift 6.0+ developer tools.
Follow the [installation guide](docs/usage.md#install), then:

1. Open **Settings… → API Keys** from the menu bar and save your OpenAI API key
   (and your Mistral API key if you’ll use Voxtral).
2. Open **Settings → General** to allow **Microphone**, **Accessibility**, and **Input Monitoring**.
3. Focus a text field, press **Option + F**, speak, and press it again to paste.

### Default shortcuts

| Action | Shortcut |
| --- | --- |
| Start / Stop dictation | **Option + F** |
| Finish & Send while recording in Autopaste mode | **Option + D** |
| Show your whole dictation said more naturally | **Command + D** |
| Close the feedback review | **Command + S** |
| Discard a recording or close feedback | **Esc** |

Change these in **Settings → Shortcuts**: click a key combination, press your
replacement, and release the keys to save it. Feedback displays the configured
shortcuts.

## Your data

Audio is sent to OpenAI for transcription, or to Mistral when a Voxtral model is
selected. The live model receives it while you speak, the others after you stop. English coaching is off by default;
when enabled, it also sends your dictated text for feedback, with additional API
usage. Nearby-text context is off by default. When
enabled, it sends an excerpt from the active app to help feedback fit your work;
you can exclude apps in **Settings → Privacy**.

Your API keys are stored in macOS Keychain. Voxa doesn’t save an audio or full-dictation
history to disk. Your coach keeps habit names, a few short corrected excerpts for each,
and text-free progress counts on your Mac.
[Usage and privacy details](docs/usage.md#audio-and-data).

---

[User guide](docs/usage.md) · [Development](docs/development.md) ·
[Architecture](docs/architecture.md) · [MIT License](LICENSE)

Bundled sounds are [CC0](Sources/Voxa/Resources/Sounds/Zen/LICENSE-AUDIO).
The interface font, Inter, is under the [SIL Open Font License](Sources/Voxa/Resources/Fonts/OFL.txt).
