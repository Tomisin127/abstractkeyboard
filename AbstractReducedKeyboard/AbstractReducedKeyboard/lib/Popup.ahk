; ---------------------------------------------------------------------------
; Popup - themed windows that always appear IN FRONT of the keyboard
;
;   Popup   base class: title bar, drag, close, hover painting, placement above the keyboard
;   Dialog  message / confirm / input boxes (replace MsgBox and InputBox, which are modal,
;           unthemed, and could open behind the always-on-top keyboard and look like a freeze)
;   Toast   short themed notice (replaces ToolTip / TrayTip)
;
; None of these block: a dialog hands its answer to a callback, so the keyboard, the Jev
; client and every timer keep running while one is open.
; ---------------------------------------------------------------------------

; Put a window above every other top-most window (the keyboard included) and, optionally,
; give it the focus even though this process does not own the foreground window.
BringToFront(hwnd, activate := true) {
    try {
        ; HWND_TOPMOST; SWP_NOSIZE | SWP_NOMOVE | SWP_NOACTIVATE | SWP_SHOWWINDOW
        DllCall("SetWindowPos", "ptr", hwnd, "ptr", -1, "int", 0, "int", 0, "int", 0, "int", 0, "uint", 0x53)
    }
    if !activate
        return
    try {
        fg := DllCall("GetForegroundWindow", "ptr")
        me := DllCall("GetCurrentThreadId", "uint")
        fgThread := fg ? DllCall("GetWindowThreadProcessId", "ptr", fg, "ptr", 0, "uint") : 0
        attached := false
        if (fgThread && fgThread != me)
            attached := DllCall("AttachThreadInput", "uint", me, "uint", fgThread, "int", true)
        DllCall("SetForegroundWindow", "ptr", hwnd)
        DllCall("BringWindowToTop", "ptr", hwnd)
        if attached
            DllCall("AttachThreadInput", "uint", me, "uint", fgThread, "int", false)
    }
}

class Popup {
    app := 0
    g := 0
    th := 0
    w := 400
    height := 300
    pad := 14
    gap := 6
    titleH := 34
    noActivate := false
    destroyed := false
    items := Map()        ; control hwnd -> item
    collect := 0          ; when an array, Add() also files new items there (used for tabs)
    hover := 0
    titleItem := 0
    moveFn := 0
    downFn := 0
    actFn := 0
    leaveFn := 0

    ; noActivate: the window never takes the focus (a click-only panel, like the keyboard itself)
    __New(app, title, w, noActivate := false) {
        this.app := app
        this.w := w
        this.noActivate := noActivate
        if !noActivate
            app.out.TargetId()      ; remember where typing goes before we take the focus
        this.th := Theme.Get(app.cfg.Get("theme"))
        th := this.th
        this.moveFn := ObjBindMethod(this, "OnMove")
        this.downFn := ObjBindMethod(this, "OnDown")
        this.actFn := ObjBindMethod(this, "OnActivate")
        this.leaveFn := ObjBindMethod(this, "LeaveCheck")

        opts := "+AlwaysOnTop -Caption +ToolWindow +Border" (noActivate ? " +E0x08000000" : "")
        g := Gui(opts, "Abstract Keyboard - " title)
        g.MarginX := 0
        g.MarginY := 0
        g.BackColor := th["bg"]
        g.OnEvent("Escape", ObjBindMethod(this, "Close"))
        g.OnEvent("Close", ObjBindMethod(this, "Close"))
        this.g := g
        app.popups.Push(this)
        OnMessage(0x200, this.moveFn)       ; WM_MOUSEMOVE
        OnMessage(0x201, this.downFn)       ; WM_LBUTTONDOWN (title bar drag)
        OnMessage(0x21, this.actFn)         ; WM_MOUSEACTIVATE

        this.titleItem := this.Add(0, 0, w - 44, this.titleH, "   " StrUpper(title), th["dim"], th["bg"], ""
            , 9, true, "Left")
        this.Add(w - 40, 4, 32, this.titleH - 8, Sym.T("✕", "X"), th["dim"], th["bg"], th["special"]
            , 11, false, "Center", Sym.Face, ObjBindMethod(this, "Close"))
    }

    ; One clickable, paintable rectangle. hov = "" means no hover effect.
    Add(x, y, w, h, text, fg, bg, hov, fs := 10, bold := false, align := "Center", face := "Segoe UI", cb := 0) {
        x := Round(x), y := Round(y), w := Round(w), h := Round(h)
        opt := "x" x " y" y " w" w " h" h " +0x100 +0x200 " align " Background" bg
        c := this.g.AddText(opt, text)
        font := "s" fs (bold ? " Bold" : " Norm")
        c.SetFont("c" fg " " font, face)
        item := {ctrl: c, bg: bg, hov: hov, fg: fg, curBg: bg, curFg: fg, font: font, face: face, text: text, cb: cb}
        this.items[c.Hwnd] := item
        if cb {
            c.OnEvent("Click", ObjBindMethod(this, "Fire", item))
            c.OnEvent("DoubleClick", ObjBindMethod(this, "Fire", item))
        }
        if IsObject(this.collect)
            this.collect.Push(item)
        return item
    }

    Fire(item, *) {
        if (this.destroyed)
            return
        cb := item.cb
        if cb
            cb.Call()
    }

    Paint(item, hot := false) {
        if (this.destroyed || !item)
            return
        bg := (hot && item.hov != "") ? item.hov : item.bg
        fg := item.fg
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

    ; ---- mouse ---------------------------------------------------------------

    OnMove(wParam, lParam, msg, hwnd) {
        if (this.destroyed)
            return
        item := this.items.Get(hwnd, 0)
        if (item = this.hover)
            return
        old := this.hover
        this.hover := item
        if old
            this.Paint(old, false)
        if item {
            this.Paint(item, true)
            SetTimer(this.leaveFn, 80)
        }
    }

    LeaveCheck() {
        if (this.destroyed) {
            SetTimer(this.leaveFn, 0)
            return
        }
        MouseGetPos(, , , &ctl, 2)
        item := this.items.Get(ctl ? ctl + 0 : 0, 0)
        if (item != this.hover) {
            old := this.hover
            this.hover := item
            if old
                this.Paint(old, false)
            if item
                this.Paint(item, true)
        }
        if !item
            SetTimer(this.leaveFn, 0)
    }

    OnDown(wParam, lParam, msg, hwnd) {
        if (this.destroyed || !this.titleItem)
            return
        if (hwnd = this.titleItem.ctrl.Hwnd) {
            PostMessage(0xA1, 2, 0, , "ahk_id " this.g.Hwnd)     ; WM_NCLBUTTONDOWN, HTCAPTION: drag
            return 0
        }
    }

    OnActivate(wParam, lParam, msg, hwnd) {
        if (this.destroyed || !this.noActivate)
            return
        if (hwnd = this.g.Hwnd || this.items.Has(hwnd))
            return 3        ; MA_NOACTIVATE
    }

    ; ---- placement -----------------------------------------------------------

    static WorkAreaAt(x, y, &l, &t, &r, &b) {
        loop MonitorGetCount() {
            MonitorGet(A_Index, &ml, &mt, &mr, &mb)
            if (x >= ml && x < mr && y >= mt && y < mb) {
                MonitorGetWorkArea(A_Index, &l, &t, &r, &b)
                return
            }
        }
        MonitorGetWorkArea(MonitorGetPrimary(), &l, &t, &r, &b)
    }

    ; Screen position (pixels) for a window of pw x ph pixels: centred just above the keyboard,
    ; below it if there is no room, otherwise clamped to the screen.
    static AnchorPos(app, pw, ph, &x, &y) {
        have := false
        kx := 0, ky := 0, kw := 0, kh := 0
        kb := app.kb
        if (kb && kb.g) {
            try {
                kb.g.GetPos(&kx, &ky, &kw, &kh)
                have := true
            }
        }
        if !have {
            MonitorGetWorkArea(MonitorGetPrimary(), &l, &t, &r, &b)
            x := l + (r - l - pw) // 2
            y := t + (b - t - ph) // 2
            return
        }
        Popup.WorkAreaAt(kx + kw // 2, ky + kh // 2, &l, &t, &r, &b)
        x := kx + (kw - pw) // 2
        y := ky - ph - 10
        if (y < t)
            y := ky + kh + 10
        if (y + ph > b)
            y := Max(t, b - ph - 10)
        x := Max(l, Min(x, r - pw))
    }

    Place() {
        pw := Round(this.w * A_ScreenDPI / 96)
        ph := Round(this.height * A_ScreenDPI / 96)
        Popup.AnchorPos(this.app, pw, ph, &x, &y)
        this.g.Show("x" x " y" y " w" this.w " h" this.height (this.noActivate ? " NoActivate" : ""))
    }

    Show() {
        this.Place()
        BringToFront(this.g.Hwnd, !this.noActivate)
        ; Wine does not hand over keyboard focus from the calls above, so Esc / Enter were dead
        if (!this.noActivate && IsWine()) {
            try WinActivate("ahk_id " this.g.Hwnd)
            try X11Bridge.Focus(WinGetTitle("ahk_id " this.g.Hwnd))
        }
    }

    Close(*) {
        this.Destroy()
    }

    Destroy() {
        if (this.destroyed)
            return
        this.destroyed := true
        SetTimer(this.leaveFn, 0)
        OnMessage(0x200, this.moveFn, 0)
        OnMessage(0x201, this.downFn, 0)
        OnMessage(0x21, this.actFn, 0)
        g := this.g
        this.hover := 0
        try g.Destroy()
        this.app.PopupGone(this)
        if !this.noActivate        ; we had the focus: give it back to the app being typed into
            SetTimer(ObjBindMethod(this.app.out, "Restore"), -30)
    }
}

; ---------------------------------------------------------------------------
; Dialog - message, confirmation and text-input boxes (non-blocking)
; ---------------------------------------------------------------------------
class Dialog extends Popup {
    mode := "msg"
    okCb := 0
    ed := 0
    showBtn := 0
    okBtn := 0
    secretShown := false

    static Message(app, title, text) {
        d := Dialog(app, title, text, "msg")
        d.Show()
        return d
    }

    ; yesCb is called only if the person confirms.
    static Confirm(app, title, text, yesCb, yesText := "Yes") {
        d := Dialog(app, title, text, "confirm", yesCb, "", false, yesText)
        d.Show()
        return d
    }

    ; okCb(value) is called with the text when the person presses OK / Enter.
    static Input(app, title, text, preset, okCb, secret := false) {
        d := Dialog(app, title, text, "input", okCb, preset, secret)
        d.Show()
        return d
    }

    __New(app, title, text, mode, okCb := 0, preset := "", secret := false, okText := "OK") {
        super.__New(app, title, 480, false)
        this.mode := mode
        this.okCb := okCb
        th := this.th
        pad := this.pad
        W := this.w
        g := this.g

        g.SetFont("s10 c" th["text"], "Segoe UI")
        cy := this.titleH + 14
        t := g.AddText("x" pad " y" cy " w" (W - 2 * pad) " +Wrap Background" th["bg"], text)
        t.GetPos(, , , &hPx)                                  ; the control sized itself to the wrapped text
        cy += Ceil(hPx * 96 / A_ScreenDPI) + 14

        if (mode = "input") {
            editW := W - 2 * pad - (secret ? 66 : 0)
            opt := "x" pad " y" cy " w" editW " h28 -E0x200 Background" th["strip"] " c" th["text"] (secret ? " Password" : "")
            this.ed := g.AddEdit(opt, preset)
            if secret
                this.showBtn := this.Add(W - pad - 60, cy, 60, 28, "Show", th["text"], th["special"], th["specialHover"]
                    , 9, false, "Center", "Segoe UI", ObjBindMethod(this, "ToggleSecret"))
            cy += 28 + 14
        }

        ; Enter = OK (an off-screen default button), Esc = close (Popup does that)
        db := g.AddButton("Default x-300 y-300 w10 h10", "OK")
        db.OnEvent("Click", ObjBindMethod(this, "Accept"))
        this.okBtn := db

        bw := 104
        x := W - pad - bw
        this.Add(x, cy, bw, 32, okText, "FFFFFF", th["chipTop"], th["accent"], 10, true, "Center", "Segoe UI"
            , ObjBindMethod(this, "Accept"))
        if (mode != "msg")
            this.Add(x - this.gap - bw, cy, bw, 32, "Cancel", th["text"], th["special"], th["specialHover"], 10, false
                , "Center", "Segoe UI", ObjBindMethod(this, "Close"))
        this.height := cy + 32 + pad
    }

    ToggleSecret(*) {
        this.secretShown := !this.secretShown
        SendMessage(0xCC, this.secretShown ? 0 : 0x25CF, 0, this.ed.Hwnd)     ; EM_SETPASSWORDCHAR
        this.ed.Redraw()
        this.SetText(this.showBtn, this.secretShown ? "Hide" : "Show")
    }

    Accept(*) {
        if (this.destroyed)
            return
        cb := this.okCb
        isInput := (this.mode = "input")
        val := isInput ? this.ed.Value : ""
        this.Close()
        if !cb
            return
        if isInput
            cb.Call(val)
        else
            cb.Call()
    }

    Show() {
        super.Show()
        try (this.ed ? this.ed : this.okBtn).Focus()
    }
}

; ---------------------------------------------------------------------------
; Toast - a short themed notice above the keyboard (never takes the focus)
; ---------------------------------------------------------------------------
class Toast {
    static g := 0
    static hideFn := 0

    static Show(app, text, ms := 1700) {
        Toast.Hide()
        th := Theme.Get(app.cfg.Get("theme"))
        g := Gui("+AlwaysOnTop -Caption +ToolWindow +Border +E0x08000000", "Abstract Keyboard")
        g.MarginX := 18
        g.MarginY := 10
        g.BackColor := th["strip"]
        g.SetFont("s10 c" th["text"], "Segoe UI")
        g.AddText("Center Background" th["strip"], text)
        g.Show("NoActivate")
        Toast.g := g
        try {
            g.GetPos(, , &pw, &ph)
            Popup.AnchorPos(app, pw, ph, &x, &y)
            g.Move(x, y)
        }
        BringToFront(g.Hwnd, false)
        if !Toast.hideFn
            Toast.hideFn := ObjBindMethod(Toast, "Hide")
        SetTimer(Toast.hideFn, -ms)
    }

    static Hide(*) {
        if Toast.hideFn
            SetTimer(Toast.hideFn, 0)
        if Toast.g {
            try Toast.g.Destroy()
            Toast.g := 0
        }
    }
}
