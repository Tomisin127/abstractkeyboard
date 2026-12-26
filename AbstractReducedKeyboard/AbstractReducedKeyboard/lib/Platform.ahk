; ---------------------------------------------------------------------------
; Platform - what differs under Wine: missing symbol fonts, and typing into
; native Linux windows (SendInput only reaches Wine's own windows).
; ---------------------------------------------------------------------------
IsWine() {
    static wine := !!DllCall("GetProcAddress", "ptr", DllCall("GetModuleHandle", "str", "ntdll", "ptr"), "astr", "wine_get_version", "ptr")
    return wine
}

; Symbols drawn on the keys. Uses the first installed font that has them; a symbol
; no font can draw is replaced by a short word instead of an empty box.
class Sym {
    static Candidates := ["Segoe UI Symbol", "DejaVu Sans", "Noto Sans Symbols2", "Noto Sans Symbols", "Symbola", "FreeSerif", "Arial Unicode MS"]
    static cache := Map()

    static Face {
        get {
            static face := ""
            if (face = "") {
                face := "Segoe UI"
                for f in Sym.Candidates {
                    if Sym.Has(f, "⚙") && Sym.Has(f, "⇧") {
                        face := f
                        break
                    }
                }
            }
            return face
        }
    }

    ; true when the font `face` is really installed (not substituted) and has every character
    static Has(face, chars) {
        key := face "|" chars
        if Sym.cache.Has(key)
            return Sym.cache[key]
        ok := false
        hdc := DllCall("GetDC", "ptr", 0, "ptr")
        font := DllCall("CreateFont", "int", -16, "int", 0, "int", 0, "int", 0, "int", 400, "uint", 0, "uint", 0, "uint", 0
            , "uint", 1, "uint", 0, "uint", 0, "uint", 0, "uint", 0, "str", face, "ptr")
        old := DllCall("SelectObject", "ptr", hdc, "ptr", font, "ptr")
        got := Buffer(128, 0)
        DllCall("GetTextFace", "ptr", hdc, "int", 64, "ptr", got)
        if (StrGet(got) = face) {
            gi := Buffer(StrLen(chars) * 2, 0)
            n := DllCall("GetGlyphIndices", "ptr", hdc, "str", chars, "int", StrLen(chars), "ptr", gi, "uint", 1, "uint")
            ok := (n != 0xFFFFFFFF)
            loop StrLen(chars) {
                if (ok && NumGet(gi, (A_Index - 1) * 2, "ushort") = 0xFFFF)
                    ok := false
            }
        }
        DllCall("SelectObject", "ptr", hdc, "ptr", old)
        DllCall("DeleteObject", "ptr", font)
        DllCall("ReleaseDC", "ptr", 0, "ptr", hdc)
        return Sym.cache[key] := ok
    }

    ; glyph if the symbol font can draw it, else the plain-text fallback
    static T(glyph, fallback) => Sym.Has(Sym.Face, glyph) ? glyph : fallback
}

; Client of wine\x11_bridge.py (started by run-wine.sh). Inactive everywhere else.
class X11Bridge {
    static http := 0

    static Port => EnvGet("ABSTRACT_X11_PORT")

    static Call(method, path, body := "") {
        if (X11Bridge.Port = "")
            return ""
        try {
            if !X11Bridge.http {
                X11Bridge.http := ComObject("WinHttp.WinHttpRequest.5.1")
                X11Bridge.http.SetProxy(1)
            }
            r := X11Bridge.http
            r.SetTimeouts(500, 500, 2000, 4000)
            r.Open(method, "http://127.0.0.1:" X11Bridge.Port path, false)
            r.SetRequestHeader("X-Token", EnvGet("ABSTRACT_X11_TOKEN"))
            r.SetRequestHeader("Content-Type", "text/plain; charset=utf-8")
            if (method = "POST")
                r.Send(body)
            else
                r.Send()
            return (r.Status = 200) ? r.ResponseText : ""
        } catch as e {
            X11Bridge.http := 0
            LogLine("X11 bridge: " e.Message)
            return ""
        }
    }

    ; X window id of the focused native window, 0 when a Wine window (or nothing) has the focus
    static Target() {
        t := X11Bridge.Call("GET", "/target")
        return IsInteger(t) ? Integer(t) : 0
    }

    ; true = the bridge delivered it to a native window
    static Type(back, text) => X11Bridge.Call("POST", "/type?back=" back, text) = "ok"
    static Key(spec) => X11Bridge.Call("POST", "/key", spec) = "ok"
    static Focus(title) => X11Bridge.Call("POST", "/focus", title)
    static Activate(id) => X11Bridge.Call("POST", "/activate", id)
}
