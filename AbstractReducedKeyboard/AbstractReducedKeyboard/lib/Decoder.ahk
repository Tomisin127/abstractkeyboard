; ---------------------------------------------------------------------------
; Decoder - turns a sequence of ambiguous key presses into ranked words
;
;   1. Dictionary words whose key pattern equals the presses ("exact")
;   2. Learned words (your own vocabulary) that match
;   3. Longer words that start with the presses ("completion", only offered, never auto-inserted)
;   4. If nothing in the dictionary fits (names, slang, typos), the letter trigram
;      model guesses the spelling ("oov"); pinned letters are always respected
;
;   score = ln( (1-a)*P(word) + a*P(word | previous word) )  [+ boosts for learned words]
; ---------------------------------------------------------------------------
class Candidate {
    text := ""      ; lower-case canonical text
    disp := ""      ; display form before shift / auto-capital is applied
    score := 0.0
    baseScore := 0.0 ; score before the language model was consulted
    ai := false     ; true once the language model has re-scored this candidate
    llmAdd := 0.0   ; weighted ln-probability from the local language model
    jevAdd := 0.0   ; weighted ln-probability from Jev (cloud decision model)
    kind := "exact" ; exact | comp | oov
    conf := 0.0
    __New(text, disp, score, kind) {
        this.text := text
        this.disp := disp
        this.score := score
        this.baseScore := score
        this.kind := kind
    }
}

class Decoder {
    lex := 0
    wm := 0
    lm := 0
    user := 0
    layout := 0
    tune := 0
    gToks := []      ; Guess(): key presses the cached beams were built for
    gBeams := []     ; Guess(): gBeams[i] = best spellings after i presses

    __New(lex, wm, lm, user, layout, tune) {
        this.lex := lex
        this.wm := wm
        this.lm := lm
        this.user := user
        this.layout := layout
        this.tune := tune
        this.SetLayout(layout)
    }

    SetLayout(layout) {
        this.layout := layout
        this.gToks := []
        this.gBeams := []
        this.lex.Bind(layout)
        this.user.Reindex(layout)
    }

    static Canon(word) {
        if (word = "i" || SubStr(word, 1, 2) = "i'")
            return "I" SubStr(word, 2)
        return word
    }

    Score(word, freq, prev, extra := 0) {
        t := this.tune
        pu := freq / this.lex.total
        alpha := 0.0
        pb := 0.0
        if (prev != "" && this.wm.HasPrev(prev)) {
            alpha := t["alpha_bigram"]
            pb := this.wm.P(prev, word)
        }
        s := Ln((1 - alpha) * pu + alpha * pb + 1.0e-12)
        uc := this.user.Count(word)
        if (uc > 0)
            s += t["user_word"] * Ln(1 + uc)
        if (prev != "") {
            bc := this.user.BiCount(prev, word)
            if (bc > 0)
                s += t["user_bigram"] * Ln(1 + bc)
        }
        if (extra > 0)
            s -= t["comp_base"] + t["comp_per_char"] * extra
        return s
    }

    ; presses: array of {id, pin}.   Returns {list, exact}: the first `exact`
    ; entries are interpretations of exactly what was typed, the rest are completions.
    Decode(presses, prev) {
        n := presses.Length
        res := {list: [], exact: 0}
        if !n
            return res
        t := this.tune
        pat := ""
        pins := []
        anyPin := false
        for p in presses {
            pat .= Lexicon.KeyChar(p.id)
            pins.Push(p.pin)
            if (p.pin != "")
                anyPin := true
        }

        seen := Map()
        exact := []
        comps := []
        userFloor := t["user_floor"] * this.lex.total

        for item in this.lex.Scan(pat, true, t["scan_exact"], pins, anyPin) {
            w := item[1]
            seen[w] := true
            exact.Push(Candidate(w, Decoder.Canon(w), this.Score(w, item[2], prev), "exact"))
        }
        for item in this.user.Match(pat, true, pins, anyPin) {
            w := item[1]
            if seen.Has(w)
                continue
            seen[w] := true
            exact.Push(Candidate(w, item[2], this.Score(w, userFloor, prev), "exact"))
        }
        if (exact.Length < t["rare_below"]) {
            for item in this.lex.Scan(pat, true, 20, pins, anyPin, true) {
                w := item[1]
                if seen.Has(w)
                    continue
                seen[w] := true
                exact.Push(Candidate(w, Decoder.Canon(w), this.Score(w, item[2], prev), "exact"))
            }
        }
        for item in this.lex.Scan(pat, false, t["scan_comp"], pins, anyPin) {
            w := item[1]
            if seen.Has(w)
                continue
            seen[w] := true
            comps.Push(Candidate(w, Decoder.Canon(w), this.Score(w, item[2], prev, StrLen(w) - n), "comp"))
        }
        for item in this.user.Match(pat, false, pins, anyPin) {
            w := item[1]
            if seen.Has(w)
                continue
            seen[w] := true
            comps.Push(Candidate(w, item[2], this.Score(w, userFloor, prev, StrLen(w) - n), "comp"))
        }

        SortDesc(exact, "score")
        SortDesc(comps, "score")

        ; Spelling guess for words the dictionary may not know (names, foreign words). It competes
        ; with the dictionary on probability; with no dictionary match it is all there is.
        SortDesc(exact, "score")
        guesses := this.Guess(presses, exact.Length ? 1 : 5)
        for g in guesses {
            if seen.Has(g.text)
                continue
            if (exact.Length && g.score < exact[1].score - 6)
                continue            ; the dictionary is clearly the better bet
            exact.Push(g)
        }
        SortDesc(exact, "score")
        while (exact.Length > t["max_exact"])
            exact.Pop()
        while (comps.Length > t["max_comp"])
            comps.Pop()

        if !exact.Length            ; nothing fits and no spelling guess survived: show nothing rather than crash
            return res

        ; confidence: softmax over the interpretations of what was typed
        top := exact[1].score
        sum := 0.0
        loop Min(exact.Length, 6)
            sum += Exp(exact[A_Index].score - top)
        loop Min(exact.Length, 6)
            exact[A_Index].conf := 100 * Exp(exact[A_Index].score - top) / sum

        for c in exact
            res.list.Push(c)
        for c in comps
            res.list.Push(c)
        res.exact := exact.Length
        return res
    }

    ; Beam search over the letters of each key with the letter trigram model.
    ;
    ; Two things keep this cheap on layouts with few keys (3 keys = 8-9 letters each, ~100 spellings per
    ; step): the beam is kept sorted while it is built instead of sorted afterwards, and the beam after
    ; each press is cached, so adding one more press costs one step instead of re-spelling the whole word.
    Guess(presses, count) {
        width := this.tune["oov_beam"]
        toks := []
        for p in presses
            toks.Push(p.id ":" p.pin)
        k := 0
        while (k < toks.Length && k < this.gToks.Length && this.gToks[k + 1] == toks[k + 1])
            k += 1
        while (this.gToks.Length > k) {
            this.gToks.Pop()
            this.gBeams.Pop()
        }
        beam := k ? this.gBeams[k] : [{t: "", ctx: "^^", s: 0.0}]

        loop toks.Length - k {
            i := k + A_Index
            p := presses[i]
            letters := (p.pin != "") ? [p.pin] : (p.id > this.layout.Count ? ["'"] : this.layout.Letters(p.id))
            nxt := []
            for b in beam {
                for ch in letters {
                    s := b.s + this.lm.LogP(b.ctx, ch)
                    n := nxt.Length
                    if (n >= width && s <= nxt[n].s)
                        continue                    ; cannot make the cut
                    item := {t: b.t ch, ctx: SubStr(b.ctx ch, -2), s: s}
                    j := n
                    nxt.Push(item)
                    while (j >= 1 && nxt[j].s < s) {
                        nxt[j + 1] := nxt[j]
                        j -= 1
                    }
                    nxt[j + 1] := item
                    if (nxt.Length > width)
                        nxt.Pop()
                }
            }
            beam := nxt
            this.gToks.Push(toks[i])
            this.gBeams.Push(beam)
        }

        ; end-of-word bonus goes on copies: the cached beams must stay untouched
        fin := []
        for b in beam
            fin.Push({t: b.t, s: b.s + 0.5 * this.lm.LogP(b.ctx, "$")})
        SortDesc(fin, "s")
        out := []
        for b in fin {
            out.Push(Candidate(b.t, b.t, b.s + Ln(this.tune["oov_prior"]), "oov"))
            if (out.Length >= count)
                break
        }
        return out
    }
}
