; ---------------------------------------------------------------------------
; Theme - one palette shared by the keyboard (settings page included), dialogs,
; toasts and (best effort) the native tray / context menus.
; ---------------------------------------------------------------------------
class Theme {
    static Palettes := Map(
        "dark", Map("bg", "14151B", "key", "2A2D3A", "keyHover", "383C4E", "keyDown", "5865F2",
                    "special", "1F212B", "specialHover", "2B2E3C", "text", "E8EAF2", "dim", "7F86A0",
                    "accent", "6C7BFF", "strip", "1B1D26", "chip", "2A2D3A", "chipHover", "383C4E",
                    "chipTop", "3B48C8", "stripText", "A9B3FF", "warn", "F2B84B", "danger", "E5586A"),
        "light", Map("bg", "E6E9F1", "key", "FFFFFF", "keyHover", "E3E6F4", "keyDown", "4A57E0",
                     "special", "D5D9E6", "specialHover", "C7CCDD", "text", "1D2030", "dim", "6B7190",
                     "accent", "4A57E0", "strip", "F6F7FB", "chip", "FFFFFF", "chipHover", "E3E6F4",
                     "chipTop", "4A57E0", "stripText", "4A57E0", "warn", "B26A00", "danger", "C0392B")
    )

    static Get(name) => Theme.Palettes.Has(name) ? Theme.Palettes[name] : Theme.Palettes["dark"]

    static IsDark(name) => (name != "light")

    ; Native menus (the tray icon menu, any Menu object) cannot be coloured one by one, but Windows 10/11
    ; can switch them between its dark and light look. These are the undocumented uxtheme entry points
    ; SetPreferredAppMode (ordinal 135) and FlushMenuThemes (136); on systems without them nothing happens.
    static ApplyMenuMode(name) {
        try {
            h := DllCall("GetModuleHandle", "str", "uxtheme", "ptr")
            if !h
                h := DllCall("LoadLibrary", "str", "uxtheme", "ptr")
            setMode := DllCall("GetProcAddress", "ptr", h, "ptr", 135, "ptr")
            flush := DllCall("GetProcAddress", "ptr", h, "ptr", 136, "ptr")
            if setMode
                DllCall(setMode, "int", Theme.IsDark(name) ? 2 : 3)    ; 2 = force dark, 3 = force light
            if flush
                DllCall(flush)
        }
    }
}
