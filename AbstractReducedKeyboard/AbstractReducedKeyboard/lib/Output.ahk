; ---------------------------------------------------------------------------
; Output - delivers text and keys to whatever window has the focus.
; The keyboard window never takes focus (WS_EX_NOACTIVATE), so the target
; stays foreground and we just inject input.
; ---------------------------------------------------------------------------
class Output {
    guiHwnd := 0
    lastExternal := 0
    mode := "input"
    native := 0          ; X window id when the target is a native Linux window (Wine only)

    __New(mode := "input") {
        this.mode := mode
    }

    ; True for any window of this program: the keyboard, a dialog, a tray menu.
    ; (Before, only the keyboard itself counted - so a dialog in the foreground was mistaken for the
    ; app being typed into, and the next key press was typed into the dialog.)
    static IsOurs(hwnd) {
        try {
            return (WinGetPID("ahk_id " hwnd) = DllCall("GetCurrentProcessId"))
        }
        return false
    }

    ; The window input is going to. Remembers the last foreground window that
    ; is not ours (e.g. while one of our dialogs is open).
    TargetId() {
        t := X11Bridge.Target()
        if (t != -1)            ; -1: one of our dialogs has the focus, keep the previous target
            this.native := t
        if this.native
            return -this.native     ; negative: can never collide with a window handle
        fg := WinExist("A")
        if (fg && !Output.IsOurs(fg) && !Output.IsTransient(fg))
            this.lastExternal := fg
        return this.lastExternal
    }

    ; Tooltips, IME / autocomplete popups and similar helper windows briefly take the foreground
    ; while someone types; they are not a new place to type into.
    static IsTransient(hwnd) {
        try {
            ex := WinGetExStyle("ahk_id " hwnd)
            return (ex & 0x08000000) || (ex & 0x80)      ; WS_EX_NOACTIVATE / WS_EX_TOOLWINDOW
        }
        return false
    }

    ; If something of ours (a menu, a dialog) holds the focus, hand it back.
    Focus() {
        if this.native {
            X11Bridge.Activate(this.native)
            Sleep(60)
            return
        }
        fg := WinExist("A")
        if (fg && Output.IsOurs(fg) && this.lastExternal && WinExist("ahk_id " this.lastExternal)) {
            try {
                WinActivate("ahk_id " this.lastExternal)
                WinWaitActive("ahk_id " this.lastExternal, , 0.4)
            }
        }
    }

    ; After one of our dialogs closes: give the focus back to the app being typed into.
    Restore() {
        if this.native {
            X11Bridge.Activate(this.native)
            return
        }
        t := this.lastExternal
        if (!t || !WinExist("ahk_id " t))
            return
        fg := WinExist("A")
        if (fg != t && (!fg || Output.IsOurs(fg) || fg = WinExist("ahk_class Shell_TrayWnd")))
            try WinActivate("ahk_id " t)
    }

    Type(text) {
        this.Replace(0, text)
    }

    Back(n) {
        this.Replace(n, "")
    }

    ; Delete n characters and type text as ONE input batch, so the target can never see the
    ; deletions and the new text out of order.
    Replace(n, text) {
        global gDebug
        if (n < 1 && text = "")
            return
        if (IsSet(gDebug) && gDebug)
            LogLine("send back=" n " text=[" text "]")
        if X11Bridge.Type(n, text)
            return
        this.Focus()
        spec := (n > 0 ? "{Backspace " n "}" : "") (text != "" ? "{Text}" text : "")
        if (this.mode = "event") {
            SetKeyDelay(5, 5)
            SendEvent(spec)
        } else {
            SendInput(spec)
        }
    }

    Key(spec) {
        if X11Bridge.Key(spec)
            return
        this.Focus()
        if (this.mode = "event") {
            SetKeyDelay(5, 5)
            SendEvent(spec)
        } else {
            SendInput(spec)
        }
    }

    ; Classic password edit boxes only; browsers do not expose this.
    IsPasswordField() {
        try {
            hwnd := ControlGetFocus("A")
            if (hwnd && (ControlGetStyle(hwnd) & 0x20))
                return true
        }
        return false
    }
}
