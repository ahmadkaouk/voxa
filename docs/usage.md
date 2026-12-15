# Voxa user guide

See the [README](../README.md) for a quick introduction to Voxa.

## Get started

Voxa is currently built from source. You'll need:

- **macOS 13 or later.**
- **Swift 6.0 or later**, provided by Xcode or the Xcode Command Line Tools.
- **An OpenAI API key and an internet connection** for transcription and English feedback.
  To transcribe with Mistral's Voxtral instead, you also need a **Mistral API key**.

Check your compiler with `swift --version`. If the developer tools are missing,
install them with `xcode-select --install`.

### Install

```bash
git clone https://github.com/ahmadkaouk/voxa.git
cd voxa
./scripts/install.sh
open /Applications/Voxa.app
```

The installer builds and signs Voxa, installs it in `/Applications`, and creates
`dist/Voxa.dmg`. When updating an existing installation, finish your dictation
and quit Voxa first. The installer preserves a signed backup of the previous app.

### Set up Voxa

1. Open Voxa from the menu bar and choose **Settings… → API Keys**. Save your OpenAI API
   key, and your Mistral API key if you'll transcribe with Voxtral. Voxa stores both in
   macOS Keychain.
2. Open **Settings → General** and allow the permissions needed for the features you use:

   | Permission | Used for |
   | --- | --- |
   | Microphone | Recording your voice |
   | Accessibility | Pasting into another app; reading nearby text when automatic context is enabled |
   | Input Monitoring | Recognizing global shortcuts |

3. Focus a text field, press **Option + F**, and speak. Press it again to
   transcribe and paste your words.

In **General**, choose **Allow…** to respond to the first microphone prompt, or
**Open Settings…** to enable access in macOS System Settings. **Manage…** opens
permissions you have already enabled. Return to Voxa after making changes.
Missing permissions also have **Enable…** actions in Voxa's menu.

## Using Voxa

### Recording controls

| Action | Default control |
| --- | --- |
| Start / Stop | Press **Option + F** to start; press again to finish and paste |
| Record with the mouse | Choose Start Recording in the Voxa menu, then click the stop square on the bar to finish |
| Finish & Send | Press **Option + G** while recording in Autopaste mode |
| Discard a recording | Press **Esc** while recording (also cancels microphone startup) |

Choose the transcription model, output mode, and recording limit directly from
the menu bar's **Model**, **Output**, and **Max Recording** menus. Feedback and
nearby-text switches are under **Coach**. Missing permissions have
**Enable…** actions in the menu bar that open macOS System Settings.

Settings contains **General** for permissions, **Shortcuts**, **Privacy**, and **API Keys**.
The **Model** menu offers GPT-Transcribe and GPT-4o Mini Transcribe (OpenAI), and
Voxtral Small Transcribe 3 and Voxtral Mini Realtime 3 (Mistral). Both Voxtral models use your Mistral key; English feedback,
practice checks and sentence fixes use the service chosen in **Settings → API Keys**.

**Voxtral Mini Realtime 3** is live: it receives your voice while you speak, writes the
words in the dictation window, and is nearly finished when you stop. If its connection
fails, the window says **No live words**. Keep talking: when you stop, Voxa sends the
recording to Voxtral Small Transcribe 3 instead. Spoken practice answers also use
Voxtral Small Transcribe 3. The other models transcribe after you stop. Mistral prices the
two models differently; check its pricing page before switching.

**Fix Mistakes While I Speak** in the menu bar corrects each sentence as you finish it. It needs
the live model and the key of your feedback service: Claude uses Haiku 5.5 for speed, OpenAI its
feedback model. It is off until you turn it on.

- It fixes grammar, misheard words, "um"s and repeated words. Your wording and order stay.
- Changed words are marked in lime for about two seconds. The fixed text is what gets pasted.
- When you stop, Voxa waits up to two seconds for fixes still on their way, usually only the last
  sentence. A sentence that is late, fails, or comes back as something other than your own
  sentence is pasted as you said it.
- If fixes cannot be loaded, the window says **Not fixing mistakes**. Dictation goes on.
- English feedback reviews what you really said, not the fixed text. Say it again and Speak
  Freely are never fixed.

Change shortcuts in **Settings… → Shortcuts**.
Click the displayed key combination to record a replacement; release the keys to save.
Start / Stop, Finish & Send, Save feedback and Cancel / Close are configurable.
Shortcuts cannot overlap. Save feedback requires a modifier and one key;
Cancel / Close accepts Escape or a modifier and one key.
Press **Esc** while capturing a shortcut to cancel without closing Settings,
or click the same control again. When editing Cancel / Close, Escape assigns Escape.
**Max Recording** sets the recording limit; the default is five minutes. Discarding a
recording skips output, and transcription too unless a live model has already begun.

The dictation window appears at the bottom center of the screen, above the Dock. It is
dark in both appearances.

- **Your words.** With a live model, words appear as they are heard. The newest stay grey
  for a moment, and lime bars at the end follow your voice. The window grows from two to
  four lines, then older lines scroll away. Until the first word, and with models that
  transcribe after you stop, it shows your voice as a waveform.
- **The bar below** shows the elapsed time, **Stop** and **Cancel** with your own shortcuts.
  Stop inserts the text; Cancel discards the recording.
- **The button at the top right** shrinks the window to a small pill with the time. Point
  at the pill for cancel and stop, or click it to bring the full window back. Voxa
  remembers the size you chose.

After you stop, the window shows **Finishing** until the text is inserted, then disappears
without a confirmation. If English feedback is still being analysed, a **Reviewing** pill
stays. When ready, the full feedback opens in the same place, growing from the same
bottom edge.

Drag the dictation window or the feedback header to move them; Voxa remembers the shared
position across recordings and app restarts. Feedback follows the system appearance:
white in light mode and charcoal in dark mode, with green accents.
Feedback grows to
fit its contents up to a screen-safe height; longer content remains scrollable without
visible scroll indicators. Click a fix to open its explanation and other ways to say it
directly below that fix. The popup grows upward from its bottom edge as you
open an explanation. Reduced Motion keeps the window's size changes and
cursor bars still. Increased Contrast strengthens the outline and secondary text.

Model, output, and recording-limit menus remain available during dictation.
Changes made while recording or processing are saved for the next recording.

**Finish & Send** finishes recording, pastes, and sends Return to the same app. This submits
in chat apps and inserts a newline in editors. It requires Accessibility access
and is skipped if you switch apps. Plain Enter keeps its normal behavior in the app
you’re using. Other finish controls paste without pressing Return. Finish & Send
needs one key plus a modifier and cannot overlap Start / Stop.

### Choose where text goes

Select a mode under **Output**:

| Mode | Behavior |
| --- | --- |
| **Autopaste (Keep Clipboard)** | Pastes into the active app and restores the previous clipboard when safe. This is the default. |
| **Clipboard Only** | Replaces the clipboard with the transcript for you to paste. |
| **None** | Keeps the latest transcript in memory without automatically copying or pasting it. |

If automatic pasting doesn't work in a particular app, use **Output → Copy Last
Transcript** and paste manually. The latest transcript remains available until
you replace it with another dictation or quit Voxa.

## Audio and data

### English coach

Enable **Coach → English feedback** in the menu bar for background English coaching.
Dictation is inserted normally and never rewritten; feedback failures do not interrupt it.

Feedback covers your English only: grammar, word choice and natural phrasing. It never
judges or completes what you explain, and it keeps technical terms as you said them.
The review is built to read in a few seconds:

- The title counts the top fixes (at most four) and says how many belong to your focus habit.
- Each fix is one **You said → Better** row. Unchanged words are grey, wrong words are
  struck through in red, and better words sit under a lime highlighter. A fix that belongs
  to the habit you are working on carries a **Your focus** tag.
- Click a row for a one-line reason in plain words and, for important fixes, two or
  three other ways to say it, each labelled (“more precise”, “casual, shorter”).
- **+ N smaller fixes** shows the rest, most important first.
- Words that speech recognition probably misheard (for example “O and squared” for
  “O of n squared”) appear in one grey **Not counted** line, never as mistakes.
- **Said more naturally** sits on the dark card beside the fixes and rewrites the whole
  dictation the way a fluent speaker would say it out loud: same ideas, same order,
  rewritten from scratch where needed. Opening a fix never pushes it out of view.
  **Compare** (⌘D) shows each of your sentences struck through above its natural version;
  **Clean** switches back. **Listen** reads the natural version with the system voice,
  on this Mac.

A dictation with no mistakes still gets a review when the natural version differs, and
none when it is already natural. Reviews follow the system light or dark appearance and
grow before scrolling while the footer stays visible.

The panel appears after delivery without taking focus and stays open until you close it.
It has no countdown and does not disappear when you move the pointer or click elsewhere.
Starting a new recording hides the current review; **Coach → Show Latest Feedback**
reopens an available review until another transcript replaces it.

- **Say it again / ⌘R:** record the same idea once more. Nothing is pasted or copied. The review
  stays on screen while you speak, so you can read from it. Finish with **Stop and check** or your
  dictation shortcut; the panel then shows, for example, **3 of 4 fixed**:
  a check on each fix that landed, **Still there** with a new You said → Better pair for
  one that did not, and **Not said this time** for a part you left out. The dark card shows
  your second try with the fixed words highlighted; ⌘D switches to the natural version.
  Cancelling the recording brings the first review back unchanged. A second try is
  practice: it is never counted in your progress.
- **Done / ⌘S** and **Close / Esc:** close the review. There is nothing to save by hand;
  your coach has already noted the habits in it.
- **Compare / ⌘D:** show or hide the sentence-by-sentence comparison. It only acts while
  a review with a natural version is open.

These are the default shortcuts. Customize them in **Settings → Shortcuts**;
the feedback buttons show your current combinations. Click a combination, press
the new keys, and release them to save. Escape can be assigned to Cancel / Close.
While feedback is visible these keys act on it; otherwise they pass through normally,
and plain S, D and R always type normally. During recording, Esc discards the recording
before transcription and output. Global shortcuts require Accessibility access.

#### Habits and your focus

Your coach names the specific mistakes you repeat, in plain words: “Word order in
questions”, “Missing a / the”. A mistake becomes a habit once it has been corrected twice.
A later dictation is judged for a habit only when it had the chance to show it: a slip
when it was corrected, clean when you got it right.

One habit is your **focus**: the one that slips most, unless you choose another with
**Make it my focus**. Five clean dictations in a row retire a habit and the next one takes
over. A retired habit that slips again comes back.

Open **Coach → Open Coach…**:

- **Today:** your focus with its latest example and rule, how many clean dictations in a
  row you have out of five, and **Practise · 2 min**. **Speak freely** offers a topic to
  talk about for a minute: it records like a dictation, pastes nothing, and ends in a
  normal review. **Up next** lists the habits that follow.
- **Habits:** every habit as a You said → Better row with its last ten judged dictations
  (filled is clean, hollow is a slip). Click one for the rule, your latest examples,
  **Practise this** and **Make it my focus**. Retired habits are listed under **Fixed**.
  The search field matches habit names, rules and examples. **Clear coach history…**
  removes everything the coach has kept.
- **Progress:** mistakes per 100 words for the last eight weeks, minutes spoken and
  practice sessions this week, habits fixed, and each habit's slips per 1,000 words for
  the last four weeks against the four before. A week needs at least 50 words to show a rate.

#### Two-minute practice

**Practise · 2 min**, **Practise this** or **Coach → Practise Now** opens five short spoken
exercises on one habit: say a sentence with the mistake in it the right way, change a
correct sentence so that it needs the rule (“Turn it into a question”), and answer a small
situation. Press **Space** to answer out loud and again to stop, or choose **Type instead**.
Recording stops by itself after 30 seconds. Each answer is **Right**, **Almost** with a
You said → Better pair and one reason, or not judged when it could not be understood.
**Show a hint** gives the first words; **Skip** moves on. The last screen shows how many
you got right first try and the habit's record in your real dictations.

Practice never pastes, never changes your last dictation, and does not move a habit's
clean run: only real dictations do. Dictation is paused while the practice window is open.

Settings also has a sidebar search. Search for a page or a control, such as
“excluded apps”, “shortcuts” or “Keychain”, then choose the matching page.

Feedback is off by default. Enabling it sends transcript text in an additional
request, with additional usage cost, to the service chosen under **Settings → API Keys →
English feedback**: OpenAI (`gpt-6-luna`, low reasoning effort, `store: false`, which does
not guarantee zero provider retention; see [OpenAI data controls](https://developers.openai.com/api/docs/guides/your-data))
or Claude through Anthropic's Messages API with your Anthropic API key, at low effort, using the
model chosen there: Sonnet 5.5 (the default), Haiku 5.5 or Opus 5.5. With Sonnet and Opus, a request
Claude declines on safety grounds is re-run on Anthropic's recommended fallback model; Haiku has none. The choice applies to reviews, Say it again and practice; transcription
still uses the **Model** menu, since Claude doesn't transcribe audio. When a service refuses,
for example over an empty credit balance, its own reason is shown under **Coach** in the menu.
Each feedback request also carries the names and rules of up to 16 of your habits, so
the same mistake is recognised again; their examples are not sent. **Say it again** sends
both attempts and the fixes in one more request. Practice sends the habit, its examples
and your answer; speaking also sends audio to the configured transcription service. All
of these incur additional API usage. Audio, reviews, second tries and practice answers
stay in memory and are never written to disk.

The coach keeps one file, `~/Library/Application Support/Voxa/coach.json`: each habit's
name, rule and up to five short examples (the few words that were corrected, never a whole
dictation), and for each reviewed dictation its date, word count, length, number of
mistakes and the habits it touched, for up to 3,000 dictations. Nothing from nearby text
is kept. Disabling feedback cancels pending requests and clears the open review; what the
coach has kept remains until you choose **Clear coach history…**.

Earlier versions saved lessons in `corrections.json`, mistake categories in
`learning-progress.json` and review timing in `practice-history.json`. Voxa no longer
reads or writes these files and leaves them where they are; you can delete them.

### Automatic text context

Enable **Coach → Use Nearby Text Automatically** in the menu bar
to give English feedback more background while you work. It is off by default,
including after upgrading. English feedback must also be enabled.

At recording start, VOXA reads text around the cursor through macOS Accessibility.
For an empty or short multiline editor, it also looks for visible text immediately
above it in the same pane. It prioritises the nearest text, skips controls and
sidebars, and keeps at most 2,400 UTF-16 units. A **Context from…** label identifies
the source app in feedback. Editor and conversation support depends on the app;
the implementation uses bounded Accessibility reads rather than an app-specific
chat integration. It does not scroll or select text.

Capture runs alongside recording with a 450 ms budget and short per-read timeouts.
Dictation never waits for it. Missing Accessibility access, unsupported apps, a
changed app/window/focus, or a slow read simply means feedback proceeds without
context. Protected password/search fields are skipped. **Settings → Privacy →
Add App…** lets you disable capture for any app, including an entire browser.
Excluded apps appear directly on that page; remove an app with its minus button
to allow context again.

Only text is sent, in the existing feedback request: no screenshots, OCR, extra
model call, or change to the audio transcription/pasted output. The excerpt is
untrusted background for interpreting references and phrasing; every quoted fix and
natural-version sentence is checked against your original dictation. Raw context is kept only for
the current capture/request and is not written to history or logs. Provider data
retention still applies. Turning context off or changing exclusions clears an
in-progress capture and cancels pending feedback that used context; a request
already sent cannot be recalled. Practice never captures context.

The **Privacy** page keeps app exclusions and sending, storage, and practice
details together. Open **Coach → Open Coach…** in the menu bar for your habits,
progress and practice.

### Dictation data

Voxa records audio locally and sends the completed recording to OpenAI for
transcription, or to Mistral when a Voxtral model is selected. With the live model, audio is
streamed to Mistral while you speak, so a recording you cancel has already been partly sent. With **Fix Mistakes While I Speak** on, each
finished sentence and the two before it also go to your feedback service while you speak. **Transcription requires internet access.**

The app holds recordings and the latest transcript in memory; it does not save
an audio or full-transcript history to disk. Your coach's habits, their short examples and text-free progress
are persisted. API keys entered in the app are stored
in macOS Keychain, and preferences are saved locally. See the
[architecture guide](architecture.md) for details about data handling and
clipboard recovery.
