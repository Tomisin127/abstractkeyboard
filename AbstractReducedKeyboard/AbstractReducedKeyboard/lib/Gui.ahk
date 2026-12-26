; ---------------------------------------------------------------------------
; KeyboardGui - the on-screen keyboard window
;
;   [ drag bar:  title                         ⚙  –  ✕ ]
;   [ composing word | suggestion chips ...    ↶  ↻   ]
;   [ key grid (letters)  or  symbols page             ]
;   [ ⇧  123  ,  '  [ space ]  .  ?  ⌫  ↵              ]
;
; Settings are a third page of this same window: ⚙ swaps the strip, grid and bottom row for
; the settings page and swaps them back. There is no separate settings window.
;
; The window is created with WS_EX_NOACTIVATE and every key is a static control
; driven by mouse messages, so clicking never moves the focus out of the
; application being typed into.
; ---------------------------------------------------------------------------
class KeyboardGui {
    static SymRows := [
        ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"],
        ["@", "#", "$", "%", "&", "*", "-", "+", "=", "/"],
        ["(", ")", ":", ";", '"', "'", "!", "?", "_", "\"],
        ["Esc", "Tab", "←", "↑", "↓", "→", "Del", "Home", "End", "~"]
    ]
    static NavKeys := Map("Esc", "{Escape}", "Tab", "{Tab}", "←", "{Left}", "↑", "{Up}", "↓", "{Down}",
                          "→", "{Right}", "Del", "{Delete}", "Home", "{Home}", "End", "{End}")

    static ArrowText(label) {
        static names := Map("←", "Left", "↑", "Up", "↓", "Dn", "→", "Right")
        return names.Has(label) ? Sym.T(label, names[label]) : label
    }

    app := 0
    g := 0
    th := 0
    s := 1.0
    hit := Map()
    mainKeys := []
    symKeys := []
    setKeys := []        ; every control of the settings page
    setMarks := []       ; [{item, fn, label}]  settings buttons that light up while fn() is true
    stripKeys := []      ; composing word, chips, undo / cycle
    botKeys := []        ; bottom row
    sLayout := 0         ; the layout name box on the settings page
    chips := []
    items := Map()
    page := "main"       ; main | sym | settings
    posX := 0
    posY := 0
    havePos := false
    shown := false
    hoverItem := 0
    downItem := 0
    repeatItem := 0
    width := 700
    height := 0
    releaseFn := 0
    repeatFn := 0
    leaveFn := 0
    dragFn := 0
    dragFrom := 0

    __New(app) {
        this.app := app
        this.releaseFn := ObjBindMethod(this, "CheckRelease")
        this.repeatFn := ObjBindMethod(this, "RepeatTick")
        this.leaveFn := ObjBindMethod(this, "LeaveCheck")
        OnMessage(0x201, ObjBindMethod(this, "OnButton", false))   ; WM_LBUTTONDOWN
        OnMessage(0x203, ObjBindMethod(this, "OnButton", false))   ; WM_LBUTTONDBLCLK (fast second tap)
        OnMessage(0x204, ObjBindMethod(this, "OnButton", true))    ; WM_RBUTTONDOWN
        OnMessage(0x206, ObjBindMethod(this, "OnButton", true))    ; WM_RBUTTONDBLCLK
        OnMessage(0x200, ObjBindMethod(this, "OnMove"))            ; WM_MOUSEMOVE
        OnMessage(0x21, ObjBindMethod(this, "OnActivate"))         ; WM_MOUSEACTIVATE
        OnMessage(0x232, ObjBindMethod(this, "OnMoved"))           ; WM_EXITSIZEMOVE
    }

    Sc(v) => Round(v * this.s)

    ; ---- construction -------------------------------------------------------

    Destroy() {
        g := this.g
        ; Windows pumps messages while a window is destroyed, so the hover / release / repeat timers can
        ; fire half-way through. Make them harmless first: no current item, no window, no timers.
        SetTimer(this.leaveFn, 0)
        SetTimer(this.releaseFn, 0)
        SetTimer(this.repeatFn, 0)
        this.hoverItem := 0
        this.downItem := 0
        this.repeatItem := 0
        this.g := 0
        this.hit := Map()
        this.mainKeys := []
        this.symKeys := []
        this.setKeys := []
        this.setMarks := []
        this.stripKeys := []
        this.botKeys := []
        this.sLayout := 0
        this.chips := []
        this.items := Map()
        if g {
            if this.shown {
                try {
                    g.GetPos(&x, &y)
                    this.posX := x
                    this.posY := y
                    this.havePos := true
                }
            }
            try g.Destroy()
        }
    }

    Add(x, y, w, h, text, kind, data, fs, bg, hov, fg, bold := true, face := "Segoe UI", align := "Center") {
        opt := "x" this.Sc(x) " y" this.Sc(y) " w" this.Sc(w) " h" this.Sc(h)
            . " +0x100 +0x200 " align " Background" bg
        c := this.g.AddText(opt, text)
        font := "s" Max(6, Round(fs * this.s)) (bold ? " Bold" : " Norm")
        c.SetFont("c" fg " " font, face)
        item := {ctrl: c, kind: kind, data: data, bg: bg, hov: hov, fg: fg, on: false
            , font: font, face: face, curBg: bg, curFg: fg, text: text}
        this.hit[c.Hwnd] := item
        return item
    }

    Build() {
        keep := this.page           ; a rebuild (size, theme, layout) stays on the page you are on
        this.Destroy()
        app := this.app
        cfg := app.cfg
        lay := app.layout
        this.th := Theme.Get(cfg.Get("theme"))
        th := this.th
        this.s := cfg.Num("scale", 0.7, 2.0, 1.0)

        pad := 8
        gap := 6
        headH := 26
        stripH := 42
        gridRows := 4
        baseKeyH := 46
        botH := 42
        totalW := this.width

        g := Gui("+AlwaysOnTop -Caption +ToolWindow +Border +E0x08000000", "Abstract Keyboard")
        g.MarginX := 0
        g.MarginY := 0
        g.BackColor := th["bg"]
        if !cfg.Bool("always_on_top")
            g.Opt("-AlwaysOnTop")
        this.g := g

        ; --- header ---
        iconFace := Sym.Face
        this.items["title"] := this.Add(pad, pad, totalW - 2 * pad - 3 * 32 - 100 - 56, headH, "  ABSTRACT  ·  " lay.name
            , "drag", "", 9, th["bg"], "", th["dim"], true, "Segoe UI", "Left")
        this.items["ai"] := this.Add(totalW - pad - 3 * 32 - 100 - 56, pad, 54, headH, "", "ai", "", 8
            , th["bg"], th["special"], th["dim"])
        this.items["capture"] := this.Add(totalW - pad - 3 * 32 - 100, pad, 98, headH, "", "none", "", 8
            , th["bg"], "", th["accent"])
        this.items["menu"] := this.Add(totalW - pad - 3 * 32 + 6, pad, 26, headH, Sym.T("⚙", "≡"), "menu", "", 12, th["bg"], th["special"], th["dim"], false, iconFace)
        this.items["hide"] := this.Add(totalW - pad - 2 * 32 + 6, pad, 26, headH, "–", "hide", "", 13, th["bg"], th["special"], th["dim"], true)
        this.items["quit"] := this.Add(totalW - pad - 32 + 6, pad, 26, headH, Sym.T("✕", "X"), "quit", "", 11, th["bg"], "C94F5F", th["dim"], false, iconFace)

        ; --- suggestion strip ---
        y1 := pad + headH + gap
        composeW := 170
        this.items["compose"] := this.Add(pad, y1, composeW, stripH, "", "compose", "", 15, th["strip"], "", th["stripText"], true, "Segoe UI", "Left")
        this.stripKeys.Push(this.items["compose"])
        btnW := 44
        this.items["cycle"] := this.Add(totalW - pad - btnW, y1, btnW, stripH, Sym.T("↻", ">>"), "cycle", "", 15, th["special"], th["specialHover"], th["text"], false, iconFace)
        this.items["undo"] := this.Add(totalW - pad - 2 * btnW - gap, y1, btnW, stripH, Sym.T("↶", "<<"), "undo", "", 15, th["special"], th["specialHover"], th["text"], false, iconFace)
        this.stripKeys.Push(this.items["cycle"], this.items["undo"])
        chipX := pad + composeW + gap
        chipRegion := (totalW - pad - 2 * btnW - gap) - gap - chipX
        nChips := 5
        chipW := Floor((chipRegion - (nChips - 1) * gap) / nChips)
        loop nChips {
            x := chipX + (A_Index - 1) * (chipW + gap)
            it := this.Add(x, y1, chipW, stripH, "", "chip", A_Index, 12, th["strip"], th["chipHover"], th["text"], false)
            this.chips.Push(it)
            this.stripKeys.Push(it)
        }

        ; --- letter keys ---
        y2 := y1 + stripH + gap
        gridH := gridRows * baseKeyH + (gridRows - 1) * gap
        cols := lay.cols
        rows := lay.Rows
        keyW := (totalW - 2 * pad - (cols - 1) * gap) / cols
        keyH := (gridH - (rows - 1) * gap) / rows
        loop lay.Count {
            i := A_Index
            r := (i - 1) // cols
            c := Mod(i - 1, cols)
            inRow := (r = rows - 1) ? lay.Count - r * cols : cols
            x := pad + (cols - inRow) * (keyW + gap) / 2 + c * (keyW + gap)
            y := y2 + r * (keyH + gap)
            n := lay.Letters(i).Length
            fs := (n <= 2) ? 19 : (n = 3) ? 17 : (n = 4) ? 15 : (n <= 6) ? 13 : 11
            it := this.Add(x, y, keyW, keyH, lay.Label(i), "key", i, fs, th["key"], th["keyHover"], th["text"])
            this.mainKeys.Push(it)
        }

        ; --- symbols page (same area) ---
        symW := (totalW - 2 * pad - 9 * gap) / 10
        for r, row in KeyboardGui.SymRows {
            for c, label in row {
                isNav := KeyboardGui.NavKeys.Has(label)
                x := pad + (c - 1) * (symW + gap)
                y := y2 + (r - 1) * (baseKeyH + gap)
                it := this.Add(x, y, symW, baseKeyH, KeyboardGui.ArrowText(label), isNav ? "nav" : "sym", label, isNav ? 11 : 15
                    , isNav ? th["special"] : th["key"], isNav ? th["specialHover"] : th["keyHover"], th["text"], !isNav, isNav ? iconFace : "Segoe UI")
                it.ctrl.Visible := false
                this.symKeys.Push(it)
            }
        }

        ; --- bottom row ---
        y3 := y2 + gridH + gap
        widths := [66, 66, 44, 44, 0, 44, 44, 68, 76]
        fixed := 0
        for w in widths
            fixed += w
        spaceW := totalW - 2 * pad - fixed - 8 * gap
        x := pad
        defs := [
            ["shift", Sym.T("⇧", "Aa"), 17, true], ["page", "123", 12, true], ["punct", ",", 18, true], ["apos", "'", 18, true],
            ["space", "space", 11, false], ["punct", ".", 18, true], ["punct", "?", 16, true],
            ["bksp", Sym.T("⌫", "Del"), 17, true], ["enter", Sym.T("↵", "Ent"), 17, true]
        ]
        for i, d in defs {
            w := (widths[i] = 0) ? spaceW : widths[i]
            special := (d[1] != "space")
            data := (d[1] = "punct") ? d[2] : ""
            it := this.Add(x, y3, w, botH, d[2], d[1], data, d[3], special ? th["special"] : th["key"]
                , special ? th["specialHover"] : th["keyHover"], th["text"], d[1] != "space"
                , (d[1] = "shift" || d[1] = "bksp" || d[1] = "enter") ? iconFace : "Segoe UI")
            this.items[d[1] = "punct" ? "punct" d[2] : d[1]] := it
            this.botKeys.Push(it)
            x += w + gap
        }

        this.height := y3 + botH + pad
        this.BuildSettings(y1, pad, gap, totalW)
        app.out.guiHwnd := g.Hwnd
        this.SetPage(keep)
    }

    ; ---- settings page ---------------------------------------------------------
    ; Lives in the area under the header (the strip, grid and bottom row are hidden while it
    ; is open). Rows are 30 high; the labels on the left name each group.
    ;
    ;   LAYOUT   [◀] [ 12-key-optimized  ·  12 keys ] [▶]
    ;   LOOK     [S][M][L][XL]      THEME  [Dark][Light]
    ;   TYPING   [toggle][toggle][toggle] / [toggle][toggle][toggle] / [toggle][button][button]
    ;   AI       [Local model][Jev][Jev every tap] / [Choose model…][Jev key…][AI status…]
    ;            [Statistics…][How to use…][Done]

    SAdd(x, y, w, text, kind, data, fs, bg, hov, fg, bold := false, align := "Center", face := "Segoe UI", h := 30) {
        it := this.Add(x, y, w, h, text, kind, data, fs, bg, hov, fg, bold, face, align)
        it.ctrl.Visible := false
        this.setKeys.Push(it)
        return it
    }

    SLabel(x, y, w, text) {
        th := this.th
        return this.SAdd(x, y, w, text, "none", "", 8, th["bg"], "", th["dim"], true, "Left")
    }

    ; Button: runs cb when clicked.
    SBtn(x, y, w, text, cb, danger := false) {
        th := this.th
        return this.SAdd(x, y, w, text, "cb", cb, 10, th["special"], th["specialHover"], danger ? th["danger"] : th["text"])
    }

    ; Segmented choice: lit while getter() is true.
    SSeg(x, y, w, text, cb, getter) {
        th := this.th
        it := this.SAdd(x, y, w, text, "cb", cb, 10, th["key"], th["keyHover"], th["text"])
        this.setMarks.Push({item: it, fn: getter, label: ""})
        return it
    }

    ; On/off switch: lit and filled dot while getter() is true. label may be text or a function returning text.
    STog(x, y, w, label, getter, cb) {
        th := this.th
        it := this.SAdd(x, y, w, "", "cb", cb, 10, th["key"], th["keyHover"], th["text"], false, "Left", Sym.Face)
        this.setMarks.Push({item: it, fn: getter, label: label})
        return it
    }

    BuildSettings(top, pad, gap, totalW) {
        app := this.app
        cfg := app.cfg
        th := this.th
        iconFace := Sym.Face
        labW := 72
        x0 := pad + labW
        regionW := totalW - pad - x0
        row := 36

        ; layout stepper
        y := top
        this.SLabel(pad, y, labW, "LAYOUT")
        stepW := 40
        this.SAdd(x0, y, stepW, Sym.T("◀", "<"), "cb", ObjBindMethod(app, "StepLayout", -1), 11, th["special"], th["specialHover"], th["text"], false, "Center", iconFace)
        this.sLayout := this.SAdd(x0 + stepW + gap, y, regionW - 2 * stepW - 2 * gap, "", "cb", ObjBindMethod(app, "StepLayout", 1)
            , 10, th["key"], th["keyHover"], th["text"], true)
        this.SAdd(x0 + regionW - stepW, y, stepW, Sym.T("▶", ">"), "cb", ObjBindMethod(app, "StepLayout", 1), 11, th["special"], th["specialHover"], th["text"], false, "Center", iconFace)

        ; size and theme
        y += row
        this.SLabel(pad, y, labW, "SIZE")
        sw := 78
        x := x0
        for opt in [["Small", 0.85], ["Medium", 1.0], ["Large", 1.25], ["X-large", 1.5]] {
            this.SSeg(x, y, sw, opt[1], ObjBindMethod(app, "SetScale", opt[2]), ObjBindMethod(this, "IsScale", opt[2]))
            x += sw + gap
        }
        x += 10
        this.SLabel(x, y, 58, "THEME")
        x += 58
        tw := Floor((x0 + regionW - x - gap) / 2)
        for opt in [["Dark", "dark"], ["Light", "light"]] {
            this.SSeg(x, y, tw, opt[1], ObjBindMethod(app, "SetTheme", opt[2]), ObjBindMethod(this, "IsTheme", opt[2]))
            x += tw + gap
        }

        ; typing options: 3 columns
        y += row + 6
        colW := Floor((regionW - 2 * gap) / 3)
        this.SLabel(pad, y, labW, "TYPING")
        defs := [
            ["Always on top", ObjBindMethod(cfg, "Bool", "always_on_top"), ObjBindMethod(app, "ToggleOpt", "always_on_top")],
            ["Capitalise sentences", ObjBindMethod(cfg, "Bool", "autocap"), ObjBindMethod(app, "ToggleOpt", "autocap")],
            ["Space after . , ? !", ObjBindMethod(cfg, "Bool", "autospace"), ObjBindMethod(app, "ToggleOpt", "autospace")],
            ["Learn words I use", ObjBindMethod(cfg, "Bool", "learning"), ObjBindMethod(app, "ToggleOpt", "learning")],
            ["Show word while typing", ObjBindMethod(cfg, "Bool", "live_preview"), ObjBindMethod(app, "ToggleOpt", "live_preview")],
            ["Physical keyboard", ObjBindMethod(app, "IsCapture"), ObjBindMethod(app, "TogglePhysical")]
        ]
        if !IsWine()
            defs.Push(["Start with Windows", ObjBindMethod(app, "IsStartup"), ObjBindMethod(app, "ToggleStartup")])
        for i, d in defs {
            r := (i - 1) // 3
            c := Mod(i - 1, 3)
            this.STog(x0 + c * (colW + gap), y + r * row, colW, d[1], d[2], d[3])
        }
        ; the last two slots of the third row
        xr := x0 + 1 * (colW + gap)
        if IsWine() {
            ; elevation means nothing under Wine
        } else if A_IsAdmin
            this.SAdd(xr, y + 2 * row, colW, "   Running as administrator", "none", "", 9, th["bg"], "", th["dim"], false, "Left")
        else
            this.SBtn(xr, y + 2 * row, colW, "Restart as administrator", ObjBindMethod(app, "RestartAsAdmin"))
        this.SBtn(x0 + 2 * (colW + gap), y + 2 * row, colW, "Forget learned words…", ObjBindMethod(app, "ForgetLearned"))

        ; AI
        y += 3 * row + 6
        this.SLabel(pad, y, labW, "AI")
        this.STog(x0, y, colW, ObjBindMethod(this, "LlmLabel"), ObjBindMethod(cfg, "Bool", "llm_enabled"), ObjBindMethod(app, "ToggleAi"))
        this.STog(x0 + colW + gap, y, colW, ObjBindMethod(this, "JevLabel"), ObjBindMethod(cfg, "Bool", "jev_enabled"), ObjBindMethod(app, "ToggleJev"))
        this.STog(x0 + 2 * (colW + gap), y, colW, "Jev on every tap", ObjBindMethod(this, "JevEvery"), ObjBindMethod(app, "ToggleJevMode"))
        y += row
        this.SBtn(x0, y, colW, "Choose .gguf model…", ObjBindMethod(app, "ChooseModel"))
        this.SBtn(x0 + colW + gap, y, colW, "TypeSafe key…", ObjBindMethod(app, "AskJevKey"))
        this.SBtn(x0 + 2 * (colW + gap), y, colW, "AI status / help…", ObjBindMethod(app, "ShowAiStatus"))

        ; footer
        y += row + 4
        this.SBtn(x0, y, colW, "Statistics…", ObjBindMethod(app, "ShowStats"))
        this.SBtn(x0 + colW + gap, y, colW, "How to use…", ObjBindMethod(app, "ShowHelp"))
        this.SAdd(x0 + 2 * (colW + gap), y, colW, "Done", "cb", ObjBindMethod(this, "CloseSettings"), 10, th["chipTop"], th["accent"], "FFFFFF", true)
    }

    IsScale(v, *) => (Abs(this.app.cfg.Num("scale", 0.7, 2.0, 1.0) - v) < 0.01)
    IsTheme(name, *) => (this.app.cfg.Get("theme") = name)
    JevEvery(*) => (this.app.cfg.Bool("jev_enabled") && this.app.cfg.Get("jev_mode") = "always")

    LlmLabel(*) {
        s := this.app.llm ? this.app.llm.state : "off"
        return "Local model" (s = "starting" ? "  (loading…)" : s = "ready" ? "  (running)" : s = "error" ? "  (problem)" : "")
    }

    JevLabel(*) {
        s := this.app.jev ? this.app.jev.state : "off"
        return "Jev (cloud)" (s = "ready" ? "  (ready)" : s = "cooling" ? "  (paused)" : s = "error" ? "  (problem)" : "")
    }

    CloseSettings(*) {
        this.SetPage("main")
    }

    ToggleSettings() {
        this.SetPage(this.page = "settings" ? "main" : "settings")
    }

    ; Re-reads every setting and repaints the settings page (cheap: only changed text is redrawn).
    RefreshSettings() {
        for m in this.setMarks {
            on := m.fn.Call() ? true : false
            m.item.on := on
            if (IsObject(m.label) || m.label != "") {
                lab := IsObject(m.label) ? m.label.Call() : m.label
                this.SetText(m.item, (on ? Sym.T("●", "[x]") : Sym.T("○", "[  ]")) "  " lab)
            }
            this.Paint(m.item)
        }
        if this.sLayout {
            lay := this.app.layout
            this.SetText(this.sLayout, RegExReplace(lay.fileName, "\.ini$", "") "   ·   " lay.Count " keys")
        }
    }

    ; ---- showing / positioning ------------------------------------------------

    DefaultPos(&x, &y) {
        MonitorGetWorkArea(MonitorGetPrimary(), &l, &t, &r, &b)
        w := this.Sc(this.width) * A_ScreenDPI / 96
        h := this.Sc(this.height) * A_ScreenDPI / 96
        x := Round(l + (r - l - w) / 2)
        y := Round(b - h - 16)
    }

    OnScreen(x, y, w, h) {
        loop MonitorGetCount() {
            MonitorGet(A_Index, &l, &t, &r, &b)
            if (x + w > l + 40 && x < r - 40 && y + h > t + 20 && y < b - 20)
                return true
        }
        return false
    }

    ; Always fits the window to the layout; keeps the previous position if there is one.
    Show(keepPos := false) {
        if !this.g
            return
        cfg := this.app.cfg
        pos := ""
        if (keepPos && this.havePos) {
            ; the window was rebuilt (size / theme / layout): keep it where it was, but a bigger window
            ; must not grow off the bottom or right of the screen
            w := Round(this.Sc(this.width) * A_ScreenDPI / 96)
            h := Round(this.Sc(this.height) * A_ScreenDPI / 96)
            cx := this.posX
            cy := this.posY
            Popup.WorkAreaAt(cx + w // 2, cy + h // 2, &l, &t, &r, &b)
            cx := Max(l, Min(cx, r - w))
            cy := Max(t, Min(cy, b - h))
            pos := "x" Round(cx) " y" Round(cy)
        }
        if (pos = "") {
            sx := cfg.Get("window_x")
            sy := cfg.Get("window_y")
            w := this.Sc(this.width) * A_ScreenDPI / 96
            h := this.Sc(this.height) * A_ScreenDPI / 96
            if (IsInteger(sx) && IsInteger(sy) && this.OnScreen(Integer(sx), Integer(sy), w, h)) {
                pos := "x" sx " y" sy
            } else {
                this.DefaultPos(&dx, &dy)
                pos := "x" dx " y" dy
            }
        }
        this.g.Show(pos " w" this.Sc(this.width) " h" this.Sc(this.height) " NoActivate")
        this.shown := true
        this.app.out.guiHwnd := this.g.Hwnd
    }

    Hide() {
        if this.g
            this.g.Hide()
        this.shown := false
    }

    Toggle() {
        if this.shown
            this.Hide()
        else
            this.Show()
    }

    SavePos() {
        if (!this.g || !this.shown)
            return
        try {
            this.g.GetPos(&x, &y)
            this.app.cfg.Set("window_x", x)
            this.app.cfg.Set("window_y", y)
        }
    }

    OnMoved(wParam, lParam, msg, hwnd) {
        if (this.g && hwnd = this.g.Hwnd)
            this.SavePos()
    }

    OnActivate(wParam, lParam, msg, hwnd) {
        if (this.g && (hwnd = this.g.Hwnd || this.hit.Has(hwnd)))
            return 3    ; MA_NOACTIVATE
    }

    ; ---- painting ----------------------------------------------------------------

    Paint(item) {
        if (!item || !this.g)
            return
        th := this.th
        bg := item.bg
        fg := item.fg
        if item.on {
            bg := th["accent"]
            fg := "FFFFFF"
        } else if (item = this.downItem && item.hov != "") {
            bg := th["keyDown"]
            fg := "FFFFFF"
        } else if (item = this.hoverItem && item.hov != "") {
            bg := item.hov
        }
        changed := false
        if (item.curBg != bg) {
            item.ctrl.Opt("+Background" bg)
            item.curBg := bg
            changed := true
        }
        if (item.curFg != fg) {
            item.ctrl.SetFont("c" fg " " item.font, item.face)
            item.curFg := fg
            changed := true
        }
        if changed
            item.ctrl.Redraw()
    }

    SetText(item, text) {
        if (item.text != text) {
            item.ctrl.Text := text
            item.text := text
        }
    }

    ; Shrinks the composing-word font for long text so it stays inside its box.
    FitFont(item, len) {
        size := Max(6, Round((len <= 11 ? 15 : len <= 15 ? 12 : 9) * this.s))
        font := "s" size " Bold"
        if (item.font != font) {
            item.font := font
            item.ctrl.SetFont("c" item.curFg " " font, item.face)
        }
    }

    ; Re-reads the composer and updates everything that depends on it.
    Refresh() {
        if !this.g
            return
        th := this.th
        comp := this.app.comp
        it := this.items

        inSet := (this.page = "settings")
        this.SetText(it["title"], "  ABSTRACT  ·  " (inSet ? "SETTINGS" : this.app.layout.name))
        this.Paint(it["title"])
        mn := it["menu"]
        mn.on := inSet
        this.Paint(mn)

        prev := comp.Preview()
        c := it["compose"]
        if (prev != "") {
            this.FitFont(c, StrLen(prev))
            this.SetText(c, "  " prev)
            ; amber = not in the dictionary: right-click the keys to spell it exactly
            c.fg := (comp.cands.Length && comp.cands[1].kind = "oov") ? th["warn"] : th["stripText"]
        } else {
            this.FitFont(c, 16)
            this.SetText(c, "  tap keys to type")
            c.fg := th["dim"]
        }
        this.Paint(c)

        for i, chip in this.chips {
            if (i <= comp.cands.Length) {
                cand := comp.cands[i]
                this.SetText(chip, comp.Cased(cand.disp))
                top := (i = 1 && comp.nExact > 0)
                chip.bg := top ? th["chipTop"] : th["chip"]
                chip.hov := top ? th["accent"] : th["chipHover"]
                chip.fg := top ? "FFFFFF" : (i > comp.nExact ? th["dim"] : th["text"])
            } else {
                this.SetText(chip, "")
                chip.bg := th["strip"]
                chip.hov := ""
                chip.fg := th["text"]
            }
            this.Paint(chip)
        }

        sh := it["shift"]
        sh.on := comp.ShiftOn()
        this.SetText(sh, comp.shiftMode = 2 ? Sym.T("⇪", "CAPS") : Sym.T("⇧", "Aa"))
        this.Paint(sh)

        pg := it["page"]
        this.SetText(pg, this.page = "sym" ? "ABC" : "123")
        pg.on := (this.page = "sym")
        this.Paint(pg)

        u := it["undo"]
        u.fg := comp.lastCommit ? th["text"] : th["dim"]
        this.Paint(u)
        cy := it["cycle"]
        cy.fg := comp.presses.Length ? th["text"] : th["dim"]
        this.Paint(cy)

        ai := it["ai"]
        llm := this.app.llm
        jev := this.app.jev
        ls := llm ? llm.state : "off"
        js := jev ? jev.state : "off"
        if (ls = "error" || js = "error") {
            this.SetText(ai, "AI !")
            ai.fg := "E5586A"
        } else if (ls = "starting") {
            this.SetText(ai, "AI …")
            ai.fg := th["warn"]
        } else if (ls = "ready" || js = "ready" || js = "cooling") {
            this.SetText(ai, (ls = "ready" ? (js != "off" ? "AI+J" : "AI") : "J") Sym.T(" •", ""))
            ai.fg := (js = "cooling") ? th["warn"] : th["accent"]
        } else {
            this.SetText(ai, "")
        }
        this.Paint(ai)

        cap := it["capture"]
        this.SetText(cap, this.app.capture ? "PHYSICAL KEYS" : "")
        this.Paint(cap)

        if inSet
            this.RefreshSettings()
    }

    SetPage(page) {
        if (page != "main" && page != "sym" && page != "settings")
            page := "main"
        this.page := page
        main := (page = "main")
        sym := (page = "sym")
        sett := (page = "settings")
        for k in this.mainKeys
            k.ctrl.Visible := main
        for k in this.symKeys
            k.ctrl.Visible := sym
        for k in this.stripKeys
            k.ctrl.Visible := !sett
        for k in this.botKeys
            k.ctrl.Visible := !sett
        for k in this.setKeys
            k.ctrl.Visible := sett
        this.hoverItem := 0
        this.Refresh()
    }

    ; ---- mouse ---------------------------------------------------------------------

    OnMove(wParam, lParam, msg, hwnd) {
        if !this.g
            return
        item := this.hit.Get(hwnd, 0)
        if (item = this.hoverItem)
            return
        old := this.hoverItem
        this.hoverItem := item
        this.Paint(old)
        this.Paint(item)
        SetTimer(this.leaveFn, 80)
    }

    LeaveCheck() {
        MouseGetPos(, , , &ctl, 2)
        item := this.hit.Get(ctl ? ctl + 0 : 0, 0)
        if (item != this.hoverItem) {
            old := this.hoverItem
            this.hoverItem := item
            this.Paint(old)
            this.Paint(item)
        }
        if !item
            SetTimer(this.leaveFn, 0)
    }

    OnButton(right, wParam, lParam, msg, hwnd) {
        Critical
        if !this.g
            return
        item := this.hit.Get(hwnd, 0)
        if !item
            return
        this.Activate(item, right)
        return 0
    }

    Activate(item, right) {
        this.downItem := item
        this.Paint(item)
        SetTimer(this.releaseFn, 30)
        this.Perform(item, right)
        if (!right && (item.kind = "bksp" || item.kind = "nav")) {
            this.repeatItem := item
            SetTimer(this.repeatFn, -420)
        }
    }

    CheckRelease() {
        if (GetKeyState("LButton") || GetKeyState("RButton"))
            return
        SetTimer(this.releaseFn, 0)
        SetTimer(this.repeatFn, 0)
        old := this.downItem
        this.downItem := 0
        this.repeatItem := 0
        this.Paint(old)
    }

    RepeatTick() {
        Critical
        item := this.repeatItem
        if (!item || !GetKeyState("LButton"))
            return
        this.Perform(item, false)
        SetTimer(this.repeatFn, -55)
    }

    Perform(item, right) {
        comp := this.app.comp
        switch item.kind {
            case "key":
                if right
                    comp.Pin(item.data)
                else
                    comp.Key(item.data)
            case "chip":
                comp.Pick(item.data)
            case "sym":
                comp.Tap(item.data)
            case "nav":
                comp.Nav(KeyboardGui.NavKeys[item.data])
            case "punct":
                comp.Punct(item.data)
            case "apos":
                comp.Apostrophe()
            case "space":
                comp.Space()
            case "enter":
                comp.Enter()
            case "bksp":
                comp.Backspace()
            case "shift":
                comp.TapShift()
            case "page":
                this.TogglePage()
            case "undo":
                comp.Undo()
            case "cycle":
                comp.Cycle(right ? -1 : 1)
            case "menu":
                this.ToggleSettings()
            case "cb":
                ; run after this mouse message has finished: a callback may rebuild (destroy) this window
                SetTimer(ObjBindMethod(this, "RunCb", item.data), -1)
            case "ai":
                SetTimer(ObjBindMethod(this.app, "ShowAiStatus"), -1)
            case "hide":
                this.Hide()
            case "quit":
                SetTimer((*) => ExitApp(), -1)
            case "drag":
                if IsWine()
                    this.StartDrag()
                else
                    PostMessage(0xA1, 2, 0, , "ahk_id " this.g.Hwnd)
        }
    }

    ; Wine ignores the usual "pretend the title bar was pressed" message for a window that
    ; never activates, so follow the mouse ourselves while the button is held.
    StartDrag() {
        MouseGetPos(&mx, &my)
        this.g.GetPos(&x, &y)
        this.dragFrom := {dx: mx - x, dy: my - y}
        if !this.dragFn
            this.dragFn := ObjBindMethod(this, "DragTick")
        SetTimer(this.dragFn, 15)
    }

    DragTick() {
        if (!this.g || !GetKeyState("LButton")) {
            SetTimer(this.dragFn, 0)
            this.SavePos()
            return
        }
        MouseGetPos(&mx, &my)
        this.g.Move(mx - this.dragFrom.dx, my - this.dragFrom.dy)
    }

    RunCb(cb) {
        cb.Call()
        if this.g
            this.Refresh()
    }

    TogglePage() {
        this.SetPage(this.page = "sym" ? "main" : "sym")
    }
}
