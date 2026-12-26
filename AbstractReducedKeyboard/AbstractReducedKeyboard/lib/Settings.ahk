; ---------------------------------------------------------------------------
; Settings - user options (keyboard.ini) and decoder tuning (weights.ini)
;
; User data (options, learned words, error log) lives in <app>\userdata when
; that folder is writable, otherwise in %APPDATA%\AbstractKeyboard, so the app
; also works when installed under Program Files.
; ---------------------------------------------------------------------------
class Settings {
    static Defaults := Map(
        "layout", "12-key-optimized.ini",
        "theme", "dark",
        "scale", "1.0",
        "always_on_top", "1",
        "live_preview", "1",
        "autocap", "1",
        "autospace", "1",
        "learning", "1",
        "send_mode", "input",
        "hotkey_toggle", "^!k",
        "hotkey_capture", "^!p",
        "hotkey_jev", "^!j",
        "debug_log", "0",
        "llm_enabled", "0",
        "llm_model", "",
        "llm_python", "",
        "llm_weight", "1.0",
        "llm_threads", "0",
        "llm_port", "",
        "llm_token", "",
        "jev_enabled", "0",
        "jev_mode", "always",
        "jev_key", "",
        "jev_model", "jev-latest",
        "jev_weight", "1.0",
        "jev_margin", "2.5",
        "jev_min_context", "0",
        "jev_context_chars", "160",
        "jev_debounce_ms", "30",
        "jev_timeout_ms", "2500",
        "window_x", "",
        "window_y", ""
    )

    appDir := ""
    userDir := ""
    iniPath := ""
    data := Map()

    __New(appDir) {
        this.appDir := appDir
        portable := appDir "\userdata"
        this.userDir := DirIsWritable(portable) ? portable : A_AppData "\AbstractKeyboard"
        DirCreate(this.userDir)
        this.iniPath := this.userDir "\keyboard.ini"
        this.Load()
    }

    Load() {
        for key, def in Settings.Defaults
            this.data[key] := IniRead(this.iniPath, "keyboard", key, def)
    }

    Get(key) => this.data.Has(key) ? this.data[key] : ""

    Bool(key) {
        v := StrLower(Trim(this.Get(key)))
        return (v = "1" || v = "true" || v = "yes" || v = "on")
    }

    Num(key, lo, hi, def) {
        v := this.Get(key)
        if !IsNumber(v)
            return def
        return Max(lo, Min(hi, Number(v)))
    }

    Set(key, value) {
        value := String(value)
        this.data[key] := value
        try IniWrite(value, this.iniPath, "keyboard", key)
    }

    Toggle(key) {
        this.Set(key, this.Bool(key) ? "0" : "1")
        return this.Bool(key)
    }

    ; Decoder tuning. Every value can be overridden in config\weights.ini [decoder].
    Tuning() {
        path := this.appDir "\config\weights.ini"
        defaults := Map(
            "alpha_bigram", 0.55,        ; weight of P(word | previous word)
            "user_word", 2.0,            ; log-boost per ln(1 + times you chose a word)
            "user_bigram", 1.5,
            "user_floor", 0.00000005,    ; assumed probability of a learned word the lexicon lacks
            "comp_base", 1.5,            ; penalty for suggesting a longer word than typed ...
            "comp_per_char", 0.4,        ; ... plus this much per missing letter
            "max_exact", 8,
            "max_comp", 10,
            "scan_exact", 40,
            "scan_comp", 24,
            "oov_beam", 12,
            "oov_prior", 0.004,          ; prior that what you typed is a word the dictionary lacks
            "rare_below", 4              ; search the rare-word list when fewer exact matches than this
        )
        out := Map()
        for key, def in defaults {
            raw := IniRead(path, "decoder", key, "")
            out[key] := IsNumber(raw) ? Number(raw) : def
        }
        return out
    }
}
