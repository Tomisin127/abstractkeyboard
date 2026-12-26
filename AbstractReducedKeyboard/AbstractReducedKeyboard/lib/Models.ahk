; ---------------------------------------------------------------------------
; Language models
;   Lexicon      - dictionary, searched by key pattern with one regex per keypress
;   WordModel    - P(word | previous word)
;   LetterModel  - letter trigrams, used only to guess words that are not in the dictionary
;   UserModel    - words and word pairs the person actually uses (persisted)
; ---------------------------------------------------------------------------

class Lexicon {
    ; data\lexicon.txt has one line per word:  "UPPER lower freq", most frequent first.
    ; Bind() rewrites the UPPER column into one private-use code point per key, so a
    ; whole key sequence becomes a short literal that a single anchored regex can find.
    raw := ""
    rawRare := ""
    hay := ""
    hayRare := ""
    total := 1.0
    ok := false

    __New(path, rarePath := "") {
        if !FileExist(path)
            return
        txt := FileRead(path, "UTF-8")
        if RegExMatch(txt, "^#total (\d+)", &m)
            this.total := Number(m[1])
        this.raw := txt
        if (rarePath != "" && FileExist(rarePath))
            this.rawRare := FileRead(rarePath, "UTF-8")
        this.ok := true
    }

    static KeyChar(id) => Chr(0x4E00 + id)

    Bind(layout) {
        this.hay := Lexicon.Rewrite(this.raw, layout)
        this.hayRare := Lexicon.Rewrite(this.rawRare, layout)
    }

    InMain(word) => InStr(this.raw, " " word " ") > 0

    static Rewrite(text, layout) {
        for letter, id in layout.letterKey
            text := StrReplace(text, StrUpper(letter), Lexicon.KeyChar(id), "On")
        return StrReplace(text, "^", Lexicon.KeyChar(layout.Apos), "On")
    }

    ; exact=true : words whose pattern equals pat
    ; exact=false: words that start with pat and are longer (completions)
    ; Results come back most-frequent first because the file is stored that way.
    Scan(pat, exact, limit, pins, anyPin, rare := false) {
        out := []
        hay := rare ? this.hayRare : this.hay
        if (hay = "")
            return out
        rx := exact ? "m)^" pat " (\S+) (\d+)$" : "m)^" pat "\S+ (\S+) (\d+)$"
        pos := 1
        while (pos := RegExMatch(hay, rx, &m, pos)) {
            pos := m.Pos + m.Len
            word := m[1]
            if (anyPin && !Lexicon.PinsOk(word, pins))
                continue
            out.Push([word, Integer(m[2])])
            if (out.Length >= limit)
                break
        }
        return out
    }

    static PinsOk(word, pins) {
        for i, pin in pins {
            if (pin != "" && SubStr(word, i, 1) != pin)
                return false
        }
        return true
    }
}

class WordModel {
    ; data\word_bigrams.txt: one line per previous word, "prev next:P next:P ..."
    rows := Map()       ; prev -> raw line
    cache := Map()      ; prev -> Map(next -> P)
    loaded := false

    Load(path) {
        this.loaded := true
        if !FileExist(path)
            return
        loop parse FileRead(path, "UTF-8"), "`n", "`r" {
            p := InStr(A_LoopField, " ")
            if p
                this.rows[SubStr(A_LoopField, 1, p - 1)] := SubStr(A_LoopField, p + 1)
        }
    }

    HasPrev(prev) => this.rows.Has(prev)

    Row(prev) {
        if this.cache.Has(prev)
            return this.cache[prev]
        m := Map()
        if this.rows.Has(prev) {
            for pair in StrSplit(this.rows[prev], " ") {
                c := InStr(pair, ":")
                if c
                    m[SubStr(pair, 1, c - 1)] := Integer(SubStr(pair, c + 1)) / 1000000
            }
        }
        this.cache[prev] := m
        return m
    }

    P(prev, word) {
        r := this.Row(prev)
        return r.Has(word) ? r[word] : 0.0
    }
}

class LetterModel {
    tri := Map()
    ctx2 := Map()
    bi := Map()
    ctx1 := Map()
    uni := Map()
    uniTotal := 1.0

    __New(path) {
        if !FileExist(path)
            return
        loop parse FileRead(path, "UTF-8"), "`n", "`r" {
            p := InStr(A_LoopField, " ")
            if (p != 4)
                continue
            key := SubStr(A_LoopField, 1, 3)
            n := Integer(SubStr(A_LoopField, 5))
            this.tri[key] := n
            c2 := SubStr(key, 1, 2)
            this.ctx2[c2] := (this.ctx2.Has(c2) ? this.ctx2[c2] : 0) + n
            b := SubStr(key, 2, 2)
            this.bi[b] := (this.bi.Has(b) ? this.bi[b] : 0) + n
            b1 := SubStr(key, 2, 1)
            this.ctx1[b1] := (this.ctx1.Has(b1) ? this.ctx1[b1] : 0) + n
            c := SubStr(key, 3, 1)
            if (c != "$") {
                this.uni[c] := (this.uni.Has(c) ? this.uni[c] : 0) + n
                this.uniTotal += n
            }
        }
    }

    ; ctx: the text typed so far, padded on the left with "^^"
    LogP(ctx, c) {
        c2 := SubStr(ctx, -2)
        c1 := SubStr(ctx, -1)
        p3 := 0.0
        if (this.ctx2.Has(c2) && this.tri.Has(c2 c))
            p3 := this.tri[c2 c] / this.ctx2[c2]
        p2 := 0.0
        if (this.ctx1.Has(c1) && this.bi.Has(c1 c))
            p2 := this.bi[c1 c] / this.ctx1[c1]
        p1 := this.uni.Has(c) ? this.uni[c] / this.uniTotal : 0.0
        return Ln(0.6 * p3 + 0.3 * p2 + 0.1 * p1 + 0.000001)
    }
}

class UserModel {
    ; words: lower -> {disp, n}        pairs: "prev word" -> n
    path := ""
    words := Map()
    pairs := Map()
    dirty := false
    entries := []        ; [{word, disp, pat, n}] for pattern matching
    layout := 0

    __New(path) {
        this.path := path
        this.Load()
    }

    Load() {
        if !FileExist(this.path)
            return
        try {
            loop parse FileRead(this.path, "UTF-8"), "`n", "`r" {
                f := StrSplit(A_LoopField, "`t")
                if (f.Length < 3)
                    continue
                n := Integer(f[3])
                if (f[1] = "W")
                    this.words[StrLower(f[2])] := {disp: f[2], n: n}
                else if (f[1] = "B")
                    this.pairs[StrLower(f[2])] := n
            }
        } catch as e {
            LogLine("user model load failed: " e.Message)
        }
    }

    Save() {
        if !this.dirty
            return
        out := ""
        for w, v in this.words
            out .= "W`t" v.disp "`t" v.n "`n"
        for k, n in this.pairs
            out .= "B`t" k "`t" n "`n"
        tmp := this.path ".tmp"
        try {
            FileOpen(tmp, "w", "UTF-8-RAW").Write(out)
            FileMove(tmp, this.path, true)
            this.dirty := false
        } catch as e {
            LogLine("user model save failed: " e.Message)
        }
    }

    Forget() {
        this.words := Map()
        this.pairs := Map()
        this.entries := []
        this.dirty := true
        this.Save()
    }

    Count(word) => this.words.Has(word) ? this.words[word].n : 0

    BiCount(prev, word) {
        k := prev " " word
        return this.pairs.Has(k) ? this.pairs[k] : 0
    }

    Learn(disp, prev, weight) {
        low := StrLower(disp)
        if !RegExMatch(low, "^[a-z']+$")
            return
        isNew := !this.words.Has(low)
        if isNew
            this.words[low] := {disp: disp, n: 0}
        v := this.words[low]
        v.n += weight
        ; remember capitalisation only if the person spelled it with capitals inside the word
        if (isNew || (disp != low && v.disp == low))
            v.disp := disp
        if (prev != "") {
            k := prev " " low
            this.pairs[k] := (this.pairs.Has(k) ? this.pairs[k] : 0) + weight
        }
        this.dirty := true
        if isNew && this.layout
            this.AddEntry(low, v)
        if (this.words.Count > 6000)
            this.Prune()
    }

    Prune() {
        for w, v in this.words.Clone() {
            if (v.n <= 1)
                this.words.Delete(w)
        }
        for k, n in this.pairs.Clone() {
            if (n <= 1)
                this.pairs.Delete(k)
        }
        this.Reindex(this.layout)
    }

    Reindex(layout) {
        this.layout := layout
        this.entries := []
        for w, v in this.words
            this.AddEntry(w, v)
    }

    AddEntry(low, v) {
        pat := ""
        loop parse low {
            ch := A_LoopField
            if (ch = "'")
                pat .= Lexicon.KeyChar(this.layout.Apos)
            else if this.layout.letterKey.Has(ch)
                pat .= Lexicon.KeyChar(this.layout.letterKey[ch])
            else
                return
        }
        this.entries.Push({word: low, disp: v.disp, pat: pat})
    }

    ; Same contract as Lexicon.Scan but returns [word, disp] for learned words.
    Match(pat, exact, pins, anyPin) {
        out := []
        n := StrLen(pat)
        for e in this.entries {
            if exact {
                if (e.pat != pat)
                    continue
            } else {
                if (StrLen(e.pat) <= n || SubStr(e.pat, 1, n) != pat)
                    continue
            }
            if (anyPin && !Lexicon.PinsOk(e.word, pins))
                continue
            out.Push([e.word, e.disp])
        }
        return out
    }
}
