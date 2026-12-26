; ---------------------------------------------------------------------------
; Util - small helpers shared by every module
; ---------------------------------------------------------------------------

; Stable insertion sort, descending by an object property. Fine for the short
; arrays the decoder produces (a few dozen items).
SortDesc(arr, prop) {
    n := arr.Length
    i := 2
    while (i <= n) {
        item := arr[i]
        v := item.%prop%
        j := i - 1
        while (j >= 1 && arr[j].%prop% < v) {
            arr[j + 1] := arr[j]
            j -= 1
        }
        arr[j + 1] := item
        i += 1
    }
    return arr
}

; Append a line to the diagnostic log (errors only - the app never logs typed text).
LogLine(msg) {
    global gLogPath
    if (!IsSet(gLogPath) || gLogPath = "")
        return
    try FileAppend(FormatTime(, "yyyy-MM-dd HH:mm:ss") "  " msg "`n", gLogPath, "UTF-8")
}

; True when a real file/dir can be created inside dir.
DirIsWritable(dir) {
    try {
        DirCreate(dir)
        probe := dir "\.write_test"
        FileOpen(probe, "w").Close()
        FileDelete(probe)
        return true
    } catch {
        return false
    }
}

IndexOfItem(arr, value) {
    for i, v in arr
        if (v = value)
            return i
    return 0
}

; "^!p" -> "Ctrl+Alt+P"
HotkeyName(hk) {
    out := ""
    for sym, name in Map("^", "Ctrl+", "!", "Alt+", "+", "Shift+", "#", "Win+") {
        if InStr(hk, sym) {
            out .= name
            hk := StrReplace(hk, sym)
        }
    }
    return out StrUpper(hk)
}
