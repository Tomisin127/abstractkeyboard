; ---------------------------------------------------------------------------
; JevClient - second opinion from Jev, TypeSafe's System One decision model
;   API:  POST https://api.typesafe.ai/v1/systemone   (docs.typesafe.ai)
;   Auth: Authorization: Bearer <TypeSafe API key>
;
; Jev does not write text: it answers a typed question about a "state" with a
; probability for every option. The keyboard sends the text typed so far as the
; state and ONE Choice question - "which of these words is typed next?" - whose
; options are the decoder's candidate words. The probabilities are blended into
; the ranking (see Composer.RunJev / ApplyJev).
;
; Asynchronous (the keyboard never waits for the network), one reused HTTPS
; connection, a newer tap aborts the request in flight, answers are cached.
; Any failure leaves the built-in decoder / local model result untouched.
; ---------------------------------------------------------------------------
class JevClient {
    cfg := 0
    state := "off"          ; off | ready | cooling | error
    detail := ""
    onState := 0

    http := 0               ; one reusable WinHttp object: keeps the TLS connection alive between taps
    req := 0                ; request in flight or 0
    stale := []             ; Wine: superseded requests, kept alive until well after they end
    reqTick := 0
    reqKey := ""
    reqWords := 0
    reqCb := 0
    pollFn := 0
    cooldownUntil := 0
    failures := 0
    cache := Map()

    ; statistics shown in Settings > AI status
    calls := 0
    cacheHits := 0
    lastMs := 0
    totalMs := 0
    inputTokens := 0

    static Floor := 0.002   ; probabilities are clamped here before ln()
    static Url := "https://api.typesafe.ai/v1/systemone"

    __New(cfg, onState := 0) {
        this.cfg := cfg
        this.onState := onState
        this.pollFn := ObjBindMethod(this, "Poll")
    }

    Ready => (this.state = "ready")

    SetState(state, detail := "") {
        changed := (state != this.state || detail != this.detail)
        this.state := state
        this.detail := detail
        fn := this.onState
        if (changed && fn)
            fn.Call()
    }

    ; keyboard.ini jev_key wins, otherwise the TYPESAFE_API_KEY environment variable.
    ApiKey() {
        k := Trim(this.cfg.Get("jev_key"))
        if (k = "")
            k := Trim(EnvGet("TYPESAFE_API_KEY"))
        return k
    }

    Model() {
        m := Trim(this.cfg.Get("jev_model"))
        return (m != "") ? m : "jev-latest"
    }

    Start() {
        this.Stop()
        if (this.ApiKey() = "") {
            this.SetState("error", "No TypeSafe API key. Settings > Jev key…, or set the TYPESAFE_API_KEY environment variable.")
            return false
        }
        this.failures := 0
        this.cooldownUntil := 0
        this.SetState("ready", this.Model())
        return true
    }

    Stop() {
        this.AbortCurrent()
        this.reqCb := 0
        if (this.state != "off")
            this.SetState("off")
    }

    AbortCurrent() {
        SetTimer(this.pollFn, 0)
        if this.req {
            if IsWine() {
                ; Abort() here loses the reply to the NEXT request, and so can releasing a pending
                ; object: leave it to finish unread, on a fresh object for the new request.
                this.stale.Push(this.req)
                while (this.stale.Length > 8)
                    this.stale.RemoveAt(1)
                this.http := 0
            } else {
                try this.req.Abort()
            }
            this.req := 0
        }
    }

    ; Should the keyboard bother asking Jev right now?
    Usable() {
        if (this.state = "cooling" && A_TickCount >= this.cooldownUntil)
            this.SetState("ready", this.Model())
        return (this.state = "ready")
    }

    static CacheKey(context, words) {
        k := context "|"
        for w in words
            k .= w "|"
        return k
    }

    ; Ask Jev which of `words` is most likely the next word after `context`.
    ; callback(words, logAdds) is called later with one ln-probability per word.
    ; Only the newest request matters: a new tap aborts the one in flight.
    Request(context, words, callback) {
        if !this.Usable()
            return false
        key := JevClient.CacheKey(context, words)
        if this.cache.Has(key) {
            this.cacheHits += 1
            callback.Call(words, this.cache[key])
            return true
        }
        this.Send(context, words, callback, key)
        return true
    }

    Send(context, words, callback, key) {
        this.AbortCurrent()
        ; The option NAMES are what the model reads, so the candidate words themselves are the
        ; option names (null description). Duplicate words cannot be separate options.
        seen := Map()
        crit := ""
        for w in words {
            if seen.Has(w)
                continue
            seen[w] := true
            crit .= (crit = "" ? "" : ",") JsonStr(w) ":null"
        }
        text := (Trim(context) = "") ? "(the start of a new text)" : context
        body := '{"model":' JsonStr(this.Model())
            . ',"state":{"text_so_far":' JsonStr(text) '}'
            . ',"questions":{"next_word":{"type":"choice"'
            . ',"instructions":' JsonStr("Which of these words does the person type next, so that it continues `text_so_far` naturally? The word begins where `text_so_far` ends.")
            . ',"criteria":{' crit '}}}}'
        try {
            if !this.http
                this.http := ComObject("WinHttp.WinHttpRequest.5.1")
            r := this.http
            r.SetTimeouts(3000, 3000, 3000, Integer(this.cfg.Num("jev_timeout_ms", 500, 20000, 2500)))
            r.Open("POST", JevClient.Url, true)         ; true = asynchronous
            r.SetRequestHeader("Authorization", "Bearer " this.ApiKey())
            r.SetRequestHeader("Content-Type", "application/json")
            r.Send(body)
        } catch as e {
            this.http := 0                              ; rebuild the connection next time
            this.Fail("Could not reach TypeSafe (" e.Message ").", 15000)
            return
        }
        this.req := r
        this.reqTick := A_TickCount
        this.reqKey := key
        this.reqWords := words
        this.reqCb := callback
        this.calls += 1
        SetTimer(this.pollFn, 25)
    }

    Poll() {
        status := 0
        text := ""
        r := this.req
        if !r {
            SetTimer(this.pollFn, 0)
            return
        }
        done := false
        if IsWine() {
            ; Wine: WaitForResponse(0) stays false for ever, but Status / ResponseText become
            ; readable (they throw while the request is pending) once the answer is in.
            try {
                status := r.Status
                text := r.ResponseText
                ; the status can be readable before the body has fully arrived
                done := (status != 200 || JevClient.IsComplete(text))
            }
            if (!done && A_TickCount - this.reqTick > this.cfg.Num("jev_timeout_ms", 500, 20000, 2500)) {
                this.AbortCurrent()
                this.http := 0
                this.Fail("No answer from TypeSafe (timed out).", 15000)
                return
            }
        } else try {
            done := r.WaitForResponse(0)
        } catch as e {
            this.Finish()
            this.http := 0
            this.Fail("No answer from TypeSafe (" e.Message ").", 15000)
            return
        }
        if !done
            return
        try {
            status := r.Status
            text := r.ResponseText
        } catch as e {
            this.Finish()
            this.http := 0
            this.Fail("Could not read the answer (" e.Message ").", 15000)
            return
        }
        words := this.reqWords
        key := this.reqKey
        cb := this.reqCb
        ms := A_TickCount - this.reqTick
        this.Finish()
        this.lastMs := ms
        this.totalMs += ms

        if (status = 401 || status = 403) {
            this.Fail("TypeSafe rejected the API key (HTTP " status "). Set a valid key in Settings.", 0)
            return
        }
        if (status = 429) {
            this.Fail("Rate limited by TypeSafe; pausing Jev for 30 s.", 30000)
            return
        }
        if (status != 200) {
            this.Fail("TypeSafe returned HTTP " status ": " SubStr(RegExReplace(text, "\s+", " "), 1, 160), 15000)
            return
        }
        adds := JevClient.ParseChoice(text, words)
        if !adds {
            this.Fail("Unexpected answer from Jev.", 15000)
            return
        }
        this.failures := 0
        if RegExMatch(text, '"input_tokens"\s*:\s*(\d+)', &mt)
            this.inputTokens += Integer(mt[1])
        if (this.cache.Count > 300)
            this.cache := Map()
        this.cache[key] := adds
        if cb
            cb.Call(words, adds)
    }

    Finish() {
        SetTimer(this.pollFn, 0)
        this.req := 0
    }

    Fail(msg, coolMs) {
        this.failures += 1
        LogLine("Jev: " msg)
        if (coolMs = 0 || this.failures >= 5) {
            this.SetState("error", msg)
            return
        }
        this.cooldownUntil := A_TickCount + coolMs
        this.SetState("cooling", msg)
    }

    ; a whole JSON object: ends with } and every brace is closed (option names are plain words)
    static IsComplete(text) {
        if (SubStr(RTrim(text, " `t`r`n"), -1) != "}")
            return false
        StrReplace(text, "{", , , &opened)
        StrReplace(text, "}", , , &closed)
        return opened = closed
    }

    ; JSON string body (without the quotes) -> text. Handles \" \\ \/ \n \t \uXXXX.
    static Unescape(s) {
        if !InStr(s, "\")
            return s
        out := ""
        i := 1
        n := StrLen(s)
        while (i <= n) {
            c := SubStr(s, i, 1)
            if (c != "\" || i = n) {
                out .= c
                i += 1
                continue
            }
            d := SubStr(s, i + 1, 1)
            if (d = "u" && RegExMatch(SubStr(s, i + 2, 4), "^[0-9a-fA-F]{4}$")) {
                out .= Chr(Integer("0x" SubStr(s, i + 2, 4)))
                i += 6
                continue
            }
            out .= (d = "n") ? "`n" : (d = "t") ? "`t" : (d = "r") ? "`r" : d
            i += 2
        }
        return out
    }

    ; Decisions answer -> array of ln(probability), one per word, in order.
    ; Reads  "next_word": { ... "probabilities": { "<word>": 0.7, ... } ... }
    static ParseChoice(text, words) {
        if !RegExMatch(text, '"probabilities"\s*:\s*\{((?:[^{}"]|"(?:[^"\\]|\\.)*")*)\}', &m)
            return 0
        probs := Map()
        pos := 1
        while RegExMatch(m[1], '"((?:[^"\\]|\\.)*)"\s*:\s*(-?[0-9.]+(?:[eE][+\-]?\d+)?)', &p, pos) {
            probs[JevClient.Unescape(p[1])] := Number(p[2])
            pos := p.Pos + p.Len
        }
        if (probs.Count = 0)
            return 0
        out := []
        for w in words
            out.Push(Ln(Max(probs.Has(w) ? probs[w] : 0.0, JevClient.Floor)))
        return out
    }
}
