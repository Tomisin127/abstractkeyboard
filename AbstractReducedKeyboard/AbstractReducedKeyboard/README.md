# Abstract Keyboard

<img width="591" height="289" alt="image" src="https://github.com/user-attachments/assets/b73651ae-ae8f-44b1-b096-1e273d140dac" />


An on-screen keyboard with **3-12 keys instead of 26**. Each key stands for several letters; a
dictionary + language-model decoder works out the word you meant and types it into whatever
application has the focus - Word, a browser, a terminal, a chat window.

Requires Windows and [AutoHotkey v2](https://www.autohotkey.com/). Double-click `AbstractKeyboard.ahk`.

## Using it

| Action | How |
|---|---|
| Type a word | Tap its keys, then **space** (or `. , ? !`, Enter). The suggestion strip shows the best word; the word is typed into your app when you commit it. |
| Different word | Tap another suggestion chip (word + space is typed). Dim chips are longer words that start with what you typed. |
| Spell an exact letter | **Right-click** a key (names, slang). Right-click the same key again quickly (about half a second, a little longer on keys with many letters) to step to its next letter; wait a moment to start a new letter. Words you spell this way are learned, with the capital if you used ⇧. |
| Fix the last letter | **↻** steps the last key through its letters. |
| Take back a word | **↶** deletes the last typed word from the app and reopens it for correction. |
| Capitals | **⇧** = next word, double-tap = caps lock. Sentences are capitalised automatically. |
| Digits / symbols / arrows | **123**. |
| Contractions | Tap **'** in the middle of a word: `don't`, `I'm`, `it's` are in the dictionary. |
| Move the window | Drag the title bar. Position, size, theme and options are remembered. |
| Settings | **⚙** (or the tray icon) swaps the keyboard for its settings page *in the same window*; **⚙** or **Done** swaps back. Layout (◀ ▶), size, theme, typing switches, local model and Jev are all on that one page. |

**Physical keyboard mode** (`Ctrl+Alt+P`): `Q W E R / A S D F / Z X C V` drive the key grid
system-wide, so you can practise a layout without the mouse. `Ctrl+Alt+K` hides/shows the window.

**Live typing** (on by default; Settings → "Show the word in the app while typing"): the composing word is also
kept in the target app and rewritten as the decoder changes its mind. Turn it off if it
fights with apps that react to every keystroke (autocomplete popups, terminals), and you will then see words only when you commit them.

## How it works

1. **Dictionary search.** `data/lexicon.txt` (60k words + contractions) is rewritten once per layout
   so each word becomes a short code of key numbers. Every keypress is one anchored regex over
   that text - no trie, so start-up is instant and memory stays small.
2. **Ranking.** `score = ln((1-a)·P(word) + a·P(word | previous word))`, using 112k word pairs, plus
   boosts for words you actually use (learned locally).
3. **Completions** (longer words than typed) are offered, never inserted automatically.
4. **Unknown words / names.** A second list of 29k rarer words is searched when few dictionary words fit. A
   boundary-aware letter-trigram model also guesses the spelling and competes with the dictionary on
   probability; with no match it offers five guesses. The composing word turns **amber** when it is a guess -
   right-click the keys to spell it exactly (letters you pin are always respected), and it is learned.
5. **Learning.** Words you pick or spell are remembered in `userdata\user.dat` and compete with the
   dictionary from then on.

Measured on a 53-word test passage (`tests\test_engine.ahk`), first suggestion correct:
12-key optimized 100%, 12-key classic 98%, 8-key 94%, 6-key optimized 96%, 3-key 72%.
Oracle top-1 over the 20k most frequent words (`optimizer\optimize_layout.py --evaluate`):
12-key classic 96.2% → **12-key optimized 99.2%**; 8-key classic 90.5% → **optimized 97.6%**.

## AI ranking (optional, llama.cpp / GGUF)

The built-in decoder only looks at one previous word. With AI ranking on, a small language model running **on
your PC** reads the whole sentence typed so far and re-orders the suggestions (for example "the / she / toe"
on a 3-6 key layout, where many words share a key pattern). It helps most on low key counts.

* `llm\llm_server.py` loads any `.gguf` through llama.cpp (llama-cpp-python) and returns log P(word | text) for
  the keyboard's candidate words, reusing the KV cache between taps. It listens on 127.0.0.1 only, needs a
  per-session token, never logs text, and exits when the keyboard exits.
* The keyboard shows its normal answer instantly and blends in the model's scores a moment later (requests are
  debounced to the last tap). If the helper is off, slow, or fails, nothing changes. A badge in the title bar shows
  the state: `AI …` loading, `AI ●` running, `AI !` problem (click it for details).

Set-up: run `llm\setup_llm.bat` once, put a `.gguf` in `llm\models` (0.1-0.5B parameters, Q4/Q8: SmolLM2-135M/360M,
Qwen2.5-0.5B), then **⚙ → AI → Local model** (or *Choose .gguf model…*).

Tuning in `userdata\keyboard.ini`: `llm_weight` (default 1.0; 0 = ignore the model), `llm_threads`, `llm_python`
(path to a specific `pythonw.exe`), and `llm_port` + `llm_token` to attach to a helper you started yourself:
`python llm\llm_server.py --model X.gguf --port 8765 --token SECRET`.
Debug it with `python llm\tests\test_llm.py [--model your.gguf]`.

## Jev - second opinion from a cloud decision model (optional, off by default)

[Jev](https://docs.typesafe.ai/) (TypeSafe) is a "System One" model: it does not write text, it answers a typed
question with a probability for every option. The keyboard asks one **Choice** question - *which of these words is the
person typing next?* - and blends the answer into the ranking, on top of the built-in decoder and (if on) the local model.

* **Every tap (default) or only when unsure.** In `jev_mode=always` Jev is asked on every tap that leaves two or more candidate
  words. *⚙ > AI > Jev on every tap* switches to `unsure`: only when the top two words are within
  `jev_margin` (default 2.5 in ln-score, about a 12x likelihood ratio), which is much cheaper.
* **Fast, never blocks typing.** The call is asynchronous with a 30 ms debounce (`jev_debounce_ms`) over one reused HTTPS
  connection; the normal suggestion shows immediately and is re-ordered when the answer arrives. A new tap aborts the request
  in flight (newest wins) and answers are cached. Speed is bounded by your network round trip to api.typesafe.ai.
* **On/off in one key:** `Ctrl+Alt+J` (`hotkey_jev`) toggles Jev and shows a tooltip; the settings window has the same switch.
* **Fails safe.** No key, no network, HTTP 401/403/429, timeouts: the keyboard keeps its normal ranking. Errors pause Jev for
  15-30 s, then it retries; a rejected key turns it off until you fix it (badge shows `AI !`, click for details).
* **Privacy - this one leaves your PC.** When asked, the last `jev_context_chars` (default 160) characters you typed and the
  candidate words go to TypeSafe (`api.typesafe.ai`). It is never asked in classic password fields, and never while *Learn words I
  use* is off (use that switch for sensitive text). There is no confirmation prompt; the settings window and `Ctrl+Alt+J` are the switch.
* **Cost.** Billed by TypeSafe per request token; *⚙ > AI > AI status…* shows the
  number of calls, average latency and input tokens this session.

Set-up: create a key at console.typesafe.ai/keys, then **⚙ > AI > Jev (cloud)** (it asks for the key; *TypeSafe key…* changes it later), or set
the `TYPESAFE_API_KEY` environment variable (preferred - `jev_key` in `keyboard.ini` is plain text).
The title-bar badge reads `J ●` (Jev only), `AI ●` (local model only) or `AI+J ●` (both).

Tuning in `userdata\keyboard.ini`: `jev_mode` (`always`/`unsure`), `jev_weight` (1.0; 0 = ignore Jev), `jev_margin`, `jev_min_context`, `jev_context_chars`,
`jev_debounce_ms`, `jev_timeout_ms` (2500), `jev_model` (default `jev-latest`; pin a version such as `jev-1.13.0` for stable behaviour).
Offline test (no network): `AutoHotkey64.exe tests\test_jev.ahk`.

## Typing into other applications

The keyboard window is created non-activating, so clicking it never steals focus. Text is injected
with `SendInput {Text}` (Unicode, layout independent). Notes:

* **Elevated (administrator) apps** ignore input from a normal process. Use *⚙ → Restart as
  administrator*.
* Some games / remote-desktop clients ignore synthetic input; set `send_mode=event` in
  `userdata\keyboard.ini` for a slower, more compatible method.
* If you type on the real keyboard between taps the app notices and drops its assumptions about the
  text before the cursor (e.g. the auto-space before a period).
* Learning is skipped in classic Windows password boxes. Browsers do not expose that, so use
  *⚙ → Learn words I use* (off) or *Forget learned words* when typing sensitive text.

## Settings, dialogs and focus

Settings are not a separate window: **⚙** replaces the suggestion strip, the key grid and the bottom row of the keyboard
with one settings page (same colours, same size, same non-activating behaviour, so the app you are typing into keeps the
focus). Changing the size, theme or layout rebuilds the keyboard in place and stays on the settings page, and the window
keeps its position (it is nudged back on screen if a bigger size would not fit).

Messages, confirmations (*Forget learned words*, *Statistics*, *How to use*) and the TypeSafe-key prompt are small themed
windows that open **in front of** the always-on-top keyboard, do not block it, and give the focus back to the app you were
typing into when they close. Short notices (physical keyboard mode, Jev on/off) are themed toasts. The tray icon menu follows
the dark / light theme through Windows' own menu theming (Windows 10 1903 or newer). Only the Windows file picker for
*Choose .gguf model...* stays a system dialog (it is owned by the keyboard so it opens in front of it).

## Troubleshooting

If text ever comes out wrong in a particular app, set `debug_log=1` in `userdata\keyboard.ini`, reproduce it, and read
`userdata\error.log`: it lists every batch of keystrokes sent (this logs typed text, so turn it off afterwards).

## Privacy

Typed text is **not logged**, and stays on your PC unless you turn on Jev (see above). The only files written are `userdata\keyboard.ini` (options),
`userdata\user.dat` (learned words and word pairs, plain text) and `userdata\error.log` (errors only).
User data goes in `<app folder>\userdata`, or `%APPDATA%\AbstractKeyboard` if the folder is read-only.

## Files

```
AbstractKeyboard.ahk        entry point, tray, hotkeys
lib\Gui.ahk                 non-activating keyboard window, incl. the settings page
lib\Theme.ahk               dark / light palettes, native menu theming
lib\Popup.ahk               themed popups: Popup base, Dialog (message/confirm/input), Toast
lib\Composer.ahk            typing session: capitals, spacing, undo, live preview
lib\Decoder.ahk             key presses -> ranked words
lib\Models.ahk              lexicon, word pairs, letter model, learned words
lib\Output.ahk              sends text/keys to the active window
lib\Llm.ahk                 optional connection to the llama.cpp helper
lib\Jev.ahk                 optional Jev (TypeSafe decision model) client
llm\                        llm_server.py, setup_llm.bat, models\, tests\
layouts\*.ini               letter groupings (add your own; up to 20 keys, every letter once)
config\weights.ini          decoder tuning
data\                       generated language data (lexicon, rare words, word pairs, letter model)
optimizer\                  build_lexicon.py (data), optimize_layout.py (layouts)
tests\test_engine.ahk       decoder / composer regression test
tests\test_jev.ahk          Jev parsing, gating and re-ranking test (offline)
```

### Make a layout
```
python optimizer/optimize_layout.py --keys 10 --cols 5 --out layouts/10-key-mine.ini
python optimizer/optimize_layout.py --evaluate layouts/*.ini
```
It appears in the ◀ ▶ layout picker on the settings page. Unassigned letters are parked on the last key with a warning.

### Rebuild the language data
```
python optimizer/build_lexicon.py
```
Inputs are in `optimizer/source/` (word frequencies and word pairs from the SymSpell English
dictionaries, MIT-licensed, derived from Google Books n-grams; plus a Wikipedia-style word list used
as a spelling filter).

### Run the test
```
AutoHotkey64.exe /ErrorStdOut tests\test_engine.ahk
```

## Known limits

* Letters only in the key grid - digits and symbols are tapped individually on the **123** page.
* English only; the lexicon and letter model are English.
* No predictive "next word" suggestions yet (the word-pair model and the optional AI only improve ranking).

## Running under Wine (Linux)

    sudo apt install wine xdotool x11-utils python3
    AHK=/path/to/AutoHotkey64.exe ./run-wine.sh
    AHK=/path/to/AutoHotkey64.exe ./run-wine.sh --llm /path/model.gguf   # needs: pip install llama-cpp-python numpy

For the local model, then switch on Settings > AI > Local model.

* Native Linux windows are typed into through `wine/x11_bridge.py` (loopback only, per-session token).
  X11 and XWayland windows only, not native Wayland ones.
* While a Linux window has the focus, the global hotkeys and physical keyboard mode do not receive input.
* Password fields in Linux apps cannot be detected: turn off "Learn words I use" before typing passwords.
