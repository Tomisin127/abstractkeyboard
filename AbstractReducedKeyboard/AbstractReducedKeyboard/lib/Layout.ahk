; ---------------------------------------------------------------------------
; KeyboardLayout - which letters share which key (layouts\*.ini)
; ---------------------------------------------------------------------------
class KeyboardLayout {
    name := ""
    fileName := ""
    cols := 4
    keys := []            ; keys[i] = array of lowercase letters
    letterKey := Map()    ; letter -> key index
    warnings := []

    Count => this.keys.Length
    Apos => this.keys.Length + 1    ; pseudo key id for the apostrophe

    Load(path) {
        if !FileExist(path)
            throw Error("Layout file not found: " path)
        keys := []
        letterKey := Map()
        warnings := []
        SplitPath(path, &fn)
        name := IniRead(path, "meta", "name", fn)

        section := IniRead(path, "keys")
        ids := []
        values := Map()
        loop parse section, "`n", "`r" {
            line := Trim(A_LoopField)
            eq := InStr(line, "=")
            if (eq < 2)
                continue
            idText := Trim(SubStr(line, 1, eq - 1))
            if !IsInteger(idText)
                continue
            id := Integer(idText)
            ids.Push(id)
            values[id] := SubStr(line, eq + 1)
        }
        ; ascending numeric order
        i := 2
        while (i <= ids.Length) {
            v := ids[i]
            j := i - 1
            while (j >= 1 && ids[j] > v) {
                ids[j + 1] := ids[j]
                j -= 1
            }
            ids[j + 1] := v
            i += 1
        }
        for id in ids {
            letters := []
            for part in StrSplit(values[id], ",") {
                ch := StrLower(Trim(part))
                if !RegExMatch(ch, "^[a-z]$")
                    continue
                if letterKey.Has(ch) {
                    warnings.Push("letter '" ch "' appears twice; keeping its first key")
                    continue
                }
                letters.Push(ch)
                letterKey[ch] := keys.Length + 1
            }
            if letters.Length
                keys.Push(letters)
        }
        if !keys.Length
            throw Error("Layout has no usable keys: " fn)
        if (keys.Length > 20)
            throw Error("Layouts support at most 20 keys: " fn)

        ; every letter must be typeable: park any missing ones on the last key
        loop 26 {
            ch := Chr(96 + A_Index)
            if !letterKey.Has(ch) {
                keys[keys.Length].Push(ch)
                letterKey[ch] := keys.Length
                warnings.Push("letter '" ch "' was not assigned; added to the last key")
            }
        }
        cols := Integer(IniRead(path, "meta", "cols", "4"))
        if (cols < 1)
            cols := 4
        cols := Min(cols, keys.Length, 8)

        this.keys := keys
        this.letterKey := letterKey
        this.warnings := warnings
        this.name := name
        this.fileName := fn
        this.cols := cols
    }

    Rows => Ceil(this.keys.Length / this.cols)

    Letters(i) => (i >= 1 && i <= this.keys.Length) ? this.keys[i] : []

    Label(i) {
        s := ""
        for ch in this.Letters(i)
            s .= (s = "" ? "" : " ") StrUpper(ch)
        return s
    }
}
