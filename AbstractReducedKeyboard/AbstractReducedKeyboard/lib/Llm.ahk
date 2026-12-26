; ---------------------------------------------------------------------------
; LlmClient - optional connection to a local llama.cpp (GGUF) scoring helper
;
; The helper (llm\llm_server.py) loads any .gguf model and answers
;   "how likely is each of these words after the text typed so far?"
; The keyboard blends that with its own ranking. If the helper is off, slow or
; broken the keyboard simply keeps using its built-in decoder.
; ---------------------------------------------------------------------------
JsonStr(s) {
    out := '"'
    loop parse s {
        c := A_LoopField
        o := Ord(c)
        if (c = '"')
            out .= '\"'
        else if (c = "\")
            out .= "\\"
        else if (o < 32 || o > 126)
            out .= Format("\u{:04x}", o)
        else
            out .= c
    }
    return out '"'
}

class LlmClient {
    cfg := 0
    state := "off"        ; off | starting | ready | error
    detail := ""
    port := 0
    token := ""
    pid := 0
    external := false
    startTick := 0
    healthFn := 0
    slowCount := 0
    lastMs := 0
    modelName := ""
    onState := 0

    __New(cfg, onState := 0) {
        this.cfg := cfg
        this.onState := onState
        this.healthFn := ObjBindMethod(this, "Health")
    }

    Ready => (this.state = "ready")

    SetState(state, detail := "") {
        this.state := state
        this.detail := detail
        fn := this.onState
        if fn
            fn.Call()
    }

    ; run-wine.sh --llm started the helper on the Linux side
    Launched() => IsInteger(EnvGet("ABSTRACT_LLM_PORT"))

    ModelPath() {
        p := Trim(this.cfg.Get("llm_model"))
        if (p != "")
            return p
        loop files A_ScriptDir "\llm\models\*.gguf"
            return A_LoopFileFullPath
        return ""
    }

    PythonPath() {
        p := Trim(this.cfg.Get("llm_python"))
        if (p != "")
            return p
        venv := A_ScriptDir "\llm\venv\Scripts\pythonw.exe"
        return FileExist(venv) ? venv : "pythonw.exe"
    }

    static NewToken() {
        t := ""
        loop 16
            t .= Format("{:x}", Random(0, 15))
        return t
    }

    ; Launch the helper process and wait (in the background) until the model is loaded.
    Start() {
        this.Stop()
        ; llm_port / llm_token in keyboard.ini: connect to a helper you started yourself
        ; (python llm\llm_server.py --model X.gguf --port N --token T) instead of launching one.
        if IsInteger(this.cfg.Get("llm_port")) {
            this.Attach(Integer(this.cfg.Get("llm_port")), this.cfg.Get("llm_token"))
            return true
        }
        if this.Launched() {
            this.Attach(Integer(EnvGet("ABSTRACT_LLM_PORT")), EnvGet("ABSTRACT_LLM_TOKEN"))
            return true
        }
        model := this.ModelPath()
        if (model = "" || !FileExist(model)) {
            this.SetState("error", "No .gguf model found. Choose one in Settings > AI > Choose .gguf model, or put it in the llm\models folder.")
            return false
        }
        this.port := Random(49200, 60999)
        this.token := LlmClient.NewToken()
        threads := Integer(this.cfg.Num("llm_threads", 0, 64, 0))
        log := this.cfg.userDir "\llm.log"
        cmd := Format('"{}" "{}" --model "{}" --port {} --token {} --parent-pid {} --threads {} --log "{}"'
            , this.PythonPath(), A_ScriptDir "\llm\llm_server.py", model, this.port, this.token
            , DllCall("GetCurrentProcessId"), threads, log)
        try {
            Run(cmd, A_ScriptDir "\llm", "Hide", &pid)
            this.pid := pid
        } catch as e {
            this.SetState("error", "Could not start Python (" e.Message "). Run llm\setup_llm.bat first.")
            return false
        }
        SplitPath(model, &name)
        this.modelName := name
        this.external := false
        this.startTick := A_TickCount
        this.SetState("starting", "Loading " name " ...")
        SetTimer(this.healthFn, 700)
        return true
    }

    ; Use a helper that is already running (for example on another machine's loopback tunnel).
    Attach(port, token) {
        this.Stop()
        this.port := port
        this.token := token
        this.external := true
        this.startTick := A_TickCount
        this.SetState("starting", "Connecting ...")
        SetTimer(this.healthFn, 400)
    }

    Stop() {
        SetTimer(this.healthFn, 0)
        if (this.state = "ready" && !this.external && this.pid)
            this.Http("POST", "/shutdown", "{}", 300)
        if (this.pid && ProcessExist(this.pid)) {
            try ProcessClose(this.pid)
        }
        this.pid := 0
        this.slowCount := 0
        if (this.state != "off")
            this.SetState("off")
    }

    Health() {
        if (A_TickCount - this.startTick > 180000) {
            SetTimer(this.healthFn, 0)
            this.SetState("error", "The model did not load within 3 minutes.")
            return
        }
        if (this.pid && !ProcessExist(this.pid)) {
            SetTimer(this.healthFn, 0)
            this.SetState("error", "The helper stopped. See userdata\llm.log (run llm\setup_llm.bat if Python or llama-cpp-python is missing).")
            return
        }
        r := this.Http("GET", "/health", "", 400)
        if (r && r.status = 200) {
            SetTimer(this.healthFn, 0)
            this.SetState("ready", this.modelName != "" ? this.modelName : "connected")
        }
    }

    Http(method, path, body, timeoutMs) {
        try {
            r := ComObject("WinHttp.WinHttpRequest.5.1")
            r.SetProxy(1)                          ; never route loopback through a proxy
            r.SetTimeouts(timeoutMs, timeoutMs, timeoutMs, timeoutMs)
            r.Open(method, "http://127.0.0.1:" this.port path, false)
            r.SetRequestHeader("X-Token", this.token)
            if (body != "") {
                r.SetRequestHeader("Content-Type", "application/json")
                r.Send(body)
            } else {
                r.Send()
            }
            return {status: r.Status, text: r.ResponseText}
        } catch {
            return 0
        }
    }

    ; Returns an array of natural-log probabilities (one per candidate) or 0.
    ScoreSync(context, cands) {
        if !this.Ready
            return 0
        list := ""
        for c in cands
            list .= (list = "" ? "" : ",") JsonStr(c)
        body := '{"context":' JsonStr(context) ',"candidates":[' list '],"seq":' A_TickCount '}'
        t0 := A_TickCount
        r := this.Http("POST", "/score", body, 700)
        this.lastMs := A_TickCount - t0
        if (!r || r.status != 200) {
            this.slowCount += 2
            if (this.slowCount >= 6)
                this.SetState("error", "The helper is not answering. Re-enable AI ranking to restart it.")
            return 0
        }
        if (this.lastMs > 350)
            this.slowCount += 1
        else if (this.slowCount > 0)
            this.slowCount -= 1
        if (this.slowCount >= 8) {
            SetTimer(this.healthFn, 0)
            this.SetState("error", "This model is too slow on this machine (" this.lastMs " ms per word). Try a smaller or more quantised .gguf.")
            return 0
        }
        if !RegExMatch(r.text, '"scores":\s*\[([^\]]*)\]', &m)
            return 0
        out := []
        for s in StrSplit(m[1], ",") {
            t := Trim(s)
            out.Push(IsNumber(t) ? Number(t) : -60.0)
        }
        return (out.Length = cands.Length) ? out : 0
    }
}
