; ---------------------------------------------------------------------------
; Composer - the typing session: pending key presses, capitalisation, spacing,
; what has been sent to the target, and undo.
;
; Pending presses are "composing" text shown in the suggestion strip. A word is
; sent to the target application when it is committed (space, punctuation, Enter,
; or tapping a suggestion). With "live preview" on, the composing word is also
; kept in the target and rewritten as the decoder changes its mind.
; ---------------------------------------------------------------------------
class Composer {
    dec := 0
    out := 0
    cfg := 0
    user := 0
    stats := 0
    onChange := 0

    presses := []        ; [{id, pin}]
    cands := []
    nExact := 0
    prev := ""           ; previous word (lower case) for context
    shiftMode := 0       ; 0 off, 1 next word, 2 caps lock
    shiftTick := 0
    capNext := false     ; automatic capital at the start of a sentence
    trailingSpace := false
    autoSp := false         ; the trailing space was inserted by us after . , ; : ! ? (so a Space press adds nothing)
    liveSent := ""
    lastCommit := 0
    lastTarget := 0
    lastOutTick := 0
    lastPinKey := 0
    lastPinTick := 0
    ignoreNative := false   ; set while the physical keyboard itself drives the app
    llm := 0                ; optional LlmClient (llama.cpp)
    llmFn := 0
    jev := 0                ; optional JevClient (cloud decision model)
    jevFn := 0
    history := ""           ; text typed so far (context for the language model)
    version := 0

    __New(dec, out, cfg, user, stats, onChange := 0) {
        this.dec := dec
        this.out := out
        this.cfg := cfg
        this.user := user
        this.stats := stats
        this.onChange := onChange
        this.capNext := false
        this.llmFn := ObjBindMethod(this, "RunLlm")
        this.jevFn := ObjBindMethod(this, "RunJev")
    }

    ; ---- language-model context ---------------------------------------------------

    Hist(add) {
        h := this.history add
        if (StrLen(h) > 500)
            h := SubStr(h, -400)
        this.history := h
    }

    HistTrim(n) {
        this.history := SubStr(this.history, 1, Max(0, StrLen(this.history) - n))
    }

    ; Debounced: only the last state of a burst of taps is sent to the model.
    RequestLlm() {
        if (!this.llm || !this.llm.Ready || this.cands.Length < 2)
            return
        SetTimer(this.llmFn, -30)
    }

    RunLlm() {
        Critical
        llm := this.llm
        if (!llm || !llm.Ready || this.cands.Length < 2 || !this.presses.Length)
            return
        ver := this.version
        words := []
        map := []
        nEx := 0
        nCo := 0
        for i, c in this.cands {
            if (i <= this.nExact) {
                if (nEx >= 8)
                    continue
                nEx += 1
            } else {
                if (nCo >= 4)
                    continue
                nCo += 1
            }
            words.Push(this.Cased(c.disp))
            map.Push(i)
        }
        scores := llm.ScoreSync(this.history, words)
        if (!scores || ver != this.version)
            return
        this.ApplyLlm(map, scores)
    }

    ; Blend the local model's log-probabilities into the candidate scores and re-sort.
    ApplyLlm(map, scores) {
        w := this.cfg.Num("llm_weight", 0, 5, 1.0)
        for j, i in map {
            c := this.cands[i]
            c.llmAdd := w * scores[j]
            c.ai := true
        }
        this.Rerank()
        if (this.cfg.Get("jev_mode") != "always")
            this.RequestJev()   ; re-check whether the decoder is still unsure
    }

    ; score = decoder score + local model + Jev; exact matches stay ahead of completions.
    Rerank() {
        exact := []
        scored := []
        rest := []
        for i, c in this.cands
            c.score := c.baseScore + c.llmAdd + c.jevAdd
        for i, c in this.cands {
            if (i <= this.nExact)
                exact.Push(c)
            else if c.ai
                scored.Push(c)
            else
                rest.Push(c)
        }
        SortDesc(exact, "score")
        SortDesc(scored, "score")
        if exact.Length {
            top := exact[1].score
            sum := 0.0
            loop Min(exact.Length, 6)
                sum += Exp(exact[A_Index].score - top)
            loop Min(exact.Length, 6)
                exact[A_Index].conf := 100 * Exp(exact[A_Index].score - top) / sum
        }
        before := this.cands[1].text
        out := []
        for c in exact
            out.Push(c)
        for c in scored
            out.Push(c)
        for c in rest
            out.Push(c)
        this.cands := out
        if (this.Live() && before != out[1].text)
            this.SyncTo(this.Preview())
        this.Changed()
    }

    ; ---- Jev (cloud decision model) -------------------------------------------------
    ; jev_mode=always: asked on every tap that leaves 2+ candidate words (newest tap wins,
    ; the one in flight is aborted). jev_mode=unsure: only when the top two words are close.
    ; Never asked in password fields or when "Learn words I use" is off (the documented
    ; "sensitive text" switch).

    RequestJev() {
        jev := this.jev
        if (!jev || !jev.Usable() || this.nExact < 2 || !this.presses.Length)
            return
        SetTimer(this.jevFn, -Max(1, Integer(this.cfg.Num("jev_debounce_ms", 0, 2000, 30))))
    }

    ; Last few words typed, cut at a word boundary.
    JevContext() {
        h := this.history
        n := Integer(this.cfg.Num("jev_context_chars", 20, 600, 160))
        if (StrLen(h) > n) {
            h := SubStr(h, -n)
            p := InStr(h, " ")
            if p
                h := SubStr(h, p + 1)
        }
        return h
    }

    RunJev() {
        jev := this.jev
        if (!jev || !jev.Usable() || this.nExact < 2 || !this.presses.Length)
            return
        if (!this.cfg.Bool("learning") || this.out.IsPasswordField())
            return
        if (this.cfg.Get("jev_mode") != "always"
            && this.cands[1].score - this.cands[2].score > this.cfg.Num("jev_margin", 0, 20, 2.5))
            return                  ; "unsure" mode: the decoder is already confident
        ctx := this.JevContext()
        if (StrLen(Trim(ctx)) < this.cfg.Num("jev_min_context", 0, 200, 6))
            return                  ; nothing to judge by yet
        words := []
        objs := []
        for i, c in this.cands {
            if (i > this.nExact || words.Length >= 6)
                break
            words.Push(this.Cased(c.disp))
            objs.Push(c)
        }
        jev.Request(ctx, words, ObjBindMethod(this, "ApplyJev", this.version, objs))
    }

    ; adds[j] = ln P(word j) from Jev. Candidates are matched by object, so
    ; re-ordering by the local model in the meantime does no harm.
    ApplyJev(ver, objs, words, adds) {
        if (ver != this.version || !this.cands.Length)
            return
        w := this.cfg.Num("jev_weight", 0, 5, 1.0)
        pen := w * Ln(JevClient.Floor)      ; exact words Jev was not asked about
        for i, c in this.cands {
            if (i <= this.nExact)
                c.jevAdd := pen
        }
        for j, c in objs {
            c.jevAdd := w * adds[j]
            c.ai := true
        }
        this.Rerank()
    }

    Live() => this.cfg.Bool("live_preview")

    ; ---- state helpers ---------------------------------------------------

    ; Called at the start of every action: detects that the focus moved to
    ; another window, or that the person typed on the real keyboard in between.
    Sync() {
        t := this.out.TargetId()
        if (t && this.lastTarget && t != this.lastTarget) {
            this.presses := []
            this.cands := []
            this.nExact := 0
            this.liveSent := ""
            this.trailingSpace := false
            this.lastCommit := 0
            this.prev := ""
            this.history := ""
            this.capNext := this.cfg.Bool("autocap")
        } else if (!this.ignoreNative && this.lastOutTick && A_TimeIdleKeyboard + 250 < A_TickCount - this.lastOutTick) {
            this.Native()
        }
        if t
            this.lastTarget := t
    }

    ; Real keyboard input happened since our last output.
    Native() {
        this.history := ""
        this.trailingSpace := false
        this.lastCommit := 0
        this.lastOutTick := 0
        if (this.Live() && this.presses.Length) {
            this.presses := []
            this.cands := []
            this.nExact := 0
        }
        this.liveSent := ""
    }

    Cased(word) {
        if (word = "")
            return ""
        if (this.shiftMode = 2)
            return StrUpper(word)
        if (this.shiftMode = 1 || this.capNext)
            return StrUpper(SubStr(word, 1, 1)) SubStr(word, 2)
        return word
    }

    Preview() => this.cands.Length ? this.Cased(this.cands[1].disp) : ""

    Changed() {
        fn := this.onChange
        if fn
            fn.Call()
    }

    Update() {
        r := this.dec.Decode(this.presses, this.prev)
        this.cands := r.list
        this.nExact := r.exact
        this.version += 1
        if this.Live()
            this.SyncTo(this.Preview())
        this.Changed()
        this.RequestLlm()
        this.RequestJev()
    }

    SyncTo(text) {
        old := this.liveSent
        c := 0
        m := Min(StrLen(old), StrLen(text))
        while (c < m && SubStr(old, c + 1, 1) == SubStr(text, c + 1, 1))
            c += 1
        this.out.Replace(StrLen(old) - c, SubStr(text, c + 1))
        this.liveSent := text
        this.lastOutTick := A_TickCount
    }

    Send(text) {
        this.out.Type(text)
        this.lastOutTick := A_TickCount
    }

    SendKey(spec) {
        this.out.Key(spec)
        this.lastOutTick := A_TickCount
    }

    ; ---- ambiguous keys --------------------------------------------------

    Key(id) {
        this.Sync()
        this.stats.Press()
        this.lastCommit := 0
        this.presses.Push({id: id, pin: ""})
        this.Update()
    }

    ; Right-click: spell this exact letter. Repeating on the same key within a
    ; second steps through its letters (multi-tap).
    Pin(id) {
        this.Sync()
        this.stats.Press()
        letters := this.dec.layout.Letters(id)
        if !letters.Length
            return
        n := this.presses.Length
        now := A_TickCount
        ; keys with many letters (3-6 key layouts) need more taps to reach a letter: allow longer between them
        win := letters.Length > 6 ? 850 : (letters.Length > 3 ? 650 : 450)
        if (n && this.lastPinKey = id && now - this.lastPinTick < win && this.presses[n].pin != "") {
            cur := IndexOfItem(letters, this.presses[n].pin)
            this.presses[n].pin := letters[Mod(cur, letters.Length) + 1]
            this.stats.Correction()
        } else {
            this.lastCommit := 0
            this.presses.Push({id: id, pin: letters[1]})
        }
        this.lastPinKey := id
        this.lastPinTick := now
        this.Update()
    }

    ; Step the last press through the letters of its key (the decoder guessed wrong).
    Cycle(dir := 1) {
        this.Sync()
        n := this.presses.Length
        if !n
            return
        p := this.presses[n]
        letters := this.dec.layout.Letters(p.id)
        len := letters.Length
        if (len < 2)
            return
        cur := 0
        if (p.pin != "") {
            cur := IndexOfItem(letters, p.pin)
        } else if this.cands.Length {
            cur := IndexOfItem(letters, SubStr(this.cands[1].text, n, 1))
        }
        if !cur
            cur := 1
        p.pin := letters[Mod(cur - 1 + dir + len, len) + 1]
        this.stats.Correction()
        this.Update()
    }

    Apostrophe() {
        this.Sync()
        this.stats.Press()
        if this.presses.Length {
            this.lastCommit := 0
            this.presses.Push({id: this.dec.layout.Apos, pin: ""})
            this.Update()
        } else {
            this.Tap("'")
        }
    }

    ; ---- committing --------------------------------------------------------

    CommitTop(suffix) {
        if !this.cands.Length {
            this.presses := []
            this.Update()
            return
        }
        this.Commit(this.cands[1], suffix, false)
    }

    Commit(cand, suffix, corrected) {
        word := this.Cased(cand.disp)
        text := word suffix
        spelled := false
        for p in this.presses {
            if (p.pin != "")
                spelled := true
        }
        saved := {presses: this.presses, prev: this.prev, shift: this.shiftMode, cap: this.capNext, sent: text}

        if this.Live() {
            this.SyncTo(text)
        } else {
            this.Send(text)
        }
        this.liveSent := ""
        this.Hist(text)
        this.stats.Word(word, corrected)
        this.Learn(cand, corrected, spelled)

        this.prev := StrLower(cand.text)
        this.presses := []
        this.cands := []
        this.nExact := 0
        if (this.shiftMode = 1)
            this.shiftMode := 0
        this.capNext := false
        this.trailingSpace := (SubStr(suffix, -1) = " ")
        this.autoSp := (this.trailingSpace && StrLen(suffix) > 1 && InStr(".,;:!?", SubStr(suffix, 1, 1)))
        this.lastCommit := saved
        this.Changed()
    }

    Learn(cand, corrected, spelled) {
        if !this.cfg.Bool("learning")
            return
        if (cand.kind = "oov" && !spelled && !corrected)
            return
        if (StrLen(cand.text) < 2 && cand.text != "a" && cand.text != "i")
            return
        if this.out.IsPasswordField()
            return
        disp := cand.disp
        ; a name you capitalised by hand is remembered with its capital (dictionary words are not)
        if (this.shiftMode > 0 && cand.kind != "comp" && !this.dec.lex.InMain(cand.text))
            disp := this.Cased(cand.disp)
        this.user.Learn(disp, this.prev, corrected ? 2 : 1)
    }

    ; Tapping a suggestion chip: word + space.
    Pick(i) {
        this.Sync()
        if (i < 1 || i > this.cands.Length)
            return
        this.stats.Press()
        this.Commit(this.cands[i], " ", i != 1)
    }

    Space() {
        this.Sync()
        if (!this.presses.Length && this.trailingSpace && this.autoSp)
            return                  ; "end. " already has its space: a second one would make a double space
        this.stats.Press()
        if this.presses.Length {
            this.CommitTop(" ")
            return
        }
        this.Send(" ")
        this.Hist(" ")
        this.trailingSpace := true
        this.autoSp := false
        this.lastCommit := 0
        this.Changed()
    }

    Enter() {
        this.Sync()
        this.stats.Press()
        if this.presses.Length
            this.CommitTop("")
        this.SendKey("{Enter}")
        this.Hist("`n")
        this.trailingSpace := false
        this.lastCommit := 0
        this.prev := ""
        this.capNext := this.cfg.Bool("autocap")
        this.Changed()
    }

    ; . , ? ! ; : - joins the word before it and (optionally) adds the space after.
    Punct(ch) {
        this.Sync()
        this.stats.Press()
        spaced := InStr(".,;:!?", ch) && this.cfg.Bool("autospace")
        suffix := ch (spaced ? " " : "")
        if this.presses.Length {
            this.CommitTop(suffix)
        } else {
            if (this.trailingSpace && InStr(".,;:!?)", ch)) {
                this.out.Back(1)
                this.HistTrim(1)
            }
            this.Send(suffix)
            this.Hist(suffix)
            this.trailingSpace := spaced
            this.autoSp := spaced
            this.lastCommit := 0
        }
        if InStr(".?!", ch) {
            this.prev := ""
            this.capNext := this.cfg.Bool("autocap")
        }
        this.Changed()
    }

    ; Any literal character (digits, symbols): commits the word first, no auto-spacing.
    Tap(ch) {
        this.Sync()
        this.stats.Press()
        if this.presses.Length {
            this.CommitTop(ch)
        } else {
            this.Send(ch)
            this.Hist(ch)
            this.lastCommit := 0
        }
        this.trailingSpace := false
        this.Changed()
    }

    ; Navigation / editing keys such as {Left}, {Tab}.
    Nav(spec) {
        this.Sync()
        this.stats.Press()
        if this.presses.Length
            this.CommitTop("")
        this.SendKey(spec)
        this.history := ""        ; the cursor moved: the text before it is unknown now
        this.trailingSpace := false
        this.lastCommit := 0
        this.Changed()
    }

    Backspace() {
        this.Sync()
        this.stats.Press()
        if this.presses.Length {
            this.presses.Pop()
            this.Update()
            return
        }
        this.SendKey("{Backspace}")
        this.HistTrim(1)
        this.trailingSpace := false
        this.lastCommit := 0
        this.Changed()
    }

    ; Take back the last committed word and reopen it for correction.
    Undo() {
        this.Sync()
        lc := this.lastCommit
        if (!lc || this.presses.Length)
            return
        this.out.Back(StrLen(lc.sent))
        this.HistTrim(StrLen(lc.sent))
        this.lastOutTick := A_TickCount
        this.presses := lc.presses
        this.prev := lc.prev
        this.shiftMode := lc.shift
        this.capNext := lc.cap
        this.lastCommit := 0
        this.trailingSpace := false
        this.liveSent := ""
        this.stats.Correction()
        this.Update()
    }

    TapShift() {
        now := A_TickCount
        if (this.shiftMode = 0 && this.capNext) {
            this.capNext := false
        } else if (this.shiftMode = 0) {
            this.shiftMode := 1
            this.shiftTick := now
        } else if (this.shiftMode = 1 && now - this.shiftTick < 450) {
            this.shiftMode := 2
        } else {
            this.shiftMode := 0
        }
        if (this.Live() && this.cands.Length)
            this.SyncTo(this.Preview())
        this.Changed()
    }

    ShiftOn() => (this.shiftMode > 0 || this.capNext)

    ; Abandon the composing word (e.g. Esc).
    Cancel() {
        if !this.presses.Length
            return
        this.presses := []
        this.cands := []
        this.nExact := 0
        if this.Live()
            this.SyncTo("")
        this.Changed()
    }

    SetLayout(layout) {
        this.Cancel()
        this.dec.SetLayout(layout)
        this.lastCommit := 0
    }
}
