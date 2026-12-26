#Requires AutoHotkey v2.0
#SingleInstance Force
#NoTrayIcon  ; replaced below once the tray menu is ready
Persistent
SetWorkingDir A_ScriptDir
CoordMode "Mouse", "Screen"
CoordMode "Menu", "Screen"
ProcessSetPriority "AboveNormal"

#Include lib\Util.ahk
#Include lib\Platform.ahk
#Include lib\Theme.ahk
#Include lib\Settings.ahk
#Include lib\Layout.ahk
#Include lib\Models.ahk
#Include lib\Decoder.ahk
#Include lib\Output.ahk
#Include lib\Stats.ahk
#Include lib\Llm.ahk
#Include lib\Jev.ahk
#Include lib\Composer.ahk
#Include lib\Popup.ahk
#Include lib\Gui.ahk

global gLogPath := ""
global gDebug := false
global gApp := App()
gApp.Start()

OnError(HandleError)
HandleError(err, mode) {
    LogLine("ERROR " err.Message " at " err.File ":" err.Line)
    return 1    ; keep running; the keyboard must never take the session down
}

; ---------------------------------------------------------------------------
class App {
    cfg := 0
    layout := 0
    lex := 0
    wm := 0
    lm := 0
    user := 0
    dec := 0
    out := 0
    stats := 0
    comp := 0
    llm := 0
    jev := 0
    kb := 0
    capture := false
    popups := []        ; open dialogs (kept alive while they are on screen)

    Start() {
        global gLogPath, gDebug
        this.cfg := Settings(A_ScriptDir)
        Theme.ApplyMenuMode(this.cfg.Get("theme"))      ; tray menu follows the dark / light theme
        gLogPath := this.cfg.userDir "\error.log"
        gDebug := this.cfg.Bool("debug_log")
        InstallKeybdHook()      ; lets us tell real typing apart from our own output

        data := A_ScriptDir "\data"
        this.lex := Lexicon(data "\lexicon.txt", data "\lexicon_rare.txt")
        if !this.lex.ok {
            MsgBox("data\lexicon.txt is missing.`n`nRun  python optimizer\build_lexicon.py  to create it.", "Abstract Keyboard", "Iconx")
            ExitApp
        }
        this.lm := LetterModel(data "\letter_model.txt")
        this.wm := WordModel()
        this.user := UserModel(this.cfg.userDir "\user.dat")

        this.layout := KeyboardLayout()
        this.LoadLayout(this.cfg.Get("layout"))

        this.stats := Stats()
        this.out := Output(this.cfg.Get("send_mode"))
        this.dec := Decoder(this.lex, this.wm, this.lm, this.user, this.layout, this.cfg.Tuning())
        this.comp := Composer(this.dec, this.out, this.cfg, this.user, this.stats, ObjBindMethod(this, "OnComposerChange"))
        this.comp.capNext := false
        this.llm := LlmClient(this.cfg, ObjBindMethod(this, "OnComposerChange"))
        this.comp.llm := this.llm
        this.jev := JevClient(this.cfg, ObjBindMethod(this, "OnComposerChange"))
        this.comp.jev := this.jev

        this.kb := KeyboardGui(this)
        this.kb.Build()
        this.kb.Show()

        this.wm.Load(data "\word_bigrams.txt")
        if this.cfg.Bool("llm_enabled")
            this.llm.Start()
        if this.cfg.Bool("jev_enabled")
            this.jev.Start()
        this.BuildTray()
        this.RegisterHotkeys()
        OnExit(ObjBindMethod(this, "Cleanup"))
        SetTimer(ObjBindMethod(this.user, "Save"), 30000)
    }

    LoadLayout(name) {
        path := A_ScriptDir "\layouts\" name
        try {
            this.layout.Load(path)
        } catch as e {
            LogLine("layout '" name "' failed: " e.Message)
            try {
                this.layout.Load(A_ScriptDir "\layouts\12-key.ini")
                name := "12-key.ini"
            } catch as e2 {
                MsgBox("No usable layout found in the layouts folder.`n`n" e2.Message, "Abstract Keyboard", "Iconx")
                ExitApp
            }
        }
        this.cfg.Set("layout", name)
    }

    ListLayouts() {
        list := []
        loop files A_ScriptDir "\layouts\*.ini" {
            if (SubStr(A_LoopFileName, 1, 4) = "test")      ; test fixtures are not for the picker
                continue
            list.Push(A_LoopFileName)
        }
        return list
    }

    OnComposerChange() {
        if (this.kb && this.kb.g)
            this.kb.Refresh()
    }

    PopupGone(p) {
        for i, q in this.popups {
            if (q = p) {
                this.popups.RemoveAt(i)
                break
            }
        }
    }

    Cleanup(*) {
        try this.llm.Stop()
        try this.jev.Stop()
        try this.kb.SavePos()
        try this.user.Save()
    }

    ; ---- tray ---------------------------------------------------------------

    BuildTray() {
        A_IconTip := "Abstract Keyboard"
        t := A_TrayMenu
        t.Delete()
        t.Add("Show / hide keyboard", (*) => this.kb.Toggle())
        t.Add("Physical keyboard mode", (*) => this.SetCapture(!this.capture))
        t.Add("Settings", (*) => this.ShowMenu())
        t.Add()
        t.Add("Quit", (*) => ExitApp())
        t.Default := "Show / hide keyboard"
        t.ClickCount := 1
        A_IconHidden := false
    }

    ; ---- global hotkeys ---------------------------------------------------------

    RegisterHotkeys() {
        HotIf()
        try Hotkey(this.cfg.Get("hotkey_toggle"), (*) => this.kb.Toggle(), "On")
        try Hotkey(this.cfg.Get("hotkey_capture"), (*) => this.SetCapture(!this.capture), "On")
        try Hotkey(this.cfg.Get("hotkey_jev"), (*) => this.JevHotkey(), "On")

        ; Physical keyboard mode: a block of real keys stands in for the on-screen grid.
        HotIf((*) => this.capture)
        rows := ["qwertyui", "asdfghjk", "zxcvbnm"]
        mapped := Map()
        for r, letters in rows {
            loop parse letters {
                mapped[A_LoopField] := true
                Hotkey("$" A_LoopField, ObjBindMethod(this, "PhysKey", r, A_Index, false), "On")
                Hotkey("$+" A_LoopField, ObjBindMethod(this, "PhysKey", r, A_Index, true), "On")
            }
        }
        loop 26 {
            ch := Chr(96 + A_Index)
            if !mapped.Has(ch) {
                Hotkey("$" ch, (*) => 0, "On")
                Hotkey("$+" ch, (*) => 0, "On")
            }
        }
        Hotkey("$Space", (*) => this.comp.Space(), "On")
        Hotkey("$Backspace", (*) => this.comp.Backspace(), "On")
        Hotkey("$Enter", (*) => this.comp.Enter(), "On")
        Hotkey("$Escape", (*) => this.comp.Cancel(), "On")
        Hotkey("$.", (*) => this.comp.Punct("."), "On")
        Hotkey("$,", (*) => this.comp.Punct(","), "On")
        Hotkey("$'", (*) => this.comp.Apostrophe(), "On")
        Hotkey("$+/", (*) => this.comp.Punct("?"), "On")
        Hotkey("$+1", (*) => this.comp.Punct("!"), "On")
        HotIf()
    }

    PhysKey(r, c, shifted, *) {
        lay := this.layout
        if (c > lay.cols)
            return
        idx := (r - 1) * lay.cols + c
        if (idx > lay.Count)
            return
        if (shifted && this.comp.shiftMode = 0)
            this.comp.shiftMode := 1
        this.comp.Key(idx)
    }

    SetCapture(on) {
        this.capture := on
        this.comp.ignoreNative := on
        this.kb.Refresh()
        Toast.Show(this, on ? "Physical keyboard mode ON  (" HotkeyName(this.cfg.Get("hotkey_capture")) " to leave)" : "Physical keyboard mode off")
    }

    ; ---- settings ---------------------------------------------------------------------
    ; Settings are a page of the keyboard window itself (see KeyboardGui.BuildSettings).

    ; Gear button / tray "Settings": flips the keyboard between typing and settings.
    ShowMenu(*) {
        if !this.kb.shown
            this.kb.Show()
        this.kb.ToggleSettings()
    }

    RefreshPanel() {
        if (this.kb && this.kb.g)
            this.kb.Refresh()
    }

    IsCapture(*) => this.capture
    IsStartup(*) => (FileExist(this.StartupLink()) != "")
    TogglePhysical(*) => this.SetCapture(!this.capture)

    ShowStats(*) {
        Dialog.Message(this, "Session statistics", this.stats.Summary(this.layout.Count))
    }

    ToggleAi() {
        if this.cfg.Bool("llm_enabled") {
            this.cfg.Set("llm_enabled", "0")
            this.llm.Stop()
            return
        }
        if (!this.llm.Launched() && this.llm.ModelPath() = "") {
            if !this.ChooseModel(true)
                return
        }
        this.cfg.Set("llm_enabled", "1")
        this.llm.Start()
    }

    ; ---- Jev ----------------------------------------------------------------
    ; The key prompt is a themed, non-blocking dialog that opens in front of the keyboard.
    ; (It used to be a native InputBox: modal, unthemed, and it could open BEHIND the always-on-top
    ; keyboard while the thread that opened it sat blocked - which looked like a frozen keyboard.)

    ToggleJev() {
        if this.cfg.Bool("jev_enabled") {
            this.cfg.Set("jev_enabled", "0")
            this.jev.Stop()
            return
        }
        if (this.jev.ApiKey() = "") {
            this.AskJevKey(true)        ; switched on as soon as a key has been entered
            return
        }
        this.EnableJev()
    }

    EnableJev() {
        this.cfg.Set("jev_enabled", "1")
        this.jev.Start()
        this.RefreshPanel()
    }

    ; One key press: Jev on <-> off. Shows a short notice because the title-bar badge is small.
    JevHotkey() {
        if (!this.cfg.Bool("jev_enabled") && this.jev.ApiKey() = "") {
            this.AskJevKey(true)
            return
        }
        this.ToggleJev()
        on := this.cfg.Bool("jev_enabled") && this.jev.state != "error"
        Toast.Show(this, "Jev " (on ? "ON  (" (this.cfg.Get("jev_mode") = "always" ? "every tap" : "when unsure") ")" : "OFF"))
        this.RefreshPanel()
    }

    ToggleJevMode(*) {
        this.cfg.Set("jev_mode", this.cfg.Get("jev_mode") = "always" ? "unsure" : "always")
    }

    AskJevKey(enableAfter := false) {
        Dialog.Input(this, "TypeSafe key"
            , "Paste your TypeSafe API key (console.typesafe.ai/keys).`n`nIt is saved in plain text in keyboard.ini. "
            . "To avoid that, leave this empty and set the TYPESAFE_API_KEY environment variable instead."
            , this.cfg.Get("jev_key"), ObjBindMethod(this, "OnJevKey", enableAfter), true)
    }

    OnJevKey(enableAfter, value, *) {
        this.cfg.Set("jev_key", Trim(value))
        if enableAfter {
            if (this.jev.ApiKey() != "")
                this.EnableJev()
            else
                Dialog.Message(this, "TypeSafe key", "No key was entered, so Jev stays off.")
            return
        }
        if this.cfg.Bool("jev_enabled")
            this.jev.Start()
        this.RefreshPanel()
    }

    ShowJevStatus(*) {
        j := this.jev
        txt := "State:  " (j.state = "ready" ? "ready" : j.state = "cooling" ? "paused after an error" : j.state = "error" ? "problem" : "off") "`n"
        if (j.detail != "")
            txt .= j.detail "`n"
        txt .= "`nModel:  " j.Model() "`n"
        txt .= "Asked:  " j.calls " times, " j.cacheHits " answered from the cache`n"
        if (j.calls > 0)
            txt .= "Average answer time:  " Round(j.totalMs / j.calls) " ms (last " j.lastMs " ms)`n"
        txt .= "Input tokens sent this session:  " j.inputTokens "`n"
        txt .= "`nMode:  " (this.cfg.Get("jev_mode") = "always" ? "every tap" : "only when unsure (jev_margin)") "`nToggle:  " HotkeyName(this.cfg.Get("hotkey_jev"))
        Dialog.Message(this, "Jev", txt)
    }

    ChooseModel(noRestart := false) {
        start := A_ScriptDir "\llm\models"
        DirCreate(start)
        ; the file picker is a Windows dialog: make the keyboard its owner so it opens in front of it
        ; (the keyboard is always on top and would otherwise cover it)
        if (this.kb && this.kb.g)
            this.kb.g.Opt("+OwnDialogs")
        file := FileSelect(1, start, "Choose a GGUF model", "GGUF models (*.gguf)")
        if (file = "")
            return false
        this.cfg.Set("llm_model", file)
        if (!noRestart && this.cfg.Bool("llm_enabled"))
            this.llm.Start()
        return true
    }

    ShowAiStatus(*) {
        l := this.llm
        if (l.state = "off" && this.jev.state != "off") {
            this.ShowJevStatus()
            return
        }
        if (l.state = "off") {          ; nothing is running yet: show how to set it up instead
            this.ShowAiHelp()
            return
        }
        txt := "State:  " (l.state = "ready" ? "running" : l.state = "starting" ? "loading the model" : l.state = "error" ? "problem" : "off") "`n"
        if (l.detail != "")
            txt .= l.detail "`n"
        if (l.state = "ready")
            txt .= "Last answer took " l.lastMs " ms.`n"
        txt .= "`nModel:  " (l.ModelPath() != "" ? l.ModelPath() : "(none selected)")
        if (this.jev.state != "off")
            txt .= "`n`nJev:  " this.jev.state (this.jev.detail != "" ? " - " this.jev.detail : "") "  (Settings > AI status for details)"
        Dialog.Message(this, "AI ranking", txt)
    }

    ShowAiHelp(*) {
        if IsWine() {
            Dialog.Message(this, "AI ranking set-up", "Under Wine the model runs on the Linux side:`n`n"
                . "1. pip install llama-cpp-python numpy`n"
                . "2. Start the keyboard with  ./run-wine.sh --llm /path/model.gguf`n"
                . "3. Settings > AI > Local model.")
            return
        }
        Dialog.Message(this, "AI ranking set-up",
            (
            "AI ranking lets a small language model that runs on this PC (llama.cpp, any .gguf file) re-order the "
            "suggestions using the whole sentence. Nothing is sent over the internet by the local model.`n`n"
            "1. Run  llm\setup_llm.bat  once (installs Python packages into llm\venv).`n"
            "2. Put a .gguf model in  llm\models  (a 0.1-0.5 billion parameter model such as SmolLM2 or Qwen2.5-0.5B, "
            "Q4 or Q8, is fast enough on a normal CPU).`n"
            "3. Settings > AI > Local model.`n`n"
            "The 'AI' badge in the title bar shows the state: ... loading, ● running, ! problem.`n`n"
            "Jev (optional, separate) is a cloud decision model: with your TypeSafe key it gives a second opinion "
            "on each tap (or only when unsure) and does send recent text over the internet. Toggle it with "
            HotkeyName(this.cfg.Get("hotkey_jev")) ". It can be combined with the local model."
            ))
    }

    ToggleOpt(key, *) {
        if (key = "live_preview")
            this.comp.Cancel()      ; while live typing is still on this removes the half-typed word from the app
        on := this.cfg.Toggle(key)
        if (key = "always_on_top")
            this.kb.g.Opt(on ? "+AlwaysOnTop" : "-AlwaysOnTop")
        else if (key = "autocap")
            this.comp.capNext := false
    }

    UseLayout(name, *) {
        this.LoadLayout(name)
        this.comp.SetLayout(this.layout)
        this.kb.Build()
        this.kb.Show(true)
    }

    ; Previous / next layout file (wraps around).
    StepLayout(dir, *) {
        names := this.ListLayouts()
        if !names.Length
            return
        cur := IndexOfItem(names, this.layout.fileName)
        i := Mod(cur - 1 + dir + names.Length, names.Length) + 1
        this.UseLayout(names[i])
    }

    SetScale(v, *) {
        this.cfg.Set("scale", v)
        this.kb.Build()
        this.kb.Show(true)
    }

    SetTheme(name, *) {
        this.cfg.Set("theme", name)
        Theme.ApplyMenuMode(name)
        this.kb.Build()
        this.kb.Show(true)
    }

    ForgetLearned(*) {
        Dialog.Confirm(this, "Forget learned words", "Delete every word and word pair the keyboard has learned from you?"
            , ObjBindMethod(this.user, "Forget"), "Delete")
    }

    ShowHelp(*) {
        Dialog.Message(this, "How to use",
            (
            "Tap the letter keys: each key stands for several letters, and the suggestion strip shows the most likely word. "
            "Space (or punctuation) types it into the app you were using; tap a suggestion to pick a different word.`n`n"
            "Right-click a key to spell an exact letter (names, unusual words); right-click it again quickly to step to its next letter.`n"
            (IsWine() ? "Next" : "↻") " steps the last letter through its options; " (IsWine() ? "Undo" : "↶") " takes back the last word and reopens it.`n"
            (IsWine() ? "Shift" : "⇧") " capitalises the next word (twice = caps lock).  123 shows digits, symbols and arrow keys.`n`n"
            "Physical keyboard mode (" HotkeyName(this.cfg.Get("hotkey_capture")) "): Q W E R / A S D F / Z X C V drive the grid, "
            "Space, Backspace, Enter, . , ' work as usual.  " HotkeyName(this.cfg.Get("hotkey_toggle")) " hides or shows this window."
            ))
    }

    StartupLink() => A_Startup "\Abstract Keyboard.lnk"

    ToggleStartup(*) {
        link := this.StartupLink()
        if FileExist(link) {
            FileDelete(link)
            return
        }
        if A_IsCompiled
            FileCreateShortcut(A_ScriptFullPath, link, A_ScriptDir)
        else
            FileCreateShortcut(A_AhkPath, link, A_ScriptDir, '"' A_ScriptFullPath '"')
    }

    RestartAsAdmin(*) {
        try {
            if A_IsCompiled
                Run('*RunAs "' A_ScriptFullPath '"')
            else
                Run('*RunAs "' A_AhkPath '" "' A_ScriptFullPath '"')
            ExitApp
        } catch {
            Dialog.Message(this, "Restart as administrator", "Could not restart with administrator rights.")
        }
    }
}
